"""image-check.py: run at the end of the image build, inside the runtime, as the user it runs as. Fails the build unless
every library that each program and each Python extension links resolves, the tools start, the packages import, the patch
is in, and nothing is there that this image claims not to have. test/image.sh checks the running container."""
import glob
import importlib
import importlib.metadata
import locale
import os
import re
import shutil
import stat
import subprocess
import sys
from concurrent.futures import ThreadPoolExecutor

SITE = "/opt/venv/lib/python3.14/site-packages"
TOOLS = ("awk bash bzip2 cat claude clear curl diff file find git grep gzip hostname jq less openssl patch ps python sed sh "
         "ssh tar unzip uv uvx which xz").split()
# These do not know --version.
OTHER_ARGS = {"awk": ["-W", "version"], "bzip2": ["--help"], "clear": ["-V"], "openssl": ["version"], "sh": ["-c", ":"],
              "ssh": ["-V"], "unzip": ["-v"], "which": ["sh"]}
ABSENT = "apt apt-get dpkg gcc cc make perl node npm npx pip pip3 sudo su".split()
PACKAGES = ("claude_agent_sdk ipykernel jupyter_ai jupyter_ai_runner.harness jupyter_ai_tools jupyter_change_feed "
            "jupyter_janitor jupyter_server_documents jupyter_server_mcp jupyterlab jupyterlab_git matplotlib.pyplot "
            "numpy plotly scipy.linalg").split()

problems = []


def is_elf(path):
    with open(path, "rb") as f:
        return f.read(4) == b"\x7fELF"


def unresolved(path):
    out = subprocess.run([loader, "--list", path], capture_output=True, text=True).stdout
    return [f"{path}: {line.strip()}" for line in out.splitlines() if "not found" in line]


def starts(tool):
    run = subprocess.run([tool, *OTHER_ARGS.get(tool, ["--version"])], capture_output=True, text=True, timeout=60)
    return [] if run.returncode == 0 else [f"{tool} does not start: {(run.stderr or run.stdout).strip()[:300]}"]


loader = glob.glob("/usr/lib/*-linux-gnu/ld-linux-*.so.*")[0]
linked = [p for p in glob.glob("/usr/bin/*") + glob.glob("/usr/local/bin/*") + glob.glob("/usr/lib/git-core/*")
          if os.path.isfile(p) and is_elf(p)]
linked += [p for p in glob.glob(f"{SITE}/**/*.so*", recursive=True) if os.path.isfile(p) and is_elf(p)]
with ThreadPoolExecutor() as pool:
    for found in pool.map(unresolved, linked):
        problems += found
    for found in pool.map(starts, TOOLS):
        problems += found

for name in PACKAGES:
    try:
        importlib.import_module(name)
    except Exception as e:  # noqa: BLE001  (whatever it is, the build has to stop and say so)
        problems.append(f"import {name}: {e!r}")

for name in ABSENT:
    if shutil.which(name):
        problems.append(f"{name} is in the image: {shutil.which(name)}")

# One Python: the CPython 3.14 that uv manages, behind the image's venv. None of Debian's.
if sys.version_info[:2] != (3, 14) or not os.path.realpath(sys.executable).startswith("/usr/local/python/cpython-3.14"):
    problems.append(f"the venv runs on {os.path.realpath(sys.executable)}, {sys.version}")
problems += [f"a system Python: {p}" for p in glob.glob("/usr/bin/python*") + glob.glob("/usr/lib/python3*")
             + glob.glob("/usr/local/bin/python*")]

for folder, _, files in os.walk("/usr"):
    for name in files:
        mode = os.lstat(os.path.join(folder, name)).st_mode
        if stat.S_ISREG(mode) and mode & (stat.S_ISUID | stat.S_ISGID):
            problems.append(f"setuid or setgid: {folder}/{name}")

for path in ("/usr/bin", "/opt/venv/bin", "/opt/config", SITE):
    if os.access(path, os.W_OK):
        problems.append(f"{path} is writable for uid {os.getuid()}")

with open(f"{SITE}/jupyter_server_documents/rooms/yroom_file_api.py") as f:
    if "upstream PR #295" not in f.read():
        problems.append("jupyter-server-documents is not patched (patches/jsd295_hotfix.py)")

with open("/opt/venv/constraints.txt") as f:
    pins = [line.split(";")[0].strip().partition("==") for line in f if "==" in line]
installed = {re.sub(r"[-_.]+", "-", d.name).lower(): d.version for d in importlib.metadata.distributions(path=[SITE])}
problems += [f"constraints.txt: {name} {version}, installed {installed.get(name)}" for name, _, version in pins
             if installed.get(name) != version]
if len(pins) < 100:
    problems.append(f"constraints.txt has {len(pins)} packages")

try:
    locale.setlocale(locale.LC_ALL, "C.UTF-8")
except locale.Error as e:
    problems.append(f"locale C.UTF-8: {e}")

if problems:
    sys.exit("image check failed:\n" + "\n".join(problems))
print(f"{len(linked)} programs and libraries resolve; {len(TOOLS)} tools start; {len(PACKAGES)} packages import")

"""image-check.py: run at the end of the image build, inside the runtime, as the user it runs as. Fails the build unless
every library that each program and each Python extension links resolves, the tools start, the packages import, the patch
is in, everything has its licence with it, and nothing is there that this image claims not to have: that an agent with
commercial terms is among the last is what makes the image one that may be published. tests/image.sh checks the running
container."""
import glob
import importlib
import importlib.metadata
import json
import locale
import mmap
import os
import re
import shutil
import stat
import subprocess
import sys
from concurrent.futures import ThreadPoolExecutor

SITE = "/opt/venv/lib/python3.14/site-packages"
TOOLS = ("awk bash bzip2 cat clear curl diff fd file find git grep gzip hostname jq less opencode openssl pandoc pi ps python "
         "rg sed sh tar typst unzip uv uvx which xz").split()
# These do not know --version.
OTHER_ARGS = {"awk": ["-W", "version"], "bzip2": ["--help"], "clear": ["-V"], "openssl": ["version"], "sh": ["-c", ":"],
              "unzip": ["-v"], "which": ["sh"]}
ABSENT = "apt apt-get dpkg gcc cc make perl node npm npx bun pip pip3 ssh sudo su claude codex copilot".split()
PACKAGES = ("ipykernel jupyter_ai jupyter_ai_acp_client jupyter_app_launcher jupyter_ai_runner.feed_client jupyter_ai_tools jupyter_change_feed "
            "jupyter_janitor jupyter_exporters.office jupyter_exporters.page jupyter_exporters.pdf jupyter_server_documents jupyter_server_mcp jupyterlab jupyterlab_git matplotlib.pyplot "
            "jupyter_server_proxy numpy plotly scipy.linalg").split()

# Agents under commercial terms, by the names of their packages, by what a package says of its licence, and by what is in
# their programs: a program can have another compiled into it, as OpenCode's own release has Anthropic's Agent SDK.
COMMERCIAL_PACKAGES = re.compile(r"(claude-agent-sdk|claude-code|claude-agent-acp|cursor-agent|kiro-cli|github-copilot.*)$")
COMMERCIAL_TERMS = re.compile(r"commercial terms of service|anthropic\.com/legal|License :: Other/Proprietary"
                              r"|^License(-Expression)?: .*(proprietary|UNLICENSED|SEE LICEN[CS]E)", re.IGNORECASE | re.MULTILINE)
COMMERCIAL_BYTES = {b"CLAUDE_AGENT_SDK_VERSION": "Anthropic's Agent SDK", b"Anthropic PBC. All rights reserved": "Anthropic's code",
                    b"@github/copilot-linux": "GitHub Copilot CLI"}
LICENSES = ("README.md bun/LICENSE.md cpython/LICENSE.cpython.txt jupyter-podman/LICENSE opencode/LICENSE opencode/THIRD-PARTY.txt opencode/web/LICENSE "
            "node/LICENSE openwork/LICENSE openwork/LICENSE-EE openwork/THIRD-PARTY.txt openwork/pdfium/pdfium.txt openworker/LICENSE "
            "openworker/THIRD-PARTY.txt openworker/fonts/Inter.txt openworker/logos/lobe-icons.txt openworker/tailwindcss.txt "
            "git/COPYING git/LGPL-2.1 opencode/opentui/FFMPEG-SOURCE.md opencode/opentui/LICENSE-FFMPEG pi/LICENSE pi/THIRD-PARTY.txt "
            "pandoc/COPYRIGHT pi-acp/THIRD-PARTY.txt typst/LICENSE typst/NOTICE uv/LICENSE-MIT").split()
# Python packages that come without their licence's text, and where it is (image/LICENSES.md).
LICENSED_ELSEWHERE = {"fastmcp-slim": "/usr/share/common-licenses/Apache-2.0", "primp": "/usr/share/licenses/openworker/python/primp.txt"}
LICENSED_ELSEWHERE |= dict.fromkeys(("jupyter-ai-runner", "jupyter-change-feed", "jupyter-janitor", "jupyter-exporters"),
                                    "/usr/share/licenses/jupyter-podman/LICENSE")

problems = []


def is_elf(path):
    with open(path, "rb") as f:
        return f.read(4) == b"\x7fELF"


def unresolved(path):
    run = subprocess.run([loader, "--list", path], capture_output=True, text=True)
    return [] if run.returncode == 0 else [f"{path}: {(run.stderr or run.stdout).strip()}"]


def starts(tool):
    run = subprocess.run([tool, *OTHER_ARGS.get(tool, ["--version"])], capture_output=True, text=True, timeout=60)
    return [] if run.returncode == 0 else [f"{tool} does not start: {(run.stderr or run.stdout).strip()[:300]}"]


def commercial_code(path):
    if os.path.islink(path) or not os.path.isfile(path) or os.path.getsize(path) == 0:
        return []
    with open(path, "rb") as f, mmap.mmap(f.fileno(), 0, access=mmap.ACCESS_READ) as data:
        return [f"{path} contains {what}" for mark, what in COMMERCIAL_BYTES.items() if data.find(mark) >= 0]


def commercial_npm_package(path):
    with open(path, encoding="utf-8") as f:
        try:
            package = json.load(f)
        except ValueError:
            return []
    licence = str(package.get("license") or "") if isinstance(package, dict) else ""
    return [f"{path}: licence {licence!r}"] if re.match(r"UNLICENSED|SEE LICEN[CS]E IN", licence) else []


loader = glob.glob("/usr/lib/*-linux-gnu/ld-linux-*.so.*")[0]
linked = [p for p in glob.glob("/usr/bin/*") + glob.glob("/usr/local/bin/*") + glob.glob("/usr/lib/git-core/*")
          if os.path.isfile(p) and is_elf(p)]
linked.remove("/usr/local/bin/pandoc")  # has every library in it, and the loader crashes on such a program
linked += ["/opt/pi/pi", "/opt/node/bin/node"]
linked += [p for p in glob.glob("/opt/openworker/lib/**/*.so*", recursive=True) if os.path.isfile(p) and is_elf(p)]
linked += [p for p in glob.glob(f"{SITE}/**/*.so*", recursive=True) if os.path.isfile(p) and is_elf(p)]
# That this check can fail: Pi's clipboard module for X11, whose library is not here, on purpose.
if not unresolved(glob.glob("/opt/pi/native/linux/prebuilds/*/linux-platform-x11.node")[0]):
    problems.append("the check of the libraries finds nothing wrong where something is")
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

for dist in importlib.metadata.distributions(path=[SITE, SITE.replace("/venv/", "/openworker/")]):
    name = re.sub(r"[-_.]+", "-", dist.name).lower()
    if COMMERCIAL_PACKAGES.match(name) or COMMERCIAL_TERMS.search(dist.read_text("METADATA") or ""):
        problems.append(f"a package under commercial terms: {name} {dist.version}")
    texts = [f for f in dist.files or [] if re.search(r"licen[cs]e|copying|notice", str(f), re.IGNORECASE) and f.suffix not in (".py", ".pyc")]
    if not any(os.path.isfile(dist.locate_file(f)) for f in texts) and not os.path.isfile(LICENSED_ELSEWHERE.get(name, "")):
        problems.append(f"a package without its licence: {name} {dist.version}")
image_files = [os.path.join(folder, name) for root in ("/opt", "/usr") for folder, _, names in os.walk(root) for name in names]
with ThreadPoolExecutor() as pool:
    for found in pool.map(commercial_code, image_files):
        problems += found
    for found in pool.map(commercial_npm_package, [p for p in image_files if p.endswith("/package.json")]):
        problems += found

# Every part goes with its licence. Debian's packages have it in a file of their own, or through a link to another's.
problems += [f"no licence: /usr/share/licenses/{name}" for name in LICENSES
             if not os.path.isfile(f"/usr/share/licenses/{name}") or os.path.getsize(f"/usr/share/licenses/{name}") == 0]
problems += [f"no copyright file: {name}" for name in os.listdir("/var/lib/dpkg/status.d")
             if not name.endswith(".md5sums") and not os.path.isfile(f"/usr/share/doc/{name}/copyright")]

for name in ABSENT:
    if shutil.which(name):
        problems.append(f"{name} is in the image: {shutil.which(name)}")

# One Python: the CPython 3.14 that uv manages, behind the image's venv. None of Debian's.
if sys.version_info[:2] != (3, 14) or not os.path.realpath(sys.executable).startswith("/usr/local/python/cpython-3.14"):
    problems.append(f"the venv runs on {os.path.realpath(sys.executable)}, {sys.version}")
problems += [f"a system Python: {p}" for p in glob.glob("/usr/bin/python*") + glob.glob("/usr/lib/python3*")
             + glob.glob("/usr/local/bin/python*")]

for path in image_files:
    mode = os.lstat(path).st_mode
    if stat.S_ISREG(mode) and mode & (stat.S_ISUID | stat.S_ISGID):
        problems.append(f"setuid or setgid: {path}")
    if not stat.S_ISLNK(mode) and mode & (stat.S_IWGRP | stat.S_IWOTH):
        problems.append(f"writable for others than its owner: {path}")
    if not stat.S_ISLNK(mode) and not os.access(path, os.R_OK):
        problems.append(f"not readable for uid {os.getuid()}: {path}")

for path in ("/usr/bin", "/opt/venv/bin", "/opt/config", SITE):
    if os.access(path, os.W_OK):
        problems.append(f"{path} is writable for uid {os.getuid()}")

# .trivyignore-image says that this version has them fixed.
curl = subprocess.run(["curl", "--version"], capture_output=True, text=True).stdout.split()[1]
if tuple(int(part) for part in curl.split(".")[:2]) < (8, 23):
    problems.append(f"curl is {curl}, older than the 8.23 that .trivyignore-image counts on")

with open(f"{SITE}/jupyter_server_documents/rooms/yroom_file_api.py") as f:
    if "upstream PR #295" not in f.read():
        problems.append("jupyter-server-documents is not patched (patches/jsd295_hotfix.py)")

# nbconvert takes the first exporter of a name that it finds: there has to be one of them. A new one may need what is not here.
exporters = sorted(e.name for e in importlib.metadata.entry_points(group="nbconvert.exporters"))
if exporters != ["asciidoc", "custom", "docx", "html", "latex", "markdown", "notebook", "odt", "pdf", "python", "rst", "script", "slides"]:
    problems.append(f"nbconvert's exporters are {exporters}")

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
print(f"{len(linked)} programs and libraries resolve; {len(TOOLS)} tools start; {len(PACKAGES)} packages import; "
      f"no commercial agent code in {len(image_files)} files")

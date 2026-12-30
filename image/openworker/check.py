"""Run in the build: starts OpenWorker as the container does (serve.py) and fails unless the page, the interface and the
server fit together, so that a new version that is made otherwise stops the build."""

import os
import re
import subprocess
import sys
import tempfile
import time
import urllib.error
import urllib.request
from pathlib import Path

from websockets.sync.client import connect

PORT, TOKEN = "18765", "only-for-this-check"
HERE = Path("/opt/openworker")


def get(path, **headers):
    request = urllib.request.Request(f"http://127.0.0.1:{PORT}{path}", headers=headers)
    try:
        with urllib.request.urlopen(request, timeout=10) as answer:
            return answer.status, answer.read().decode()
    except urllib.error.HTTPError as error:
        return error.code, ""


pictures = "import serve; from coworker.providers.capabilities import capabilities_for as c; assert c('x').vision and not c('y').vision"
subprocess.run([sys.executable, "-c", pictures], cwd=HERE, env={**os.environ, "COWORKER_IMAGE_MODELS": '["x"]'}, check=True)
scripts = "".join(p.read_text() for p in (HERE / "gui/assets").glob("*.js"))
with tempfile.TemporaryDirectory() as home:
    server = subprocess.Popen(
        [sys.executable, HERE / "serve.py", "--host", "127.0.0.1", "--port", PORT, "--cwd", home],
        env={**os.environ, "HOME": home, "COWORKER_API_TOKEN": TOKEN})
    try:
        for _ in range(120):
            try:
                page = get("/")[1]
                break
            except OSError:
                time.sleep(0.25)
        else:
            sys.exit("OpenWorker does not start")
        for name in re.findall(r"__COWORKER_\w+__(?= =)|coworker:[\w:-]+", page):
            assert name in scripts, f"the interface does not know {name}"
        assert page.count(TOKEN) == 1, "the page does not have the token"
        script = re.search(r'src="\./(assets/[^"]+\.js)"', page)
        assert script and get("/" + script[1])[0] == 200, "the interface's script is not served"
        assert get("/v1/settings")[0] == 401, "the server answers without the token"
        assert get("/v1/settings", **{"X-OpenWorker-Token": TOKEN})[0] == 200, "the server does not take the token"
        with connect(f"ws://127.0.0.1:{PORT}/ws/events", origin="http://localhost", subprotocols=["openworker", TOKEN]):
            pass
    finally:
        server.terminate()
        server.wait(20)
print("OpenWorker: the page, the interface and the server fit together")

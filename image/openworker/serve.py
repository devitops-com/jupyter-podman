"""OpenWorker's server, with its interface beside it on one port: its desktop app has the two in one window, and the server
alone has no page. As that app does, the page tells the interface where the server is, and gives it the token that the server
wants with every request (surfaces/gui/src/api.ts of its source). The address is that of the page: behind
jupyter-server-proxy it has a prefix."""

import json
import os
from pathlib import Path

from coworker.providers import live_models
from coworker.server import run
from starlette.applications import Starlette
from starlette.responses import HTMLResponse
from starlette.routing import Mount, Route
from starlette.staticfiles import StaticFiles

GUI = Path(__file__).parent / "gui"
SETUP = """<script>
globalThis.__COWORKER_HTTP__ = new URL(".", location.href).href.slice(0, -1);
globalThis.__COWORKER_WS__ = globalThis.__COWORKER_HTTP__.replace("http", "ws");
globalThis.__COWORKER_API_TOKEN__ = %s;
// Beside a notebook there is no room for the list of sessions: it opens with a click.
if (innerWidth < 900) localStorage["coworker:nav-collapsed:v1"] ??= "1";
</script>"""
# The page may load from, and send to, this server alone: it shows what a model writes, and has JupyterLab's own address.
POLICY = ("default-src 'self'; script-src 'self' 'unsafe-inline'; style-src 'self' 'unsafe-inline'; img-src 'self' data: blob:; "
          "font-src 'self' data:; frame-src 'self' blob:; object-src 'none'; base-uri 'none'; form-action 'none'; "
          "frame-ancestors 'self'")

# OpenWorker takes a model that it does not know for one that reads no pictures, and puts a line of text in their place. No
# setting changes that, and its own file of what it knows about models it writes anew. So the models of which the model
# server says that they do (config/web-agents/openworker.sh) are added to what it knows.
PICTURE_MODELS = frozenset(json.loads(os.environ.get("COWORKER_IMAGE_MODELS") or "[]"))
known_facts = live_models.facts_for


def facts_for(model):
    return ({"vision": True} if model in PICTURE_MODELS else {}) | known_facts(model)


live_models.facts_for = facts_for
build_api = run.build_app


def build_app(*args):
    api = build_api(*args)
    # The server has read it by now: the commands that the agent runs do not get it with their environment.
    token = os.environ.pop("COWORKER_API_TOKEN", "")
    html = (GUI / "index.html").read_text().replace("<head>", "<head>" + SETUP % json.dumps(token), 1)

    def index(request):
        return HTMLResponse(html, headers={"Cache-Control": "no-store", "Content-Security-Policy": POLICY})

    interface = Starlette(routes=[Route("/", index), Mount("/assets", StaticFiles(directory=GUI / "assets"))])

    async def app(scope, receive, send):
        ours = scope["type"] == "http" and (scope["path"] == "/" or scope["path"].startswith("/assets/"))
        await (interface if ours else api)(scope, receive, send)

    return app


# main() reads the arguments, makes the server with build_app and runs it.
run.build_app = build_app
if __name__ == "__main__":
    run.main()

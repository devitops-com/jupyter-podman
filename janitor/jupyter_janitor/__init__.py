"""jupyter_janitor — operational levers for JSD room lifecycle.

Jupyter Server Documents exposes no room management over REST: the
collaboration route is websocket-only and room deletion has no endpoint, so a
wedged room could historically only be cleared by restarting the server
process (losing every terminal with it). This extension adds the missing
operational levers:

    GET  /api/janitor/                 list document rooms (id, path, unsaved)
    POST /api/janitor/rooms/<id>/free  graceful free of one room (save + stop, kernel reconnected)
    POST /api/janitor/rooms/free-all   free every document room

Sessions and kernels keep using the standard /api/sessions and /api/kernels
routes; this extension covers only what JSD does not expose.

Every route asks for the server's login, and a POST from a browser session for
the X-XSRFToken header as well, as Jupyter Server's own API does.

Enable it with::

    c.ServerApp.jpserver_extensions = {"jupyter_janitor": True}
"""
from __future__ import annotations

from .janitor import JanitorExtension

__version__ = "0.1.0"

_janitor: JanitorExtension | None = None


def _jupyter_server_extension_points():
    return [{"module": "jupyter_janitor"}]


def _load_jupyter_server_extension(serverapp):
    """Called by Jupyter when the extension is enabled."""
    global _janitor
    serverapp.log.info("jupyter_janitor: loading")
    _janitor = JanitorExtension(serverapp)
    _janitor.register(serverapp)
    # Stash on the app so tests / other code can reach it.
    serverapp.janitor = _janitor


def _unload_jupyter_server_extension(serverapp):
    global _janitor
    _janitor = None
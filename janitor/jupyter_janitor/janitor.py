"""Room-management handlers for jupyter_janitor (see ``__init__.py``).

Only the YRoom manager is touched: listing is read-only, freeing goes through
JSD's own ``delete_room`` (stop the room, apply remaining updates, save the
final content, pop it from the manager) so a freed room never loses data that
the autosave loop has not persisted yet.
"""
from __future__ import annotations

import tornado
from jupyter_server.base.handlers import APIHandler


def _xsrf_failed(handler: APIHandler) -> bool:
    """Cookie-session POSTs must echo the cookie in ``X-XSRFToken``.

    Header/token auth carries no cookie, so there is nothing to forge there.
    """
    cookie = handler.get_cookie("_xsrf")
    if not cookie:
        return False
    return handler.get_header("X-XSRFToken") != cookie


class JanitorStatusHandler(APIHandler):
    """GET /api/janitor/ — what the server thinks rooms exist."""

    def get(self):
        manager = self.settings.get("yroom_manager")
        rooms = []
        if manager is not None:
            for room in manager.list_document_rooms():
                file_api = getattr(room, "file_api", None)
                rooms.append({
                    "id": room.room_id,
                    # Best effort: the path JSD resolved for this room.
                    "path": getattr(file_api, "_last_path", None),
                })
        self.set_header("Content-Type", "application/json")
        self.finish({
            "rooms": rooms,
            "sessions": "/api/sessions",
            "kernels": "/api/kernels",
        })


class JanitorFreeRoomHandler(APIHandler):
    """POST /api/janitor/rooms/<room_id>/free — free one room."""

    async def post(self, room_id: str):
        if _xsrf_failed(self):
            raise tornado.web.HTTPError(403, "missing or mismatched X-XSRFToken")
        manager = self.settings.get("yroom_manager")
        if manager is None:
            raise tornado.web.HTTPError(503, "yroom_manager not available")
        freed = await manager.delete_room(room_id)
        self.set_header("Content-Type", "application/json")
        self.finish({"room_id": room_id, "freed": bool(freed)})


class JanitorFreeAllHandler(APIHandler):
    """POST /api/janitor/rooms/free-all — free every document room.

    The restart-free recovery lever for wedged room state: connected clients
    get their websockets closed (1001) and reconnect to a freshly created
    room.
    """

    async def post(self):
        if _xsrf_failed(self):
            raise tornado.web.HTTPError(403, "missing or mismatched X-XSRFToken")
        manager = self.settings.get("yroom_manager")
        if manager is None:
            raise tornado.web.HTTPError(503, "yroom_manager not available")
        freed = {}
        for room in list(manager.list_document_rooms()):
            freed[room.room_id] = bool(await manager.delete_room(room.room_id))
        self.set_header("Content-Type", "application/json")
        self.finish({"freed": freed})


class JanitorExtension:
    """Wires the janitor routes into the server web app."""

    def __init__(self, serverapp):
        self.serverapp = serverapp

    def register(self, serverapp) -> None:
        serverapp.web_app.add_handlers(".*$", [
            (r"/api/janitor/", JanitorStatusHandler),
            (r"/api/janitor/rooms/free-all", JanitorFreeAllHandler),
            (r"/api/janitor/rooms/([^/]+)/free", JanitorFreeRoomHandler),
        ])
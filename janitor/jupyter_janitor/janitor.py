"""Room-management handlers for jupyter_janitor (see ``__init__.py``).

Listing is read-only. Freeing goes through JSD's own ``delete_room`` (stop the
room, apply remaining updates, save the final content, pop it from the
manager), and does the two things around it that JSD leaves out: a room whose
content cannot be saved is kept, and the notebook's kernel is connected to the
new room, without which every Run in the reopened notebook is refused.
"""
from __future__ import annotations

import asyncio

from jupyter_server.base.handlers import APIHandler
from tornado import web


class JanitorHandler(APIHandler):
    """What the routes share."""

    @property
    def room_manager(self):
        manager = self.settings.get("yroom_manager")
        if manager is None:
            raise web.HTTPError(503, "yroom_manager not available")
        return manager

    async def free(self, room) -> str:
        """Free one room: ``freed``, ``unsaved`` (kept, as it cannot be saved) or ``failed`` (see the server's log)."""
        file_api, document = room.file_api, room._jupyter_ydoc
        if file_api is not None and document is not None and file_api.has_unsaved_changes:
            await file_api.save(document)  # logs an error, and leaves the flag up, instead of raising
            if file_api.has_unsaved_changes:
                return "unsaved"
        if not await self.room_manager.delete_room(room.room_id):
            return "failed"
        await self._connect_kernels(room.room_id)
        return "freed"

    async def _connect_kernels(self, room_id: str) -> None:
        """Connect the kernels of the room's sessions to the room that takes its place."""
        sessions = self.session_manager
        for session_id in [s for s, r in getattr(sessions, "_room_ids", {}).items() if r == room_id]:
            session = await sessions.get_session(session_id=session_id)
            await sessions.update_session(session_id, kernel_id=session["kernel"]["id"])
            # As create_session() does it: the next free has to let go of the kernel again.
            new_room = sessions.get_yroom(session_id)
            new_room.add_stop_callback(lambda room=new_room: asyncio.create_task(room.disconnect_kernel()))


class JanitorStatusHandler(JanitorHandler):
    """GET /api/janitor/ — what the server thinks rooms exist."""

    @web.authenticated
    def get(self):
        rooms = []
        for room in self.room_manager.list_document_rooms():
            file_api = getattr(room, "file_api", None)
            rooms.append({
                "id": room.room_id,
                # Best effort: the path JSD resolved for this room.
                "path": getattr(file_api, "_last_path", None),
                "unsaved": bool(getattr(file_api, "has_unsaved_changes", False)),
            })
        self.finish({
            "rooms": rooms,
            "sessions": "/api/sessions",
            "kernels": "/api/kernels",
        })


class JanitorFreeRoomHandler(JanitorHandler):
    """POST /api/janitor/rooms/<room_id>/free — free one room."""

    @web.authenticated
    async def post(self, room_id: str):
        room = next((r for r in self.room_manager.list_document_rooms() if r.room_id == room_id), None)
        if room is None:
            raise web.HTTPError(404, f"no room {room_id}")
        result = await self.free(room)
        if result == "unsaved":
            raise web.HTTPError(409, "the document has changes that cannot be saved: kept (the server's log says why)")
        if result == "failed":
            raise web.HTTPError(500, "the room could not be freed: the server's log says why")
        self.finish({"room_id": room_id, "freed": True})


class JanitorFreeAllHandler(JanitorHandler):
    """POST /api/janitor/rooms/free-all — free every document room.

    The restart-free recovery lever for wedged room state: connected clients
    get their websockets closed (1001) and reconnect to a freshly created
    room.
    """

    @web.authenticated
    async def post(self):
        results = {room.room_id: await self.free(room) for room in self.room_manager.list_document_rooms()}
        self.finish({"rooms": results})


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

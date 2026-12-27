"""Hotfix for jupyter-server-documents 0.3.3: upstream PR #295 (issue #268).

0.3.3 (the latest release) crashes `YRoomFileAPI.stop()` with
`AttributeError: 'YRoomFileAPI' object has no attribute '_watch_file_task'`
when a room is freed before its initial content load started the watch-file
task. The crash aborts `YRoomManager.delete_room`, leaking the room. The same
stop path also raises an unretrieved `RuntimeError` from `Awareness.stop()`
on rooms that never finished starting. PR #295 (open, unmerged, unreleased)
fixes both. This script applies the PR's two source hunks to the installed
package at image build time.

It is idempotent and fails loudly if the anchors drift, so a future release
that changes (or fixes) these lines can never be silently half-patched.
Delete this step once a jupyter_server_documents release includes the PR.
"""

from pathlib import Path

BASE = Path("/opt/venv/lib/python3.14/site-packages/jupyter_server_documents/rooms")
FILE_API = BASE / "yroom_file_api.py"
ROOM = BASE / "yroom.py"

file_api_old = "        self._is_writable = True\n"
file_api_new = (
    "        self._is_writable = True\n"
    "        # Hotfix (upstream PR #295 / issue #268): initialize in __init__ so\n"
    "        # stop() is safe when a room is freed before _load_content started\n"
    "        # the watch-file task.\n"
    "        self._watch_file_task = None\n"
)

room_old = (
    "        # Stop awareness heartbeat\n"
    "        asyncio.create_task(self._awareness.stop())\n"
)
room_new = (
    "        # Stop awareness heartbeat (hotfix upstream PR #295: a room that\n"
    "        # never finished starting has awareness unstarted, and its stop()\n"
    "        # raises RuntimeError as an unretrieved task exception).\n"
    "        async def _stop_awareness() -> None:\n"
    "            try:\n"
    "                await self._awareness.stop()\n"
    "            except RuntimeError:\n"
    "                pass\n"
    "        asyncio.create_task(_stop_awareness())\n"
)


def apply(path: Path, old: str, new: str) -> None:
    src = path.read_text()
    if new in src:
        print(f"already patched: {path.name}")
        return
    count = src.count(old)
    if count != 1:
        raise SystemExit(
            f"anchor for {path.name} found {count} times, expected 1 — upstream "
            "layout drifted; update this hotfix before rebuilding"
        )
    path.write_text(src.replace(old, new))
    print(f"patched: {path.name}")


apply(FILE_API, file_api_old, file_api_new)
apply(ROOM, room_old, room_new)
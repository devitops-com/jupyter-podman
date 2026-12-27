"""Push-based notebook change feed.

Watches Jupyter Server Documents (JSD) ``YRoom``s for notebook changes and
republishes them to a unix-domain socket. The agent harness subscribes and
reacts within ~1 ms — no polling loop, no idle CPU.

Why this meets the "<=10 ms detection, no CPU hog" constraint
-------------------------------------------------------------
Polling cannot satisfy both constraints: detecting a change within 10 ms would
require polling at >=100 Hz, and every poll reads notebook state (a YDoc get +
JSON parse, or a frontend round-trip) — that is exactly the CPU hogging we must
avoid, and it is pure waste when nothing changed. Polling cheaply (1-10 Hz)
instead gives 100 ms-1 s detection, blowing the 10 ms target.

Push does satisfy both. ``YRoom.observe_jupyter_ydoc`` fires a callback
*synchronously inside the server process* the instant a CRDT update lands
(researcher keystroke -> websocket -> YDoc apply -> observer). That is
in-process, sub-millisecond, and event-driven: the callback only runs on a real
update, so idle CPU is zero.

Design
------
* The observer only enqueues a tiny event onto a thread-safe queue (microseconds)
  and never touches the socket inline, so it stays off the CRDT critical path.
* A dedicated sender thread drains the queue and broadcasts JSON-lines to every
  connected harness. With no client connected, events are dropped so the queue
  cannot grow without bound.
* Threaded (not asyncio) so it is robust regardless of which thread applies the
  YDoc update.
"""
from __future__ import annotations

import json
import os
import queue
import socket
import threading
import time

DEFAULT_SOCKET = os.environ.get(
    "JUPYTER_CHANGE_FEED_SOCKET", "/tmp/jupyter-ai-runner-feed.sock"
)

# JSD YDoc shared-type keys that represent real notebook changes. ``state``
# (cursor / selection) is intentionally ignored to avoid per-keystroke noise;
# ``cells`` covers both source edits and execution outputs.
WATCHED_KEYS = ("cells", "metadata")


class ChangeFeed:
    """Observes notebook YDoc rooms and pushes change events to a socket."""

    def __init__(self, serverapp, socket_path: str | None = None):
        self.serverapp = serverapp
        self.socket_path = socket_path or DEFAULT_SOCKET
        self.settings = serverapp.web_app.settings
        # JSD publishes its room manager here (see jupyter_server_documents/app.py).
        self.yroom_manager = self.settings.get("yroom_manager")
        self._events: "queue.Queue[dict]" = queue.Queue()
        self._clients: list[socket.socket] = []
        self._clients_lock = threading.Lock()
        self._observer_ids: dict[str, str] = {}
        self._running = False
        self._wrapped = False
        self._listener: socket.socket | None = None
        self._threads: list[threading.Thread] = []
        self.stats = {"published": 0, "dropped_no_client": 0}

    # ------------------------------------------------------------------ life
    def start(self) -> None:
        self._running = True
        self._start_socket_server()
        self._ensure_manager()
        self.serverapp.log.info(
            "change_feed: push change feed listening on %s", self.socket_path
        )

    def _ensure_manager(self) -> None:
        """Acquire JSD's ``yroom_manager`` and begin observing notebook rooms.

        JSD populates ``web_app.settings['yroom_manager']`` during its own
        ``initialize_settings``. Server extensions initialize in ALPHABETICAL
        order, and ``jupyter_change_feed`` sorts before ``jupyter_server_documents``,
        so the manager is not present yet when this extension loads. Rather than
        give up (or impose a fragile load order), retry on a bounded schedule.

        This retry is a ONE-TIME startup race resolution (~0.5 s here), not a
        steady-state poll: change detection itself is push-based (YDoc observers)
        and runs without any loop once adopted.
        """
        mgr = self.settings.get("yroom_manager")
        if mgr is not None:
            self._adopt(mgr)
            return

        def _retry() -> None:
            for _ in range(120):  # up to ~60 s, startup only
                time.sleep(0.5)
                if not self._running:
                    return
                mgr = self.settings.get("yroom_manager")
                if mgr is not None:
                    self._adopt(mgr)
                    return
            self.serverapp.log.warning(
                "change_feed: yroom_manager never appeared — is "
                "jupyter_server_documents (JSD) enabled? Change detection is "
                "INACTIVE."
            )

        threading.Thread(target=_retry, daemon=True, name="feed-manager").start()

    def _adopt(self, mgr) -> None:
        if self._wrapped:
            return
        self.yroom_manager = mgr
        self._wrap_create_room()
        self._observe_existing_rooms()
        self._wrapped = True
        self.serverapp.log.info(
            "change_feed: yroom_manager acquired; observing notebook rooms"
        )

    def stop(self) -> None:
        self._running = False
        for t in self._threads:
            t.join(timeout=1.0)
        if self._listener is not None:
            try:
                self._listener.close()
            except OSError:
                pass
        with self._clients_lock:
            for c in self._clients:
                try:
                    c.close()
                except OSError:
                    pass
            self._clients.clear()
        try:
            os.unlink(self.socket_path)
        except FileNotFoundError:
            pass

    # ------------------------------------------------------ JSD observation
    def _wrap_create_room(self) -> None:
        """Wrap ``YRoomManager.create_room`` so every new notebook room is
        observed the moment it is created (rooms are lazy — created when a
        client opens the document)."""
        mgr = self.yroom_manager
        outer = self
        original_create = mgr.create_room

        def create_room(room_id, **kwargs):
            room = original_create(room_id, **kwargs)
            try:
                outer._observe_room(room)
            except Exception as exc:  # defensive: never break room creation
                outer.serverapp.log.warning("change_feed: observe failed: %s", exc)
            return room

        mgr.create_room = create_room

    def _observe_existing_rooms(self) -> None:
        rooms = getattr(self.yroom_manager, "_rooms_by_id", {})
        for room in list(rooms.values()):
            self._observe_room(room)

    def _observe_room(self, room) -> None:
        room_id = getattr(room, "room_id", "") or ""
        if not room_id.startswith("json:notebook:"):
            return
        # observe_jupyter_ydoc multiplexes observers (JupyterYDoc allows only one
        # direct observer, so we must go through this API). Capture `room` in the
        # closure via a default arg.
        observer_id = room.observe_jupyter_ydoc(
            lambda key, event, _room=room: self._on_update(_room, key, event)
        )
        self._observer_ids[room_id] = observer_id
        self.serverapp.log.info("change_feed: observing %s", room_id)

    def _on_update(self, room, key: str, event) -> None:
        """Synchronous observer callback — runs on the CRDT update. Keep it tiny."""
        if key not in WATCHED_KEYS:
            return
        path = None
        try:
            # room.file_api.get_path() resolves file_id -> current path.
            path = room.file_api.get_path()
        except Exception:
            path = None
        self._events.put(
            {
                "room_id": room.room_id,
                "path": path,
                "key": key,
                "ts_ns": time.time_ns(),
            }
        )

    # --------------------------------------------------- unix socket server
    def _start_socket_server(self) -> None:
        try:
            os.unlink(self.socket_path)
        except FileNotFoundError:
            pass
        listener = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        listener.bind(self.socket_path)
        listener.listen(16)
        listener.settimeout(1.0)  # so the accept loop can check _running
        self._listener = listener

        accept_t = threading.Thread(target=self._accept_loop, daemon=True, name="feed-accept")
        send_t = threading.Thread(target=self._send_loop, daemon=True, name="feed-send")
        accept_t.start()
        send_t.start()
        self._threads = [accept_t, send_t]

    def _accept_loop(self) -> None:
        while self._running:
            try:
                conn, _ = self._listener.accept()
            except (TimeoutError, socket.timeout):
                continue
            except OSError:
                break
            with self._clients_lock:
                self._clients.append(conn)
            self.serverapp.log.debug("change_feed: harness connected")

    def _send_loop(self) -> None:
        while self._running:
            try:
                ev = self._events.get(timeout=0.5)
            except queue.Empty:
                continue
            line = (json.dumps(ev) + "\n").encode()
            with self._clients_lock:
                clients = list(self._clients)
            if not clients:
                # No subscriber yet: drop rather than grow the queue unbounded.
                self.stats["dropped_no_client"] += 1
                continue
            dead: list[socket.socket] = []
            for c in clients:
                try:
                    c.sendall(line)
                    self.stats["published"] += 1
                except OSError:
                    dead.append(c)
            if dead:
                with self._clients_lock:
                    for c in dead:
                        if c in self._clients:
                            self._clients.remove(c)
                            try:
                                c.close()
                            except OSError:
                                pass
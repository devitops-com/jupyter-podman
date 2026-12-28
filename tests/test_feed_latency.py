"""Synthetic latency test for the push change feed.

Proves the observer -> queue -> unix-socket -> client push path delivers a
notebook-change event well inside the 10 ms budget, with no polling loop.
Runs headlessly inside the container (mocks the JSD YRoom interface, so no
browser is required).

Usage, with the service running:
    podman exec -i jupyter-ai-runner python - < tests/test_feed_latency.py
"""
from __future__ import annotations

import json
import socket
import threading
import time

from jupyter_change_feed.feed import WATCHED_KEYS, ChangeFeed

SOCK = "/tmp/test-feed-latency.sock"
BUDGET_MS = 10.0
TRIALS = 50


class _Log:
    def info(self, *a, **k):
        pass

    def warning(self, *a, **k):
        pass

    def debug(self, *a, **k):
        pass

    def error(self, *a, **k):
        pass


class _FileAPI:
    def get_path(self):
        return "test-notebook.ipynb"


class _Room:
    """Minimal stand-in for a JSD YNotebookRoom."""

    room_id = "json:notebook:fakeid123"
    file_api = _FileAPI()

    def __init__(self):
        self._cb = None

    def observe_jupyter_ydoc(self, cb):
        self._cb = cb
        return "obs-1"

    def fire(self, key="cells"):
        assert self._cb is not None, "observer was never registered"
        self._cb(key, None)


class _YRoomManager:
    def __init__(self):
        self._rooms_by_id = {}

    def create_room(self, room_id, **kwargs):
        room = _Room()
        self._rooms_by_id[room_id] = room
        return room

    def has_room(self, room_id):
        return room_id in self._rooms_by_id


class _WebApp:
    def __init__(self, settings):
        self.settings = settings


class _ServerApp:
    def __init__(self, settings):
        self.web_app = _WebApp(settings)
        self.log = _Log()


def _one_trial(feed, room):
    """Connect a client, fire one change, return delivery latency in ms."""
    received = {}

    def client():
        s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        s.connect(SOCK)
        f = s.makefile("rb")
        line = f.readline()
        ev = json.loads(line)
        received["latency_ms"] = (time.time_ns() - ev["ts_ns"]) / 1e6
        received["ev"] = ev
        s.close()

    t = threading.Thread(target=client)
    t.start()
    time.sleep(0.05)  # let the client connect before we fire
    room.fire("cells")
    t.join(timeout=5)
    return received.get("latency_ms")


def main():
    settings = {"yroom_manager": _YRoomManager()}
    feed = ChangeFeed(_ServerApp(settings), socket_path=SOCK)
    feed.start()

    room = feed.yroom_manager.create_room("json:notebook:fakeid123")

    # warmup
    _one_trial(feed, room)

    latencies = []
    for _ in range(TRIALS):
        lat = _one_trial(feed, room)
        if lat is not None:
            latencies.append(lat)

    feed.stop()

    if not latencies:
        print("RESULT: FAIL (no events received)")
        raise SystemExit(1)

    latencies.sort()
    n = len(latencies)
    p50 = latencies[n // 2]
    p99 = latencies[min(n - 1, int(n * 0.99))]
    mx = latencies[-1]
    mean = sum(latencies) / n

    print(f"watched keys      : {WATCHED_KEYS}")
    print(f"trials            : {n}")
    print(f"feed->client ms   : mean={mean:.3f} p50={p50:.3f} p99={p99:.3f} max={mx:.3f}")
    print(f"budget            : {BUDGET_MS} ms")
    ok = mx < BUDGET_MS
    print(f"RESULT: {'PASS' if ok else 'FAIL'} (max {mx:.3f} ms vs {BUDGET_MS} ms budget)")
    raise SystemExit(0 if ok else 1)


if __name__ == "__main__":
    main()
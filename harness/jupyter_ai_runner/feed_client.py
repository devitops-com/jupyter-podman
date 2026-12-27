"""Async client for the change-feed unix socket.

Connects to the socket published by the ``jupyter_change_feed`` server
extension and yields change events as they arrive (push, no polling).
"""
from __future__ import annotations

import asyncio
import json


class FeedClient:
    """Subscribes to the push change feed over a unix-domain socket."""

    def __init__(self, path: str):
        self.path = path
        self._queue: asyncio.Queue = asyncio.Queue()
        self._reader_task: asyncio.Task | None = None
        self._reader: asyncio.StreamReader | None = None
        self._writer: asyncio.StreamWriter | None = None

    async def connect(self, retries: int = 120, delay: float = 0.5) -> None:
        """Connect, retrying while Jupyter is still starting up."""
        last_exc: Exception | None = None
        for _ in range(retries):
            try:
                self._reader, self._writer = await asyncio.open_unix_connection(
                    self.path
                )
                break
            except (FileNotFoundError, ConnectionRefusedError, OSError) as exc:
                last_exc = exc
                await asyncio.sleep(delay)
        else:
            raise ConnectionError(
                f"could not connect to change feed at {self.path}: {last_exc}"
            )
        self._reader_task = asyncio.create_task(self._read_loop())

    async def _read_loop(self) -> None:
        try:
            while True:
                line = await self._reader.readline()
                if not line:  # EOF: server closed the socket
                    break
                try:
                    ev = json.loads(line)
                except json.JSONDecodeError:
                    continue
                await self._queue.put(ev)
        except asyncio.CancelledError:
            raise
        except Exception:
            pass
        finally:
            # Sentinel so get() unblocks if the feed closes.
            await self._queue.put(None)

    async def get(self):
        """Return the next change event, or ``None`` if the feed closed."""
        return await self._queue.get()

    async def close(self) -> None:
        if self._reader_task is not None:
            self._reader_task.cancel()
            try:
                await self._reader_task
            except (asyncio.CancelledError, Exception):
                pass
        if self._writer is not None:
            try:
                self._writer.close()
            except Exception:
                pass
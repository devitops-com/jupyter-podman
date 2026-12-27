"""jupyter_change_feed — push-based notebook change detector.

A Jupyter server extension that observes the live Jupyter Server Documents
(JSD) YDoc rooms and republishes every notebook change to a unix-domain
socket, so the agent harness reacts in <=10 ms with zero polling and zero
idle CPU.

Enable it with::

    c.ServerApp.jpserver_extensions = {"jupyter_change_feed": True}
"""
from __future__ import annotations

from .feed import ChangeFeed

__version__ = "0.1.0"

_feed: ChangeFeed | None = None


def _jupyter_server_extension_points():
    return [{"module": "jupyter_change_feed"}]


def _load_jupyter_server_extension(serverapp):
    """Called by Jupyter when the extension is enabled."""
    global _feed
    serverapp.log.info("jupyter_change_feed: loading")
    _feed = ChangeFeed(serverapp)
    _feed.start()
    # Stash on the app so tests / other code can reach it.
    serverapp.change_feed = _feed


def _unload_jupyter_server_extension(serverapp):
    global _feed
    if _feed is not None:
        _feed.stop()
        _feed = None
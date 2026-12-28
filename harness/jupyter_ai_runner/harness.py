"""Agent harness: Claude Agent SDK REPL + push change-feed injection.

Owns the agent loop (``claude_agent_sdk.ClaudeSDKClient``), talks to the
basalt backend (qwen4 via ``ANTHROPIC_BASE_URL``), drives JupyterLab through
the ``jupyter`` MCP server, subscribes to the push change feed, and injects
researcher notebook edits into the agent's context as they happen (<=10 ms
detection). The researcher converses with the agent in this REPL and watches /
takes over the notebook in JupyterLab (browser).

API usage here is taken from the installed ``claude-agent-sdk`` (0.2.x):
``ClaudeSDKClient.connect/query/receive_messages/interrupt``,
``ClaudeAgentOptions(mcp_servers=..., system_prompt=..., permission_mode=...)``,
and the message/block types ``AssistantMessage``, ``ResultMessage``,
``TextBlock``, ``ToolUseBlock``.
"""
from __future__ import annotations

import asyncio
import json
import os
import time

try:
    from claude_agent_sdk import (
        AssistantMessage,
        ClaudeAgentOptions,
        ClaudeSDKClient,
        ResultMessage,
        TextBlock,
        ToolUseBlock,
    )
except ImportError:
    # Not in the image, like Claude Code itself: both are under Anthropic's terms.
    raise SystemExit(
        "This needs Claude Code and its SDK, which are not in the image:\n"
        "  install-agent claude\n"
        "  uv pip install --no-binary claude-agent-sdk claude-agent-sdk"
    )

from .feed_client import FeedClient

SOCKET = os.environ.get(
    "JUPYTER_CHANGE_FEED_SOCKET", "/tmp/jupyter-ai-runner-feed.sock"
)
COALESCE_MS = float(os.environ.get("FEED_COALESCE_MS", "150")) / 1000.0
WORK_DIR = os.environ.get("WORK_DIR", "/work")
MODEL = os.environ.get("ANTHROPIC_MODEL", "qwen4")
PERMISSION_MODE = os.environ.get("PERMISSION_MODE", "acceptEdits")

# Rolling feed->harness delivery latency samples (ms), for the <=10 ms proof.
_latency_ms: list[float] = []

SYSTEM_APPEND = """\
You are a research assistant running inside jupyter-ai-runner. You control
JupyterLab notebooks for a researcher through the `jupyter` MCP server. Its
tools include: create_notebook, add_cell, insert_cell, edit_cell, delete_cell,
select_cell, run_cell, run_all_cells, read_notebook, read_notebook_cells,
read_cell, open_file, get_active_notebook, get_active_cell_id, and the
JupyterLab command tools list_all_commands / execute_command.

## Workflow
- The researcher talks to you here. YOU create/edit/run notebooks and inspect
  outputs; do not ask the researcher to type cells by hand.
- The researcher watches the live notebook in JupyterLab (browser) and may edit
  or run cells themselves at any time.
- When you receive a `[notebook-change]` notice, the researcher edited the
  notebook. RE-READ the affected notebook (read_notebook / read_cell) BEFORE you
  edit or run anything so your view is current, and RESPECT the researcher's
  changes — never overwrite them.
- Prefer small, targeted edits (edit_cell / insert_cell) over rewriting whole
  notebooks. After running cells, read the outputs (read_cell; read_cell_image
  for plots) to verify, and fix errors you see before reporting back.

## Safety
- Do NOT restart kernels without asking the researcher first.
- Keep reusable code in .py modules; use notebooks for exploration and results.
- Keep a single JupyterLab tab open per server (commands run in every open tab).

## Internet
- This container has FULL internet access. Fetch web content with WebFetch or
  `curl` via Bash, and install Python packages with `uv pip install` as needed.
- The backend's server-side WebSearch may be unavailable; prefer WebFetch or
  curl for web content.

## Environment
- Python 3.14. Installed: numpy, scipy, matplotlib, plotly. Jupyter root
  directory: /work. You are not root; there is no pip, apt, compiler or Node.js.
"""


def build_options() -> ClaudeAgentOptions:
    """Construct the agent options. All claude-agent-sdk fields used here are
    verified against the installed package (0.2.205)."""
    return ClaudeAgentOptions(
        model=MODEL,
        cwd=WORK_DIR,
        # The Jupyter MCP server, reached via the stdio proxy that auto-discovers
        # the running Jupyter server through the shared runtime dir.
        mcp_servers={
            "jupyter": {
                "type": "stdio",
                "command": "jupyter-server-mcp-proxy",
                "args": [],
            }
        },
        permission_mode=PERMISSION_MODE,
        # Keep Claude Code's built-in instructions and append the Jupyter role.
        system_prompt={
            "type": "preset",
            "preset": "claude_code",
            "append": SYSTEM_APPEND,
        },
        include_partial_messages=False,
    )


# ---------------------------------------------------------------- rendering
def _render(msg) -> None:
    if isinstance(msg, AssistantMessage):
        if msg.error:
            print(f"\n[agent error: {msg.error}]", flush=True)
        for block in msg.content:
            if isinstance(block, TextBlock):
                print(block.text, end="", flush=True)
            elif isinstance(block, ToolUseBlock):
                inp = json.dumps(block.input)[:240]
                print(f"\n  \u2699 {block.name}({inp})", flush=True)
        # TextBlock prints without newline; ensure a break after a text-only turn.
    elif isinstance(msg, ResultMessage):
        cost = ""
        if msg.total_cost_usd:
            cost = f", ${msg.total_cost_usd:.4f}"
        print(
            f"\n  \u2713 done ({msg.num_turns} turns, {msg.duration_ms}ms{cost})",
            flush=True,
        )
        _print_latency()


def _print_latency() -> None:
    if not _latency_ms:
        return
    s = sorted(_latency_ms)
    p50 = s[len(s) // 2]
    p99 = s[min(len(s) - 1, int(len(s) * 0.99))]
    print(
        f"  [feed\u2192harness latency ms: n={len(s)} p50={p50:.3f} "
        f"p99={p99:.3f} max={s[-1]:.3f}]",
        flush=True,
    )


def _format_changes(events: list[dict]) -> str:
    paths = sorted({e.get("path") or e.get("room_id") or "?" for e in events})
    keys = sorted({e.get("key", "?") for e in events})
    return (
        "[notebook-change] The researcher edited the notebook ("
        + ", ".join(paths)
        + "; changed: "
        + ", ".join(keys)
        + "). If you are about to edit or run cells, RE-READ the notebook first "
        "so your view is current, and respect the researcher's changes."
    )


# -------------------------------------------------------------- async tasks
async def _renderer(client: ClaudeSDKClient) -> None:
    try:
        async for msg in client.receive_messages():
            _render(msg)
    except asyncio.CancelledError:
        raise
    except Exception as exc:  # pragma: no cover
        print(f"\n[renderer stopped: {exc}]", flush=True)


async def _feed_watcher(client: ClaudeSDKClient, feed: FeedClient) -> None:
    """Detect changes (<=10 ms) and inject a coalesced notice into the agent."""
    pending: dict[str, dict] = {}

    def _record(ev: dict) -> None:
        ts = ev.get("ts_ns")
        if ts:
            _latency_ms.append((time.time_ns() - ts) / 1e6)
        pending[ev.get("path") or ev.get("room_id") or "?"] = ev

    while True:
        ev = await feed.get()
        if ev is None:  # feed closed
            break
        _record(ev)
        # Coalesce a burst of updates (e.g. one typing session) into a single
        # injection so we do not spam the model with per-event messages.
        deadline = time.monotonic() + COALESCE_MS
        while True:
            remaining = deadline - time.monotonic()
            if remaining <= 0:
                break
            try:
                ev2 = await asyncio.wait_for(feed.get(), timeout=remaining)
            except asyncio.TimeoutError:
                break
            if ev2 is None:
                break
            _record(ev2)
        if pending:
            text = _format_changes(list(pending.values()))
            pending.clear()
            try:
                await client.query(text)
            except Exception as exc:  # pragma: no cover
                print(f"\n[inject failed: {exc}]", flush=True)


async def _repl(client: ClaudeSDKClient) -> None:
    loop = asyncio.get_event_loop()
    print("=" * 64)
    print("jupyter-ai-runner \u2014 talk to the agent; it drives JupyterLab.")
    print("Watch / interact with notebooks in JupyterLab (browser, port 8888).")
    print("Type a message + Enter. 'quit' to exit. Ctrl-C interrupts the agent.")
    print("=" * 64)
    while True:
        try:
            line = await loop.run_in_executor(None, input, "\nyou> ")
        except EOFError:
            print()
            break
        except KeyboardInterrupt:
            print("\n[interrupting agent\u2026]")
            try:
                await client.interrupt()
            except Exception:
                pass
            continue
        line = line.strip()
        if not line:
            continue
        if line in ("quit", "exit"):
            break
        if line == "stats":
            _print_latency()
            continue
        await client.query(line)


async def run() -> None:
    options = build_options()
    client = ClaudeSDKClient(options)
    await client.connect()
    print(f"[harness] connected to backend model={MODEL} cwd={WORK_DIR}", flush=True)

    feed = FeedClient(SOCKET)
    await feed.connect()
    print(f"[harness] change feed subscribed: {SOCKET}", flush=True)

    renderer_task = asyncio.create_task(_renderer(client))
    feed_task = asyncio.create_task(_feed_watcher(client, feed))
    try:
        await _repl(client)
    finally:
        renderer_task.cancel()
        feed_task.cancel()
        await feed.close()
        try:
            await client.disconnect()
        except Exception:
            pass


def main() -> None:
    asyncio.run(run())


if __name__ == "__main__":
    main()
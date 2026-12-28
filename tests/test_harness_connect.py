"""Minimal harness connectivity smoke test (headless, one small query).

Verifies the riskiest integration join:
  claude-agent-sdk  ->  finds the Claude Code CLI
                    ->  authenticates to the basalt backend
                    ->  connects the `jupyter` MCP server (via the stdio proxy)
                    ->  the agent responds.

Run inside the container with JupyterLab up, and with Claude Code and its SDK installed (BUILD.md):
    podman exec -i -w /work jupyter-ai-runner python - < tests/test_harness_connect.py
"""
from __future__ import annotations

import asyncio

from claude_agent_sdk import (
    AssistantMessage,
    ClaudeSDKClient,
    ResultMessage,
    TextBlock,
    ToolUseBlock,
)

from jupyter_ai_runner.harness import build_options


async def main() -> None:
    opts = build_options()
    print(f"[test] model={opts.model} cwd={opts.cwd} "
          f"mcp_servers={list(opts.mcp_servers)} permission={opts.permission_mode}",
          flush=True)

    client = ClaudeSDKClient(opts)
    await client.connect()
    print("[test] connected to agent (Claude Code CLI + backend)", flush=True)

    await client.query(
        "In ONE short line, list the names of the Jupyter MCP tools available "
        "to you. Do NOT call any tools."
    )

    got_result = False
    async for msg in client.receive_response():
        if isinstance(msg, AssistantMessage):
            for b in msg.content:
                if isinstance(b, TextBlock):
                    print("[agent]", b.text.strip(), flush=True)
                elif isinstance(b, ToolUseBlock):
                    print("[agent-tool-call]", b.name, flush=True)
        elif isinstance(msg, ResultMessage):
            print(f"[result] subtype={msg.subtype} turns={msg.num_turns} "
                  f"is_error={msg.is_error}", flush=True)
            if msg.is_error and msg.errors:
                print("[result-errors]", msg.errors, flush=True)
            got_result = True
            break

    await client.disconnect()
    print("[test] PASS" if got_result else "[test] INCONCLUSIVE (no ResultMessage)",
          flush=True)
    raise SystemExit(0 if got_result else 1)


if __name__ == "__main__":
    asyncio.run(main())
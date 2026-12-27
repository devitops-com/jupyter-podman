# syntax=docker/dockerfile:1
#
# jupyter-ai-runner — a single podman container bundling the whole workflow:
#   * JupyterLab + jupyter-ai (agent stack) + JSD real-time collaboration
#   * jupyter-server-mcp + jupyter-ai-tools  (notebook tools the agent calls)
#   * jupyter_change_feed  (custom push-based change detector, <=10 ms)
#   * Claude Code CLI + claude-agent-sdk  (the Python agent harness / runner)
#
# All Python is managed by uv (astral.sh) on Python 3.14. Node 22 runs the
# Claude Code CLI that claude-agent-sdk drives.
#
FROM python:3.14-bookworm

# --- system packages + Node.js 22 (for the Claude Code CLI) ----------------
RUN apt-get update \
    && apt-get install -y --no-install-recommends curl ca-certificates git jq \
    && curl -fsSL https://deb.nodesource.com/setup_22.x | bash - \
    && apt-get install -y --no-install-recommends nodejs \
    && rm -rf /var/lib/apt/lists/*

# --- Claude Code CLI: the agent engine that claude-agent-sdk drives ---------
RUN npm install -g @anthropic-ai/claude-code

# --- uv (astral.sh): all Python package management -------------------------
COPY --from=ghcr.io/astral-sh/uv:latest /uv /usr/local/bin/uv
COPY --from=ghcr.io/astral-sh/uv:latest /uvx /usr/local/bin/uvx
ENV UV_LINK_MODE=copy

# --- uv-managed Python 3.14 virtualenv -------------------------------------
RUN uv venv --python 3.14 /opt/venv
ENV VIRTUAL_ENV=/opt/venv
ENV PATH="/opt/venv/bin:${PATH}"

# --- Jupyter agent stack + Claude Agent SDK + scientific libs --------------
# Versions validated to resolve on Python 3.14 (177 packages, no sdist builds).
RUN uv pip install \
        "jupyter-ai==3.3.0" \
        "jupyter_server_documents==0.3.3" \
        "jupyterlab_notebook_awareness==0.2.0" \
        "claude-agent-sdk==0.2.205" \
        numpy scipy matplotlib plotly \
        jupyterlab-git

# --- custom change-feed extension + agent harness --------------------------
COPY change_feed /opt/change_feed
COPY harness /opt/harness
COPY janitor /opt/janitor
RUN uv pip install /opt/change_feed /opt/harness /opt/janitor

# --- upstream hotfix: jupyter-server-documents PR #295 (issue #268) -----------
# 0.3.3 (latest release) crashes YRoomFileAPI.stop() when a room is freed
# before its initial content load started the watch-file task; the crash
# aborts YRoomManager.delete_room and leaks the room. PR #295 (open,
# unmerged, unreleased) fixes that and the sibling Awareness.stop() crash.
# Apply its two hunks here; delete this step once a release includes the PR.
COPY patches /opt/patches
RUN python /opt/patches/jsd295_hotfix.py

# --- Jupyter MCP server at USER scope ----------------------------------------
# The researcher starts a bare `claude` from a JupyterLab terminal, where no
# CLI flags can be passed; user-scope registration makes the jupyter stdio
# server load silently for every claude start, in any directory. (Tool
# permissions are NOT baked in here: they depend on the host settings copy and
# are merged by entrypoint.sh at startup.)
RUN claude mcp add --scope user jupyter -- /opt/venv/bin/jupyter-server-mcp-proxy

# The build-time ~/.claude.json (user-scope MCP registration) is the seed for
# the persistent copy: entrypoint.sh copies it to /claude-state/claude.json on
# first start and symlinks ~/.claude.json there, so onboarding/trust state
# survives container restarts (--rm wipes the image copy otherwise).
RUN mv /root/.claude.json /opt/claude-json-seed.json

# --- Jupyter config + workspace instructions -------------------------------
COPY config /opt/config
ENV JUPYTER_CONFIG_DIR=/opt/config

COPY entrypoint.sh /opt/entrypoint.sh
RUN chmod +x /opt/entrypoint.sh

WORKDIR /work
ENV JUPYTER_CHANGE_FEED_SOCKET=/tmp/jupyter-ai-runner-feed.sock
EXPOSE 8888
ENTRYPOINT ["/opt/entrypoint.sh"]
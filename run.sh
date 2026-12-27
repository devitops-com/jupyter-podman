#!/usr/bin/env bash
# Run the jupyter-ai-runner container.
#
# The basalt backend credentials are passed from the host environment at run
# time — the auth token is NEVER baked into the image. The container has full
# internet egress, so the agent may use the web (WebFetch/curl/pip/npm).
set -euo pipefail
cd "$(dirname "$0")"

IMAGE="${IMAGE:-jupyter-ai-runner:latest}"

# --- basalt backend (same as this session) ----------------------------------
: "${ANTHROPIC_BASE_URL:=http://10.10.0.9:8080}"
: "${ANTHROPIC_MODEL:=qwen4}"
# Map Claude Code's model aliases to the backend model so internal sub-calls
# (e.g. summarization) resolve to something basalt actually serves.
: "${ANTHROPIC_DEFAULT_SONNET_MODEL:=${ANTHROPIC_MODEL}}"
: "${ANTHROPIC_DEFAULT_OPUS_MODEL:=${ANTHROPIC_MODEL}}"
: "${ANTHROPIC_DEFAULT_HAIKU_MODEL:=${ANTHROPIC_MODEL}}"

# --- optional TLS (secure context for LAN browsing) -------------------------
# TLS=1 ./run.sh -> https with a self-signed cert (browser warns, but https is
# a secure context, which the JSD frontend requires; see entrypoint.sh).
TLS="${TLS:-0}"

if [ -z "${ANTHROPIC_AUTH_TOKEN:-}" ]; then
    echo "[run] WARNING: ANTHROPIC_AUTH_TOKEN is unset — the agent cannot reach the backend." >&2
fi

mkdir -p work data claude-data

SCHEME="http"
TLS_FLAGS=()
if [ "${TLS}" = "1" ]; then
    SCHEME="https"
    TLS_FLAGS=(-e JUPYTER_TLS=1)
    echo "[run] TLS: self-signed cert generated at startup (browser warning; secure context)"
fi
echo "[run] JupyterLab: ${SCHEME}://localhost:${PORT:-8888}  (token: ${JUPYTER_TOKEN:-<empty>})"
echo "[run] backend:    ${ANTHROPIC_BASE_URL}  model: ${ANTHROPIC_MODEL}"
echo "[run] agent:      JupyterLab → Launcher → Terminal starts a Claude session"
echo "[run]             (inside claude: /exit drops the terminal to a plain bash shell)"

# --network=host: the basalt backend is exposed on the host via rootlessport
# (10.10.0.9:8080). Rootless bridge NAT cannot hairpin to a host-exposed port,
# so a bridged container gets "connection refused" reaching the model backend.
# Host networking lets the container reach basalt exactly as the host does.
# Trade-off: JupyterLab binds host :8888 directly (no -p mapping needed).
#
# -v ${HOME}/.claude-basalt:/opt/host-claude-config:ro : the host's Claude Code
# config dir is mounted READ-ONLY, and entrypoint.sh copies settings.json into
# a fresh container-local ~/.claude (plus a mcp__jupyter permissions merge) and
# installs plugins fresh from the mounted repos below. The agent inherits all
# host settings, but the host dir is NEVER written to — avoiding concurrent-
# write conflicts with a live host session (which uses the same dir as
# CLAUDE_CONFIG_DIR). Runtime state (sessions/history) is created fresh inside
# the container and vanishes with --rm; ~/.claude.json carries only the
# build-time MCP registration (Containerfile).
#
# -v ${HOME}/git/claude-statusline:/opt/claude-statusline:ro and
#    -v ${HOME}/git/bash-git-prompt:/opt/bash-git-prompt:ro : the host repos
#    behind the status line + worktrees plugin. entrypoint.sh wires them into
#    the container's Claude config (statusline.sh symlink, the gitstatus.sh
#    path statusline.sh expects, marketplace add + plugin install). Mounted
#    only if present on the host; the entrypoint degrades gracefully if not.
GIT_MOUNTS=()
if [ -d "${HOME}/git/claude-statusline" ]; then
    GIT_MOUNTS+=(-v "${HOME}/git/claude-statusline:/opt/claude-statusline:ro")
fi
if [ -d "${HOME}/git/bash-git-prompt" ]; then
    GIT_MOUNTS+=(-v "${HOME}/git/bash-git-prompt:/opt/bash-git-prompt:ro")
fi

exec podman run -it --rm \
    --name jupyter-ai-runner \
    --network=host \
    -e ANTHROPIC_BASE_URL="${ANTHROPIC_BASE_URL}" \
    -e ANTHROPIC_AUTH_TOKEN="${ANTHROPIC_AUTH_TOKEN:-}" \
    -e ANTHROPIC_MODEL="${ANTHROPIC_MODEL}" \
    -e ANTHROPIC_DEFAULT_SONNET_MODEL="${ANTHROPIC_DEFAULT_SONNET_MODEL}" \
    -e ANTHROPIC_DEFAULT_OPUS_MODEL="${ANTHROPIC_DEFAULT_OPUS_MODEL}" \
    -e ANTHROPIC_DEFAULT_HAIKU_MODEL="${ANTHROPIC_DEFAULT_HAIKU_MODEL}" \
    -e CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC=1 \
    -e JUPYTER_TOKEN="${JUPYTER_TOKEN:-}" \
    -e PORT="${PORT:-8888}" \
    -e JUPYTER_DATA_DIR="${JUPYTER_DATA_DIR:-/data}" \
    -v "$(pwd)/work:/work" \
    -v "$(pwd)/data:/data" \
    -v "$(pwd)/claude-data:/claude-state" \
    -v "${HOME}/.claude-basalt:/opt/host-claude-config:ro" \
    "${GIT_MOUNTS[@]}" \
    "${TLS_FLAGS[@]}" \
    "${IMAGE}" "$@"
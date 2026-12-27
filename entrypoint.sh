#!/usr/bin/env bash
#
# jupyter-ai-runner container entrypoint.
#
# This terminal is the JupyterLab LOG CONSOLE: JupyterLab runs in the
# background and its server logs stream here while the entrypoint waits on it.
# The agent is started by the researcher from the JupyterLab web UI: the
# Launcher's Terminal button opens a web terminal that auto-starts a Claude
# Code session (config/claude-shell.sh). A bare `claude` there already has the
# Jupyter MCP server (user scope, registered at image build time) and the
# pre-approved jupyter tool permissions (merged into the copied settings.json
# below). From the host: podman exec -it -w /work jupyter-ai-runner claude.
set -euo pipefail

export PATH="/opt/venv/bin:${PATH}"
export JUPYTER_CONFIG_DIR="/opt/config"

WORK_DIR="${WORK_DIR:-/work}"
PORT="${PORT:-8888}"
TOKEN="${JUPYTER_TOKEN:-}"
# Jupyter data dir (Lab settings, workspaces, runtime files). run.sh mounts a
# host dir here so user settings survive container restarts; --rm would
# otherwise wipe them every time.
export JUPYTER_DATA_DIR="${JUPYTER_DATA_DIR:-/data}"

mkdir -p "$WORK_DIR"
cd "$WORK_DIR"

# --- Claude Code config (container-local, isolated from the host) -----------
# Build a fresh container-local ~/.claude. The host config dir is mounted
# READ-ONLY at /opt/host-claude-config; copy settings.json into ~/.claude so the
# agent inherits host settings (model, modelSettings, env — including the auth
# token and base URL — theme, statusLine) while the host dir is never written to
# (no concurrent-write conflict with a live host session). Everything else in
# ~/.claude (sessions, history, onboarding state) and ~/.claude.json persists
# across restarts via /claude-state — see the persistence block below.
# plugins/ is NOT copied (its installed_plugins.json holds host-absolute paths);
# the worktrees plugin is installed fresh from the mounted repo below.
HOST_CLAUDE_SRC="/opt/host-claude-config"
# --- persist claude state across restarts ------------------------------------
# ~/.claude and ~/.claude.json live in the ephemeral container fs; --rm wiped
# them, so every restart re-asked the onboarding/configuration questions.
# Point both at the host-mounted claude-state dir: everything except
# settings.json (re-copied from the host mount below — host is source of
# truth) persists: onboarding state, history, plugins, projects.
CLAUDE_PERSIST="/claude-state/claude-home"
mkdir -p "$CLAUDE_PERSIST"
# one-time migration: transcripts used to live directly under /claude-state
if [ -d /claude-state/projects ] && [ ! -d "$CLAUDE_PERSIST/projects" ]; then
    mv /claude-state/projects "$CLAUDE_PERSIST/projects"
fi
if [ -d "${HOME}/.claude" ] && [ ! -L "${HOME}/.claude" ]; then
    # The image carries a real ~/.claude from the build-time `claude mcp add`
    # init (backups/ etc.); ln would create the link INSIDE such a directory.
    # Drop the init leftovers and link properly.
    rm -rf "${HOME}/.claude"
fi
ln -sfn "$CLAUDE_PERSIST" "${HOME}/.claude"
CLAUDE_DIR="${HOME}/.claude"
# ~/.claude.json: seed the persistent copy from the build-time seed (MCP
# registration) on first start, then symlink home to it.
CLAUDE_JSON_PERSIST="/claude-state/claude.json"
if [ ! -f "$CLAUDE_JSON_PERSIST" ] && [ -f /opt/claude-json-seed.json ]; then
    cp /opt/claude-json-seed.json "$CLAUDE_JSON_PERSIST"
fi
ln -sfn "$CLAUDE_JSON_PERSIST" "${HOME}/.claude.json"
if [ -f "$HOST_CLAUDE_SRC/settings.json" ]; then
    cp "$HOST_CLAUDE_SRC/settings.json" "$CLAUDE_DIR/settings.json"
    echo "[entrypoint] copied host settings.json -> ${CLAUDE_DIR}/settings.json (host dir read-only)"
    # Pre-approve the Jupyter MCP tools for BARE `claude` starts: the researcher
    # launches claude from a JupyterLab terminal, where no --allowedTools flag
    # can be passed, so the same server-level allow rule lives in user settings
    # instead. Merged into the container-local copy only — the host file is
    # never touched, and any existing allow/deny rules are preserved.
    if merged="$(jq '.permissions = ((.permissions // {}) | .allow = (((.allow // []) + ["mcp__jupyter"]) | unique))' \
        "$CLAUDE_DIR/settings.json")"; then
        printf '%s\n' "$merged" > "$CLAUDE_DIR/settings.json"
        echo "[entrypoint] jupyter tools pre-approved (permissions.allow += mcp__jupyter)"
    else
        echo "[entrypoint] WARNING: settings.json permission merge failed — kept the copy as-is"
    fi
else
    echo "[entrypoint] note: no host settings.json at ${HOST_CLAUDE_SRC}; using container defaults"
fi
# Workspace instructions for the agent: user-scope ~/.claude/CLAUDE.md (always
# loaded regardless of the terminal's cwd, and container-local so the mounted
# /work volume stays clean). Source is config/AGENTS.md (re-read-before-acting
# policy for the CRDT-merged workspace).
if [ -f /opt/config/AGENTS.md ]; then
    cp /opt/config/AGENTS.md "$CLAUDE_DIR/CLAUDE.md"
    echo "[entrypoint] workspace instructions -> ${CLAUDE_DIR}/CLAUDE.md"
fi
# Pre-accept the workspace-trust dialog for the project dir. The first
# interactive claude start in an unseen directory asks to trust it; until it
# is accepted the status line stays blank and settings-file hooks are held
# back (user-scope MCP loading and tool permissions work regardless).
# /work is not a git repo inside the container, so trust is keyed on the
# started directory itself. ~/.claude.json already exists (build-time MCP
# registration); merge into it, never clobber.
CLAUDE_JSON="${HOME}/.claude.json"
[ -f "$CLAUDE_JSON" ] || echo '{}' > "$CLAUDE_JSON"
if trusted="$(jq --arg d "$WORK_DIR" '.projects[$d].hasTrustDialogAccepted = true' "$CLAUDE_JSON")"; then
    printf '%s\n' "$trusted" > "$CLAUDE_JSON"
    echo "[entrypoint] workspace trust pre-accepted for ${WORK_DIR}"
else
    echo "[entrypoint] WARNING: could not pre-seed workspace trust in ${CLAUDE_JSON}"
fi

# --- status line + worktrees plugin (claude-statusline repo) ----------------
# run.sh bind-mounts two host repos read-only:
#   /opt/claude-statusline — statusline.sh + the worktrees plugin (a marketplace)
#   /opt/bash-git-prompt   — gitstatus.sh, which statusline.sh invokes for its
#                            git/branch section (it calls $HOME/git/bash-git-prompt)
# Wire them into the container's Claude config so the agent gets the host's
# status line + plugin. Best-effort: a failure here must never block startup.
CLAUDE_STATUSLINE_SRC="/opt/claude-statusline"
BASH_GIT_PROMPT_SRC="/opt/bash-git-prompt"
if [ -d "$CLAUDE_STATUSLINE_SRC" ]; then
    mkdir -p "$CLAUDE_DIR" "$HOME/git"
    # statusLine command target (settings.json points at ~/.claude/statusline.sh)
    if [ -f "$CLAUDE_STATUSLINE_SRC/statusline.sh" ]; then
        ln -sf "$CLAUDE_STATUSLINE_SRC/statusline.sh" "$CLAUDE_DIR/statusline.sh"
    fi
    # gitstatus.sh exactly where statusline.sh looks for it
    if [ -d "$BASH_GIT_PROMPT_SRC" ]; then
        ln -sfn "$BASH_GIT_PROMPT_SRC" "$HOME/git/bash-git-prompt"
    fi
    # Register the marketplace at the container path (the copied settings.json
    # still points at the host path) + install/enable the worktrees plugin.
    # -y is required because stdin/stdout is not a TTY in the entrypoint.
    if claude plugin marketplace add "$CLAUDE_STATUSLINE_SRC" >/dev/null 2>&1 \
        && claude plugin install worktrees@claude-statusline -y >/dev/null 2>&1; then
        echo "[entrypoint] statusline wired + worktrees@claude-statusline installed"
    else
        echo "[entrypoint] WARNING: claude-statusline plugin setup failed (non-fatal)"
    fi
else
    echo "[entrypoint] no claude-statusline repo at ${CLAUDE_STATUSLINE_SRC}; skipping statusline/plugin"
fi

if [ -z "$TOKEN" ]; then
    echo "[entrypoint] WARNING: JUPYTER_TOKEN is empty — JupyterLab is OPEN on 0.0.0.0:${PORT}."
    echo "[entrypoint]          Set JUPYTER_TOKEN for anything beyond a trusted local host."
fi

# --- optional TLS: self-signed cert so LAN browsing is a secure context -----
# The browser warns about the cert, but https is still a secure context —
# which the JSD frontend requires (unguarded crypto.randomUUID); plain http on
# a LAN IP breaks Shift+Enter. Cert lives in a tmpdir, vanishes with --rm.
if [ -n "${JUPYTER_TLS:-}" ]; then
    if command -v openssl >/dev/null 2>&1; then
        TLS_DIR="$(mktemp -d /tmp/jupyter-tls.XXXXXX)"
        openssl req -x509 -newkey rsa:2048 -nodes -days 365 \
            -keyout "${TLS_DIR}/key.pem" -out "${TLS_DIR}/cert.pem" \
            -subj "/CN=localhost" >/dev/null 2>&1
        export JUPYTER_CERTFILE="${TLS_DIR}/cert.pem"
        export JUPYTER_KEYFILE="${TLS_DIR}/key.pem"
        echo "[entrypoint] TLS: self-signed cert at ${TLS_DIR} (https://localhost:${PORT})"
    else
        echo "[entrypoint] WARNING: JUPYTER_TLS set but openssl is missing; serving plain http"
    fi
fi

# --- start JupyterLab (its logs ARE this terminal's content) -----------------
echo "[entrypoint] starting JupyterLab (root: ${WORK_DIR}, port: ${PORT})"
jupyter lab \
    --allow-root \
    --ip=0.0.0.0 \
    --port="${PORT}" \
    --no-browser \
    --ServerApp.token="${TOKEN}" &
JUPYTER_PID=$!

cleanup() {
    echo "[entrypoint] shutting down JupyterLab"
    kill "$JUPYTER_PID" 2>/dev/null || true
}
trap cleanup EXIT

# --- wait for the server to come up, then leave the terminal to the logs -----
# The MCP runtime file appears once the server (and its MCP extension) is up —
# the moment the researcher can open the browser and start a Claude terminal.
RUNTIME_DIR="${JUPYTER_DATA_DIR}/runtime"
ready=0
for _ in $(seq 1 120); do
    if ls "${RUNTIME_DIR}"/jpserver-mcp-*.json >/dev/null 2>&1; then
        ready=1
        break
    fi
    sleep 0.5
done
if [ "${ready}" -eq 1 ]; then
    echo "[entrypoint] JupyterLab is up: http://localhost:${PORT}"
else
    echo "[entrypoint] WARNING: server not confirmed up after 60s — continuing anyway"
fi
echo "[entrypoint] this terminal is the log console. To talk to the agent:"
echo "[entrypoint]   browser: open http://localhost:${PORT}, then Launcher → Terminal"
echo "[entrypoint]            (the terminal starts a Claude session; /exit → plain bash)"
echo "[entrypoint]   host:    podman exec -it -w ${WORK_DIR} jupyter-ai-runner claude"

wait "$JUPYTER_PID"

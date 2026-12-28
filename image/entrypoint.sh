#!/bin/bash
#
# jupyter-ai-runner container entrypoint.
#
# systemd starts the container (quadlet/jupyter-ai-runner.container.in), and
# this output is its journal: JupyterLab runs in the background and its server
# logs stream here while the entrypoint waits on it.
# The agent is started by the researcher from the JupyterLab web UI: the
# Launcher's Terminal button opens a web terminal that auto-starts a Claude
# Code session (config/claude-shell.sh). A bare `claude` there already has the
# Jupyter MCP server (config/claude.json, merged into ~/.claude.json below) and
# the pre-approved jupyter tool permissions (merged into the copied
# settings.json below). From the host: podman exec -it -w /work
# jupyter-ai-runner claude.
#
# Runs as the host user's id, never as root: what it writes is HOME and the
# mounted folders. PATH, HOME, VIRTUAL_ENV and the JUPYTER_* folders
# come from the image (image/Containerfile), so `podman exec` has them too.
set -euo pipefail

WORK_DIR="${WORK_DIR:-/work}"
PORT="${PORT:-8888}"

# On stop the server writes the notebooks that are open to disk, and stops the
# kernels: the container has to live until it is done. As PID 1 this shell is
# all that keeps it alive.
JUPYTER_PID=''
stop() {
    trap '' TERM INT HUP
    if [ -n "$JUPYTER_PID" ]; then
        echo "[entrypoint] stopping JupyterLab: it saves the open notebooks"
        kill -TERM "$JUPYTER_PID" 2>/dev/null || true
        wait "$JUPYTER_PID" || true
    fi
    echo "[entrypoint] stopped"
    exit 0
}
trap stop TERM INT HUP

for dir in "$HOME" "$WORK_DIR" "$JUPYTER_DATA_DIR" /claude-state; do
    if ! { mkdir -p "$dir" && [ -w "$dir" ]; }; then
        echo "[entrypoint] ERROR: ${dir} is not writable for uid $(id -u). install.sh sets the container up; by hand" >&2
        echo "[entrypoint]        it takes --userns=keep-id --user \$(id -u):\$(id -g) and folders of your own." >&2
        exit 1
    fi
done
cd "$WORK_DIR"

# --- the venv for notebooks and terminals ------------------------------------
# /opt/venv belongs to the image and is read-only. Notebooks and terminals run
# on this one instead: it sees every package of /opt/venv, and `uv pip install`
# adds to it. Like the rest of HOME it ends with the container.
IMAGE_SITE=/opt/venv/lib/python3.14/site-packages
if [ ! -x "$VIRTUAL_ENV/bin/python" ]; then
    uv venv --quiet --no-project --python /opt/venv/bin/python "$VIRTUAL_ENV"
    echo "import site; site.addsitedir('${IMAGE_SITE}')" > "$VIRTUAL_ENV/lib/python3.14/site-packages/_image.pth"
fi

# --- Claude Code config (container-local, isolated from the host) -----------
# The host config dir is mounted READ-ONLY at /opt/host-claude-config; its
# settings.json is copied into ~/.claude so the agent inherits host settings
# (model, modelSettings, env — including the auth token and base URL — theme,
# statusLine) while the host dir is never written to (no concurrent-write
# conflict with a live host session). plugins/ is NOT copied (its
# installed_plugins.json holds host-absolute paths); the worktrees plugin is
# installed from the mounted repo below.
#
# ~/.claude and ~/.claude.json are links into the host-mounted /claude-state:
# onboarding state, history, plugins and transcripts survive restarts (--rm
# would wipe them). settings.json and CLAUDE.md are written anew on every start.
HOST_CLAUDE_SRC="/opt/host-claude-config"
CLAUDE_PERSIST="/claude-state/claude-home"
mkdir -p "$CLAUDE_PERSIST"
# one-time migration: transcripts used to live directly under /claude-state
if [ -d /claude-state/projects ] && [ ! -d "$CLAUDE_PERSIST/projects" ]; then
    mv /claude-state/projects "$CLAUDE_PERSIST/projects"
fi
# one-time migration: HOME was /root, and the plugin records name it
for record in "$CLAUDE_PERSIST"/plugins/{installed_plugins,known_marketplaces}.json; do
    if [ -f "$record" ] && grep -q '"/root/\.claude/' "$record"; then
        sed -i "s#\"/root/\.claude/#\"${HOME}/.claude/#g" "$record"
        echo "[entrypoint] $(basename "$record"): /root/.claude -> ${HOME}/.claude"
    fi
done
ln -sfn "$CLAUDE_PERSIST" "${HOME}/.claude"
CLAUDE_DIR="${HOME}/.claude"

# ~/.claude.json: what the image says (the Jupyter MCP server at user scope,
# which loads for a bare `claude` without a prompt, and trust in /work, without
# which the first session asks and holds the status line back) goes over what
# is there, so a newer image also reaches a file an older one wrote.
CLAUDE_JSON="/claude-state/claude.json"
if [ -e "$CLAUDE_JSON" ] && ! jq -e 'type == "object"' "$CLAUDE_JSON" > /dev/null 2>&1; then
    mv "$CLAUDE_JSON" "${CLAUDE_JSON}.unreadable"
    echo "[entrypoint] WARNING: ${CLAUDE_JSON} was not valid JSON; kept as ${CLAUDE_JSON}.unreadable, starting a new one" >&2
fi
[ -e "$CLAUDE_JSON" ] || (umask 077 && echo '{}' > "$CLAUDE_JSON")
claude_json="$(jq --slurpfile image /opt/config/claude.json --arg d "$WORK_DIR" \
    '. * $image[0] | .projects[$d].hasTrustDialogAccepted = true' "$CLAUDE_JSON")"
printf '%s\n' "$claude_json" > "$CLAUDE_JSON"
ln -sfn "$CLAUDE_JSON" "${HOME}/.claude.json"

if [ -f "$HOST_CLAUDE_SRC/settings.json" ]; then
    # Pre-approve the Jupyter MCP tools for BARE `claude` starts: a JupyterLab
    # terminal cannot pass --allowedTools, so the same server-level allow rule
    # goes into the copy. Existing allow/deny rules are kept. The file holds the
    # auth token: readable by its owner alone.
    #
    # A model server on the host itself: the container has a network of its own,
    # where the host's addresses (HOST_ADDRESSES, from install.sh) lead back into
    # the container. There the host is host.containers.internal.
    if merged="$(jq --arg host "localhost,${HOST_ADDRESSES:-}" '
        .permissions = ((.permissions // {}) | .allow = (((.allow // []) + ["mcp__jupyter"]) | unique))
        | if .env.ANTHROPIC_BASE_URL then .env.ANTHROPIC_BASE_URL |= (
            . as $url | (capture("^(?<scheme>https?://)(?<name>[^/:]+)(?<rest>.*)$") // null) as $u
            | if $u and (($u.name | startswith("127.")) or ($host | split(",") | index($u.name)))
              then $u.scheme + "host.containers.internal" + $u.rest else $url end)
          else . end' "$HOST_CLAUDE_SRC/settings.json")"; then
        (umask 077 && printf '%s\n' "$merged" > "$CLAUDE_DIR/settings.json")
        echo "[entrypoint] host settings.json -> ${CLAUDE_DIR}/settings.json (jupyter tools pre-approved;" \
            "model server: $(jq -r '.env.ANTHROPIC_BASE_URL // "none"' "$CLAUDE_DIR/settings.json"))"
    else
        (umask 077 && cat "$HOST_CLAUDE_SRC/settings.json" > "$CLAUDE_DIR/settings.json")
        echo "[entrypoint] WARNING: settings.json permission merge failed — copied as it is" >&2
    fi
    chmod 600 "$CLAUDE_DIR/settings.json"    # one that an older image made may be readable by others
else
    echo "[entrypoint] note: no host settings.json at ${HOST_CLAUDE_SRC}; using container defaults"
fi
# Workspace instructions for the agent: user-scope ~/.claude/CLAUDE.md is always
# loaded, whatever the terminal's cwd, and keeps the mounted /work clean.
cp /opt/config/AGENTS.md "$CLAUDE_DIR/CLAUDE.md"
echo "[entrypoint] workspace instructions -> ${CLAUDE_DIR}/CLAUDE.md"

# --- status line + worktrees plugin (claude-statusline repo) ----------------
# install.sh mounts two host repos read-only, where they exist:
#   /opt/claude-statusline — statusline.sh + the worktrees plugin (a marketplace)
#   /opt/bash-git-prompt   — gitstatus.sh, which statusline.sh invokes for its
#                            git/branch section (it calls $HOME/git/bash-git-prompt)
# Best-effort: a failure here must never block startup.
CLAUDE_STATUSLINE_SRC="/opt/claude-statusline"
BASH_GIT_PROMPT_SRC="/opt/bash-git-prompt"
if [ -d "$CLAUDE_STATUSLINE_SRC" ]; then
    mkdir -p "$HOME/git"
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
        echo "[entrypoint] WARNING: claude-statusline plugin setup failed (non-fatal)" >&2
    fi
else
    echo "[entrypoint] no claude-statusline repo at ${CLAUDE_STATUSLINE_SRC}; skipping statusline/plugin"
fi

if [ -z "${JUPYTER_TOKEN:-}${JUPYTER_TOKEN_FILE:-}" ]; then
    echo "[entrypoint] WARNING: no token — JupyterLab is open to every user of this machine, with a shell and the agent's credentials." >&2
fi

# --- optional TLS: self-signed cert so LAN browsing is a secure context -----
# The browser warns about the cert, but https is still a secure context —
# which the JSD frontend requires (unguarded crypto.randomUUID); plain http on
# a LAN IP breaks Shift+Enter. Cert lives in a tmpdir, vanishes with --rm.
SCHEME=http
if [ -n "${JUPYTER_TLS:-}" ]; then
    SCHEME=https
    TLS_DIR="$(mktemp -d /tmp/jupyter-tls.XXXXXX)"
    openssl req -x509 -newkey rsa:2048 -nodes -days 365 \
        -keyout "${TLS_DIR}/key.pem" -out "${TLS_DIR}/cert.pem" \
        -subj "/CN=localhost" 2>/dev/null
    export JUPYTER_CERTFILE="${TLS_DIR}/cert.pem"
    export JUPYTER_KEYFILE="${TLS_DIR}/key.pem"
    echo "[entrypoint] TLS: self-signed cert at ${TLS_DIR}"
fi

# --- start JupyterLab --------------------------------------------------------
# Port, token and the rest come from config/jupyter_server_config.py. The
# runtime files of an earlier start of this container are not this server's.
rm -rf "$JUPYTER_RUNTIME_DIR"
echo "[entrypoint] starting JupyterLab (root: ${WORK_DIR}, port: ${PORT}, uid: $(id -u))"
/opt/venv/bin/jupyter lab &
JUPYTER_PID=$!

# --- wait for the server to come up, then leave the journal to its logs ------
# The MCP runtime file appears once the server and its MCP extension are up:
# the moment the researcher can open the browser and start a Claude terminal.
ready=0
for _ in $(seq 1 240); do
    if compgen -G "${JUPYTER_RUNTIME_DIR}/jpserver-mcp-*.json" >/dev/null; then ready=1; break; fi
    kill -0 "$JUPYTER_PID" 2>/dev/null || break
    sleep 0.25
done
if [ "$ready" = 1 ]; then
    echo "[entrypoint] JupyterLab is up (${SCHEME}, port ${PORT} of the container). To talk to the agent:"
    echo "[entrypoint]   browser: Launcher → Terminal (it starts a Claude session; /exit → plain bash)"
    echo "[entrypoint]   host:    podman exec -it -w ${WORK_DIR} jupyter-ai-runner claude"
elif kill -0 "$JUPYTER_PID" 2>/dev/null; then
    echo "[entrypoint] WARNING: server not confirmed up after 60s — continuing anyway" >&2
fi

wait "$JUPYTER_PID"

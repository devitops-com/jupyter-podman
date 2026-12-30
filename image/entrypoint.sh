#!/bin/bash
#
# jupyter-ai-runner container entrypoint.
#
# systemd starts the container (quadlet/jupyter-ai-runner.container.in), and
# this output is its journal: JupyterLab runs in the background and its server
# logs stream here while the entrypoint waits on it.
# The agent is started by the researcher from the JupyterLab web UI: each has an
# icon in the Launcher (config/agent-shell.sh), and the chat panel has OpenCode
# and Pi. agents.sh sets them up.
#
# Runs as the host user's id, never as root: what it writes is HOME, /venv and
# the mounted folders. PATH, HOME, VIRTUAL_ENV and the JUPYTER_* folders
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
    # What is left are the web agents and what they run. They get five seconds to close their databases.
    kill -TERM -1 2>/dev/null || true
    for _ in $(seq 25); do kill -0 -1 2>/dev/null || break; sleep 0.2; done
    echo "[entrypoint] stopped"
    exit 0
}
trap stop TERM INT HUP

for dir in "$HOME" "$VIRTUAL_ENV" "$WORK_DIR" "$JUPYTER_DATA_DIR"; do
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
# adds to it. It is not in HOME, because it ends with the container: it belongs
# to this image's Python and packages, and the next image has others.
IMAGE_SITE=/opt/venv/lib/python3.14/site-packages
if [ ! -x "$VIRTUAL_ENV/bin/python" ]; then
    uv venv --quiet --no-project --python /opt/venv/bin/python "$VIRTUAL_ENV"
    echo "import site; site.addsitedir('${IMAGE_SITE}')" > "$VIRTUAL_ENV/lib/python3.14/site-packages/_image.pth"
fi

# --- the agents ----------------------------------------------------------------
# Two files name processes of the container before this one: OpenCode's of its
# background service, and the lock of a Codex update that was cut short, for
# which the next one would wait ten minutes.
rm -rf "$HOME/.local/state/opencode/service.json" "$HOME"/.codex/packages/*/install.lock.d
# Whatever goes wrong with one of them, JupyterLab has to come up.
/opt/agents.sh || echo "[entrypoint] WARNING: the agents are not completely set up (above)" >&2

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
# the moment the researcher can open the browser and start an agent.
ready=0
for _ in $(seq 1 240); do
    if compgen -G "${JUPYTER_RUNTIME_DIR}/jpserver-mcp-*.json" >/dev/null; then ready=1; break; fi
    kill -0 "$JUPYTER_PID" 2>/dev/null || break
    sleep 0.25
done
if [ "$ready" = 1 ]; then
    echo "[entrypoint] JupyterLab is up (${SCHEME}, port ${PORT} of the container). To talk to the agent:"
    echo "[entrypoint]   browser: the agent's icon in the Launcher, under Console, or the chat panel"
    echo "[entrypoint]   host:    podman exec -it -w ${WORK_DIR} jupyter-ai-runner bash /opt/config/agent-shell.sh opencode"
elif kill -0 "$JUPYTER_PID" 2>/dev/null; then
    echo "[entrypoint] WARNING: server not confirmed up after 60s — continuing anyway" >&2
fi

wait "$JUPYTER_PID"

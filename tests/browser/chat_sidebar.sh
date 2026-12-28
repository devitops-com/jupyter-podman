#!/bin/bash
# tests/browser/chat_sidebar.sh [IMAGE]: the researcher types and the agent works: does what is in front stay there, with
# the keyboard, and the chat beside it? Default localhost/jupyter-ai-runner:latest.
# Takes about a minute, in a container of its own, on throwaway folders and a free port of 127.0.0.1: it touches nothing
# of an installation. No agent and no model: the test calls the same MCP tools that an agent calls, and where an agent's
# icon in the Launcher is tested, the agent is a stand-in that repeats what it is told, until "exit".
#
#   PODMAN_ARGS   more arguments for podman run, split at spaces
set -euo pipefail
cd "$(dirname "$0")"

image=${1:-localhost/jupyter-ai-runner:latest}
podman image exists "$image" || { echo "tests/browser/chat_sidebar.sh: no image $image: ./build.sh makes it" >&2; exit 2; }
[ -d node_modules ] || npm ci --no-fund --no-audit
work=$(mktemp -d)
name=jupyter-test-$$-chat
cleanup() {
    podman rm -f -t 0 "$name" > /dev/null 2>&1 || true
    rm -rf "$work"
}
trap cleanup EXIT
mkdir -p "$work/work" "$work/data" "$work/home/.local/bin"
cat > "$work/home/.local/bin/claude" <<'EOF'
#!/bin/bash
while read -r -p "claude> " line; do [ "$line" != exit ] || exit 0; echo "$line" >> /work/told.txt; done
EOF
chmod +x "$work/home/.local/bin/claude"

read -r -a more <<< "${PODMAN_ARGS:-}"
podman run -d --name "$name" --userns=keep-id --user "$(id -u):$(id -g)" --cap-drop=all \
    --security-opt=no-new-privileges -p 127.0.0.1::8888 -v "$work/work:/work" -v "$work/data:/data" -v "$work/home:/home/jupyter" \
    -e JUPYTER_TOKEN=chat-test "${more[@]}" "$image" > /dev/null
up=''
for _ in $(seq 240); do
    if grep -q 'JupyterLab is up' <<< "$(podman logs "$name" 2>&1)"; then up=1; break; fi
    [ "$(podman inspect -f '{{.State.Running}}' "$name")" = true ] || break
    sleep 0.25
done
[ -n "$up" ] || { podman logs "$name" 2>&1 | tail -20; echo "FAIL  the server does not come up"; exit 1; }
URL="http://$(podman port "$name" 8888/tcp)" TOKEN=chat-test CONTAINER="$name" WORK_DIR="$work/work" node chat_sidebar.mjs

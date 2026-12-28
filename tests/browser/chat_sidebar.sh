#!/bin/bash
# tests/browser/chat_sidebar.sh [IMAGE]: does the chat stay beside the notebook, and the keyboard in the chat, while
# the agent works? Default localhost/jupyter-ai-runner:latest.
# Takes about a minute. Three containers of its own, side by side, on throwaway folders and free ports of 127.0.0.1: it
# touches nothing of an installation. chat_sidebar.mjs is the researcher who writes to the agent, chat_cell.mjs the one
# who types in a cell, chat_same.mjs the one who does that in the notebook that the agent runs. No agent and no model: the terminal is a plain shell here, and the test calls the same MCP tools
# that an agent calls.
#
#   PODMAN_ARGS   more arguments for podman run, split at spaces
set -euo pipefail
cd "$(dirname "$0")"

image=${1:-localhost/jupyter-ai-runner:latest}
podman image exists "$image" || { echo "tests/browser/chat_sidebar.sh: no image $image: ./build.sh makes it" >&2; exit 2; }
[ -d node_modules ] || npm install --no-fund --no-audit
work=$(mktemp -d)
parts=(chat_sidebar chat_cell chat_same)
cleanup() {
    podman rm -f -t 0 "${parts[@]/#/jupyter-test-$$-}" > /dev/null 2>&1 || true
    rm -rf "$work"
}
trap cleanup EXIT

read -r -a more <<< "${PODMAN_ARGS:-}"
run_part() {  # run_part PART: PART.mjs against a container of its own
    local part=$1 name=jupyter-test-$$-$1 dir=$work/$1 up=''
    mkdir -p "$dir"/{work,data}
    # AGENT=none: a shell in place of the agent, so that what is typed can be read back from a file.
    podman run -d --name "$name" --userns=keep-id --user "$(id -u):$(id -g)" --cap-drop=all \
        --security-opt=no-new-privileges -p 127.0.0.1::8888 -v "$dir/work:/work" -v "$dir/data:/data" \
        -e JUPYTER_TOKEN=chat-test -e AGENT=none "${more[@]}" "$image" > /dev/null || return 1
    for _ in $(seq 240); do
        if grep -q 'JupyterLab is up' <<< "$(podman logs "$name" 2>&1)"; then up=1; break; fi
        [ "$(podman inspect -f '{{.State.Running}}' "$name")" = true ] || break
        sleep 0.25
    done
    [ -n "$up" ] || { podman logs "$name" 2>&1 | tail -20; echo "FAIL  the server does not come up"; return 1; }
    URL="http://$(podman port "$name" 8888/tcp)" TOKEN=chat-test CONTAINER="$name" WORK_DIR="$dir/work" node "$part.mjs"
}
pids=()
for part in "${parts[@]}"; do run_part "$part" > "$work/$part.log" 2>&1 & pids+=("$!"); done
failed=0
for i in "${!parts[@]}"; do
    wait "${pids[$i]}" || failed=1
    echo "${parts[$i]}:"; cat "$work/${parts[$i]}.log"
done
[ "$failed" = 0 ]

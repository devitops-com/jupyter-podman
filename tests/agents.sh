#!/bin/bash
# tests/agents.sh [IMAGE] [NAME...]: does install-agent install the vendors' agents (claude, codex, copilot; default all),
# and are they still there, up to date by their own command, in a new container? Downloads several hundred megabytes from
# the vendors for each, so it takes minutes, side by side; needs no account. Default localhost/jupyter-ai-runner:latest.
# It touches nothing of an installation: each agent gets a container of its own on a throwaway HOME.
set -euo pipefail

image=${1:-localhost/jupyter-ai-runner:latest}
shift || true
agents=("$@"); [ $# -gt 0 ] || agents=(claude codex copilot)
podman image exists "$image" || { echo "tests/agents.sh: no image $image: ./build.sh makes it" >&2; exit 2; }
# An older version of each, to update from.
declare -A older=([claude]=2.1.350 [codex]=0.178.0 [copilot]=1.0.127)
work=$(mktemp -d)
id=jupyter-agents-test-$$
cleanup() {
    for a in "${agents[@]}"; do podman rm -f -t 0 "$id-$a" > /dev/null 2>&1 || true; done
    rm -rf "$work"
}
trap cleanup EXIT

run() {  # run AGENT COMMAND...: in a new container on the agent's HOME
    local agent=$1; shift
    podman run --rm --name "$id-$agent" --userns=keep-id --user "$(id -u):$(id -g)" --cap-drop=all \
        --security-opt=no-new-privileges -v "$work/$agent:/home/jupyter" --entrypoint /bin/bash "$image" -c "$1" < /dev/null
}
number() { grep -oE '[0-9]+\.[0-9]+\.[0-9]+' | sed -n 1p; }
try() {  # try AGENT: prints what it finds; the last line is ok or FAIL
    local agent=$1 before after
    mkdir "$work/$agent"
    run "$agent" "install-agent $agent ${older[$agent]}" || { echo "FAIL  $agent: not installed"; return; }
    before=$(run "$agent" "$agent --version" | number)
    [ "$before" = "${older[$agent]}" ] || { echo "FAIL  $agent: is '$before' in a new container, not ${older[$agent]}"; return; }
    run "$agent" "$agent update" || { echo "FAIL  $agent: $agent update"; return; }
    after=$(run "$agent" "$agent --version" | number)
    [ -n "$after" ] && [ "$after" != "$before" ] || { echo "FAIL  $agent: still '$after' after the update"; return; }
    case $agent in
        claude) run claude 'jq -e .mcpServers.jupyter ~/.claude.json && claude mcp get jupyter' ;;
        codex) run codex '/opt/agents.sh && codex mcp get jupyter' ;;
        copilot) run copilot 'copilot mcp list | grep jupyter' ;;
    esac || { echo "FAIL  $agent: does not have the Jupyter MCP server"; return; }
    echo "ok    $agent: $before installed, there in a new container, updated by itself to $after, has the notebook tools"
}
for agent in "${agents[@]}"; do try "$agent" > "$work/$agent.txt" 2>&1 & done
wait
failed=0
for agent in "${agents[@]}"; do
    tail -1 "$work/$agent.txt"
    tail -1 "$work/$agent.txt" | grep -q '^ok' || { failed=1; tail -20 "$work/$agent.txt" | sed 's/^/        /'; }
done
if [ "$failed" != 0 ]; then echo "tests/agents.sh: $image FAILS" >&2; exit 1; fi
echo "tests/agents.sh: $image passes"

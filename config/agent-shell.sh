#!/bin/bash
# agent-shell.sh [AGENT]: what runs in the terminal that an agent's icon in the Launcher opens (jupyter_server_config.py,
# AgentTerminals; image/agents.sh, part_launcher). The terminal ends with the agent. The agents need no options here:
# agents.sh has given each of them the Jupyter MCP server, the instructions and the model server.
cd "${JUPYTER_SERVER_ROOT:-/work}" 2> /dev/null || true
agent=${1:-opencode}

# The server may serve another model than at the container's start, or not be up yet: then an agent would offer to log in
# to a provider instead. The other agents do not use it.
case $agent in
    opencode|pi|codex)
        until problem=$(/opt/agents.sh models 2>&1 > /dev/null) || [ $? != 3 ] || [ ! -t 0 ]; do
            echo "$problem"
            read -r -p "Enter: ask the model server again. g: go on without it. " answer || break
            [ -z "$answer" ] || break
        done ;;
    claude) /opt/agents.sh models > /dev/null 2>&1 ;;                     # the length of the model's context may be another
esac

started=$SECONDS
if ! command -v "$agent" > /dev/null; then
    echo "$agent is not installed. To install it, in a terminal: install-agent $agent"
    status=127
elif [ "$agent" = opencode ]; then
    opencode --standalone                           # without it a server stays behind that runs in the background
    status=$?
else
    "$agent"
    status=$?
fi
# What an agent says that cannot start would be gone with its terminal.
if [ "$status" != 0 ] && [ $((SECONDS - started)) -lt 3 ] && [ -t 0 ]; then
    read -r -p "$agent ended at once, with status $status. Enter closes this terminal. "
fi
exit "$status"

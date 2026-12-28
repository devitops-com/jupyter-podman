#!/bin/bash
# The shell of a JupyterLab terminal (jupyter_server_config.py, terminado_settings): it starts the agent that install.sh
# --agent names, and is a plain bash once the agent has ended. The agents need no options here: agents.sh has given each
# of them the Jupyter MCP server, the instructions and the model server.
cd "${JUPYTER_SERVER_ROOT:-/work}" 2> /dev/null || true
agent=${AGENT:-opencode}

# The server may serve another model than at the container's start, or not be up yet: then an agent would offer to log in
# to a provider instead. The other agents do not use it; for them it is asked in the background, for whoever starts one
# of these by hand.
case $agent in
    opencode|pi|codex)
        until problem=$(/opt/agents.sh models 2>&1 > /dev/null) || [ $? != 3 ] || [ ! -t 0 ]; do
            echo "$problem"
            read -r -p "Enter: ask the model server again. g: go on without it. " answer || break
            [ -z "$answer" ] || break
        done ;;
    *) (/opt/agents.sh models > /dev/null 2>&1 &) ;;
esac

if [ -t 0 ] && [ "$agent" != none ]; then
    if ! command -v "$agent" > /dev/null; then
        echo "$agent is not installed yet. To install it: install-agent $agent"
    elif [ "$agent" = opencode ]; then
        opencode --standalone                       # without it a server stays behind that runs in the background
    else
        "$agent"
    fi
    echo "Agents in this container: opencode, pi. Others: install-agent"
fi
exec /bin/bash

#!/bin/bash
# The shell of a JupyterLab terminal (jupyter_server_config.py, terminado_settings): it starts the agent that install.sh
# --agent names, and is a plain bash once the agent has ended. The agents need no options here: agents.sh has given each
# of them the Jupyter MCP server, the instructions and the model server.
cd "${JUPYTER_SERVER_ROOT:-/work}" 2> /dev/null || true
agent=${AGENT:-opencode}
if [ -t 0 ] && [ "$agent" != none ]; then
    if ! command -v "$agent" > /dev/null; then
        echo "$agent is not installed yet. To install it: install-agent $agent"
    elif [ "$agent" = opencode ]; then
        opencode --standalone                       # without it a server stays behind that keeps running in the background
    else
        "$agent"
    fi
    echo "Agents in this container: opencode, pi. Others: install-agent"
fi
exec /bin/bash

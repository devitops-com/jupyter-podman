#!/bin/bash
# The shell of a JupyterLab terminal (jupyter_server_config.py, terminado_settings): it starts the agent that install.sh
# --agent names, and is a plain bash once the agent has ended. The agents need no options here: agents.sh has given each
# of them the Jupyter MCP server, the instructions and the model server.
cd "${JUPYTER_SERVER_ROOT:-/work}" 2> /dev/null || true
agent=${AGENT:-opencode}

# The server may serve another model than at the container's start, or not be up yet: then an agent would offer to log in
# to a provider instead.
until /opt/agents.sh models > /dev/null 2>&1; do
    [ -t 0 ] || break
    read -r -p "The model server $MODEL_SERVER_URL does not answer. Enter: ask again. g: go on without it. " answer || break
    [ -z "$answer" ] || break
done

start_agent() {
    # --standalone: without it OpenCode leaves a server running in the background. On a new HOME two that start at the same
    # moment get in each other's way, and one ends at once: it is tried again.
    [ "$agent" = opencode ] || { "$agent"; return; }
    SECONDS=0
    opencode --standalone || [ "$SECONDS" -gt 5 ] || { sleep 1; opencode --standalone; }
}
if [ -t 0 ] && [ "$agent" != none ]; then
    if command -v "$agent" > /dev/null; then
        start_agent
    else
        echo "$agent is not installed yet. To install it: install-agent $agent"
    fi
    echo "Agents in this container: opencode, pi. Others: install-agent"
fi
exec /bin/bash

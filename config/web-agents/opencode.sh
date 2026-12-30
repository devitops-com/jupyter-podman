#!/bin/bash
# opencode.sh PORT: OpenCode's web interface, for jupyter-server-proxy (jupyter_server_config.py). The same OpenCode as in
# the terminal, with the same settings and sessions. The model server may serve another model than at the last start.
/opt/agents.sh models || true
export OPENCODE_PASSWORD=$WEB_AGENT_PASSWORD
exec opencode serve --hostname 127.0.0.1 --port "$1"

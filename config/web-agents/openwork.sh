#!/bin/bash
# openwork.sh PORT: OpenWork's server with its web interface, for jupyter-server-proxy (jupyter_server_config.py).
# OpenWork starts two engines, OpenCode 1 and 2. ENGINE_V2_PREVIEW has the chats run on the second, which is
# /opt/openwork/engine (image/openwork/engine.sh); an address where nobody answers stands for the first, which is then not started. ALLOWED_HOSTS: Jupyter has checked the
# host's name already. The other three: no hosted models, no look for a newer version.
set -euo pipefail
work=${WORK_DIR:-/work}
/opt/agents.sh models || true                                  # the server may serve another model by now (agent-shell.sh)
export OPENWORK_ENGINE_V2_PREVIEW=1 OPENWORK_OPENCODE_BASE_URL=http://127.0.0.1:9 OPENWORK_ALLOWED_HOSTS='*' \
    OPENWORK_DISABLE_FREE_INFERENCE=1 OPENWORK_DISABLE_HOSTED_MODELS=1 OPENWORK_NO_UPDATE_CHECK=1
cd "$work"
exec /opt/node/bin/node /opt/openwork/node_modules/openwork-server/bin/openwork-server.mjs web --host 127.0.0.1 --port "$1" \
    --workspace "$work" --no-log-requests

#!/bin/bash
# health.sh --ready|--live: does JupyterLab answer (--live), and is its MCP server up as well (--ready)? For the health
# checks of quadlet/jupyter-ai-runner.container.in. /api answers without the token.
set -euo pipefail
curl -fsSk -m 5 -o /dev/null "http${JUPYTER_TLS:+s}://localhost:${PORT:-8888}/api"
[ "${1:-}" != --ready ] || compgen -G "${JUPYTER_RUNTIME_DIR}/jpserver-mcp-*.json" > /dev/null

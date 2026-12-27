#!/usr/bin/env bash
# Browser-feature tests for the jupyter-ai-runner stack (Playwright, host-side).
#
# Usage:
#   ./run.sh                 # test http://localhost:8888
#   ./run.sh http://10.10.0.9:8888   # test a different origin
#   npm run explore          # discover/verify DOM selectors (dump + screenshots)
#
# Env:
#   URL       target JupyterLab (default http://localhost:8888)
#   WORK_DIR  host dir mounted as /work in the container (default ../../work)
#
# The runner container uses --network=host, so localhost:8888 (and the MCP
# endpoint on localhost:3001) are directly reachable from the host. Each run
# creates a fresh timestamped scratch notebook in WORK_DIR (fresh JSD room,
# no interference with real notebooks) and writes screenshots + console logs
# to artifacts/<timestamp>/.
set -euo pipefail
cd "$(dirname "$0")"

if [ $# -gt 0 ] && [ "${1#-}" = "$1" ]; then URL="$1"; shift; fi
export URL="${URL:-http://localhost:8888}"
export WORK_DIR="${WORK_DIR:-$(cd ../.. && pwd)/work}"

if [ ! -d node_modules ]; then
    echo "[browser-tests] installing deps (first run)..."
    npm install --no-fund --no-audit
fi

echo "[browser-tests] URL=$URL WORK_DIR=$WORK_DIR"
node browser_tests.mjs "$@"

#!/bin/bash
# Shell command for JupyterLab terminals in this container — wired in
# jupyter_server_config.py via c.ServerApp.terminado_settings.shell_command.
#
# The Launcher's Terminal button IS the "talk to the agent" button: every
# terminal starts a Claude Code session here. A bare `claude` already has the
# Jupyter MCP server (user scope, registered at image build) and the
# pre-approved jupyter tool permissions (merged into ~/.claude/settings.json at
# startup), so no flags are needed. When claude exits (e.g. /exit), the
# terminal falls through to a plain bash shell — a bare shell is always one
# /exit away. Non-interactive uses skip claude entirely.
cd "${JUPYTER_SERVER_ROOT:-/work}" 2>/dev/null || true
if [ -t 0 ] && command -v claude >/dev/null 2>&1; then
    claude
fi
exec /bin/bash

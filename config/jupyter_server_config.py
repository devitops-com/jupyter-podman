"""Jupyter server config for the jupyter-ai-runner container.

Loaded via JUPYTER_CONFIG_DIR=/opt/config. Enables the server extensions this
workflow needs and points the server at the mounted workspace.
"""
import os

c = get_config()  # noqa: F821  (provided by Jupyter)

# --- server basics ---------------------------------------------------------
c.ServerApp.ip = "0.0.0.0"
c.ServerApp.port = int(os.environ.get("PORT", "8888"))
c.ServerApp.open_browser = False
c.ServerApp.allow_root = True
c.ServerApp.token = os.environ.get("JUPYTER_TOKEN", "")
c.ServerApp.root_dir = os.environ.get("WORK_DIR", "/work")

# --- server extensions -----------------------------------------------------
# jupyter_server_documents (JSD): live YDoc rooms (RTC) that the change feed
#   observes; also installs the YDoc session manager.
# jupyter_server_mcp: the MCP server the agent connects to (writes the runtime
#   info file that jupyter-server-mcp-proxy auto-discovers).
# jupyter_ai_tools: registers the notebook tools (read/edit/run cells).
# jupyter_change_feed: our push-based change detector (unix socket publisher).
# jupyter_janitor: room-management REST levers (list/free YRoom lifecycle —
#   the restart-free recovery lever for wedged room state).
#
# The notebook *tool list* is registered by jupyter-ai's
# `jupyter_server_mcp.tools` entry point (DEFAULT_JUPYTER_SERVER_MCP_TOOLS),
# which jupyter-server-mcp discovers automatically — no extra config needed.
c.ServerApp.jpserver_extensions = {
    "jupyter_server_documents": True,
    "jupyter_server_mcp": True,
    "jupyter_ai_tools": True,
    "jupyter_change_feed": True,
    "jupyter_janitor": True,
}

# --- optional TLS (secure context for non-localhost browsing) ----------------
# entrypoint.sh generates a self-signed pair when JUPYTER_TLS is set; serving
# https makes the origin a secure context, which the JSD frontend requires
# (unguarded crypto.randomUUID) — without it, Shift+Enter throws on LAN IPs.
if os.environ.get("JUPYTER_CERTFILE"):
    c.ServerApp.certfile = os.environ["JUPYTER_CERTFILE"]
    c.ServerApp.keyfile = os.environ["JUPYTER_KEYFILE"]

# --- persist JupyterLab user settings ----------------------------------------
# JupyterLab saves user settings (theme, etc.) via PUT /lab/api/settings into
# <user_settings_dir>, whose default is <JUPYTER_CONFIG_DIR>/lab/user-settings
# — inside the container fs, ephemeral with --rm. That is why themes and other
# settings survived plain reloads (server process keeps the file) but vanished
# on every container restart. Point it at the persisted data dir instead.
_lab_settings_dir = os.environ.get("LAB_USER_SETTINGS_DIR", "/data/lab-user-settings")
os.makedirs(_lab_settings_dir, exist_ok=True)
c.LabApp.user_settings_dir = _lab_settings_dir
c.LabServerApp.user_settings_dir = _lab_settings_dir

# --- JupyterLab terminals start a Claude Code session ------------------------
# The Launcher's Terminal button is the "talk to the agent" button: every
# terminal runs claude-shell.sh, which cds to the workspace and starts a bare
# `claude` (Jupyter MCP + tool permissions are pre-wired at user scope); when
# claude exits (/exit), the terminal falls through to a plain bash shell.
# Non-interactive shells skip claude. See claude-shell.sh.
c.ServerApp.terminado_settings = {
    "shell_command": ["/bin/bash", "/opt/config/claude-shell.sh"],
}
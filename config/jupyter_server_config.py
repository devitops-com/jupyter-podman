"""Jupyter server config for the jupyter-ai-runner container.

Loaded via JUPYTER_CONFIG_DIR=/opt/config. Enables the server extensions this
workflow needs and points the server at the mounted workspace.
"""
import hashlib
import hmac
import itertools
import os
import shutil

from jupyter_ai import DEFAULT_JUPYTER_SERVER_MCP_TOOLS
from jupyter_server_terminals.terminalmanager import TerminalManager

c = get_config()  # noqa: F821  (provided by Jupyter)

# --- server basics ---------------------------------------------------------
c.ServerApp.ip = "0.0.0.0"  # of the container; the systemd unit publishes the port (install.sh --listen)
c.ServerApp.port = int(os.environ.get("PORT", "8888"))
# A port that is taken is an error. The next one, which Jupyter would take, is
# not the one that is published and checked.
c.ServerApp.port_retries = 0
c.ServerApp.open_browser = False
# The token: a mounted file (the systemd unit), else JUPYTER_TOKEN, else none.
if os.environ.get("JUPYTER_TOKEN_FILE"):
    with open(os.environ["JUPYTER_TOKEN_FILE"]) as _token_file:
        _token = _token_file.readline().strip()
    if not _token:  # an empty token would mean: open to everyone
        raise SystemExit(f"the first line of {os.environ['JUPYTER_TOKEN_FILE']} is empty: no token")
else:
    _token = os.environ.get("JUPYTER_TOKEN", "")
c.ServerApp.token = _token
# Without a token the server answers to localhost alone, whoever can connect to
# it. Otherwise a web page could: one whose name is made to point at this machine
# (DNS rebinding) counts as the server's own page, and may open a terminal.
c.ServerApp.allow_remote_access = bool(_token)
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
# jupyter_app_launcher: the agents' icons in the Launcher.
#
c.ServerApp.jpserver_extensions = {
    "jupyter_server_documents": True,
    "jupyter_server_mcp": True,
    "jupyter_ai_tools": True,
    "jupyter_change_feed": True,
    "jupyter_janitor": True,
    "jupyter_app_launcher": True,
}

# --- the agent's tools --------------------------------------------------------
# What is in front in JupyterLab is the researcher's: the agent works in the
# background (patches/open_in_background.py). So of the tools that jupyter-ai
# registers it does not get those that act on whatever is in front: select_cell,
# execute_command (any command of JupyterLab) and the list of these commands.
c.MCPExtensionApp.use_tool_discovery = False
c.MCPExtensionApp.mcp_tools = [t for t in DEFAULT_JUPYTER_SERVER_MCP_TOOLS if not t.endswith(":select_cell")]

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
# The same goes for the workspaces (which tabs are open), and the config dir is
# read-only for the user of this container, so saving one there would fail.
_data_dir = os.environ.get("JUPYTER_DATA_DIR", "/data")
_lab_settings_dir = os.environ.get("LAB_USER_SETTINGS_DIR", f"{_data_dir}/lab-user-settings")
_lab_workspaces_dir = f"{_data_dir}/lab-workspaces"
for _dir in (_lab_settings_dir, _lab_workspaces_dir):
    os.makedirs(_dir, exist_ok=True)
c.LabApp.user_settings_dir = _lab_settings_dir
c.LabServerApp.user_settings_dir = _lab_settings_dir
c.LabApp.workspaces_dir = _lab_workspaces_dir
c.LabServerApp.workspaces_dir = _lab_workspaces_dir

# A browser stays logged in across restarts, for as long as the token is the
# same: the key that signs the login cookies is made of a random one, kept in the
# data dir, and the token. Jupyter's own does not know the token: a browser that
# was let in once, with an old token or none, would stay in for a month.
_key_file = f"{_data_dir}/login-key"
if not os.path.exists(_key_file):
    with open(os.open(_key_file, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600), "wb") as _f:
        _f.write(os.urandom(32))
with open(_key_file, "rb") as _f:
    c.ServerApp.cookie_secret = hmac.new(_f.read(), _token.encode(), hashlib.sha256).digest()

# --- live documents stay connected to their kernels ---------------------------
# jupyter-server-documents 0.3.3 frees the room of a notebook that no tab shows
# (after 1 to 6 minutes), and with it the room's connection to the kernel. Opened
# again, the notebook looks alive and refuses every Run; and what a cell that is
# still running prints is lost. So never: a room costs its notebook's size in
# memory, until the container stops.
c.YRoomManager.auto_free_interval = 10**9

# --- the chat beside the notebook ---------------------------------------------
# Terminals, where an agent runs, and the chat panel open in the right sidebar
# (labconfig/default_setting_overrides.json, patches/launcher.py) and not as one
# more tab over the notebook. custom/custom.css makes that sidebar wide enough.
c.LabApp.custom_css = True

# --- the agents, in the chat panel ---------------------------------------------
# The chat panel offers every agent it finds a program for: OpenCode and Pi, and
# Copilot where it has been installed. Without a default (install.sh --agent) the
# first message goes to none of them.
_personas = {"opencode": "OpenCodeAcpPersona", "pi": "PiAcpPersona", "copilot": "CopilotAcpPersona"}
_agent = os.environ.get("AGENT", "opencode")
if _agent not in _personas or not shutil.which(_agent):
    _agent = "opencode"
c.PersonaManager.default_persona_id = f"jupyter-ai-personas::jupyter_ai_acp_client::{_personas[_agent]}"
# Each agent has the Jupyter MCP server in its own configuration (image/agents.sh),
# for the terminal too. The chat would hand it over once more.
c.PersonaManager.builtin_mcp_servers = []

# --- terminals ------------------------------------------------------------------
# A terminal is a plain shell. An agent's icon in the Launcher (image/agents.sh,
# part_launcher) asks for a terminal by the name of the agent, and each click gets
# a new one, claude1, claude2 and so on, which runs the agent and ends with it. By
# such a name JupyterLab asks for it again too, when it brings back the tabs that
# were open before the server's last start.
c.ServerApp.terminado_settings = {"shell_command": ["/bin/bash"]}


class AgentTerminals(TerminalManager):
    agents = ("claude", "codex", "copilot", "opencode", "pi")

    def create(self, **kwargs):
        name = kwargs.get("name") or ""
        agent = name.rstrip("0123456789")
        if agent in self.agents:
            if name == agent:
                numbered = (f"{agent}{number}" for number in itertools.count(1))
                kwargs["name"] = next(free for free in numbered if free not in self.terminals)
            kwargs["shell_command"] = ["/bin/bash", "/opt/config/agent-shell.sh", agent]
        return super().create(**kwargs)


c.TerminalsExtensionApp.terminal_manager_class = AgentTerminals

# jupyter-ai-runner container

A single **podman** container that implements the target workflow: a researcher
*talks to an agent* instead of typing notebook cells; the agent *controls the
full Jupyter lifecycle* (create → fill → execute → inspect); the researcher
*watches the live notebook* and can *take over at any time*; and the agent *stays
in sync with the researcher's changes*.

Everything is built with **uv** (astral.sh) on **Python 3.14**. Node 22 runs the
**Claude Code CLI**, which the researcher starts from a **terminal inside the
JupyterLab web session** — the container terminal itself stays a log console.
The model backend is the **basalt** proxy (qwen4), passed in at run time — never
baked into the image.

## Architecture

```
  container terminal                browser :8888
  ┌──────────────────────┐         ┌───────────────────────────────────┐
  │ JupyterLab log       │         │ JupyterLab                        │
  │ console (server +    │         │  · researcher watches / edits /   │
  │ MCP logs stream here)│         │    runs notebooks live            │
  └──────────────────────┘         │  · Launcher → Terminal opens a    │
                                   │    web terminal that auto-starts  │
                                   │    the Claude Code TUI (agent)    │
                                   └───────────────┬───────────────────┘
                                                   │ MCP (stdio proxy)
                                                   ▼
                                  jupyter-server: jupyter-ai notebook
                                  tools · JSD live collaboration (CRDT)
                                                   │
                                                   ▼
                                   agent model calls ──► basalt (qwen4)
```

Layers:

1. **Jupyter stack** — `jupyter-ai==3.3.0` (registers the notebook MCP tools via
   its `jupyter_server_mcp.tools` entry point) + `jupyter_server_documents` (JSD
   RTC / live YDoc rooms) + `jupyterlab_notebook_awareness`. The agent gets MCP
   tools to create, edit, run, and read notebooks.
2. **Claude Code, started from the web session** — the container terminal is the
   JupyterLab **log console**; the agent lives in a **JupyterLab terminal**.
   Every terminal is wired (`config/jupyter_server_config.py` →
   `terminado_settings.shell_command`) to `config/claude-shell.sh`, which starts
   a bare `claude` in `/work`: the `jupyter` MCP server loads from **user-scope
   config** (registered at image build with `claude mcp add --scope user`, so no
   CLI flags and no approval prompt are needed), and the Jupyter tools are
   **pre-approved** via a `mcp__jupyter` allow rule merged into the copied
   `~/.claude/settings.json` at startup. When `claude` exits (`/exit`), the
   terminal falls through to a plain bash shell. Workspace instructions are
   copied to `~/.claude/CLAUDE.md` (user scope, container-local).
3. **Sync — re-read before acting.** JupyterLab merges the researcher's browser
   edits with the agent's MCP edits through the JSD CRDT, so nothing is clobbered.
   The instructions tell the agent to **re-read the notebook before it edits or
   runs cells**, keeping its view current. An interactive session cannot be
   *pushed* a message mid-session — that capability is SDK-only — so the agent
   re-reads rather than receiving an injected notice.

> **Optional — the ≤10 ms push harness.** An earlier design ran a
> `claude-agent-sdk` REPL (`harness/`) that subscribed a Jupyter server extension
> (`change_feed/`) to `YRoom.observe_jupyter_ydoc` and *injected* researcher
> edits into the live conversation within ≤10 ms. That is **push, not poll**:
> hitting 10 ms by polling would mean ≥100 Hz reads (a CPU hog, and waste when
> nothing changed), whereas the YDoc observer fires sub-millisecond in-process
> on a real update only (zero idle CPU). But programmatic injection exists
> **only in headless/SDK mode** — not in an interactive session — so it is not
> the default. Both pieces are still in the image: start the REPL with
> `podman exec -it jupyter-ai-runner jupyter-ai-runner` if you want proactive
> push instead.

## Build & run

```bash
cd container
./build.sh          # podman build -t jupyter-ai-runner:latest -f Containerfile .

# basalt backend comes from the host env (token is never baked in):
export ANTHROPIC_BASE_URL=http://10.10.0.9:8080
export ANTHROPIC_AUTH_TOKEN=...        # from this session's environment
export ANTHROPIC_MODEL=qwen4
./run.sh            # podman run -it --network=host ... → log console + JupyterLab
```

Then:
- The container terminal streams **JupyterLab's logs** — it is the log console.
- Open **http://localhost:8888** → JupyterLab (watch / edit / run notebooks).
- **Launcher → Terminal** opens a web terminal that starts a **Claude Code
  session** automatically. Talk to the agent:
  > *Write a notebook that simulates a point charge between two plates … and
  > draw its motion in 3D.*
- Or start the agent from the host shell:
  `podman exec -it -w /work jupyter-ai-runner claude`
- Inside `claude`, type `/exit` to drop that terminal to a plain bash shell.

The agent creates the notebook, fills cells, runs them through the kernel, reads
outputs (including plots via `read_cell_image`), and you watch it happen live.
Edit a cell yourself any time — the agent re-reads the notebook before it next
edits or runs, and JupyterLab's CRDT merge keeps both views consistent.

## Layout

```
container/
├── Containerfile          # python:3.14 + Node 22 + uv + jq + the stack
├── build.sh / run.sh      # podman build / run
├── entrypoint.sh          # JupyterLab log console + Claude config wiring
├── config/
│   ├── jupyter_server_config.py   # extensions + terminal shell_command
│   ├── claude-shell.sh            # terminal shell: starts claude → falls back to bash
│   └── AGENTS.md                  # workspace instructions → ~/.claude/CLAUDE.md
├── change_feed/           # (optional) YDoc observer → unix-socket push feed
│   └── jupyter_change_feed/{__init__,feed}.py
├── harness/               # (optional) claude-agent-sdk REPL + feed injection
│   └── jupyter_ai_runner/{__init__,harness,feed_client}.py
├── janitor/               # room-management REST levers (wedged rooms, zombies)
│   └── jupyter_janitor/{__init__,janitor}.py
├── patches/               # build-time hotfixes for pinned upstream bugs
│   └── jsd295_hotfix.py   # jupyter-server-documents PR #295 hunks (issue #268)
├── tests/
│   ├── test_harness_connect.py / test_feed_latency.py   # optional-harness tests
│   └── browser/           # Playwright headless-browser feature tests (below)
└── work/                  # mounted workspace (your notebooks)
```

## Browser feature tests

`tests/browser/` drives the real JupyterLab UI in headless Chromium
(Playwright) and asserts the behaviors this container depends on — the failure
classes that are invisible from the server side: an unguarded
`crypto.randomUUID()` on a non-secure origin, a kernel indicator stuck busy
after a restart, executed output that never mirrors back to the `.ipynb` on
disk.

```bash
cd container/tests/browser
./run.sh                # suite against http://localhost:8888 (pass a URL as $1)
./run.sh --explore      # dump DOM selector candidates + screenshots, no asserts
```

Scenarios: **S1 load-health** (secure-context + `crypto.randomUUID` present,
zero uncaught page errors, federation-warning inventory) · **S2 cell-run**
(type + Shift+Enter → output renders, indicator returns to idle) ·
**S3 kernel-restart** (restart via the REST API with the in-page xsrf cookie,
indicator recovers, notebook stays usable) · **S4 output-persist** (executed
output lands back in the `.ipynb` on disk).

Every run captures console messages, page errors, and failed requests into
`tests/browser/artifacts/<timestamp>/console.log`, plus screenshots per
scenario; a failing scenario additionally writes `fail-<name>.png` and a DOM
state dump (tab bar, active tab, cell counts), so the next debug round starts
from evidence. Log lines are timestamped for timing questions.

Two environment quirks the harness works around, worth knowing when you write
more scenarios: background document tabs stay **mounted** in the DOM, and
zombie server-side sessions are **auto-restored as extra tabs** on every load —
so bare `.jp-Cell` selectors hit hidden cells, and `waitForSelector`'s default
visible-state wait sees nothing while a restore races the tree-URL document
for activation. Scenarios therefore scope to `>> visible=true` and activate the
scratch tab explicitly (`ensureScratchActive`) — which also guarantees they
never type into the researcher's own notebook.

## Janitor levers

JSD exposes no room management over REST (the collaboration route is
websocket-only; deleting a room 500s), so a wedged room historically meant
restarting the container — and losing every terminal with it. `janitor/`
adds the missing levers:

| Route | Purpose |
|---|---|
| `GET /api/janitor/` | list document rooms (id, resolved path) |
| `POST /api/janitor/rooms/<id>/free` | graceful free of one room (stop + save + pop) |
| `POST /api/janitor/rooms/free-all` | free every document room |

Sessions and kernels stay on the standard `/api/sessions` and `/api/kernels`
routes. Freeing goes through JSD's own `delete_room`, so connected tabs get
their websockets closed (1001) and reconnect to a fresh room — which is also
how the stale-execution-marker wedge (upstream draft #10) clears without a
restart. POSTs enforce the cookie/`X-XSRFToken` pair; on untrusted networks
run with `JUPYTER_TOKEN` and/or `TLS=1`.

## Notes & knobs

- **Networking:** `run.sh` uses `--network=host`. The basalt backend is exposed
  on the host via rootlessport (`10.10.0.9:8080`), and rootless *bridge* NAT
  cannot hairpin to a host-exposed port — a bridged container gets "connection
  refused" reaching the model backend. Host networking lets the container reach
  basalt as the host does; JupyterLab then binds host `:8888` directly. (If your
  backend is reachable on the bridge network instead, you can drop `--network=host`
  and use `-p 8888:8888`.)
- **Claude config (copy-at-startup, isolated):** `run.sh` bind-mounts
  `${HOME}/.claude-basalt` **read-only** at `/opt/host-claude-config`, and
  `entrypoint.sh` copies `settings.json` into a *fresh container-local* `~/.claude`
  (the container runs as root, so its home is `/root`) and merges one addition
  into the copy: `permissions.allow += ["mcp__jupyter"]`, pre-approving the
  Jupyter tools for bare-`claude` starts (a web terminal can't pass
  `--allowedTools`). The agent inherits all your host Claude Code settings that
  matter — model, `modelSettings`, `theme`, `statusLine`, and the whole `env`
  block (base URL, model aliases, and the auth token) — but the host dir is
  **never written to**, so it cannot corrupt the live host session that uses the
  same dir as `CLAUDE_CONFIG_DIR`. Runtime state (sessions, `history.jsonl`) is
  created fresh inside the container and vanishes with `--rm`; `~/.claude.json`
  carries only the build-time MCP registration. The host `plugins/` dir is
  **not** copied (its `installed_plugins.json` holds host-absolute paths);
  plugins are installed fresh from the mounted repos below instead. Workspace
  instructions are copied to `~/.claude/CLAUDE.md` (user scope, container-local —
  keeps the mounted `/work` volume clean). Nothing secret is baked into an image
  layer.
- **Agent startup (MCP + permissions, no flags):** the `jupyter` MCP stdio
  server is registered at **user scope** at image build
  (`claude mcp add --scope user jupyter -- /opt/venv/bin/jupyter-server-mcp-proxy`),
  so any bare `claude` — in a JupyterLab terminal, via `podman exec`, anywhere —
  loads it with no approval prompt (user-scope servers are never gated; only
  project `.mcp.json` servers prompt). The proxy auto-discovers the running
  JupyterLab via the shared runtime dir. Tool permissions come from the
  settings merge above — allow rules in **user** settings work exactly like
  `--allowedTools` and are not gated by workspace trust. The entrypoint also
  pre-seeds `projects["/work"].hasTrustDialogAccepted` in `~/.claude.json`, so
  the first session never sees the folder-trust dialog — that dialog would
  otherwise keep the status line blank and hold back settings-file hooks until
  accepted.
- **Statusline + worktrees plugin:** `run.sh` also bind-mounts two host repos
  read-only — `~/git/claude-statusline` → `/opt/claude-statusline` (the
  `statusline.sh` script and the `worktrees` plugin marketplace) and
  `~/git/bash-git-prompt` → `/opt/bash-git-prompt` (`gitstatus.sh`, which
  `statusline.sh` calls for its git/branch section). The entrypoint wires them
  in: it symlinks `~/.claude/statusline.sh` to the repo script, places
  `gitstatus.sh` where `statusline.sh` expects it (`$HOME/git/bash-git-prompt`),
  registers the marketplace with `claude plugin marketplace add`, and installs +
  enables the plugin with `claude plugin install worktrees@claude-statusline -y`.
  `jq` is in the image (`statusline.sh` uses it heavily). All best-effort — a
  missing repo or failed install never blocks startup.
- **Terminals = Claude sessions:** every JupyterLab terminal runs
  `config/claude-shell.sh` (`terminado_settings.shell_command`): it cds to the
  workspace (`/work`) and starts `claude`; `/exit` (or a claude crash) falls
  through to plain bash; non-interactive shells skip claude. JupyterLab has **no
  public extension point for adding launcher items** (the launcher-extension
  module exports only its plugin; items would require `@jupyterlab/launcher`
  internals), so rather than hack a second "Claude" tile next to Terminal, the
  Terminal button itself is the Claude-session button. The web-terminal feature
  needs `jupyter_server_terminals`, which the stack already includes.
- **Internet:** the container has full egress; the agent may use `WebFetch`,
  `curl`, `pip`/`uv`/`npm`. Server-side `WebSearch` via basalt may be
  unavailable, so the workspace instructions steer the agent to `WebFetch`/`curl`.
- **Permissions:** the Jupyter server's tools (create/edit/run/read notebooks)
  are pre-approved via the settings merge — this container is trusted and driving
  Jupyter is its whole purpose. For per-call approval instead, drop the
  `mcp__jupyter` rule from the entrypoint merge. Note `list_all_commands` /
  `execute_command` additionally need a JupyterLab **browser tab** open (the
  command-toolkit extension); the notebook tools themselves use the server API
  and need no browser. The optional SDK harness defaults to
  `PERMISSION_MODE=acceptEdits`.
- **Auth token:** passed at `podman run` time (`ANTHROPIC_AUTH_TOKEN`), never in
  an image layer.
- **Jupyter token:** set `JUPYTER_TOKEN` for anything beyond a trusted host; the
  default is an open server on `0.0.0.0:8888`.
- **Browse via `localhost`, not the LAN IP:** running a cell in JupyterLab goes
  through the JSD frontend extension, which calls `crypto.randomUUID()`
  *unguarded* — and that API only exists in a **secure context**. On
  `http://<lan-ip>:8888` it is `undefined`, so Shift+Enter throws and the
  execute request never reaches the kernel (edits still sync; the agent's
  server-side path is unaffected). Use `http://localhost:8888` /
  `http://127.0.0.1:8888`; from another machine, tunnel
  (`ssh -L 8888:localhost:8888 <host>`) or put TLS in front of the server.
  Related: after a **kernel restart**, re-run definition cells first — kernel
  state is wiped, so later cells `NameError` until their dependencies re-execute.
- **TLS knob (`TLS=1 ./run.sh`):** serves https with a self-signed cert
  generated at container startup. The browser warns, but https is a *secure
  context* — which the JSD frontend requires (unguarded `crypto.randomUUID`) —
  so LAN-IP browsing stops breaking cell execution (upstream draft #3).
  `localhost` stays the zero-config http path.
- **Persisted Jupyter data dir:** `run.sh` mounts `container/data` at `/data`
  and sets `JUPYTER_DATA_DIR`, so JupyterLab settings, workspaces, and the
  runtime files survive container restarts — with `--rm` they were wiped every
  time. `data/` is git-ignored. Note that this covers server-side state only
  (fileid DB, secrets, runtime files): JupyterLab UI settings and workspaces
  live in the browser's localStorage, keyed by origin, so keep the origin
  stable (http vs https is a different origin) or they will appear lost.
- **Persisted claude state:** `run.sh` mounts `container/claude-data` at
  `/claude-state`; the entrypoint symlinks `~/.claude` and `~/.claude.json`
  into it, so onboarding/configuration state, history, and the agent's
  conversation transcripts survive container restarts (they used to reset,
  re-asking the setup questions every time). `settings.json` and `CLAUDE.md`
  are still re-copied from the host mount at startup (host is source of
  truth). `claude-data/` is git-ignored.

# jupyter-ai-runner container

A single **podman** container that implements the target workflow: a researcher
*talks to an agent* instead of typing notebook cells; the agent *controls the
full Jupyter lifecycle* (create → fill → execute → inspect); the researcher
*watches the live notebook* and can *take over at any time*; and the agent *stays
in sync with the researcher's changes*.

The image is **distroless**, runs **without root**, and has one Python: the
**CPython 3.14** that **uv** (astral.sh) installs and manages ([the image](#the-image)).
**systemd** brings it up, at boot too, with your folders mounted. The researcher
starts the **Claude Code CLI** from a **terminal inside the JupyterLab web
session**; the server's log is in the journal.
The model backend is the **basalt** proxy (qwen4), passed in at run time — never
baked into the image.

## Architecture

```
  systemd --user                    browser :8888
  ┌──────────────────────┐         ┌───────────────────────────────────┐
  │ jupyter-ai-runner    │         │ JupyterLab                        │
  │ (Quadlet): container │         │  · researcher watches / edits /   │
  │ + your mounts; log   │         │    runs notebooks live            │
  │ in the journal       │         │  · Launcher → Terminal opens a    │
  └──────────────────────┘         │    web terminal that auto-starts  │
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
2. **Claude Code, started from the web session** — the agent lives in a
   **JupyterLab terminal**.
   Every terminal is wired (`config/jupyter_server_config.py` →
   `terminado_settings.shell_command`) to `config/claude-shell.sh`, which starts
   a bare `claude` in `/work`: the `jupyter` MCP server loads from **user-scope
   config** (`config/claude.json`, merged into `~/.claude.json` at startup, so no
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
./build.sh            # localhost/jupyter-ai-runner:latest, from image/Containerfile
tests/image.sh        # does the image work?              (seconds; no network, own folders)
tests/unit.sh         # does systemd bring it up?         (seconds; leaves an installation alone)
./install.sh --now    # write the systemd unit, start it, and wait until it is up
```

`install.sh` prints the address and where the token is; open
`http://localhost:8888/lab?token=<token>` once per browser. After that:

| | |
|---|---|
| Log | `journalctl --user -u jupyter-ai-runner -f` |
| Stop, start, restart | `systemctl --user stop jupyter-ai-runner` (`start`, `restart`) |
| After a rebuild | `./install.sh --now` (it keeps the options of the last install) |
| Remove | `systemctl --user stop jupyter-ai-runner`, then delete `~/.config/containers/systemd/jupyter-ai-runner.container` and run `systemctl --user daemon-reload` |

### Your folders

systemd starts the container with them mounted. A folder on a disk or share of its
own is waited for: `install.sh` notes the mount point, and the service tries again
every 10 seconds until something is mounted there.

| In the container | On the host | Option |
|---|---|---|
| `/work`, the notebooks | `./work` | `--work-dir DIR` |
| `/data`, JupyterLab's settings and databases | `./data` | `--data-dir DIR` |
| `/claude-state`, transcripts, history, plugins | `./claude-data` | `--state-dir DIR` |
| Claude Code's settings, read-only | `~/.claude-basalt/settings.json` | `--claude-config DIR` |
| anything else | your choice | `--mount SRC[:DST][:ro]`, repeatable |

```bash
./install.sh --now --mount ~/git/my-project --mount /mnt/measurements:/work/measurements:ro
```

Without a target a folder appears under `/work` by its own name, so JupyterLab
shows it. `./install.sh --help` lists every option.

### Talk to the agent

- Open JupyterLab, then **Launcher → Terminal**: a web terminal that starts a
  **Claude Code session** by itself.
  > *Write a notebook that simulates a point charge between two plates … and
  > draw its motion in 3D.*
- Or from the host's shell: `podman exec -it -w /work jupyter-ai-runner claude`
- Inside `claude`, type `/exit` to drop that terminal to a plain bash shell.
- The model server, its token and the model come from the `env` block of
  `~/.claude-basalt/settings.json`, as for a Claude Code session on the host.

The agent creates the notebook, fills cells, runs them through the kernel, reads
outputs (including plots via `read_cell_image`), and you watch it happen live.
Edit a cell yourself any time — the agent re-reads the notebook before it next
edits or runs, and JupyterLab's CRDT merge keeps both views consistent.

## The image

Three build stages, on the pattern of
[basalt-podman](https://github.com/devitops-com/basalt-podman):

| Stage | What it makes |
|---|---|
| `pyvenv` | uv at one version by Astral's installer (astral.sh), the CPython 3.14 it manages, and `/opt/venv` from `uv.lock`: every package at one version, by its hash. Claude Code is among them: the program inside the `claude-agent-sdk` wheel |
| `toolbox` | bash, git, curl, jq, openssl and the usual text and file tools, as files out of Debian's packages, with the package records that vulnerability scanners read |
| runtime | `gcr.io/distroless/cc-debian13`, plus the two above |

- **It has a shell, on purpose.** A JupyterLab terminal is one, Claude Code needs
  one for its Bash tool, and `!command` in a notebook runs one. It has **no**
  system Python, package manager, compiler, Perl, Node.js, pip or setuid program.
- **It does not run as root.** The unit runs it as your own user id
  (`UserNS=keep-id`), without capabilities, so what it writes to your folders is
  yours. A plain `podman run` gets `nobody`.
- **The image's packages are read-only.** Notebooks and terminals run on a second
  venv, `~/.venv`, which sees all of them and takes new ones:
  `uv pip install <package>`, or `!uv pip install <package>` in a notebook. What
  was added ends with the container, and has to come as a wheel: there is no
  compiler. Packages that are in the image keep the image's version; for another one,
  `env -u UV_CONSTRAINT uv pip install <package>`. To keep a package, add it to `pyproject.toml`, run `uv lock`, rebuild.
- **Updates:** `uv lock --upgrade-package <name>` for a Python package or, with
  `claude-agent-sdk`, Claude Code; `PULL=newer ./build.sh --no-cache` for Debian's
  and distroless's fixes.

The build ends with `image/image-check.py`, which runs inside the finished image
and stops the build when something is missing, or there that should not be.

## Layout

```
.
├── image/
│   ├── Containerfile      # the three stages
│   ├── entrypoint.sh      # Claude config wiring, then JupyterLab until it is stopped
│   ├── health.sh          # the unit's health checks
│   └── image-check.py     # the image checks itself at the end of the build
├── pyproject.toml, uv.lock   # the Python packages, Claude Code included
├── build.sh               # podman build
├── install.sh             # the systemd unit, from quadlet/jupyter-ai-runner.container.in
├── config/
│   ├── jupyter_server_config.py   # extensions + terminal shell_command
│   ├── kernel.json                # notebooks run on ~/.venv
│   ├── claude.json                # MCP server + workspace trust → ~/.claude.json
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
│   ├── image.sh           # the running image: user, notebooks, agent, stop
│   ├── unit.sh            # the systemd unit: mounts, token, health, restart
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
cd tests/browser
./run.sh                # suite against http://localhost:8888 (pass a URL as $1), with install.sh's token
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
| `POST /api/janitor/rooms/<id>/free` | graceful free of one room (save + stop); its kernel is connected to the new one. 409: the document cannot be saved, and is kept |
| `POST /api/janitor/rooms/free-all` | free every document room |

Sessions and kernels stay on the standard `/api/sessions` and `/api/kernels`
routes. Freeing goes through JSD's own `delete_room`, so connected tabs get
their websockets closed (1001) and reconnect to a fresh room — which is also
how the stale-execution-marker wedge (upstream draft #10) clears without a
restart. Every route asks for JupyterLab's login, and a POST from a browser session
also for the `X-XSRFToken` header.

## Notes & knobs

- **Networking:** the container has a network of its own, with access to the
  internet, and JupyterLab is published on `127.0.0.1:8888` (`--listen ADDR:PORT`).
  Nothing else of the host is in reach over it: not its loopback services, not the
  desktop's X11 socket. The MCP server on port 3001, which knows no token, stays
  inside.
- **A model server on this machine** (Basalt) is `host.containers.internal` for the
  container. The entrypoint puts that in place of the host's address in the copied
  `settings.json`, so the host's file stays as it is. The server has to listen on
  more than the host's loopback.
- **Claude config (copy-at-startup, isolated):** the unit mounts
  `~/.claude-basalt/settings.json`, that one file, **read-only**, and
  `entrypoint.sh` copies `settings.json` into the container's own `~/.claude`
  (`/home/jupyter/.claude`) and merges one addition
  into the copy: `permissions.allow += ["mcp__jupyter"]`, pre-approving the
  Jupyter tools for bare-`claude` starts (a web terminal can't pass
  `--allowedTools`). The agent inherits all your host Claude Code settings that
  matter — model, `modelSettings`, `theme`, `statusLine`, and the whole `env`
  block (base URL, model aliases, and the auth token) — but the host dir is
  **never written to**, so it cannot corrupt the live host session that uses the
  same dir as `CLAUDE_CONFIG_DIR`. The copy, auth token included, lies in
  `claude-data/` on the host, readable by you alone. The host `plugins/` dir is
  **not** copied (its `installed_plugins.json` holds host-absolute paths);
  plugins are installed fresh from the mounted repos below instead. Workspace
  instructions are copied to `~/.claude/CLAUDE.md` (user scope, container-local —
  keeps the mounted `/work` volume clean). Nothing secret is baked into an image
  layer.
- **Agent startup (MCP + permissions, no flags):** the `jupyter` MCP stdio
  server (`/opt/venv/bin/jupyter-server-mcp-proxy`) is registered at **user
  scope**: the entrypoint merges `config/claude.json` into `~/.claude.json` on
  every start, so any bare `claude` — in a JupyterLab terminal, via `podman exec`, anywhere —
  loads it with no approval prompt (user-scope servers are never gated; only
  project `.mcp.json` servers prompt). The proxy auto-discovers the running
  JupyterLab via the shared runtime dir. Tool permissions come from the
  settings merge above — allow rules in **user** settings work exactly like
  `--allowedTools` and are not gated by workspace trust. The same merge
  sets `projects["/work"].hasTrustDialogAccepted`, so
  the first session never sees the folder-trust dialog — that dialog would
  otherwise keep the status line blank and hold back settings-file hooks until
  accepted.
- **Statusline + worktrees plugin:** `install.sh` also mounts two host repos
  read-only, where they exist — `~/git/claude-statusline` → `/opt/claude-statusline` (the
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
  `curl` and `uv pip install`. Server-side `WebSearch` via basalt may be
  unavailable, so the workspace instructions steer the agent to `WebFetch`/`curl`.
- **Permissions:** the Jupyter server's tools (create/edit/run/read notebooks)
  are pre-approved via the settings merge — this container is trusted and driving
  Jupyter is its whole purpose. For per-call approval instead, drop the
  `mcp__jupyter` rule from the entrypoint merge. Note `list_all_commands` /
  `execute_command` additionally need a JupyterLab **browser tab** open (the
  command-toolkit extension); the notebook tools themselves use the server API
  and need no browser. The optional SDK harness defaults to
  `PERMISSION_MODE=acceptEdits`.
- **Auth token:** the model server's token is in the host's `settings.json`, never
  in an image layer, the unit or a process list.
- **Jupyter token:** `install.sh` makes one on the first install, in
  `~/.config/jupyter-ai-runner/token`, readable by you alone. A browser that has
  logged in stays so across restarts, until the token changes. `--no-token` leaves
  JupyterLab open to every user of this machine, with a shell and the agent's
  credentials; it then answers to `localhost` alone.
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
- **TLS (`./install.sh --tls`):** serves https with a self-signed cert
  generated at container startup. The browser warns, but https is a *secure
  context* — which the JSD frontend requires (unguarded `crypto.randomUUID`) —
  so LAN-IP browsing stops breaking cell execution (upstream draft #3).
  `localhost` stays the zero-config http path.
- **Persisted Jupyter data dir:** `data/` is `/data`, so
  JupyterLab settings, workspaces (which tabs are open), the file id database and
  the login cookie key survive container restarts. The runtime files do not:
  they describe processes, and those of a dead server mislead the next one.
  `data/` is git-ignored.
- **Stopping:** on `systemctl --user stop` the server first saves the open
  notebooks and stops the kernels; the container ends after that (at most 60 s).
- **Persisted claude state:** `claude-data/` is
  `/claude-state`; the entrypoint symlinks `~/.claude` and `~/.claude.json`
  into it, so onboarding/configuration state, history, and the agent's
  conversation transcripts survive container restarts (they used to reset,
  re-asking the setup questions every time). Written anew on every start:
  `settings.json` (from the host's) and `CLAUDE.md` (from `config/AGENTS.md`).
  `claude-data/` is git-ignored.

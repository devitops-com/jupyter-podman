# jupyter-podman: building, testing, releasing

For whoever changes this repository. [README.md](README.md) is the user's side, [SECURITY.md](SECURITY.md) what is
protected and how a release is verified. `make` lists every workflow as a command.

## Layout

| | |
|---|---|
| `image/Containerfile` | the image: [its stages](#the-image) |
| `image/entrypoint.sh` | PID 1: the venv for notebooks, the agents, TLS, then JupyterLab until it is stopped |
| `image/agents.sh` | gives each agent the notebook tools, the instructions and the model server; at every start, and after `install-agent` |
| `image/install-agent.sh` | `install-agent` in the container: the commercial agents, by their vendors' installers |
| `image/health.sh` | the unit's health checks |
| `image/image-check.py` | the image checks itself at the end of the build |
| `image/opencode-web.js`, `image/openwork/`, `image/openworker/` | what the build needs for [the web agents](#the-web-agents) |
| `image/pi-acp/`, `image/notices.sh` | the adapter between JupyterLab's chat and Pi; the collector of npm packages' licences |
| `config/` | JupyterLab's configuration, the agents' (`opencode.json`, `pi/`), the instructions every agent gets (`AGENTS.md`), what runs in an agent's terminal (`agent-shell.sh`) and behind a web agent's icon (`web-agents/`), [the chat beside the notebook](#the-chat-beside-the-notebook) (`labconfig/`, `custom/`) |
| `pyproject.toml`, `uv.lock` | the Python packages, each at one version, by its hash |
| `janitor/`, `change_feed/`, `harness/` | this repository's own packages: [the janitor](#the-janitor), and [an experiment](#the-change-feed-and-the-repl) |
| `exporters/` | [a notebook as a PDF, Word or OpenDocument file](#exports) |
| `patches/` | a fix for a bug of jupyter-server-documents that is not released yet; [the agent works in the background, and what the Launcher opens](#the-chat-beside-the-notebook) |
| `build.sh`, `install.sh`, `quadlet/` | build the image; write the systemd unit from the template |
| `get.sh`, `release.sh`, `.github/` | the installer of a release; [releases](#releases) and CI |
| `tests/` | [the tests](#tests) |

## Build and install from the checkout

```bash
./build.sh            # localhost/jupyter-ai-runner:<git describe> and :latest
make test             # does it work? About two minutes, no network, leaves an installation alone
./install.sh --now    # write the systemd unit, start it, and wait until it is up
```

`install.sh` is the one that a release has too: `./install.sh --help` lists its options. In a checkout the three folders
are `work/`, `data/` and `home/` beside it, which git ignores. The unit names the image by its ID, so a rebuild changes
nothing until `install.sh` runs again.

The first build takes some minutes, most of them for OpenCode's packages; later ones take what changed.

## The image

| Stage | What it makes |
|---|---|
| `pyvenv` | uv at one version by Astral's installer (astral.sh), the CPython 3.14 it manages, and `/opt/venv` from `uv.lock` |
| `bun` | Bun, which both agents are compiled with; for the build only |
| `opencode` | OpenCode, compiled from its source (below) |
| `opencode-web` | OpenCode's web interface, taken out of the project's release program |
| `node` | Node.js, for building the interfaces of OpenWork and OpenWorker, and for running OpenWork; its program alone goes into the image |
| `openwork`, `openworker` | [the web agents](#the-web-agents) |
| `typst`, `pandoc` | the two programs behind [the exports](#exports), and what they need |
| `pi` | Pi's release program, and `pi-acp`, the adapter for JupyterLab's chat, as one file of JavaScript |
| `git` | git, compiled from its project's release: Debian's lacks fixes of security faults |
| `toolbox` | bash, curl, jq, ripgrep and the usual tools, as files out of Debian's packages, with their package records and copyright files |
| runtime | `gcr.io/distroless/cc-debian13`, plus the above |

- **It has a shell, on purpose.** A JupyterLab terminal is one, the agents run their commands in one, and `!command` in a
  notebook does. It has no system Python, package manager, compiler, Perl, pip or setuid program. Node.js is there for
  OpenWork alone, and not in PATH.
- **OpenCode is compiled here,** because its own release program has Anthropic's Agent SDK compiled into it (for running
  Claude Code from within OpenCode), and that is not open source. The source has a stand-in for it, which the build puts
  in its place. What this copy lacks is that one provider. Its web interface comes out of the project's release program,
  as files: built from the source it is the same, after ten minutes on 24 processors. It is no build of the OpenCode
  project, and the project has nothing to do with this one.
- **`pi-acp` runs on the Bun inside Pi's program** (`BUN_BE_BUN=1`), so it needs no other JavaScript runtime. The
  test of the chat panel would show it if a later Pi came without.
- **Nothing in it is writable** for the user it runs as, but for HOME, `/venv` and the mount points. `/venv` sees every
  package of `/opt/venv` and takes new ones; it ends with the container, because the next image has another Python or
  other packages.
- **HOME is the user's folder** and outlives the container. `~/.local/bin` and `~/.opencode/bin` come first in PATH, so a
  program that the user installs there goes before the image's: a newer OpenCode, for example
  (`opencode upgrade --method curl`), which then also stays when a newer image has overtaken it.

### How the agents get their configuration

An agent's files in HOME are the user's. Where an agent reads a second configuration, `agents.sh` writes that one:

| Agent | What this container adds | The user's own |
|---|---|---|
| OpenCode | `/tmp/agents/opencode.json` (`OPENCODE_CONFIG`) | `~/.config/opencode/opencode.json`; what it says, in plain JSON, of the server `jupyter` and the provider `local` wins, and so does every permission |
| Pi | an extension, `config/pi/`, linked into `~/.pi/agent/extensions` | everything else in `~/.pi/agent` |
| Codex | `/tmp/agents/codex.toml` (`/etc/codex/config.toml`) | `~/.codex/config.toml` |
| Copilot | entries in `mcp-config.json`, `config.json`, `permissions-config.json` | the rest of these files |
| Claude Code | entries in `~/.claude.json` and `~/.claude/settings.json`, the length of the model's context among them where they name the model server; the instructions as `~/.claude/rules/jupyter.md` | the rest; `CLAUDE.md` |

- **The notebook tools** come from the MCP server of `jupyter-server-mcp` on port 3001 of the container, which only the
  container reaches. OpenCode talks to it over HTTP, because it waits two seconds for a server at its start, and the
  proxy that the others use may take longer.
- **The model server** is asked for its models at every start, and again when an agent's icon starts it (`GET
  /v1/models`), but not when it is started by hand in a shell. When it does not answer, what it served last time counts. The chat panel's agents keep what there was at
  the start: after a change of the model, restart the service. In the container this machine is `host.docker.internal`; `install.sh` puts that in place of the
  machine's own name and address. (Podman's own name for it is `host.containers.internal`, but a Basalt without an API
  key answers only to names it knows.)
- **The chat panel** finds an agent by its program. `builtin_mcp_servers` is empty, or each agent would get the notebook
  tools twice.

## Tests

| | |
|---|---|
| `tests/image.sh` | the running image: the user, notebooks, both agents from a prompt to a notebook, the chat panel, the web agents' pages, a PDF, the commercial agents' configuration, the token, the stop. `model_stub.py` stands in for the model, so it needs no network and always goes the same way |
| `tests/unit.sh` | `install.sh` with its options, and the service that Quadlet makes of its unit, under this user's systemd by another name |
| `tests/release.sh` | the files of a release: `get.sh` installs from them, and refuses what is not theirs |
| `tests/agents.sh` | `install-agent` with the vendors' real installers, an older version first, and each agent's own update. Large downloads; run it before a release |
| `tests/browser/chat_sidebar.sh` | [the chat beside the notebook](#the-chat-beside-the-notebook), and the web agents, each from a prompt to a notebook, in a headless browser and a container of its own; about a minute and a half. Needs Node.js, and Chrome or Chromium, on the host (`npx playwright install chromium` in `tests/browser` fetches one) |
| `tests/browser/run.sh` | a JupyterLab that is up, in a headless Chromium, below |
| `tests/test_feed_latency.py`, `tests/test_harness_connect.py` | for [the experiment](#the-change-feed-and-the-repl) |

On GitHub, `test.yml` builds the image and runs the first three, and the chat's, for every pull request and every push to
`main`.

### Browser tests

`tests/browser/run.sh [URL]` runs against a JupyterLab that is up (default `http://localhost:8888`, with `install.sh`'s
token): **S1** load, **S2** run a cell, **S3** restart the kernel, **S4** the output lands in the file, **S5** two
restarts in a row. They make a scratch notebook of their own. Do not run them while your own notebooks are open side by side.

They need work: S3 fails about one time in five, because the status of the kernel stays on "Starting" after a restart
through the REST API (a fault of jupyter-server-documents, not of this image), and some of them can pass although
nothing ran. They are no gate for a release. Each run leaves the console's messages and screenshots in
`tests/browser/artifacts/`.

For whoever writes more of them: tabs in the background stay in the page, and sessions that are left over come back as
extra tabs on every load. So a bare `.jp-Cell` finds hidden cells: limit it with `>> visible=true`, and bring the scratch
notebook to the front first (`ensureScratchActive`).

## Things worth knowing

- **Live documents need a secure context.** Running a cell calls `crypto.randomUUID()`, which a browser has on
  `localhost` and over https only. On `http://<address>:8888` Shift+Enter throws, and nothing reaches the kernel.
- **A notebook's live document is never freed** (`auto_free_interval`). jupyter-server-documents 0.3.3 frees it a few
  minutes after its last tab is closed, and with it the connection to the kernel: opened again, the notebook refuses
  every run.
- **`open_file`, `run_all_cells` and `run_cell`** go through the browser. With two tabs open both get the command, and the
  first answer counts. With none, `run_cell` runs on the server.
- **An agent sees the researcher's edits when it reads the notebook again.** `config/AGENTS.md` tells it to do that
  before it edits or runs.
- **The agents' icons** come from [jupyter-app-launcher](https://github.com/trungleduc/jupyter_app_launcher), which puts
  what a file describes into the Launcher. `agents.sh` writes that file, one entry for each agent that is installed. A
  click calls JupyterLab's own command for a new terminal, with the agent's name; the server runs the agent in a terminal
  with such a name (`AgentTerminals` in `config/jupyter_server_config.py`), and closes it with the agent. Only an agent
  that fails within its first three seconds waits for Enter, so that its message can be read. Entries of your own: a
  `jp_app_launcher_*.yaml` in `jupyter_app_launcher/` in the data folder.
- **Claude Code's status line:** `install.sh` mounts `~/git/claude-statusline` and `~/git/bash-git-prompt` read-only
  where they exist, and `agents.sh` sets up the status line and the worktrees plugin from them.

### The chat beside the notebook

| | What it does |
|---|---|
| `config/labconfig/default_setting_overrides.json` | puts terminals and web agents into the right sidebar, and switches off JupyterLab's question about news, which covered the agent's input line. An answer of "no" would have it look for a newer JupyterLab, so that is off too. A notebook that names no kernel gets Python, without a question in front of what the user types. The user's own settings win over it |
| `config/labconfig/page_config.json` | switches off the part of jupyter-app-launcher that adds a second view of notebooks |
| `config/custom/custom.css` | the sidebar's least width while it shows a terminal, a web agent or the chat; three agents' logos that are black, in a dark theme |
| `patches/launcher.py` | The chat panel is in the right sidebar, and a new chat opens there: the Launcher, the command palette and the file browser's menu use the option of jupyterlab-chat for that. jupyter-app-launcher shows logos under *Console*, reads its file at every load of the page, and runs nothing from it, nor reads one in the work folder. An [export](#exports) to HTML asks nothing. The changed scripts get new names, because browsers keep a script for a year |
| `patches/open_in_background.py` | What the agent opens stays in the background, always, and what is in front stays there with the keyboard. `open_file` and `create_notebook` open with the option `background` of `jupyterlab-ai-commands`. `run_all_cells` runs the notebook that it is given and not the one in front, one cell after the other |
| `config/jupyter_server_config.py`, `mcp_tools` | the agent's tools: jupyter-ai's, without `select_cell` and `execute_command`, which act on whatever is in front |

### The web agents

Each is a web server in the container that [jupyter-server-proxy](https://github.com/jupyterhub/jupyter-server-proxy) starts
with the first click on its icon and leads to: `c.ServerProxy.servers` in `config/jupyter_server_config.py`, and a start
script in `config/web-agents/`, which gives it the model server, the notebook tools and the password.

| | |
|---|---|
| **The side** | the proxy's extension opens a tab in the main area. `patches/launcher.py` gives the panel the type `Web Agent`, and JupyterLab's own setting for the layout puts that to the right, as it does with terminals |
| **Other ports** | `/proxy/PORT/` would lead to every port of the container, and there is no option against it. An entry of the name `proxy` comes before that rule, and leads nowhere |
| **The stop** | simpervisor, which starts the servers, replaces Jupyter's handler for SIGTERM: open notebooks would not be saved. `simpervisor.atexitasync.signal_handler_set` keeps it from that; `entrypoint.sh` stops the web agents after Jupyter. `tests/image.sh` stops a container with all three running |
| **Forged requests** | the proxy does not check for them (XSRF). `_own_pages_only` in the configuration refuses what a page of another address sends |
| **Answers piece by piece** | the proxy passes on a compressed answer without saying so: `Accept-Encoding: identity` |

### Exports

`exporters/` has what nbconvert lacks: an export to PDF without LaTeX, those to Word and OpenDocument, and in HTML tables that look
as in the others, with lines. JupyterLab takes
formulas and pictures in more forms than Typst and pandoc do, so both have them put into one form first.

- **PDF** (`pdf.py`): [Typst](https://typst.app) and its package [Callisto](https://typst.app/universe/package/callisto)
  show the notebook, which takes a second and 55 MB. nbconvert's own needs LaTeX. pandoc with Typst makes PDFs too, but stops at
  a broken picture, and leaves out formulas that JupyterLab shows. Typst stops at the first formula or picture that it cannot
  read: then the exporter tries them one by one, and a second pass shows such a formula as it was written, and a link in the
  place of the picture.
- **Word, OpenDocument** (`office.py`): [pandoc](https://pandoc.org) makes them of nbconvert's HTML. Of the notebook itself it would
  leave out HTML tables, `<img>` pictures and the formulas in outputs. The pictures are in the HTML, so it reads no file
  and fetches nothing: a notebook from someone else could name any. `--sandbox` sees to that for Word, `--variable=notebook` for
  OpenDocument. The pages are A4 by `a4.docx` and `a4.odt`, which the build makes. The lines of the tables come from `a4.docx` and
  `odt.lua`, and their widths from `columns.lua`: LibreOffice makes all columns the same otherwise, and cuts off formulas.
- **Formulas in Word** (`docx.lua`, a filter for pandoc): they are right for Word itself, but LibreOffice shows a box for `{}` in
  `{}^{14}C` and for the space in `\int_a^b\, f`, and `\lim_x \frac{a}{b}` as an error or with "lim" in the numerator. `docx.lua` writes
  these in a form that both show right. The agents' command for `.docx` has it too.
- **Formulas in OpenDocument** (`odt.lua`, an output format for pandoc): LibreOffice reads them in its own language, StarMath, and
  pandoc 3.15 writes that with faults. `[0, ∞)`, `g t`, `C ∫` and sums with longer limits were garbled, fractions in the text tiny.
  `odt.lua` corrects them, puts display formulas into lines of their own and makes wide pictures and tables fit. The agents'
  command for `.odt` has it too, and stops at a formula or picture that would be missing. When a newer pandoc does all this, it can
  go: compare a file of `--to=odt` in LibreOffice, not only in the tests.
- **HTML** (`page.py`, `templates/ruled/`): nbconvert's page, with lines in the tables, and with their formulas in one piece: MathJax 2
  takes a table's column for narrower than it is, and broke them. JupyterLab asks at this export
  whether to sanitize it, and nbconvert 7.18 then shows `<p>` and `<h2>` as text: `patches/launcher.py` takes the question out.
- **LaTeX:** nbconvert's own, which needs pandoc, a program of 176 MB, and Typst for SVG pictures
  (`config/jupyter_nbconvert_config.py`).
- **Not in the menu** (`config/jupyter_server_config.py`), but in `jupyter nbconvert`: slides, scripts, reStructuredText and
  AsciiDoc, whose plots come out as text.

The build takes those of nbconvert out that need LaTeX or a browser: an agent that finds `webpdf` in the list sets out to
install one.

### The janitor

jupyter-server-documents has no way to manage its live documents over REST, so one that is stuck used to cost a restart,
and every kernel with it. `janitor/` adds what is missing:

| Route | |
|---|---|
| `GET /api/janitor/` | list the documents (id, path) |
| `POST /api/janitor/rooms/<id>/free` | save and close one; open tabs connect to a new one, which gets its kernel back. 409: it cannot be saved, and is kept |
| `POST /api/janitor/rooms/free-all` | all of them |

Each asks for JupyterLab's login. With the token, from the host:

```bash
curl -X POST -H "Authorization: token $(cat ~/.config/jupyter-ai-runner/token)" http://localhost:8888/api/janitor/rooms/free-all
```

### The change feed and the REPL

An experiment from before the agents ran in terminals: `change_feed/` tells of every edit of a notebook over a Unix
socket, within milliseconds, and `harness/` is a prompt on Anthropic's Agent SDK that passes these edits on to the agent
as they happen, which no interactive session can. The SDK and Claude Code are not in the image:

```bash
install-agent claude
uv pip install --no-binary claude-agent-sdk claude-agent-sdk
python -m jupyter_ai_runner.harness
```

Known faults: Ctrl-C does not interrupt the agent, and the agent's own edits are reported to it as the researcher's.

## Releases

A release is a version vX.Y.Z: a git tag of this repository, raised by hand, with an entry in
[CHANGELOG.md](CHANGELOG.md).

```bash
./release.sh dry-run              # GitHub's build, tests and scans of main as pushed (--branch NAME); publishes nothing
./release.sh publish v0.2.0       # tag main's HEAD, and release it (--install: then install it here)
./release.sh install latest       # or vX.Y.Z: verify the attestations, then run that release's get.sh
```

To make one:

1. Write the version's entry in `CHANGELOG.md`, a line `## vX.Y.Z (date)` and what changed under it, and commit it on
   `main`. `release.sh` tags no new version without one.
2. `make test test-chat test-agents`.
3. `./release.sh publish vX.Y.Z`. It shows what it will do and asks first.

- **A release is made by its own version.** The workflow is started on the tag, so the workflow itself, its scripts, the
  build and the attached files are all of that commit. What `main` holds since changes no release. On a branch the
  workflow does a dry run and refuses anything else.
- **`main` is pushed last,** once the release is out, so that the README on GitHub never describes a version that cannot
  be installed yet. GitHub starts a workflow by hand only when it is on `main`, so **the first release** needs `main`
  pushed before it, and afterwards the package `jupyter-ai-runner` made public in its settings on GitHub.
- **Settings of the repository** that all this relies on: private vulnerability reporting (SECURITY.md sends people
  there), Dependabot alerts and security updates, secret scanning with push protection. CodeQL's default setup stays
  off, because `code-scan.yml` runs it. Worth having: immutable releases, and a rule that protects the tags `v*`.
- **Order:** build, tests, scan, SBOM; then the push of `:vX.Y.Z`, the attestations, the release, and
  `:latest` last. A run that fails before the release leaves none; the same `publish` tries again, as tagged. A fault in
  the code itself takes a new version: hence the dry run.
- **`:latest`,** GitHub's mark and the image's tag, goes to the highest version only.
- **Findings of the scan do not stop a release.** The fixable ones are in its notes, all of them in the Security tab.

### The files of a release

An installation runs the files attached to its release, and takes nothing from the repository, neither from `main` nor
from a tag. `.github/scripts/release-assets.sh` makes them:

| File | |
|---|---|
| `get.sh` | the installer, for this release alone. The tag, the image's digest and the SHA-256 of `install.tar.gz` are written into the lines that the copy in the repository leaves empty |
| `install.tar.gz` | `install.sh` and the unit template. This `install.sh` runs the release's image, and has its folders in `~/jupyter-ai-runner` |
| `image.txt` | the image by digest, for the daily scan |
| `sbom.spdx.json` | the packages in the image (Syft) |
| `sources.txt` | the Debian packages, git and pandoc in the image, each with the link to its source (`image/sources.py`) |

### When is it time for a release?

A published image never changes: Debian's fixes reach users only with a new version. The daily scan (`code-scan.yml`)
looks at the newest release's image, and its last job fails when that image has a HIGH or CRITICAL finding for which
there is a fix. GitHub reports that to the maintainer. A release for it is a patch version whose entry says so.

## Updates

| What | How |
|---|---|
| GitHub Actions, Python packages (`uv.lock`, `image/openworker/uv.lock`) | Dependabot proposes them weekly, a week after their release; `test.yml` builds and tests each proposal. By hand: `uv lock --upgrade-package <name>` |
| uv, CPython, git, Bun, Node.js, OpenCode, Pi, OpenWork, OpenWorker, Typst, pandoc (`image/Containerfile`), `pi-acp` (`image/pi-acp/`), the scanners (`.github/workflows/`) | by hand; `make pins` compares them with their projects' newest releases. All but uv and CPython need their new SHA-256 too, the scanners their digest |
| Debian, distroless | the newest at each release (`PULL=newer`); `curl` and what it needs from Debian's backports (`BACKPORTS`) |

- **`curl`:** when the backports have a newer one, look at [curl's own list](https://curl.se/docs/vuln.json) for what it has
  fixed, and add that to `.trivyignore-image`.
- **git:** the SHA-256 is in its project's `sha256sums.asc`. Its fixes no longer come with Debian's: raise it when
  `make pins` shows a newer one with a security fix. When Debian has caught up, its package can take over again.
- **OpenCode:** two SHA-256: that of the source archive, and `OPENCODE_WEB_SHA256`, that of the release program for x86-64
  (`-baseline`) with the web interface in it. OpenWork runs on it too: try that with a new version. Bun has to be the version that its `package.json` names
  (`packageManager`). The build stops when the source no longer has the stand-in for the Agent SDK, and the self-check
  when the SDK is found in the program all the same.
- **Pi:** the SHA-256s of the two archives and of the install lock are in the release's `SHA256SUMS`.
- **OpenWork:** `OPENWORK_VERSION` with its SHA-256, the same version in `image/openwork/package.json`, then
  `npm install --package-lock-only --ignore-scripts` there. pnpm is the version that OpenWork's `package.json` names, or the
  build stops. `image/openwork/patch.sh` stops it when a line that it changes is another. PDFium's archive is there for its
  licences alone. OpenWork is made for an older OpenCode (`opencodeV2Version` in its server) than the one it gets here.
- **OpenWorker:** what to do says `image/openworker/pyproject.toml`. SheetJS in its web interface is a newer version than its
  lock file has, because of two vulnerabilities; when the lock file has caught up, that can go.
- **Typst:** its packages have to fit together: Callisto names the versions of the others. Then the version in
  `exporters/jupyter_exporters/*.typ`.
- **pandoc:** its two SHA-256s are on its release's page, and that of `COPYRIGHT` is of the file in the tag. The build stops where its
  patterns for documents are no longer US Letter.
- **`pi-acp`:** change `package.json`, then in `image/pi-acp/` run Bun's `bun install --lockfile-only`.
- **A Python package:** `uv lock` changes `uv.lock`; `patches/` stops the build when the code it fixes has changed.

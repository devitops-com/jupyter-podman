# jupyter-podman

JupyterLab in which you talk to a coding agent instead of typing cells: the agent creates notebooks, fills them, runs
them and reads the results, while you watch the live notebook and take over whenever you like. It runs on your own
machine, as a rootless Podman container under a systemd user service.

- **Two open source agents are in the image**, set up and ready: [OpenCode](https://opencode.ai) and
  [Pi](https://pi.dev). Claude Code, Codex and GitHub Copilot CLI are [one command away](#other-agents).
- **Three more with a web interface,** in a panel beside the notebook or on a page of their own:
  [OpenCode Web, OpenWork and OpenWorker](#web-agents). They need no account.
- **A model of your own or a provider's.** With a model server on your network, such as
  [Basalt](https://github.com/devitops-com/basalt-podman), nothing has to leave the house.
- **You and the agent edit the same notebook.** JupyterLab merges both sides as they happen.

[SECURITY.md](SECURITY.md) says what the container protects against and what it does not. [BUILD.md](BUILD.md) is about
building, testing and releasing it.

## Requirements

- Linux on x86-64 with systemd.
- [Podman](https://podman.io) 5.3 or newer, set up for rootless containers (the distributions' packages do that).
  Tested on Debian 13; other distributions with that podman should do.
- 5 GB of disk for the image and the agents' files; memory for what your notebooks do.
- A model for the agent: a server with an OpenAI-compatible API, or an account with a provider.

## Install

```bash
curl -fsSL https://github.com/devitops-com/jupyter-podman/releases/latest/download/get.sh | bash
```

This is the installer of the newest release, and it installs that release. It needs no root and asks nothing. It

1. checks that this machine's podman and systemd can run the service;
2. pulls the release's image, and verifies that this repository's release workflow built it, where the GitHub CLI `gh`
   is installed and logged in;
3. makes the folders and a token for JupyterLab, writes the systemd unit, and starts it, now and at every boot (it
   switches lingering on for your user, or the service would wait for your login).

At the end it prints an address, `log in once per browser: http://…`, with the token in it: open that one. Later, or in
another browser, JupyterLab asks for the token, which is in `~/.config/jupyter-ai-runner/token`. To read the installer
first, fetch it (`curl -fsSLO <the address above>`) and run it with `bash get.sh`; `bash get.sh --help` lists the options.

Options go after `bash -s --`:

```bash
curl -fsSL https://github.com/devitops-com/jupyter-podman/releases/latest/download/get.sh | bash -s -- --model-server http://192.0.2.1:8080
```

## Talk to the agent

- **In a terminal:** each agent has its icon in the Launcher, under *Console*. A click starts it, another click starts it
  once more beside the first, and when you leave the agent its terminal closes. *Launcher → Terminal* is a plain shell.
- **In the chat panel:** *Launcher → Chat*, or the speech bubbles at the right edge. OpenCode answers, and you can choose
  Pi instead. A chat from the Launcher is made in the folder that the file browser shows, and its agent works there; one
  from the panel's own *New chat* button, in the work folder.
- **In a web interface:** [OpenCode Web, OpenWork or OpenWorker](#web-agents), in the same section of the Launcher.
- **From the host:** `podman exec -it -w /work jupyter-ai-runner opencode --standalone`

> *Write a notebook that simulates a point charge between two plates, and draw its motion in 3D.*

The agent makes the notebook, runs it, reads the output and corrects its mistakes. The notebook opens in a tab in the
background: click it to watch. Edit or run a cell yourself at any time: the agent reads the notebook again before it goes
on. Keep JupyterLab open in one browser tab only: a second one can interrupt what the agent runs.

### The chat beside the notebook

Terminals, web agents and the chat panel open in JupyterLab's right sidebar, not as a tab over the notebook, so you see the notebook
while you write to the agent. What is in front, and where you type, is yours alone: the agent opens and runs notebooks in the background,
and a notebook comes to the front when you click its tab.

- **A wider chat:** drag the sidebar's edge. It starts at 560 pixels, or two fifths of a small window, and gets no
  narrower.
- **More room for the notebook:** a click on the folder icon at the left edge hides the file browser, and a click on the
  terminal's or the chat's icon at the right edge hides that. Another click shows them again.
- **The launcher is still in front of the notebook?** It stays open after it has started an agent. Close its tab.
- **An earlier chat** is a file, `untitled.chat` or the name you gave it. The list at the top of the chat panel has those of
  the work folder itself. Any other opens with a double click in the file browser, as a tab, and the button *Move the chat
  to the side panel* there puts it beside the notebook.
- **Terminals as tabs again:** *Settings → Settings Editor → JSON Settings Editor → JupyterLab Shell*. Put
  `{"layout": {"multiple": {"Terminal": {"area": "main"}}}}` under *User Preferences*, save it with Ctrl+S and reload the
  page. It holds for the terminals you open from then on. For the web agents the word is `"Web Agent"` in the place of
  `"Terminal"`.

### Web agents

| | For what | Address |
|---|---|---|
| **[OpenCode](https://opencode.ai) Web** | Code and notebooks: the same OpenCode as in the terminal, with the same sessions, in a web interface with files, changes and a terminal | `/opencode/?directory=/work` |
| **[OpenWork](https://github.com/different-ai/openwork)** | Work of all kinds, documents and spreadsheets too. It runs on this OpenCode as well. It asks next to nothing before it acts, and wants a model with a context of 64,000 tokens or more | `/openwork/` |
| **[OpenWorker](https://github.com/andrewyng/openworker)** | Work of all kinds; it asks before it writes a file or runs a command. A beta, as its makers say | `/openworker/` |

A click on the icon starts the agent, which takes a few seconds, and shows it beside the notebook. It runs on until the
service stops, also when you close its panel, and its sessions are kept. All three have the notebook tools and
[the model server](#the-model) that the other agents have, and show it pictures where the server says that its model reads
them. OpenWorker keeps the instructions that a session began with: after an update of the image, start a new session. The buttons for signing in are for the makers' own services: leave them alone.

**On a page of its own,** to put it beside JupyterLab's window or on another screen: the address after that of JupyterLab,
such as `http://localhost:8888/openwork/`.

### The model

| | |
|---|---|
| **Basalt on this machine** | is found by itself, if it was installed with [basalt-podman](https://github.com/devitops-com/basalt-podman) |
| **Another server of yours** | `--model-server http://192.0.2.1:8080`, and `--model-key-file FILE` if it wants a key. It needs an OpenAI-compatible API (`/v1/chat/completions`, `/v1/models`): vLLM, llama.cpp and Ollama have one. The agents ask it which model it serves. How long its context is, Basalt and vLLM say as well; for one that does not, set it in the agent's own configuration. Whether it reads pictures, they take from `architecture.input_modalities` there, as Basalt has it; for a server without that, put `{"providers": {"local": {"models": {"<name>": {"capabilities": {"tools": true, "input": ["text", "image"], "output": ["text"]}}}}}}` into `~/.config/opencode/opencode.json`, which counts for the web agents too. Codex needs `/v1/responses` as well |
| **A provider** | log in within the agent: `opencode auth login`, or `/login` in Pi. The login is kept. OpenCode lists "Claude Agent" there, which this build of it does not have: for a Claude subscription, `install-agent claude` |

### Other agents

Claude Code, Codex and GitHub Copilot CLI come from their vendors, under the vendors' terms, so they are not in the
image. In a JupyterLab terminal:

```bash
install-agent claude      # or codex, or copilot
```

This runs the vendor's own installer and gives the agent the same notebook tools as the others. Load the page again, and
the agent has its icon in the Launcher. It goes into the container's home folder, which is a folder of yours: the agent and its login are still there after a restart and after
an update of the image.

| Agent | Update | Remove |
|---|---|---|
| Claude Code | `claude update`, and by itself while it runs | `rm -rf ~/.local/bin/claude ~/.local/share/claude` |
| Codex | `codex update` | `rm -rf ~/.local/bin/codex ~/.codex/packages` |
| Copilot | `copilot update`, and by itself while it runs | `rm -rf ~/.local/bin/copilot ~/.cache/copilot` |

A removed agent loses its icon when the service starts again, or when you run
`/opt/agents.sh launcher` in a terminal and load the page again.

The chat panel has OpenCode and Pi, and Copilot after `/refresh-personas` there. To have another one than OpenCode answer
unless you choose, give `--agent pi` or `--agent copilot` to the [installer](#options-and-updates). Claude Code and Codex
run in terminals only.

Claude Code can take its settings from a folder on the host: `--claude-config DIR` (default `~/.claude-basalt`, if it is
there). Its `settings.json` is copied into the container at every start, with the model server and token in it. Where that is the
model server of the other agents, the length of the model's context (`CLAUDE_CODE_MAX_CONTEXT_TOKENS`) is what the server says.
`CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC` in that file switches Claude Code's updates by itself off; `claude update`
works all the same.

## Your folders

| In the container | On the host | Option |
|---|---|---|
| `/work`, the notebooks | `~/jupyter-ai-runner/work` | `--work-dir DIR` |
| `/data`, JupyterLab's settings | `~/jupyter-ai-runner/data` | `--data-dir DIR` |
| `/home/jupyter`, the agents: programs, logins, sessions | `~/jupyter-ai-runner/home` | `--home-dir DIR` |
| `/work/<name>` | any other folder of yours | `--mount DIR`, repeatable |

`--mount ~/git/my-project` shows the folder in JupyterLab under its own name; `--mount /mnt/data:/work/data:ro` gives it
another one and makes it read-only. It is added to the folders of earlier installs; `--no-mounts` forgets those. A folder on a disk or share of its own is waited for: the service starts once it is
mounted. Everything the container writes belongs to you.

## Python packages

Notebooks run on CPython 3.14 with numpy, scipy, matplotlib, plotly and pypdf. More of them:

```bash
!uv pip install pandas        # in a notebook; without the ! in a terminal
```

What is added this way is gone after a restart of the container, and has to come as a wheel: there is no compiler.
Packages that are in the image keep the image's version (`env -u UV_CONSTRAINT uv pip install …` overrules that).

The agents are told to download no tools: to work with what is in the image, and to ask you where something is missing.
That is an instruction ([config/AGENTS.md](config/AGENTS.md)), not a lock: they have the internet.

## A notebook as a PDF or Word file

*File → Save and Export Notebook As*, or in a terminal:

```bash
jupyter nbconvert --to pdf notebook.ipynb      # or docx (Word), odt (OpenDocument), latex, html, markdown
```

In a PDF, Word or OpenDocument file are formulas, plots, tables and code, on A4, and nothing has to be installed. In Word and
LibreOffice the formulas can be edited. You can also ask an agent for it, or for any other document: they have the commands,
and are told to look at the result.

- **Plotly figures are missing,** and a line says so in their place: they are no pictures. The agents draw with
  matplotlib.
- **Plots as SVG** may not show in Word. matplotlib makes PNG, unless you change that.
- **Tables of pandas** are tables in Word and OpenDocument, and columns of text in a PDF. What only a browser can show, such as
  a map or a slider, is a line with its name, or missing.
- **A formula with a command that the program does not know,** [Typst](https://typst.app) for the PDF and
  [pandoc](https://pandoc.org) for the others, is shown as you wrote it.
- **Pictures in the text** come from files in the work folder. One from the web, or one that is broken, becomes a link.
- **Chinese, Japanese and Korean characters, and emoji,** have no font in the image, and are missing in a PDF.
- **LaTeX, HTML and Markdown** are nbconvert's own exports. LaTeX leaves out tables made of HTML, `<img>` pictures, and formulas
  with a space inside their dollar signs. An HTML page takes from the web what draws its formulas. It also runs the scripts that
  are in the notebook as soon as you open it: of a notebook that you do not trust, make a PDF, Word or OpenDocument file.

## Options and updates

The installer keeps what you chose. Run it again to move to the newest release, or with an option to change that one:

```bash
curl -fsSL https://github.com/devitops-com/jupyter-podman/releases/latest/download/get.sh | bash
curl -fsSL https://github.com/devitops-com/jupyter-podman/releases/latest/download/get.sh | bash -s -- --mount ~/git/my-project
```

Both restart the service: open notebooks are saved, running kernels end.

**From another machine:** JupyterLab listens on this machine alone. `--listen 0.0.0.0:8888 --tls` opens it to the
network, with a self-signed certificate that the browser warns about. Without TLS, browsers elsewhere run no cells
(JupyterLab's live documents need what browsers call a secure context). An SSH tunnel works as well:
`ssh -L 8888:localhost:8888 <host>`.

| | |
|---|---|
| Log | `journalctl --user -u jupyter-ai-runner -f` |
| Stop, start, restart | `systemctl --user stop jupyter-ai-runner` (`start`, `restart`) |
| The token | `~/.config/jupyter-ai-runner/token` |
| Older images | `podman images ghcr.io/devitops-com/jupyter-ai-runner`, then `podman rmi <IMAGE ID>` |

### Another release

Every release has a `get.sh` of its own, which installs that release and no other. The
[releases page](https://github.com/devitops-com/jupyter-podman/releases) has the command for each, with the release's
tag in the place of `latest`:

```bash
curl -fsSL https://github.com/devitops-com/jupyter-podman/releases/download/<TAG>/get.sh | bash
```

## Remove

```bash
systemctl --user stop jupyter-ai-runner
rm ~/.config/containers/systemd/jupyter-ai-runner.container
systemctl --user daemon-reload
podman rmi $(podman images -q ghcr.io/devitops-com/jupyter-ai-runner)
rm -r ~/.local/share/jupyter-podman ~/.config/jupyter-ai-runner     # the installers, the options and the token
```

Your notebooks, and the agents with their logins, stay in `~/jupyter-ai-runner` until you delete that folder. The
installer has also allowed your user's services to run while you are not logged in; if no other service of yours needs
that, `loginctl disable-linger` takes it back.

## When something does not work

- **The service does not start:** `journalctl --user -u jupyter-ai-runner -e` says why. A port that is taken: `--listen
  127.0.0.1:8889`. A disk that is not mounted: it starts by itself once it is.
- **The agent has no model:** look for `[agents]` in the log. A server on this machine has to listen on more than
  `127.0.0.1`, or the container does not reach it.
- **A cell does not run:** open JupyterLab as `http://localhost:8888`, not by the machine's network address, or use
  `--tls`.
- **A notebook refuses every run:** [BUILD.md](BUILD.md#the-janitor) has a way out without a restart.

## Licence

The files of this repository are under the [MIT licence](LICENSE). The image consists of many programs, each under its
own: [SECURITY.md](SECURITY.md#licences). This project belongs to none of the makers of the agents and programs in it.

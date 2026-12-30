# jupyter-podman: security

How to report a problem, what the container protects against and what it does not, what the image holds and under which
licences, and how a release is built, verified and updated. [README.md](README.md) is the user's side,
[BUILD.md](BUILD.md) the developer documentation.

## Reporting a vulnerability

Report it privately, on GitHub: the repository's Security tab, "Report a vulnerability"
([the form](https://github.com/devitops-com/jupyter-podman/security/advisories/new)). Please do not open a public issue
for it.

- **What belongs here:** the image as built here, `get.sh`, `install.sh`, the systemd unit, the server extensions in this
  repository, and the GitHub workflows.
- **What belongs to others:** JupyterLab and its extensions, OpenCode, Pi, OpenWork, OpenWorker and the agents that `install-agent` installs.
  Report those to their projects or vendors.
- **A known vulnerability in a package of the image** usually shows in the daily scan already. Say so if a release should
  be made sooner for it.

Fixes come as new releases; a published image is never changed. Running the install command again moves an installation
to the newest one.

## In short

What the setup gives:

- **No root:** podman runs rootless under a systemd user unit, and everything in the container runs as your own user id,
  without capabilities and unable to gain privileges.
- **The agent sees what you mounted,** and nothing else of your machine: not your home folder, not your desktop, not
  what listens on the machine's loopback.
- **A token guards JupyterLab** from the first start, and it listens on this machine alone unless you say otherwise.
- **Little to attack with:** a distroless runtime with a small set of tools; no package manager, compiler or setuid
  program. The image's own files cannot be written to.
- **A release can be verified:** built on GitHub, attested there, pulled by digest.

What it does not give:

- **An agent does what you could do in the container.** It has a shell there, and full access to your notebooks, to the
  folders you mount and to the internet. It can change and delete files in them, and it can send away what it reads: a
  web page or a notebook with instructions in it may talk it into that. Mount what it needs, read-only where that is
  enough (`--mount DIR:/work/NAME:ro`), and keep the folders under version control or backed up.
- **The agents' logins are within its reach.** What is in the container's HOME, the logins of all agents and the key of
  the model server among it, can be read by every agent and every notebook.
- **HOME and the data folder stay.** What an agent or a notebook puts there runs again after a restart: a program in
  `~/.local/bin`, an entry in `~/.bashrc`, an extension of an agent; in `/data`, an extension or a kernel of JupyterLab.
  A start from scratch: stop the service, move the home folder and the data folder away, start it. Your notebooks are in
  neither of them; the agents' logins and JupyterLab's settings are.
- **The agents ask little.** The notebook tools are allowed without a question in every agent. OpenCode asks before it
  reads `.env` files and otherwise allows everything by default, OpenWork does the same, and Pi never asks. OpenWorker asks before it
  writes a file or runs a command. The container is the boundary, not the agent's questions.
- **The web agents are part of JupyterLab's page.** OpenCode Web, OpenWork and OpenWorker come from the same address, so a
  fault in one of their pages, a script smuggled into a document for example, reaches JupyterLab as well, with a shell
  in it. They are as much to be trusted as JupyterLab itself.
- **A cloned repository is not harmless:** what an agent reads in it can steer the agent. What could act by itself is off:
  OpenCode does not take a project's `opencode.json`, `.opencode` folder or `AGENTS.md` here, only the `AGENTS.md` in the
  work folder itself, and the Launcher takes no `jp_app_launcher.yaml` from it. For a project you trust: run
  `env -u OPENCODE_DISABLE_PROJECT_CONFIG opencode --standalone` in its folder. Without the last word it would hold for
  other projects as well.
- **Your model server is one of many machines the container reaches.** Its network has a way to the internet and to your
  local network.

## The container

- **The user.** The unit runs the container as your id (`UserNS=keep-id`), with `DropCapability=all` and
  `NoNewPrivileges=true`. A plain `podman run` gets `nobody`.
- **The network** is podman's default for rootless containers, one of its own. JupyterLab's port is published on
  `127.0.0.1:8888`, or on what `--listen` names. The MCP server on port 3001, which asks for no token, stays inside. This
  machine is reached as `host.docker.internal`, with what listens on more than its loopback.
- **The token** is made on the first install, in `~/.config/jupyter-ai-runner/token`, readable by you alone, and mounted
  as a file. It is in no unit, process list or environment. A browser that has logged in stays so until the token
  changes: replace the file's line and restart the service to log everybody out. Without a token (`--no-token`) every
  user of this machine gets a shell with the agents' credentials, so `install.sh` allows that on the loopback only, and
  the server then answers to `localhost` alone.
- **The web agents** listen on the container's loopback, and JupyterLab leads to them (jupyter-server-proxy), after its
  login. OpenCode Web and OpenWorker want a password as well, a new one at every start, which their pages get by
  themselves. The pages of OpenWork and OpenWorker may load from, and send to, their own server alone; OpenCode Web's may
  show pictures from the web. The same proxy would lead to every other port of the container, the MCP server's among them:
  that is closed. A page of another address can neither send them anything nor show them in a frame, and one of another
  site does not get JupyterLab's login sent along (`SameSite=Lax`).
- **TLS** (`--tls`) uses a certificate that the container signs itself, a new one at every start. It keeps others on the
  network from reading along; that it is your server, the browser cannot tell you.
- **The model server's key** is mounted as a file, and copied to one in the container's `/tmp` that is yours alone. It is in
  no unit, and in the environment of OpenWorker alone, if you have a file `~/.config/coworker/.env` of your own.
- **Claude Code's settings:** of the folder that `--claude-config` names, only `settings.json` is mounted, read-only. Its
  copy in the container's HOME, with the token that may be in it, is readable by you alone.
- **SELinux:** on a host that has it, podman labels the mounted folders for containers (the `z` option). `install.sh`
  refuses to have your home folder labelled. This part has not been tested on such a host yet.

## The image

- Everything in it is pinned: the Python packages by their hashes in `uv.lock`; uv, CPython, Bun, the source of OpenCode
  and the program of Pi by version, with their SHA-256; uv by its own installer, which has the checksums of its release in it. OpenCode's own dependencies come
  by the hashes in its lock file. The same goes for the web agents, Node.js, Typst and pandoc: OpenWork's interface is built from its
  source and lock file, its server is its npm package; OpenWorker comes from a commit, not a release, with a second Python
  environment (`image/openworker/uv.lock`) and one npm package, SheetJS, from its makers instead of the version in the lock
  file, which has known vulnerabilities; OpenCode's web interface comes out of the project's release program. The bases and Debian's packages are the newest at build time; the release's notes and
  SBOM say which. So two builds of one commit are not identical.
- The build ends with a self-check inside the finished image (`image/image-check.py`): every program resolves its
  libraries and starts; there is no second Python, no pip, no setuid file; every part has its licence with it; and
  nothing contains the code of the commercial agents.

### Licences

The files of this repository are under the MIT licence. The image is a collection of programs, each under its own:

| Part | Licence | Its text in the image |
|---|---|---|
| Debian's packages (bash, coreutils, curl and others) | many, the GPL and the LGPL among them | `/usr/share/doc/<package>/copyright`, `/usr/share/common-licenses` |
| git | GPL-2.0, parts of it LGPL-2.1 | `/usr/share/licenses/git/` |
| Python packages | BSD, MIT, Apache-2.0 and similar; a few under the MPL-2.0 or EPL | `/opt/venv/lib/python3.14/site-packages/*.dist-info` |
| CPython, uv | PSF, and those of its libraries; MIT or Apache-2.0 | `/usr/share/licenses/{cpython,uv}` |
| OpenWork, OpenWorker, Node.js | MIT, and those of the packages in them | `/usr/share/licenses/{openwork,openworker,node}`, `/opt/openworker/lib/python3.14/site-packages/*.dist-info` |
| Typst and its packages, for PDFs | Apache-2.0, MIT | `/usr/share/licenses/typst/`, `/usr/share/typst/packages/preview/*/*/LICENSE` |
| pandoc, for Word and other documents | GPL-2.0 or later | `/usr/share/licenses/pandoc/` |
| OpenCode, Pi, `pi-acp` | MIT, and those of what is compiled in: Bun with parts of WebKit (LGPL), FFmpeg (LGPL), npm packages | `/usr/share/licenses/{opencode,pi,pi-acp,bun}` |

- **Source:** Debian's packages are in the image unchanged. Links to the source of exactly these versions, at
  Debian, and to that of git and pandoc are in `/usr/share/licenses/sources.txt`, which is attached to every release. Where the source of Bun's and FFmpeg's parts is, `/usr/share/licenses/bun/LICENSE.md`
  and `/usr/share/licenses/opencode/opentui/FFMPEG-SOURCE.md` say.
- **No agent under commercial terms is in the image.** `install-agent` downloads those from their vendors on your
  machine, after it has named the terms. OpenCode's own release program contains such a part, Anthropic's Agent SDK, so
  the image has [a build of its source without it](BUILD.md#the-image).

## Releases and their provenance

The release workflow builds the image on GitHub's runners from the version's tag, tests and scans it there, and signs
two statements about it (Sigstore; in the public transparency log): the build provenance, which says that this workflow
made this image from this commit, and the SBOM. The files that an installation runs are attested as well.

```bash
gh attestation verify oci://ghcr.io/devitops-com/jupyter-ai-runner:v0.1.2 --repo devitops-com/jupyter-podman --source-ref refs/tags/v0.1.2
gh attestation verify get.sh --repo devitops-com/jupyter-podman --source-ref refs/tags/v0.1.2
```

`--source-ref` is the release's tag: without it, a run of the workflow on some branch would pass as well.

`./release.sh install` in a checkout verifies all of it before it installs.

**What the installer takes on trust.** `get.sh` comes from its release over HTTPS, and is what you trust. All the rest is
named in it: `install.tar.gz` by its SHA-256, the image by its digest. It verifies the image's build provenance where
`gh` is installed and logged in, and stops when that fails; without `gh` it says that it has not.

**What `install-agent` takes on trust.** The vendor's installer over HTTPS. Those of Claude Code and Codex check what they
download against a checksum from the same vendor, and Copilot's does where it can fetch one.

## Scans and updates

| | |
|---|---|
| Trivy | the image at its release, the newest release's image every day, and the repository for secrets and misconfigurations |
| CodeQL, zizmor, Hadolint, ShellCheck | every push to `main`, every pull request, and daily |

Neither the SBOM nor the scan sees the npm packages that are compiled into OpenCode, Pi, OpenWork and OpenWorker's web
interface; which they are, `/usr/share/licenses/{opencode,pi,openwork,openworker}/THIRD-PARTY.txt` in the image lists. Their fixes come with a new version of the agent.
They do not see `git`, pandoc and Typst either, which come from their projects' releases: the daily scan's summary says when
there is a newer one.

All findings are in the repository's Security tab. Most of the image's are in Debian packages for which there is no fix
yet; the notes of a release list those that had one. `curl` is a newer one from Debian's backports, which has most of its
vulnerabilities fixed. Trivy does not know that, so [`.trivyignore-image`](.trivyignore-image) names these, and where it
says so. When a fix for a serious one exists, the daily scan fails, and the
maintainer knows that a new release is due ([BUILD.md](BUILD.md#when-is-it-time-for-a-release)).

Nothing updates an installation by itself: run the install command again. The commercial agents update themselves in
your home folder, each in its own way.

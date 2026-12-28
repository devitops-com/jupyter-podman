# jupyter-podman: changelog

What changed in each version, newest first. A version vX.Y.Z is a git tag of this repository and a release of the image
([BUILD.md](BUILD.md#releases)): patch for a fix, minor for a feature, major for a breaking change.

Every version gets its entry in the commit that it is tagged on: `release.sh` does not tag a new version without one,
and the release's notes are made of it.

## v0.1.1 (2026-12-28)

Fewer known vulnerabilities in the image.

- `curl`, and its library that `git` uses, are version 8.23 from Debian's backports in place of 8.14. That fixes 39 known
  vulnerabilities, both high ones among them.
- `git` is 2.56.1, built from its project's release. It has six vulnerabilities fixed that Debian's still has, three of
  them high. Without the XML library `expat`, five more high ones are gone; only pushing over WebDAV needed it.
- The SSH client is gone, and with it the one critical vulnerability. `git` in the container works with https addresses;
  for a repository with a `git@…` address, push and pull on the host. `patch` is gone too: nothing used it.

## v0.1.0 (2026-12-28)

The first release: JupyterLab, driven by a coding agent, in a rootless container under systemd.

- One command installs it, or moves an installation to a newer release; the image is built, tested, scanned and attested
  on GitHub.
- OpenCode and Pi are in the image, ready in terminals and in JupyterLab's chat panel, with the notebook tools, the
  workspace instructions and a model server of your own. A Basalt that basalt-podman installed on the machine is found
  by itself.
- A terminal opens beside the notebook, in the right sidebar. What the agent opens stays in a tab in the background until
  you click it.
- `install-agent` installs Claude Code, Codex or GitHub Copilot CLI from their vendors. They stay across restarts and
  updates of the image, and are updated by their own commands.
- A distroless runtime without root, with one Python: the CPython 3.14 that uv manages, and every package pinned.
- systemd starts it at boot, with your folders mounted, and waits for those on a disk of their own.
- Open notebooks are saved when the service stops. JupyterLab asks for a token.

For whoever ran this repository's container before it had releases:

- `run.sh` is gone. `./build.sh && ./install.sh --now` in the checkout, or the install command.
- Claude Code is no longer in the image: `install-agent claude`, and `./install.sh --agent claude --now` to have terminals
  start it. Its state in `claude-data/` is copied into the new home folder (`home/`) on the first install from the
  checkout; the old folder stays as it is.
- A terminal tab that JupyterLab remembers from before still opens over the notebook, until you close it. A new one opens
  in the sidebar.
- JupyterLab listens on this machine alone and wants a token. `--listen` and `--tls` open it to the network.

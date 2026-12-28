# jupyter-podman: changelog

What changed in each version, newest first. A version vX.Y.Z is a git tag of this repository and a release of the image
([BUILD.md](BUILD.md#releases)): patch for a fix, minor for a feature, major for a breaking change.

Every version gets its entry in the commit that it is tagged on: `release.sh` does not tag a new version without one,
and the release's notes are made of it.

## v0.1.0 (unreleased)

The first release: JupyterLab, driven by a coding agent, in a rootless container under systemd.

- One command installs it, or moves an installation to a newer release; the image is built, tested, scanned and attested
  on GitHub.
- OpenCode and Pi are in the image, ready in terminals and in JupyterLab's chat panel, with the notebook tools, the
  workspace instructions and a model server of your own. A Basalt that basalt-podman installed on the machine is found
  by itself.
- A terminal opens beside the notebook, in the right sidebar, and keeps the keyboard when the agent opens a notebook.
  While you type in a cell, such a notebook opens in a tab in the background.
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
- A terminal tab that JupyterLab remembers from before comes back over the notebook, once: close it and open a new one.
- JupyterLab listens on this machine alone and wants a token. `--listen` and `--tls` open it to the network.

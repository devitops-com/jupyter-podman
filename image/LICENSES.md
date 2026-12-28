# The licences of what is in this image

This image is a collection of programs, each under its own licence:

- Debian's packages: `/usr/share/doc/<package>/copyright`, with the common licences in `/usr/share/common-licenses`. They
  are here unchanged, in the versions that `/var/lib/dpkg/status.d` names. Many are under the GPL or the LGPL. The
  source of exactly these versions is attached, as `debian-sources.tar`, to the release that this image belongs to:
  https://github.com/devitops-com/jupyter-podman/releases (the release has the name of the image's tag, and of its label
  `org.opencontainers.image.version`).
- git: `git/COPYING` (GPL-2.0) and `git/LGPL-2.1`, built from its project's release unchanged. The source is in
  `debian-sources.tar` as well.
- Python packages: `/opt/venv/lib/python3.14/site-packages/<package>.dist-info`. fastmcp-slim comes without its licence's
  text: it is the Apache License 2.0, `/usr/share/common-licenses/Apache-2.0`.
- Everything else: the folders beside this file. `bun/LICENSE.md` also says where the source of Bun's LGPL parts is, which
  are in OpenCode's and Pi's programs, and `opencode/opentui/FFMPEG-SOURCE.md` the same for FFmpeg.
- What this repository adds: `jupyter-podman/LICENSE`.

OpenCode is a build of its source without the parts that are not open source. It is not made by the OpenCode project, nor
is anything here by the makers of the programs in it.

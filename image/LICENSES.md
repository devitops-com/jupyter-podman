# The licences of what is in this image

This image is a collection of programs, each under its own licence:

- Debian's packages: `/usr/share/doc/<package>/copyright`, with the common licences in `/usr/share/common-licenses`. They
  are here unchanged, in the versions that `/var/lib/dpkg/status.d` names. Many are under the GPL or the LGPL. `sources.txt`
  beside this file has the link to the source of each, at Debian.
- git: `git/COPYING` (GPL-2.0) and `git/LGPL-2.1`, built from its project's release unchanged. The link to its source is
  in `sources.txt` as well.
- Python packages: `/opt/venv/lib/python3.14/site-packages/<package>.dist-info`. fastmcp-slim comes without its licence's
  text: it is the Apache License 2.0, `/usr/share/common-licenses/Apache-2.0`.
- Everything else: the folders beside this file. `bun/LICENSE.md` also says where the source of Bun's LGPL parts is, which
  are in OpenCode's and Pi's programs, and `opencode/opentui/FFMPEG-SOURCE.md` the same for FFmpeg.
- OpenWork: `openwork/LICENSE` (MIT). Parts of its web interface are from its folder `ee`, whose own terms (`LICENSE-EE`) put
  what a web page consists of under the MIT licence. `THIRD-PARTY.txt` has the packages in it. noVNC among them is under
  the MPL-2.0, unchanged, in the version that is named there: https://github.com/novnc/noVNC.
- OpenWorker: `openworker/LICENSE` (MIT), its web interface's packages, fonts and logos beside it, and its Python packages in
  `/opt/openworker/lib/python3.14/site-packages/<package>.dist-info`; that of primp is `openworker/python/primp.txt`.
- Typst's packages: `/usr/share/typst/packages/preview/<package>/<version>/LICENSE`.
- pandoc: `pandoc/COPYRIGHT`. It is under the GPL-2.0 or later (`/usr/share/common-licenses/GPL-2`), and is its project's own
  release program, unchanged. The link to its source is in `sources.txt`. That source names the libraries that are built into
  it (`pandoc.cabal`, `stack.yaml`); theirs is at https://hackage.haskell.org.
- What this repository adds: `jupyter-podman/LICENSE`.

OpenCode is a build of its source without the parts that are not open source, and OpenWork one that works below
JupyterLab's address and asks no server but its own. They are not made by the OpenCode and OpenWork projects, nor is
anything here by the makers of the programs in it. The logos are those of their owners.

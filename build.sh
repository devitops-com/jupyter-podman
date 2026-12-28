#!/bin/bash
# build.sh: build the image localhost/jupyter-ai-runner:latest from this folder. What goes in is pinned: the Python
# packages and Claude Code in uv.lock, uv and CPython in image/Containerfile. The bases are tags, which move; the
# Debian packages are the newest of the day the toolbox stage was built. Then test it: tests/image.sh
#
#   IMAGE             the image name (default jupyter-ai-runner:latest)
#   PULL              podman build --pull policy for the bases (default missing; newer takes their updates, which is
#                     how the runtime's security fixes arrive)
#   DEBIAN_IMAGE      the base of the build stages (default docker.io/library/debian:trixie-slim)
#   DISTROLESS_IMAGE  the runtime base (default gcr.io/distroless/cc-debian13:latest)
#
# Arguments go to podman build, e.g. ./build.sh --no-cache
set -euo pipefail
cd "$(dirname "$0")"

IMAGE="${IMAGE:-jupyter-ai-runner:latest}"

# The docker image format: the OCI format ignores the Containerfile's SHELL (bash with pipefail for every RUN).
podman build \
    --format docker \
    --pull="${PULL:-missing}" \
    --build-arg "DEBIAN_IMAGE=${DEBIAN_IMAGE:-docker.io/library/debian:trixie-slim}" \
    --build-arg "DISTROLESS_IMAGE=${DISTROLESS_IMAGE:-gcr.io/distroless/cc-debian13:latest}" \
    -t "$IMAGE" -f image/Containerfile "$@" .
echo "[build] done: ${IMAGE}"

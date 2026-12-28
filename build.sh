#!/bin/bash
# build.sh: build the image localhost/jupyter-ai-runner:<tag> and :latest from this folder. What goes in is pinned: the
# Python packages in uv.lock; uv, CPython, OpenCode, Pi and the Bun they are compiled with in image/Containerfile. The
# bases are tags, which move; the Debian packages are the newest of the day the toolbox stage was built. The image checks
# itself at the end of the build (image/image-check.py). Then test it: tests/image.sh
#
# <tag> is VERSION (a release's tag, vX.Y.Z), else `git describe` of this repository (v0.1.0, v0.1.0-3-g1a2b3c4 between
# releases, -dirty with local changes). A tag can move, which is why install.sh pins its unit to the image ID.
#
#   IMAGE             the image's repository (default localhost/jupyter-ai-runner)
#   VERSION           the image tag and version label (default: as above)
#   IMAGE_SOURCE      the image's org.opencontainers.image.source label (default: the Containerfile's, this repository);
#                     the release workflow passes the building repository, so a fork labels its own image
#   PULL              podman build --pull policy for the bases (default missing; newer takes their updates, which is
#                     how the runtime's security fixes arrive)
#   REFRESH           any new text takes Debian's packages anew, which are otherwise kept in the build cache
#   DEBIAN_IMAGE      the base of the build stages (default docker.io/library/debian:trixie-slim)
#   DISTROLESS_IMAGE  the runtime base (default gcr.io/distroless/cc-debian13:latest)
#
# Arguments go to podman build, e.g. ./build.sh --no-cache
set -euo pipefail

here=$(cd "$(dirname "$0")" && pwd)
cd "$here"
die() { echo "build.sh: $*" >&2; exit 1; }
image=${IMAGE:-localhost/jupyter-ai-runner}
[[ ${image##*/} != *:* ]] || die "IMAGE '$image' is a repository, without a tag: the tag is VERSION"
if [ -n "${VERSION:-}" ]; then
    [[ $VERSION =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ ]] || die "VERSION '$VERSION' is not vX.Y.Z"
    tag=$VERSION
else
    tag=$(git describe --tags --match 'v[0-9]*' --dirty --always 2> /dev/null || echo dev)
fi
revision=$(git rev-parse HEAD 2> /dev/null || echo unknown)
source_arg=()
[ -z "${IMAGE_SOURCE:-}" ] || source_arg=(--build-arg "IMAGE_SOURCE=$IMAGE_SOURCE")

# The docker image format: the OCI format ignores the Containerfile's SHELL (bash with pipefail for every RUN).
podman build \
    --format docker \
    --pull="${PULL:-missing}" \
    --build-arg "DEBIAN_IMAGE=${DEBIAN_IMAGE:-docker.io/library/debian:trixie-slim}" \
    --build-arg "DISTROLESS_IMAGE=${DISTROLESS_IMAGE:-gcr.io/distroless/cc-debian13:latest}" \
    --build-arg "REFRESH=${REFRESH:-}" \
    --build-arg "IMAGE_VERSION=$tag" --build-arg "IMAGE_REVISION=$revision" "${source_arg[@]}" \
    -t "$image:$tag" -t "$image:latest" -f image/Containerfile "$@" .
echo "build.sh: $image:$tag and $image:latest"

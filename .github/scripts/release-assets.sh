#!/bin/bash
# release-assets.sh DIR OWNER/REPOSITORY vX.Y.Z IMAGE@DIGEST: write the files that an installation of the release vX.Y.Z
# runs into DIR, out of the checkout this script is in. They are attached to the release, and an installation takes
# nothing from anywhere else in the repository:
#
#   get.sh          the installer, for this one release: its tag, its image's digest and the SHA-256 of install.tar.gz
#                   are written into it
#   install.tar.gz  install.sh and the unit template (quadlet/), which get.sh fetches from the release. This install.sh
#                   runs the release's image unless it is told otherwise, and names the release's documents
#   image.txt       the image, by digest, for whoever wants only that
#
# The release workflow runs it in a checkout of the version's tag. It needs bash, tar, gzip, sed, grep and the coreutils.
set -euo pipefail
umask 022

die() { echo "release-assets.sh: $*" >&2; exit 1; }
[ $# -eq 4 ] || die "usage: release-assets.sh DIR OWNER/REPOSITORY vX.Y.Z IMAGE@DIGEST"
dir=$1 repo=$2 tag=$3 image=$4
source=$(cd "$(dirname "$0")/../.." && pwd)

# All of these end up in a script that users run. None of them can hold a character that means something to bash or sed.
[[ $repo =~ ^[A-Za-z0-9._-]+/[A-Za-z0-9._-]+$ ]] || die "'$repo' is not OWNER/REPOSITORY"
[[ $tag =~ ^v(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)$ ]] || die "'$tag' is not a release tag, vX.Y.Z"
owner=${repo%%/*}
if ! [[ $image =~ ^ghcr\.io/[a-z0-9._-]+/jupyter-ai-runner@sha256:[0-9a-f]{64}$ ]] || [[ $image != "ghcr.io/${owner,,}/jupyter-ai-runner@"* ]]; then
    die "'$image' is not the repository owner's image by digest, ghcr.io/${owner,,}/jupyter-ai-runner@sha256:..."
fi

# fill FILE NAME VALUE: the one line of FILE that begins with NAME= gets VALUE. Any other number of such lines means
# that the script has changed and this one has not: no release then.
fill() {
    local file=$1 name=$2 value=$3
    [ "$(grep -c "^$name=" "$file")" = 1 ] || die "${file##*/} has not exactly one line that begins with $name="
    sed -i "s|^$name=.*|$name=$value|" "$file"
}

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
mkdir -p "$dir" "$work/quadlet"
install -m 0755 "$source/install.sh" "$work/"
install -m 0644 "$source/quadlet/jupyter-ai-runner.container.in" "$work/quadlet/"
fill "$work/install.sh" docs "https://github.com/$repo/blob/$tag"
fill "$work/install.sh" default_image "$image"
# Not beside this install.sh, as in a checkout: get.sh replaces that folder.
# shellcheck disable=SC2016  # install.sh expands it
fill "$work/install.sh" folders '$HOME/jupyter-ai-runner'
tar -czf "$dir/install.tar.gz" -C "$work" --sort=name --mtime=@0 --owner=0 --group=0 --numeric-owner install.sh quadlet

install -m 0755 "$source/get.sh" "$work/"
fill "$work/get.sh" repo "$repo"
fill "$work/get.sh" release "$tag"
fill "$work/get.sh" image "$image"
fill "$work/get.sh" install_sha256 "$(sha256sum "$dir/install.tar.gz" | cut -d' ' -f1)"
bash -n "$work/get.sh"
bash -n "$work/install.sh"
mv "$work/get.sh" "$dir/get.sh"
echo "$image" > "$dir/image.txt"

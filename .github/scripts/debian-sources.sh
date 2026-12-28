#!/bin/bash
# debian-sources.sh IMAGE FILE.tar: the source of every Debian package in IMAGE, at the very version that is in it, and
# that of git, which image/Containerfile builds, as one archive. It is attached to the release: the GPL and the LGPL ask whoever passes a program on to offer its source in
# the same place. The packages are in the image unchanged, so Debian's own source packages are that source.
#
# Which they are, the image says itself (/var/lib/dpkg/status.d). They come from snapshot.debian.org, which keeps every
# version that Debian has published, each file checked against the SHA-1 it is stored under there. Needs podman, curl and jq.
set -euo pipefail

die() { echo "debian-sources.sh: $*" >&2; exit 1; }
[ $# -eq 2 ] || die "usage: debian-sources.sh IMAGE FILE.tar"
image=$1 archive=$(realpath -m "$2")
containerfile=$(cd "$(dirname "$0")/../.." && pwd)/image/Containerfile
snapshot=https://snapshot.debian.org
work=$(mktemp -d "${SCRATCH:-${TMPDIR:-/tmp}}/debian-sources.XXXXXX")
trap 'rm -rf "$work"' EXIT
mkdir "$work/sources"

# "Source: name (version)" where the source has another name or version than the package.
podman run --rm --network none --entrypoint /bin/bash "$image" -c '
    for record in /var/lib/dpkg/status.d/*; do
        case $record in *.md5sums) continue ;; esac
        awk "/^Package: /{p=\$2} /^Version: /{v=\$2} /^Source: /{s=\$2; if (NF > 2) w=substr(\$3, 2, length(\$3) - 2)}
             END {print (s ? s : p), (w ? w : v)}" "$record"
    done' | sort -u > "$work/sources/SOURCES.txt"
[ -s "$work/sources/SOURCES.txt" ] || die "$image names no Debian packages"

fetch() { curl --proto '=https' -fsSL --retry 5 --retry-delay 5 --retry-all-errors "$@"; }
fetch_source() {                                    # fetch_source NAME VERSION: its files into sources/NAME_VERSION
    local name=$1 version=$2 dir list sha file
    dir=$work/sources/${name}_${version//:/%3a}
    mkdir "$dir"
    list=$(fetch "$snapshot/mr/package/$name/${version//+/%2B}/srcfiles?fileinfo=1" \
        | jq -r '.fileinfo | to_entries[] | "\(.key) \(.value[0].name)"') || { echo "no source of $name $version"; return 1; }
    while read -r sha file; do
        [[ $sha =~ ^[0-9a-f]{40}$ && $file =~ ^[A-Za-z0-9][A-Za-z0-9.+~_-]*$ ]] || { echo "$name: unexpected file '$file'"; return 1; }
        fetch -o "$dir/$file" "$snapshot/file/$sha" || { echo "cannot fetch $file of $name $version"; return 1; }
        echo "$sha  $dir/$file" | sha1sum --quiet -c - || { echo "$file of $name $version is damaged"; return 1; }
    done <<< "$list"
    compgen -G "$dir/*.dsc" > /dev/null || { echo "$name $version: no .dsc among its files"; return 1; }
}
export -f fetch fetch_source
export work snapshot
# Four at a time: the server is slow, and one of Debian's.
# shellcheck disable=SC2016  # for the shell that xargs starts
xargs -P 4 -L 1 bash -c 'fetch_source "$1" "$2" || exit 255' fetch_source < "$work/sources/SOURCES.txt" \
    || die "the source is not complete"
[ "$(find "$work/sources" -mindepth 1 -maxdepth 1 -type d | wc -l)" = "$(wc -l < "$work/sources/SOURCES.txt")" ] || die "a source is missing"
git=$(sed -n 's/^ARG GIT_VERSION=//p' "$containerfile") git_sha256=$(sed -n 's/^ARG GIT_SHA256=//p' "$containerfile")
[ "$(podman run --rm --network none --entrypoint /usr/bin/git "$image" --version)" = "git version $git" ] || die "$image has another git than $git"
mkdir "$work/sources/git_$git"
fetch -o "$work/sources/git_$git/git-$git.tar.xz" "https://www.kernel.org/pub/software/scm/git/git-$git.tar.xz" || die "cannot fetch git $git"
echo "$git_sha256  $work/sources/git_$git/git-$git.tar.xz" | sha256sum --quiet -c - || die "the source of git $git is damaged"
tar -cf "$archive" -C "$work" --sort=name --mtime=@0 --owner=0 --group=0 --numeric-owner sources
echo "$(wc -l < "$work/sources/SOURCES.txt") source packages and git, $(($(stat -c %s "$archive") >> 20)) MiB: $archive"

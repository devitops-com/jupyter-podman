#!/bin/bash
# get.sh: JupyterLab with coding agents as a rootless Podman service in one command, without a checkout of this repository:
#
#   curl -fsSL https://github.com/devitops-com/jupyter-podman/releases/latest/download/get.sh | bash
#   curl -fsSL https://github.com/devitops-com/jupyter-podman/releases/latest/download/get.sh | bash -s -- --help
#
# Or fetched first, to read before it runs: curl -fsSLO <that URL>, then bash get.sh. What it does, its options and
# what it takes on trust: usage() below, which --help prints, and README.md.
#
# Every release has a get.sh of its own, which installs that release and nothing else. The one in the repository is
# what they are made from (.github/scripts/release-assets.sh), and installs nothing.
#
# Nothing runs before the last line, which calls main inside braces: a download cut short, anywhere, runs nothing.
set -euo pipefail

# What this get.sh installs. release-assets.sh writes these four lines when a release is made: its repository, its tag,
# its image by digest, and the SHA-256 of its install.tar.gz (install.sh and the unit template).
repo=devitops-com/jupyter-podman
release=
image=
install_sha256=

usage() {
    cat <<EOF
get.sh: install JupyterLab with coding agents as a rootless Podman service (a systemd user service), or move it to a
newer release.

  curl -fsSL https://github.com/$repo/releases/latest/download/get.sh | bash
  curl -fsSL https://github.com/$repo/releases/latest/download/get.sh | bash -s -- [options]

Every release has a get.sh of its own, which installs that release. "latest" above is the newest. Another one:
https://github.com/$repo/releases/download/TAG/get.sh
This one installs: ${release:-nothing (it is the copy in the repository, not one of a release)}

What it does. Nothing needs answering on the way, and what is there already stays:

  1. fetches install.sh and the unit template from its release (install.tar.gz), and has install.sh check this host
     (podman, systemd);
  2. pulls the release's image by digest, tags it with the release's name, and verifies that the release workflow
     built it (its build provenance attestation) where the GitHub CLI, gh, is installed and logged in; it warns
     where it cannot;
  3. runs that install.sh, which makes the folders and a token for JupyterLab on the first install, writes the Quadlet
     unit, has systemd start the service at boot (linger) and (re)starts it. A restart saves the open notebooks and ends
     the running kernels.

Options: --no-start writes the unit and does not (re)start the service; --dry-run says what would be done, and nothing is
fetched or changed; -h, --help prints this text. All others go to install.sh, which keeps what the last install used for
one that is not given:

  --work-dir DIR, --data-dir DIR, --home-dir DIR   the notebooks, JupyterLab's data, the agents' home
                                                   (default work, data and home in ~/jupyter-ai-runner)
  --mount SRC[:DST][:ro]                           one more of your folders in the container; --no-mounts: forget those
                                                   of the last install
  --agent NAME                                     the agent that the chat panel asks (default opencode)
  --model-server URL, --model-key-file FILE        a model server of your own; --no-model-server: none
  --listen ADDR:PORT                               default 127.0.0.1:8888; the network as well: 0.0.0.0:8888, with --tls
  --tls, --no-tls, --token-file FILE, --token, --no-token, --claude-config DIR
Its --help says more about each: ~/.local/share/jupyter-podman/<release>/install.sh --help

Needs: Linux on x86-64 with systemd, podman 5.3 or newer, curl, tar, gzip and the coreutils.

On trust. get.sh comes from its release over HTTPS, and is what you trust. All the rest it installs is named in it:
install.tar.gz by its SHA-256, the image by its digest, whose build provenance is verified with gh when that is
possible.
EOF
}

die() { echo "get.sh: $*" >&2; exit 1; }
say() { echo "get.sh: $*"; }
fetch() { curl --proto '=https' --tlsv1.2 -fsSL --retry 3 --retry-delay 2 "$@"; }

main() {
    local docs start=1 dry_run='' options=() tool scripts verdict
    docs=https://github.com/$repo/blob/${release:-main}
    while [ $# -gt 0 ]; do
        case $1 in
            --no-start) start=''; shift ;;
            --dry-run) dry_run=1; shift ;;
            -h|--help) usage; exit 0 ;;
            --image|--now|--check) die "$1 is not for get.sh, which installs its release's image (--help)" ;;
            *) options+=("$1"); shift ;;
        esac
    done
    [ -n "$release" ] \
        || die "this is the repository's copy of get.sh, which installs nothing. The newest release's: curl -fsSL https://github.com/$repo/releases/latest/download/get.sh | bash"
    [ "$(uname -m)" = x86_64 ] || die "the releases' images are built for x86-64, and this machine is $(uname -m)"
    for tool in podman curl tar gzip sed sha256sum realpath systemctl; do
        command -v "$tool" > /dev/null || die "needs $tool ($docs/README.md#requirements)"
    done
    [ "$(id -u)" -ne 0 ] || die "run it as the user the service is to run as, not as root: the service is rootless"

    say "release $release of $repo: $image"
    scripts=${XDG_DATA_HOME:-$HOME/.local/share}/jupyter-podman/$release    # kept: its install.sh changes an option later
    if [ -n "$dry_run" ]; then
        say "dry run, nothing is changed. It would:"
        echo "  fetch the release's install.sh and unit template (install.tar.gz) into $scripts"
        echo "  pull the image, verify its build provenance if gh is installed and logged in, tag it ${image%@*}:$release"
        echo "  run $scripts/install.sh ${start:+--now }${options[*]}"
        exit 0
    fi

    # ---- 1. the release's install.sh and unit template ---------------------------------------------------------------
    # Into a folder of their own, which replaces the last fetch of this release whole.
    rm -rf "$scripts.new"
    mkdir -p "$scripts.new"
    fetch -o "$scripts.new/install.tar.gz" "https://github.com/$repo/releases/download/$release/install.tar.gz" \
        || die "cannot fetch install.tar.gz of the release $release"
    [ "$(sha256sum "$scripts.new/install.tar.gz" | cut -d' ' -f1)" = "$install_sha256" ] \
        || die "the install.tar.gz of the release $release is not the one this get.sh was released with: nothing is installed"
    tar -xzf "$scripts.new/install.tar.gz" -C "$scripts.new" --no-same-owner || die "cannot unpack install.tar.gz"
    rm "$scripts.new/install.tar.gz"
    rm -rf "$scripts"
    mv "$scripts.new" "$scripts"
    # The host, before the image is downloaded: install.sh knows what its unit needs of podman and systemd.
    "$scripts/install.sh" --check < /dev/null || die "this host cannot run the service yet (the line above says why): nothing is installed"

    # ---- 2. the image ------------------------------------------------------------------------------------------------
    if podman image exists "$image"; then
        say "the image is here already"
    else
        say "pulling the image (about 600 MB)"
        podman pull "$image" > /dev/null < /dev/null || die "cannot pull $image"
    fi
    # An image pulled by digest has no tag: it gets the release's, so that podman lists it as what it is. The name it
    # was pulled by goes, or `podman rmi ID` would refuse an image of two names; podman finds it by digest all the same.
    podman tag "$image" "${image%@*}:$release" || die "cannot tag the image as ${image%@*}:$release"
    podman untag "$image" "$image" 2> /dev/null || true         # (an image from an earlier run has that name no more)
    if command -v gh > /dev/null && gh attestation --help > /dev/null 2>&1 && gh auth status > /dev/null 2>&1; then
        verdict=$(gh attestation verify "oci://$image" --repo "$repo" \
                      --signer-workflow "$repo/.github/workflows/release.yml" --source-ref "refs/tags/$release" 2>&1 < /dev/null) \
            || { printf '%s\n' "$verdict" >&2; die "the build provenance of $image does not verify: nothing is installed"; }
        say "verified: $repo's release workflow built this image (its build provenance attestation)"
    else
        echo "get.sh: WARNING: the image's build provenance is NOT verified here: that takes the GitHub CLI (gh), logged in." >&2
        echo "get.sh:          It is the image this get.sh names, by digest. To verify it:" >&2
        echo "get.sh:          gh attestation verify oci://$image --repo $repo --source-ref refs/tags/$release" >&2
    fi

    # ---- 3. the unit, and the start -------------------------------------------------------------------------------------
    "$scripts/install.sh" --image "$image" ${start:+--now} "${options[@]}" < /dev/null
    say "done: the user service 'jupyter-ai-runner' (journalctl --user -u jupyter-ai-runner -f for its log)."
    echo "  Another option later: $scripts/install.sh OPTION --now (it keeps the rest)."
    echo "  A newer release later: curl -fsSL https://github.com/$repo/releases/latest/download/get.sh | bash"
}

{ main "$@"; }

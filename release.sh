#!/bin/bash
# release.sh: make a release of this image, or install one. A release is a version vX.Y.Z: a git tag of this repository,
# with an entry in CHANGELOG.md.
#
#   ./release.sh publish vX.Y.Z [--install] [--yes]
#       Built, tested, scanned and attested on GitHub by .github/workflows/release.yml, pushed to
#       ghcr.io/<owner>/jupyter-ai-runner, and released on GitHub with the files an installation runs. A new vX.Y.Z
#       (newer than every one so far) is tagged on main's HEAD and the tag pushed first; one whose release failed is tried
#       again as tagged. The workflow is started on that tag, so that the release is made by and of that version alone,
#       whatever main holds. Follows the run to the end (Ctrl-C stops the following, not the run), and pushes main then, so
#       that the documents on GitHub never describe a version whose release is not out; --install then installs the
#       release here.
#   ./release.sh dry-run [--branch NAME] [--yes]
#       The same build, tests and scans of a branch as pushed (default main); publishes nothing.
#   ./release.sh install [vX.Y.Z | latest]
#       Verify a release (the build provenance of its get.sh and of the image that names, and the image's SBOM
#       attestation), then run that get.sh, which pulls the image and switches the service to it, keeping the saved
#       install options. Nothing of this checkout is installed.
#
# Needs git and gh (logged in; allowed to push to main and to run workflows), and podman for install. GitHub starts a
# workflow by hand only once it is on main: before the first release, push main.
set -euo pipefail

here=$(cd "$(dirname "$0")" && pwd)
cd "$here"
workflow=release.yml
semver='^v(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)$'

die() { echo "release.sh: $*" >&2; exit 1; }
tmp=''
trap 'rm -rf "${tmp:-}"' EXIT
usage() { sed -n '2,/^set -euo/{/^set -euo/d;s/^# \{0,1\}//;p}' "$0"; exit "${1:-0}"; }

[ $# -gt 0 ] || usage 1
case $1 in -h|--help|help) usage ;; esac
command -v gh > /dev/null || die "needs the GitHub CLI (gh)"
gh_repo=$(gh repo view --json nameWithOwner --jq .nameWithOwner) || die "gh cannot see this repository (gh auth login?)"
image_remote="ghcr.io/$(tr '[:upper:]' '[:lower:]' <<< "${gh_repo%%/*}")/jupyter-ai-runner"

confirm() {
    [ -z "${yes:-}" ] || return 0
    [ -t 0 ] || die "not a terminal: pass --yes to go ahead without asking"
    local answer; read -r -p "$1 [y/N] " answer || true
    [[ $answer =~ ^[Yy] ]] || die "stopped, nothing done"
}

# ---- install: a release, from its own files --------------------------------------------------------------------------
install_release() {
    local tag=$1 ref made_by
    command -v podman > /dev/null || die "install needs podman"
    if [ "$tag" = latest ]; then
        tag=$(gh release view -R "$gh_repo" --json tagName --jq .tagName) || die "no release yet"
    fi
    tmp=$(mktemp -d)                                # global: the EXIT trap removes it
    gh release download "$tag" -R "$gh_repo" --pattern get.sh -D "$tmp" || die "cannot fetch the get.sh of the release $tag"
    # Made by the release workflow, and on this release's tag: a run of it on a branch is signed as well.
    made_by=(--repo "$gh_repo" --signer-workflow "$gh_repo/.github/workflows/$workflow" --source-ref "refs/tags/$tag")
    gh attestation verify "$tmp/get.sh" "${made_by[@]}" \
        || die "the build provenance of the release's get.sh does not verify: nothing is installed"
    ref=$(sed -n 's/^image=//p' "$tmp/get.sh")      # the image it will install: the one to verify
    [[ $ref =~ ^ghcr\.io/[a-z0-9._-]+/jupyter-ai-runner@sha256:[0-9a-f]{64}$ ]] || die "the get.sh of $tag names an unexpected image: $ref"
    echo "release $tag: $ref"
    gh attestation verify "oci://$ref" "${made_by[@]}" \
        || die "the build provenance of $ref does not verify (a package that is still private is not found: its settings on GitHub make it public)"
    gh attestation verify "oci://$ref" "${made_by[@]}" --predicate-type https://spdx.dev/Document/v2.3 \
        || die "the SBOM attestation of $ref does not verify"
    bash "$tmp/get.sh"
}

cmd=$1; shift
if [ "$cmd" = install ]; then
    [ $# -le 1 ] || die "install takes one release: vX.Y.Z or latest"
    [ "${1:-latest}" = latest ] || [[ $1 =~ $semver ]] || die "install: '$1' is not a release vX.Y.Z or latest"
    install_release "${1:-latest}"
    exit 0
fi

version='' then_install='' yes='' branch=main
case $cmd in
    publish)
        [ $# -gt 0 ] || die "publish needs a version, vX.Y.Z"
        case $1 in -h|--help) usage ;; -*) die "publish needs the version first: publish vX.Y.Z [options]" ;; esac
        version=$1; shift
        [[ $version =~ $semver ]] || die "version '$version' is not vX.Y.Z" ;;
    dry-run) ;;
    *) die "unknown command '$cmd' (publish, dry-run, install; --help)" ;;
esac
while [ $# -gt 0 ]; do
    case $1 in
        --install) [ "$cmd" = publish ] || die "--install is for publish"; then_install=1; shift ;;
        --branch)
            if [ "$cmd" != dry-run ] || [ $# -lt 2 ]; then die "--branch NAME is for dry-run"; fi
            branch=$2; shift 2 ;;
        -y|--yes) yes=1; shift ;;
        -h|--help) usage ;;
        *) die "unknown option '$1' (--help)" ;;
    esac
done
git fetch --quiet origin "$branch" --tags || die "cannot fetch $branch from origin"
gh workflow view "$workflow" -R "$gh_repo" > /dev/null 2>&1 \
    || die "GitHub does not know the workflow $workflow: it has to be on main there (git push origin main)"

# Whether a version is released. A draft is what a run leaves that was killed while it uploaded the files: no release.
released() { [ "$(gh release view "$1" -R "$gh_repo" --json isDraft --jq .isDraft 2> /dev/null)" = false ]; }
# main goes to GitHub once the release is out.
push_main() {
    ! main_unpushed || { git push --quiet origin main || die "$version is released, but main is not pushed: git push origin main"; echo "pushed: main"; }
}

# ---- the version -----------------------------------------------------------------------------------------------------
# Sets version_commit and version_new. A new version: main, clean, not behind origin, newer than every vX.Y.Z; it will
# be tagged on HEAD. An existing one: its tag's commit.
check_version() {
    local versions newest
    versions=$(git tag -l 'v*' | grep -E "$semver" | sort -V || true)
    if grep -qxF "$version" <<< "$versions"; then
        version_new=''
        version_commit=$(git rev-parse "$version^{commit}")
        if released "$version"; then push_main; die "$version is released already"; fi
        # A tag that is only here: a publish that was stopped while it pushed it.
        git ls-remote --exit-code origin "refs/tags/$version" > /dev/null || git push --quiet origin "refs/tags/$version" \
            || die "the tag $version is not on GitHub, and cannot be pushed"
        return
    fi
    version_new=1
    newest=$(tail -1 <<< "$versions")
    if [ -n "$newest" ] && [ "$(printf '%s\n%s\n' "$newest" "$version" | sort -V | tail -1)" != "$version" ]; then
        die "$version is new but not newer than the newest version $newest"
    fi
    [ "$(git symbolic-ref --short HEAD 2> /dev/null)" = main ] || die "a new version is tagged on main: check it out first"
    [ -z "$(git status --porcelain --untracked-files=no)" ] || die "uncommitted changes: commit or stash them first"
    [ "$(git rev-list --count HEAD..origin/main)" -eq 0 ] || die "main is behind origin/main: pull first"
    # A version says what it changed: its entry is in the commit it is tagged on.
    grep -qE "^## ${version//./\\.} \([0-9]{4}-[0-9]{2}-[0-9]{2}\)\$" CHANGELOG.md 2> /dev/null \
        || die "CHANGELOG.md has no entry for $version (a line \"## $version ($(date +%F))\"): write it and commit it first"
    version_commit=$(git rev-parse HEAD)
}

# Whether the version's commit is main's HEAD here, and origin does not have it on main yet.
main_unpushed() {
    [ "$(git rev-parse --verify --quiet main || true)" = "$version_commit" ] && [ "$(git rev-list --count origin/main..main)" -gt 0 ]
}

# ---- start the workflow and follow it to the end ---------------------------------------------------------------------
find_run() {   # the run of this dispatch: on this commit, newer than every run before it
    local head=$1 before=$2 url
    for _ in 1 2 3 4 5 6 7 8 9 10; do
        url=$(gh run list -R "$gh_repo" --workflow "$workflow" --event workflow_dispatch --commit "$head" --limit 5 \
              --json databaseId,url --jq "[.[] | select(.databaseId > $before)] | .[0].url // empty")
        [ -z "$url" ] || { echo "$url"; return 0; }
        sleep 3
    done
    return 1
}
run_and_follow() {   # REF COMMIT [-f name=value ...]: start the workflow on origin's branch or tag REF, which is at COMMIT
    local ref=$1 head=$2 out run_url run_id before rc=0 status
    shift 2
    before=$(gh run list -R "$gh_repo" --workflow "$workflow" --limit 20 --json databaseId --jq '[.[].databaseId] | max // 0')
    out=$(gh workflow run "$workflow" -R "$gh_repo" --ref "$ref" "$@" 2>&1) || die "cannot start the workflow: $out"
    run_url=$(grep -oE 'https://[^ ]+/actions/runs/[0-9]+' <<< "$out" | sed -n 1p || true)
    [ -n "$run_url" ] || run_url=$(find_run "$head" "$before") \
        || die "started the workflow but cannot find its run: gh run list --workflow $workflow"
    run_id=${run_url##*/}
    echo "run: $run_url"
    echo "following it (Ctrl-C stops following, not the run)"
    trap 'echo' INT                                 # Ctrl-C ends gh run watch, not this script
    gh run watch "$run_id" -R "$gh_repo" --exit-status --interval 20 || rc=$?
    trap - INT
    [ "$rc" -ne 0 ] || return 0
    status=$(gh run view "$run_id" -R "$gh_repo" --json status --jq .status || echo unknown)
    if [ "$status" != completed ]; then
        echo "stopped following; the run goes on: $run_url"
        [ "$cmd" != publish ] || ! main_unpushed || echo "main is not pushed: once the release is out, git push origin main"
        exit 130
    fi
    gh run view "$run_id" -R "$gh_repo" --log-failed | tail -40 || true
    if [ "$cmd" = publish ] && released "$version"; then
        push_main
        die "$version is released, but the run failed after that: :latest may still be the version before (the header of .github/workflows/$workflow says how to move it): $run_url"
    fi
    [ "$cmd" != publish ] || ! main_unpushed || echo "main is not pushed: the same command again tries this version again, and pushes it then" >&2
    die "the run failed: $run_url"
}

# ---- dry-run ---------------------------------------------------------------------------------------------------------
if [ "$cmd" = dry-run ]; then
    git rev-parse --verify --quiet "origin/$branch" > /dev/null || die "no branch $branch on origin"
    echo "dry run of $gh_repo $branch at $(git rev-parse --short "origin/$branch"): nothing is published"
    [ "$(git rev-parse HEAD)" = "$(git rev-parse "origin/$branch")" ] \
        || echo "  note: it builds origin/$branch as pushed, not your local HEAD ($(git rev-parse --short HEAD))"
    confirm "start it?"
    run_and_follow "$branch" "$(git rev-parse "origin/$branch")" -f dry_run=true
    echo "dry run passed: the run's artifacts are the scan and the SBOM (gh run download -n sbom-and-scan) and the files"
    echo "an installation would run (-n release-files)"
    exit 0
fi

# ---- publish ---------------------------------------------------------------------------------------------------------
check_version
echo "release $version of $gh_repo"
if [ -n "$version_new" ]; then
    echo "  version  new: tagged on main's HEAD $(git rev-parse --short HEAD) \"$(git log --format=%s -1)\""
    [ "$(git rev-list --count origin/main..HEAD)" -eq 0 ] || echo "           main is pushed once the release is out ($(git rev-list --count origin/main..HEAD) commit(s))"
else
    echo "  version  tagged ($(git rev-parse --short "$version_commit")) but not released: tried again"
fi
echo "  GitHub   build, tests, scan, $image_remote:$version attested, the release; :latest if newest"
[ -z "$then_install" ] || echo "  then     install it here"
confirm "go ahead?"
if [ -n "$version_new" ]; then
    git tag "$version" "$version_commit"
    git push --quiet origin "refs/tags/$version" || { git tag -d "$version" > /dev/null; die "cannot push the tag $version"; }
    echo "pushed: refs/tags/$version"
fi
run_and_follow "$version" "$version_commit"
url=$(gh release view "$version" -R "$gh_repo" --json url --jq .url) || die "the run passed but there is no release $version"
echo "released $version: $url"
push_main
if [ -n "$then_install" ]; then install_release "$version"; else echo "install it here with: ./release.sh install $version"; fi

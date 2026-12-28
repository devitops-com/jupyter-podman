#!/bin/bash
# tests/release.sh [IMAGE]: do the files of a release install it, and does release.sh do what it says? Makes the files
# (.github/scripts/release-assets.sh) as the release workflow does, for a version that does not exist, and runs their
# get.sh; then publishes from a repository of its own. Takes seconds, needs no network and
# leaves an installation alone: a HOME of its own, and stand-ins for GitHub (curl), the registry (podman), gh and systemd.
# IMAGE (default localhost/jupyter-ai-runner:latest) stands in for the release's.
set -euo pipefail

repo=$(cd "$(dirname "$0")/.." && pwd)
image=${1:-localhost/jupyter-ai-runner:latest}
podman image exists "$image" || { echo "tests/release.sh: no image $image: ./build.sh makes it" >&2; exit 2; }
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
failed=0
check() {  # check DESCRIPTION COMMAND...: the command has to succeed
    local what=$1; shift
    if out=$("$@" 2>&1); then echo "ok    $what"; else echo "FAIL  $what"; tail -12 <<< "$out" | while IFS= read -r line; do echo "        $line"; done; failed=1; fi
}
refused() { ! "$@"; }

tag=v9.8.7
released=ghcr.io/devitops-com/jupyter-ai-runner@sha256:$(printf 'a%.0s' {1..64})
assets() { "$repo/.github/scripts/release-assets.sh" "$work/assets" devitops-com/jupyter-podman "$@"; }
check "the release's files are made"      assets "$tag" "$released"
check "twice the same"                    bash -c "cp -r '$work/assets' '$work/first' && $(declare -f assets); repo='$repo' work='$work' assets '$tag' '$released' && diff -r '$work/assets' '$work/first'"
check "not for a tag that is no version"  refused assets rel-1 "$released"
check "not for another owner's image"     refused assets "$tag" "${released/devitops-com/somebody}"

# The stand-ins. podman: the real one, which finds this user's images by HOME, with IMAGE for the release's; what would
# change something is written down. curl: from the release's files.
mkdir -p "$work"/{bin,home}
cat > "$work/bin/podman" <<PODMAN
#!/bin/bash
case \$1 in pull|tag|untag) echo "podman \$*" >> "$work/log"; exit ;; esac
args=()
for a; do [ "\$a" != "$released" ] || a=$image; args+=("\$a"); done
HOME="$HOME" exec "$(command -v podman)" "\${args[@]}"
PODMAN
cat > "$work/bin/curl" <<CURL
#!/bin/bash
echo "curl \$*" >> "$work/log"
[[ \${*: -1} == https://github.com/devitops-com/jupyter-podman/releases/download/$tag/install.tar.gz ]] || exit 22
while [ "\$1" != -o ]; do shift; done
cp "$work/assets/install.tar.gz" "\$2"
CURL
cat > "$work/bin/systemctl" <<SYSTEMCTL
#!/bin/sh
echo "systemctl \$*" >> "$work/log"
case "\$*" in *LoadState*) echo loaded ;; *is-active*) exit 3 ;; esac
SYSTEMCTL
printf '#!/bin/sh\necho yes\n' > "$work/bin/loginctl"
printf '#!/bin/sh\nexit 1\n' > "$work/bin/gh"        # not logged in
chmod +x "$work"/bin/*
get() { env -u XDG_CONFIG_HOME -u XDG_DATA_HOME HOME="$work/home" PATH="$work/bin:$PATH" bash "$@"; }
unit=$work/home/.config/containers/systemd/jupyter-ai-runner.container
scripts=$work/home/.local/share/jupyter-podman/$tag
nothing() { [ -z "$(ls -A "$work/home")" ]; }

check "the repository's get.sh installs nothing" refused get "$repo/get.sh"
check "--dry-run says what it would do"   bash -c "$(declare -f get); work='$work'; get '$work/assets/get.sh' --dry-run --agent pi | grep -q 'install.sh --now --agent pi'"
check "and does nothing"                  nothing
head -c $(($(stat -c %s "$work/assets/get.sh") - 5)) "$work/assets/get.sh" > "$work/cut.sh"
check "a get.sh that was cut short does nothing" bash -c "$(declare -f get nothing); work='$work'; get '$work/cut.sh' || true; nothing"
cp "$work/assets/install.tar.gz" "$work/good"; echo >> "$work/assets/install.tar.gz"
check "refuses files that are not the release's" refused get "$work/assets/get.sh"
check "and has written no unit"           test ! -e "$unit"
cp "$work/good" "$work/assets/install.tar.gz"
check "installs, piped into bash"         bash -c "$(declare -f get); work='$work'; get -s -- --agent pi < '$work/assets/get.sh'"
check "the unit runs the release's image" grep -qx "Image=$(podman image inspect "$image" --format '{{.Id}}')" "$unit"
check "which has the release's name"      grep -qxF "podman tag $released ${released%@*}:$tag" "$work/log"
check "the option reached install.sh"     grep -q 'AGENT=pi ' "$unit"
check "the folders are in ~/jupyter-ai-runner, not beside the scripts" bash -c "
    ls -d '$work'/home/jupyter-ai-runner/{work,data,home} && [ \"\$(ls '$scripts' | paste -sd ' ')\" = 'install.sh quadlet' ]"
check "the service was started"           grep -qx 'systemctl --user restart jupyter-ai-runner.service' "$work/log"
[ -f "$unit" ] || { echo "tests/release.sh: no unit, nothing more to test" >&2; exit 1; }
echo mine > "$work/home/jupyter-ai-runner/work/notebook.ipynb"; cp "$unit" "$work/unit"
check "again: the same unit, the option kept, the notebooks too" bash -c "$(declare -f get); work='$work'
    get '$work/assets/get.sh' && cmp '$unit' '$work/unit' && grep -qx mine '$work/home/jupyter-ai-runner/work/notebook.ipynb'"
check "an option without its value is refused" refused get "$work/assets/get.sh" --work-dir
check "the kept install.sh changes one option later" bash -c "$(declare -f get); work='$work'; get '$scripts/install.sh' --agent opencode && grep -q 'AGENT=opencode ' '$unit'"

# --- release.sh, against a stand-in for GitHub: a bare repository, and a gh that knows runs and releases. What the run of the
# workflow does is in $work/run: release (it makes the release), late (that, and fails after it), or fail.
mkdir "$work/gh"
git init -q --bare "$work/origin.git"
git init -q -b main "$work/clone"
(cd "$repo" && tar -c release.sh .github) | tar -x -C "$work/clone"
cd "$work/clone"
git config user.name test; git config user.email test@example.com
git remote add origin "$work/origin.git"
commit() { git add -A && git commit -q --allow-empty -m "$1"; }
printf '# changelog\n\n## v0.1.0 (unreleased)\n\nFirst.\n' > CHANGELOG.md; commit first; git push -q origin main
cat > "$work/bin/gh" <<GH
#!/bin/bash
echo "gh \$*" >> "$work/log"
last=\$(cat "$work/gh/last" 2> /dev/null)
case "\$1 \$2" in
    "repo view") echo devitops-com/jupyter-podman ;;
    "workflow view") ;;
    "run list") echo 1 ;;
    "workflow run") echo "\$7" > "$work/gh/last"; echo https://github.com/x/y/actions/runs/7 ;;
    "run watch") case \$(cat "$work/run") in release) echo false > "$work/gh/\$last" ;; late) echo false > "$work/gh/\$last"; exit 1 ;; *) exit 1 ;; esac ;;
    "run view") [[ "\$*" == *status* ]] && echo completed ;;
    "release view") cat "$work/gh/\$3" 2> /dev/null ;;
    *) exit 1 ;;
esac
GH
publish() { env PATH="$work/bin:$PATH" ./release.sh publish "$1" --yes; }
on_origin() { [ "$(git ls-remote origin "$1" | cut -f1)" = "$(git rev-parse "$2")" ]; }
check "release.sh: no version without a date in the changelog" refused publish v0.1.0
check "and no tag of it"                 bash -c "[ -z '$(git tag)' ]"
sed -i 's/(unreleased)/(2026-01-02)/' CHANGELOG.md; commit "v0.1.0"
echo fail > "$work/run"
check "a run that fails: the tag is pushed, main is not" bash -c "$(declare -f publish on_origin); work='$work'
    ! publish v0.1.0 && on_origin refs/tags/v0.1.0 v0.1.0 && ! on_origin refs/heads/main main"
git push -q origin :refs/tags/v0.1.0                # as when the push of the tag was stopped
echo true > "$work/gh/v0.1.0"                       # a draft, which a run left that was killed
echo release > "$work/run"
check "the same again: the tag is pushed, the release made, main pushed" bash -c "$(declare -f publish on_origin); work='$work'
    publish v0.1.0 && on_origin refs/tags/v0.1.0 v0.1.0 && on_origin refs/heads/main main"
check "not twice"                         refused publish v0.1.0
printf '# changelog\n\n## v0.2.0 (2026-01-03)\n\nSecond.\n' > CHANGELOG.md; commit "v0.2.0"
echo late > "$work/run"
check "a run that fails after the release: main is pushed, and what is left is said" bash -c "$(declare -f publish on_origin); work='$work'
    out=\$(publish v0.2.0 2>&1) && exit 1; echo \"\$out\"; grep -q 'is released, but the run failed after that' <<< \"\$out\" && on_origin refs/heads/main main"
check "no version older than the newest"  refused publish v0.1.5
echo change >> CHANGELOG.md
check "none with uncommitted changes"     refused publish v0.3.0
cd "$repo"

if [ "$failed" != 0 ]; then echo "tests/release.sh: FAILS" >&2; exit 1; fi
echo "tests/release.sh: passes"

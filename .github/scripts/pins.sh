#!/bin/bash
# pins.sh: the pins that Dependabot does not know, against their projects' newest releases, as a Markdown table. It changes
# nothing and judges nothing: a pin is raised by hand (BUILD.md, "Updates"). pnpm and PDFium's licences go with OpenWork's
# version, and Typst's other packages with Callisto's. Needs gh (GH_TOKEN), curl and jq.
set -euo pipefail

repo=$(cd "$(dirname "$0")/../.." && pwd)
wait_days=7                                         # a new release waits a week, as with Dependabot's cooldown
die() { echo "pins.sh: $*" >&2; exit 1; }
arg() { sed -n "s/^ARG $1=//p" "$repo/image/Containerfile" | sed -n 1p; }
tool() { sed -nE "s/^  $1: [^@]*:v?([^@]*)@.*/\1/p" "$repo/.github/workflows/$2" | sed -n 1p; }
github() { gh api "repos/$1/releases/latest" --jq '[(.tag_name | sub("^(bun-)?v"; "")), .published_at[0:10]] | @tsv'; }
npm() { curl -fsSL "https://registry.npmjs.org/$1" | jq -r '."dist-tags".latest as $v | [$v, .time[$v][0:10]] | @tsv'; }
# git has no releases on GitHub: the newest archive where its project publishes them
git_archive() {
    curl -fsSL https://www.kernel.org/pub/software/scm/git/ | sed -nE 's/.*>git-([0-9.]+)\.tar\.xz<\/a> +([0-9A-Za-z-]+) .*/\1 \2/p' \
        | sort -V | tail -1 | { read -r version date && printf '%s\t%s\n' "$version" "$(date -u -d "$date" +%F)"; }
}
# CPython: the newest of this minor version that python-build-standalone, where uv takes it from, has built
cpython() {
    gh api repos/astral-sh/python-build-standalone/releases/latest --jq "[([.assets[].name
        | capture(\"^cpython-(?<v>${1%.*}\\\\.[0-9]+)\\\\+\") .v] | unique | sort_by(split(\".\") | map(tonumber)) | last), .published_at[0:10]] | @tsv"
}
# Node.js: the newest of this major version, which OpenWork asks for
node() { curl -fsSL https://nodejs.org/dist/index.json | jq -r --arg major "v${1%%.*}." '[.[] | select(.version | startswith($major))][0] | [(.version | ltrimstr("v")), .date] | @tsv'; }
# OpenWorker is taken from a commit: this is the newest one
openworker() { gh api repos/andrewyng/openworker/commits/HEAD --jq '[.sha[0:7], .commit.committer.date[0:10]] | @tsv'; }
sheetjs() { curl -fsSL https://cdn.sheetjs.com/xlsx-latest/package/package.json | jq -r '[.version, "?"] | @tsv'; }
typst_package() { curl -fsSL https://packages.typst.org/preview/index.json | jq -r --arg name "$1" '[.[] | select(.name == $name)] | max_by(.version | split(".") | map(tonumber)) | [.version, (.updatedAt | todate[0:10])] | @tsv'; }
row() {                                             # row NAME PINNED COMMAND...: the command prints "version<TAB>date"
    local name=$1 pinned=$2 answer version date note=''
    shift 2
    [ -n "$pinned" ] || die "no pin found for $name"
    answer=$("$@") || die "cannot read the newest release of $name"
    IFS=$'\t' read -r version date <<< "$answer"
    if [ "$pinned" != "$version" ]; then
        note=behind
        [ "$date" = '?' ] || [ $((($(date -u +%s) - $(date -u -d "$date" +%s)) / 86400)) -ge "$wait_days" ] || note="behind, less than $wait_days days old"
    fi
    echo "| $name | $pinned | $version | $date | $note |"
}
echo '| Pin | Here | Newest | Released | |'
echo '| --- | --- | --- | --- | --- |'
row uv "$(arg UV_VERSION)" github astral-sh/uv
row CPython "$(arg PYTHON_VERSION)" cpython "$(arg PYTHON_VERSION)"
row git "$(arg GIT_VERSION)" git_archive
row Bun "$(arg BUN_VERSION)" github oven-sh/bun
row OpenCode "$(arg OPENCODE_VERSION)" github anomalyco/opencode
row Pi "$(arg PI_VERSION)" github earendil-works/pi
row Node.js "$(arg NODE_VERSION)" node "$(arg NODE_VERSION)"
row OpenWork "$(arg OPENWORK_VERSION)" npm openwork-server
row OpenWorker "$(arg OPENWORKER_REVISION | cut -c1-7)" openworker
row Typst "$(arg TYPST_VERSION)" github typst/typst
row Callisto "$(sed -n 's/^ARG TYPST_PACKAGES="callisto-\([0-9.]*\):.*/\1/p' "$repo/image/Containerfile")" typst_package callisto
row pandoc "$(arg PANDOC_VERSION)" github jgm/pandoc
row "SheetJS (in OpenWorker)" "$(arg XLSX_VERSION)" sheetjs
row pi-acp "$(jq -r '.dependencies["pi-acp"]' "$repo/image/pi-acp/package.json")" npm pi-acp
row Trivy "$(tool TRIVY_IMAGE release.yml)" github aquasecurity/trivy
row Syft "$(tool SYFT_IMAGE release.yml)" github anchore/syft
row Hadolint "$(tool HADOLINT_IMAGE code-scan.yml)" github hadolint/hadolint

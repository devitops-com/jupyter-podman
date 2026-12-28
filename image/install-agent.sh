#!/bin/bash
# install-agent NAME [VERSION]: download a vendor's coding agent and install it into HOME, with the vendor's own installer.
#
#   claude     Claude Code, by Anthropic
#   codex      Codex, by OpenAI
#   copilot    GitHub Copilot CLI, by GitHub
#
# None of them is part of this image: each comes from its vendor, under the vendor's terms. HOME is a folder of yours on
# the host, so the agent, its login and its sessions are still there after a restart and with a newer image. Each is
# updated by its own command (claude update, codex update, copilot update). OpenCode and Pi are in the image.
set -euo pipefail

die() { echo "install-agent: $*" >&2; exit 1; }
usage() { sed -n '2,/^set -euo/{/^set -euo/d;s/^# \{0,1\}//;p}' "$0"; }

name=${1:-} version=${2:-}
[[ $version =~ ^[0-9A-Za-z.-]*$ ]] || die "'$version' is not a version"
case $name in
    claude)
        title="Claude Code (Anthropic)" url=https://claude.ai/install.sh size="330 MB"
        terms="https://code.claude.com/docs/en/legal-and-compliance"
        next="claude" ;;
    codex)
        title="Codex (OpenAI)" url=https://chatgpt.com/codex/install.sh size="200 MB, 490 MB unpacked"
        terms="https://openai.com/policies/ (the program itself is open source, Apache-2.0)"
        next="codex, or without a browser on this machine: codex login --device-auth" ;;
    copilot)
        title="GitHub Copilot CLI (GitHub)" url=https://gh.io/copilot-install size="190 MB, 600 MB unpacked"
        terms="https://github.com/github/copilot-cli/blob/main/LICENSE.md"
        next="copilot login" ;;
    ''|-h|--help) usage; exit 0 ;;
    *) die "no agent '$name' here: claude, codex or copilot (--help)" ;;
esac

echo "$title is not part of this image. It comes from its vendor ($url), and the vendor's terms apply:"
echo "  $terms"
echo "Download: about $size, into $HOME."
if [ -t 0 ]; then
    read -r -p "Install it? [y/N] " answer
    [[ $answer == [yY]* ]] || die "nothing installed"
fi

# The whole installer first: a connection that breaks must not leave half a script running.
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
curl -fsSL --retry 3 --proto '=https' --proto-redir '=https' -o "$tmp/install.sh" "$url" || die "cannot download $url"
echo "Installing. This can take some minutes, and may show nothing meanwhile."
case $name in
    claude) bash "$tmp/install.sh" ${version:+"$version"} < /dev/null ;;
    codex)
        rm -rf "$HOME"/.codex/packages/*/install.lock.d         # of an installation that was cut short
        CODEX_NON_INTERACTIVE=1 sh "$tmp/install.sh" ${version:+--release "$version"} < /dev/null ;;
    copilot) VERSION=${version:+v$version} bash "$tmp/install.sh" < /dev/null ;;
esac
[ -x "$HOME/.local/bin/$name" ] || die "the installer ended, but there is no $HOME/.local/bin/$name"
/opt/agents.sh > /dev/null                          # the Jupyter tools, the instructions, the model server
echo "installed: $("$name" --version 2> /dev/null | sed -n 1p)"
echo "  start   $next; or its icon in the Launcher, once the page is loaded again"
echo "  update  $name update"
[ "$name" != copilot ] || echo "  chat    the chat panel offers it once you send /refresh-personas there"

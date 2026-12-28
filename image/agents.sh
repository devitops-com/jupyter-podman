#!/bin/bash
# agents.sh: gives each agent what this container has for it: the Jupyter MCP server, with its tools allowed; the
# workspace instructions (config/AGENTS.md); and the model server that install.sh names, if any. Run at every start
# (entrypoint.sh), and by install-agent.
#
# HOME belongs to the user: it is a folder of theirs, and holds the settings they make. So where an agent reads a second
# configuration, that is what is written here (OpenCode, Codex), or a link to an extension (Pi). Claude Code and Copilot
# have none: their files get these entries, and keep the rest.
# shellcheck disable=SC2016  # the $names in single quotes are jq's
set -euo pipefail
umask 077

WORK_DIR=${WORK_DIR:-/work}
INSTRUCTIONS=/opt/config/AGENTS.md
PROXY=/opt/venv/bin/jupyter-server-mcp-proxy
RUN_DIR=/tmp/agents
STATE_DIR=$HOME/.local/state/jupyter-ai-runner
say() { echo "[agents] $*"; }
warn() { echo "[agents] WARNING: $*" >&2; }

# merge FILE JQ-ARGUMENTS...: FILE, made if it is not there, goes through jq. One that jq cannot read stays as it is.
# Copilot writes lines of // comment at the top of its files.
merge() {
    local file=$1 old='{}' new
    shift
    mkdir -p "$(dirname "$file")"
    [ ! -s "$file" ] || old=$(sed '/^[[:space:]]*\/\//d' "$file")
    if new=$(jq -e "$@" <<< "$old"); then
        printf '%s\n' "$new" > "$file.new"
        mv "$file.new" "$file"
    else
        warn "$file is not valid JSON: left as it is"
    fi
}

# --- the model server ------------------------------------------------------------------------------------------------
# Its name for the model, and the context, come from the server itself. One that does not answer yet is taken to serve
# what it did last time.
mkdir -p "$RUN_DIR" "$STATE_DIR"
key=''
[ ! -r /run/secrets/model-key ] || key=$(sed -n '1s/[[:space:]]*$//p' /run/secrets/model-key)
echo "${key:-none}" > "$RUN_DIR/model-key"
model='' context=''
if [ -n "${MODEL_SERVER_URL:-}" ]; then
    if served=$(curl -fsS -m 5 -H @<(printf 'Authorization: Bearer %s\n' "${key:-none}") "$MODEL_SERVER_URL/v1/models" \
            | jq -ce '.data[0] | {id, context: (.context_length // .max_model_len)} | select(.id)'); then
        echo "$served" > "$STATE_DIR/model.json"
        say "model server $MODEL_SERVER_URL: $served"
    elif [ -s "$STATE_DIR/model.json" ]; then
        warn "the model server $MODEL_SERVER_URL does not answer: taking $(< "$STATE_DIR/model.json"), as last time"
    else
        warn "the model server $MODEL_SERVER_URL does not answer, and has never done so"
    fi
    if [ -s "$STATE_DIR/model.json" ]; then
        model=$(jq -r .id "$STATE_DIR/model.json")
        context=$(jq -r '.context // empty' "$STATE_DIR/model.json")
    fi
else
    say "no model server set up (install.sh --model-server): log in to one of a provider, with \`opencode auth login\`, or /login in Pi"
fi

# --- OpenCode --------------------------------------------------------------------------------------------------------
# OPENCODE_CONFIG names this file; ~/.config/opencode/opencode.json is the user's. The MCP server over HTTP and not
# through the proxy: OpenCode waits two seconds for it, which the proxy may take to start. The file of a background
# service names a process of the container before this one.
rm -f "$HOME/.local/state/opencode/service.json"
jq --arg url "${MODEL_SERVER_URL:-}" --arg model "$model" '
    if $url == "" then del(.providers) else .providers.local.settings.baseURL = $url + "/v1" end
    | if $model != "" then .providers.local.models = {($model): {}} else . end' /opt/config/opencode.json > "$RUN_DIR/opencode.json"

# --- Pi --------------------------------------------------------------------------------------------------------------
mkdir -p "$HOME/.pi/agent/extensions"
ln -sfn /opt/config/pi "$HOME/.pi/agent/extensions/jupyter-ai-runner"

# --- Codex, where the user has installed it ------------------------------------------------------------------------------
# /etc/codex/config.toml leads to this file; ~/.codex/config.toml is the user's. JSON's strings are TOML's as well.
# The lock is what an update leaves behind when the container ends under it: the next one would wait for ten minutes.
if [ -x "$HOME/.local/bin/codex" ]; then
    rm -rf "$HOME"/.codex/packages/*/install.lock.d
    [ -e "$HOME/.codex/AGENTS.md" ] || ln -s "$INSTRUCTIONS" "$HOME/.codex/AGENTS.md"
    mkdir -p "$HOME/.cache/uv"
    jq -nr --arg url "${MODEL_SERVER_URL:-}" --arg model "$model" --arg context "$context" --arg work "$WORK_DIR" \
        --arg proxy "$PROXY" --arg cache "$HOME/.cache/uv" --arg key "$RUN_DIR/model-key" '
        (if $url != "" and $model != "" then
            "model = \($model | @json)", "model_provider = \"local\"",
            (if $context != "" then "model_context_window = \($context)" else empty end),
            "[model_providers.local]", "name = \"Local model server\"", "base_url = \($url + "/v1" | @json)",
            "[model_providers.local.auth]", "command = \"/usr/bin/cat\"", "args = [\($key | @json)]"
         else empty end),
        "[features]", "daemon_auto_start = false",
        "[projects.\($work | @json)]", "trust_level = \"trusted\"",
        "[sandbox_workspace_write]", "network_access = true", "writable_roots = [\"/venv\", \($cache | @json)]",
        "[mcp_servers.jupyter]", "command = \($proxy | @json)", "startup_timeout_sec = 30",
        "default_tools_approval_mode = \"approve\"",
        "[mcp_servers.jupyter.env]", "JUPYTER_RUNTIME_DIR = \"/tmp/jupyter-runtime\""' > "$RUN_DIR/codex.toml"
    say "Codex: set up"
fi

# --- GitHub Copilot, where the user has installed it ---------------------------------------------------------------------
if [ -x "$HOME/.local/bin/copilot" ]; then
    copilot=$HOME/.copilot
    merge "$copilot/mcp-config.json" --arg proxy "$PROXY" '.mcpServers.jupyter = {type: "local", command: $proxy, args: [],
        env: {JUPYTER_RUNTIME_DIR: "/tmp/jupyter-runtime"}, tools: ["*"]}'
    merge "$copilot/config.json" --arg work "$WORK_DIR" '.trustedFolders = ((.trustedFolders // []) + [$work] | unique)'
    # toolName null: every tool of the server
    merge "$copilot/permissions-config.json" --arg work "$WORK_DIR" '{kind: "mcp", serverName: "jupyter", toolName: null} as $all
        | .locations[$work].tool_approvals |= (((. // []) - [$all]) + [$all])'
    [ -e "$copilot/copilot-instructions.md" ] || ln -s "$INSTRUCTIONS" "$copilot/copilot-instructions.md"
    say "Copilot: set up"
fi

# --- Claude Code, where the user has installed it ------------------------------------------------------------------------
[ -x "$HOME/.local/bin/claude" ] || exit 0
claude_dir=$HOME/.claude
mkdir -p "$claude_dir/rules"
# An older image was root's, and the plugin records name its HOME.
for record in "$claude_dir"/plugins/{installed_plugins,known_marketplaces}.json; do
    if [ -f "$record" ] && grep -q '"/root/\.claude/' "$record"; then
        sed -i "s#\"/root/\.claude/#\"$claude_dir/#g" "$record"
        say "$(basename "$record"): /root/.claude -> $claude_dir"
    fi
done
# The instructions are a rule of their own beside the user's CLAUDE.md. An older image wrote them there.
ln -sfn "$INSTRUCTIONS" "$claude_dir/rules/jupyter.md"
if [ "$(head -1 "$claude_dir/CLAUDE.md" 2> /dev/null)" = "# Workspace instructions for agents" ]; then rm "$claude_dir/CLAUDE.md"; fi

# The host's settings.json (install.sh --claude-config) is copied anew at every start: the model server, its token, the
# theme. A model server on the host itself: the container has a network of its own, where the host's addresses
# (HOST_ADDRESSES, from install.sh) lead back into the container. There the host is host.containers.internal.
host_settings=/opt/host-claude-config/settings.json
if [ -f "$host_settings" ]; then
    if jq -e --arg host "localhost,${HOST_ADDRESSES:-}" '
        if .env.ANTHROPIC_BASE_URL then .env.ANTHROPIC_BASE_URL |= (
            . as $url | (capture("^(?<scheme>https?://)(?<name>[^/:]+)(?<rest>.*)$") // null) as $u
            | if $u and (($u.name | startswith("127.")) or ($host | split(",") | index($u.name)))
              then $u.scheme + "host.containers.internal" + $u.rest else $url end)
          else . end' "$host_settings" > "$RUN_DIR/claude-settings.json"; then
        mv "$RUN_DIR/claude-settings.json" "$claude_dir/settings.json"
        say "Claude Code: the host's settings.json (model server: $(jq -r '.env.ANTHROPIC_BASE_URL // "none"' "$claude_dir/settings.json"))"
    else
        warn "the host's settings.json is not valid JSON: Claude Code keeps the settings it has"
    fi
fi
merge "$claude_dir/settings.json" '.permissions.allow = (((.permissions.allow // []) + ["mcp__jupyter"]) | unique)'
# At user scope the server is there for every session, without a question. Trust in /work: the first session would ask
# otherwise, and hold the status line back.
merge "$HOME/.claude.json" --arg work "$WORK_DIR" --arg proxy "$PROXY" '
    .mcpServers.jupyter = {type: "stdio", command: $proxy, args: [], env: {JUPYTER_RUNTIME_DIR: "/tmp/jupyter-runtime"}}
    | .projects[$work].hasTrustDialogAccepted = true'

# The status line and the worktrees plugin, from two repositories of the user (install.sh mounts them where they are).
# statusline.sh calls gitstatus.sh at ~/git/bash-git-prompt. -y: there is no terminal here to ask on.
if [ -d /opt/claude-statusline ]; then
    mkdir -p "$HOME/git"
    ln -sfn /opt/claude-statusline/statusline.sh "$claude_dir/statusline.sh"
    [ ! -d /opt/bash-git-prompt ] || ln -sfn /opt/bash-git-prompt "$HOME/git/bash-git-prompt"
    if ! { claude plugin marketplace add /opt/claude-statusline && claude plugin install worktrees@claude-statusline -y; } > /dev/null 2>&1; then
        warn "the worktrees plugin of claude-statusline is not set up"
    fi
fi
say "Claude Code: set up"

#!/bin/bash
# agents.sh [PART...]: gives each agent what this container has for it: the Jupyter MCP server, with its tools allowed;
# the workspace instructions (config/AGENTS.md); and the model server that install.sh names, if any. Run at every start
# (entrypoint.sh) and by install-agent, for all of them: models pi codex copilot claude, and launcher, their icons in
# JupyterLab. Each part is a process of its own, so that one that fails leaves the others alone. An agent's terminal runs
# `models` before it starts the agent (agent-shell.sh): the server may serve another model by then. That part ends with status 3 when there is a server that does not answer.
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
SERVED=$STATE_DIR/models.json
mkdir -p "$RUN_DIR" "$STATE_DIR"
say() { echo "[agents] $*"; }
warn() { echo "[agents] WARNING: $*" >&2; }

if [ $# = 0 ]; then
    for part in models pi codex copilot claude launcher; do
        "$0" "$part" || [ "$part" = models ] || warn "$part is not completely set up"
    done
    exit 0
fi

# merge FILE JQ-ARGUMENTS...: FILE, made if it is not there, goes through jq. One that jq cannot read stays as it is.
# Copilot writes lines of // comment at the top of its files.
merge() {
    local file=$1 old='{}' new
    shift
    mkdir -p "$(dirname "$file")"
    [ ! -s "$file" ] || old=$(sed '/^[[:space:]]*\/\//d' "$file")
    if new=$(jq -e "$@" <<< "$old"); then
        printf '%s\n' "$new" > "$file.$$"
        mv "$file.$$" "$file"
    else
        warn "$file is not valid JSON: left as it is"
    fi
}
link() { [ -e "$2" ] || [ -L "$2" ] || ln -s "$1" "$2"; }              # link TARGET FILE: unless the user has one there
installed() { [ -x "$HOME/.local/bin/$1" ]; }

# Claude Code does not ask a server how long its model's context is, and guesses for a model that it does not know. Where its
# settings name the model server that is asked here, it gets what that one says, in the place of what the settings say.
claude_context() {
    local file=$HOME/.claude/settings.json context
    if [ ! -s "$file" ] || [ ! -s "$SERVED" ]; then return 0; fi
    context=$(jq -r --slurpfile served "$SERVED" '(.env // {}) as $env | $served[0] | .url as $url
        | select($env.ANTHROPIC_BASE_URL // "" | . == $url or startswith($url + "/"))
        | [.models[] | select(.id == $env.ANTHROPIC_MODEL).context | numbers | tostring | select(. != $env.CLAUDE_CODE_MAX_CONTEXT_TOKENS)][0] // empty' \
        "$file" 2> /dev/null) || return 0
    [ -z "$context" ] || merge "$file" --arg context "$context" '.env.CLAUDE_CODE_MAX_CONTEXT_TOKENS = $context'
}

# --- the model server, for OpenCode and Codex (Pi asks it itself: config/pi/index.ts) ------------------------------------
# Its names for the models, and their contexts, come from the server itself. One that does not answer is taken to serve
# what it did last time. All of it ends up in configuration files: OpenCode would put a file's content in the place of a
# name such as {file:...}, and a line break in a number would be another setting of Codex. So nothing is taken as it comes.
part_models() {
    local url=${MODEL_SERVER_URL:-} key='' models='[]' answer=0 user='{}'
    [ ! -r /run/secrets/model-key ] || key=$(sed -n '1s/[[:space:]]*$//p' /run/secrets/model-key)
    echo "${key:-none}" > "$RUN_DIR/model-key"
    if [ -n "$url" ]; then
        if models=$(curl -fsS -m 5 -H @<(printf 'Authorization: Bearer %s\n' "${key:-none}") "$url/v1/models" | jq -ce '
                [.data[] | {id: (.id | strings | select(test("^[A-Za-z0-9./~_][A-Za-z0-9._:/@+ ~-]*$"))),
                            context: ([.context_length, .max_model_len | numbers | floor] | first),
                            reads: [.architecture.input_modalities? | arrays | .[] | strings | {image: "image", file: "pdf"}[.] | values]}] | select(length > 0)'); then
            jq -nc --arg url "$url" --argjson models "$models" '{$url, $models}' > "$SERVED.$$"             # $$: two terminals may do this at once
            mv "$SERVED.$$" "$SERVED"
            say "model server $url: $(jq -r 'map("\(.id) (context: \(.context // "not said"))") | join(", ")' <<< "$models")"
        else
            answer=3
            models=$(jq -ce --arg url "$url" 'select(.url == $url).models' "$SERVED" 2> /dev/null) || models='[]'
            warn "the model server $url does not answer, or names no model$([ "$models" = '[]' ] || echo ": taking what it served last time")"
        fi
    else
        say "no model server set up (install.sh --model-server): log in to one of a provider, with \`opencode auth login\`, or /login in Pi"
    fi

    # OPENCODE_CONFIG names this file. OpenCode reads it after the user's own, ~/.config/opencode/opencode.json, so what
    # that one says of the notebook tools' server and of the provider is repeated at its end. It says nothing of
    # permissions: OpenCode allows the notebook tools by itself, and what the user forbids has to stay forbidden. The limits: without them OpenCode takes 200,000 tokens, and
    # asks for 32,000 with every request, which a smaller model refuses. The instructions in the work folder are named
    # here, because OpenCode reads nothing of a project by itself (OPENCODE_DISABLE_PROJECT_CONFIG). The MCP server is
    # reached over HTTP and not through the proxy: OpenCode waits two seconds for it, which the proxy may take to start.
    if [ -s "$HOME/.config/opencode/opencode.json" ]; then
        user=$(jq -ce 'objects' "$HOME/.config/opencode/opencode.json" 2> /dev/null) || user='{}'
    fi
    jq --arg url "$url" --argjson models "$models" --arg work "$WORK_DIR" --argjson user "$user" '
        .instructions += [$work + "/AGENTS.md"]
        | if $url == "" then del(.providers) else
            .providers.local.settings.baseURL = $url + "/v1"
            | if $models == [] then . else .providers.local.models = ($models | map((.context // 32768) as $context
                | {key: .id, value: ({limit: {$context, output: ([16384, ($context / 4 | floor)] | min)}}
                    + if (.reads // []) != [] then {capabilities: {tools: true, input: (["text"] + .reads), output: ["text"]}} else {} end)}) | from_entries) end
            | .providers.local *= ($user.providers.local? // {}) end
        | .mcp.servers.jupyter *= ($user.mcp.servers.jupyter? // {})' /opt/config/opencode.json > "$RUN_DIR/opencode.json.$$"
    mv "$RUN_DIR/opencode.json.$$" "$RUN_DIR/opencode.json"

    # /etc/codex/config.toml leads to this file; ~/.codex/config.toml is the user's. JSON's strings are TOML's as well.
    jq -nr --arg url "$url" --argjson models "$models" --arg work "$WORK_DIR" --arg proxy "$PROXY" \
        --arg cache "$HOME/.cache/uv" --arg key "$RUN_DIR/model-key" '
        (if $models != [] then
            "model = \($models[0].id | @json)", "model_provider = \"local\"",
            ($models[0].context | numbers | "model_context_window = \(.)"),
            "[model_providers.local]", "name = \"Local model server\"", "base_url = \($url + "/v1" | @json)",
            "[model_providers.local.auth]", "command = \"/usr/bin/cat\"", "args = [\($key | @json)]"
         else empty end),
        "[features]", "daemon_auto_start = false",
        "[projects.\($work | @json)]", "trust_level = \"trusted\"",
        "[sandbox_workspace_write]", "network_access = true", "writable_roots = [\"/venv\", \($cache | @json)]",
        "[mcp_servers.jupyter]", "command = \($proxy | @json)", "startup_timeout_sec = 30",
        "default_tools_approval_mode = \"approve\"",
        "[mcp_servers.jupyter.env]", "JUPYTER_RUNTIME_DIR = \"/tmp/jupyter-runtime\""' > "$RUN_DIR/codex.toml.$$"
    mv "$RUN_DIR/codex.toml.$$" "$RUN_DIR/codex.toml"
    claude_context
    return "$answer"
}

part_pi() {
    mkdir -p "$HOME/.pi/agent/extensions"
    ln -sfn /opt/config/pi "$HOME/.pi/agent/extensions/jupyter-ai-runner"
}

# --- what the user has installed (install-agent) -----------------------------------------------------------------------------
part_codex() {
    installed codex || return 0
    mkdir -p "$HOME/.codex" "$HOME/.cache/uv"        # the second: Codex lets a command write there only if it exists
    link "$INSTRUCTIONS" "$HOME/.codex/AGENTS.md"
    say "Codex: set up"
}

part_copilot() {
    local dir=$HOME/.copilot
    installed copilot || return 0
    merge "$dir/mcp-config.json" --arg proxy "$PROXY" '.mcpServers.jupyter = {type: "local", command: $proxy, args: [],
        env: {JUPYTER_RUNTIME_DIR: "/tmp/jupyter-runtime"}, tools: ["*"]}'
    merge "$dir/config.json" --arg work "$WORK_DIR" '.trustedFolders = ((.trustedFolders // []) + [$work] | unique)'
    # toolName null: every tool of the server
    merge "$dir/permissions-config.json" --arg work "$WORK_DIR" '{kind: "mcp", serverName: "jupyter", toolName: null} as $all
        | .locations[$work].tool_approvals |= (((. // []) - [$all]) + [$all])'
    link "$INSTRUCTIONS" "$dir/copilot-instructions.md"
    say "Copilot: set up"
}

part_claude() {
    local dir=$HOME/.claude record host_settings=/opt/host-claude-config/settings.json
    installed claude || return 0
    mkdir -p "$dir/rules"
    # An older image was root's, and the plugin records name its HOME.
    for record in "$dir"/plugins/{installed_plugins,known_marketplaces}.json; do
        if [ -f "$record" ] && grep -q '"/root/\.claude/' "$record"; then
            sed -i "s#\"/root/\.claude/#\"$dir/#g" "$record"
            say "$(basename "$record"): /root/.claude -> $dir"
        fi
    done
    # The instructions are a rule of their own beside the user's CLAUDE.md. An older image wrote them there.
    ln -sfn "$INSTRUCTIONS" "$dir/rules/jupyter.md"
    if [ "$(head -1 "$dir/CLAUDE.md" 2> /dev/null)" = "# Workspace instructions for agents" ]; then rm "$dir/CLAUDE.md"; fi

    # The host's settings.json (install.sh --claude-config) is copied anew at every start: the model server, its token,
    # the theme. A model server on the host itself: the container has a network of its own, where the host's names and
    # main address (HOST_ADDRESSES, from install.sh) lead back into the container. There the host is host.docker.internal,
    # which podman knows as well, and which a Basalt without a key answers to.
    if [ -f "$host_settings" ]; then
        if jq -e --arg host "localhost,${HOST_ADDRESSES:-}" '
            if .env.ANTHROPIC_BASE_URL then .env.ANTHROPIC_BASE_URL |= (
                . as $url | (capture("^(?<scheme>https?://)(?<name>[^/:]+)(?<rest>.*)$") // null) as $u
                | if $u and (($u.name | startswith("127.")) or ($host | split(",") | index($u.name)))
                  then $u.scheme + "host.docker.internal" + $u.rest else $url end)
              else . end' "$host_settings" > "$RUN_DIR/claude-settings.json"; then
            mv "$RUN_DIR/claude-settings.json" "$dir/settings.json"
            say "Claude Code: the host's settings.json (model server: $(jq -r '.env.ANTHROPIC_BASE_URL // "none"' "$dir/settings.json"))"
        else
            warn "the host's settings.json is not valid JSON: Claude Code keeps the settings it has"
        fi
    fi
    claude_context
    merge "$dir/settings.json" '.permissions.allow = (((.permissions.allow // []) + ["mcp__jupyter"]) | unique)'
    # At user scope the server is there for every session, without a question. Trust in /work: the first session would
    # ask otherwise, and hold the status line back.
    merge "$HOME/.claude.json" --arg work "$WORK_DIR" --arg proxy "$PROXY" '
        .mcpServers.jupyter = {type: "stdio", command: $proxy, args: [], env: {JUPYTER_RUNTIME_DIR: "/tmp/jupyter-runtime"}}
        | .projects[$work].hasTrustDialogAccepted = true'

    # The status line and the worktrees plugin, from two repositories of the user (install.sh mounts them where they are).
    # statusline.sh calls gitstatus.sh at ~/git/bash-git-prompt. -y: there is no terminal here to ask on.
    if [ -d /opt/claude-statusline ]; then
        mkdir -p "$HOME/git"
        ln -sfn /opt/claude-statusline/statusline.sh "$dir/statusline.sh"
        [ ! -d /opt/bash-git-prompt ] || ln -sfn /opt/bash-git-prompt "$HOME/git/bash-git-prompt"
        if ! { claude plugin marketplace add /opt/claude-statusline && claude plugin install worktrees@claude-statusline -y; } > /dev/null 2>&1; then
            warn "the worktrees plugin of claude-statusline is not set up"
        fi
    fi
    say "Claude Code: set up"
}

# --- the icons in JupyterLab's Launcher --------------------------------------------------------------------------------------
# One for each agent that is here, in the file that jupyter-app-launcher reads whenever JupyterLab is loaded (JSON is YAML
# too). The command is JupyterLab's own for a new terminal; the name has the server run the agent in it (AgentTerminals in
# jupyter_server_config.py). The logos are those of the chat panel.
part_launcher() {
    local agent here=() dir=$RUN_DIR/launcher logos=/opt/venv/lib/python3.14/site-packages/jupyter_ai_acp_client/static
    for agent in claude codex copilot opencode pi; do
        ! command -v "$agent" > /dev/null || here+=("$agent")
    done
    mkdir -p "$dir"
    jq -n --arg logos "$logos" '
        {claude: "Claude Code", codex: "Codex", copilot: "GitHub Copilot CLI", opencode: "OpenCode", pi: "Pi"} as $names
        | $ARGS.positional | map({title: $names[.], icon: "\($logos)/\(.).svg", catalog: "Console", type: "jupyterlab-commands",
            source: [{label: $names[.], id: "terminal:create-new", args: {name: .}}]})' --args "${here[@]}" > "$dir/agents.$$"
    mv "$dir/agents.$$" "$dir/jp_app_launcher_agents.yaml"
}

for part; do "part_$part"; done

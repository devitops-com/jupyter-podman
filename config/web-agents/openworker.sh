#!/bin/bash
# openworker.sh PORT: OpenWorker, for jupyter-server-proxy (jupyter_server_config.py), with what the other agents get from
# agents.sh: the model server, the notebook tools, which do not ask, and the workspace instructions. It has one place for
# settings, ~/.config/coworker, which is the user's too: so each entry is made only where there is none, and what they
# change in it stays.
# shellcheck disable=SC2016  # the $names in single quotes are jq's, and OpenWorker's
set -euo pipefail

# The model server may serve another model than at the last start.
/opt/agents.sh models || true

SETTINGS=$HOME/.config/coworker
OURS=/tmp/agents/opencode.json
STATE=$HOME/.local/state/jupyter-ai-runner
LAST=$STATE/openworker.json
usual=$(umask)
umask 077
mkdir -p "$SETTINGS"

# merge FILE JQ-ARGUMENTS...: FILE, made if it is not there, goes through jq. One that jq cannot read stays as it is.
merge() {
    local file=$1 old='{}' new
    shift
    [ ! -s "$file" ] || old=$(< "$file")
    if ! new=$(jq -e "$@" <<< "$old"); then
        echo "[openworker] WARNING: $file is not valid JSON: left as it is" >&2
    elif [ "$new" != "$old" ]; then
        printf '%s\n' "$new" > "$file.$$"
        mv "$file.$$" "$file"
    fi
}
link() { [ -e "$2" ] || [ -L "$2" ] || ln -s "$1" "$2"; }

url=$(jq -r '.providers.local.settings.baseURL // ""' "$OURS")
# The context of each model of which the server says it, or the user in OpenCode's settings: agents.sh writes 32768 for the
# others, and OpenWorker may find out more by itself. Each under two names: OpenWorker leaves the provider out where it is
# the one that it starts with.
said=$(jq -c --arg url "$url" 'select(.url + "/v1" == $url).models | map(select(.context).id)' "$STATE/models.json" 2> /dev/null) || said=''
contexts=$(jq -c --argjson said "${said:-[]}" '.providers.local.models // {} | with_entries(
    select(.value.limit.context | numbers) | select(.value.limit.context != 32768 or IN(.key; $said[]))
    | {key: (.key, "llamacpp:" + .key), value: .value.limit.context})' "$OURS")
most=$(jq '[.providers.local.models // {} | .[].limit.context | numbers] | max // 32768' "$OURS")
model=$(jq -r '.providers.local.models // {} | keys_unsorted[0] | values | "llamacpp:" + .' "$OURS")

# "llama.cpp" is OpenWorker's provider for a server of one's own: it asks the server for its models. (The one for vLLM has
# the model answer a trial question every minute, and the one for OpenAI offers OpenAI's models.) The address and the key
# are names here, which OpenWorker looks up in its .env file: that is a link, so the key is in no file of HOME.
# Its browser is off: it needs Playwright, a Chromium and a screen, which are not here.
printf 'JUPYTER_MODEL_SERVER=%s\nJUPYTER_MODEL_KEY=%s\n' "$url" "$(< /tmp/agents/model-key)" > /tmp/agents/openworker.env
link /tmp/agents/openworker.env "$SETTINGS/.env"
if [ ! -L "$SETTINGS/.env" ]; then        # the user has one of their own
    export JUPYTER_MODEL_SERVER=$url JUPYTER_MODEL_KEY
    JUPYTER_MODEL_KEY=$(< /tmp/agents/model-key)
fi
merge "$SETTINGS/secrets.json" --arg url "$url" '{base_url: "${JUPYTER_MODEL_SERVER}", api_key: "${JUPYTER_MODEL_KEY}"} as $ours
    | .["browser:default"] //= {enabled: false}
    | if $url != "" then .["provider:llamacpp"] //= $ours
      elif .["provider:llamacpp"] == $ours then del(.["provider:llamacpp"]) else . end'

# By the context of its model OpenWorker shortens a long session. Where it finds none it takes 128,000 tokens, and 250,000 is
# the most that it lets a session have, whatever the model. What is set here follows the server for as long as it is what
# was set here before; the user's own stays. A default that the server no longer has is none.
if [ -n "$model" ]; then
    last=$(jq -ce objects "$LAST" 2> /dev/null) || last='{}'
    merge "$SETTINGS/model_config.json" --argjson now "$contexts" --argjson last "$last" '
        reduce ($now | to_entries[]) as {$key, $value} (.;
            if (.[$key].context_size // $last.contexts[$key]) == $last.contexts[$key] then .[$key].context_size = $value else . end)'
    merge "$SETTINGS/prefs.json" --argjson most "$most" --argjson last "$last" --argjson models "$(jq -c '.providers.local.models | map_values(1)' "$OURS")" '
        if (.compaction_cap_tokens // $last.most) == $last.most then .compaction_cap_tokens = $most else . end
        | if (.default_model // "" | startswith("llamacpp:")) and ($models[.default_model | ltrimstr("llamacpp:")] | not) then del(.default_model) else . end'
    jq -n --argjson now "$contexts" --argjson most "$most" --argjson last "$last" '{contexts: (($last.contexts // {}) + $now), $most}' > "$LAST"
fi

merge "$SETTINGS/mcp.json" --arg url "$(jq -r .mcp.servers.jupyter.url "$OURS")" \
    '.mcpServers.jupyter //= {type: "http", $url, requires_approval: false}'
link /opt/config/AGENTS.md "$SETTINGS/AGENTS.md"

# OpenWorker goes by a model's name to tell whether it reads pictures: serve.py tells it what the model server says.
COWORKER_IMAGE_MODELS=$(jq -c '[.providers.local.models // {} | to_entries[]
    | select(.value.capabilities.input // [] | index("image")) | .key, "llamacpp:" + .key]' "$OURS")
export COWORKER_IMAGE_MODELS

# The commands that the agent runs get this environment: serve.py takes the token out of it.
export COWORKER_API_TOKEN=$WEB_AGENT_PASSWORD
unset WEB_AGENT_PASSWORD
umask "$usual"
exec /opt/openworker/bin/python /opt/openworker/serve.py --host 127.0.0.1 --port "$1" --cwd "${WORK_DIR:-/work}" ${model:+--model "$model"}

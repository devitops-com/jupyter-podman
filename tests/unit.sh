#!/bin/bash
# tests/unit.sh [IMAGE]: does systemd bring the container up, with the user's mounts? Default
# localhost/jupyter-ai-runner:latest. Takes under a minute and leaves an installation alone: install.sh runs with a HOME
# of its own, and the service that podman's Quadlet generator makes of its unit runs under this user's systemd as a
# runtime unit of another name, on a port that podman picks.
set -euo pipefail

repo=$(cd "$(dirname "$0")/.." && pwd)
image=${1:-localhost/jupyter-ai-runner:latest}
generator=/usr/lib/systemd/user-generators/podman-user-generator
service=jupyter-unit-test-$$
units=$XDG_RUNTIME_DIR/systemd/user
work=$(mktemp -d)
disk=$XDG_RUNTIME_DIR/$service                      # a folder on a mount of its own: this user's runtime folder
cleanup() {
    systemctl --user stop "$service" 2> /dev/null || true
    podman rm -f -t 0 "$service-loopback" > /dev/null 2>&1 || true
    rm -f "$units/$service.service"
    systemctl --user daemon-reload
    systemctl --user reset-failed "$service" 2> /dev/null || true
    rm -rf "$work" "$disk"
}
trap cleanup EXIT

failed=0
check() {  # check DESCRIPTION COMMAND...: the command has to succeed
    local what=$1; shift
    if out=$("$@" 2>&1); then echo "ok    $what"; else echo "FAIL  $what"; tail -12 <<< "$out" | while IFS= read -r line; do echo "        $line"; done; failed=1; fi
}
refused() { ! "$@"; }

# install.sh, with a HOME of its own. systemd does not look there, so the `systemctl` it finds answers in its place;
# and podman, which finds this user's images by HOME, gets the real one.
mkdir -p "$work"/{home/.claude-basalt,home/project,bin} "$disk"
echo '{"env": {}}' > "$work/home/.claude-basalt/settings.json"; echo private > "$work/home/.claude-basalt/history.jsonl"
echo mine > "$work/home/project/file"; echo shared > "$disk/file"
printf '#!/bin/sh\ncase "$*" in *LoadState*) echo loaded ;; *is-active*) exit 3 ;; esac\n' > "$work/bin/systemctl"
printf '#!/bin/sh\nHOME="%s" exec "%s" "$@"\n' "$HOME" "$(command -v podman)" > "$work/bin/podman"
printf '#!/bin/sh\necho yes\n' > "$work/bin/loginctl"                # lingers already: nothing to turn on
chmod +x "$work"/bin/*
install() {
    env -u XDG_CONFIG_HOME HOME="$work/home" PATH="$work/bin:$PATH" "$repo/install.sh" --image "$image" "$@"
}
unit=$work/home/.config/containers/systemd/jupyter-ai-runner.container
conf=$work/home/.config/jupyter-ai-runner/install.conf

# shellcheck disable=SC2088  # install.sh expands the tilde, as a value out of its saved options has one
check "install.sh writes the unit" install --work-dir "$work/w" --data-dir "$work/d" --home-dir "$work/h" \
    --mount '~/project' --mount "$disk:/work/readonly:ro"
check "a second run without options keeps them" bash -c "cp '$unit' '$work/first'; $(declare -f install); \
    work='$work' repo='$repo' image='$image' install && cmp '$unit' '$work/first' && grep -c ^mount= '$conf'"
check "the token is the user's alone, and not in the unit" bash -c "[ \"\$(stat -c %a '$work/home/.config/jupyter-ai-runner/token')\" = 600 ] \
    && [ -s '$unit' ] && ! grep -qF \"\$(cat '$work/home/.config/jupyter-ai-runner/token')\" '$unit'"
for target in /work //work /work/../work /data /home/jupyter /venv /opt/config /opt/host-claude-config /run/secrets/jupyter-token; do
    check "refuses a mount over $target" refused install --mount "$disk:$target"
done
printf '  \nx\n' > "$work/blank"
check "refuses a blank token"             refused install --token-file "$work/blank"
check "refuses no token on the network"  refused install --no-token --listen 0.0.0.0:8888
check "refuses a folder that is not there" refused install --mount "$work/nowhere"
check "refuses a path that breaks the unit" refused install --work-dir "$work/a b"
check "refuses a model server that is no URL" refused install --model-server 192.0.2.1
# The model server: its URL as the container reaches it, and its key. In the unit it ends up in, and nothing of the key.
serves() {  # serves URL ARGUMENTS...: with these, the unit has this MODEL_SERVER_URL ('' for none)
    local url=$1; shift
    install "$@" && [ "$(sed -n 's/.*MODEL_SERVER_URL=\([^ ]*\).*/\1/p' "$unit")" = "$url" ]
}
echo 'not-a-key' > "$work/key"
check "a model server elsewhere"          serves http://192.0.2.1:8080 --model-server http://192.0.2.1:8080/v1/
check "one on this machine"               serves http://host.docker.internal:8080 --model-server "http://$(uname -n):8080" --model-key-file "$work/key"
check "its key is mounted"                grep -qxE "Volume=$work/key:/run/secrets/model-key:ro(,z)?" "$unit"
check "a second run keeps both"           bash -c "$(declare -f install serves); work='$work' repo='$repo' image='$image' unit='$unit'
    serves http://host.docker.internal:8080 && grep -qxE 'Volume=$work/key:/run/secrets/model-key:ro(,z)?' '$unit'"
check "one on this machine, by its full name" bash -c "$(declare -f install serves); work='$work' repo='$repo' image='$image' unit='$unit'
    printf '#!/bin/sh\n[ \"\$2\" = other.example ] && echo 127.0.1.1 other.example || echo 192.0.2.7 \"\$2\"\n' > '$work/bin/getent'; chmod +x '$work/bin/getent'
    serves http://host.docker.internal:8080 --model-server http://other.example:8080 && serves http://elsewhere.example:8080 --model-server http://elsewhere.example:8080
    r=\$?; rm '$work/bin/getent'; exit \$r"
check "a machine without a network can be installed on" bash -c "$(declare -f install); work='$work' repo='$repo' image='$image'
    printf '#!/bin/sh\nexit 2\n' > '$work/bin/ip'; chmod +x '$work/bin/ip'; install; r=\$?; rm '$work/bin/ip'; exit \$r"
check "none"                              bash -c "$(declare -f install serves); work='$work' repo='$repo' image='$image' unit='$unit'
    serves '' --no-model-server && ! grep -q model-key '$unit'"
mkdir -p "$work/home/.config/basalt-podman"
printf 'publish=0.0.0.0:8099\napi_key_file=%s\n' "$work/key" > "$work/home/.config/basalt-podman/install.conf"
check "the Basalt of this machine is found" bash -c "$(declare -f install serves); work='$work' repo='$repo' image='$image' unit='$unit'
    serves http://host.docker.internal:8099 --model-server auto && grep -qxE 'Volume=$work/key:/run/secrets/model-key:ro(,z)?' '$unit'"
printf 'publish=127.0.0.1:8099\n' > "$work/home/.config/basalt-podman/install.conf"
check "but not one that the container cannot reach" bash -c "$(declare -f install serves); work='$work' repo='$repo' image='$image' unit='$unit'
    serves '' && install 2>&1 | grep -q 'does not reach it'"
printf 'publish=0.0.0.0:8099\napi_key_file=/gone/key\n' > "$work/home/.config/basalt-podman/install.conf"
check "nor one whose key is gone: a warning, and an installation" bash -c "$(declare -f install serves); work='$work' repo='$repo' image='$image' unit='$unit'
    serves '' && install 2>&1 | grep -q '/gone/key'"
rm -r "$work/home/.config/basalt-podman"
check "--agent"                           bash -c "$(declare -f install); work='$work' repo='$repo' image='$image' install --agent pi && grep -q 'AGENT=pi ' '$unit'"
check "one that the chat panel does not have, as of an older version: OpenCode answers there" bash -c "$(declare -f install); work='$work' repo='$repo' image='$image'
    install --agent claude 2>&1 | grep -q 'the chat panel has no such agent' && grep -q 'AGENT=opencode ' '$unit' &&
    sed -i 's/^agent=.*/agent=claude/' '$conf' && install && grep -q 'AGENT=opencode ' '$unit' && grep -qx agent=opencode '$conf' &&
    sed -i 's/^agent=.*/agent=another/' '$conf' && install && grep -q 'AGENT=opencode ' '$unit'"
check "refuses a key without a model server" refused install --no-model-server --model-key-file "$work/key"
check "refuses a Claude Code folder without settings" refused install --claude-config "$work/bin"
check "a key file is saved with its whole path" bash -c "$(declare -f install serves); work='$work' repo='$repo' image='$image' unit='$unit'
    cd '$work' && install --model-server http://192.0.2.1:8080 --model-key-file key && cd / && serves http://192.0.2.1:8080 \
    && grep -qxE 'Volume=$work/key:/run/secrets/model-key:ro(,z)?' '$unit' && install --no-model-server"
check "a folder whose name ends in = is the same one the second time" bash -c "$(declare -f install); work='$work' repo='$repo' image='$image'
    install --work-dir '$work/x=' && install && grep -qE '^Volume=$work/x=:/work:rw' '$unit' && [ ! -e '$work/x' ] && install --work-dir '$work/w'"
check "--mount adds to the folders of the last install, --no-mounts forgets them" bash -c "set -e; $(declare -f install); work='$work' repo='$repo' image='$image'
    volumes() { grep -cE \":/work/(project:rw|readonly:ro|third:\$1)\" '$unit'; }
    mkdir -p '$work/third'; install --mount '$work/third'; [ \$(volumes rw) = 3 ]
    install --mount '$work/third:/work/third:ro'; [ \$(volumes ro) = 3 ]
    install --no-mounts --mount '$disk:/work/readonly:ro'; [ \$(volumes ro) = 1 ]
    install --no-mounts --mount '~/project' --mount '$disk:/work/readonly:ro'"
check "a disk that is not mounted now stops it" bash -c "$(declare -f install); work='$work' repo='$repo' image='$image'
    sed 's#^disk=.*#disk=$work/disk#; s#^work_dir=.*#work_dir=$work/disk/notebooks#' '$conf' > '$work/conf'; cp '$conf' '$work/conf.good'; cp '$work/conf' '$conf'
    ! install && [ ! -e '$work/disk' ]; r=\$?; cp '$work/conf.good' '$conf'; exit \$r"
check "refuses an agent that it does not know" refused install --agent 'pi; true'
check "--check installs nothing"          bash -c "rm '$unit'; $(declare -f install); work='$work' repo='$repo' image='$image' install --check && [ ! -e '$unit' ]; r=\$?
    work='$work' repo='$repo' image='$image' install > /dev/null; exit \$r"
# Claude Code's state as an older version of this repository had it, beside install.sh
mkdir -p "$work/checkout"/{quadlet,claude-data/claude-home}; cp "$repo/install.sh" "$work/checkout/"; cp "$repo"/quadlet/* "$work/checkout/quadlet/"
echo session > "$work/checkout/claude-data/claude-home/history.jsonl"; echo '{}' > "$work/checkout/claude-data/claude.json"
check "an older version's Claude Code state is copied, once, also after a run that failed" bash -c "set -e; $(declare -f install); work='$work' repo='$work/checkout' image='$image'
    ! install --home-dir '$work/checkout/home' --listen 0.0.0.0
    install --home-dir '$work/checkout/home' && [ -s '$work/checkout/home/.claude/history.jsonl' ] \
    && [ -e '$work/checkout/home/.claude.json' ] && [ -s '$work/checkout/claude-data/claude-home/history.jsonl' ]
    [ ! -e '$work/checkout/home/.claude.copying' ]
    echo newer > '$work/checkout/home/.claude/history.jsonl'; install && grep -qx newer '$work/checkout/home/.claude/history.jsonl'"
check "back to the first options"         install --home-dir "$work/h" --agent opencode
[ -f "$unit" ] || { echo "tests/unit.sh: no unit, nothing more to test" >&2; exit 1; }

# The service, as Quadlet makes it. For the test: another name, no network, no start at boot.
# The disk's mount point is there all the time; the test has a file in its place, which appears later.
mountpoint=$(command -v mountpoint)
sed -e "s/^ContainerName=.*/ContainerName=$service/" -e 's/^PublishPort=.*/PublishPort=127.0.0.1::8888/' -e 's/^RestartSec=.*/RestartSec=1/' \
    -e "s|^ExecStartPre=$mountpoint -q $XDG_RUNTIME_DIR\$|ExecStartPre=/usr/bin/test -e $work/mounted|" \
    "$unit" > "$work/$service.container"
check "JupyterLab is published for this machine alone" grep -qx 'PublishPort=127.0.0.1:8888:8888' "$unit"
check "the unit waits for the one folder on a disk of its own" bash -c "
    [ \"\$(grep ^ExecStartPre= '$unit')\" = 'ExecStartPre=$mountpoint -q $XDG_RUNTIME_DIR' ]"
QUADLET_UNIT_DIRS=$work "$generator" -dryrun -user 2> "$work/generator" \
    | awk -v head="---$service.service---" '/^---.*\.service---$/ { on = ($0 == head); next } on' > "$work/service"
[ -s "$work/service" ] || { echo "tests/unit.sh: Quadlet made no service:" >&2; cat "$work/generator" >&2; exit 1; }
check "Quadlet takes the unit without a word" bash -c "! grep -v 'Loading source unit' '$work/generator'"
mkdir -p "$units"
cp "$work/service" "$units/$service.service"
systemctl --user daemon-reload

main() { podman exec -i "$service" "$@"; }
active() { for _ in $(seq 240); do systemctl --user -q is-active "$service" && return; sleep 0.25; done; return 1; }
check "without the disk it does not start" bash -c "! systemctl --user start '$service' && ! podman container exists '$service'"
touch "$work/mounted"
SECONDS=0
check "with it, it starts by itself" active
check "and is active only once JupyterLab answers (${SECONDS} s)" main curl -fsS -m 5 http://localhost:8888/api
[ "$failed" = 0 ] || journalctl --user -u "$service" -n 20 --no-pager
check "the container is healthy" bash -c "[ \"\$(podman inspect -f '{{.State.Health.Status}}' $service)\" = healthy ]"
url=http://$(podman port "$service" 8888)
check "from the host: asks for the token" bash -c "[ \"\$(curl -s -m 5 -o /dev/null -w '%{http_code}' $url/api/contents)\" = 403 ]"
check "from the host: takes the token of the file" bash -c "curl -fsS -m 5 -o /dev/null -H \"Authorization: token \$(cat '$work/home/.config/jupyter-ai-runner/token')\" $url/api/contents"
check "the host's desktop is out of reach" bash -c "! podman exec $service grep -q '@/tmp/.X11-unix' /proc/net/unix && [ \"\$(podman inspect -f '{{.HostConfig.NetworkMode}}' $service)\" != host ]"
# Something that listens on the host's loopback, as a model server or a database may: tried under every name and address
# by which the container could reach this machine.
port=$((20000 + RANDOM % 10000))
podman run -d --rm --name "$service-loopback" --network=host --entrypoint /opt/venv/bin/python "$image" -m http.server -b 127.0.0.1 "$port" > /dev/null
check "and so is what listens on its loopback" bash -c "
    for _ in {1..40}; do curl -fs -m 2 -o /dev/null http://127.0.0.1:$port && break; sleep 0.25; done
    curl -fsS -m 5 -o /dev/null http://127.0.0.1:$port && podman exec $service bash -c '
        for name in localhost host.containers.internal host.docker.internal \$(cut -f1 /etc/hosts | sort -u) 169.254.1.{1..9}; do
            ! curl -s -m 2 -o /dev/null http://\$name:$port || { echo \"reached as \$name\"; exit 1; }
        done'"
podman rm -f -t 0 "$service-loopback" > /dev/null
check "no capability, none to gain" bash -c "podman exec $service grep -q 'CapEff:.0000000000000000' /proc/self/status \
    && podman exec $service grep -q 'NoNewPrivs:.1' /proc/self/status"
check "the host's Claude settings are there, read-only, and nothing else of that folder" bash -c "
    [ \"\$(podman exec $service ls -A /opt/host-claude-config)\" = settings.json ] &&
    ! podman exec $service bash -c 'echo >> /opt/host-claude-config/settings.json'"
check "a mounted folder is there, and written to as the user" bash -c "podman exec $service bash -c 'grep -qx mine /work/project/file && touch /work/project/new' && [ -O '$work/home/project/new' ]"
check "HOME is the user's folder: what is there outlives the container" bash -c "podman exec $service bash -c 'mkdir -p ~/.local/bin && printf \"#!/bin/sh\\necho mine\\n\" > ~/.local/bin/mine && chmod +x ~/.local/bin/mine' && [ -O '$work/h/.local/bin/mine' ]"
check "a read-only one is read-only" bash -c "podman exec $service grep -qx shared /work/readonly/file && ! podman exec $service touch /work/readonly/new"
check "restart" systemctl --user restart "$service"
check "a program installed into HOME is there again, and in PATH" bash -c "[ \"\$(podman exec $service mine)\" = mine ]"
check "systemctl stop" systemctl --user stop "$service"
check "it ended by itself" bash -c "
    [ \"\$(systemctl --user show $service -p Result --value)\" = success ] &&
    [ \"\$(journalctl --user -u $service --no-pager | grep -c 'entrypoint. stopped')\" = 2 ]"

if [ "$failed" != 0 ]; then echo "tests/unit.sh: FAILS" >&2; exit 1; fi
echo "tests/unit.sh: passes"

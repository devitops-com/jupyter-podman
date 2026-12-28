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
check "install.sh writes the unit" install --work-dir "$work/w" --data-dir "$work/d" --state-dir "$work/s" \
    --mount '~/project' --mount "$disk:/work/readonly:ro"
check "a second run without options keeps them" bash -c "cp '$unit' '$work/first'; $(declare -f install); \
    work='$work' repo='$repo' image='$image' install && cmp '$unit' '$work/first' && grep -c ^mount= '$conf'"
check "the token is the user's alone, and not in the unit" bash -c "[ \"\$(stat -c %a '$work/home/.config/jupyter-ai-runner/token')\" = 600 ] \
    && [ -s '$unit' ] && ! grep -qF \"\$(cat '$work/home/.config/jupyter-ai-runner/token')\" '$unit'"
for target in /work //work /work/../work /data /opt/config /opt/host-claude-config /run/secrets/jupyter-token; do
    check "refuses a mount over $target" refused install --mount "$disk:$target"
done
printf '  \nx\n' > "$work/blank"
check "refuses a blank token"             refused install --token-file "$work/blank"
check "refuses no token on the network"  refused install --no-token --listen 0.0.0.0:8888
check "refuses a folder that is not there" refused install --mount "$work/nowhere"
check "refuses a path that breaks the unit" refused install --work-dir "$work/a b"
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
check "the host's desktop and loopback are out of reach" bash -c "! podman exec $service grep -q '@/tmp/.X11-unix' /proc/net/unix && [ \"\$(podman inspect -f '{{.HostConfig.NetworkMode}}' $service)\" != host ]"
check "no capability, none to gain" bash -c "podman exec $service grep -q 'CapEff:.0000000000000000' /proc/self/status \
    && podman exec $service grep -q 'NoNewPrivs:.1' /proc/self/status"
check "the host's Claude settings are there, read-only, and nothing else of that folder" bash -c "
    [ \"\$(podman exec $service ls -A /opt/host-claude-config)\" = settings.json ] &&
    ! podman exec $service bash -c 'echo >> /opt/host-claude-config/settings.json'"
check "a mounted folder is there, and written to as the user" bash -c "podman exec $service bash -c 'grep -qx mine /work/project/file && touch /work/project/new' && [ -O '$work/home/project/new' ]"
check "a read-only one is read-only" bash -c "podman exec $service grep -qx shared /work/readonly/file && ! podman exec $service touch /work/readonly/new"
check "restart" systemctl --user restart "$service"
check "systemctl stop" systemctl --user stop "$service"
check "it ended by itself" bash -c "
    [ \"\$(systemctl --user show $service -p Result --value)\" = success ] &&
    [ \"\$(journalctl --user -u $service --no-pager | grep -c 'entrypoint. stopped')\" = 2 ]"

if [ "$failed" != 0 ]; then echo "tests/unit.sh: FAILS" >&2; exit 1; fi
echo "tests/unit.sh: passes"

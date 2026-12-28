#!/bin/bash
# runner.sh: prepare a GitHub runner for the build and the tests of this repository: podman's storage on the larger of its
# disks, and a systemd session of the runner's user, which tests/unit.sh starts its service in. Writes SCRATCH (a folder
# with room for an image) and the session's variables to GITHUB_ENV.
set -euo pipefail

echo "runner: $(nproc) CPUs ($(lscpu | sed -n 's/^Model name: *//p')), $(free -h | awk '/^Mem:/{print $2}') of memory"
root_free=$(df --output=avail -k / | tail -1)
mnt_free=$(df --output=avail -k /mnt 2> /dev/null | tail -1 || echo 0)
if [ "${mnt_free:-0}" -gt "$root_free" ]; then store=/mnt/containers; else store=$HOME/containers; fi
sudo mkdir -p "$store"
sudo chown "$(id -u):$(id -g)" "$store"
mkdir -p ~/.config/containers
printf '[storage]\ndriver = "overlay"\ngraphroot = "%s/storage"\n' "$store" > ~/.config/containers/storage.conf
echo "SCRATCH=$store" >> "$GITHUB_ENV"
podman info --format 'podman {{.Version.Version}}, storage {{.Store.GraphRoot}} ({{.Store.GraphDriverName}})'
df -h / /mnt || true

uid=$(id -u)
sudo loginctl enable-linger "$(id -un)"
for _ in {1..30}; do [ -S "/run/user/$uid/bus" ] && break; sleep 1; done
[ -S "/run/user/$uid/bus" ] || { echo "::error::the runner's user has no systemd session"; exit 1; }
echo "XDG_RUNTIME_DIR=/run/user/$uid" >> "$GITHUB_ENV"
echo "DBUS_SESSION_BUS_ADDRESS=unix:path=/run/user/$uid/bus" >> "$GITHUB_ENV"
XDG_RUNTIME_DIR=/run/user/$uid DBUS_SESSION_BUS_ADDRESS=unix:path=/run/user/$uid/bus systemctl --user --version | sed -n 1p

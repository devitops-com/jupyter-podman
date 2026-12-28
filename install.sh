#!/bin/bash
# install.sh: write the Quadlet unit of jupyter-ai-runner into ~/.config/containers/systemd and reload systemd (user
# instance). systemd then brings the container up, at boot too, with the folders below mounted into it.
#
# Options not given are taken from the last install (saved in ~/.config/jupyter-ai-runner/install.conf), else from the
# defaults below, so a plain `./install.sh --now` after a rebuild keeps them.
#
#   --work-dir DIR       the notebooks: JupyterLab's root folder, /work (default ./work of this checkout)
#   --data-dir DIR       JupyterLab's settings, workspaces and databases (default ./data)
#   --state-dir DIR      Claude Code's state: transcripts, history, plugins (default ./claude-data)
#   --mount SRC[:DST][:ro]
#                        another folder or file of yours in the container (repeatable; replaces the saved list). Without
#                        DST it goes to /work/<its name>, where JupyterLab shows it. ro: read-only
#   --no-mounts          drop the saved list of --mount
#   --claude-config DIR  the Claude Code configuration whose settings.json the agent takes over: the model server, its
#                        token, the theme. That one file is mounted, read-only (default ~/.claude-basalt)
#   --listen ADDR:PORT   where JupyterLab listens (default 127.0.0.1:8888: this machine alone; 0.0.0.0:8888: the LAN as
#                        well, which takes --tls: browsers run cells only over https or on localhost)
#   --token-file FILE    the token that JupyterLab asks for, on FILE's first line. Default: one is made on the first
#                        install, in ~/.config/jupyter-ai-runner/token
#   --token              back to that default after --no-token or --token-file
#   --no-token           no token: JupyterLab, and with it a shell with the agent's credentials, is open to every user of
#                        this machine. Only with --listen 127.0.0.1:PORT
#   --tls, --no-tls      https with a self-signed certificate, or plain http (default)
#   --image REF          the image to run (default localhost/jupyter-ai-runner:latest). The unit names its ID, so a
#                        later rebuild changes nothing until install.sh runs again
#   --now                (re)start the service, and wait until it is up. A restart ends the running kernels
#
# Needs podman 5.3 with a systemd user session, and no root. ~/git/claude-statusline and ~/git/bash-git-prompt are
# mounted read-only where they exist: the status line and the worktrees plugin (image/entrypoint.sh).
set -euo pipefail

here=$(cd "$(dirname "$0")" && pwd)
die() { echo "install.sh: $*" >&2; exit 1; }
usage() { sed -n '2,/^set -euo/{/^set -euo/d;s/^# \{0,1\}//;p}' "$0"; }
name=jupyter-ai-runner
conf_dir=${XDG_CONFIG_HOME:-$HOME/.config}/$name
conf=$conf_dir/install.conf

# Defaults, then the last install's options, then this command line.
work_dir=$here/work
data_dir=$here/data
state_dir=$here/claude-data
claude_config=$HOME/.claude-basalt
listen=127.0.0.1:8888
token_file=$conf_dir/token
tls=0
mounts=()
if [ -f "$conf" ]; then
    while IFS='=' read -r k v; do
        case $k in
            work_dir) work_dir=$v ;; data_dir) data_dir=$v ;; state_dir) state_dir=$v ;;
            claude_config) claude_config=$v ;; listen) listen=$v ;; token_file) token_file=$v ;; tls) tls=$v ;;
            mount) mounts+=("$v") ;;
        esac
    done < "$conf"
fi
image_ref=localhost/$name:latest
cli_mounts=()
now=0
while [ $# -gt 0 ]; do
    case $1 in
        --work-dir|--data-dir|--state-dir|--mount|--claude-config|--listen|--token-file|--image)
            [ $# -ge 2 ] || die "$1 needs a value" ;;
    esac
    case $1 in
        --work-dir) work_dir=$2; shift 2 ;;
        --data-dir) data_dir=$2; shift 2 ;;
        --state-dir) state_dir=$2; shift 2 ;;
        --mount) cli_mounts+=("$2"); shift 2 ;;
        --no-mounts) mounts=(); shift ;;
        --claude-config) claude_config=$2; shift 2 ;;
        --listen) listen=$2; shift 2 ;;
        --token-file) token_file=$2; shift 2 ;;
        --token) token_file=$conf_dir/token; shift ;;
        --no-token) token_file=; shift ;;
        --tls) tls=1; shift ;;
        --no-tls) tls=0; shift ;;
        --image) image_ref=$2; shift 2 ;;
        --now) now=1; shift ;;
        -h|--help) usage; exit 0 ;;
        *) die "unknown option $1 (--help lists them)" ;;
    esac
done
[ ${#cli_mounts[@]} -eq 0 ] || mounts=("${cli_mounts[@]}")

# What the host has to have.
command -v podman > /dev/null || die "podman is not installed"
version=$(podman --version)
# 5.3: the first whose containers reach the host's own ports (host.containers.internal), where the model server may be
[[ $version =~ ([0-9]+)\.([0-9]+)\.[0-9]+ ]] && [ $((BASH_REMATCH[1] * 1000 + BASH_REMATCH[2])) -ge 5003 ] \
    || die "needs podman 5.3.0 or newer, not '$version'"
systemctl --user show-environment > /dev/null 2>&1 \
    || die "no systemd user session here (systemctl --user fails): log in as the user itself, not through su or sudo"

# Every value goes into a unit line. Paths: ":" would split a Volume=, "%" is a systemd specifier, "$" an expansion.
plain_path() { case $1 in *[%\$:[:space:]]*|"") die "$2 '$1': empty, or ':', '%', '\$' or whitespace in the path" ;; esac; }
own_folder() {                                      # own_folder VARIABLE WHAT: made where missing; writable; absolute
    local path=${!1}
    mkdir -p "$path" || die "cannot make the $2 folder $path"
    path=$(realpath -e "$path")
    [ -w "$path" ] || die "the $2 folder $path is not writable for $(id -un)"
    plain_path "$path" "$2 folder"
    printf -v "$1" %s "$path"
}
own_folder work_dir notebook
own_folder data_dir data
own_folder state_dir state

[[ $listen =~ ^([0-9]{1,3}(\.[0-9]{1,3}){3}):([0-9]{1,5})$ ]] \
    || die "--listen '$listen': expected ADDR:PORT, such as 0.0.0.0:8888 or 127.0.0.1:8888"
address=${BASH_REMATCH[1]} port=${BASH_REMATCH[3]}
[ -n "$token_file" ] || [[ $address == 127.* ]] || die "--no-token is for this machine alone: --listen 127.0.0.1:$port"

volumes=''
volume() { volumes+="Volume=$1:$2:$3"$'\n'; }       # volume SRC DST ro|rw
# A disk or a share of its own may not be there yet when systemd starts the service at boot, and its empty mount point
# would be mounted in its place. Quadlet's RequiresMountsFor= does not help: a user's systemd knows a mount only once
# it is there. So the service itself looks, and is tried again (Restart=on-failure) until it is.
home_mount=$(stat -c %m "$HOME")
waits=''
wait_for() {                                        # wait_for SRC
    local point line
    point=$(stat -c %m "$1")
    [ "$point" != / ] && [ "$point" != "$home_mount" ] || return 0
    plain_path "$point" "mount point"
    line="ExecStartPre=$(command -v mountpoint) -q $point"$'\n'
    [[ $waits == *"$line"* ]] || waits+=$line
}
wait_for "$work_dir"; wait_for "$data_dir"; wait_for "$state_dir"
saved_mounts=()
targets=' '
for m in "${mounts[@]}"; do
    mode=rw rest=$m
    case $m in *:ro) mode=ro rest=${m%:ro} ;; *:rw) rest=${m%:rw} ;; esac
    src=${rest%%:*} dst=''
    [ "$rest" = "$src" ] || dst=${rest#*:}
    src=$(realpath -e "${src/#\~\//$HOME/}") || die "--mount '$m': no such folder or file"
    [ -n "$dst" ] || dst=/work/$(basename "$src")
    plain_path "$src" "--mount"; plain_path "$dst" "--mount"
    [[ $dst == /* ]] || die "--mount '$m': the target $dst is not an absolute path"
    dst=$(realpath -ms "$dst")
    case $dst/ in
        /|/work/|/data/|/claude-state/|/home/jupyter/|/tmp/) die "--mount '$m': the container has its own $dst; take a folder below it" ;;
        /opt/*|/usr/*|/etc/*|/bin/*|/sbin/*|/lib/*|/lib64/*|/var/*|/proc/*|/sys/*|/dev/*|/run/*)
            die "--mount '$m': $dst belongs to the image" ;;
    esac
    [[ $targets != *" $dst "* ]] || die "--mount '$m': the container's $dst is taken"
    targets+="$dst "
    volume "$src" "$dst" "$mode"
    wait_for "$src"
    saved_mounts+=("$src:$dst:$mode")
done
# The one file of it that is used: the folder also holds the host's own transcripts and history.
if [ -f "$claude_config/settings.json" ]; then
    claude_config=$(realpath -e "$claude_config")
    settings=$(realpath -e "$claude_config/settings.json"); plain_path "$settings" "--claude-config"
    volume "$settings" /opt/host-claude-config/settings.json ro
else
    echo "install.sh: warning: no $claude_config/settings.json: the agent knows no model server (--claude-config DIR)" >&2
fi
for repo in claude-statusline bash-git-prompt; do
    [ ! -d "$HOME/git/$repo" ] || volume "$(realpath -e "$HOME/git/$repo")" "/opt/$repo" ro
done

# The token: kept as a file of the user's alone, and mounted; it is in no unit, no process list and no environment.
if [ -n "$token_file" ]; then
    if [ ! -e "$token_file" ] && [ "$token_file" = "$conf_dir/token" ]; then
        mkdir -p "$conf_dir"
        (umask 077 && od -An -N24 -tx1 /dev/urandom | tr -d ' \n' > "$token_file" && echo >> "$token_file")
        echo "install.sh: made a token for JupyterLab: $token_file"
    fi
    token_file=$(realpath -e "$token_file") || die "token file $token_file missing"
    plain_path "$token_file" "token file"
    sed -n 1p "$token_file" | grep -q '[^[:space:]]' || die "the first line of the token file $token_file is empty"
    volume "$token_file" /run/secrets/jupyter-token ro
    volumes+=$'Environment=JUPYTER_TOKEN_FILE=/run/secrets/jupyter-token\n'
fi

# The image: pinned by ID, so the unit keeps running this build whatever its tag points to later.
podman image exists "$image_ref" || die "image $image_ref missing: ./build.sh makes it"
image_id=$(podman image inspect "$image_ref" --format '{{.Id}}')

# Render into a temporary file beside the unit and move it into place only when complete.
dest=$HOME/.config/containers/systemd
mkdir -p "$dest"
tmp=$(mktemp "$dest/.$name.container.XXXXXX")
trap 'rm -f "$tmp"' EXIT
unit=$(< "$here/quadlet/$name.container.in")
tls_env=''; [ "$tls" = 0 ] || tls_env=JUPYTER_TLS=1
fill() { unit=${unit//"@$1@"/"$2"}; }
fill IMAGE_NOTE "$image_ref"; fill IMAGE "$image_id"; fill UID "$(id -u)"; fill GID "$(id -g)"
fill LISTEN "$address:$port"; fill TLS "$tls_env"
# The names under which the agent's settings may mean this machine (image/entrypoint.sh).
mapfile -t host_names < <(hostname -I 2> /dev/null | tr ' ' '\n' | grep -E '^[0-9.]+$')
host_names+=("$(uname -n)" "$(uname -n).local")
fill HOST_ADDRESSES "$(IFS=,; echo "${host_names[*]}")"
fill WORK_DIR "$work_dir"; fill DATA_DIR "$data_dir"; fill STATE_DIR "$state_dir"; fill VOLUMES "${volumes%$'\n'}"
fill WAITS "${waits%$'\n'}"
[[ ! $unit =~ @[A-Z_]+@ ]] || die "unfilled placeholder ${BASH_REMATCH[0]} in the unit"
printf '%s\n' "$unit" > "$tmp"
chmod 0644 "$tmp"
mv "$tmp" "$dest/$name.container"

# Save the options for the next run.
mkdir -p "$conf_dir"
{
    printf '%s=%s\n' work_dir "$work_dir" data_dir "$data_dir" state_dir "$state_dir" claude_config "$claude_config" \
        listen "$listen" token_file "$token_file" tls "$tls"
    [ ${#saved_mounts[@]} -eq 0 ] || printf 'mount=%s\n' "${saved_mounts[@]}"
} > "$conf"

systemctl --user daemon-reload
if [ "$(systemctl --user show "$name.service" -p LoadState --value)" != loaded ]; then
    echo "install.sh: podman's Quadlet generator made no $name.service out of $dest/$name.container. It says:" >&2
    /usr/lib/systemd/user-generators/podman-user-generator -dryrun -user 2>&1 > /dev/null | sed 's/^/  /' >&2 || true
    die "the service is not installed"
fi

scheme=http; [ "$tls" = 0 ] || scheme=https
host=$address; [ "$address" != 0.0.0.0 ] || host=localhost
echo "installed: $dest/$name.container"
echo "  image      $image_ref (ID ${image_id:0:12})"
echo "  notebooks  $work_dir"
echo "  state      $data_dir (JupyterLab), $state_dir (Claude Code)"
for m in "${saved_mounts[@]}"; do echo "  mount      $m"; done
echo "  JupyterLab $scheme://$host:$port${token_file:+, token in $token_file}"
if [[ $address != 127.* ]] && [ "$tls" = 0 ]; then
    echo "install.sh: warning: plain http on $listen: the token crosses the network unencrypted, and browsers on other" \
         "machines run no cells: --tls" >&2
fi
# A user's services run while the user is logged in, unless the user lingers: then systemd starts them at boot.
linger() { loginctl show-user "$(id -un)" -p Linger --value 2> /dev/null; }
if [ "$(linger)" != yes ]; then
    loginctl --no-ask-password enable-linger > /dev/null 2>&1 || true
    [ "$(linger)" = yes ] || echo "install.sh: warning: the service starts at login, not at boot. As root: loginctl enable-linger $(id -un)" >&2
fi

if [ "$now" = 1 ]; then
    systemctl --user restart "$name.service" || die "the service did not start: journalctl --user -u $name -e"
    echo "started. Log: journalctl --user -u $name -f"
elif systemctl --user -q is-active "$name.service"; then
    echo "the running service keeps its old settings until: ./install.sh --now"
else
    echo "start: systemctl --user start $name"
fi
[ -z "$token_file" ] || echo "log in once per browser: $scheme://$host:$port/lab?token=\$(cat $token_file)"

#!/bin/bash
# install.sh: write the Quadlet unit of jupyter-ai-runner into ~/.config/containers/systemd and reload systemd (user
# instance). systemd then brings the container up, at boot too, with the folders below mounted into it.
#
# Options not given are taken from the last install (saved in ~/.config/jupyter-ai-runner/install.conf), else from the
# defaults below, so a plain `./install.sh --now` after a rebuild keeps them.
#
#   --work-dir DIR       the notebooks: JupyterLab's root folder, /work (default work/ below the folder named at the end)
#   --data-dir DIR       JupyterLab's settings, workspaces and databases (default data/)
#   --home-dir DIR       the container's HOME: the agents' logins, sessions and settings, and the agents that
#                        install-agent installs (default home/)
#   --mount SRC[:DST][:ro]
#                        another folder or file of yours in the container (repeatable; added to those of the last
#                        install). Without DST it goes to /work/<its name>, where JupyterLab shows it. ro: read-only
#   --no-mounts          forget those of the last install
#   --agent NAME         the agent that JupyterLab's chat panel asks unless you choose another there: opencode (default),
#                        pi, or copilot, once install-agent has installed it. Every agent has its icon in the Launcher
#   --model-server URL   a server of your own for OpenCode, Pi and Codex, with an OpenAI-compatible API (Codex needs
#                        /v1/responses in it), without /v1: http://192.0.2.1:8080. The agents ask it which model it serves. Default: the Basalt that
#                        basalt-podman has installed on this machine, if there is one
#   --model-key-file F   the server's API key is F's first line
#   --no-model-server    none: log in to a provider in the agent itself
#   --claude-config DIR  for Claude Code, if you install it: a configuration folder whose settings.json it takes over, such
#                        as the model server and its token. That one file is mounted, read-only (default ~/.claude-basalt)
#   --listen ADDR:PORT   where JupyterLab listens (default 127.0.0.1:8888: this machine alone; 0.0.0.0:8888: the LAN as
#                        well, which takes --tls: browsers run cells only over https or on localhost)
#   --token-file FILE    the token that JupyterLab asks for, on FILE's first line. Default: one is made on the first
#                        install, in ~/.config/jupyter-ai-runner/token
#   --token              back to that default after --no-token or --token-file
#   --no-token           no token: JupyterLab, and with it a shell with the agent's credentials, is open to every user of
#                        this machine. Only with --listen 127.0.0.1:PORT
#   --tls, --no-tls      https with a self-signed certificate, or plain http (default)
#   --image REF          the image to run (default: localhost/jupyter-ai-runner:latest, or the release's). The unit names
#                        its ID, so a later rebuild changes nothing until install.sh runs again. It is not saved
#   --now                (re)start the service, and wait until it is up. A restart ends the running kernels
#   --check              check that this host can run the service, and install nothing
#
# The three folders are made where they are missing. Their default place is this checkout, and for a release (get.sh)
# ~/jupyter-ai-runner. On a host with SELinux podman labels them, and what --mount names, for containers.
#
# Needs podman 5.3 with a systemd user session, and no root. ~/git/claude-statusline and ~/git/bash-git-prompt are
# mounted read-only where they exist: a status line and a plugin for Claude Code (image/agents.sh).
set -euo pipefail

here=$(cd "$(dirname "$0")" && pwd)
die() { echo "install.sh: $*" >&2; exit 1; }
usage() { sed -n '2,/^set -euo/{/^set -euo/d;s/^# \{0,1\}//;p}' "$0"; }
name=jupyter-ai-runner
# In a release's install.sh these three are the release's own: .github/scripts/release-assets.sh writes them.
docs=https://github.com/devitops-com/jupyter-podman/blob/main
default_image=localhost/jupyter-ai-runner:latest
folders=$here
conf_dir=${XDG_CONFIG_HOME:-$HOME/.config}/$name
conf=$conf_dir/install.conf

# Defaults, then the last install's options, then this command line.
work_dir=$folders/work
data_dir=$folders/data
home_dir=$folders/home
agent=opencode
model_server=auto
model_key_file=
claude_config=$HOME/.claude-basalt
listen=127.0.0.1:8888
token_file=$conf_dir/token
tls=0
mounts=()
disks=()
if [ -f "$conf" ]; then
    while read -r line; do                          # split at the first "=": a path can end in one
        k=${line%%=*} v=${line#*=}
        case $k in
            work_dir) work_dir=$v ;; data_dir) data_dir=$v ;; home_dir) home_dir=$v ;;
            claude_config) claude_config=$v ;; listen) listen=$v ;; token_file) token_file=$v ;; tls) tls=$v ;;
            agent) agent=$v ;; model_server) model_server=$v ;; model_key_file) model_key_file=$v ;;
            mount) mounts+=("$v") ;; disk) disks+=("$v") ;;
        esac
    done < "$conf"
fi
image_ref=$default_image
cli_mounts=()
cli_model_key='' cli_claude_config='' cli_agent=''
now=0
check=''
while [ $# -gt 0 ]; do
    case $1 in
        --work-dir|--data-dir|--home-dir|--mount|--agent|--model-server|--model-key-file|--claude-config|--listen|--token-file|--image)
            [ $# -ge 2 ] || die "$1 needs a value" ;;
    esac
    case $1 in
        --work-dir) work_dir=$2; shift 2 ;;
        --data-dir) data_dir=$2; shift 2 ;;
        --home-dir) home_dir=$2; shift 2 ;;
        --mount) cli_mounts+=("$2"); shift 2 ;;
        --no-mounts) mounts=(); shift ;;
        --agent) agent=$2 cli_agent=$2; shift 2 ;;
        --model-server) model_server=$2; model_key_file=; shift 2 ;;
        --model-key-file) cli_model_key=$2; shift 2 ;;
        --no-model-server) model_server=none; model_key_file=; shift ;;
        --claude-config) cli_claude_config=$2; shift 2 ;;
        --listen) listen=$2; shift 2 ;;
        --token-file) token_file=$2; shift 2 ;;
        --token) token_file=$conf_dir/token; shift ;;
        --no-token) token_file=; shift ;;
        --tls) tls=1; shift ;;
        --no-tls) tls=0; shift ;;
        --image) image_ref=$2; shift 2 ;;
        --now) now=1; shift ;;
        --check) check=1; shift ;;
        -h|--help) usage; exit 0 ;;
        *) die "unknown option $1 (--help lists them)" ;;
    esac
done
# These two are saved as absolute paths, so they are looked at here.
if [ -n "$cli_model_key" ]; then model_key_file=$(realpath -e "$cli_model_key") || die "--model-key-file: no such file"; fi
if [ -n "$cli_claude_config" ]; then
    [ -f "$cli_claude_config/settings.json" ] || die "--claude-config: there is no $cli_claude_config/settings.json"
    claude_config=$(realpath -e "$cli_claude_config")
fi

# What the host has to have.
command -v podman > /dev/null || die "podman is not installed ($docs/README.md#requirements)"
version=$(podman --version)
# 5.3: the first whose containers reach the host's own ports (host.containers.internal), where the model server may be
[[ $version =~ ([0-9]+)\.([0-9]+)\.[0-9]+ ]] && [ $((BASH_REMATCH[1] * 1000 + BASH_REMATCH[2])) -ge 5003 ] \
    || die "needs podman 5.3.0 or newer, not '$version'"
systemctl --user show-environment > /dev/null 2>&1 \
    || die "no systemd user session here (systemctl --user fails): log in as the user itself, not through su or sudo"
# systemd runs the first generator of a name that it finds, in this order.
quadlet=''
for folder in /etc/systemd/user-generators /usr/local/lib/systemd/user-generators /usr/lib/systemd/user-generators; do
    [ -n "$quadlet" ] || [ ! -x "$folder/podman-user-generator" ] || quadlet=$folder/podman-user-generator
done
[ -n "$quadlet" ] || die "podman's Quadlet generator (podman-user-generator) is in none of systemd's generator folders"
# UserNS=keep-id maps the user's subordinate IDs (/etc/subuid, /etc/subgid) into the container.
ranges=$(podman unshare cat /proc/self/uid_map) || die "rootless podman cannot make a user namespace here (podman unshare fails)"
[ "$(wc -l <<< "$ranges")" -gt 1 ] \
    || die "rootless podman has no subordinate user IDs for $(id -un). As root: usermod --add-subuids 100000-165535 --add-subgids 100000-165535 $(id -un)"
selinux=''; [ ! -e /sys/fs/selinux/enforce ] || selinux=1
if [ -n "$check" ]; then
    echo "install.sh: this host can run the service: $version${selinux:+, SELinux}"
    exit 0
fi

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
# A folder of the last install on a disk or share that is not there now: it would be made anew, empty, under the mount
# point, and used from then on.
for disk in "${disks[@]}"; do
    mountpoint -q "$disk" && continue
    for m in "$work_dir" "$data_dir" "$home_dir" "${mounts[@]%%:*}"; do
        case $m/ in "$disk"/*) die "$disk is not mounted, and $m is on it: mount it first, or name another folder" ;; esac
    done
done
own_folder work_dir notebook
own_folder data_dir data
own_folder home_dir home

[[ $listen =~ ^([0-9]{1,3}(\.[0-9]{1,3}){3}):([0-9]{1,5})$ ]] \
    || die "--listen '$listen': expected ADDR:PORT, such as 0.0.0.0:8888 or 127.0.0.1:8888"
address=${BASH_REMATCH[1]} port=${BASH_REMATCH[3]}
[ -n "$token_file" ] || [[ $address == 127.* ]] || die "--no-token is for this machine alone: --listen 127.0.0.1:$port"

# On a host with SELinux a container reads and writes only what is labelled for containers. podman labels a mount's
# source itself when the mount asks for it (the z option), which takes one that is the user's own. Another one (somebody
# else's folder) has to carry the label already. Network file systems have no labels: there SELinux has a switch.
label_option() {                                    # label_option PATH: ",z" or nothing
    local switch=''
    [ -n "$selinux" ] || return 0
    case $(stat -f -c %T "$1") in
        nfs*) switch=virt_use_nfs ;; cifs|smb*) switch=virt_use_samba ;; fuse*) switch=virt_use_fusefs ;;
    esac
    if [ -n "$switch" ]; then
        [[ $(getsebool "$switch" 2> /dev/null) == *"--> on" ]] \
            || die "SELinux: containers may not use the network file system that $1 is on. As root, once: setsebool -P $switch on"
        return 0
    fi
    if [ -O "$1" ] && { [ -f "$1" ] || [ -w "$1" ]; }; then
        # A folder is labelled with all that is in it.
        case $(realpath -e "$HOME")/ in "${1%/}"/*) die "SELinux: $1 is your home folder, or holds it, and would be labelled for containers with all that is in it" ;; esac
        printf ',z'
        return 0
    fi
    case $(stat -c %C "$1" 2> /dev/null) in
        *:container_file_t:*|*:container_ro_file_t:*) ;;
        *) die "SELinux: $1 is not labelled for containers, and is not yours to label. As root: chcon -R -t container_file_t $1" ;;
    esac
}
volumes=''
volume() {                                          # volume SRC DST ro|rw
    local label
    label=$(label_option "$1")
    volumes+="Volume=$1:$2:$3$label"$'\n'
}
# A disk or a share of its own may not be there yet when systemd starts the service at boot, and its empty mount point
# would be mounted in its place. Quadlet's RequiresMountsFor= does not help: a user's systemd knows a mount only once
# it is there. So the service itself looks, and is tried again (Restart=on-failure) until it is.
home_mount=$(stat -c %m "$HOME")
waits='' disks=()
wait_for() {                                        # wait_for SRC
    local point line
    point=$(stat -c %m "$1")
    [ "$point" != / ] && [ "$point" != "$home_mount" ] || return 0
    mountpoint -q "$point" || return 0              # a subvolume of btrfs: another device for stat, but never mounted
    plain_path "$point" "mount point"
    line="ExecStartPre=$(command -v mountpoint) -q $point"$'\n'
    [[ $waits == *"$line"* ]] || { waits+=$line; disks+=("$point"); }
}
for folder in "$work_dir:/work" "$data_dir:/data" "$home_dir:/home/jupyter"; do
    volume "${folder%:*}" "${folder##*:}" rw
    wait_for "${folder%:*}"
done
saved_mounts=()
targets=' '
new=${#cli_mounts[@]}
for m in "${cli_mounts[@]}" "${mounts[@]}"; do      # this command line's first: one of the last install gives way to them
    new=$((new - 1))
    mode=rw rest=$m
    case $m in *:ro) mode=ro rest=${m%:ro} ;; *:rw) rest=${m%:rw} ;; esac
    src=${rest%%:*} dst=''
    [ "$rest" = "$src" ] || dst=${rest#*:}
    src=$(realpath -e "${src/#\~\//$HOME/}") || die "--mount '$m': no such folder or file$([ "$new" -ge 0 ] || echo " (from the last install; --no-mounts forgets those)")"
    [ -n "$dst" ] || dst=/work/$(basename "$src")
    plain_path "$src" "--mount"; plain_path "$dst" "--mount"
    [[ $dst == /* ]] || die "--mount '$m': the target $dst is not an absolute path"
    dst=$(realpath -ms "$dst")
    case $dst/ in
        /|/work/|/data/|/home/|/home/jupyter/|/venv/|/tmp/) die "--mount '$m': the container has its own $dst; take a folder below it" ;;
        /opt/*|/usr/*|/etc/*|/bin/*|/sbin/*|/lib/*|/lib64/*|/var/*|/proc/*|/sys/*|/dev/*|/run/*)
            die "--mount '$m': $dst belongs to the image" ;;
    esac
    if [[ $targets == *" $dst "* ]]; then
        [ "$new" -lt 0 ] || die "--mount '$m': the container's $dst is taken"
        continue
    fi
    targets+="$dst "
    volume "$src" "$dst" "$mode"
    wait_for "$src"
    saved_mounts+=("$src:$dst:$mode")
done
# The model server. The container has a network of its own, where this machine is host.docker.internal: podman knows it by
# that name too, and a Basalt without a key answers to that one. This machine's name and main address lead back into the
# container there; its other addresses do not, and stay as they are.
main_address=$(ip -4 route get 192.0.2.1 2> /dev/null | sed -n 's/.* src \([0-9.]*\).*/\1/p' | sed -n 1p || true)     # no route: none
[ -n "$main_address" ] || main_address=$(hostname -I 2> /dev/null | cut -d' ' -f1 || true)
full_name=$(hostname -f 2> /dev/null || true)
host_names=("$(uname -n)" "$(uname -n).local" ${full_name:+"$full_name"} ${main_address:+"$main_address"})
inside=host.docker.internal
this_machine() {                                    # this_machine NAME: does it lead to this machine only from outside?
    local h
    case ${1,,} in localhost|127.*|0.0.0.0|"[::1]"|"[::]") return 0 ;; esac
    for h in "${host_names[@]}"; do [ "${h,,}" != "${1,,}" ] || return 0; done
    [[ $1 =~ [A-Za-z] ]] || return 1                # another name of it, by what it resolves to
    for h in $(getent ahosts "$1" 2> /dev/null | cut -d' ' -f1 | sort -u); do
        case $h in 127.*|::1|"${main_address:-none}") return 0 ;; esac
    done
    return 1
}
loopback_only() {                                   # loopback_only PORT: something listens there, and only on the loopback
    local listeners
    listeners=$(ss -ltnH "sport = :$1" 2> /dev/null | awk '{print $4}')
    [ -n "$listeners" ] && ! grep -qvE '^(127\.|\[::1\])' <<< "$listeners"
}
server_url='' server_key=$model_key_file
case $model_server in
    none) ;;
    auto)                                           # what basalt-podman's install.sh saved
        basalt=${XDG_CONFIG_HOME:-$HOME/.config}/basalt-podman/install.conf
        published=''; [ ! -f "$basalt" ] || published=$(sed -n 's/^publish=//p' "$basalt")
        if [[ $published =~ ^([0-9.]+|\[[0-9A-Fa-f:]+\]):([0-9]{1,5})$ ]]; then
            host=${BASH_REMATCH[1]} server_port=${BASH_REMATCH[2]}
            [ -n "$server_key" ] || server_key=$(sed -n 's/^api_key_file=//p' "$basalt")
            if [[ $host == 127.* || $host == "[::1]" ]]; then
                echo "install.sh: warning: Basalt listens on $published, where the container does not reach it: no model server for" \
                     "the agents (install Basalt with --publish 0.0.0.0:$server_port, or name one with --model-server)" >&2
            elif [ -n "$server_key" ] && [ ! -r "$server_key" ]; then
                echo "install.sh: warning: Basalt's settings ($basalt) name a key file that is not there, $server_key: no model" \
                     "server for the agents (--model-server names one)" >&2
            else
                ! this_machine "$host" || host=$inside
                server_url=http://$host:$server_port
            fi
        fi ;;
    *)
        [[ $model_server =~ ^(https?://)([A-Za-z0-9.-]+|\[[0-9A-Fa-f:]+\])((:([0-9]{1,5}))?(/[A-Za-z0-9._/-]*)?)$ ]] \
            || die "--model-server '$model_server': expected a URL such as http://192.0.2.1:8080"
        scheme=${BASH_REMATCH[1]} host=${BASH_REMATCH[2]} rest=${BASH_REMATCH[3]} server_port=${BASH_REMATCH[5]}
        if this_machine "$host"; then
            host=$inside
            if [ -n "$server_port" ] && loopback_only "$server_port"; then
                echo "install.sh: warning: the model server at $model_server listens on this machine's loopback only, where the" \
                     "container does not reach it: have it listen on 0.0.0.0" >&2
            fi
        fi
        server_url=$scheme$host$rest
        server_url=${server_url%/}; server_url=${server_url%/v1} ;;
esac
if [ -n "$server_url" ] && [ -n "$server_key" ]; then
    [ -r "$server_key" ] || die "the key file of the model server is missing: $server_key"
    server_key=$(realpath -e "$server_key")
    plain_path "$server_key" "--model-key-file"
    volume "$server_key" /run/secrets/model-key ro
elif [ -n "$cli_model_key" ]; then
    die "--model-key-file is of no use without a model server: --model-server URL"
fi
case $agent in
    opencode|pi|copilot) ;;
    # Up to v0.1.1 it named the agent that a terminal starts.
    claude|codex|none)
        [ -z "$cli_agent" ] || echo "install.sh: --agent $agent: the chat panel has no such agent, so OpenCode answers there." \
                                    "In the Launcher every agent has its icon" >&2
        agent=opencode ;;
    *)  [ -z "$cli_agent" ] || die "--agent '$agent': opencode, pi or copilot"
        agent=opencode ;;                           # it could be the name of any program
esac

# The one file of it that is used: the folder also holds the host's own transcripts and history.
if [ -f "$claude_config/settings.json" ]; then
    claude_config=$(realpath -e "$claude_config")
    settings=$(realpath -e "$claude_config/settings.json"); plain_path "$settings" "--claude-config"
    volume "$settings" /opt/host-claude-config/settings.json ro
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
podman image exists "$image_ref" || die "image $image_ref missing: podman pull it, or build it with ./build.sh in a checkout"
image_id=$(podman image inspect "$image_ref" --format '{{.Id}}')

# Claude Code's state as the images before this one had it, in the checkout. Copied, and given its name only when it is
# complete: the old folder stays as it is, and a run that fails is made good by the next.
old=$here/claude-data
if [ -d "$old/claude-home" ] && [ ! -e "$home_dir/.claude" ]; then
    rm -rf "$home_dir/.claude.copying"
    cp -a "$old/claude-home" "$home_dir/.claude.copying"
    if [ -f "$old/claude.json" ] && [ ! -e "$home_dir/.claude.json" ]; then cp -a "$old/claude.json" "$home_dir/.claude.json"; fi
    mv "$home_dir/.claude.copying" "$home_dir/.claude"
    echo "install.sh: copied Claude Code's state from $old to $home_dir; the old folder is not used any more"
fi

# Render into a temporary file beside the unit and move it into place only when complete.
# Quadlet looks where systemd's user instance has its configuration, which need not be this shell's.
config_home=$(systemctl --user show-environment | sed -n 's/^XDG_CONFIG_HOME=//p')
dest=${config_home:-$HOME/.config}/containers/systemd
mkdir -p "$dest"
tmp=$(mktemp "$dest/.$name.container.XXXXXX")
trap 'rm -f "$tmp"' EXIT
unit=$(< "$here/quadlet/$name.container.in")
tls_env=''; [ "$tls" = 0 ] || tls_env=JUPYTER_TLS=1
fill() { unit=${unit//"@$1@"/"$2"}; }
fill IMAGE_NOTE "$image_ref"; fill IMAGE "$image_id"; fill UID "$(id -u)"; fill GID "$(id -g)"
fill LISTEN "$address:$port"; fill TLS "$tls_env"
fill AGENT "$agent"; fill MODEL_SERVER "${server_url:+MODEL_SERVER_URL=$server_url}"
# The names under which Claude Code's settings may mean this machine (image/agents.sh).
fill HOST_ADDRESSES "$(IFS=,; echo "${host_names[*]}")"
fill VOLUMES "${volumes%$'\n'}"
fill WAITS "${waits%$'\n'}"
[[ ! $unit =~ @[A-Z_]+@ ]] || die "unfilled placeholder ${BASH_REMATCH[0]} in the unit"
printf '%s\n' "$unit" > "$tmp"
chmod 0644 "$tmp"
mv "$tmp" "$dest/$name.container"

# Save the options for the next run.
mkdir -p "$conf_dir"
{
    printf '%s=%s\n' work_dir "$work_dir" data_dir "$data_dir" home_dir "$home_dir" claude_config "$claude_config" \
        agent "$agent" model_server "$model_server" model_key_file "$model_key_file" listen "$listen" token_file "$token_file" tls "$tls"
    [ ${#saved_mounts[@]} -eq 0 ] || printf 'mount=%s\n' "${saved_mounts[@]}"
    [ ${#disks[@]} -eq 0 ] || printf 'disk=%s\n' "${disks[@]}"
} > "$conf"

systemctl --user daemon-reload
if [ "$(systemctl --user show "$name.service" -p LoadState --value)" != loaded ]; then
    echo "install.sh: podman's Quadlet generator made no $name.service out of $dest/$name.container. It says:" >&2
    "$quadlet" -dryrun -user 2>&1 > /dev/null | sed 's/^/  /' >&2 || true
    die "the service is not installed"
fi

scheme=http; [ "$tls" = 0 ] || scheme=https
host=$address; [ "$address" != 0.0.0.0 ] || host=localhost
echo "installed: $dest/$name.container"
echo "  image      $image_ref (ID ${image_id:0:12})"
echo "  notebooks  $work_dir"
echo "  state      $data_dir (JupyterLab), $home_dir (the agents: the container's HOME)"
echo "  agent      $agent in the chat panel; the agents of the image with ${server_url:-no model server of your own: log in to a provider in the agent}"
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
if [ -n "$token_file" ]; then
    # The address with the token in it, for the user's own eyes: not into a log.
    if [ -t 1 ]; then token=$(sed -n '1s/[[:space:]]*$//p' "$token_file"); else token="\$(cat $token_file)"; fi
    echo "log in once per browser: $scheme://$host:$port/lab?token=$token"
fi

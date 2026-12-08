#!/usr/bin/env bash
# setup-host.sh: the only part of flk that needs root. Run by someone with
# sudo, for the user who will use flk (who may have no sudo at all).
#
#   sudo ./setup-host.sh --user NAME      set the host up for NAME: it shows what it will
#                                         change, asks before each part, then does it
#   ./setup-host.sh --plan [--user NAME]  only show what it would change (no root needed)
#   sudo ./setup-host.sh --down           remove taps, bridge, NAT table
#   sudo ./setup-host.sh --uninstall      remove everything this script made
#
#   --user NAME        who flk is for (default: whoever ran sudo)
#   --yes              don't ask (also how it behaves without a terminal)
#   --with go,sshfs    also install these optional packages (asked at a terminal otherwise)
#   --packages-only    install the missing packages and stop
#   --no-service       leave out the systemd units: a reboot then leaves the network down
#   --install-service  the units too: the default now, kept for older instructions
#
# Run again after updating flk, or to change a setting; it is safe with
# machines running.
#
# Env: FLK_BRIDGE (flkbr0)  FLK_SUBNET (172.30.0)  FLK_TAPS (16)  FLK_UPLINK (auto)
#      FLK_MIN_PORT (1024): lowest host port flk may forward
#      FLK_USER: as --user
#
# The networking itself is libexec/flk-net. This script installs a root-owned
# copy of it (/usr/local/libexec/flk-net, the settings above written in) and
# runs that; flk-net.service runs the same copy at boot. After this script,
# root runs nothing from this checkout: it belongs to the flk user, who may
# have no sudo.
# If Docker, ufw or firewalld is active, it also allows forwarding on the
# bridge there (their FORWARD drop rules would otherwise blackhole the VMs).
#
# Port forwarding ([[services.ports]] in flk.toml): host address:port -> machine.
# The rules here look up an nft map that flk refills as machines start and
# stop, through one root-owned helper (/usr/local/libexec/flk-ports) the user
# may run via sudo without a password. It only accepts tcp/udp ports to IPs
# inside the flk subnet, refuses host ports below FLK_MIN_PORT, and refuses
# ports a host process is listening on (e.g. sshd), so a flk.toml can't
# hijack the host's own services.
set -euo pipefail
export PATH="$PATH:/usr/sbin:/sbin" # ip, nft, usermod: not on every user's PATH (--plan)

self=$(readlink -f "$0")
src=$(dirname "$self")
usage() { sed -n '2,23p' "$self" | sed 's/^# \{0,1\}//'; }
die() { echo "setup-host.sh: $*" >&2; exit 1; }

mode=setup service="" plan_only=0 yes=0 opt_user="" with="" packages_only=0
while (($#)); do
  case $1 in
    --user)            [[ -n ${2:-} ]] || die "--user needs a name"; opt_user=$2; shift ;;
    --user=*)          opt_user=${1#*=} ;;
    --plan)            plan_only=1 ;;
    --yes|-y)          yes=1 ;;
    --with)            [[ -n ${2:-} ]] || die "--with needs a list: go,sshfs"; with+=" ${2//,/ } "; shift ;;
    --with=*)          with+=" ${1#*=} "; with=${with//,/ } ;;
    --packages-only)   packages_only=1 ;;
    --install-service) service=1 ;; # the setup first, then the units: one command installs and upgrades
    --no-service)      service=0 ;;
    --down)            mode=down ;;
    --uninstall)       mode=uninstall ;;
    -h|--help)         usage; exit 0 ;;
    *)                 usage >&2; exit 1 ;;
  esac
  shift
done
# flk-net.service of an install from before /usr/local/libexec/flk-net ran
# this script at boot, for the network only: that still has to work.
if [[ -z $service ]]; then [[ -n ${INVOCATION_ID:-} ]] && service=0 || service=1; fi
[[ -t 0 && -t 1 ]] || yes=1

# Who it is for. Only --plan may guess "me"; as root, never a guess beyond
# who ran sudo, and that name is the first thing printed.
if ((plan_only)) && [[ $EUID -ne 0 ]]; then
  user=${opt_user:-${FLK_USER:-$(id -un)}}
else
  [[ $EUID -eq 0 ]] || die "this needs root: sudo $self${opt_user:+ --user $opt_user}   (to see what it would do first: $self --plan)"
  user=${opt_user:-${FLK_USER:-${SUDO_USER:-}}}
fi
if [[ $mode == setup ]]; then
  [[ -n $user ]] || die "say who flk is for: sudo $self --user NAME"
  getent passwd "$user" >/dev/null || die "there is no user '$user' on this host"
  [[ $(id -u "$user") -ne 0 ]] || die "flk is set up for an ordinary user, not for root: sudo $self --user NAME"
else
  user=${user:-root} # --down and --uninstall remove things whoever they were for
fi

bridge=${FLK_BRIDGE:-flkbr0}
subnet=${FLK_SUBNET:-172.30.0}
taps=${FLK_TAPS:-16}
min_port=${FLK_MIN_PORT:-1024}
[[ $min_port =~ ^[0-9]{1,5}$ ]] && ((10#$min_port >= 1 && 10#$min_port <= 65535)) ||
  { echo "FLK_MIN_PORT must be a port number (1-65535)" >&2; exit 1; }
min_port=$((10#$min_port))
uplink=${FLK_UPLINK:-} # empty: flk-net finds it at each run
helper=/usr/local/libexec/flk-ports
net=/usr/local/libexec/flk-net
sudoers=/etc/sudoers.d/flk
record=/etc/flk/setup.json

# libexec/flk-net with the settings written in, on stdout.
render_net() {
  local v
  for v in "$user" "$bridge" "$subnet" "$taps" "$uplink" "$src"; do
    [[ $v != *[\|\&\\]* ]] || { echo "a setting holds a character it can't: $v" >&2; return 1; }
  done
  sed -e "s|@FLK_USER@|$user|" -e "s|@FLK_BRIDGE@|$bridge|" -e "s|@FLK_SUBNET@|$subnet|" -e "s|@FLK_TAPS@|$taps|" \
      -e "s|@FLK_UPLINK@|$uplink|" -e "s|@FLK_BIN@|$src/bin/flk|" "$src/libexec/flk-net"
}

# Root-owned copy of it: what sets the network up now and at every boot.
# Written to $1 (default: its installed place).
install_net() {
  local to=${1:-$net}
  mkdir -p "$(dirname "$to")"
  render_net > "$to.new" || exit 1
  chown root:root "$to.new"
  chmod 0755 "$to.new"
  mv "$to.new" "$to"
}

# The installed copy removes what it made. On a host set up before there
# was one, a copy made for the occasion.
down() {
  if [[ -x $net ]]; then "$net" down; return; fi
  local tmp; tmp=$(mktemp)
  install_net "$tmp"
  "$tmp" down
  rm -f "$tmp"
}

render_ports() { sed -e "s/@FLK_SUBNET@/$subnet/" -e "s/@FLK_MIN_PORT@/$min_port/" "$src/libexec/flk-ports"; }
sudoers_line() { echo "$user ALL=(root) NOPASSWD: $helper"; }

# Root-owned copy of libexec/flk-ports: sudoers must never point at the repo,
# which the user can edit.
install_port_helper() {
  mkdir -p "$(dirname "$helper")"
  render_ports > "$helper.new"
  chown root:root "$helper.new"
  chmod 0755 "$helper.new"
  mv "$helper.new" "$helper"
  local tmp; tmp=$(mktemp)
  sudoers_line > "$tmp"
  visudo -cqf "$tmp" >/dev/null || { rm -f "$tmp"; echo "generated sudoers rule failed validation" >&2; exit 1; }
  install -o root -g root -m 0440 "$tmp" "$sudoers"
  rm -f "$tmp"
}

uninstall() {
  local unit
  if [[ -f /etc/systemd/system/flk-check.timer ]]; then
    systemctl disable --now flk-check.timer 2>/dev/null || true
    rm -f /etc/systemd/system/flk-check.timer /etc/systemd/system/flk-check.service
  fi
  for unit in flk-machines flk-tmux flk-net; do # machines first: they stop gracefully while the network is still up
    if [[ -f /etc/systemd/system/$unit.service ]]; then
      systemctl disable --now "$unit.service" 2>/dev/null || true
      rm -f "/etc/systemd/system/$unit.service"
    fi
  done
  systemctl daemon-reload 2>/dev/null || true
  down
  rm -f "$helper" "$sudoers" "$net" "$record"
  rmdir "$(dirname "$record")" 2>/dev/null || true
  echo "flk host setup removed (the kvm group membership stays)"
}

# ---------- what root checked, kept for the user ----------
# The flk user can't look at the firewalls or the sudo rule (no sudo), so
# root does, once everything is made, and leaves the answers in a file
# anyone may read: flk-sanity.sh and flk doctor use it where their own
# `sudo -n` can't see. Each prints "STATUS<TAB>DETAIL" (pass, fail, skip).
root_check_ufw() {
  command -v ufw >/dev/null 2>&1 || { printf 'skip\tufw is not installed\n'; return; }
  local status; status=$(ufw status 2>/dev/null) || status=""
  grep -q '^Status: active' <<<"$status" || { printf 'pass\tufw is installed but not active\n'; return; }
  if [[ $(sed -n 's/^DEFAULT_FORWARD_POLICY="\{0,1\}\([A-Z]*\).*/\1/p' /etc/default/ufw 2>/dev/null) == ACCEPT ]]; then
    printf 'pass\tufw forward policy is ACCEPT\n'
  elif [[ $(grep -E "on $bridge" <<<"$status" | grep -c 'ALLOW FWD') -ge 2 ]]; then
    printf 'pass\tufw allows forwarding on %s\n' "$bridge"
  else
    printf 'fail\tufw drops forwarded traffic and has no route rules for %s\n' "$bridge"
  fi
}
root_check_firewalld() {
  command -v firewall-cmd >/dev/null 2>&1 && firewall-cmd --state >/dev/null 2>&1 || { printf 'skip\tfirewalld is not running\n'; return; }
  local zone; zone=$(firewall-cmd --get-zone-of-interface="$bridge" 2>/dev/null) || zone=""
  if [[ $zone == trusted ]]; then printf 'pass\tfirewalld: %s is in the trusted zone\n' "$bridge"
  else printf 'fail\tfirewalld: %s is in zone %s, not trusted\n' "$bridge" "${zone:-none}"; fi
}
root_check_docker() {
  iptables -nL DOCKER-USER >/dev/null 2>&1 || { printf 'skip\tno DOCKER-USER chain (no Docker firewall here)\n'; return; }
  if iptables -C DOCKER-USER -i "$bridge" -j ACCEPT 2>/dev/null && iptables -C DOCKER-USER -o "$bridge" -j ACCEPT 2>/dev/null; then
    printf 'pass\tDOCKER-USER accepts %s traffic\n' "$bridge"
  else
    printf 'fail\tDOCKER-USER has no ACCEPT rules for %s\n' "$bridge"
  fi
}
root_check_sudoers() {
  if [[ -f $sudoers ]] && grep -qxF "$(sudoers_line)" "$sudoers" && visudo -cqf "$sudoers" >/dev/null 2>&1; then
    printf 'pass\t%s may run %s without a password\n' "$user" "$helper"
  else
    printf 'fail\t%s has no valid rule for %s\n' "$sudoers" "$user"
  fi
}

# Runs the checks, prints them, and writes the record: one check per line,
# so a shell can read it without a JSON parser. Returns 1 if any failed.
write_record() {
  local name st detail lines="" failed=0 version
  version=$(sed -n 's/^ *VERSION = "\(.*\)".*/\1/p' "$src/lib/flk/util.rb" | head -1)
  echo "Checked as root:"
  for name in ufw firewalld docker sudoers; do
    IFS=$'\t' read -r st detail < <("root_check_$name")
    detail=${detail//[\"\\]/}
    case $st in
      pass) echo "  ✔ $detail" ;;
      fail) echo "  ✘ $detail"; failed=1 ;;
      *)    echo "  - $detail" ;;
    esac
    lines+="    \"$name\": {\"status\": \"$st\", \"detail\": \"$detail\"},"$'\n'
  done
  mkdir -p "$(dirname "$record")"
  # (printf, not a here-document: no line of this function may be a lone "}")
  {
    printf '{\n  "schema": 1,\n  "user": "%s",\n  "at": "%s",\n  "flk_version": "%s",\n' "$user" "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$version"
    printf '  "settings": {"bridge": "%s", "subnet": "%s", "taps": %s, "min_port": %s, "service": %s},\n' \
      "$bridge" "$subnet" "$taps" "$min_port" "$( ((service)) && echo true || echo false )"
    printf '  "checks": {\n%s\n  }\n}\n' "${lines%,$'\n'}"
  } > "$record.new"
  chown root:root "$record.new" "$(dirname "$record")"
  chmod 0644 "$record.new"
  chmod 0755 "$(dirname "$record")"
  mv "$record.new" "$record"
  return $failed
}

install_service() {
  cat > /etc/systemd/system/flk-net.service <<EOF
[Unit]
Description=flk microVM bridge and tap pool
After=network-online.target docker.service ufw.service firewalld.service
Wants=network-online.target

[Service]
Type=oneshot
RemainAfterExit=yes
# The root-owned copy setup-host.sh installed, its settings written in.
# Never a file in the checkout: that is the flk user's to edit.
ExecStart=$net up
ExecStop=$net down

[Install]
WantedBy=multi-user.target
EOF

  local ruby_bin tmux_bin
  ruby_bin=$(sudo -u "$user" -H bash -lc 'command -v ruby' 2>/dev/null || command -v ruby)
  [[ -n $ruby_bin ]] || { echo "ruby not found for $user" >&2; exit 1; }
  tmux_bin=$(command -v tmux) || { echo "tmux not found" >&2; exit 1; }
  # Disks the machines need mounted: flk's state dir and every external
  # volume's dir (flk knows them). Start after those mounts, stop before them.
  # Plain /etc/fstab mounts are ordered that way already (local-fs.target);
  # this covers nofail and network mounts, so new volumes on such disks are
  # the only reason to re-run --install-service (flk doctor says when).
  local mount_dirs
  mount_dirs=$(sudo -u "$user" -H "$ruby_bin" "$src/bin/flk" context --all --json 2>/dev/null |
    "$ruby_bin" -rjson -e 'puts JSON.parse($stdin.read)["mount_dirs"].join(" ")' 2>/dev/null) ||
    mount_dirs=$(getent passwd "$user" | cut -d: -f6)
  local path_env
  path_env="PATH=$(dirname "$ruby_bin"):/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin"

  # flk's tmux server, as the user: every machine is a session in it, so
  # every firecracker lives in this unit, never in the login session of
  # whoever ran flk first (shutdown kills those before flk-machines can
  # stop anything). flk starts it through the port helper when it isn't
  # running (VM.ensure_server). Stopped on its own, it stops the machines
  # gracefully first; at shutdown flk-machines has done that already.
  # Restarted (needrestart after an apt upgrade: ../mud BUGS.flk.md #6), it
  # starts them again.
  cat > /etc/systemd/system/flk-tmux.service <<UNIT
[Unit]
Description=flk's tmux server: every flk machine runs in it
Wants=flk-net.service
After=flk-net.service remote-fs.target
RequiresMountsFor=$mount_dirs

[Service]
Type=forking
User=$user
Environment=$path_env
# tmux moves each pane into a tmux-spawn scope of the user's systemd when
# its server can reach that (these say where): machines must stay here.
UnsetEnvironment=XDG_RUNTIME_DIR DBUS_SESSION_BUS_ADDRESS
ExecStart=$tmux_bin -L flk start-server \; set-option -g exit-empty off
# Only when systemd stops a server it owns (MAINPID set). It also runs this
# when ExecStart found a server already running elsewhere (flk-machines
# started it, before this unit existed) or after the server died: stopping
# machines then would take down a working host at install time.
# (\$\$: the shell reads it from the environment; systemd would log a warning
# substituting it when unset.)
ExecStop=/bin/sh -c 'test -n "\$\${MAINPID}" || exit 0; exec $ruby_bin $src/bin/flk stop-all'
TimeoutStopSec=330
# After a restart, ExecStop's stop-all has stopped every machine (marked to
# start again): resume them. flk-machines.service is active only once it has
# resumed them itself, so at boot and at install time (it's still to come)
# this does nothing. '-': a machine that fails to resume mustn't fail this
# unit, which would run ExecStop and stop the rest.
ExecStartPost=-/bin/sh -c 'systemctl is-active --quiet flk-machines.service || exit 0; exec env FLK_BRIDGE=$bridge FLK_SUBNET=$subnet FLK_TAPS=$taps $ruby_bin $src/bin/flk resume'
TimeoutStartSec=20min

[Install]
WantedBy=multi-user.target
UNIT

  # Machines: `flk resume` once the network and the tmux server are up,
  # `flk stop-all` (graceful, remembering them) at shutdown, before the
  # tmux server stops. Runs as the user, with their ruby on PATH. Wants,
  # not Requires, flk-tmux: a tmux server that died mustn't take this unit
  # (and its stop-all at shutdown) down with it.
  cat > /etc/systemd/system/flk-machines.service <<UNIT
[Unit]
Description=flk machines: resume at boot, stop gracefully at shutdown
Requires=flk-net.service
Wants=flk-tmux.service
After=flk-net.service flk-tmux.service remote-fs.target
RequiresMountsFor=$mount_dirs

[Service]
Type=oneshot
RemainAfterExit=yes
User=$user
Environment=$path_env
Environment=FLK_BRIDGE=$bridge FLK_SUBNET=$subnet FLK_TAPS=$taps
# '-': a machine that fails to resume must not fail the unit (which would kill the others)
ExecStart=-$ruby_bin $src/bin/flk resume
ExecStop=$ruby_bin $src/bin/flk stop-all
TimeoutStartSec=20min
# kill_timeout is at most 300s, and stop-all stops machines in parallel
TimeoutStopSec=330

[Install]
WantedBy=multi-user.target
UNIT

  # Health while running: every minute, the [checks] that have an interval
  # and are due (flk help check). A oneshot, not a daemon: it reads every
  # app's machines each time, and does nothing when no check has an
  # interval. Checks only report (flk status, events); exit 2 means a check
  # is failing, which isn't the unit failing.
  cat > /etc/systemd/system/flk-check.service <<UNIT
[Unit]
Description=flk health checks that are due (flk check --all --due)
After=flk-machines.service

[Service]
Type=oneshot
User=$user
Environment=$path_env
Environment=FLK_BRIDGE=$bridge FLK_SUBNET=$subnet FLK_TAPS=$taps
ExecStart=$ruby_bin $src/bin/flk check --all --due --json
StandardOutput=null
SuccessExitStatus=2
TimeoutStartSec=5min
Nice=5
UNIT
  cat > /etc/systemd/system/flk-check.timer <<UNIT
[Unit]
Description=flk health checks, every minute

[Timer]
OnCalendar=minutely
AccuracySec=5s

[Install]
WantedBy=timers.target
UNIT
  systemctl daemon-reload
  systemctl enable --now flk-net.service
  systemctl enable --now flk-tmux.service
  systemctl enable --now flk-machines.service
  systemctl enable --now flk-check.timer
  echo "installed and started flk-net.service, flk-tmux.service, flk-machines.service and flk-check.timer"
}

# ---------- what is there now (these work without root, for --plan) ----------
UNITS="flk-net.service flk-tmux.service flk-machines.service flk-check.service flk-check.timer"
in_kvm()        { id -nG "$user" | tr ' ' '\n' | grep -qx kvm; }
bridge_there()  { ip -o -4 addr show dev "$bridge" 2>/dev/null | grep -q " ${subnet}\.1/24"; }
taps_there()    { local n=0 i; for ((i = 0; i < taps; i++)); do [[ -e /sys/class/net/flktap$i ]] && n=$((n + 1)); done; echo "$n"; }
forwarding_on() { [[ $(cat /proc/sys/net/ipv4/ip_forward 2>/dev/null) == 1 ]]; }
net_current()   { [[ -f $net ]] && [[ $(render_net 2>/dev/null) == "$(cat "$net")" ]]; }
ports_current() { [[ -f $helper ]] && [[ $(render_ports) == "$(cat "$helper")" ]]; }
units_there()   { local u n=0; for u in $UNITS; do [[ -f /etc/systemd/system/$u ]] && n=$((n + 1)); done; echo "$n"; }
ufw_enabled()   { [[ $(sed -n 's/^ENABLED=//p' /etc/ufw/ufw.conf 2>/dev/null) == yes ]]; }
# yes / no / unknown: the rule file is root's to read
sudoers_state() {
  if [[ $EUID -eq 0 ]]; then
    [[ -f $sudoers ]] && grep -qxF "$(sudoers_line)" "$sudoers" && echo yes || echo no
  elif [[ $user == "$(id -un)" ]] && command -v sudo >/dev/null; then
    sudo -n -l "$helper" >/dev/null 2>&1 && echo yes || echo no
  else
    echo unknown
  fi
}

# ---------- packages (share/packages.tsv: the one list) ----------
pkg_file=${FLK_PACKAGES_TSV:-$src/share/packages.tsv}
pkg_mgr=$( . /etc/os-release 2>/dev/null
  case " ${ID:-} ${ID_LIKE:-} " in
    *" debian "*|*" ubuntu "*) echo apt ;;
    *" arch "*)                echo pacman ;;
    *" fedora "*|*" rhel "*)   echo dnf ;;
  esac)

# Is the command there? ruby may be the user's own (rbenv, mise): their
# login shell is asked too.
has_cmd() {
  command -v "$1" >/dev/null 2>&1 && return 0
  [[ $1 == go && -x $(getent passwd "$user" | cut -d: -f6)/.local/go/bin/go ]] && return 0 # where flk looks too
  [[ $1 == ruby && $EUID -eq 0 ]] && su -l "$user" -s /bin/bash -c 'command -v ruby' >/dev/null 2>&1
}

# Rows of the list whose command is missing, for one kind of need:
# "command<TAB>package<TAB>what for" each.
missing_rows() { # NEED
  local cmd apt pacman dnf need what pkg
  while IFS=$'\t' read -r cmd apt pacman dnf need what; do
    [[ -n $cmd && $cmd != \#* && $need == "$1" ]] || continue
    has_cmd "$cmd" && continue
    case $pkg_mgr in pacman) pkg=$pacman ;; dnf) pkg=$dnf ;; *) pkg=$apt ;; esac
    printf '%s\t%s\t%s\n' "$cmd" "$pkg" "$what"
  done < "$pkg_file"
}
# What must be installed: the required ones, podman unless Docker builds
# the images, iptables next to Docker.
missing_required() {
  missing_rows required
  command -v docker >/dev/null 2>&1 || missing_rows engine
  ! command -v docker >/dev/null 2>&1 || missing_rows docker
}
pkg_names() { cut -f2 | awk '!seen[$0]++' | tr '\n' ' ' | sed 's/ $//'; }
# The commands that install them, one per line.
pkg_commands() { # PACKAGES...
  case $pkg_mgr in
    apt)    echo "apt-get update"; echo "apt-get install -y $*" ;;
    pacman) echo "pacman -Sy --needed --noconfirm $*" ;;
    dnf)    echo "dnf install -y $*" ;;
  esac
}
pkg_install() { # PACKAGES...
  local line
  while IFS= read -r line; do
    echo "+ $line"
    DEBIAN_FRONTEND=noninteractive $line || die "that failed; nothing else was changed. Fix it, then run this again."
  done < <(pkg_commands "$@")
}

# ---------- the plan ----------
# One line per change: what, and whether this run makes it. Then why, in
# words for an admin who has never seen flk. todo_N counts what group N
# still has to do.
todo_1=0 todo_2=0 todo_3=0 todo_4=0 todo_5=0
item() { # GROUP STATE TEXT   (STATE: do | update | ok | note)
  local mark
  case $2 in
    do)     mark="to do";         eval "todo_$1=\$((todo_$1 + 1))" ;;
    update) mark="to update";     eval "todo_$1=\$((todo_$1 + 1))" ;;
    ok)     mark="there already" ;;
    *)      printf '      %s\n' "$3"; return ;;
  esac
  printf '      %-58s %s\n' "$3" "$mark"
}
why() { printf '        %s\n' "$@"; }

plan() {
  local n
  cat <<EOF
flk host setup, for user: $user

  flk runs small virtual machines (Firecracker microVMs) for one user of
  this host. Day to day that user needs no root. This script is the one
  part that does: it makes the changes listed here and no others.

  It installs no package but those of part 1, opens no port to the
  outside, leaves sshd and existing firewall rules alone, and starts
  nothing that keeps running as root. Everything it makes is removed again by:
      sudo $self --uninstall

  When it is done it checks its own work and leaves the result in
  $record (readable by all; it holds no secret), because
  $user can't look at firewall rules without root.

EOF
  echo "  1. Packages"
  local rows names line
  rows=$(missing_required)
  if [[ -z $rows ]]; then
    item 1 ok "everything flk needs is installed"
  else
    names=$(pkg_names <<<"$rows")
    item 1 do "install: $names"
    if [[ -n $pkg_mgr ]]; then
      while IFS= read -r line; do printf '          %s\n' "$line"; done < <(pkg_commands "$names")
    else
      why "! This isn't a distribution whose package manager this script knows" "  (apt, pacman, dnf): install them your way, then run this again."
    fi
    while IFS=$'\t' read -r cmd pkg what; do why "$(printf '%-10s %s' "$cmd" "$what")"; done <<<"$rows"
  fi
  rows=$(missing_rows optional)
  if [[ -n $rows ]]; then
    while IFS=$'\t' read -r cmd pkg what; do
      if [[ " $with " == *" $cmd "* ]]; then item 1 do "install: $pkg (--with $cmd)"
      else item 1 note "optional, not installed unless you say so: $pkg"; fi
      why "$(printf '%-10s %s' "$cmd" "$what")"
    done <<<"$rows"
    why "Without them the rest of flk works; flk doctor says what is missing."
  fi
  echo

  echo "  2. KVM access"
  if ! getent group kvm >/dev/null; then item 2 note "no group \"kvm\" here: /dev/kvm's own permissions decide"
  elif in_kvm; then item 2 ok "$user is in the group \"kvm\""
  else item 2 do "add $user to the group \"kvm\""
  fi
  why "Virtual machines need /dev/kvm, which members of that group may open." \
      "It gives no other rights."
  [[ -e /dev/kvm ]] || why "! /dev/kvm is missing: enable VT-x/AMD-V in the firmware, or load" "  kvm_intel / kvm_amd. Setup stops here until it is there."
  echo

  echo "  3. Two root-owned scripts and one sudo rule"
  if net_current; then item 3 ok "$net"; elif [[ -f $net ]]; then item 3 update "$net"; else item 3 do "$net"; fi
  if ports_current; then item 3 ok "$helper"; elif [[ -f $helper ]]; then item 3 update "$helper"; else item 3 do "$helper"; fi
  case $(sudoers_state) in
    yes) item 3 ok "$sudoers" ;;
    no)  item 3 do "$sudoers" ;;
    *)   item 3 do "$sudoers (can't be read without root)" ;;
  esac
  printf '          %s\n' "$(sudoers_line)"
  why "flk-net makes the network of part 4, now and at each boot." \
      "flk-ports is the only thing $user may run as root, and without a" \
      "password. It does two things: forward a host port to one of their" \
      "machines (ports from $min_port up, never one a service of this host" \
      "listens on, only to addresses in ${subnet}.0/24), and start the" \
      "service that holds their machines (part 5)." \
      "Both are copies owned by root: $user can't change what root runs."
  echo

  echo "  4. A private network for the machines"
  if bridge_there; then item 4 ok "bridge $bridge, ${subnet}.1/24"; else item 4 do "bridge $bridge, ${subnet}.1/24"; fi
  n=$(taps_there)
  if ((n == taps)); then item 4 ok "$taps tap devices (flktap0 to flktap$((taps - 1))), owned by $user"
  else item 4 do "$taps tap devices (flktap0 to flktap$((taps - 1))), owned by $user"; fi
  if forwarding_on; then item 4 ok "net.ipv4.ip_forward = 1"; else item 4 do "net.ipv4.ip_forward = 1 (it is 0 now)"; fi
  if bridge_there; then item 4 note "nftables table \"ip flk\": loaded again as it is"
  else item 4 do "nftables table \"ip flk\""; fi
  if ufw_enabled; then item 4 note "ufw is active: two rules, \"route allow in/out on $bridge\""
  elif command -v ufw >/dev/null; then item 4 note "ufw is installed but not active: nothing added to it"; fi
  if command -v firewall-cmd >/dev/null && firewall-cmd --state >/dev/null 2>&1; then
    item 4 note "firewalld is running: $bridge goes into its \"trusted\" zone"; fi
  if command -v docker >/dev/null; then item 4 note "Docker is here: two ACCEPT rules for $bridge in DOCKER-USER"; fi
  why "Each machine gets one tap device on the bridge and an address in" \
      "${subnet}.0/24. The table is flk's own: it lets those addresses" \
      "reach the internet through this host (NAT) and holds the port" \
      "forwards of part 3. No other table, chain or interface is changed," \
      "and nothing listens on the bridge."
  bridge_there && why "With machines running: they keep running; port forwards drop for a" "moment while the table is loaded."
  echo

  echo "  5. Start at boot (systemd)"
  if ((service)); then
    n=$(units_there)
    if ((n == 5)) && ! grep -qxF "ExecStart=$net up" /etc/systemd/system/flk-net.service; then
      item 5 update "flk-net.service, and the 4 other units written again"
      why "! flk-net.service here runs a script out of a checkout as root at" \
          "  every boot ($(sed -n 's/^ExecStart=//p' /etc/systemd/system/flk-net.service))." \
          "  It is replaced by the root-owned copy of part 3."
    elif ((n == 5)); then item 5 note "5 units in /etc/systemd/system: there, written again and reloaded"
    else item 5 do "5 units in /etc/systemd/system, enabled and started"; fi
    why "flk-net.service       part 4 at boot (root, runs $net)" \
        "flk-tmux.service      a tmux server as $user; the machines run inside it" \
        "flk-machines.service  as $user: starts their machines at boot, stops" \
        "                      them cleanly at shutdown" \
        "flk-check.timer       as $user, every minute: flk's own health checks" \
        "Only flk-net runs as root, once at boot and once at shutdown."
  else
    item 5 note "left out (--no-service): after a reboot the network is down until"
    item 5 note "this script runs again"
  fi
  echo
}

# ---------- doing it ----------
# Asks before a part that has something to do. No stops the run there:
# what came before is done, nothing after it is touched.
confirm() { # N TITLE
  local todo; eval "todo=\$todo_$1"
  ((todo)) || return 0
  ((yes)) && return 0
  local answer
  read -r -p "Part $1, $2: do it now? [Y/n] " answer </dev/tty || answer=n
  case ${answer,,} in
    ""|y|yes) return 0 ;;
  esac
  echo
  echo "Stopped before part $1. The parts before it are done; nothing after was changed."
  echo "To go on later, run this again: sudo $self --user $user"
  exit 3
}

# Who this host is set up for now, if anyone: the installed network script
# says, or the unit of an install from before there was one.
current_user() {
  local u=""
  [[ -f $net ]] && u=$(sed -n 's/^user="\([^"@]*\)".*/\1/p' "$net" | head -1)
  [[ -n $u ]] || u=$(sed -n 's/^Environment=.*FLK_USER=\([^ ]*\).*/\1/p' /etc/systemd/system/flk-net.service 2>/dev/null | head -1 || true)
  echo "$u"
}

case $mode in
  down)      [[ $EUID -eq 0 ]] || die "this needs root"; down; exit 0 ;;
  uninstall) [[ $EUID -eq 0 ]] || die "this needs root"; uninstall; exit 0 ;;
esac

# One host, one flk user: the taps, the sudo rule and the units are theirs.
# Setting it up for someone else by accident is what --user is there to stop.
was=$(current_user)
if [[ -n $was && $was != "$user" ]]; then
  echo "setup-host.sh: this host is set up for $was, not $user." >&2
  echo "  The tap devices, the sudo rule and the units are ${was}'s, and a host has one flk user." >&2
  echo "  To refresh it for $was:  sudo $self --user $was" >&2
  echo "  To move it to $user:  sudo $self --uninstall   (stops ${was}'s machines' network), then this again" >&2
  exit 1
fi

plan
if ((plan_only)); then
  if ((todo_1 + todo_2 + todo_3 + todo_4 + todo_5)); then
    echo "Nothing was changed. To do it: sudo $self --user $user"
  else
    echo "Nothing to do: this host is set up for $user."
  fi
  exit 0
fi
if ! ((yes)); then
  echo "Nothing has been changed yet."
  if ! ((todo_1 + todo_2 + todo_3 + todo_4 + todo_5)); then
    # nothing to ask about part by part, and still not a run without a yes
    read -r -p "Everything is there already. Write it all again anyway (as after an update of flk)? [Y/n] " answer </dev/tty || answer=n
    case ${answer,,} in ""|y|yes) ;; *) echo "Nothing was changed."; exit 3 ;; esac
  fi
fi
echo

# A host that can't run virtual machines gets nothing installed.
((packages_only)) || [[ -e /dev/kvm ]] || die "/dev/kvm missing: enable VT-x/AMD-V and load kvm_intel or kvm_amd. Nothing was changed."

# 1. packages
rows=$(missing_required)
if [[ -n $rows ]]; then
  [[ -n $pkg_mgr ]] || die "missing: $(pkg_names <<<"$rows"). Install them, then run this again."
  confirm 1 "packages"
  pkg_install $(pkg_names <<<"$rows")
  rows=$(missing_required)
  [[ -z $rows ]] || die "still missing after the install: $(cut -f1 <<<"$rows" | tr '\n' ' ')"
  echo "✔ packages"
fi
extra=""
while IFS=$'\t' read -r cmd pkg what; do
  [[ -n $cmd ]] || continue
  if [[ " $with " == *" $cmd "* ]]; then extra+=" $pkg"
  elif ! ((yes)) && [[ -n $pkg_mgr ]]; then
    read -r -p "Optional: $pkg ($what). Install it too? [y/N] " answer </dev/tty || answer=n
    case ${answer,,} in y|yes) extra+=" $pkg" ;; esac
  fi
done < <(missing_rows optional)
if [[ -n $extra ]]; then
  [[ -n $pkg_mgr ]] || die "--with: this script doesn't know this distribution's package manager"
  pkg_install $extra
fi
if ((packages_only)); then echo "Packages are done; nothing else was changed."; exit 0; fi

# 2. KVM access
added_kvm=0
if getent group kvm >/dev/null && ! in_kvm; then
  confirm 2 "KVM access"
  usermod -aG kvm "$user"; added_kvm=1
  echo "✔ added $user to group kvm"
fi

# 3. the root-owned scripts and the sudo rule
confirm 3 "the two scripts and the sudo rule"
install_net
# the helper before the network: bringing that up refills the port map through it
install_port_helper
echo "✔ ${net}"
echo "✔ port helper: ${helper} (sudo no-password for ${user})"

# 4. the network
confirm 4 "the network"
"$net" up

# 5. the units
if ((service)); then
  confirm 5 "start at boot"
  install_service
elif [[ -f /etc/systemd/system/flk-net.service && -z ${INVOCATION_ID:-} ]]; then
  # the network's settings are in its installed copy now, but the other
  # units keep the ones they were installed with (FLK_TAPS...), and an
  # older flk-net.service still runs this checkout's script
  echo "! boot units not refreshed; to bring them up to date: sudo $self --user $user"
fi

echo ""
if write_record; then
  echo "  (kept in $record, so $user's own checks can read it)"
else
  echo ""
  echo "Something root checked is not right (✘ above). The setup itself was done; machines may"
  echo "have no network until that is fixed. Then run this again: sudo $self --user $user"
  exit 1
fi
echo ""
echo "Done: this host is set up for $user."
if ((added_kvm)); then
  echo "Next, as $user (no root): log out and back in (for the kvm group), then: ${src}/bin/flk setup --fix"
else
  echo "Next, as $user (no root): ${src}/bin/flk setup --fix"
fi
((service)) || [[ -f /etc/systemd/system/flk-machines.service ]] ||
  echo "Also, so machines come back after a reboot: sudo $self --user $user   (without --no-service)"

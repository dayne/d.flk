#!/usr/bin/env bash
# Runs inside a private network namespace where we're root (podman unshare
# + unshare -n -m; see tests/cases/06-ports-netns.sh): installs flk-net the
# way setup-host.sh does and runs the copy for real: up, up again, down.
# Prints "ok ..." / "FAIL ...", then "done".
#   net-netns.sh FLK_SRC WORKDIR
set -uo pipefail
src=$1 work=$2
ok() { echo "ok $*"; }
bad() { echo "FAIL $*"; }

ip link set lo up
ip link add name lan0 type dummy && ip link set lan0 up && ip addr add 10.47.11.116/24 dev lan0

# /sys as this namespace sees it (down reads /sys/class/net); ours alone,
# in a mount namespace of our own
mount -t sysfs none /sys 2>/dev/null || { bad "couldn't mount this namespace's /sys"; echo done; exit; }
[[ ! -e /sys/class/net/flkbr0 ]] || { bad "the host's interfaces show here"; echo done; exit; }

# the copy, with settings written in as setup-host.sh's install_net does
# (03-host.sh tests that function); no flk to call for the port map
sed -e "s|@FLK_USER@|root|" -e "s|@FLK_BRIDGE@|flkbr9|" -e "s|@FLK_SUBNET@|172.31.7|" -e "s|@FLK_TAPS@|3|" \
    -e "s|@FLK_UPLINK@|lan0|" -e "s|@FLK_BIN@|$work/no-flk-here|" "$src/libexec/flk-net" >"$work/flk-net"
chmod 0755 "$work/flk-net"
[[ -s $work/flk-net ]] || { bad "couldn't write the copy"; echo done; exit; }
net="$work/flk-net"

state() { # what is there now, one line
  local taps; taps=$(ls /sys/class/net | grep -c '^flktap' || true)
  echo "bridge=$(ip -o -4 addr show dev flkbr9 2>/dev/null | awk '{print $4}') taps=$taps" \
       "enslaved=$(ip -o link show master flkbr9 2>/dev/null | grep -c flktap || true)" \
       "forward=$(cat /proc/sys/net/ipv4/ip_forward) table=$(nft list table ip flk 2>/dev/null | grep -c 'oifname "lan0" masquerade')"
}

want="bridge=172.31.7.1/24 taps=3 enslaved=3 forward=1 table=1"
out=$("$net" up 2>&1) && ok "up" || bad "up failed: $out"
[[ $(state) == "$want" ]] && ok "after up: $want" || bad "after up: $(state), want $want"
[[ $out == *"✔ bridge flkbr9 (172.31.7.1/24)"* && $out == *"✔ NAT via lan0"* ]] && ok "up says what it made" || bad "up's output: $out"

# a port in the map, as flk-ports would put it: a second up empties the
# map (the table is made again) and leaves everything else as it was
nft add element ip flk ports '{ tcp . 25565 : 172.31.7.10 . 7000 }' || bad "couldn't add to the port map"
out=$("$net" up 2>&1) && ok "up again" || bad "the second up failed: $out"
[[ $(state) == "$want" ]] && ok "after the second up: the same" || bad "after the second up: $(state)"

out=$("$net" down 2>&1) && ok "down" || bad "down failed: $out"
[[ $(state) == "bridge= taps=0 enslaved=0 forward=1 table=0" ]] && ok "after down: nothing left" || bad "after down: $(state)"
ip link show lan0 >/dev/null 2>&1 && ok "down left the other interfaces" || bad "down removed lan0"
out=$("$net" down 2>&1) && ok "down again is harmless" || bad "a second down failed: $out"
out=$("$net" sideways 2>&1) && bad "an unknown command ran" || ok "an unknown command is refused"
echo done

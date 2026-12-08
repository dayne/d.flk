#!/usr/bin/env bash
# install.sh: set flk up for you on this host, in one run. No root needed
# to start it, and you needn't have sudo at all.
#
#   ./install.sh            show the steps, ask before doing them
#   ./install.sh --yes      don't ask
#   ./install.sh --no-wait  don't wait for the admin's part: say what it is and stop
#
# Two of the steps need root (packages; the host setup: a group, a private
# network, one sudo rule, boot units). With sudo, this runs them for you
# after showing what they change. Without, it prints the one command for
# an admin to run and waits; when they have, it carries on by itself.
# Stopping it is always safe: run it again and it goes on from where the
# host is.
#
# The root part is setup-host.sh (its --plan shows everything it would
# change, without root). The rest is `flk setup --fix`, in your home only.
#
# Exit: 0 ready, 1 something failed, 2 stopped before the end (a no, or
# still waiting for the admin).
set -uo pipefail
export PATH="$PATH:/usr/sbin:/sbin"
: "${USER:=$(id -un)}"

FLK_SRC=$(cd "$(dirname "$(readlink -f "$0")")" && pwd)
FLK_BIN="$FLK_SRC/bin/flk"
SETUP="$FLK_SRC/setup-host.sh"
FLK_HOME=${FLK_HOME:-${XDG_DATA_HOME:-$HOME/.local/share}/flk}
RECORD=${FLK_SETUP_RECORD:-/etc/flk/setup.json}   # setup-host.sh writes it when root's part is done
WAIT_EVERY=${FLK_INSTALL_POLL:-5}                  # seconds between looks while waiting

yes=0 wait=1
while (($#)); do
  case $1 in
    --yes|-y)  yes=1 ;;
    --no-wait) wait=0 ;;
    -h|--help) sed -n '2,21p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *)         echo "install.sh: unknown option $1 (see: $0 --help)" >&2; exit 1 ;;
  esac
  shift
done
# Without a terminal nothing is assumed: only --yes answers for you.
[[ $EUID -ne 0 ]] || { echo "install.sh: run this as the user who will use flk, not as root." >&2
                       echo "  (root's part is: $SETUP --user NAME)" >&2; exit 1; }

bold() { if [[ -t 1 && -z ${NO_COLOR:-} ]]; then printf '\e[1m%s\e[0m' "$1"; else printf '%s' "$1"; fi; }
say()  { echo "$@"; }
ask() { # QUESTION: yes unless they say no (--yes: no question)
  ((yes)) && return 0
  [[ -t 0 && -t 1 ]] || { echo "(no terminal to ask at, and no --yes: not doing it)"; return 1; }
  local a; read -r -p "$1 [Y/n] " a </dev/tty || return 1
  case ${a,,} in ""|y|yes) return 0 ;; *) return 1 ;; esac
}
ask_no() { # QUESTION: no unless they say yes (--yes: no)
  ((yes)) && return 1
  [[ -t 0 && -t 1 ]] || return 1
  local a; read -r -p "$1 [y/N] " a </dev/tty || return 1
  case ${a,,} in y|yes) return 0 ;; *) return 1 ;; esac
}
stopped() { echo; echo "Stopped. Nothing is half-done: run $0 again to go on."; exit 2; }

# The same rule as flk-sanity.sh: by group, never by asking sudo (a
# refused `sudo -n true` is logged as an incident for the admin).
can_sudo() {
  [[ -z ${FLK_NO_SUDO:-} ]] || return 1
  id -nG | tr ' ' '\n' | grep -qxE 'sudo|wheel|admin'
}

# ---------- where the host is ----------
PLAN="" ROOT_TODO=""
read_plan() {
  PLAN=$("$SETUP" --plan --user "$USER" 2>&1) || { echo "$PLAN" >&2; exit 1; }
  # the parts with something to do, and those lines
  ROOT_TODO=$(awk '/^  [0-9]\. /{part=$0} /(to do|to update)$/{ if (part != "") { print part; part="" } print }' <<<"$PLAN")
}
record_at() { sed -n 's/^ *"at": "\(.*\)",$/\1/p' "$RECORD" 2>/dev/null | head -1; }
record_is_mine() { [[ $(sed -n 's/^ *"user": "\(.*\)",$/\1/p' "$RECORD" 2>/dev/null | head -1) == "$USER" ]]; }

have_downloads() { [[ -x $FLK_HOME/bin/firecracker && -s $FLK_HOME/kernel/vmlinux ]]; }
have_flk_cmd()   { command -v flk >/dev/null 2>&1 || [[ -e $HOME/.local/bin/flk ]]; }
# podman short names: flk knows (it needs ruby, which root's part brings)
short_names_ok() {
  command -v ruby >/dev/null 2>&1 || return 1
  "$FLK_BIN" doctor --json 2>/dev/null |
    ruby -rjson -e 'c = JSON.parse($stdin.read)["checks"].find { _1["id"] == "short_names" }; exit(c.nil? || c["status"] == "pass" ? 0 : 1)' 2>/dev/null
}
user_todo() { ! have_downloads || ! have_flk_cmd || ! short_names_ok; }

# This shell was opened before root added you to kvm? Then it doesn't have
# the group, though new logins do: run flk through `sg kvm` for now.
kvm_stale() {
  getent group kvm >/dev/null 2>&1 || return 1
  id -nG "$USER" | tr ' ' '\n' | grep -qx kvm && ! id -nG | tr ' ' '\n' | grep -qx kvm
}
flk_run() { # ARGS...: flk, with the kvm group even in a stale shell
  if kvm_stale && command -v sg >/dev/null 2>&1; then
    sg kvm -c "$(printf '%q ' "$FLK_BIN" "$@")"
  else
    "$FLK_BIN" "$@"
  fi
}

# ---------- 1. the list ----------
read_plan
say "$(bold "flk install: for $USER on $(hostname)")"
say
say "  flk runs your apps as small virtual machines on this host. Setting it"
say "  up has a part that needs root and a part in your home directory:"
say
if [[ -n $ROOT_TODO ]]; then
  say "  $(bold "Needs root") (packages, the kvm group, a private network, one sudo rule,"
  say "  boot units). What is still to do:"
  sed 's/^/  /' <<<"$ROOT_TODO"
else
  say "  Needs root: nothing. This host is already set up for $USER."
fi
say
say "  $(bold "In your home, no root:")"
line() { printf '      %-58s %s\n' "$1" "$2"; }
if have_downloads; then line "Firecracker and a guest kernel, in your flk directory" "there already"
else line "download Firecracker and a guest kernel (about 60MB)" "to do"; fi
if have_flk_cmd; then line "the flk command on your PATH" "there already"
else line "link ~/.local/bin/flk, so you can type flk" "to do"; fi
if short_names_ok; then line "podman resolves short image names (FROM ruby:3.3)" "there already"
else line "let podman resolve short image names (FROM ruby:3.3)" "to do"; fi
line "a check of the whole host: flk doctor" ""
say "      (your flk directory: $FLK_HOME)"
say

# ---------- 2. root's part ----------
if [[ -n $ROOT_TODO ]]; then
  cmd="sudo $SETUP --user $USER"
  if can_sudo; then
    say "The root part shows everything it will change and asks before each part."
    ask "Run it now ($cmd)?" || stopped
    sudo "$SETUP" --user "$USER" $( ((yes)) && echo --yes ) || {
      rc=$?
      [[ $rc -eq 3 ]] && stopped
      echo "The root part failed (above). Fix that, then run $0 again." >&2; exit 1; }
  else
    was=$(record_at)
    say "$(bold "You can't use sudo here, so an admin has to run the root part:")"
    say
    say "    $cmd"
    say
    say "  It tells them what flk is, lists every change before making it, asks"
    say "  before each part, and says how to undo it all. To send them the list"
    say "  first (it needs no root):"
    say "    $SETUP --plan --user $USER"
    say
    ((wait)) || { say "Run $0 again when they have."; exit 2; }
    say "Waiting for that. Ctrl-C is safe: run $0 again any time."
    waited=0
    until [[ $(record_at) != "$was" ]] && record_is_mine; do
      sleep "$WAIT_EVERY"; waited=$((waited + WAIT_EVERY))
      # a host set up without a record (an older setup-host.sh): the plan says so
      if ((waited % 60 < WAIT_EVERY)); then
        read_plan
        [[ -n $ROOT_TODO ]] || break
        say "  still waiting ($((waited / 60)) min)"
      fi
    done
    say "The root part is done ($(record_at))."
  fi
  read_plan
  if [[ -n $ROOT_TODO ]]; then
    say
    say "Some of the root part is still to do:"
    sed 's/^/  /' <<<"$ROOT_TODO"
    say "Run $0 again to go on."
    exit 2
  fi
  say
fi

# ---------- 3. your part ----------
command -v ruby >/dev/null 2>&1 || { echo "ruby isn't installed, and the root part should have brought it: $SETUP --plan" >&2; exit 1; }
if user_todo; then
  say "The rest changes only files in your home ($FLK_HOME, ~/.local/bin,"
  say "~/.config/containers) and needs the network for the download."
  ask "Do it now ($FLK_BIN setup --fix)?" || stopped
  flk_run setup --fix || { echo "flk setup failed (above). Fix that, then run $0 again." >&2; exit 1; }
else
  say "Your part is done already. Checking the host: flk doctor"
  flk_run doctor || true
fi
say

# ---------- 4. the whole host, once more ----------
# flk-sanity.sh also reads what root checked (firewalls), which you can't.
if kvm_stale && command -v sg >/dev/null 2>&1; then
  report=$(sg kvm -c "$(printf '%q ' "$FLK_SRC/flk-sanity.sh" -q)" 2>&1); rc=$?
else
  report=$("$FLK_SRC/flk-sanity.sh" -q 2>&1); rc=$?
fi
if [[ $rc -eq 1 ]]; then
  echo "$report"
  echo
  echo "Not ready yet: see the ✘ lines above. Run $0 again after fixing them."
  exit 1
fi
say "$(bold "flk is ready for $USER on $(hostname).")"
if [[ $rc -eq 2 ]]; then
  # the PATH note is said once, below
  later=$(grep -E '^ +!' <<<"$report" | grep -v "isn't on PATH" || true)
  if [[ -n $later ]]; then
    say "Things flk works without, which you can add later:"
    sed 's/^/ /' <<<"$later"
  fi
fi
say
if kvm_stale; then
  say "This shell was opened before you were in the kvm group: log out and in"
  say "again before you use flk here (or: newgrp kvm)."
  say "A tmux server started before now keeps the old groups too, even after"
  say "a new login: use a shell outside it, or restart it."
fi
if ! command -v flk >/dev/null 2>&1; then
  say "flk is at ~/.local/bin/flk, which this shell doesn't have on its PATH yet:"
  say "log in again, or:  export PATH=\"\$HOME/.local/bin:\$PATH\""
fi
say "Next: flk help first-app"

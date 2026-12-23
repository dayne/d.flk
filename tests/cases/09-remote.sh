# An app's host is another one: -H, FLK_HOST, [flk] host, what is sent
# before a deploy (docs/remote-design.md). The peer is this machine under
# a second FLK_HOME and host name, reached through tests/lib/fake-ssh. No VMs.
TIER=fast

R="$WORK/remote-$RUN_ID"            # everything of this file
export FLK_FAKE_PEERS="$R/peers" FLK_SSH="$TESTS/lib/fake-ssh"
HERE_HOME="$R/here-home"            # this host's state: nothing real is touched
SRC="$R/myapp"                      # the app's directory, on this host
PEER_APP="flkt-remote-$RUN_ID"

# (run.sh pins every test to this host with FLK_HOST=local: lifted here)
here() {
  (cd "${DIR:-$SRC}" && unset FLK_HOST && { [[ -z ${WITH_HOST:-} ]] || export FLK_HOST="$WITH_HOST"; } &&
     FLK_HOME="$HERE_HOME" FLK_HOST_CONFIG="$R/here-host.toml" "$FLK_BIN" "$@")
}
peer() { (unset FLK_HOST; . "$FLK_FAKE_PEERS/peer1.env" && cd "$PEER_HOME" && "$FLK_BIN" "$@"); }

setup_file() {
  mkdir -p "$FLK_FAKE_PEERS" "$HERE_HOME" "$SRC/bin" "$R/peer1-home" "$R/peer1-state" "$R/bin"
  ln -s "$FLK_BIN" "$R/bin/flk"
  echo 'name = "here"' >"$R/here-host.toml"
  echo 'name = "peer1"' >"$R/peer1-host.toml"
  cat >"$FLK_FAKE_PEERS/peer1.env" <<ENV
export FLK_HOME="$R/peer1-state" FLK_HOST_CONFIG="$R/peer1-host.toml" PEER_HOME="$R/peer1-home" PATH="$R/bin:$PATH"
ENV
  cat >"$SRC/flk.toml" <<TOML
app = "$PEER_APP"
[build]
  image = "docker.io/library/alpine:3.20"
[flk]
  host = "peer1"
[[vm]]
  memory_mb = 128
TOML
  echo 'echo hook' >"$SRC/bin/hook"
  echo "secret-setting" >"$SRC/site.env"
  mkdir -p "$SRC/logs" "$SRC/.git"; echo x >"$SRC/logs/a.log"; echo x >"$SRC/.git/HEAD"
  echo "logs/" >"$SRC/.flkignore"
}

teardown_file() { rm -rf "$R"; }

test_version_json_names_the_host() {
  assert_eq here "$(here version --json | json_get host)"
  assert_eq peer1 "$(here -H peer1 version --json | json_get host)" "-H asks the peer"
  assert_eq "$R/peer1-state" "$(here --on-host peer1 version --json | json_get root)" "--on-host"
  assert_eq here "$(here -H local version --json | json_get host)" "-H local is here"
  assert_eq peer1 "$(WITH_HOST=peer1 here version --json | json_get host)" "FLK_HOST"
  assert_eq here "$(WITH_HOST=peer1 here -H local version --json | json_get host)" "-H beats FLK_HOST"
  assert_eq here "$(WITH_HOST=local here version --json | json_get host)" "FLK_HOST=local"
}

test_arguments_arrive_as_they_were_typed() {
  local n out; n=$(wc -l <"$FLK_FAKE_PEERS/calls.log")
  out=$(here -H peer1 help 'a b' 2>&1) || true
  assert_contains "$out" "unknown command or topic 'a b'"
  assert_eq "$n" "$(wc -l <"$FLK_FAKE_PEERS/calls.log")" "help never leaves this host"
  # an app name is printed back in the peer's error: spaces, quotes, $ and * intact
  out=$(here -H peer1 -a "it's \$HOME * \"q\"" status 2>&1) && fail "expected an error from the peer"
  assert_contains "$out" "it's \$HOME * \"q\"" "the argument came back unchanged"
  assert_contains "$(tail -1 "$FLK_FAKE_PEERS/calls.log")" "sh -c 'eval" "one sh -c word reaches the peer's shell"
  [[ $(tail -1 "$FLK_FAKE_PEERS/calls.log") != *HOME* ]] || fail "an argument reached the peer's shell as text"
}

test_exit_code_and_unreachable() {
  local rc=0
  here -H peer1 nosuchcommand >/dev/null 2>&1 || rc=$?
  assert_eq 1 "$rc" "the peer's exit code"
  local out; out=$(here -H nowhere status 2>&1) && fail "an unknown peer worked"
  assert_contains "$out" "no ssh connection to nowhere"
  assert_contains "$out" "flk -H local status"
}

test_commands_that_cannot_be_sent() {
  local out
  out=$(here -H peer1 proxy 8080 2>&1) && fail "proxy was sent"
  assert_contains "$out" "can't be sent to peer1"
  out=$(here -H peer1 setup 2>&1) && fail "setup was sent"
  assert_contains "$out" "run it there"
  out=$(DIR=/ here -H "-oProxyCommand=x" status 2>&1) && fail "an option was taken as a host"
  assert_contains "$out" "isn't a host name"
}

test_launch_sends_the_directory_and_registers_there() {
  local out; out=$(here launch --no-deploy 2>&1) || fail "launch: $out"
  assert_contains "$out" "Sending $SRC to peer1:$R/peer1-state/src/$PEER_APP"
  local there="$R/peer1-state/src/$PEER_APP"
  [[ -f $there/flk.toml && -f $there/bin/hook ]] || fail "the directory wasn't sent"
  assert_eq "secret-setting" "$(cat "$there/site.env")" "a gitignored settings file is sent"
  [[ ! -e $there/.git ]] || fail ".git was sent"
  [[ ! -e $there/logs ]] || fail ".flkignore wasn't honoured"
  assert_contains "$(peer apps list --json)" "$PEER_APP"
  assert_eq "$there/flk.toml" "$(peer apps list --json | json_get 0.config_path)" "the peer's config is its copy"
  [[ ! -d $HERE_HOME/apps/$PEER_APP ]] || fail "the app was registered on this host too"
  assert_eq peer1 "$(json_get "$PEER_APP.host" <"$HERE_HOME/remote_apps.json")" "this host remembers where it went"
}

test_commands_about_the_app_follow_flk_toml() {
  assert_contains "$(here status --json)" "\"$PEER_APP\"" "status ran on the peer"
  # host-level commands stay here
  assert_eq here "$(here version --json | json_get host)" "version stays here"
  assert_eq "[]" "$(here apps list --json | tr -d ' \n')" "apps list stays here"
  assert_contains "$(here -H peer1 apps list --json)" "$PEER_APP" "-H sends it"
  # what is about a host stays on this one: --all, --host, host settings
  [[ $(here context --all --json) != *"$PEER_APP"* ]] || fail "context --all went to the peer"
  assert_contains "$(here -H peer1 context --all --json)" "\"$PEER_APP\"" "-H sends context --all"
  here -H peer1 events --all --json >/dev/null || fail "events --all with -H"
  assert_contains "$(here config show --host)" "$R/here-host.toml" "config show --host is this host's"
  here config set backup_keep=3 >/dev/null || fail "config set"
  grep -qx 'backup_keep = 3' "$R/here-host.toml" || fail "config set didn't write this host's settings"
  [[ ! -e $R/peer1-host.toml ]] || ! grep -q backup_keep "$R/peer1-host.toml" || fail "config set wrote the peer's settings"
  here config unset backup_keep >/dev/null
  local out; out=$(WITH_HOST=local here status 2>&1) && fail "FLK_HOST=local still found the app"
  assert_contains "$out" "not found" "FLK_HOST=local keeps a command here"
  # -a from another directory finds the host in the record
  assert_contains "$(DIR=/ here -a "$PEER_APP" machine list --json)" "[" "-a APP from anywhere"
  assert_contains "$(DIR=/ here -a "$PEER_APP" config show --json 2>&1 || true)" "$PEER_APP"
}

test_on_the_peer_the_key_changes_nothing() {
  local there="$R/peer1-state/src/$PEER_APP" n
  n=$(wc -l <"$FLK_FAKE_PEERS/calls.log")
  (unset FLK_HOST; . "$FLK_FAKE_PEERS/peer1.env" && cd "$there" && "$FLK_BIN" status >/dev/null) || fail "status in the peer's copy"
  assert_eq "$n" "$(wc -l <"$FLK_FAKE_PEERS/calls.log")" "the peer didn't call out again"
}

test_a_peer_under_another_name_is_told_apart() {
  # reached as "alias1", the host calls itself peer1: flk.toml's name must be the peer's own
  cp "$FLK_FAKE_PEERS/peer1.env" "$FLK_FAKE_PEERS/alias1.env"
  mkdir -p "$R/other"; sed 's/host = "peer1"/host = "alias1"/; s/^app = .*/app = "flkt-alias-'"$RUN_ID"'"/' "$SRC/flk.toml" >"$R/other/flk.toml"
  local out; out=$(DIR="$R/other" here launch --no-deploy 2>&1) && fail "launched under a name the peer doesn't answer to"
  assert_contains "$out" "calls itself 'peer1'"
  # ...and [peers] maps a name to a destination
  printf 'name = "here"\n[peers]\n  peer1 = "alias1"\n' >"$R/here-host.toml"
  assert_eq peer1 "$(here -H peer1 version --json | json_get host)"
  assert_contains "$(tail -1 "$FLK_FAKE_PEERS/calls.log")" "alias1: " "the mapped destination was used"
  echo 'name = "here"' >"$R/here-host.toml"
}

test_stdin_reaches_secrets_and_nothing_else() {
  echo "s3cret value" | here secrets set TOKEN=- --stage >/dev/null || fail "secrets set from stdin"
  assert_contains "$(peer -a "$PEER_APP" secrets list)" "TOKEN"
  [[ $(tail -3 "$FLK_FAKE_PEERS/calls.log") != *s3cret* ]] || fail "the secret was on a command line"
  local left; left=$(printf 'one\ntwo\n' | { here status >/dev/null; cat; })
  assert_eq $'one\ntwo' "$left" "status left the caller's stdin alone"
}

test_a_second_send_removes_what_is_gone_and_keeps_what_is_ignored() {
  local there="$R/peer1-state/src/$PEER_APP"
  mkdir -p "$there/logs"; echo kept >"$there/logs/hook.log"
  rm "$SRC/bin/hook"; echo new >"$SRC/bin/hook2"
  here launch --no-deploy >/dev/null 2>&1 || fail "second launch"
  [[ ! -e $there/bin/hook && -f $there/bin/hook2 ]] || fail "the copy doesn't match the source"
  assert_eq kept "$(cat "$there/logs/hook.log")" "an ignored path on the peer survives"
}

# spaceengineers BUGS.flk.md #4: a large send says so before it copies,
# and --delete-ignored clears from the peer what .flkignore names.
test_a_big_send_is_announced_and_ignored_paths_can_be_cleared() {
  local there="$R/peer1-state/src/$PEER_APP" out
  mkdir -p "$SRC/big/deep"; head -c 3000000 /dev/zero >"$SRC/big/deep/blob"; echo x >"$SRC/big/small"
  out=$(here launch --no-deploy 2>&1) || fail "launch: $out"
  [[ $out != *"to copy to"* ]] || fail "3MB was announced as a large send: $out"
  rm -rf "$there/big"
  out=$(FLK_SEND_WARN_MB=1 here launch --no-deploy 2>&1) || fail "launch: $out"
  assert_contains "$out" "GB to copy to peer1, "
  assert_contains "$out" "of it in big/. What the build and the hooks don't need there belongs in .flkignore"
  [[ -f $there/big/deep/blob ]] || fail "the directory wasn't sent"
  # ignored afterwards: it stays there, as every ignored path does...
  echo "big/" >>"$SRC/.flkignore"
  out=$(FLK_SEND_WARN_MB=1 here launch --no-deploy 2>&1) || fail "launch: $out"
  [[ $out != *"to copy to"* ]] || fail "an ignored directory counted as to be sent"
  [[ -f $there/big/deep/blob && -f $there/logs/hook.log ]] || fail "ignored paths on the peer were touched"
  # ...until --delete-ignored (a deploy's marker there is never removed)
  echo "from a deploy" >"$there/.flk-origin"
  out=$(here launch --no-deploy --delete-ignored 2>&1) || fail "launch --delete-ignored: $out"
  assert_contains "$out" "removed on peer1: "
  assert_contains "$out" "big/ (4 files and directories)"
  assert_contains "$out" "logs/ (2 files and directories)"
  [[ ! -e $there/big && ! -e $there/logs ]] || fail "the ignored paths are still on the peer"
  [[ -f $there/flk.toml && -f $there/.flk-origin && -f $there/bin/hook2 ]] || fail "more than the ignored paths was removed: $(ls -A "$there" "$there/bin" | tr "\n" " ")"
  [[ -f $SRC/big/deep/blob && -f $SRC/logs/a.log ]] || fail "this host's files were removed"
  assert_contains "$(here launch --no-deploy --delete-ignored 2>&1)" "nothing on peer1 that .flkignore names"
  out=$(WITH_HOST=local here launch --no-deploy --delete-ignored 2>&1) && fail "--delete-ignored on this host"
  assert_contains "$out" "this app is on this host"
  rm -rf "$SRC/big"; sed -i '/^big\/$/d' "$SRC/.flkignore"
}

test_host_peers() {
  local out; out=$(here peers --json)
  assert_eq peer1 "$(json_get 0.name <<<"$out")"
  assert_eq true "$(json_get 0.reachable <<<"$out")"
  assert_eq peer1 "$(json_get 0.host <<<"$out")"
  assert_eq "[\"$PEER_APP\"]" "$(json_get 0.apps <<<"$out" | tr -d ' ')"
  assert_eq true "$(json_get 0.same_version <<<"$out")"
  printf 'name = "here"\n[peers]\n  gone = "nowhere"\n' >"$R/here-host.toml"
  out=$(here peers --json) && fail "an unreachable peer exits 0"
  assert_eq false "$(ruby -rjson -e 'puts JSON.parse($stdin.read).find { _1["name"] == "gone" }["reachable"]' <<<"$out")"
  echo 'name = "here"' >"$R/here-host.toml"
}

# R5: one list and one overview over this host and its peers.
test_apps_and_context_of_the_peers_too() {
  local out; out=$(here apps list --peers --json) || fail "apps list --peers: $out"
  assert_eq "peer1 $PEER_APP" "$(ruby -rjson -e 'r = JSON.parse($stdin.read); puts r.map { "#{_1["host"]} #{_1["name"]}" }.join(",")' <<<"$out")"
  assert_eq "[]" "$(here apps list --json | tr -d ' \n')" "without --peers: this host only"
  out=$(here apps list --peers)
  assert_contains "$out" "HOST"; assert_contains "$out" "peer1"
  out=$(here context --all --peers --no-host --json) || fail "context --all --peers"
  assert_eq "peer1 true peer1 $PEER_APP" "$(ruby -rjson -e 'c = JSON.parse($stdin.read); p = c["peers"][0]
    puts [p["name"], p["reachable"], p["context"]["apps"][0]["host"], p["context"]["apps"][0]["name"]].join(" ")' <<<"$out")"
  assert_eq false "$(ruby -rjson -e 'puts JSON.parse($stdin.read)["peers"][0]["context"]["host"].key?("ok")' <<<"$out")" "--no-host goes along"
  assert_eq false "$(here context --all --no-host --json | ruby -rjson -e 'puts JSON.parse($stdin.read).key?("peers")')" "no peers key without --peers"
  out=$(here context --all --peers --no-host)
  assert_contains "$out" "# Host peer1"; assert_contains "$out" "## $PEER_APP"
  out=$(here context --peers 2>&1) && fail "--peers without --all"
  assert_contains "$out" "--peers goes with --all"
  # a peer that can't be asked: the rest is still listed
  printf 'name = "here"\n[peers]\n  gone = "nowhere"\n' >"$R/here-host.toml"
  local rc=0; out=$(here apps list --peers --json 2>"$R/err") || rc=$?
  assert_eq 1 "$rc" "an unreachable peer: exit 1"
  assert_contains "$(cat "$R/err")" "gone: not listed"
  assert_eq "$PEER_APP" "$(json_get 0.name <<<"$out")" "the others are listed"
  out=$(here context --all --peers --no-host --json) || fail "context with an unreachable peer"
  assert_eq "false true" "$(ruby -rjson -e 'g = JSON.parse($stdin.read)["peers"].find { _1["name"] == "gone" }; puts "#{g["reachable"]} #{g["context"].nil?}"' <<<"$out")"
  echo 'name = "here"' >"$R/here-host.toml"
}

test_a_bad_host_key_fails_before_anything_is_sent() {
  mkdir -p "$R/bad"; printf 'app = "flkt-bad-%s"\n[flk]\n  host = "-oX"\n' "$RUN_ID" >"$R/bad/flk.toml"
  local n out; n=$(wc -l <"$FLK_FAKE_PEERS/calls.log")
  out=$(DIR="$R/bad" here deploy 2>&1) && fail "deployed with a bad [flk] host"
  assert_contains "$out" "[flk] host is the name of a flk host"
  assert_eq "$n" "$(wc -l <"$FLK_FAKE_PEERS/calls.log")" "nothing was sent"
}

# What is about a host never follows flk.toml to a peer (the whole list:
# a stray flk.toml once sent `config set` from a test run to a real host).
# An option no command has stops each one before it does anything, on
# whichever host it was routed to: only the routing is under test.
test_host_level_commands_never_follow_flk_toml() {
  local n cmd; n=$(wc -l <"$FLK_FAKE_PEERS/calls.log")
  for cmd in setup doctor version resume stop-all disk images "images prune" apps "apps list" "apps prune" ports "ports sync" \
             "ports reap" "config set" "config unset" "config show --host" "check --host" "check --all" "context --all" \
             "events --all" peers completion help; do
    # shellcheck disable=SC2086
    here $cmd --no-such-option >/dev/null 2>&1 && fail "flk $cmd took --no-such-option"
    assert_eq "$n" "$(wc -l <"$FLK_FAKE_PEERS/calls.log")" "flk $cmd stays on this host"
  done
  # the same probe does leave for a command about the app
  here status --no-such-option >/dev/null 2>&1 && fail "status took --no-such-option"
  assert_eq $((n + 1)) "$(wc -l <"$FLK_FAKE_PEERS/calls.log")" "flk status goes to the peer"
  # FLK_HOST=local, as tests/run.sh sets it, keeps that one here too
  WITH_HOST=local here status --no-such-option >/dev/null 2>&1 || true
  assert_eq $((n + 1)) "$(wc -l <"$FLK_FAKE_PEERS/calls.log")" "FLK_HOST=local"
}

# A command that arrived from another host (FLK_HOP) is never sent on: a
# flk.toml there that names a third host is an error, not a second hop.
test_a_command_that_arrived_is_not_sent_on() {
  local n out; n=$(wc -l <"$FLK_FAKE_PEERS/calls.log")
  out=$(FLK_HOP=1 here status 2>&1) && fail "a second hop was made"
  assert_contains "$out" "is called 'here'"
  assert_contains "$out" 'name = "peer1"'
  assert_eq "$n" "$(wc -l <"$FLK_FAKE_PEERS/calls.log")" "nothing was sent"
  # -H is the user's word and still goes, hop or not
  assert_eq peer1 "$(FLK_HOP=1 here -H peer1 version --json | json_get host)"
}

# peer_env NAME PATH: a peer whose flk is whatever PATH finds (HOME is
# empty, so ~/.local/bin there has none)
peer_env() {
  mkdir -p "$R/$1-home" "$R/$1-state"
  echo "name = \"$1\"" >"$R/$1-host.toml"
  cat >"$FLK_FAKE_PEERS/$1.env" <<ENV
export FLK_HOME="$R/$1-state" FLK_HOST_CONFIG="$R/$1-host.toml" PEER_HOME="$R/$1-home" HOME="$R/$1-home" PATH="$2"
ENV
}
# app_for HOST: a copy of the app's directory under another name, for HOST
app_for() {
  mkdir -p "$R/for-$1"
  sed "s/host = \"peer1\"/host = \"$1\"/; s/^app = .*/app = \"flkt-$1-$RUN_ID\"/" "$SRC/flk.toml" >"$R/for-$1/flk.toml"
}

test_a_peer_with_another_flk_version() {
  # the same flk, saying it is 0.0.1
  mkdir -p "$R/vers1-bin"
  peer_env vers1 "$R/vers1-bin:$PATH"
  cat >"$R/vers1-bin/flk" <<SH
#!/bin/sh
[ "\$1 \$2" = "version --json" ] || exec "$FLK_BIN" "\$@"
"$FLK_BIN" version --json | sed 's/"version": *"[^"]*"/"version": "0.0.1"/'
SH
  chmod +x "$R/vers1-bin/flk"
  app_for vers1
  local out; out=$(DIR="$R/for-vers1" here launch --no-deploy 2>&1) || fail "launch on a peer with another version: $out"
  assert_contains "$out" "on vers1 0.0.1"
  [[ -f $R/vers1-state/src/flkt-vers1-$RUN_ID/flk.toml ]] || fail "the directory wasn't sent"
  out=$(here peers --json)
  assert_eq false "$(ruby -rjson -e 'puts JSON.parse($stdin.read).find { _1["name"] == "vers1" }["same_version"]' <<<"$out")"
  assert_contains "$(here peers)" "0.0.1 (differs)"
  here -H vers1 apps destroy "flkt-vers1-$RUN_ID" --yes >/dev/null 2>&1 || fail "destroy on vers1"
}

test_a_peer_with_an_older_flk_or_none_is_refused() {
  # before 0.8.0 `flk version` had no --json
  mkdir -p "$R/old1-bin"
  peer_env old1 "$R/old1-bin:$PATH"
  printf '#!/bin/sh\necho "Error: flk version: unexpected argument: --json" >&2\nexit 1\n' >"$R/old1-bin/flk"
  chmod +x "$R/old1-bin/flk"
  app_for old1
  local out; out=$(DIR="$R/for-old1" here launch --no-deploy 2>&1) && fail "launched on a peer with an older flk"
  assert_contains "$out" "old1's flk is older than this one"
  [[ ! -e $R/old1-state/src ]] || fail "the directory was sent to a peer that can't take it"
  [[ $(cat "$HERE_HOME/remote_apps.json") != *old1* ]] || fail "a failed launch was remembered"
}

test_a_peer_without_flk_says_so() {
  [[ -z $(PATH=/usr/bin:/bin type -P flk) ]] || skip_test "there is a flk in /usr/bin or /bin here"
  peer_env bare1 "/usr/bin:/bin"
  app_for bare1
  local out; out=$(DIR="$R/for-bare1" here launch --no-deploy 2>&1) && fail "launched on a peer without flk"
  assert_contains "$out" "bare1 has no flk"
  [[ ! -e $R/bare1-state/src ]] || fail "the directory was sent to a peer without flk"
  # a plain command says so too, with exit code 97 from the peer
  local rc=0; out=$(here -H bare1 version 2>&1) || rc=$?
  assert_eq 97 "$rc" "the exit code for no flk on the peer"
  assert_contains "$out" "flk: not found on this host"
}

# The peer's flk processes that follow events (told from this host's by
# their FLK_HOME). Listed, never signalled, by this test.
peer_followers() {
  local p
  for p in $(pgrep -u "$(id -u)" -f -- 'events --all -f --json' || true); do
    tr '\0' '\n' <"/proc/$p/environ" 2>/dev/null | grep -qx "FLK_HOME=$R/peer1-state" && echo "$p"
  done
  return 0
}
has_followers() { [[ -n $(peer_followers) ]]; }
no_followers() { [[ -z $(peer_followers) ]]; }

# `flk logs -f` or `events -f` cut off here (killed, its terminal gone)
# mustn't live on over there: the peer's flk is stopped with it.
test_a_follower_there_stops_when_flk_here_goes_away() {
  local sig pid
  for sig in TERM KILL; do
    (cd "$SRC" && unset FLK_HOST && FLK_HOME="$HERE_HOME" FLK_HOST_CONFIG="$R/here-host.toml" \
       exec "$FLK_BIN" -H peer1 events --all -f --json) </dev/null >/dev/null 2>&1 &
    pid=$!
    wait_until 10 has_followers || fail "the follower never started on the peer"
    kill -s "$sig" "$pid"
    wait "$pid" 2>/dev/null || true
    wait_until 10 no_followers || {
      local left; left=$(peer_followers)
      kill $left 2>/dev/null || true   # ours: their FLK_HOME is this run's
      fail "after SIG$sig here, the peer's flk was still following (pid $left)"
    }
  done
}

# m.gamebus BUGS.flk.md #5: [deploy] local_before and local_after run on
# this host around a deploy sent to the peer. No VM: the deploy fails
# there at its preflight.
test_local_hooks_around_a_deploy_sent_away() {
  local out log="$SRC/local-hooks.log"
  cp "$SRC/flk.toml" "$R/flk.toml.keep"
  cat >>"$SRC/flk.toml" <<'TOML'
[deploy]
  preflight = "echo no deploys there today; exit 1"
  local_before = "echo before $FLK_APP on $FLK_DEPLOY_HOST >> local-hooks.log"
  local_after = "echo after $FLK_DEPLOY_RESULT >> local-hooks.log"
TOML
  out=$(here deploy 2>&1) && fail "the deploy passed a failing preflight on the peer"
  assert_contains "$out" "no deploys there today"
  assert_eq "before $PEER_APP on peer1"$'\n'"after failed" "$(cat "$log")" "run here, once each"
  # local_before says no: nothing is sent, no ssh at all
  : >"$log"
  sed -i 's/^  local_before = .*/  local_before = "echo not now; exit 4"/' "$SRC/flk.toml"
  out=$(here deploy 2>&1) && fail "the deploy went on after a failing local_before"
  assert_contains "$out" "local_before failed (exit 4): not now"
  assert_contains "$out" "nothing was sent, built or changed"
  assert_eq "" "$(cat "$log")" "no local_after"
  [[ $out != *"no deploys there today"* ]] || fail "the deploy reached the peer: $out"
  [[ $out != *"Sending "* ]] || fail "the directory was sent after a failing local_before: $out"
  out=$(here deploy --no-local-hooks 2>&1) && fail "the deploy passed a failing preflight on the peer"
  assert_contains "$out" "Skipping [deploy] local_before and local_after (--no-local-hooks)"
  assert_contains "$out" "no deploys there today" "it went to the peer"
  assert_eq "" "$(cat "$log")" "--no-local-hooks"
  mv "$R/flk.toml.keep" "$SRC/flk.toml"; rm -f "$log"
}

# m.gamebus BUGS.flk.md #3: flk's ssh asks whether the peer is still there,
# and a flk that is killed takes its ssh with it (here: a stand-in that
# says how it was called and who it is, then becomes the fake ssh).
test_ssh_keeps_asking_and_dies_with_flk() {
  local spy="$R/spy-ssh" pid ssh_pid
  printf '#!/bin/sh\necho "$$ $*" >"%s/spy.log"\nexec "%s" "$@"\n' "$R" "$TESTS/lib/fake-ssh" >"$spy"; chmod +x "$spy"
  (cd "$SRC" && unset FLK_HOST && FLK_SSH="$spy" FLK_HOME="$HERE_HOME" FLK_HOST_CONFIG="$R/here-host.toml" \
     exec "$FLK_BIN" -H peer1 events --all -f --json) </dev/null >/dev/null 2>&1 &
  pid=$!
  wait_until 10 has_followers || fail "the follower never started on the peer"
  assert_contains "$(cat "$R/spy.log")" "-o ServerAliveInterval=15 -o ServerAliveCountMax=3"
  ssh_pid=$(cut -d' ' -f1 "$R/spy.log")
  kill -0 "$ssh_pid" 2>/dev/null || fail "the ssh stand-in isn't running (pid $ssh_pid)"
  kill -s TERM "$pid"; wait "$pid" 2>/dev/null || true
  wait_until 5 sh -c "! kill -0 $ssh_pid 2>/dev/null" || { kill "$ssh_pid" 2>/dev/null; fail "flk was killed and left its ssh running"; }
  wait_until 10 no_followers || { kill $(peer_followers) 2>/dev/null; fail "the peer's flk was still following"; }
}

# m.gamebus BUGS.flk.md #6: FLK_SSH is the ssh command with its options,
# for commands and for the directory rsync sends; flk's options follow.
test_flk_ssh_carries_options() {
  local spy="$R/spy2-ssh" log="$R/spy2.log" out
  printf '#!/bin/sh\necho "$*" >>"%s"\nexec "%s" "$@"\n' "$log" "$TESTS/lib/fake-ssh" >"$spy"; chmod +x "$spy"
  : >"$log"
  out=$(FLK_SSH="$spy -o ControlMaster=auto -o 'ControlPath=$R/c m/%C'" here status --json 2>&1) || fail "status through FLK_SSH with options: $out"
  assert_contains "$out" "\"$PEER_APP\""
  assert_contains "$(cat "$log")" "-o ControlMaster=auto -o ControlPath=$R/c m/%C -o BatchMode=yes -o ConnectTimeout=8 -o ServerAliveInterval=15" "ours first, then flk's"
  : >"$log"
  out=$(FLK_SSH="$spy -o ControlMaster=auto -o 'ControlPath=$R/c m/%C'" here build --json 2>&1) || true
  assert_contains "$(grep rsync "$log" | head -1)" "-o ControlMaster=auto -o ControlPath=$R/c m/%C -o BatchMode=yes" "rsync goes through the same command"
}

test_peers_as_a_table_and_bad_host_settings() {
  local out
  out=$(here peers) || fail "flk peers: $out"
  assert_contains "$out" "This host: here"
  assert_contains "$out" "$PEER_APP"
  [[ $(grep -E '^peer1 ' <<<"$out") == *ok* ]] || fail "peer1 isn't shown as ok: $out"
  printf 'name = "here"\n[peers]\n  gone = "nowhere"\n' >"$R/here-host.toml"
  out=$(here peers 2>&1) && fail "an unreachable peer exits 0"
  assert_contains "$out" "unreachable"
  assert_contains "$out" "gone: can't reach gone"
  # a host that has sent nothing anywhere
  mkdir -p "$R/empty-home"
  echo 'name = "here"' >"$R/here-host.toml"
  assert_contains "$(HERE_HOME="$R/empty-home" here peers)" "No peers"
  assert_eq "[]" "$(HERE_HOME="$R/empty-home" here peers --json | tr -d ' \n')"
  # host.toml: a name or destination that ssh would read as an option
  echo 'name = "-oProxyCommand=x"' >"$R/here-host.toml"
  out=$(here peers 2>&1) && fail "a name starting with a dash was accepted"
  assert_contains "$out" "name is a host name"
  printf 'name = "here"\n[peers]\n  p = "-oProxyCommand=x"\n' >"$R/here-host.toml"
  out=$(here -H p version 2>&1) && fail "a destination starting with a dash was accepted"
  assert_contains "$out" "[peers] lists other flk hosts"
  echo 'name = "here"' >"$R/here-host.toml"
}

# spaceengineers BUGS.flk.md #7: what follows -- (or exec's command) is
# never read as flk's: `exec -- df -h` was answered here, as --help.
test_a_commands_own_options_do_not_keep_exec_here() {
  local out n
  for cmd in "exec -- df -h /data" "exec df -h /data" "exec -- echo --all" "exec -i x -- echo --host" "exec --user 0 ls --help"; do
    n=$(wc -l <"$FLK_FAKE_PEERS/calls.log")
    out=$(here $cmd 2>&1) && fail "exec worked without a machine: $cmd"
    [[ $out != *"not found"* && $out != Usage* ]] || fail "flk $cmd was answered on this host: $out"
    assert_eq "$((n + 1))" "$(wc -l <"$FLK_FAKE_PEERS/calls.log")" "flk $cmd went to the peer"
  done
  n=$(wc -l <"$FLK_FAKE_PEERS/calls.log")
  assert_contains "$(here exec --help)" "Usage: flk exec" "flk's own --help is answered here"
  assert_contains "$(here exec -i x -h)" "Usage: flk exec"
  assert_eq "$n" "$(wc -l <"$FLK_FAKE_PEERS/calls.log")" "help never leaves this host"
}

# spaceengineers BUGS.flk.md #5: the side of `files cp` that isn't VOL:PATH
# is on the host the command is typed at.
test_files_cp_takes_its_local_side_from_this_host() {
  peer -a "$PEER_APP" volumes create xfer --size 1 >/dev/null || fail "volumes create on the peer"
  local d="$R/xfer" out
  entry() { here files ls "xfer:$1" --json | ruby -rjson -e 'e = JSON.parse($stdin.read).find { _1["name"] == ARGV[0] }
    puts e ? "#{e["type"]} #{e["uid"]}:#{e["gid"]} #{e["mode"]}" : "none"' "$2"; }
  mkdir -p "$d/in/sub dir" "$d/out"
  echo "from here" >"$d/in/a.txt"; chmod 640 "$d/in/a.txt"
  echo deep >"$d/in/sub dir/b c.txt"; ln -s a.txt "$d/in/link"

  # in: a directory, with an owner
  out=$(here files cp "$d/in" xfer:/ --owner 1234:5678 2>&1) || fail "cp in: $out"
  assert_contains "$out" "==> here:$d/in -> xfer:/in (owner 1234:5678)"
  assert_contains "$out" "Copied into xfer"
  assert_eq "from here" "$(here files cat xfer:/in/a.txt)"
  assert_eq deep "$(here files cat "xfer:/in/sub dir/b c.txt")" "names with spaces"
  assert_eq "file 1234:5678 0640" "$(entry /in a.txt)" "owner from --owner, mode from the file"
  assert_eq "symlink 1234:5678 0777" "$(entry /in link)"
  # in: one file by a relative path from another directory, replacing the one there
  echo v2 >"$d/in/a.txt"
  out=$(DIR="$d/in" here -a "$PEER_APP" files cp a.txt xfer:/in/ 2>&1) || fail "cp in, relative: $out"
  assert_eq v2 "$(here files cat xfer:/in/a.txt)" "replaced"
  assert_eq "file 1234:5678 0640" "$(entry /in a.txt)" "owner from the directory copied into"

  # out: a directory into a directory, a file under a new name, the whole volume
  out=$(here files cp xfer:/in "$d/out" 2>&1) || fail "cp out: $out"
  assert_contains "$out" "Copied xfer:/in on peer1 to $d/out/in"
  assert_eq deep "$(cat "$d/out/in/sub dir/b c.txt")"
  assert_eq a.txt "$(readlink "$d/out/in/link")"
  here files cp xfer:/in/a.txt "$d/out/copy.txt" >/dev/null || fail "cp out, one file"
  assert_eq "v2 640" "$(cat "$d/out/copy.txt") $(stat -c %a "$d/out/copy.txt")"
  (DIR="$d/out" here -a "$PEER_APP" files cp xfer:/ . >/dev/null) || fail "cp out, the volume"
  assert_eq v2 "$(cat "$d/out/xfer/in/a.txt")" "/ comes under the volume's name"

  # what can't work says so, and changes nothing
  out=$(here files cp "$d/nope" xfer:/ 2>&1) && fail "a missing local file was copied"
  assert_contains "$out" "doesn't exist (on this host: here)"
  out=$(here files cp xfer:/nope "$d/out" 2>&1) && fail "a missing path in the volume was copied"
  assert_contains "$out" "/nope: no such file or directory in the volume"
  [[ ! -e $d/out/nope ]] || fail "something was written for a failed copy"
  if (($(id -u) != 0)); then
    echo hidden >"$d/in/sub dir/secret"; chmod 000 "$d/in/sub dir/secret"
    out=$(here files cp "$d/in" xfer:/again 2>&1) && fail "an unreadable file was sent"
    assert_contains "$out" "can't be read"
    assert_eq none "$(entry / again)" "nothing reached the volume"
    rm -f "$d/in/sub dir/secret"
  fi
  out=$(here files cp "$d/in" "$d/out" 2>&1) && fail "a copy without a volume worked"
  assert_contains "$out" "one side must be VOL:PATH"
  # nothing is left behind on either host
  assert_eq "" "$(find "$d" "$R/peer1-state" \( -name '.flk-cp-*' -o -name '.flk-receive-*' -o -name '.flk-send-*' \))" "leftovers"
  /usr/sbin/e2fsck -fn "$(peer -a "$PEER_APP" volumes list --json | json_get 0.path)" >/dev/null 2>&1 || fail "the volume isn't clean"
  peer -a "$PEER_APP" volumes destroy xfer --yes >/dev/null 2>&1 || true
}

# volumes restore --from FILE for an app on a peer: the file is on this
# host and crosses as a tar stream (the hidden `volumes receive` there).
test_restore_from_a_file_on_this_host() {
  local d="$R/rfrom" out img
  mkdir -p "$d/seed"; echo kept >"$d/seed/a.txt"
  peer -a "$PEER_APP" volumes create rsrc --size 1 --from-dir "$d/seed" >/dev/null || fail "volumes create on the peer"
  img=$(peer -a "$PEER_APP" volumes list --json | ruby -rjson -e 'puts JSON.parse($stdin.read).find { _1["name"] == "rsrc" }["path"]')
  cp --sparse=always "$img" "$d/world.ext4"
  peer -a "$PEER_APP" volumes destroy rsrc >/dev/null 2>&1
  peer -a "$PEER_APP" volumes create rdst --size 1 >/dev/null || fail "volumes create on the peer"

  out=$(here volumes restore rdst --from "$d/world.ext4" 2>&1) || fail "restore --from: $out"
  assert_contains "$out" "==> Sending $d/world.ext4"
  assert_contains "$out" "==> Restoring rdst from here:$d/world.ext4"
  assert_contains "$out" "The previous image is kept"
  assert_eq kept "$(here files cat rdst:/a.txt)"
  out=$(DIR="$d" here -a "$PEER_APP" volumes restore rdst --from world.ext4 --as rnew 2>&1) || fail "restore --from --as, relative: $out"
  assert_contains "$out" "as new volume rnew"
  assert_eq kept "$(here files cat rnew:/a.txt)"
  [[ -f $d/world.ext4 ]] || fail "the file here is gone"

  out=$(here volumes restore rdst --from "$d/nope.ext4" 2>&1) && fail "a missing local file was restored"
  assert_contains "$out" "doesn't exist (on this host: here)"
  out=$(here volumes restore rdst --from "$d/seed/a.txt" 2>&1) && fail "a text file was restored"
  assert_contains "$out" "isn't an ext4 image"
  out=$(here volumes restore nosuch --from "$d/world.ext4" 2>&1) && fail "restored a volume the peer doesn't have"
  assert_contains "$out" "nosuch"
  assert_eq "" "$(find "$R/peer1-state" -name '.flk-receive-*' -o -name '*.restoring')" "leftovers"
  /usr/sbin/e2fsck -fn "$(peer -a "$PEER_APP" volumes list --json | ruby -rjson -e 'puts JSON.parse($stdin.read).find { _1["name"] == "rdst" }["path"]')" >/dev/null 2>&1 || fail "the volume isn't clean"
  for v in rdst rnew; do peer -a "$PEER_APP" volumes destroy "$v" >/dev/null 2>&1 || true; done
}

test_destroy_there_forgets_the_app_here() {
  here -H peer1 apps destroy "$PEER_APP" --yes >/dev/null 2>&1 || fail "destroy on the peer"
  assert_eq "{}" "$(tr -d ' \n' <"$HERE_HOME/remote_apps.json")"
  [[ $(peer apps list --json | tr -d ' \n') == "[]" ]] || fail "the app is still on the peer"
}

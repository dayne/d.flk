# Safer deploys: config typos warn, health checks gate the roll (a failing
# machine goes back to its previous release), releases rollback. One
# mcshadow machine; tests run in order and build on each other.
TIER=vm

setup_file() {
  stage_app mcshadow
  flk launch --no-deploy
  flk volumes create world --size 1
  flk deploy
  wait_mc 60
}

teardown_file() { destroy_app; }

release_of_machine() { flk machine list --json | json_get 0.release; }
release_field() { flk releases --json | ruby -rjson -e 'r = JSON.parse($stdin.read).find { _1["version"] == ARGV[0].to_i }
  v = r && r[ARGV[1]]; puts v.is_a?(String) ? v : JSON.generate(v)' "$1" "$2"; }
current_release() { flk releases --json | ruby -rjson -e 'puts JSON.parse($stdin.read).find { _1["current"] }["version"]'; }
set_checks() { sed -i '/^\[checks/,$d' "$APP_DIR/flk.toml"; toml_append "$@"; } # replace the [checks] tables (they're last)

test_typo_in_config_warns() {
  sed -i '1i kill_timout = 60' "$APP_DIR/flk.toml"
  local out; out=$(flk config show)
  assert_contains "$(json_get warnings <<<"$out")" "kill_timout (did you mean kill_timeout?)"
  sed -i '1d' "$APP_DIR/flk.toml"
  assert_eq "[]" "$(flk config show | json_get warnings)" "no warnings once fixed"
}

test_failing_check_rolls_the_machine_back() {
  set_checks '' '[checks.never]' '  type = "tcp"' '  port = 9' '  grace_period = "4s"'
  local out
  out=$(flk deploy 2>&1) && fail "deploy passed a check nothing answers"
  assert_contains "$out" "v2 failed its health checks"
  assert_contains "$out" "is back on v1"
  assert_contains "$(tail -n 1 <<<"$out")" "Next: flk logs -i $(machine_id) --no-tail" "next step after a failed check"
  assert_eq 1 "$(release_of_machine)" "machine release after the failed deploy"
  # gamebus #2: the roll's stop is the deploy's; going back is a rollback
  assert_eq "deploy rollback" "$(ev_field machine.updated reason) $(ev_field machine.rolled_back reason)" "why"
  assert_eq rollback "$(ev_field machine.stopped reason)" "the newest stop: taking the failed release down"
  assert_eq failed "$(release_field 2 status)" "v2 status"
  assert_eq 1 "$(current_release)" "current release"
  wait_mc 60
  assert_contains "$(flk releases)" "failed: check never"
}

test_events_of_a_failed_deploy() {
  local ev; ev=$(flk events --json | ruby -rjson -e '$stdin.each_line { e = JSON.parse(_1); puts "#{e["type"]} v#{e["release"]} #{e["detail"]}" }')
  local t
  for t in "deploy.started v2" "check.failed v2 never" "machine.rolled_back v1" "deploy.failed v2" "deploy.succeeded v1" "machine.created v1"; do
    assert_contains "$ev" "$t" "events"
  done
}

test_no_rollback_leaves_the_machine_for_debugging() {
  local out
  out=$(flk deploy --no-rollback 2>&1) && fail "deploy passed a failing check"
  assert_contains "$out" "was left on v3"
  assert_eq 3 "$(release_of_machine)" "machine stays on the failed release"
  assert_eq 1 "$(current_release)" "current release is still v1"
  out=$(flk context --json --no-host | json_get next_steps)
  assert_contains "$out" "is on v3, which failed its health checks (left by --no-rollback)"
  assert_contains "$out" "flk releases rollback v1"
  [[ $out == *"older release"* ]] && fail "context calls the failed release older: $out"
  true
}

test_passing_checks_deploy() {
  set_checks '' '[checks.done]' '  type = "log"' '  match = "Done \\("' \
    '' '[checks.port]' '  type = "tcp"' '  port = 25565' '  grace_period = "30s"'
  local out
  out=$(flk deploy 2>&1) || fail "deploy with passing checks failed: $out"
  assert_contains "$out" "check done (log"
  assert_contains "$out" "check port (tcp :25565"
  assert_eq 4 "$(release_of_machine)" "machine release"
  assert_eq 4 "$(current_release)" "current release"
  wait_mc 60
}

test_rollback_brings_back_image_and_config() {
  toml_set 'MOTD' 'MOTD = "rolled forward"'
  flk deploy >/dev/null 2>&1 || fail "deploy v5 failed"
  wait_mc 60
  assert_eq "rolled forward" "$(mcq description.text)" "v5 config"
  local out
  out=$(flk releases rollback 2>&1) || fail "rollback failed: $out"
  assert_contains "$out" "rollback to v4"
  assert_eq 6 "$(release_of_machine)" "rollback makes a new release"
  assert_eq 4 "$(release_field 6 rollback_of)" "rollback_of"
  wait_mc 60
  assert_eq "flk shadow server" "$(mcq description.text)" "v4's config is back"
}

test_rollback_refuses_pruned_and_failed_releases() {
  local out
  out=$(flk releases rollback v1 2>&1) && fail "rolled back to a pruned image"
  assert_contains "$out" "image was pruned"
  out=$(flk releases rollback v2 2>&1) && fail "rolled back to a failed release"
  assert_contains "$out" "failed its health checks"
  out=$(flk releases rollback v6 2>&1) && fail "rolled back to the current release"
  assert_contains "$out" "already the current release"
}

# after deploy --no-rollback, plain rollback goes back to the last good
# release (the current one), not the one before it
test_rollback_after_no_rollback_returns_to_current() {
  set_checks '' '[checks.never]' '  type = "tcp"' '  port = 9' '  grace_period = "4s"'
  flk deploy --no-rollback >/dev/null 2>&1 && fail "deploy passed a check nothing answers"
  assert_eq 7 "$(release_of_machine)" "left on the failed release"
  local out
  out=$(flk releases rollback 2>&1) || fail "rollback failed: $out"
  assert_contains "$out" "rollback to v6"
  assert_eq 8 "$(release_of_machine)" "rollback release"
  assert_eq 6 "$(release_field 8 rollback_of)" "rollback_of the last good release"
  wait_mc 60
}

# flk's exec and udp checks (M6): a command in the guest, a datagram that
# gets a reply. mcshadow answers A2S_INFO on its port over udp.
A2S='FFFFFFFF54536F7572636520456E67696E6520517565727900'

test_exec_and_udp_checks_pass() {
  set_checks '' '[checks.world]' '  type = "exec"' '  command = "test -f /data/world/level.json"' \
    '' '[checks.query]' '  type = "udp"' '  port = 25565' "  send_hex = \"$A2S\"" '  expect = '"'"'\A\xFF\xFF\xFF\xFFI'"'"''
  local out
  out=$(flk deploy 2>&1) || fail "deploy with passing exec and udp checks failed: $out"
  assert_contains "$out" "check world (exec sh -c"
  assert_contains "$out" "check query (udp :25565"
  assert_contains "$(flk events --json -n 20)" "query (udp :25565) in"
}

test_failing_exec_check_says_why() {
  set_checks '' '[checks.world]' '  type = "exec"' '  command = "echo no world here; exit 3"' '  grace_period = "3s"'
  local out before; before=$(release_of_machine)
  out=$(flk deploy 2>&1) && fail "deploy passed an exec check that exits 3"
  assert_contains "$out" "check world (exec sh -c"
  assert_contains "$out" "last try: exit 3: no world here"
  assert_eq "$before" "$(release_of_machine)" "the machine went back"
}

test_udp_check_without_a_reply_fails() {
  set_checks '' '[checks.query]' '  type = "udp"' '  port = 25565' '  send = "hello"' '  timeout = 1' '  grace_period = "3s"'
  local out
  out=$(flk deploy 2>&1) && fail "deploy passed a udp check nothing replies to"
  assert_contains "$out" "last try: no reply within 1s"
  set_checks '' '[checks.closed]' '  type = "udp"' '  port = 9' '  send = "x"' '  grace_period = "3s"'
  out=$(flk deploy 2>&1) && fail "deploy passed a udp check on a closed port"
  assert_contains "$out" "port 9/udp is closed"
  wait_mc 60
}

test_preflight_stops_the_deploy_before_the_build() {
  set_checks '' '[deploy]' '  preflight = "echo checking $FLK_APP v$FLK_RELEASE in $(basename $PWD); echo stale pin >&2; exit 4"'
  local out n; n=$(flk releases --json | ruby -rjson -e 'puts JSON.parse($stdin.read).size')
  out=$(flk deploy 2>&1) && fail "deploy went on after a failing preflight"
  assert_contains "$out" "checking $APP v$((n + 1)) in $(basename "$APP_DIR")" "preflight env and directory"
  assert_contains "$out" "preflight failed (exit 4): stale pin"
  assert_contains "$out" "preflight failed; machines unchanged"
  assert_contains "$out" "flk deploy --no-preflight"
  [[ $out != *"Building"* ]] || fail "the deploy built after a failing preflight: $out"
  assert_eq "$n" "$(flk releases --json | ruby -rjson -e 'puts JSON.parse($stdin.read).size')" "no release recorded"
  assert_contains "$(flk events --json -n 5)" "preflight failed; machines unchanged"
  out=$(flk deploy --no-preflight 2>&1) || fail "deploy --no-preflight failed: $out"
  assert_contains "$out" "Skipping [deploy] preflight (--no-preflight)"
  wait_mc 60
}

# [deploy] before_roll: after the build, before the first machine. The
# preflight passes and leaves a flag, as a player joining during a long
# build would (../spaceengineers.flk BUGS.flk.md #3).
test_before_roll_stops_the_deploy_after_the_build() {
  set_checks '' '[deploy]' '  preflight = "touch players"' \
    '  before_roll = "echo roll $FLK_APP v$FLK_RELEASE $FLK_IMAGE in $(basename $PWD); test ! -e players || { echo 1 player on >&2; exit 3; }"'
  local out n pid rel; n=$(flk releases --json | ruby -rjson -e 'puts JSON.parse($stdin.read).size')
  pid=$(flk machine list --json | json_get 0.pid); rel=$(release_of_machine)
  out=$(flk deploy 2>&1) && fail "deploy went on after a failing before_roll"
  assert_contains "$out" "Converting image to rootfs" "the build came first"
  assert_contains "$out" "roll $APP v$((n + 1)) flk.local/$APP:v$((n + 1)) in $(basename "$APP_DIR")" "before_roll env and directory"
  assert_contains "$out" "before_roll failed (exit 3): 1 player on"
  assert_contains "$out" "before_roll failed; machines unchanged (still on v$rel); the image was built and is kept"
  assert_contains "$out" "flk deploy --no-before-roll"
  [[ $out != *"stopping"* ]] || fail "the deploy stopped a machine after a failing before_roll: $out"
  assert_eq "$pid" "$(flk machine list --json | json_get 0.pid)" "the machine was never stopped"
  assert_eq "$n" "$(flk releases --json | ruby -rjson -e 'puts JSON.parse($stdin.read).size')" "no release recorded"
  [[ ! -e $FLK_HOME/apps/$APP/images/v$((n + 1)).ext4 ]] || fail "the rootfs of the release that wasn't made is still there"
  local tags; tags=$(flk images list --json | ruby -rjson -e 'puts JSON.parse($stdin.read).select { _1["repo"].end_with?("/" + ARGV[0]) }.map { _1["tag"] }.join(" ")' "$APP")
  assert_contains " $tags " " build " "the image is kept as the app's flk build"
  [[ " $tags " != *" v$((n + 1)) "* ]] || fail "the release tag stayed: $tags"
  assert_contains "$(flk events --json -n 5)" "before_roll failed; machines unchanged"

  rm "$APP_DIR/players"
  sed -i 's/preflight = "touch players"/preflight = "true"/' "$APP_DIR/flk.toml"
  out=$(flk deploy 2>&1) || fail "deploy failed with a passing before_roll: $out"
  assert_contains "$out" "==> Before the roll: echo roll"
  assert_eq "$((n + 1))" "$(release_of_machine)" "the machine is on the new release"
  wait_mc 60
  sed -i 's/test ! -e players/false/' "$APP_DIR/flk.toml"
  out=$(flk deploy --no-before-roll 2>&1) || fail "deploy --no-before-roll failed: $out"
  assert_contains "$out" "Skipping [deploy] before_roll (--no-before-roll)"
  wait_mc 60
}

# m.gamebus BUGS.flk.md #5: commands of the place the deploy is typed at,
# around the whole of it. local_after runs however it ended, and says how.
test_local_hooks_run_around_the_deploy() {
  local out log="$APP_DIR/local-hooks.log" rel; rel=$(release_of_machine)
  toml_append '  local_before = "echo before $FLK_APP on $FLK_DEPLOY_HOST v$FLK_RELEASE in $(basename $PWD) >> local-hooks.log"' \
    '  local_after = "echo after $FLK_DEPLOY_RESULT v$FLK_RELEASE >> local-hooks.log; echo told the hub"'
  # before_roll is `false` here: the deploy fails after its build
  out=$(flk deploy 2>&1) && fail "deploy passed a failing before_roll"
  assert_contains "$out" "==> Before the deploy, here: echo before"
  assert_contains "$out" "==> After the deploy, here: echo after"
  assert_contains "$out" "told the hub"
  assert_eq "before $APP on $(flk version --json | json_get host) v$rel in $(basename "$APP_DIR")"$'\n'"after failed v$rel" "$(cat "$log")" "a failed deploy"
  : >"$log"
  out=$(flk deploy --no-before-roll 2>&1) || fail "deploy failed: $out"
  assert_eq "before $APP on $(flk version --json | json_get host) v$rel in $(basename "$APP_DIR")"$'\n'"after succeeded v$((rel + 1))" "$(cat "$log")" "a deploy that went through"
  wait_mc 60
  # skipped when asked
  : >"$log"
  out=$(flk deploy --no-before-roll --no-local-hooks 2>&1) || fail "deploy failed: $out"
  assert_contains "$out" "Skipping [deploy] local_before and local_after (--no-local-hooks)"
  assert_eq "" "$(cat "$log")" "--no-local-hooks"
  wait_mc 60
  # local_before says no: nothing starts, and there is no "after"
  sed -i 's/^  local_before = .*/  local_before = "echo maintenance window is closed; exit 4"/' "$APP_DIR/flk.toml"
  rel=$(release_of_machine)
  out=$(flk deploy --no-before-roll 2>&1) && fail "deploy went on after a failing local_before"
  assert_contains "$out" "local_before failed (exit 4): maintenance window is closed"
  assert_contains "$out" "The deploy didn't start: nothing was sent, built or changed."
  assert_eq "" "$(cat "$log")" "no local_after when the deploy never started"
  assert_eq "$rel" "$(release_of_machine)" "the machine is untouched"
  assert_eq "echo maintenance window is closed; exit 4" "$(flk config show | json_get local_before)" "config show"
}

# A check that restarts its machine (on_failure = "restart"): the
# scheduled run restarts it after `failures` failed runs in a row, three
# times at most, then gives up until the check passes. One mcshadow
# machine; tests run in order. The check fails while /data/sick exists
# (on the volume, so a restart doesn't cure it).
TIER=vm

export FLK_HOST_CONFIG="$WORK/host-50-$RUN_ID.toml"
TOLD="$WORK/told-50-$RUN_ID"

setup_file() {
  stage_app mcshadow
  toml_append '' '[checks.well]' '  type = "exec"' '  command = "test ! -e /data/sick"' '  interval = "1m"' \
    '  grace_period = "20s"' '  on_failure = "restart"' '  failures = 2'
  printf 'notify = '"'"'echo "$FLK_EVENT $FLK_APP" >>%s'"'"'\n' "$TOLD" >"$FLK_HOST_CONFIG"
  flk launch --no-deploy
  touch "$FLK_HOME/apps/$APP/no-timer" # the host's own flk-check.timer would restart the machine too
  flk volumes create world --size 1
  flk deploy
  wait_mc 60
}

teardown_file() { destroy_app; rm -f "$FLK_HOST_CONFIG" "$TOLD"; }

check_field() { flk status --json | json_get "machines.0.checks.well.$1"; }
event_count() { flk events --json -n 500 | grep -c "\"type\":\"$1\"" || true; }
boot_id() { flk machine status "$(machine_id)" | grep -o '"started_at": *"[^"]*"'; }
due() { flk check --due --json 2>/dev/null || true; }
action() { ruby -rjson -e 'puts JSON.parse($stdin.read).map { _1["action"] || "-" }.join(",")'; }
past_grace() { sleep 21; }

test_status_shows_the_key() {
  assert_eq "restart 2 0 0 false" "$(check_field on_failure) $(check_field failures) $(check_field failed_runs) $(check_field restarts) $(check_field gave_up)"
  assert_contains "$(flk status)" "restarts the machine after 2 failed runs"
}

test_a_run_by_hand_restarts_nothing() {
  local boot; boot=$(boot_id)
  flk exec --user root -- touch /data/sick
  flk check >/dev/null 2>&1 || true; flk check >/dev/null 2>&1 || true; flk check >/dev/null 2>&1 || true
  assert_eq 3 "$(check_field failed_runs)" "failed runs are counted"
  assert_eq "$boot" "$(boot_id)" "flk check by hand restarted the machine"
  assert_eq 0 "$(event_count check.restart)"
}

test_the_scheduled_run_restarts_it() {
  local boot out; boot=$(boot_id)
  out=$(due)
  assert_eq restarted "$(action <<<"$out")" "the row says what was done: $out"
  [[ $(boot_id) != "$boot" ]] || fail "the machine wasn't restarted"
  assert_eq 1 "$(event_count check.restart)"
  assert_contains "$(flk events --json -n 20 | grep '"type":"machine.started"' | tail -1)" '"reason":"check"'
  assert_eq 1 "$(check_field restarts)" "restarts in status"
  wait_mc 60
}

test_it_gives_up_after_three() {
  local i boot out
  for i in 2 3; do
    past_grace; boot=$(boot_id)
    assert_eq "-" "$(due | action)" "restart $i: the first failed run of a boot only counts"
    out=$(due)
    assert_eq restarted "$(action <<<"$out")" "restart $i: $out"
    [[ $(boot_id) != "$boot" ]] || fail "restart $i didn't happen"
  done
  assert_eq 3 "$(event_count check.restart)"
  past_grace; boot=$(boot_id)
  due >/dev/null
  assert_eq gave_up "$(due | action)" "after three restarts"
  assert_eq "-" "$(due | action)" "said once"
  assert_eq "$boot" "$(boot_id)" "the machine is left running"
  assert_eq 1 "$(event_count check.gave_up)"
  assert_eq 3 "$(event_count check.restart)"
  assert_eq "3 true" "$(check_field restarts) $(check_field gave_up)"
  assert_contains "$(flk status)" "still failing after 3 restarts: left running"
  assert_contains "$(flk context --no-host)" "flk restarted the machine 3 times and stopped restarting it"
}

test_a_pass_starts_over() {
  flk exec --user root -- rm /data/sick
  assert_eq "-" "$(due | action)"
  assert_eq "true 0 false" "$(check_field ok) $(check_field restarts) $(check_field gave_up)"
}

test_the_notify_command_heard_it() {
  wait_until 5 grep -q "check.recovered $APP" "$TOLD" || fail "check.recovered wasn't told: $(cat "$TOLD")"
  assert_eq 3 "$(grep -c "check.restart $APP" "$TOLD")" "restarts told"
  assert_eq 1 "$(grep -c "check.gave_up $APP" "$TOLD")" "giving up told"
  grep -q "check.failed $APP" "$TOLD" || fail "check.failed wasn't told"
  ! grep -q "machine.started" "$TOLD" || fail "machine.started was told by default"
}

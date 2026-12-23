# Two watches: a restart loop (the policy brought a machine back 3 times
# within an hour: machine.restart_loop, and it goes on), and memory in
# the guest ([checks] type = "memory": how full, and kills for memory).
TIER=vm

setup_file() {
  stage_app hello
  flk launch --no-deploy
}

teardown_file() { destroy_app; }

# set_app CMD [TOML LINES...]: replace what follows [experimental] and deploy
set_app() {
  local cmd=$1; shift
  sed -i '/^\[experimental\]/,$d' "$APP_DIR/flk.toml"
  toml_append '[experimental]' "  cmd = [\"sh\", \"-c\", \"$cmd\"]" '[[restart]]' '  policy = "on-failure"' '  retries = 10' "$@"
  flk deploy
}
loop_field() { flk status --json | json_get "machines.0.restart_loop$1"; }
events_of() { flk events --json -n 500 | grep -c "\"type\":\"$1\"" || true; }
check_rc() { local rc=0; flk check >"$WORK/check.out" 2>&1 || rc=$?; echo "$rc"; }

# Exits with 3 on its first three boots (the count is kept on its root
# disk), then stays up: three restarts by the policy, within a minute.
test_three_restarts_within_the_hour_are_a_loop() {
  set_app 'n=$(cat /c 2>/dev/null || echo 0); echo $((n+1)) >/c; sync; [ $n -ge 3 ] && exec sleep 600; exit 3' >/dev/null
  wait_until 90 log_has "restart 3 of 10" || fail "no third restart"
  wait_until 30 eval '[[ $(events_of machine.restart_loop) == 1 ]]' || fail "no machine.restart_loop event: $(flk events -n 20)"
  assert_contains "$(flk events --json -n 500 | grep restart_loop)" "restarted 3 times within an hour by its restart policy (last exit status 3)"
  wait_until 30 eval '[[ $(machine_state) == started ]]' || fail "not running after the third restart"
  assert_eq 3 "$(loop_field .restarts)" "restart_loop in status --json"
  assert_contains "$(flk context --no-host)" "keeps falling over: its restart policy brought it back 3 times within an hour"
  assert_eq 0 "$(events_of machine.gave_up)" "nothing gave up"
  # a person starting it ends the loop
  flk machine restart "$(machine_id)" >/dev/null
  assert_eq null "$(loop_field "")" "restart_loop after a restart by hand"
  [[ $(flk context --no-host) != *"keeps falling over"* ]] || fail "context still names the loop"
}

test_memory_check_measures_the_guest() {
  set_app 'echo up; exec sleep 600' '' '[checks.mem]' '  type = "memory"' '  max_percent = 99' '  grace_period = "20s"' '  interval = "1m"' >/dev/null ||
    fail "deploy with a memory check"
  assert_contains "$(flk status)" "memory under 99%"
  assert_eq true "$(flk status --json | json_get machines.0.checks.mem.ok)" "passes after the deploy"
  # the kernel kills a process for memory: one failing run, then it passes
  flk exec -- sh -c 'tail /dev/zero' >/dev/null 2>&1 || true
  assert_eq 2 "$(check_rc)" "flk check after a kill for memory: $(cat "$WORK/check.out")"
  assert_contains "$(flk status --json | json_get machines.0.checks.mem.detail)" "the kernel killed a process for memory"
  assert_eq 0 "$(check_rc)" "the next run passes: $(cat "$WORK/check.out")"
  # a limit it is over already: the deploy's check fails and says how full
  local out; out=$(set_app 'echo up; exec sleep 600' '' '[checks.mem]' '  type = "memory"' '  max_percent = 1' '  grace_period = "5s"' 2>&1) && fail "a 1% limit passed"
  assert_contains "$out" "in use (limit 1%)"
}

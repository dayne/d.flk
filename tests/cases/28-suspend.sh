# Machine snapshots (docs/snapshot-design.md): suspend writes memory to
# disk and ends the process; start goes on from there. One mcshadow
# machine with a volume. Tests run in order.
TIER=vm

setup_file() {
  stage_app mcshadow
  flk launch --no-deploy
  flk volumes create world --size 1
  flk deploy
  wait_mc 60
}

teardown_file() { destroy_app; }

mdir() { echo "$FLK_HOME/apps/$APP/machines/$(machine_id)"; }
mjson() { flk machine list --json | json_get "0.$1"; }
guest_epoch() { flk exec -- date +%s; }
suspend() { flk machine suspend "$(machine_id)"; }

test_suspend_ends_the_process_and_keeps_memory_on_disk() {
  local m out; m=$(machine_id)
  out=$(flk machine suspend "$m") || fail "suspend failed: $out"
  assert_contains "$out" "suspended"
  assert_contains "$out" "Next: flk machine start $m"
  assert_eq suspended "$(machine_state)"
  assert_eq suspended "$(mjson desired_state)"
  assert_eq null "$(mjson pid)" "no process"
  [[ ! -e $(mdir)/pid && ! -e $(mdir)/fc.sock ]] || fail "pid file or socket left"
  assert_eq true "$(mjson snapshot.fits)"
  assert_eq $((512 * 1024 * 1024)) "$(mjson snapshot.apparent_bytes)" "the memory file is memory_mb"
  (( $(mjson snapshot.bytes) < 512 * 1024 * 1024 )) || fail "no holes were dug: $(mjson snapshot.bytes)"
  assert_eq 600 "$(stat -c %a "$(mdir)/snapshot/mem")" "memory is private"
  assert_contains "$(flk machine list)" "suspended"
  assert_eq suspend "$(ev_field machine.suspended reason)"
  [[ -n $(ev_field machine.suspended bytes) ]] || fail "machine.suspended has no bytes"
  ! flk events --json -n 5 | grep -q machine.exited || fail "a suspend looked like an exit"
}

test_start_goes_on_from_the_snapshot() {
  local m boots up out t0 host; m=$(machine_id)
  flk machine start "$m" >/dev/null; wait_mc 20 # a round trip, to know uptime and boots before
  boots=$(mcq flk.boots); up=$(mcq flk.uptime)
  suspend >/dev/null || fail "suspend failed"
  sleep 4
  t0=$(date +%s%N)
  out=$(flk machine start "$m") || fail "start failed: $out"
  assert_contains "$out" "resumed from its snapshot"
  wait_mc 5
  (( ($(date +%s%N) - t0) / 1000000 < 5000 )) || fail "the resume took over 5s"
  assert_eq started "$(machine_state)"
  assert_eq "$boots" "$(mcq flk.boots)" "no new boot"
  ruby -e 'exit(ARGV[1].to_f >= ARGV[0].to_f + 4 ? 0 : 1)' "$up" "$(mcq flk.uptime)" || fail "the app's memory didn't survive, or its clock stood still: uptime $up -> $(mcq flk.uptime)"
  host=$(date +%s)
  (( $(guest_epoch) - host >= -1 && $(guest_epoch) - host <= 2 )) || fail "guest clock is off: $(guest_epoch) vs $host"
  [[ ! -e $(mdir)/snapshot ]] || fail "a used snapshot was kept"
  assert_eq null "$(mjson snapshot)" "no snapshot in JSON"
  [[ -n $(mjson resumed_at) ]] || fail "no resumed_at"
  assert_eq snapshot "$(ev_field machine.resumed from)"
  assert_eq start "$(ev_field machine.resumed reason)"
  assert_contains "$(console_log)" "--- flk: resuming $m"
  # the volume went through it whole
  flk exec -- sh -c 'echo after > /data/after.txt && sync' || fail "can't write the volume after a resume"
  flk machine stop "$m" >/dev/null
  /usr/sbin/e2fsck -fn "$(flk volumes list --json | json_get 0.path)" >/dev/null 2>&1 || fail "the volume isn't clean after suspend, resume and stop"
  flk machine start "$m" >/dev/null; wait_mc 60
}

test_stop_resumes_then_stops_gracefully() {
  local m saves; m=$(machine_id); saves=$(mcq flk.saves)
  suspend >/dev/null || fail "suspend failed"
  flk machine stop "$m" >/dev/null || fail "stop of a suspended machine failed"
  assert_eq stopped "$(machine_state)"
  assert_contains "$(console_log | tail -20)" "Saved the game" "the app shut down by itself"
  flk machine start "$m" >/dev/null; wait_mc 60
  assert_eq $((saves + 1)) "$(mcq flk.saves)" "the world was saved once more: nothing in memory was lost"
}

test_a_snapshot_that_no_longer_fits_is_never_dropped_quietly() {
  local m out vol; m=$(machine_id)
  suspend >/dev/null || fail "suspend failed"
  vol=$(flk volumes list --json | json_get 0.path)
  out=$(flk files mkdir world:/behind 2>&1) && fail "wrote a volume under a suspended machine"
  assert_contains "$out" "is suspended with world"
  out=$(flk machine extend "$m" --size 2 2>&1) && fail "grew a suspended machine's root disk"
  assert_contains "$out" "is suspended"
  touch "$vol" # behind flk's back
  assert_eq false "$(mjson snapshot.fits)"
  out=$(flk machine start "$m" 2>&1) && fail "loaded a snapshot whose disk changed"
  assert_contains "$out" "was written since the snapshot"
  assert_contains "$out" "--cold"
  assert_eq suspended "$(machine_state)" "still suspended"
  out=$(flk machine stop "$m" 2>&1) && fail "stopped (dropped) a snapshot that doesn't fit"
  out=$(flk machine start "$m" --cold) || fail "--cold failed: $out"
  assert_contains "$out" "snapshot dropped"
  wait_mc 60
  [[ ! -e $(mdir)/snapshot ]] || fail "--cold kept the snapshot"
  assert_contains "$(flk events --json -n 3 | grep machine.started)" "snapshot dropped"
}

test_suspend_refuses_and_the_machine_runs_on() {
  local m out up; m=$(machine_id); up=$(mcq flk.uptime)
  flk machine stop "$m" >/dev/null
  out=$(flk machine suspend "$m" 2>&1) && fail "suspended a stopped machine"
  assert_contains "$out" "it isn't running"
  flk machine start "$m" >/dev/null; wait_mc 60
}

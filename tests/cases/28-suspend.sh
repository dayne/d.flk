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

# stop-all and resume: what flk's units run when the host goes down and
# comes up, and when needrestart restarts flk-tmux.service.
test_stop_all_suspends_on_request_and_resume_goes_on() {
  local m boots out; m=$(machine_id); boots=$(mcq flk.boots)
  out=$(flk -a "$APP" stop-all) || fail "stop-all failed: $out"
  assert_contains "$out" "] stopped" "without the key, a stop"
  assert_eq stopped "$(machine_state)"
  flk -a "$APP" resume >/dev/null; wait_mc 60
  assert_eq $((boots + 1)) "$(mcq flk.boots)" "a stop and a boot"

  out=$(flk -a "$APP" stop-all --suspend) || fail "stop-all --suspend failed: $out"
  assert_contains "$out" "] suspended"
  assert_eq suspended "$(machine_state)"
  assert_eq started "$(mjson desired_state)" "to be brought back"
  assert_eq stop-all "$(ev_field machine.suspended reason)"
  out=$(flk -a "$APP" resume) || fail "resume failed: $out"
  assert_contains "$out" "resumed from its snapshot"
  wait_mc 5
  assert_eq $((boots + 1)) "$(mcq flk.boots)" "no boot"
  assert_eq resume "$(ev_field machine.resumed reason)"
}

test_on_host_stop_suspend_in_flk_toml() {
  local out boots
  toml_append '' '[flk]' '  on_host_stop = "bogus"'
  out=$(flk deploy 2>&1) && fail "took on_host_stop = bogus"
  assert_contains "$out" 'must be "stop" or "suspend"'
  sed -i 's/on_host_stop = "bogus"/on_host_stop = "suspend"/' "$APP_DIR/flk.toml"
  flk deploy >/dev/null || fail "deploy failed"; wait_mc 60
  boots=$(mcq flk.boots)
  out=$(flk -a "$APP" stop-all) || fail "stop-all failed: $out"
  assert_contains "$out" "] suspended"
  # a snapshot that can't be used when the host comes up: it stays
  # suspended, and says so; nobody chose to lose its memory
  touch "$(flk volumes list --json | json_get 0.path)"
  out=$(flk -a "$APP" resume 2>&1) && fail "resume passed with a snapshot that doesn't fit"
  assert_contains "$out" "stays suspended"
  assert_eq suspended "$(machine_state)"
  assert_contains "$(ev_field machine.resume_failed detail)" "was written since the snapshot"
  flk machine start "$(machine_id)" --cold >/dev/null || fail "--cold failed"; wait_mc 60
  # and the usual way
  flk -a "$APP" stop-all >/dev/null || fail "stop-all failed"
  out=$(flk -a "$APP" resume) || fail "resume failed: $out"
  assert_contains "$out" "resumed from its snapshot"
  wait_mc 5
  assert_eq $((boots + 1)) "$(mcq flk.boots)" "one boot (the cold one) since the deploy"
}

# deploy, secrets set and destroy meet a suspended machine: resumed, stopped
# gracefully (its world saved), then their own work.
# What the host's own commands make of a suspended machine.
test_host_commands_know_a_suspended_machine() {
  local m out vol before; m=$(machine_id)
  before=$(flk disk --json | json_get totals.snapshots.bytes)
  suspend >/dev/null || fail "suspend failed"
  (( $(flk disk --json | json_get totals.snapshots.bytes) > before )) || fail "flk disk doesn't count the snapshot"
  assert_contains "$(flk disk)" "SNAPSHOTS"
  # A new Firecracker couldn't load it. The made-up version makes a
  # download fail, should the refusal ever be missing.
  out=$(FC_VERSION=v0.0.0-flkt flk setup 2>&1) && fail "flk setup ran with a machine suspended"
  assert_contains "$out" "suspended"
  assert_contains "$out" "$m"
  assert_contains "$out" "flk resume"
  ! flk doctor --json | grep -q "snapshot:$m" || fail "doctor warns about a snapshot that fits"
  vol=$(flk volumes list --json | json_get 0.path)
  touch "$vol"
  out=$(flk doctor 2>&1)
  assert_contains "$out" "machine $m is suspended and its snapshot can't be loaded"
  assert_contains "$out" "machine start $m --cold"
  flk machine start "$m" --cold >/dev/null || fail "--cold failed"
  wait_mc 60
}

# A resumed machine still holds its (deleted) memory file until it stops.
test_disk_counts_what_a_resumed_machine_holds() {
  local m; m=$(machine_id)
  suspend >/dev/null || fail "suspend failed"
  flk machine start "$m" >/dev/null || fail "start failed"
  wait_mc 5
  [[ ! -e $(mdir)/snapshot ]] || fail "the snapshot's files are still there"
  (( $(flk disk --json | ruby -rjson -e 'puts JSON.parse($stdin.read)["apps"].find { _1["app"] == ARGV[0] }["snapshots"]["bytes"]' "$APP") > 0 )) ||
    fail "flk disk doesn't count the held memory file"
  flk machine restart "$m" >/dev/null; wait_mc 60
  assert_eq 0 "$(flk disk --json | ruby -rjson -e 'puts JSON.parse($stdin.read)["apps"].find { _1["app"] == ARGV[0] }["snapshots"]["bytes"]' "$APP")" "freed by the restart"
}

# stop-all never leaves a machine running because it couldn't suspend it.
test_stop_all_falls_back_to_a_stop() {
  local m out boots; m=$(machine_id); boots=$(mcq flk.boots)
  mv "$(mdir)/v.sock" "$(mdir)/v.sock.away" # the agent can't be asked
  out=$(flk -a "$APP" stop-all --suspend 2>&1) || fail "stop-all failed: $out"
  rm -f "$(mdir)/v.sock.away"
  assert_contains "$out" "not suspended, stopping it instead"
  assert_contains "$out" "] stopped"
  assert_eq stopped "$(machine_state)"
  [[ ! -e $(mdir)/snapshot ]] || fail "a refused suspend left files"
  flk -a "$APP" resume >/dev/null; wait_mc 60
  assert_eq $((boots + 1)) "$(mcq flk.boots)" "a boot"
}

test_deploy_and_destroy_resume_first() {
  local m saves; m=$(machine_id); saves=$(mcq flk.saves)
  suspend >/dev/null || fail "suspend failed"
  flk secrets set SNAP=1 >/dev/null || fail "secrets set failed on a suspended machine"
  wait_mc 60
  assert_eq $((saves + 1)) "$(mcq flk.saves)" "secrets set: saved before the restart"
  suspend >/dev/null || fail "suspend failed"
  flk deploy >/dev/null || fail "deploy failed on a suspended machine"
  wait_mc 60
  assert_eq $((saves + 2)) "$(mcq flk.saves)" "deploy: saved before the update"
  suspend >/dev/null || fail "suspend failed"
  flk machine destroy "$m" >/dev/null || fail "destroy failed on a suspended machine"
  assert_eq 0 "$(machine_count)"
}

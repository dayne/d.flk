# [[mounts]] discard = true: the volume's drive takes discards, so a trim
# in the machine (flk volumes trim, and before a backup) gives the blocks
# of deleted files back to the image on the host. One mcshadow machine.
# Tests run in order.
TIER=vm

BK="$WORK/backups-29-$RUN_ID"

setup_file() {
  stage_app mcshadow
  flk launch --no-deploy
  flk volumes create world --size 1
  flk deploy
  wait_mc 60
  mkdir -p "$BK"
}

teardown_file() { destroy_app; rm -rf "$BK"; }

vol_path() { flk volumes list --json | json_get 0.path; }
used_mb() { du -m "$(vol_path)" | cut -f1; }
# 150MB written and deleted: blocks the image keeps until a trim
churn() { flk exec -- sh -c 'dd if=/dev/urandom of=/data/junk bs=1M count=150 2>/dev/null && sync && rm /data/junk && sync'; }

test_trim_needs_the_key() {
  local out
  out=$(flk volumes trim 2>&1) && fail "trimmed a volume without discard"
  assert_contains "$out" "no volume to trim"
  out=$(flk volumes trim world 2>&1) && fail "trimmed a volume without discard"
  assert_contains "$out" "set discard = true in its [[mounts]]"
}

test_trim_gives_deleted_blocks_back() {
  sed -i 's|^\(\s*\)destination = "/data"|&\n\1discard = true|' "$APP_DIR/flk.toml"
  assert_eq true "$(flk config show | json_get machine_config.mount_specs.0.discard)" "the key is read"
  flk deploy >/dev/null || fail "deploy with discard failed"
  wait_mc 60
  assert_eq true "$(flk machine status "$(machine_id)" | json_get config.mounts.0.discard)" "the machine's mount has it"
  local before grown out
  before=$(used_mb)
  churn || fail "couldn't write in the machine"
  grown=$(used_mb)
  (( grown >= before + 100 )) || fail "the image didn't grow with the write ($before -> $grown MB)"
  out=$(flk volumes trim) || fail "trim failed: $out"
  assert_contains "$out" "world: "
  assert_contains "$out" "given back to the host"
  (( $(used_mb) <= before + 20 )) || fail "the image didn't shrink: $before MB, $grown MB, now $(used_mb) MB"
  out=$(flk volumes trim world --json) || fail "trim --json failed: $out"
  assert_eq "world $(machine_id)" "$(json_get 0.volume <<<"$out") $(json_get 0.machine <<<"$out")"
  assert_contains "$(flk exec -- ls /data)" "world" "the data is still there"
}

test_backup_trims_first() {
  local before out
  before=$(used_mb)
  churn || fail "couldn't write in the machine"
  out=$(flk volumes backup --to "$BK" --mode pause) || fail "backup failed: $out"
  assert_contains "$out" "trim: "
  assert_contains "$out" "fsck: clean"
  (( $(used_mb) <= before + 20 )) || fail "the image wasn't trimmed by the backup: $before MB, now $(used_mb) MB"
  [[ $(flk volumes backups --to "$BK" --json | json_get 0.trimmed_bytes) -gt 100000000 ]] || fail "no trimmed_bytes in the backup's record"
  [[ $(ev_field backup.succeeded trimmed_bytes) -gt 100000000 ]] || fail "no trimmed_bytes in the event"
}

test_trim_after_a_resume() {
  local m before out; m=$(machine_id)
  before=$(used_mb)
  churn || fail "couldn't write in the machine"
  flk machine suspend "$m" >/dev/null || fail "suspend failed"
  flk machine start "$m" >/dev/null || fail "resume failed"
  out=$(flk volumes trim) || fail "trim after a resume failed: $out"
  (( $(used_mb) <= before + 20 )) || fail "no trim after a resume: $before MB, now $(used_mb) MB"
  flk machine stop "$m" >/dev/null || fail "stop failed"
  e2fsck -fn "$(vol_path)" >/dev/null 2>&1 || fail "the volume isn't clean after trims"
  out=$(flk volumes trim world 2>&1) && fail "trimmed with no machine running"
  assert_contains "$out" "no machine is running on it"
}

# Firecracker before 1.17 has no discard on a drive: the machine isn't
# started with one, and the message says what to do.
test_an_older_firecracker_is_refused() {
  local m out; m=$(machine_id)
  printf '#!/bin/sh\necho "Firecracker v1.16.0"\n' >"$WORK/old-fc-$RUN_ID"; chmod +x "$WORK/old-fc-$RUN_ID"
  out=$(FLK_FIRECRACKER="$WORK/old-fc-$RUN_ID" flk machine start "$m" 2>&1) && fail "started a discard drive on Firecracker 1.16"
  rm -f "$WORK/old-fc-$RUN_ID"
  assert_contains "$out" "discard = true needs Firecracker 1.17 or newer (this is 1.16)"
  assert_eq stopped "$(machine_state)"
}

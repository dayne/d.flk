# Volume backups: the three [flk.backup] modes, hooks, listing, pruning,
# restore and extend, on one mcshadow machine. Tests run in order.
TIER=vm

setup_file() {
  stage_app mcshadow
  toml_append '' '[flk.backup]' '  mode = "live"' \
    '  pre = ["echo pre $FLK_MACHINE >> hooks.txt", { console = "save-all", wait = "Saved the game \\(save-all\\)", timeout = 20 }]' \
    '  post = ["echo post >> hooks.txt"]' '  settle = 3'
  flk launch --no-deploy
  flk volumes create world --size 1
  flk deploy
  wait_mc 60
}

teardown_file() { destroy_app; }

# Backups go to a dir per test file; the host settings file is the test's own.
BK="$WORK/backups-$RUN_ID"
export FLK_HOST_CONFIG="$WORK/host-$RUN_ID.toml"
backups_json() { flk volumes backups --to "$BK" --json; }
backup_count() { backups_json | ruby -rjson -e 'puts JSON.parse($stdin.read).size'; }

test_backup_needs_a_destination() {
  local out
  out=$(flk volumes backup 2>&1) && fail "backed up with no destination"
  assert_contains "$out" "no backup destination"
  printf 'backup_dir = "%s"\n' "$BK/missing" >"$FLK_HOST_CONFIG"
  out=$(flk volumes backup 2>&1) && fail "backed up to a missing dir"
  assert_contains "$out" "doesn't exist"
  rm -f "$FLK_HOST_CONFIG"
}

test_live_backup_runs_hooks_and_keeps_running() {
  mkdir -p "$BK"
  local boots out; boots=$(mcq flk.boots)
  out=$(flk volumes backup --to "$BK") || fail "backup failed: $out"
  assert_contains "$out" "mode live"
  assert_contains "$out" "Saved the game (save-all)" "console hook waited for the save"
  [[ $out == *"fsck: clean"* ]] ||
    fail "a live copy of a healthy volume isn't clean: $out $(cat "$(backups_json | json_get 0.path | sed 's/\.ext4$/.fsck.log/')")"
  assert_eq "pre $(machine_id)"$'\n'"post" "$(cat "$APP_DIR/hooks.txt")" "hooks ran in order, in the app dir"
  assert_eq "$boots" "$(mcq flk.boots)" "machine kept running"
  assert_eq 1 "$(mcq flk.console_saves)" "save-all reached the app"
  assert_eq 1 "$(backup_count)" "backups"
}

test_backup_is_a_consistent_image() {
  local f; f=$(backups_json | json_get 0.path)
  /usr/sbin/e2fsck -fn "$f" >/dev/null 2>&1 || fail "e2fsck -fn found problems in $f"
  # the save-all write is in the copy
  /usr/sbin/debugfs -R "cat /world/level.json" "$f" 2>/dev/null | grep -q '"console_saves":1' ||
    fail "the copy lacks the flushed save"
}

test_pause_mode_keeps_the_machine() {
  local boots out; boots=$(mcq flk.boots)
  out=$(flk volumes backup --to "$BK" --mode pause) || fail "pause backup failed: $out"
  assert_contains "$out" "machine paused"
  assert_eq "backup backup" "$(ev_field machine.paused reason) $(ev_field machine.resumed reason)" "why it was frozen (gamebus #2)"
  wait_mc 10
  assert_eq "$boots" "$(mcq flk.boots)" "same boot after pause"
}

test_stop_mode_restarts_the_machine() {
  local boots out; boots=$(mcq flk.boots)
  out=$(flk volumes backup --to "$BK" --mode stop) || fail "stop backup failed: $out"
  assert_contains "$out" "machine down"
  # gamebus #2: the stop and the start say they are the backup's; #1: the
  # backup's facts are keys, not only a sentence
  assert_eq "backup backup" "$(ev_field machine.stopped reason) $(ev_field machine.started reason)" "why it stopped and started"
  assert_eq "world stop clean backup" \
    "$(ev_field backup.succeeded volume) $(ev_field backup.succeeded mode) $(ev_field backup.succeeded fsck) $(ev_field backup.succeeded reason)"
  assert_eq "$(backups_json | json_get 0.file)" "$(ev_field backup.succeeded file)" "the event's file"
  [[ $(ev_field backup.succeeded bytes) -gt 0 && -n $(ev_field backup.succeeded secs) ]] || fail "no bytes or secs in the backup event"
  wait_mc 60
  assert_eq $((boots + 1)) "$(mcq flk.boots)" "booted again"
  assert_eq "$boots" "$(backups_json | json_get 0.path | xargs -I{} /usr/sbin/debugfs -R 'cat /world/level.json' {} 2>/dev/null |
    ruby -rjson -e 'puts JSON.parse($stdin.read)["boots"]')" "the stop-mode copy holds the world as it stopped"
}

test_keep_prunes_oldest() {
  local newest; newest=$(backups_json | json_get 0.file)
  flk volumes backup --to "$BK" --keep 2 >/dev/null || fail "backup failed"
  assert_eq 2 "$(backup_count)" "backups after --keep 2"
  assert_eq "$newest" "$(backups_json | json_get 1.file)" "the previous newest is kept"
}

# spaceengineers #6: the volume on a filesystem with reflinks, the backups
# on another disk. The machine is frozen only for a reflink beside the
# volume; the copy to the backup dir is made from that when it runs again.
test_pause_is_only_a_reflink_beside_the_volume() {
  local bk="$BK-aside" boots out src row; boots=$(mcq flk.boots)
  mkdir -p "$bk"
  src=$(flk volumes list --json | json_get 0.path)
  out=$(FLK_CP="$TESTS/lib/fake-reflink-cp" flk volumes backup --to "$bk" --mode pause) || fail "pause backup failed: $out"
  assert_contains "$out" "beside it (a reflink)"
  assert_contains "$out" "machine paused"
  assert_contains "$out" "fsck: clean"
  [[ ! -e $src.backup-snap ]] || fail "the reflink beside the volume was left behind"
  row=$(flk volumes backups --to "$bk" --json | json_get 0)
  [[ $(json_get window_seconds <<<"$row") =~ ^[0-9.]+$ ]] || fail "no window_seconds in the backup's row: $row"
  [[ $(ev_field backup.succeeded window_secs) =~ ^[0-9.]+$ ]] || fail "no window_secs in the backup event"
  /usr/sbin/debugfs -R "cat /world/level.json" "$(json_get path <<<"$row")" 2>/dev/null | grep -q '"console_saves"' ||
    fail "the backup doesn't hold the world"
  wait_mc 10
  assert_eq "$boots" "$(mcq flk.boots)" "same boot"
  # no reflinks anywhere: the copy is made while it is frozen, as before
  out=$(FLK_CP="$TESTS/lib/fake-reflink-cp" FLK_FAKE_REFLINK=none flk volumes backup --to "$bk" --mode pause) || fail "pause backup failed: $out"
  [[ $out != *"beside it"* ]] || fail "copied from a reflink that can't be: $out"
  assert_contains "$out" "fsck: clean"
  rm -rf "$bk"
}

test_restore_needs_a_stopped_machine() {
  local out
  out=$(flk volumes restore world --to "$BK" 2>&1) && fail "restored under a running machine"
  assert_contains "$out" "stop it first"
}

test_restore_brings_back_the_backup() {
  local m b keep; m=$(machine_id)
  b=$(backups_json | json_get 0.path | xargs -I{} /usr/sbin/debugfs -R 'cat /world/level.json' {} 2>/dev/null |
    ruby -rjson -e 'puts JSON.parse($stdin.read)["boots"]')
  flk machine restart "$m" >/dev/null; wait_mc 60 # one more boot that the backup doesn't have
  flk machine stop "$m" >/dev/null
  local out; out=$(flk volumes restore world --to "$BK") || fail "restore failed: $out" # (no | grep -q: it leaves at its match, and flk's next line fails on the closed pipe)
  assert_contains "$out" "previous image is kept" "note about the kept image"
  ls "$(flk volumes list --json | json_get 0.path)".before-restore-* >/dev/null || fail "old image not kept"
  flk machine start "$m" >/dev/null; wait_mc 60
  assert_eq $((b + 1)) "$(mcq flk.boots)" "boots after restore (backup's count + this boot)"
}

# Real damage is reported, with e2fsck's output kept beside the backup.
test_damage_is_reported_as_repaired() {
  local m out f; m=$(machine_id)
  flk machine stop "$m" >/dev/null
  f=$(flk volumes list --json | json_get 0.path)
  /usr/sbin/debugfs -w -R "set_inode_field /world/level.json links_count 7" "$f" >/dev/null 2>&1
  out=$(flk volumes backup --to "$BK") || fail "backup failed: $out"
  assert_contains "$out" "fsck: repaired"
  [[ -s $(backups_json | json_get 0.path | sed 's/\.ext4$/.fsck.log/') ]] || fail "no .fsck.log kept"
  /usr/sbin/e2fsck -fy "$f" >/dev/null 2>&1 || true # mend the volume itself (exit 1: fixed)
  flk machine start "$m" >/dev/null; wait_mc 60
}

# A backup keeps out of the page cache: neither the volume nor its copy
# stays cached (a 20G world would evict everything else), and the copy is
# identical and as sparse as the volume.
test_backup_leaves_the_page_cache_alone() {
  command -v fincore >/dev/null || skip_test "no fincore (util-linux)"
  local d="$WORK/bulk-$RUN_ID"
  mkdir -p "$d"
  head -c 200M /dev/urandom >"$d/blob"
  flk volumes create bulk --size 1 --from-dir "$d" >/dev/null || fail "volume create failed"
  rm -rf "$d"
  local src out f bk
  # on a real disk: on tmpfs (/tmp) every file is "cached"
  bk=$(mktemp -d "$HOME/.cache/flk-test-bk.XXXX")
  src=$(flk volumes list --json | ruby -rjson -e 'puts JSON.parse($stdin.read).find { _1["name"] == "bulk" }["path"]')
  out=$(flk volumes backup bulk --to "$bk" --no-check) || { rm -rf "$bk"; fail "backup failed: $out"; }
  assert_contains "$out" "no machine running"
  f=$(flk volumes backups bulk --to "$bk" --json | json_get 0.path)
  cmp -s "$src" "$f" || { rm -rf "$bk"; fail "copy differs from the volume"; }
  [[ $(du -k "$f" | cut -f1) -le $(( $(du -k "$src" | cut -f1) + 1024 )) ]] || { rm -rf "$bk"; fail "the copy isn't sparse"; }
  flk volumes backup bulk --to "$bk" >/dev/null || { rm -rf "$bk"; fail "checked backup failed"; } # e2fsck reads it too
  f=$(flk volumes backups bulk --to "$bk" --json | json_get 0.path)
  local cached x
  for x in "$src" "$f"; do
    cached=$(fincore -b -n -o RES "$x" | tr -d ' ')
    [[ $cached -lt $((16 * 1024 * 1024)) ]] || { rm -rf "$bk"; fail "$x still has $cached bytes in the page cache"; }
  done
  rm -rf "$bk"
  flk volumes destroy bulk >/dev/null
}

test_extend_grows_a_stopped_volume() {
  local m out; m=$(machine_id)
  out=$(flk volumes extend world --size 2 2>&1) && fail "extended under a running machine"
  flk machine stop "$m" >/dev/null
  out=$(flk volumes extend world --size 1 2>&1) && fail "shrank a volume"
  flk volumes extend world --size 2 >/dev/null || fail "extend failed"
  assert_eq 2 "$(flk volumes list --json | json_get 0.size_gb)" "size_gb"
  local f; f=$(flk volumes list --json | json_get 0.path)
  assert_eq $((2 * 1024 ** 3)) "$(stat -c %s "$f")" "image size"
  flk machine start "$m" >/dev/null; wait_mc 60
}

# flk files on a running machine's volume: reads work (with a note),
# writes are refused
test_files_reads_but_wont_write_a_running_volume() {
  local out
  # the guest writes its cache out within seconds of a boot: wait for the file
  wait_until 20 sh -c "'$FLK_BIN' -a '$APP' files ls world:/world 2>/dev/null | grep -q level.json" || true
  out=$(flk files ls world:/world 2>&1) || fail "ls failed: $out"
  assert_contains "$out" "level.json"
  assert_contains "$out" "in use by a running machine"
  out=$(flk files mkdir world:/x 2>&1) && fail "wrote to a running machine's volume"
  assert_contains "$out" "stop it first"
}

# A scheduled job's backup of a running machine: the app's own test decides
# (gamebus #4). Then valheim #7: a machine stopped on purpose is backed up
# once more, and after that there is nothing new, with no test at all.
test_if_changed_asks_the_app_then_knows_a_parked_machine() {
  local out was id pid
  newest() { backups_json | json_get 0.file; }
  id=$(machine_id); pid=$(flk machine list --json | json_get 0.pid)
  sleep 1; was=$(newest)
  out=$(flk volumes backup --to "$BK" --if-changed 2>&1) || fail "--if-changed failed: $out"
  [[ $(newest) != "$was" ]] || fail "a running machine with no changed hook wasn't backed up: $out"
  toml_append "  changed = 'echo nobody on; exit 10'"
  was=$(newest); : >"$APP_DIR/hooks.txt"
  out=$(flk volumes backup --to "$BK" --if-changed 2>&1) || fail "--if-changed failed: $out"
  assert_contains "$out" "nothing new since $was (changed hook: nobody on); no backup made"
  assert_eq "$was" "$(newest)" "no backup"
  assert_eq "" "$(cat "$APP_DIR/hooks.txt")" "the pre and post hooks didn't run"
  assert_eq "$pid" "$(flk machine list --json | json_get 0.pid)" "the machine wasn't touched"
  assert_eq "world $was changed hook: nobody on" \
    "$(ev_field backup.skipped volume) $(ev_field backup.skipped file) $(ev_field backup.skipped why)" "the skip's fields"
  sed -i '/changed = /d' "$APP_DIR/flk.toml"
  flk machine stop "$id" >/dev/null || fail "stop failed"
  assert_eq stop "$(ev_field machine.stopped reason)" "a stop somebody asked for"
  sleep 1
  out=$(flk volumes backup --to "$BK" --if-changed 2>&1) || fail "--if-changed failed: $out"
  [[ $(newest) != "$was" ]] || fail "what the machine wrote before it stopped wasn't backed up: $out"
  was=$(newest)
  out=$(flk volumes backup --to "$BK" --if-changed 2>&1) || fail "--if-changed failed: $out"
  assert_contains "$out" "nothing new since $was (no machine running, and the volume wasn't written since)"
  assert_eq "$was" "$(newest)" "a parked machine isn't copied again"
  assert_eq stopped "$(flk machine list --json | json_get 0.state)" "it stays stopped"
}

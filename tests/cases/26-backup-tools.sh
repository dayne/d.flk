# Backups of a volume no machine uses: verify (e2fsck -n, the verify hook)
# and restore --as (into a new volume, nothing stopped). No VMs.
TIER=fast

BK="$WORK/backups-26-$RUN_ID"
export FLK_HOST_CONFIG="$WORK/host-26-$RUN_ID.toml"

setup_file() {
  stage_app hello
  flk launch --no-deploy
  mkdir -p "$BK" "$WORK/seed-$RUN_ID"
  printf 'backup_dir = "%s"\n' "$BK" >"$FLK_HOST_CONFIG"
  echo v1 >"$WORK/seed-$RUN_ID/data.txt"
  flk volumes create data --size 1 --from-dir "$WORK/seed-$RUN_ID"
  flk volumes backup data
}

teardown_file() { destroy_app; rm -rf "$BK" "$WORK/seed-$RUN_ID" "$FLK_HOST_CONFIG"; }

backups_json() { flk volumes backups --json; }
vol_path() { flk volumes list --json | ruby -rjson -e 'puts JSON.parse($stdin.read).find { _1["name"] == ARGV[0] }["path"]' "$1"; }
set_verify() { sed -i '/^\[flk.backup\]/,$d' "$APP_DIR/flk.toml"; [[ -z $1 ]] || toml_append '[flk.backup]' "  verify = '$1'"; }

test_verify_without_a_hook() {
  local out; out=$(flk volumes verify) || fail "verify failed: $out"
  assert_contains "$out" "clean: e2fsck -n: clean"
  assert_contains "$out" "no [flk.backup] verify hook"
  assert_eq clean "$(backups_json | json_get 0.verify)" "recorded result"
  [[ -n $(backups_json | json_get 0.verified_at) ]] || fail "no verified_at"
}

test_verify_hook_reads_the_backup() {
  set_verify 'debugfs -R "cat /data.txt" "$FLK_BACKUP" 2>/dev/null | grep -qx v1 && test "$FLK_VOLUME" = data'
  local out; out=$(flk volumes verify data --json) || fail "verify failed: $out"
  assert_eq clean "$(json_get 0.verify <<<"$out")"
  assert_contains "$(json_get 0.verify_detail <<<"$out")" "verify hook: passed"
  set_verify 'echo world is missing; exit 3'
  out=$(flk volumes verify 2>&1) && fail "verify passed a failing hook"
  assert_contains "$out" "world is missing"
  assert_eq hook_failed "$(backups_json | json_get 0.verify)"
  # a backup runs the hook too, and fails with it
  out=$(flk volumes backup 2>&1) && fail "backup passed a failing verify hook"
  assert_contains "$out" "the verify hook failed"
  set_verify ''
}

test_restore_as_a_new_volume() {
  local src before out p
  src=$(vol_path data)
  before=$(stat -c %Y "$src")
  out=$(flk volumes restore data --as copy) || fail "restore --as failed: $out"
  assert_contains "$out" "data wasn't touched"
  p=$(vol_path copy)
  assert_eq v1 "$(/usr/sbin/debugfs -R 'cat /data.txt' "$p" 2>/dev/null)" "the new volume has the data"
  assert_contains "$(flk volumes list --json)" '"restored_from": "data-'
  assert_eq "$before" "$(stat -c %Y "$src")" "the original volume is untouched"
  touch "$WORK/taken-$RUN_ID.ext4"
  out=$(flk volumes restore data --as copy2 --path "$WORK/taken-$RUN_ID.ext4" 2>&1) && fail "restored over an existing file"
  assert_contains "$out" "already exists"
  rm -f "$WORK/taken-$RUN_ID.ext4"
  out=$(flk volumes restore data --path "$WORK/x.ext4" 2>&1) && fail "accepted --path without --as"
  assert_contains "$out" "--path goes with --as"
  flk volumes destroy copy >/dev/null
}

# spaceengineers #9: what a restore keeps aside can be seen and deleted
# from flk (volumes list, flk disk, restore --discard-previous).
test_restore_leftovers_are_listed_and_deleted() {
  local out
  flk volumes create left --size 1 >/dev/null
  flk volumes backup left >/dev/null || fail "backup failed"
  assert_eq null "$(flk volumes list --json | ruby -rjson -e 'puts JSON.generate(JSON.parse($stdin.read).find { _1["name"] == "left" }["restore_leftovers"])')" "none yet"
  out=$(flk volumes restore left) || fail "restore failed: $out"
  assert_contains "$out" "flk volumes restore left --discard-previous"
  sleep 1; flk volumes restore left >/dev/null || fail "second restore failed"
  out=$(flk volumes list --json | ruby -rjson -e 'l = JSON.parse($stdin.read).find { _1["name"] == "left" }["restore_leftovers"]
    puts "#{l.size} #{l.all? { File.exist?(_1["path"]) && _1["bytes"].is_a?(Integer) && _1["at"] }}"')
  assert_eq "2 true" "$out" "two images kept, with size and time"
  # the time in the file's name is UTC, wherever the host is (lazyflk, 2026-12-22)
  out=$(TZ=America/Anchorage flk volumes list --json | ruby -rjson -rtime -e 'l = JSON.parse($stdin.read).find { _1["name"] == "left" }["restore_leftovers"]
    puts l.all? { (Time.now - Time.parse(_1["at"])).between?(0, 120) && _1["path"].end_with?(Time.parse(_1["at"]).utc.strftime("%Y%m%dT%H%M%SZ")) }')
  assert_eq true "$out" "a leftover's time is the one in its name"
  assert_contains "$(flk volumes list)" "left: 2 images kept from before a restore"
  assert_eq 2 "$(flk disk --json | ruby -rjson -e 'puts JSON.parse($stdin.read)["apps"].find { _1["app"] == ARGV[0] }["restore_leftovers"]["count"]' "$APP")" "flk disk counts them"
  assert_contains "$(flk disk)" "Kept from before a restore"
  out=$(flk volumes restore left latest --discard-previous 2>&1) && fail "--discard-previous took a backup too"
  assert_contains "$out" "restores nothing"
  out=$(flk volumes restore left --discard-previous) || fail "--discard-previous failed: $out"
  assert_contains "$out" "Deleted "
  [[ -z $(ls "$(vol_path left)".before-restore-* 2>/dev/null) ]] || fail "leftovers still there"
  [[ -f $(vol_path left) ]] || fail "the volume itself is gone"
  assert_contains "$(flk volumes restore left --discard-previous)" "no image kept from before a restore"
  assert_eq "left 2" "$(ev_field volume.restore_leftovers_deleted volume) $(ev_field volume.restore_leftovers_deleted count)"
  flk volumes destroy left >/dev/null; rm -rf "$BK/$APP/left"
}

test_restore_as_from_a_destroyed_volume() {
  flk volumes create gone --size 1 >/dev/null
  flk volumes backup gone >/dev/null || fail "backup of gone failed"
  flk volumes destroy gone >/dev/null
  local out; out=$(flk volumes restore gone --as back) || fail "restore of a destroyed volume's backup failed: $out"
  flk volumes list --json | grep -q '"name": "back"' || fail "no volume 'back'"
  flk volumes destroy back >/dev/null
}

test_verify_finds_damage() {
  local f out; f=$(backups_json | json_get 0.path)
  /usr/sbin/debugfs -w -R "set_inode_field /data.txt links_count 7" "$f" >/dev/null 2>&1
  out=$(flk volumes verify data 2>&1) && fail "verify passed a damaged backup"
  assert_contains "$out" "errors"
  assert_eq errors "$(backups_json | json_get 0.verify)"
  [[ -s ${f%.ext4}.verify.log ]] || fail "no .verify.log kept"
}

# ---------- copies elsewhere (backup_copy_to) ----------

OFF="$WORK/offsite-26-$RUN_ID"
# a stand-in for ssh: runs the remote command here ("nohost" fails like a
# host that's down), so HOST:DIR copies go through rsync's remote path
fake_ssh() {
  mkdir -p "$WORK/fakebin-$RUN_ID"
  cat >"$WORK/fakebin-$RUN_ID/ssh" <<'SH'
#!/bin/bash
while [[ $1 == -* ]]; do [[ $1 == -o ]] && shift; shift; done
[[ $1 == nohost ]] && { echo "ssh: connect to host nohost: No route to host" >&2; exit 255; }
host=$1; shift
# "oddhost": a far side that reports a missing directory in words of its
# own, as rrsync does behind a restricted key (a protocol error, exit 12)
if [[ $host == oddhost && $* == *"--sender"* && ! -d ${!#} ]]; then
  echo "rrsync error: cannot open the directory" >&2
  exit 12
fi
exec sh -c "$*"
SH
  chmod +x "$WORK/fakebin-$RUN_ID/ssh"
}
host_conf() { printf 'backup_dir = "%s"\n' "$BK" >"$FLK_HOST_CONFIG"; printf '%s\n' "$@" >>"$FLK_HOST_CONFIG"; }
# copy_field N DEST KEY: KEY of backup N's copy entry for DEST (empty if none)
copy_field() {
  backups_json | ruby -rjson -e 'c = Array(JSON.parse($stdin.read).dig(ARGV[0].to_i, "copies")).find { _1["to"] == ARGV[1] }
    puts c&.dig(ARGV[2]).to_s' "$@"
}
offsite_files() { ls "$1/$APP/data" 2>/dev/null | grep -c '\.ext4$' || true; }

test_backup_copies_to_another_disk() {
  mkdir -p "$OFF"
  host_conf "backup_copy_to = \"$OFF\"" "backup_copy_keep = 2"
  local out i
  out=$(flk volumes backup data) || fail "backup failed: $out"
  assert_contains "$out" "copy data/"
  assert_eq 1 "$(offsite_files "$OFF")" "copies at the destination"
  assert_eq true "$(backups_json | json_get 0.copies.0.ok)" "recorded copy"
  assert_eq "$OFF" "$(backups_json | json_get 0.copies.0.to)"
  out=$(flk volumes copy data) || fail "copy failed: $out"
  assert_contains "$out" "already there"
  for i in 1 2; do sleep 1; flk volumes backup data >/dev/null || fail "backup $i failed"; done
  assert_eq 2 "$(offsite_files "$OFF")" "backup_copy_keep = 2 at the destination"
  cmp -s "$(backups_json | json_get 0.path)" "$OFF/$APP/data/$(backups_json | json_get 0.file)" || fail "the copy differs"
  # enshrouded.flk BUGS #4: the oldest backup's copy was pruned there, so
  # it no longer claims one
  local oldest; oldest=$(backups_json | json_get 2.file)
  [[ $(backups_json | json_get 2.copies.0.pruned_at) != null ]] || fail "pruned copy still recorded as there"
  assert_eq null "$(backups_json | json_get 0.copies.0.pruned_at)" "the newest copy is there"
  [[ $(flk volumes backups | grep "$oldest") =~ [[:space:]]-$ ]] || fail "COPIES for a pruned copy: $(flk volumes backups | grep "$oldest")"
  # an entry an older flk left behind is put right at the next copy
  ruby -rjson -e 'f = ARGV[0]; m = JSON.parse(File.read(f)); m["copies"].each { _1.delete("pruned_at") }
    File.write(f, JSON.generate(m))' "$(backups_json | json_get 2.path | sed 's/\.ext4$/.json/')"
  flk volumes copy data >/dev/null || fail "copy failed"
  [[ $(backups_json | json_get 2.copies.0.pruned_at) != null ]] || fail "a stale copy entry wasn't put right"
}

test_no_copy_skips_the_copy_this_time() {
  host_conf "backup_copy_to = \"$OFF\"" "backup_copy_keep = 2"
  local out before; before=$(ls "$OFF/$APP/data")
  sleep 1
  out=$(flk volumes backup data --no-copy) || fail "backup --no-copy failed: $out"
  [[ $out != *"copy data/"* ]] || fail "--no-copy copied: $out"
  assert_eq "" "$(copy_field 0 "$OFF" ok)" "no copy recorded for the new backup"
  assert_eq "$before" "$(ls "$OFF/$APP/data")" "the destination is as it was"
  # flk volumes copy sends it later
  flk volumes copy data >/dev/null || fail "copy failed"
  assert_eq true "$(copy_field 0 "$OFF" ok)" "copied afterwards"
}

test_copies_over_ssh() {
  fake_ssh
  local remote="$WORK/remote-26-$RUN_ID" out
  host_conf "backup_copy_to = \"fakehost:$remote\"" "backup_copy_keep = 1"
  out=$(PATH="$WORK/fakebin-$RUN_ID:$PATH" flk volumes copy data) || fail "remote copy failed: $out"
  assert_eq 1 "$(offsite_files "$remote")" "remote copy"
  [[ -f $remote/$APP/data/$(backups_json | json_get 0.file | sed 's/\.ext4$/.json/') ]] || fail "no .json beside the remote copy"
  sleep 1
  out=$(PATH="$WORK/fakebin-$RUN_ID:$PATH" flk volumes backup data) || fail "backup with a remote copy failed: $out"
  assert_contains "$out" "pruned 1 old copy there"
  assert_eq 1 "$(offsite_files "$remote")" "remote prune to keep 1"
  [[ -n $(copy_field 1 "fakehost:$remote" pruned_at) ]] || fail "the copy pruned at the remote is still recorded"
  [[ -z $(ls -A "$remote/$APP/data" | grep -v "^$(backups_json | json_get 0.file | sed 's/\.ext4$//')") ]] ||
    fail "leftovers at the remote: $(ls -A "$remote/$APP/data")"
}

# The first copy of a volume to a remote: the directory isn't there yet,
# and how the far side says so is its own wording (relay #13, rrsync).
# With no copy there on record, a failed listing means "nothing yet".
# With one on record it is an error: the copies should be there.
test_first_copy_needs_no_wording() {
  fake_ssh
  local remote="$WORK/odd-26-$RUN_ID" out
  host_conf "backup_copy_to = \"oddhost:$remote\""
  sleep 1; flk volumes backup data --no-copy >/dev/null || fail "backup failed"
  out=$(PATH="$WORK/fakebin-$RUN_ID:$PATH" flk volumes copy data 2>&1) || fail "the first copy failed: $out"
  assert_eq 1 "$(offsite_files "$remote")" "the first copy arrived"
  assert_eq true "$(copy_field 0 "oddhost:$remote" ok)" "and is recorded"
  # the copies are on record and their directory is gone: that is an error
  mv "$remote/$APP/data" "$remote/$APP/data.away"
  sleep 1; flk volumes backup data --no-copy >/dev/null || fail "backup failed"
  out=$(PATH="$WORK/fakebin-$RUN_ID:$PATH" flk volumes copy data 2>&1) && fail "copied though the copies on record can't be listed: $out"
  assert_contains "$out" "listing oddhost:$remote/$APP/data"
  rm -rf "$remote"; host_conf; sleep 1 # the next test backs up at once
}

test_failed_copy_is_reported_and_recorded() {
  fake_ssh
  host_conf 'backup_copy_to = "nohost:/srv/flk"' 'backup_copy_warn_days = 8'
  local out
  out=$(PATH="$WORK/fakebin-$RUN_ID:$PATH" flk volumes backup data 2>&1) && fail "backup passed with a failed copy"
  assert_contains "$out" "copy to nohost:/srv/flk failed"
  assert_eq false "$(backups_json | json_get 0.copies.0.ok)" "failed copy recorded"
  assert_contains "$(flk volumes backups)" "FAILED nohost:/srv/flk"
  out=$(flk doctor --json | json_get checks)
  assert_contains "$out" "$APP/data (never copied)" "doctor warns"
  host_conf
}

# nexus's agent, 2026-12-21: backups with no copy anywhere else were
# nobody's news. Doctor says so, and which volumes share their backups'
# filesystem.
test_doctor_warns_without_a_copy_elsewhere() {
  host_conf
  local row; row=$(flk doctor --json | ruby -rjson -e 'puts JSON.generate(JSON.parse($stdin.read)["checks"].find { _1["id"] == "backup_copies" })')
  assert_eq warn "$(json_get status <<<"$row")" "status without backup_copy_to"
  assert_contains "$(json_get label <<<"$row")" "backup_copy_to isn't set"
  assert_contains "$(json_get hint <<<"$row")" "flk config set backup_copy_to="
  if [[ $(stat -c %d "$BK") == $(stat -c %d "$(vol_path data)") ]]; then
    assert_contains "$(json_get label <<<"$row")" "on their volume's own filesystem: " "same filesystem named"
    assert_contains "$(json_get label <<<"$row")" "$APP/data"
  fi
  local off="$OFF-warn"; mkdir -p "$off" # its own: later tests count what is at $OFF
  host_conf "backup_copy_to = \"$off\""
  flk volumes copy data >/dev/null || fail "copy failed"
  assert_eq pass "$(flk doctor --json | ruby -rjson -e 'puts JSON.parse($stdin.read)["checks"].find { _1["id"] == "backup_copies" }["status"]')" "with a copy"
  host_conf; rm -rf "$off"
}

# ---------- space ----------

# spaceengineers #6: what a backup does while its machine waits. A
# reflink into the backup dir when it can; else one beside the volume,
# copied to the backup dir afterwards; else the whole copy at once.
test_grab_takes_the_shortest_way() {
  local d="$WORK/grab-$RUN_ID"; mkdir -p "$d/vol" "$d/bk"
  head -c 3M /dev/urandom >"$d/vol/v.ext4"
  local got; got=$(cd "$d" && FLK_CP="$TESTS/lib/fake-reflink-cp" ruby -I"$FLK_SRC/lib" -rflk -e '
    B = Flk::Backup
    same = ->(a, b) { File.exist?(b) && FileUtils.identical?(a, b) }
    out = []
    File.write("vol/v.ext4.backup-snap", "left by a backup that was cut off")
    out << B.grab("vol/v.ext4", "vol/same-dir.ext4").inspect << same.call("vol/v.ext4", "vol/same-dir.ext4")
    out << File.exist?("vol/v.ext4.backup-snap")
    aside = B.grab("vol/v.ext4", "bk/a.ext4")
    out << aside << File.exist?("bk/a.ext4") << same.call("vol/v.ext4", aside)
    File.write("vol/v.ext4", "the machine runs again and writes")   # the copy is of the volume as it was
    B.finish(aside, "bk/a.ext4")
    out << File.size("bk/a.ext4") << File.exist?(aside) << Dir["bk/*.partial"].size
    ENV["FLK_FAKE_REFLINK"] = "none"
    out << B.grab("vol/v.ext4", "bk/b.ext4").inspect << same.call("vol/v.ext4", "bk/b.ext4") << File.exist?("vol/v.ext4.backup-snap")
    puts out.join(" ")
  ') || fail "grab failed: $got"
  rm -rf "$d"
  assert_eq "nil true false vol/v.ext4.backup-snap false true $((3 * 1024 * 1024)) false 0 nil true false" "$got"
}

# spaceengineers #6: a volume's image keeps every block ever written
# (deleted files too); the backup's check frees them in the copy, so a
# backup takes what the filesystem holds. --no-check leaves the copy as
# the image is.
test_backup_takes_what_the_filesystem_holds() {
  local d="$WORK/trim-$RUN_ID" src f
  mkdir -p "$d"; head -c 60M /dev/urandom >"$d/old-save"; echo kept >"$d/kept.txt"
  flk volumes create trim --size 1 --from-dir "$d" >/dev/null || fail "volume create failed"
  rm -rf "$d"
  src=$(vol_path trim)
  /usr/sbin/debugfs -w -R "rm /old-save" "$src" >/dev/null 2>&1
  [[ $(du -k "$src" | cut -f1) -gt 61440 ]] || fail "the image doesn't hold the deleted file's blocks: $(du -k "$src")"
  flk volumes backup trim --no-check >/dev/null || fail "backup --no-check failed"
  f=$(backups_json | ruby -rjson -e 'puts JSON.parse($stdin.read).find { _1["volume"] == "trim" }["path"]')
  [[ $(du -k "$f" | cut -f1) -gt 61440 ]] || fail "--no-check changed the copy"
  sleep 1.1
  flk volumes backup trim >/dev/null || fail "backup failed"
  f=$(backups_json | ruby -rjson -e 'puts JSON.parse($stdin.read).find { _1["volume"] == "trim" }["path"]')
  [[ $(du -k "$f" | cut -f1) -lt 30720 ]] || fail "the backup still holds the deleted file: $(du -k "$f")"
  assert_eq clean "$(backups_json | ruby -rjson -e 'puts JSON.parse($stdin.read).find { _1["volume"] == "trim" }["check"]')"
  assert_eq kept "$(/usr/sbin/debugfs -R 'cat /kept.txt' "$f" 2>/dev/null)" "what the volume holds is in the backup"
  /usr/sbin/e2fsck -fn "$f" >/dev/null 2>&1 || fail "the trimmed backup isn't clean"
  [[ $(du -k "$src" | cut -f1) -gt 61440 ]] || fail "the volume itself was touched"
  flk volumes verify trim >/dev/null || fail "verify failed on a trimmed backup"
  flk volumes destroy trim >/dev/null
}

# In a user+mount namespace (no root): backup_dir on a small tmpfs. flk
# wants the volume's used size U + 5% + 1GB free; a copy takes C (less:
# zero blocks stay holes). Sized so that three copies fit, the fourth only
# once older ones go; then, with C more taken by something else, nothing
# fits, and a lone backup (--keep 1) never goes.
test_low_space_prunes_first_then_refuses() {
  command -v podman >/dev/null || skip_test "needs podman unshare"
  mkdir -p "$WORK/seed30-$RUN_ID"
  head -c 30M /dev/urandom >"$WORK/seed30-$RUN_ID/blob"
  flk volumes create bulk30 --size 1 --from-dir "$WORK/seed30-$RUN_ID" >/dev/null
  rm -rf "$WORK/seed30-$RUN_ID"
  local small="$WORK/small-$RUN_ID" out rc=0 u
  u=$(( $(stat -c '%b * %B' "$(vol_path bulk30)") / 1024 )) # KB
  mkdir -p "$small"
  out=$(cd "$APP_DIR" && podman unshare unshare -m sh -c '
    mount -t tmpfs -o size=2g tmpfs "$1" || exit 77
    b() { d=$1 f=$2; shift 2; FLK_HOST_CONFIG=/dev/null "$f" volumes backup bulk30 --to "$d" --no-check "$@"; }
    b "$1" "$2" || exit 1
    c=$(du -sk "$1" | cut -f1)
    mount -o remount,size=$((1048576 + $3 * 105 / 100 + 2 * c + c / 2))k "$1" || exit 4
    for i in 2 3; do sleep 1; b "$1" "$2" || exit 1; done
    sleep 1; echo "== 4th"; b "$1" "$2" --keep 2 || exit 2
    echo "count=$(ls "$1"/*/bulk30/*.ext4 | wc -l)"
    head -c $((c * 1024)) /dev/urandom >"$1/filler"
    sleep 1; echo "== 5th"; b "$1" "$2" --keep 1 && exit 3
    echo "count=$(ls "$1"/*/bulk30/*.ext4 | wc -l)"
  ' sh "$small" "$FLK_BIN" "$u" 2>&1) || rc=$?
  flk volumes destroy bulk30 >/dev/null
  [[ $rc == 77 ]] && skip_test "can't mount tmpfs in a user namespace here"
  [[ $rc == 0 ]] || fail "exit $rc: $out"
  assert_contains "$out" "pruned 2 old backups first"
  assert_contains "$out" "not enough space in"
  assert_contains "$out" "fewer with --keep"
  [[ $(grep -c "count=2" <<<"$out") == 2 ]] || fail "expected 2 backups after the 4th and after the refused 5th: $out"
}

test_disk_json_has_backups_per_volume() {
  local out; out=$(flk disk --json)
  assert_eq "$BK" "$(json_get backups.dir <<<"$out")"
  [[ $(json_get "backups.apps.$APP.volumes.data.count" <<<"$out") -ge 1 ]] || fail "no per-volume count: $out"
}

# ---------- backups of destroyed apps ----------

test_destroyed_apps_keep_backups_until_pruned() {
  local keep_app="$APP" keep_dir="$APP_DIR" out
  stage_app hello gone
  flk launch --no-deploy >/dev/null
  flk volumes create v --size 1 >/dev/null
  flk volumes backup v >/dev/null || fail "backup failed"
  out=$("$FLK_BIN" apps destroy "$APP" --yes)
  assert_contains "$out" "kept its backups in $BK/$APP"
  [[ -d $BK/$APP ]] || fail "backups deleted with the app"
  mkdir -p "$BK/flkt-not-backups/x" && touch "$BK/flkt-not-backups/x/notes.txt"
  out=$("$FLK_BIN" apps prune)
  assert_contains "$out" "$APP"
  assert_contains "$out" "flk apps prune --backups"
  [[ -d $BK/$APP ]] || fail "prune without --backups deleted backups"
  # a dry run, and only the named app's: nothing goes
  out=$("$FLK_BIN" apps prune --backups --dry-run)
  assert_contains "$out" "Would delete backups of destroyed app $APP ("
  [[ -d $BK/$APP ]] || fail "the dry run deleted backups"
  out=$("$FLK_BIN" apps prune --backups --only "flkt-someone-else-$RUN_ID")
  [[ $out != *"$APP"* && -d $BK/$APP ]] || fail "--only another app touched this one's backups: $out"
  out=$("$FLK_BIN" apps prune --backups --only "$keep_app" 2>&1) && fail "--only took an app that exists"
  assert_contains "$out" "still exists"
  out=$("$FLK_BIN" apps prune --backups --only "$APP")
  assert_contains "$out" "Deleted backups of destroyed app $APP"
  [[ ! -e $BK/$APP ]] || fail "still there: $BK/$APP"
  [[ -f $BK/flkt-not-backups/x/notes.txt ]] || fail "deleted a dir that isn't flk's backups"
  rm -rf "$BK/flkt-not-backups"
  # --with-backups deletes them with the app
  flk launch --no-deploy >/dev/null
  flk volumes create v --size 1 >/dev/null
  flk volumes backup v >/dev/null || fail "backup failed"
  out=$("$FLK_BIN" apps destroy "$APP" --yes --with-backups)
  assert_contains "$out" "deleted its backups"
  [[ ! -e $BK/$APP ]] || fail "--with-backups left $BK/$APP"
  APP=$keep_app APP_DIR=$keep_dir
}

# ---------- volumes move ----------

test_move_a_volume_and_back() {
  local d="$WORK/elsewhere-$RUN_ID" old new out
  mkdir -p "$d"
  old=$(vol_path data)
  out=$(flk volumes move data --dir "$d") || fail "move failed: $out"
  new=$(vol_path data)
  assert_eq "$d" "$(dirname "$new")" "new place"
  [[ ! -e $old ]] || fail "the old file in the state dir is still there"
  assert_eq true "$(flk volumes list --json | ruby -rjson -e 'puts JSON.parse($stdin.read).find { _1["name"] == "data" }["external"]')" "external now"
  assert_eq v1 "$(/usr/sbin/debugfs -R 'cat /data.txt' "$new" 2>/dev/null)" "data after the move"
  out=$(flk volumes move data --path "$new" 2>&1) && fail "moved onto itself"
  out=$(flk volumes move data 2>&1) && fail "moved with no destination"
  assert_contains "$out" "--dir DIR or --path FILE"
  # back into the state dir: ordinary again; flk keeps the external file
  out=$(flk volumes move data --dir "$FLK_HOME/apps/$APP/volumes") || fail "move back failed: $out"
  assert_contains "$out" "old file is kept"
  [[ -f $new ]] || fail "deleted an external file"
  rm -f "$new"
  assert_eq "" "$(flk volumes list --json | ruby -rjson -e 'puts JSON.parse($stdin.read).find { _1["name"] == "data" }["external"]')" "internal again"
  assert_eq v1 "$(/usr/sbin/debugfs -R 'cat /data.txt' "$(vol_path data)" 2>/dev/null)" "data after moving back"
}

# restore --from-app: a backup of this app becomes the volume of another,
# with flk commands only and no file outside flk's state
# (../spaceengineers.flk BUGS.flk.md #2). The trial app's own volume, so
# apps destroy removes it.
test_restore_into_another_app() {
  local src="$APP" src_dir="$APP_DIR" before out p trial
  before=$(stat -c %Y "$(vol_path data)")
  stage_app hello trial; trial="$APP"
  toml_append '' '[[mounts]]' '  source = "data"' '  destination = "/data"'
  flk launch --no-deploy >/dev/null
  out=$(flk volumes restore data --from-app "$src") || fail "restore --from-app failed: $out"
  assert_contains "$out" "$src and its data weren't touched"
  assert_contains "$out" "data is a [[mounts]] source"
  assert_contains "$(tail -n 1 <<<"$out")" "Next: flk deploy"
  p=$(vol_path data)
  [[ $p == "$FLK_HOME/apps/$trial/volumes/"* ]] || fail "the new volume isn't in the trial app's state: $p"
  assert_eq v1 "$(/usr/sbin/debugfs -R 'cat /data.txt' "$p" 2>/dev/null)" "the trial app's volume has the data"
  assert_contains "$(flk volumes list --json)" "\"restored_from_app\": \"$src\""
  out=$(flk volumes restore data latest --from-app "$src" --as second) || fail "restore --from-app --as failed: $out"
  flk volumes list --json | grep -q '"name": "second"' || fail "no volume 'second'"
  # what it refuses
  out=$(flk volumes restore data --from-app "$trial" 2>&1) && fail "accepted --from-app naming this app"
  assert_contains "$out" "is this app"
  out=$(flk volumes restore data --from-app "flkt-no-such-app-$RUN_ID" 2>&1) && fail "restored from an app with no backups"
  assert_contains "$out" "no backups of flkt-no-such-app-$RUN_ID/data"
  out=$(flk volumes restore nosuch --from-app "$src" 2>&1) && fail "restored a volume the app never had"
  assert_contains "$out" "no backups of $src/nosuch"
  flk apps destroy "$trial" --yes >/dev/null || fail "apps destroy of the trial app failed"
  [[ ! -e $p ]] || fail "apps destroy left the restored volume's file: $p"
  APP="$src" APP_DIR="$src_dir"
  assert_eq "$before" "$(stat -c %Y "$(vol_path data)")" "the source app's volume is untouched"
  [[ -n $(backups_json | json_get 0.file) ]] || fail "the source app's backups are gone"
}

# The app the backup came from may be gone: its backups remain.
test_restore_from_an_app_that_is_gone() {
  local keep="$APP" keep_dir="$APP_DIR" gone out
  stage_app hello gone; gone="$APP"
  flk launch --no-deploy >/dev/null
  flk volumes create old --size 1 --from-dir "$WORK/seed-$RUN_ID" >/dev/null
  flk volumes backup old >/dev/null || fail "backup in the app to destroy failed"
  flk apps destroy "$gone" --yes >/dev/null
  APP="$keep" APP_DIR="$keep_dir"
  out=$(flk volumes restore old --from-app "$gone" --as from_gone) || fail "restore from a destroyed app failed: $out"
  assert_eq v1 "$(/usr/sbin/debugfs -R 'cat /data.txt' "$(vol_path from_gone)" 2>/dev/null)"
  flk volumes destroy from_gone >/dev/null
  rm -rf "${BK:?}/$gone"
}

# A scheduled job's backup: none is made when nothing is new (gamebus #4,
# minecraft #11, valheim #7). With no machine running, "new" is a write to
# the volume's image; otherwise the app's own test says ([flk.backup]
# changed, exit 10 = nothing new).
set_changed() { sed -i '/^\[flk.backup\]/,$d' "$APP_DIR/flk.toml"; [[ -z $1 ]] || toml_append '[flk.backup]' "  changed = '$1'"; }
newest_file() { flk volumes backups data --json | json_get 0.file; }
meta_set() { # RUBY: change the newest backup's record (m)
  ruby -rjson -rtime -e 'f = ARGV[0]; m = JSON.parse(File.read(f)); eval(ARGV[1]); File.write(f, JSON.generate(m))' \
    "$(flk volumes backups data --json | json_get 0.path | sed 's/\.ext4$/.json/')" "$1"
}

test_if_changed_skips_when_nothing_is_new() {
  host_conf; set_changed ''
  local out was
  sleep 1; flk volumes backup data >/dev/null || fail "backup failed"
  was=$(newest_file)
  out=$(flk volumes backup data --if-changed) || fail "--if-changed failed: $out"
  assert_contains "$out" "nothing new since $was (no machine running, and the volume wasn't written since); no backup made"
  assert_eq "$was" "$(newest_file)" "no new backup"
  [[ $(flk volumes backups data --json | json_get 0.checked_at) != null ]] || fail "no checked_at on the backup"
  assert_contains "$(flk volumes backups data)" "(current "
  assert_contains "$(flk events | grep backup.skipped | tail -1)" "data: nothing new since $was"
  # the volume was written: without a test of the app's own, back up
  sleep 1; touch "$(vol_path data)"
  out=$(flk volumes backup data --if-changed) || fail "--if-changed failed: $out"
  [[ $(newest_file) != "$was" ]] || fail "a written volume wasn't backed up: $out"
  # the app's test: exit 10 skips, and its last line is the reason
  was=$(newest_file); sleep 1; touch "$(vol_path data)"
  set_changed 'test "$FLK_VOLUMES" = data && test "$FLK_NEWEST_BACKUP_EPOCH" -gt 0 && echo nobody played && exit 10'
  out=$(flk volumes backup data --if-changed) || fail "--if-changed failed: $out"
  assert_contains "$out" "nothing new since $was (changed hook: nobody played)"
  assert_eq "$was" "$(newest_file)" "no new backup when the hook says nothing is new"
  # any other exit backs up: yes (0), and a broken test (3)
  set_changed 'echo broken; exit 3'; sleep 1
  out=$(flk volumes backup data --if-changed) || fail "--if-changed failed: $out"
  assert_contains "$out" "exit 3: backing up (only exit 10 skips)"
  [[ $(newest_file) != "$was" ]] || fail "a failing hook skipped the backup"
  # a backup by hand never asks
  was=$(newest_file); sleep 1
  set_changed 'exit 10'
  flk volumes backup data >/dev/null || fail "backup failed"
  [[ $(newest_file) != "$was" ]] || fail "a backup by hand was skipped"
  # a newest backup that failed its check doesn't count: the one before does
  meta_set 'm["verify"] = "hook_failed"'
  set_changed ''
  out=$(flk volumes backup data --if-changed) || fail "--if-changed failed: $out"
  assert_contains "$out" "nothing new since $was " "counted from the newest good backup"
}

# spaceengineers #11: each volume by itself. A kept volume nobody writes
# isn't copied again because another one of the app has changed.
test_if_changed_skips_an_idle_volume_by_itself() {
  host_conf; set_changed ''
  local out kept_was data_was
  count() { flk volumes backups "$1" --json | ruby -rjson -e 'puts JSON.parse($stdin.read).size'; }
  flk volumes create kept --size 1 >/dev/null || fail "volume create failed"
  # a volume with no backup yet is backed up; the idle one beside it is not
  sleep 1; flk volumes backup data >/dev/null || fail "backup failed"
  data_was=$(newest_file)
  out=$(flk volumes backup --if-changed) || fail "--if-changed failed: $out"
  assert_contains "$out" "kept has no good backup yet: backing up"
  assert_contains "$out" "data: nothing new since $data_was"
  assert_eq "$data_was" "$(newest_file)" "data, idle, got no backup"
  assert_eq 1 "$(count kept)" "kept's first backup"
  kept_was=$(flk volumes backups kept --json | json_get 0.file)
  # data is written, kept is not: only data is backed up
  sleep 1; touch "$(vol_path data)"
  out=$(flk volumes backup --if-changed) || fail "--if-changed failed: $out"
  assert_contains "$out" "kept: nothing new since $kept_was (no machine running, and the volume wasn't written since); no backup made"
  [[ $(newest_file) != "$data_was" ]] || fail "the written volume wasn't backed up: $out"
  assert_eq 1 "$(count kept)" "the idle volume wasn't copied again"
  [[ $(flk volumes backups kept --json | json_get 0.checked_at) != null ]] || fail "no checked_at on the idle volume's backup"
  assert_contains "$(flk events | grep backup.skipped | tail -1)" "kept: nothing new since $kept_was"
  # the app's test is asked about the written one only
  data_was=$(newest_file); sleep 1; touch "$(vol_path data)"
  set_changed 'test "$FLK_VOLUMES" = data && echo nobody played && exit 10'
  out=$(flk volumes backup --if-changed) || fail "--if-changed failed: $out"
  assert_contains "$out" "data: nothing new since $data_was (changed hook: nobody played)"
  assert_contains "$out" "kept: nothing new since $kept_was (no machine running"
  assert_eq 1 "$(count kept)" "still one backup of kept"
  set_changed ''
  flk volumes destroy kept >/dev/null
  rm -rf "$BK/$APP/kept"
}

# The host's age checks count from the last "still current", so a quiet
# week doesn't warn, and a job that died does. A skip also makes a copy
# that is missing.
test_age_checks_count_from_the_last_look() {
  mkdir -p "$OFF"
  host_conf "backup_copy_to = \"$OFF\"" "backup_warn_days = 2" "backup_copy_warn_days = 2"
  set_changed ''
  local out
  status_of() { "$FLK_BIN" doctor --json | ruby -rjson -e 'puts JSON.parse($stdin.read)["checks"].find { _1["id"] == ARGV[0] }&.dig("status").to_s' "$1"; }
  sleep 1; flk volumes backup data --no-copy >/dev/null || fail "backup failed"
  assert_eq warn "$(status_of backup_copies)" "never copied"
  out=$(flk volumes backup data --if-changed) || fail "--if-changed failed: $out"
  assert_contains "$out" "no backup made"
  assert_contains "$out" "copy data/" "the missing copy is made by the run that skips"
  assert_eq pass "$(status_of backup_copies)"
  # five quiet days later (every backup is that old): the job looked today
  ruby -rjson -rtime -e 't = (Time.now - 5 * 86_400).utc.iso8601
    ARGV.each { |f| m = JSON.parse(File.read(f)); m["created_at"] = t; m.delete("checked_at"); Array(m["copies"]).each { _1["at"] = t }; File.write(f, JSON.generate(m)) }' \
    "$BK/$APP/data"/*.json
  assert_eq warn "$(status_of backup_age)" "five days old, and nobody looked"
  meta_set 'm["checked_at"] = Time.now.utc.iso8601'
  assert_eq pass "$(status_of backup_age)" "checked today"
  assert_eq pass "$(status_of backup_copies)" "checked today"
  # the job died five days ago
  meta_set 'm["checked_at"] = (Time.now - 5 * 86_400).utc.iso8601'
  assert_eq warn "$(status_of backup_age)" "nobody looked for five days"
  assert_eq warn "$(status_of backup_copies)" "nobody looked for five days"
  # meant to have no backups: its old ones are nobody's worry
  set_changed ''; toml_append '[flk.backup]' '  none = ["data"]'
  assert_eq pass "$(status_of backup_age)" "[flk.backup] none"
  assert_eq pass "$(status_of backup_copies)" "[flk.backup] none"
  set_changed 'exit 10'
  flk volumes backup data --if-changed >/dev/null || fail "--if-changed failed"
  assert_eq pass "$(status_of backup_age)" "the job runs again"
  assert_eq pass "$(status_of backup_copies)" "the job runs again"
  set_changed ''; host_conf
}

# Tiers beside keep: the newest of each day and week that has a backup.
# Made-up old files (a backup is known by its name); days in UTC here.
old_backups() { # DIR STAMP...
  local d=$1 s; shift; mkdir -p "$d"
  for s; do : >"$d/tier-${s}Z.ext4"; done
}
stamps() { ls "$1" | sed -n 's/^tier-\(2025[0-9T]*\)Z\.ext4$/\1/p' | paste -sd' '; }

test_keep_daily_and_weekly() {
  flk volumes create tier --size 1 >/dev/null || fail "volume create"
  local d="$BK/$APP/tier" out
  # Mon 3 Mar (two), Tue 4, Wed 5 (two); the week after: Wed 12 (two), Thu 13
  old_backups "$d" 20250303T010000 20250303T230000 20250304T100000 20250305T080000 20250305T120000 \
    20250312T090000 20250312T093000 20250313T090000
  echo '{"check":"errors"}' >"$d/tier-20250305T120000Z.json" # never the one a week keeps
  out=$(TZ=UTC flk volumes backup tier --keep 2 --keep-daily 3 --keep-weekly 3 2>&1) || fail "backup failed: $out"
  assert_contains "$out" "pruned 5 old backups (keeping the last 2, one a day for 3 days, one a week for 3 weeks)"
  # last 2: the new one, 13th. days: today, 13th, 12th's newest. weeks: this one, the 13th's, the 5th's good one
  assert_eq "20250305T080000 20250312T093000 20250313T090000" "$(stamps "$d")" "what stayed"
  [[ ! -e $d/tier-20250305T120000Z.json ]] || fail "a pruned backup's record stayed"

  toml_append '[flk.backup]' '  keep = 2' '  keep_daily = 3' '  keep_weekly = 3'
  out=$(TZ=UTC flk volumes backups tier --json) || fail "backups --json"
  assert_eq "last,daily,weekly|last,daily,weekly|daily|weekly" \
    "$(ruby -rjson -e 'puts JSON.parse($stdin.read).map { _1["kept_as"].join(",") }.join("|")' <<<"$out")" "kept_as, newest first"
  assert_contains "$(TZ=UTC flk volumes backups tier)" "KEPT AS"
  # with flk.toml's numbers and no options: nothing more goes, and a
  # second backup today takes the first one's place in the tiers
  sleep 1
  out=$(TZ=UTC flk volumes backup tier 2>&1) || fail "second backup: $out"
  assert_eq "20250305T080000 20250312T093000 20250313T090000" "$(stamps "$d")" "the old ones after a second backup today"
  assert_eq 5 "$(ls "$d" | grep -c '\.ext4$')" "today's two (the last 2) and the three old ones"
  sed -i '/^\[flk.backup\]/,$d' "$APP_DIR/flk.toml"
  [[ $(flk volumes backups tier) != *"KEPT AS"* ]] || fail "KEPT AS shown without tiers"

  # a day is the host's day: 07:00Z on the 12th is still the 11th in Anchorage
  assert_eq "a b" "$(TZ=America/Anchorage ruby -I "$FLK_SRC/lib" -r flk -e '
    k = Flk::Backup.policy(1, 2, 0)
    n = { "a" => "tier-20250312T200000Z.ext4", "b" => "tier-20250312T070000Z.ext4", "c" => "tier-20250312T060000Z.ext4" }
    puts n.select { |_, f| Flk::Backup.kept(n.values, k).key?(f) }.keys.join(" ")')" "days by local time"
  flk volumes destroy tier >/dev/null
}

test_copies_follow_the_host_tiers() {
  flk volumes create tier --size 1 >/dev/null || fail "volume create"
  local off="$WORK/off-tier-$RUN_ID" out
  old_backups "$off/$APP/tier" 20250312T090000 20250312T093000 20250313T090000
  host_conf "backup_copy_to = \"$off\"" "backup_copy_keep = 1" "backup_copy_keep_daily = 2"
  sleep 1 # the test before made a backup named tier-NOW: not two in one second
  out=$(TZ=UTC flk volumes backup tier 2>&1) || fail "backup failed: $out"
  assert_contains "$out" "pruned 2 old copies there (keeping the last 1, one a day for 2 days)"
  assert_eq "20250313T090000" "$(stamps "$off/$APP/tier")" "the old copy that stayed"
  assert_eq 2 "$(ls "$off/$APP/tier" | grep -c '\.ext4$')" "copies there"
  host_conf
  rm -rf "$off"; flk volumes destroy tier >/dev/null
}

test_tier_numbers_are_checked() {
  local out
  out=$(flk volumes backup data --keep-daily -1 2>&1) && fail "took --keep-daily -1"
  assert_contains "$out" "can't be less than 0"
  out=$(flk volumes backup data --keep 0 2>&1) && fail "took --keep 0"
  assert_contains "$out" "keep must be at least 1"
  out=$(flk config set backup_keep_weekly=-2 2>&1) && fail "config set took -2"
  assert_contains "$out" "from 0 to 3650"
  toml_append '[flk.backup]' '  keep_daily = "many"'
  out=$(flk volumes backup data 2>&1) && { sed -i '/^\[flk.backup\]/,$d' "$APP_DIR/flk.toml"; fail "took keep_daily = \"many\""; }
  sed -i '/^\[flk.backup\]/,$d' "$APP_DIR/flk.toml"
  assert_contains "$out" "keep_daily and keep_weekly must be numbers"
}

# mud's host session and lazyflk: every app's backups in one call, and
# only the newest of each volume.
test_backups_of_every_app_in_one_call() {
  flk volumes create allv >/dev/null; flk volumes backup allv >/dev/null || fail "backup"
  sleep 1; flk volumes backup allv >/dev/null || fail "second backup"
  local mine all; mine=$(flk volumes backups --json); all=$("$FLK_BIN" volumes backups --all --json) || fail "--all"
  assert_eq true "$(ruby -rjson -e 'mine, all = ARGV.first(2).map { JSON.parse(_1) }
    puts mine.all? { _1["app"] == ARGV[2] } && all.select { _1["app"] == ARGV[2] } == mine && mine.size >= 2' "$mine" "$all" "$APP")" "--all holds this app's rows, with app"
  assert_eq "1 true" "$("$FLK_BIN" volumes backups --all --latest --json | ruby -rjson -e 'r = JSON.parse($stdin.read).select { _1["app"] == ARGV[0] && _1["volume"] == "allv" }
    puts "#{r.size} #{r[0]["file"] == ARGV[1]}"' "$APP" "$(flk volumes backups allv --json | json_get 0.file)")" "--latest: the newest of each volume"
  assert_eq 1 "$(flk volumes backups allv --latest --json | ruby -rjson -e 'puts JSON.parse($stdin.read).size')" "--latest for one volume"
  assert_contains "$("$FLK_BIN" volumes backups --all --latest | head -n 1)" "APP " "the table names the app"
  local out; out=$("$FLK_BIN" volumes backups --all allv 2>&1) && fail "--all with a volume name"
  assert_contains "$out" "takes no volume names"
  out=$("$FLK_BIN" -a "$APP" volumes backups --all 2>&1) && fail "--all with -a"
  assert_contains "$out" "--all and -a don't go together"
}

# [flk.backup] none: a volume meant to have no backups is left out
# unless named, and the lists say so.
test_a_volume_meant_to_have_no_backups() {
  flk volumes create scratchv >/dev/null
  set_verify ""; toml_append '[flk.backup]' '  none = ["scratchv", "nosuch"]'
  local out; out=$(flk volumes backup 2>&1) || fail "backup: $out"
  assert_contains "$out" "scratchv: left out ([flk.backup] none)"
  assert_contains "$out" "none names 'nosuch'"
  assert_eq 0 "$(flk volumes backups scratchv --json | ruby -rjson -e 'puts JSON.parse($stdin.read).size')" "no backup of it"
  assert_eq "true nil" "$(flk volumes list --json | ruby -rjson -e 'v = JSON.parse($stdin.read)
    puts "#{v.find { _1["name"] == "scratchv" }["no_backup"]} #{v.find { _1["name"] == "data" }["no_backup"].inspect}"')" "no_backup in volumes list --json"
  assert_contains "$(flk volumes list)" "scratchv: meant to have no backups"
  assert_eq true "$(flk context --json | ruby -rjson -e 'puts JSON.parse($stdin.read)["app"]["volumes"].find { _1["name"] == "scratchv" }["no_backup"]')" "context --json"
  flk volumes backup scratchv >/dev/null || fail "named: still backed up"
  assert_eq 1 "$(flk volumes backups scratchv --json | ruby -rjson -e 'puts JSON.parse($stdin.read).size')" "named: backed up"
  set_verify ""; toml_append '[flk.backup]' '  none = "scratchv"'
  out=$(flk volumes backup 2>&1) && fail "a string for none"
  assert_contains "$out" "none is a list of volume names"
  set_verify ""
}

# restore --from FILE: an image from anywhere (a copy kept elsewhere) is
# the backup, over the volume or as a new one.
test_restore_from_a_file() {
  local d="$WORK/from-$RUN_ID" f out
  mkdir -p "$d"; f="$d/elsewhere.ext4"
  cp --sparse=always "$(backups_json | ruby -rjson -e 'puts JSON.parse($stdin.read).find { _1["volume"] == "data" }["path"]')" "$f"
  echo later >"$d/after.txt"; flk files cp "$d/after.txt" data:/ >/dev/null || fail "files cp"
  out=$(flk volumes restore data --from "$f") || fail "restore --from failed: $out"
  assert_contains "$out" "==> Restoring data from $f"
  assert_contains "$out" "flk volumes restore data --discard-previous"
  assert_eq v1 "$(flk files cat data:/data.txt)"
  flk files cat data:/after.txt >/dev/null 2>&1 && fail "the volume still has what came after the backup"
  [[ -f $f ]] || fail "the file was taken, not copied"
  ls "$(vol_path data)".before-restore-* >/dev/null || fail "old image not kept"
  flk volumes restore data --discard-previous >/dev/null
  out=$(flk volumes restore data --from "$f" --as fromfile) || fail "restore --from --as failed: $out"
  assert_eq v1 "$(flk files cat fromfile:/data.txt)"
  assert_contains "$(flk volumes list --json)" '"restored_from": "elsewhere.ext4"'
  # what can't work says so, and changes nothing
  out=$(flk volumes restore data --from "$d/nope.ext4" 2>&1) && fail "restored from a missing file"
  assert_contains "$out" "doesn't exist"
  out=$(flk volumes restore data --from "$d/after.txt" 2>&1) && fail "restored from a text file"
  assert_contains "$out" "isn't an ext4 image"
  out=$(flk volumes restore data latest --from "$f" 2>&1) && fail "took a backup and a file"
  assert_contains "$out" "it goes with the volume only"
  out=$(flk volumes restore data --from "$(vol_path data)" 2>&1) && fail "restored a volume from itself"
  assert_contains "$out" "own image"
  [[ -z $(ls "$(vol_path data)".before-restore-* "$(vol_path data)".restoring 2>/dev/null) ]] || fail "a refused restore left something"
  flk volumes destroy fromfile >/dev/null; rm -rf "$d"
}

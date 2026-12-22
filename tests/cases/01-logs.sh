# Logs and what reads them: flk logs --boot, the console log's rotation,
# log checks, check results, the app's exit status. No VMs, no root.
TIER=fast

setup_file() {
  stage_app hello
  flk launch --no-deploy
}

teardown_file() { destroy_app; }

# enshrouded BUGS #3: flk logs --boot prints from the latest boot marker,
# from console.log.1 when the log rotated since, whatever the app wrote.
test_logs_boot() {
  local md="$FLK_HOME/apps/$APP/machines" out err
  fake_machine() { # ID
    mkdir -p "$md/$1"
    printf '{"id":"%s","name":"%s","tap_index":99,"created_at":"2000-01-01T00:00:0%sZ","config":{"mounts":[]}}' \
      "$1" "$1" "${1#fake}" >"$md/$1/machine.json"
  }
  trap "rm -rf '$md'/fake[12]" EXIT
  fake_machine fake1
  local log="$md/fake1/console.log"
  printf 'first boot\n\n--- flk: booting fake1 (release v1) at T1 ---\nold line\n\n--- flk: booting fake1 (release v2) at T2 ---\nnew 1\nnew 2\nnew 3\n' >"$log"
  out=$(flk logs --boot)
  assert_eq "--- flk: booting fake1 (release v2) at T2 ---" "$(head -n 1 <<<"$out")" "starts at the latest marker"
  assert_eq 4 "$(wc -l <<<"$out")" "lines since the boot"
  assert_eq $'new 2\nnew 3' "$(flk logs --boot -n 2)" "--boot -n 2"
  assert_eq 4 "$(flk logs --boot -n 50 | wc -l)" "-n never reaches before the boot"

  # the boot began before the rotation
  printf 'older\n\n--- flk: booting fake1 (release v3) at T3 ---\nin dot one\n' >"$log.1"
  printf 'after the rotation\nlast\n' >"$log"
  assert_eq $'--- flk: booting fake1 (release v3) at T3 ---\nin dot one\nafter the rotation\nlast' "$(flk logs --boot 2>&1)" "from console.log.1"
  assert_eq $'after the rotation\nlast' "$(flk logs --boot -n 2)" "-n 2 across the rotation"
  assert_eq $'in dot one\nafter the rotation\nlast' "$(flk logs --boot -n 3)" "-n 3 across the rotation"

  # its start is in neither file: all that's kept, and a note on stderr
  printf 'older\nstill older\n' >"$log.1"
  out=$(flk logs --boot 2>"$WORK/logs-boot.err")
  assert_eq $'older\nstill older\nafter the rotation\nlast' "$out" "both files when the marker is gone"
  assert_contains "$(cat "$WORK/logs-boot.err")" "first lines have rotated out"
  rm "$log.1"
  out=$(flk logs --boot 2>&1)
  assert_eq $'after the rotation\nlast' "$out" "no marker, no console.log.1: the log, no note"

  # a marker across the edge of a 1MB read, and more than one read back
  ruby -e 'mark = "--- flk: booting fake1 (release v4) at T4 ---\n"
    line = "noise noise noise noise noise\n"
    body = line * ((1_048_576 + 5 - mark.size) / line.size)
    body += "x" * (1_048_576 + 5 - mark.size - body.size - 1) + "\n"
    File.write(ARGV[0], "before\n\n" + mark + body)
    File.write(ARGV[1], "--- flk: booting fake1 (release v5) at T5 ---\n" + line * 80_000)' "$log" "$log.big"
  assert_eq "--- flk: booting fake1 (release v4) at T4 ---" "$(flk logs --boot | sed -n 1p)" "marker across a read's edge"
  mv "$log.big" "$log"
  assert_eq 80001 "$(flk logs --boot | wc -l)" "marker 2MB back"
  assert_eq 0 "$(flk logs --boot | grep -c before || true)" "nothing from before the boot"
  out=$(set +o pipefail; flk logs --boot 2>&1 | head -n 2)
  assert_eq $'--- flk: booting fake1 (release v5) at T5 ---\nnoise noise noise noise noise' "$out" "a closed pipe ends it quietly"

  # following goes on from where the printing stopped
  printf 'x\n\n--- flk: booting fake1 (release v6) at T6 ---\nbooted\n' >"$log"
  (sleep 1; echo "written later" >>"$log") &
  local rc=0
  out=$(timeout 3 "$FLK_BIN" -a "$APP" logs --boot -f 2>&1) || rc=$?
  wait
  assert_eq 124 "$rc" "--boot -f keeps following"
  assert_eq $'--- flk: booting fake1 (release v6) at T6 ---\nbooted\nwritten later' "$out" "--boot -f"

  # two machines: each one's boot under its own header, as tail prints them
  fake_machine fake2
  printf 'gone\n\n--- flk: booting fake2 (release v1) at T7 ---\nsecond machine\n' >"$md/fake2/console.log"
  out=$(flk logs --boot)
  assert_eq "==> $log <==
--- flk: booting fake1 (release v6) at T6 ---
booted
written later

==> $md/fake2/console.log <==
--- flk: booting fake2 (release v1) at T7 ---
second machine" "$out" "two machines"
  assert_eq $'--- flk: booting fake2 (release v1) at T7 ---\nsecond machine' "$(flk logs --boot -i fake2)" "-i with --boot"
}

# spaceengineers BUGS #8: a follower takes up the app's new machines and
# drops destroyed ones; with -i it ends when its machine is gone.
test_logs_follow_keeps_up_with_machines() {
  local md="$FLK_HOME/apps/$APP/machines" out rc=0
  fake_machine() { # ID
    mkdir -p "$md/$1"
    printf '{"id":"%s","name":"%s","tap_index":99,"created_at":"2000-01-01T00:00:0%sZ","config":{"mounts":[]}}' \
      "$1" "$1" "${1#fake}" >"$md/$1/machine.json"
  }
  trap "rm -rf '$md'/fake[345]" EXIT
  fake_machine fake3
  local log="$md/fake3/console.log" new="$md/fake4/console.log"
  printf 'one\ntwo\nthree\n' >"$log"
  ( sleep 1; echo "old machine, later" >>"$log"
    sleep 0.6; echo "before the rotation" >>"$log"; mv "$log" "$log.1"; echo "after the rotation" >"$log"
    sleep 0.6; echo "its last words" >>"$log"; rm -rf "$md/fake3"
    fake_machine fake4; echo "new machine" >"$new"
    sleep 2; echo "new machine, later" >>"$new" ) &
  out=$(timeout 7 "$FLK_BIN" -a "$APP" logs -f -n 2 2>&1) || rc=$?
  wait
  assert_eq 124 "$rc" "the follower outlives its first machine"
  assert_eq "two
three
old machine, later
before the rotation
after the rotation
its last words

==> $new <==
new machine
new machine, later" "$out" "rotated, destroyed, and the new machine from its first line"

  # two machines from the start: tail's headers, then one whenever the output changes log
  fake_machine fake5
  local log5="$md/fake5/console.log"
  printf 'a\nb\n' >"$log5"
  ( sleep 1; echo "more from 4" >>"$new"; sleep 0.6; echo "more from 5" >>"$log5"; echo "and more" >>"$log5" ) &
  rc=0; out=$(timeout 3 "$FLK_BIN" -a "$APP" logs -f -n 1 2>&1) || rc=$?
  wait
  assert_eq 124 "$rc"
  assert_eq "==> $new <==
new machine, later

==> $log5 <==
b

==> $new <==
more from 4

==> $log5 <==
more from 5
and more" "$out" "two machines followed"
  assert_eq "" "$(timeout 2 "$FLK_BIN" -a "$APP" logs -f -n 0 2>&1 | grep -v -e '^==> ' -e '^$' || true)" "-n 0 -f prints nothing old"

  # -i: one machine only, and an end when it is gone
  ( sleep 1; echo "bye" >>"$log5"; echo "not followed" >>"$new"; sleep 0.3; rm -rf "$md/fake5" ) &
  rc=0; out=$(timeout 6 "$FLK_BIN" -a "$APP" logs -f -n 0 -i fake5 2>&1) || rc=$?
  wait
  assert_eq 1 "$rc" "-i ends when its machine is destroyed"
  assert_contains "$out" "bye"
  assert_contains "$out" "machine fake5 of $APP is gone"
  [[ $out != *"not followed"* ]] || fail "-i followed another machine: $out"
}

test_logpipe_rotates() {
  local d; d=$(mktemp -d "$WORK/logpipe.XXXX")
  seq 1 5000 | "$FLK_SRC/libexec/flk-logpipe" "$d/console.log" 10000
  (($(stat -c %s "$d/console.log") <= 10010)) || fail "console.log grew past the limit"
  [[ -s $d/console.log.1 ]] || fail "no console.log.1"
  assert_eq 5000 "$(tail -n 1 "$d/console.log")" "last line kept"
  printf 'partial' | "$FLK_SRC/libexec/flk-logpipe" "$d/p.log" 100
  assert_eq partial "$(cat "$d/p.log")" "unterminated last line"
}

# d.flkforge BUGS #2: console lines end in \r\r\n, so a log check ending in
# `$` never matched; only lines since the last boot count.
test_log_check_regex_anchors() {
  local d="$WORK/logcheck-$RUN_ID"; mkdir -p "$d"
  printf 'fake: Server ready\r\r\n--- flk: booting v2\r\r\nfake: starting\r\r\nfake: Server ready\r\r\n' >"$d/console.log"
  local got; got=$(ruby -I"$FLK_SRC/lib" -rflk -e '
    m = Struct.new(:dir) { def path(n) = File.join(dir, n) }.new(ARGV[0])
    cli = Flk::CLI.allocate
    puts ARGV[1..].map { cli.send(:check_passes?, m, { "type" => "log", "match" => _1 }) }.join(" ")' \
    "$d" '^fake: Server ready$' 'Server ready$' '^fake: starting$' 'ready\z' '^nope$')
  assert_eq "true true true false false" "$got" "anchored log checks"
}

# [flk] log_max_mb can keep a boot of hundreds of MB, so flk check reads it
# 1MB at a time: a line is found wherever it is, `$` is a line's end and
# never where a read stopped, and a match across two reads counts. Console
# bytes are UTF-8: a regex with "é" raised on a log that had such a byte.
test_log_check_reads_a_big_boot() {
  local d="$WORK/biglog-$RUN_ID"; mkdir -p "$d"
  local got; got=$(ruby -I"$FLK_SRC/lib" -rflk -e '
    m = Struct.new(:dir) { def path(n) = File.join(dir, n) }.new(ARGV[0])
    cli = Flk::CLI.allocate
    log = m.path("console.log")
    match = ->(re) { cli.send(:boot_log_match?, m, Regexp.new(re)) }
    filler = ("x" * 98 + "\r\n") * 30_000 # 3MB
    out = []

    # the boot began in console.log.1 and goes on in console.log
    File.binwrite("#{log}.1", "the old boot\n\n--- flk: booting m (release v2) at T ---\nearly line\r\n" + filler)
    File.binwrite(log, filler + "late line\r\n" + filler)
    out << %w[^early\ line$ ^late\ line$ old\ boot ^nope$].map(&match).join(" ")

    # a read stops right after "Done", in the middle of a line
    piece = Flk::CLI::LOG_PIECE
    File.delete("#{log}.1")
    File.binwrite(log, "a" * (piece - 5) + "\n" + "Done loading\r\nnext\r\n" + filler)
    out << %w[Done$ ^Done\ loading$ loading\nnext].map(&match).join(" ")

    # a match over two lines, one in each read
    File.binwrite(log, "a" * (piece - 7) + "\n" + "lineA\n" + "lineB\n" + filler)
    out << match.call("lineA\nlineB").to_s

    # a regex and a log outside ASCII, and a byte that is no text at all
    File.binwrite(log, "\n--- flk: booting m ---\ncaf\xC3\xA9 ready \xFF\r\n")
    out << [match.call("^café ready"), cli.send(:check_passes?, m, { "type" => "log", "match" => "^café ready" })].join(" ")
    puts out' "$d" 2>&1) || fail "$got"
  assert_eq $'true true false false\nfalse true true\ntrue\ntrue true' "$got" "log checks over a big boot"
}

# Health while running (enshrouded #3): what flk check keeps per machine,
# what counts as a change, and when --due tries a check. No VM: the store
# and the clock, with a stand-in machine.
test_check_results_and_due() {
  local d="$WORK/checks-$RUN_ID"; mkdir -p "$d"
  local got; got=$(ruby -I"$FLK_SRC/lib" -rflk -e '
    C = Flk::Checks
    m = Struct.new(:dir, :h) { def path(n) = File.join(dir, n) }.new(ARGV[0], { "started_at" => "2026-11-20T10:00:00Z" })
    tcp = { "name" => "port", "type" => "tcp", "grace_period" => 60, "interval" => 300 }
    t = Time.utc(2026, 11, 20, 10, 5)
    out = []
    out << C.record(m, tcp, true, now: t).inspect                 # first pass of the boot
    out << C.record(m, tcp, true, now: t + 60).inspect            # still passing: no change
    out << C.record(m, tcp, false, "refused", now: t + 120).inspect
    out << C.record(m, tcp, false, "refused", now: t + 180).inspect # still failing: said once
    r = C.results(m)["port"]
    out << [r["ok"], r["at"], r["since"], r["detail"]].join(",")
    out << C.record(m, tcp, true, now: t + 240).inspect
    out << C.results(m)["port"].key?("detail").to_s
    m.h["started_at"] = "2026-11-20T11:00:00Z"                    # it booted again
    out << C.results(m).size.to_s
    out << C.record(m, tcp, false, "refused", now: t + 4000).inspect # a first result can be a failure
    puts out.join(" ")

    boot = Time.utc(2026, 11, 20, 10)
    ok = ->(at) { { "ok" => true, "at" => at.utc.iso8601 } }
    log = tcp.merge("type" => "log")
    puts [C.due?(tcp.merge("interval" => nil), nil, boot, boot + 900),   # no interval: never
          C.due?(tcp, nil, boot, boot + 30),                              # no result yet, in its grace period
          C.due?(tcp, nil, boot, boot + 61),                              # grace over
          C.due?(tcp, ok[boot + 100], boot, boot + 200),                  # checked 100s ago, every 300s
          C.due?(tcp, ok[boot + 100], boot, boot + 390),                  # 290s ago: within the slack
          C.due?(tcp, { "ok" => false, "at" => (boot + 100).iso8601 }, boot, boot + 130), # failing: every run
          C.due?(log, ok[boot + 100], boot, boot + 9000),                 # a log check that passed stays passed
          C.due?(log, { "ok" => false, "at" => (boot + 100).iso8601 }, boot, boot + 130)].join(" ")' "$d")
  assert_eq ":passed nil :failed nil false,2026-11-20T10:08:00Z,2026-11-20T10:07:00Z,refused :recovered false 0 :failed" \
    "$(sed -n 1p <<<"$got")" "results and changes"
  assert_eq "false false true false true true false true" "$(sed -n 2p <<<"$got")" "due?"
}

# The guest init's wait for the app (share/init.sh wait_app) gives the app's
# own exit status however it went: at once, before init looked (this was
# logged as status 0, about 1 quick-exit boot in 60), or just as a stop
# signal arrived. Run in every shell an image might bring as /bin/sh.
test_init_reports_the_apps_exit_status() {
  local want="plain=5 gone_before_we_wait=3 status_127=127 not_there_when_asked=3 signal_then_later=7 signal_then_gone=5 "
  local sh ran=0
  for sh in dash bash "busybox sh"; do
    command -v "${sh%% *}" >/dev/null || continue
    assert_eq "$want" "$($sh "$TESTS/lib/waitapp.sh" "$FLK_SRC/share/init.sh")" "wait_app under $sh"
    ran=$((ran + 1))
  done
  ((ran > 0)) || skip_test "no dash, bash or busybox here"
}

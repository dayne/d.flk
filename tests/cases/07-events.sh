# The event log itself, in a state dir of its own (FLK_HOME): writing,
# reading, filters, rotation, and --follow across a rotation. No VMs.
TIER=fast

EH="$WORK/events-home-$RUN_ID"
ev() { FLK_HOME="$EH" "$FLK_BIN" "$@"; }
emit() { # emit TYPE APP [DETAIL]
  FLK_HOME="$EH" ruby -I"$FLK_SRC/lib" -rflk -e 'Flk::Events.emit(ARGV[0], app: ARGV[1], machine: "m1", release: 3, detail: ARGV[2])' "$@"
}

teardown_file() { rm -rf "$EH"; }

test_write_and_read() {
  mkdir -p "$EH"
  assert_eq "No events" "$(ev events --all)"
  emit machine.started app1 "booted"
  emit machine.stopped app2
  local out; out=$(ev events --all --json)
  assert_eq 2 "$(wc -l <<<"$out")" "one line per event"
  assert_eq machine.started "$(head -1 <<<"$out" | json_get type)"
  assert_eq 3 "$(head -1 <<<"$out" | json_get release)"
  assert_eq app1 "$(ev -a app1 events --json | json_get app)" "-a filters"
  assert_contains "$(ev events --all)" "app2  m1  machine.stopped  v3"
  local err; err=$(FLK_HOME="$EH" ruby -I"$FLK_SRC/lib" -rflk -e 'Flk::Events.emit("machine.flew", app: "x")' 2>&1) &&
    fail "an unknown type was accepted"
  assert_contains "$err" "unknown event type"
}

test_since_and_lines() {
  sleep 1.1
  local mark; mark=$(date -u +%Y-%m-%dT%H:%M:%S.000Z)
  emit deploy.started app1
  assert_eq 1 "$(ev events --all --json --since "$mark" | wc -l)" "--since ISO"
  assert_eq 3 "$(ev events --all --json --since 1h | wc -l)" "--since duration"
  assert_eq 2 "$(ev events --all --json -n 2 | wc -l)" "-n"
  local out; out=$(ev events --since yesterdayish 2>&1) && fail "accepted a bad --since"
  assert_contains "$out" "--since takes"
}

test_rotation_keeps_reading_both_files() {
  FLK_HOME="$EH" ruby -I"$FLK_SRC/lib" -rflk -e '
    Flk::Events.send(:remove_const, :MAX_BYTES); Flk::Events.const_set(:MAX_BYTES, 2000)
    40.times { |i| Flk::Events.emit("machine.started", app: "rot", detail: "n#{i}") }'
  [[ -f $EH/events.jsonl.1 ]] || fail "no rotation"
  [[ $(stat -c %s "$EH/events.jsonl") -lt 2500 ]] || fail "current file wasn't cut"
  local out; out=$(ev -a rot events --json -n 1000)
  assert_contains "$(tail -1 <<<"$out")" '"n39"' "newest last"
}

test_follow_sees_new_events_and_rotations() {
  local out="$WORK/follow-$RUN_ID.txt" pid
  ( FLK_HOME="$EH" exec "$FLK_BIN" -a fol events --follow --json >"$out" ) &
  pid=$!
  sleep 1
  emit check.passed fol "first"
  mv "$EH/events.jsonl" "$EH/events.jsonl.1"   # what rotation does
  emit check.failed fol "after rotation"
  wait_until 5 grep -q "after rotation" "$out" || { kill $pid; fail "follow missed events: $(cat "$out")"; }
  kill $pid; wait $pid 2>/dev/null || true
  assert_contains "$(cat "$out")" '"first"'
}

# gamebus #7: one line that is no event sits between the history a
# follower starts with and what happens from then on.
types_of() { ruby -rjson -e 'puts $stdin.each_line.map { |l| e = JSON.parse(l); e["detail"] || e["type"] }.join(" ")' <"$1"; }
follow_to() { # FILE ARGS...: follow into FILE until killed; sets pid
  local f=$1; shift
  ( FLK_HOME="$EH" exec "$FLK_BIN" events --follow "$@" >"$f" ) &
  pid=$!
}

test_follow_says_where_live_begins() {
  local out="$WORK/live-$RUN_ID.txt" pid mark
  emit check.passed liv "old1"; emit check.passed liv "old2"
  follow_to "$out" -a liv --json --since 1h
  wait_until 5 grep -q follow.live "$out" || { kill $pid; fail "no follow.live line: $(cat "$out")"; }
  emit check.failed liv "new1"
  wait_until 5 grep -q new1 "$out" || { kill $pid; fail "follow missed the new event"; }
  kill $pid; wait $pid 2>/dev/null || true
  assert_eq "old1 old2 follow.live new1" "$(types_of "$out")" "history, the line, then new"
  mark=$(grep follow.live "$out")
  assert_eq "at type" "$(ruby -rjson -e 'puts JSON.parse(ARGV[0]).keys.sort.join(" ")' "$mark")" "the line's keys"
  [[ $(json_get at <<<"$mark") =~ ^20[0-9-]+T[0-9:]+\.[0-9]{3}Z$ ]] || fail "at isn't UTC with milliseconds: $mark"

  # no history at all: the line still comes, and first
  follow_to "$out" -a liv --json -n 0
  wait_until 5 grep -q follow.live "$out" || { kill $pid; fail "no follow.live line with an empty backlog"; }
  emit check.failed liv "new2"
  wait_until 5 grep -q new2 "$out" || { kill $pid; fail "follow missed the new event"; }
  kill $pid; wait $pid 2>/dev/null || true
  assert_eq "follow.live new2" "$(types_of "$out")" "empty backlog"

  # it is never stored, and plain text has no such line
  [[ $(ev events --all --json -n 1000) != *follow.live* ]] || fail "follow.live was stored"
  follow_to "$out" -a liv -n 1
  wait_until 5 grep -q new2 "$out" || { kill $pid; fail "plain follow printed nothing"; }
  kill $pid; wait $pid 2>/dev/null || true
  [[ $(cat "$out") != *follow.live* ]] || fail "plain text has the line: $(cat "$out")"
  ruby -I"$FLK_SRC/lib" -rflk -e 'exit(Flk::Events::TYPES.key?(Flk::Events::LIVE) ? 1 : 0)' || fail "follow.live is an event type"
}

# minecraft.flk #12: stop-all stops its machines in a thread each, and
# the reason is theirs: the first one done doesn't take it from the rest.
test_reason_is_kept_per_thread() {
  mkdir -p "$EH"
  FLK_HOME="$EH" ruby -I"$FLK_SRC/lib" -rflk -e '
    E = Flk::Events
    stopped = ->(id) { E.machine("machine.stopped", Struct.new(:app, :id, :release).new(Struct.new(:name).new("thr"), id, 1)) }
    # the first to start is done second, the last one long after it
    [0.3, 0.1, 0.8].each_with_index.map do |secs, i|
      Thread.new { E.because("stop-all") { sleep secs; stopped.call("m#{i}") } }.tap { sleep 0.03 }
    end.each(&:join)
    stopped.call("later")
    E.because("deploy") { E.because("backup") { stopped.call("inner") }; stopped.call("outer") }
  ' || fail "the events were not written"
  local got; got=$(ev -a thr events --json | ruby -rjson -e 'puts $stdin.each_line.map { e = JSON.parse(_1); "#{e["machine"]}=#{e["reason"]}" }.sort.join(" ")')
  assert_eq "inner=backup later=stop m0=stop-all m1=stop-all m2=stop-all outer=deploy" "$got" "reasons"
}

# lazyflk sprint 10: a boot of the host apart from a restart of flk's
# units. The boot id and systemctl are faked; nothing is stopped.
test_host_events_tell_a_boot_from_a_unit_restart() {
  local hh="$WORK/host-home-$RUN_ID"; mkdir -p "$hh/bin"
  printf '#!/bin/sh\ncat "%s/sys" 2>/dev/null\n' "$hh" >"$hh/bin/systemctl"; chmod +x "$hh/bin/systemctl"
  unit() { FLK_HOME="$hh" FLK_BOOT_ID_FILE="$hh/boot" INVOCATION_ID=flkt PATH="$hh/bin:$PATH" "$FLK_BIN" "$@" >/dev/null; }
  echo boot-1 >"$hh/boot"; echo running >"$hh/sys"
  unit resume || fail "resume failed"          # no record yet: can't tell
  unit stop-all; unit resume                   # a restart of the units
  echo stopping >"$hh/sys"; unit stop-all; unit stop-all   # a shutdown: two units, one event
  echo boot-2 >"$hh/boot"; echo starting >"$hh/sys"; unit resume   # the boot after it
  FLK_HOME="$hh" FLK_BOOT_ID_FILE="$hh/boot" "$FLK_BIN" resume >/dev/null   # by hand: no event
  FLK_HOME="$hh" FLK_BOOT_ID_FILE="$hh/boot" "$FLK_BIN" stop-all >/dev/null
  local got; got=$(FLK_HOME="$hh" "$FLK_BIN" events --all --json | ruby -rjson -e '
    puts $stdin.each_line.map { e = JSON.parse(_1)
      raise "app" unless e["app"].nil? && e.key?("app")
      raise "booted_at" if e["type"] == "host.started" && e["booted_at"] !~ /\A\d{4}-\d\d-\d\dT[\d:]+Z\z/
      "#{e["type"].sub("host.", "")}=#{(e.key?("boot") ? e["boot"] : e["shutdown"]).inspect}" }.join(" ")')
  rm -rf "$hh"
  assert_eq "started=nil stopping=false started=false stopping=true started=true" "$got" "host events"
}

# last: it adds to the log the tests above count
test_detail_is_one_line() {
  mkdir -p "$EH"
  emit backup.copy_failed app3 $'copy to host:/x failed: No route to host\nrsync: connection unexpectedly closed\n\n'
  assert_eq "copy to host:/x failed: No route to host · rsync: connection unexpectedly closed" \
    "$(ev -a app3 events --json | json_get detail)"
}

# CLI surface: help generated from the command table, strict arguments,
# --json output, no hangs without a terminal. No VMs, no root.
TIER=fast

setup_file() {
  stage_app hello
  flk launch --no-deploy
}

teardown_file() { destroy_app; }

# every command / subcommand in the table has a handler and working help
test_command_table_complete() {
  ruby -I"$FLK_SRC/lib" -rflk -e '
    cli = Flk::CLI.new
    Flk::Commands.all.each do |c|
      (c[:subs] || [nil]).each do |s|
        h = Flk::Commands.handler(c, s)
        abort "no handler #{h} for flk #{c[:name]} #{s&.dig(:name)}" unless cli.respond_to?(h, true)
        Array((s || c)[:opts]).each { Flk::Commands.key(_1) }
      end
      abort "#{c[:name]}: default_sub not a subcommand" if c[:default_sub] && !Flk::Commands.find(c[:default_sub], c[:subs])
    end'
  local name
  for name in $(ruby -I"$FLK_SRC/lib" -rflk -e 'puts Flk::Commands.all.map { _1[:name] }'); do
    assert_contains "$("$FLK_BIN" help "$name")" "Usage: flk $name" "flk help $name"
    assert_contains "$("$FLK_BIN" "$name" --help)" "Usage: flk $name" "flk $name --help"
  done
}

test_short_help_lists_commands() {
  local out; out=$("$FLK_BIN" help)
  assert_contains "$out" "context"
  assert_contains "$out" "flk help --all"
  assert_eq "$out" "$("$FLK_BIN")" "bare flk = flk help"
}

test_help_all_is_complete() {
  local out; out=$("$FLK_BIN" help --all)
  [[ $out != *"{{"* ]] || fail "unfilled placeholder in help --all"
  local name
  for name in $(ruby -I"$FLK_SRC/lib" -rflk -e 'puts Flk::Commands.all.map { _1[:name] }'); do
    assert_contains "$out" "#### flk $name" "help --all section for $name"
  done
  "$FLK_BIN" help --all --json | json_get commands.0.name >/dev/null || fail "help --all --json isn't JSON"
}

test_unknown_arguments_rejected() {
  local out
  out=$(flk status --jsno 2>&1) && fail "accepted --jsno"
  assert_contains "$out" "did you mean --json"
  out=$(flk stauts 2>&1) && fail "accepted 'stauts'"
  assert_contains "$out" "did you mean 'status'"
  out=$(flk machine strat 2>&1) && fail "accepted 'machine strat'"
  assert_contains "$out" "did you mean 'start'"
  out=$(flk status extra 2>&1) && fail "accepted an extra argument"
  assert_contains "$out" "unexpected argument 'extra'"
  out=$(flk volumes create 2>&1) && fail "accepted volumes create without a name"
  assert_contains "$out" "missing arguments"
}

# OptionParser hands a literal --no-x switch false; flk must treat it as given
test_no_flags_are_true() {
  local out; out=$(flk launch --no-deploy 2>&1)
  assert_contains "$out" "Next: "
  assert_eq "[]" "$(flk releases --json | tr -d ' \n')" "no release from launch --no-deploy"
}

test_json_outputs_for_a_fresh_app() {
  assert_eq "$APP" "$(flk status --json | json_get app.name)" "status --json"
  assert_eq "[]" "$(flk machine list --json | tr -d ' \n')" "machine list --json"
  assert_eq "[]" "$(flk volumes list --json | tr -d ' \n')" "volumes list --json"
  assert_eq "[]" "$(flk secrets list --json | tr -d ' \n')" "secrets list --json"
  flk ports list --json | json_get active >/dev/null
  "$FLK_BIN" apps list --json | ruby -rjson -e 'exit JSON.parse($stdin.read).any? { _1["name"] == ARGV[0] }' "$APP" ||
    fail "apps list --json lacks $APP"
}

test_context_for_a_fresh_app() {
  local c; c=$(flk context --json)
  assert_eq "$APP" "$(json_get app.name <<<"$c")" app
  assert_eq true "$(json_get app.registered <<<"$c")" registered
  assert_contains "$(json_get next_steps <<<"$c")" "flk deploy" "next steps"
  assert_contains "$(flk context)" "## Next steps" "text context"
  # next_steps_detail (lazyflk): the same steps, each with what it's about and its kind
  ruby -rjson -e 'c = JSON.parse($stdin.read); d = c["next_steps_detail"]
    abort "detail #{d.size} vs #{c["next_steps"].size}" unless d.map { _1["text"] } == c["next_steps"]
    abort "kinds: #{d}" unless d.all? { %w[problem optional stopped setup info ok].include?(_1["kind"]) && _1.key?("app") && _1.key?("machine") }
    abort "no setup step for #{ARGV[0]}: #{d}" unless d.any? { _1["kind"] == "setup" && _1["app"] == ARGV[0] }' "$APP" <<<"$c" ||
    fail "next_steps_detail"
  c=$(flk context --all --no-host --json)
  ruby -rjson -e 'c = JSON.parse($stdin.read); d = c["next_steps_detail"]
    abort "--all: detail texts differ from next_steps" unless d.map { _1["text"] } == c["next_steps"]' <<<"$c" || fail "--all detail"
}

test_context_without_an_app() {
  local out; out=$(cd "$WORK" && "$FLK_BIN" context)
  assert_contains "$out" "config: none"
  assert_contains "$out" "flk launch"
}

test_no_hangs_without_a_terminal() {
  local out
  out=$(timeout 5 "$FLK_BIN" apps destroy "$APP" </dev/null 2>&1) && fail "destroyed without --yes"
  [[ $? != 124 ]] || fail "apps destroy waited for input"
  assert_contains "$out" "pass --yes"
  out=$(timeout 5 "$FLK_BIN" -a "$APP" console </dev/null 2>&1) && fail "console ran without a terminal"
  assert_contains "$out" "interactive terminal"
  assert_contains "$out" "--send TEXT" "points agents at --send"
  out=$("$FLK_BIN" -a "$APP" console --wait-log x 2>&1) && fail "--wait-log without --send"
  assert_contains "$out" "go with --send"
  mkdir -p "$FLK_HOME/apps/$APP/machines/fake"
  printf '{"id":"fake","name":"fake","tap_index":99,"created_at":"2000-01-01T00:00:00Z","config":{"mounts":[]}}' \
    >"$FLK_HOME/apps/$APP/machines/fake/machine.json"
  echo "boot line" >"$FLK_HOME/apps/$APP/machines/fake/console.log"
  out=$(timeout 5 "$FLK_BIN" -a "$APP" logs 2>&1); local rc=$?
  rm -rf "$FLK_HOME/apps/$APP/machines/fake"
  ((rc != 124)) || fail "flk logs kept following without a terminal"
  assert_contains "$out" "boot line" "logs output"
}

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

# A deploy that can't place its machines fails before the (slow) build and
# records no release, so the next deploy doesn't inherit an empty vN.
test_deploy_checks_volumes_before_building() {
  stage_app hello own
  trap destroy_app EXIT
  toml_append '[[mounts]]' '  source = "data"' '  destination = "/data"'
  flk launch --no-deploy >/dev/null
  local out
  out=$(cd "$WORK" && "$FLK_BIN" -a "$APP" deploy 2>&1) && fail "deployed without the volume [[mounts]] needs"
  assert_contains "$out" "not enough free volumes for [[mounts]] source 'data'"
  assert_contains "$out" "flk volumes create data --size 1"
  [[ $out != *"==> Building"* && $out != *"==> Release"* ]] || fail "started building before checking volumes"
  assert_eq "[]" "$(flk releases --json | tr -d ' \n')" "releases after the failed deploy"
  [[ -z $(ls "$FLK_HOME/apps/$APP/images" 2>/dev/null) ]] || fail "left an image behind"
}

# Ubuntu/Debian podman has no search registries: FROM ruby:3.3 fails to
# resolve. doctor warns, and deploy turns podman's error into the fix.
no_registries() { CONTAINERS_REGISTRIES_CONF=/dev/null "$@"; }

test_short_image_names_explained() {
  command -v podman >/dev/null && [[ ${FLK_ENGINE:-podman} == podman ]] || skip_test "podman only"
  no_registries podman info --format '{{json .Registries}}' | grep -q '"search"' &&
    skip_test "can't hide this host's search registries (drop-in dir?)"
  assert_contains "$(no_registries "$FLK_BIN" doctor --json)" "can't resolve short image names" "doctor warning"

  stage_app hello own
  trap destroy_app EXIT
  echo 'FROM ruby:3.3' >"$APP_DIR/Dockerfile"
  flk launch --no-deploy >/dev/null
  local out
  out=$(cd "$APP_DIR" && no_registries "$FLK_BIN" deploy 2>&1) && fail "deploy resolved ruby:3.3 without registries"
  assert_contains "$out" 'short image name "ruby:3.3"'
  assert_contains "$out" "registries.conf.d/50-flk-docker-io.conf"
  assert_contains "$out" "FROM docker.io/library/ruby:3.3"
  assert_eq "[]" "$(flk releases --json | tr -d ' \n')" "no release from the failed build"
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

# Volumes outside flk's state dir: created with --path, filled --from-dir,
# or imported. flk never deletes their files unless told to.
test_external_volumes() {
  local d; d=$(mktemp -d "$WORK/vols.XXXX")
  flk volumes create ext --size 1 --path "$d/ext.ext4" >/dev/null
  [[ -f $d/ext.ext4 ]] || fail "--path didn't create the file"
  assert_contains "$(flk volumes list)" "$d/ext.ext4" "volumes list shows the external file"
  assert_eq true "$(flk volumes list --json | json_get 0.external)" "external flag"

  local out
  touch "$d/other.ext4"
  out=$(flk volumes create ext2 --path "$d/other.ext4" 2>&1) && fail "overwrote an existing file"
  assert_contains "$out" "already exists"
  out=$(flk volumes import again --path "$d/ext.ext4" 2>&1) && fail "registered one file twice"
  assert_contains "$out" "is already volume"
  out=$(flk volumes create inroot --path "$FLK_HOME/x.ext4" 2>&1) && fail "accepted a --path inside FLK_HOME"
  assert_contains "$out" "inside flk's state dir"

  out=$(flk volumes destroy ext)
  assert_contains "$out" "file kept at $d/ext.ext4"
  [[ -f $d/ext.ext4 ]] || fail "destroy deleted an external file"

  flk volumes import ext --path "$d/ext.ext4" >/dev/null
  assert_eq 1 "$(flk volumes list --json | json_get 0.size_gb)" "imported size"
  flk volumes destroy ext --delete-data >/dev/null
  [[ ! -e $d/ext.ext4 ]] || fail "--delete-data kept the file"

  head -c 1M /dev/zero >"$d/junk.img"
  out=$(flk volumes import junk --path "$d/junk.img" 2>&1) && fail "imported a non-ext4 file"
  assert_contains "$out" "isn't an ext4 image"
}

test_volume_from_dir() {
  local d; d=$(mktemp -d "$WORK/fromdir.XXXX")
  mkdir -p "$d/src/world" && echo level >"$d/src/world/level.dat"
  flk volumes create seeded --size 1 --path "$d/seeded.ext4" --from-dir "$d/src" >/dev/null
  debugfs -R "cat /world/level.dat" "$d/seeded.ext4" 2>/dev/null | grep -q level || fail "level.dat not in the volume"
  flk volumes destroy seeded --delete-data >/dev/null
  truncate -s 2G "$d/src/big" # sparse: 2GB to du -b, nothing on disk
  local out
  out=$(flk volumes create toobig --size 1 --from-dir "$d/src" 2>&1) && fail "filled a 1GB volume from 2GB"
  assert_contains "$out" "too much for a 1GB volume"
}

# flk machine extend on a stopped machine's root disk: grows the file and
# the filesystem, keeps its files, never shrinks. No VM: a made-up machine.
test_machine_extend_grows_the_root_disk() {
  local d="$FLK_HOME/apps/$APP/machines/fakeroot" out
  mkdir -p "$d" "$WORK/root-$RUN_ID"
  echo kept >"$WORK/root-$RUN_ID/installed"
  printf '{"id":"fakeroot","name":"fakeroot","tap_index":98,"created_at":"2000-01-01T00:00:00Z","config":{"mounts":[]}}' >"$d/machine.json"
  truncate -s 16M "$d/rootfs.ext4"
  PATH=$PATH:/sbin:/usr/sbin mkfs.ext4 -q -F -d "$WORK/root-$RUN_ID" "$d/rootfs.ext4" 2>/dev/null
  assert_eq 16 "$(flk machine list --json | json_get 0.root_disk_mb)" "root_disk_mb"
  out=$(flk machine extend 2>&1) && fail "extended without an ID"
  assert_contains "$out" "usage: flk machine extend ID"
  out=$(flk machine extend fakeroot 2>&1) && fail "extended without --size"
  assert_contains "$out" "--size GB is required"
  out=$(flk machine extend fakeroot --size 1) || fail "extend failed: $out"
  assert_contains "$out" "root disk 0GB -> 1GB"
  assert_contains "$out" "rootfs_extra_mb"
  assert_contains "$out" "Next: flk machine start fakeroot"
  assert_eq $((1024 ** 3)) "$(stat -c %s "$d/rootfs.ext4")" "image size"
  assert_eq 1024 "$(flk machine list --json | json_get 0.root_disk_mb)" "root_disk_mb after"
  assert_eq $((1024 ** 3 / 4096)) "$(PATH=$PATH:/sbin:/usr/sbin dumpe2fs -h "$d/rootfs.ext4" 2>/dev/null | awk '/^Block count:/ {print $3 * 1}')" "filesystem blocks (4K)"
  assert_eq kept "$(PATH=$PATH:/sbin:/usr/sbin debugfs -R 'cat /installed' "$d/rootfs.ext4" 2>/dev/null)" "files kept"
  out=$(flk machine extend fakeroot --size 1 2>&1) && fail "extended to the size it has"
  assert_contains "$out" "it only grows (--size 2 or more)"
  rm -rf "$d"
}

# Host checks while the host runs (health-design.md step 3): flk check
# --host keeps doctor's results by id and sends an event when one
# changes. All of it in a throwaway state dir with doctor stubbed, so the
# real host's store and event stream never hear of it.
test_host_checks_report_changes() {
  local d="$WORK/hostchecks-$RUN_ID"; mkdir -p "$d"
  local got; got=$(env -u FLK_HOST_CONFIG FLK_HOME="$d" FLK_HOST_CONFIRM=0 ruby -I"$FLK_SRC/lib" -rflk -e '
    H = Flk::HostChecks
    row = ->(id, status, label = id, hint = nil) { { "id" => id, "label" => label, "status" => status, "hint" => hint } }
    t = Time.utc(2026, 11, 22, 10)
    say = ->(rows) { rows.select { _1["changed"] }.map { "#{_1["id"]}=#{_1["changed"]}" }.join(",").then { _1.empty? ? "-" : _1 } }
    out = []
    # the first run takes stock: a host that already warns says nothing new
    out << say.call(H.record([row["bridge", "pass"], row["backup_dir", "warn"]], now: t))
    out << say.call(H.record([row["bridge", "fail"], row["backup_dir", "warn"]], now: t + 300))
    out << say.call(H.record([row["bridge", "fail"], row["backup_dir", "warn"]], now: t + 600)) # still failing: said once
    out << H.stored["checks"]["bridge"]["since"]
    out << say.call(H.record([row["bridge", "pass"], row["backup_dir", "fail"]], now: t + 900)) # a warning became a failure
    out << say.call(H.record([row["bridge", "pass"], row["backup_dir", "warn"]], now: t + 1200)) # and a warning again: no news
    # one id, two problems: as bad as the worst; a check that is no longer reported has recovered
    r = H.record([row["bridge", "pass"], row["disk", "pass", "/ ok"], row["disk", "warn", "/data 95%"], row["disk", "warn", "/vol 97%"]], now: t + 1500)
    out << say.call(r) << r.find { _1["id"] == "disk" }["label"]
    out << say.call(H.record([row["bridge", "pass"]], now: t + 1800))
    out << [H.due?(t + 1800 + 200), H.due?(t + 1800 + 290), H.stored["checks"].keys.join(",")].join(" ")
    puts out.join("\n")

    # through the CLI: the events, and a problem seen only at the first of two looks is none
    cli = Flk::CLI.allocate
    looks = []
    cli.define_singleton_method(:doctor_checks) { looks.shift }
    events = -> { File.exist?(Flk::Events.path) ? File.readlines(Flk::Events.path).map { JSON.parse(_1) } : [] }
    looks << [row["bridge", "fail", "bridge flkbr0", "sudo setup-host.sh"]] << [row["bridge", "pass", "bridge flkbr0"]]
    rows = cli.send(:check_host)
    puts [rows.size, rows[0]["ok"], rows[0]["status"], events.call.size].join(" ")
    looks << [row["bridge", "fail", "bridge flkbr0", "sudo setup-host.sh"]] << [row["bridge", "fail", "bridge flkbr0", "sudo setup-host.sh"]]
    rows = cli.send(:check_host)
    e = events.call.last
    puts [rows[0].values_at("name", "type", "ok", "status", "changed", "app").inspect, e["type"], e["app"].inspect, e["detail"]].join(" ")
    looks << [row["bridge", "pass", "bridge flkbr0"]]
    cli.send(:check_host)
    puts events.call.map { _1["type"] }.join(",")
    puts cli.send(:check_host, due: true).inspect # not due yet: nothing runs' 2>&1) || fail "$got"
  assert_eq '-
bridge=problem
-
2026-11-22T10:05:00Z
bridge=recovered,backup_dir=problem
-
disk=problem,backup_dir=recovered
/data 95% · /vol 97%
disk=recovered
false true bridge
1 true pass 0
["bridge", "host", false, "fail", "problem", nil] host.problem nil bridge: fail: bridge flkbr0 -> sudo setup-host.sh
host.problem,host.recovered
[]' "$got" "host checks"
  local out; out=$("$FLK_BIN" check --host --all 2>&1) && fail "check --host --all was accepted"
  assert_contains "$out" "--host checks the host"
  # the tests have their own host settings: they must never write the host's results
  out=$("$FLK_BIN" check --host 2>&1) && fail "check --host ran under FLK_HOST_CONFIG"
  assert_contains "$out" "FLK_HOST_CONFIG points at other settings"
}

# type = "disk": df in the guest (here its answers, canned), as coreutils
# and busybox print them.
test_disk_check_reads_df() {
  local got; got=$(ruby -I"$FLK_SRC/lib" -rflk -e '
    answers = []
    Flk::Agent.define_singleton_method(:run) do |_m, req, out:, **|
      st, text = answers.shift
      out.write(text)
      $argv = req[:argv]
      st
    end
    cli = Flk::CLI.allocate
    try = lambda do |st, text, max = 90|
      answers << [st, text]
      cli.instance_variable_set(:@check_detail, nil) # as before every try
      ok = cli.send(:disk_check_passes?, nil, { "path" => "/data", "max_percent" => max, "timeout" => 10 })
      "#{ok} #{cli.instance_variable_get(:@check_detail)}".strip
    end
    head = "Filesystem     1024-blocks    Used Available Capacity Mounted on\n"
    puts try.call(0, head + "/dev/vdc            999320  123456    807052      14% /data\n")
    puts $argv.join(" ")
    puts try.call(0, head + "/dev/vdc            999320  912000     18508      99% /data\n")
    puts try.call(0, head + "/dev/vdb         52403200 26201600  26201600      50% /data\n", 50)
    puts try.call(0, "Filesystem           1024-blocks    Used Available Capacity Mounted on\n/dev/vdc                999320    2580    927928   0% /data\n")
    puts try.call(1, "df: /data: No such file or directory\n")
    puts try.call(0, "something else entirely\n")
    puts try.call(124, "")' 2>&1) || fail "$got"
  assert_eq 'true
df -P -k /data
false /data is 99% full (limit 90%), 18MB free
false /data is 50% full (limit 50%), 25.0GB free
true
false can'"'"'t measure /data: df: /data: No such file or directory
false can'"'"'t read df'"'"'s answer for /data: something else entirely
false df timed out after 10s' "$got" "disk check"
}

# Which guest kernel: its version from the banner inside the image (what
# uname -r says), else from the build config next to it; the file's
# sha256, kept until the file changes.
test_kernel_info() {
  local d="$WORK/kernel-$RUN_ID"; mkdir -p "$d"
  local got; got=$(FLK_HOME="$d/state" ruby -I"$FLK_SRC/lib" -rflk -rdigest -e '
    K = Flk::Kernel
    dir = ARGV[0]
    out = []
    a = File.join(dir, "vmlinux")
    File.binwrite(a, "\x7fELF" + "\0" * 2_000_000 + "Linux version 6.18.56+ (builder@host) (gcc 13) #1 SMP\n" + "\0" * 100)
    i = K.info(a)
    out << [i["version"], i["sha256"] == Digest::SHA256.file(a).hexdigest, K.name(i)].join(" ")
    # kept: the same answer without reading the file again
    cached = JSON.parse(File.read(K.cache_path))[a]
    read = K.method(:version)
    K.define_singleton_method(:version) { |_| raise "read again" }
    out << [K.info(a) == i, cached["size"] == File.size(a)].join(" ")
    # the file changed: read again
    K.define_singleton_method(:version, read)
    File.binwrite(a, "\x7fELF" + "Linux version 6.19.1 (x) #2\n" + "\0" * 50)
    j = K.info(a)
    out << [j["version"], j["sha256"] != i["sha256"], K.same?(i, j)].join(" ")
    # no banner: the build config; neither: the hash is its name
    b = File.join(dir, "custom")
    File.binwrite(b, "no banner here")
    File.write("#{b}.config", "#\n# Automatically generated file; DO NOT EDIT.\n# Linux/x86 6.1.99 Kernel Configuration\n#\n")
    out << K.info(b)["version"]
    File.delete("#{b}.config"); File.binwrite(b, "still no banner")
    n = K.info(b)
    out << [n["version"].inspect, K.name(n) == "sha256 #{n["sha256"][0, 12]}"].join(" ")
    out << K.info(File.join(dir, "missing")).inspect
    # two builds of one version are told apart by the hash
    same_v = { "version" => "6.18.56+", "sha256" => "f" * 64 }
    out << [K.name_against(i, j), K.name_against(i, same_v)].join(" | ")
    puts out' "$d" 2>&1) || fail "$got"
  local sha; sha=$(ruby -rdigest -e 'print Digest::SHA256.hexdigest("\x7fELF".b + "\0" * 2_000_000 + "Linux version 6.18.56+ (builder@host) (gcc 13) #1 SMP\n" + "\0" * 100)[0, 12]')
  assert_eq $'6.18.56+ true 6.18.56+\ntrue true\n6.19.1 true false\n6.1.99\nnil true\nnil\n6.18.56+ | 6.18.56+ ('"$sha"')' "$got" "Kernel.info"
}

# Versions: flk version, the JSON and CHANGELOG.md's newest release agree,
# and the changelog keeps its shape (Unreleased first, releases newest
# first, each with its date).
test_version_matches_the_changelog() {
  local v; v=$("$FLK_BIN" version)
  [[ $v =~ ^flk\ [0-9]+\.[0-9]+\.[0-9]+$ ]] || fail "flk version printed '$v'"
  local newest; newest=$(ruby -e '
    heads = File.readlines(ARGV[0]).grep(/^## /).map(&:strip)
    abort "the first section must be ## Unreleased, not #{heads.first}" unless heads.first == "## Unreleased"
    rel = heads.drop(1).map do |h|
      m = h.match(/\A## (\d+\.\d+\.\d+) \((\d{4}-\d\d-\d\d)(, commit \h{7})?\)\z/) or abort "bad heading: #{h}"
      [m[1].split(".").map(&:to_i), m[2]]
    end
    vers = rel.map(&:first)
    abort "versions are not newest first" unless vers == vers.uniq.sort.reverse
    dates = rel.map(&:last)
    abort "dates are not newest first" unless dates == dates.sort.reverse
    puts vers.first.join(".")' "$FLK_SRC/CHANGELOG.md" 2>&1) || fail "$newest"
  assert_eq "$v" "flk $newest" "CHANGELOG.md's newest release is the version flk reports"
  assert_eq "$newest" "$("$FLK_BIN" help --all --json | json_get version)" "help --all --json"
}

test_help_topics() {
  local t out
  for t in cheatsheet install first-app operate troubleshoot uninstall dockerfile host bugs; do
    out=$("$FLK_BIN" help "$t")
    [[ -n $out && $out != *"{{"* ]] || fail "flk help $t empty or has a placeholder"
  done
  assert_contains "$("$FLK_BIN" help --all)" "## Guide: Troubleshooting" "help --all includes the guides"
  assert_contains "$("$FLK_BIN" help)" "cheatsheet" "short help lists topics"
  out=$("$FLK_BIN" help troubleshot 2>&1) && fail "accepted a misspelled topic"
  assert_contains "$out" "did you mean 'troubleshoot'"
  # hints point at the real setup-host.sh, usable from any directory
  assert_contains "$("$FLK_BIN" help install)" "sudo $FLK_SRC/setup-host.sh"
}

test_completion_bash() {
  local f="$WORK/flk.bash"
  "$FLK_BIN" completion bash >"$f"
  bash -n "$f" || fail "completion script has a syntax error"
  local got
  got=$(PATH="$FLK_SRC/bin:$PATH" bash -c '. "$1"; COMP_WORDS=(flk machine st); COMP_CWORD=2; _flk; echo "${COMPREPLY[*]}"' _ "$f")
  assert_eq "start stop stats status" "$got" "flk machine st<TAB>"
  local out
  out=$("$FLK_BIN" completion fish 2>&1) && fail "accepted fish"
  assert_contains "$out" "only bash is supported"
}

# G11: lazyflk polls context, so it carries the config warnings
test_context_has_config_warnings() {
  assert_eq "[]" "$(flk context --json --no-host | json_get app.config_warnings)" "clean config"
  sed -i '1i kill_timout = 60' "$APP_DIR/flk.toml"
  assert_contains "$(flk context --json --no-host | json_get app.config_warnings)" "kill_timout (did you mean kill_timeout?)"
  assert_contains "$("$FLK_BIN" context --all --json --no-host | ruby -rjson -e \
    'puts JSON.parse($stdin.read)["apps"].find { _1["name"] == ARGV[0] }["config_warnings"]' "$APP")" "kill_timout" "context --all"
  assert_contains "$(flk context --json --no-host | json_get next_steps)" \
    "optional: flk.toml: unknown key kill_timout (did you mean kill_timeout?); flk ignores it" "next step"
  assert_contains "$("$FLK_BIN" context --all --json --no-host | json_get next_steps)" "$APP: optional: flk.toml: unknown key" "--all step"
  assert_contains "$(flk context --no-host)" "⚠ flk.toml: unknown key kill_timout" "text context"
  assert_contains "$("$FLK_BIN" context --all --no-host)" "⚠ flk.toml: unknown key kill_timout" "text overview"
  sed -i '1d' "$APP_DIR/flk.toml"
}

test_context_all() {
  local c; c=$("$FLK_BIN" context --all --json)
  ruby -rjson -e 'd = JSON.parse(ARGV[0]); exit d["apps"].any? { _1["name"] == ARGV[1] }' "$c" "$APP" ||
    fail "context --all lacks $APP"
  assert_contains "$("$FLK_BIN" context --all)" "## $APP" "text overview"
}

# A volume whose file lives outside flk's state dir is external even
# without the flag (hand-edited volumes.json): destroy must not delete it.
test_hand_edited_volume_path_is_external() {
  local d; d=$(mktemp -d "$WORK/hand.XXXX")
  flk volumes create hand --size 1 >/dev/null
  local vj="$FLK_HOME/apps/$APP/volumes.json"
  local old; old=$(json_get 0.path <"$vj")
  mv "$old" "$d/hand.ext4"
  ruby -rjson -e 'v = JSON.parse(File.read(ARGV[0])); v[0]["path"] = ARGV[1]; File.write(ARGV[0], JSON.generate(v))' "$vj" "$d/hand.ext4"
  assert_contains "$(flk volumes destroy hand)" "file kept at $d/hand.ext4"
  [[ -f $d/hand.ext4 ]] || fail "deleted a hand-placed volume file"
}

# G1: while another flk holds the lock (a deploy mid-roll), read commands
# return at once instead of waiting to tidy an exited machine; the tidy-up
# happens on the next look.
test_reads_dont_block_on_the_lock() {
  local mdir="$FLK_HOME/apps/$APP/machines/fakedead" marker="$WORK/locked.$$"
  mkdir -p "$mdir"
  printf '{"id":"fakedead","name":"fakedead","tap_index":98,"ip":"172.30.0.108","created_at":"2000-01-01T00:00:00Z","config":{"mounts":[],"ports":[{"proto":"tcp","port":45999,"internal_port":80}]}}' >"$mdir/machine.json"
  echo 1 >"$mdir/pid" # pid 1 isn't firecracker: the machine "exited on its own"
  ruby -e 'File.open(ARGV[0], File::RDWR | File::CREAT) { |f| f.flock(File::LOCK_EX); File.write(ARGV[1], "x"); sleep 20 }' \
    "$FLK_HOME/.lock" "$marker" &
  local holder=$!
  wait_until 5 test -e "$marker" || { kill "$holder"; fail "lock holder never started"; }
  local t0=$SECONDS rc=0
  timeout 8 "$FLK_BIN" apps list --json >/dev/null || rc=$?
  timeout 8 "$FLK_BIN" -a "$APP" status --json >/dev/null || rc=$?
  local took=$((SECONDS - t0))
  [[ -e $mdir/pid ]] || { kill "$holder"; fail "reaped without the lock"; }
  kill "$holder"; wait "$holder" 2>/dev/null || true
  ((rc == 0 && took < 4)) || fail "read commands waited on the lock (${took}s, rc=$rc)"
  "$FLK_BIN" -a "$APP" status >/dev/null
  [[ ! -e $mdir/pid ]] || fail "not reaped once the lock was free"
  rm -rf "$mdir"
}

# G2: flk remembers where an app's config lives, so -a APP works from any
# directory for commands that need it (deploy, config show, scale).
test_config_path_recorded_and_used() {
  assert_eq "$APP_DIR/flk.toml" "$(flk status --json | json_get app.config_path)" "status --json config_path"
  local elsewhere; elsewhere=$(mktemp -d "$WORK/elsewhere.XXXX")
  local out
  out=$(cd "$elsewhere" && "$FLK_BIN" -a "$APP" config show) || fail "config show -a from another dir: $out"
  assert_eq "$APP" "$(json_get parsed.app <<<"$out")" "config from the recorded path"
  assert_contains "$(cd "$elsewhere" && "$FLK_BIN" -a "$APP" context)" "config:" "context -a from elsewhere"
  # a moved app dir: a clear error that says what to do
  mv "$APP_DIR/flk.toml" "$APP_DIR/flk.toml.moved"
  out=$(cd "$elsewhere" && "$FLK_BIN" -a "$APP" config show 2>&1) && { mv "$APP_DIR/flk.toml.moved" "$APP_DIR/flk.toml"; fail "used a config that's gone"; }
  mv "$APP_DIR/flk.toml.moved" "$APP_DIR/flk.toml"
  assert_contains "$out" "which is gone; run flk deploy in its new directory"
}

# G6: the JSON documents lazyflk and agents parse carry a schema number.
test_json_schema_version() {
  assert_eq 1 "$(flk context --json | json_get schema)" "context"
  assert_eq 1 "$(flk context --all --json | json_get schema)" "context --all"
  assert_eq 1 "$(flk doctor --json | json_get schema)" "doctor"
  assert_eq 1 "$(flk help --all --json | json_get schema)" "help --all"
  assert_contains "$(flk help --all)" '"schema": 1' "the rule is documented"
}

# G5: --no-host is the same app data, without running the host checks
# (no sudo, no systemctl).
test_context_no_host_is_cheap() {
  local bin="$WORK/fakebin-$RUN_ID" b
  mkdir -p "$bin"
  for b in sudo systemctl podman docker; do
    printf '#!/bin/sh\necho "%s $*" >>"%s/calls"\nexit 1\n' "$b" "$bin" >"$bin/$b"; chmod +x "$bin/$b"
  done
  local fast full
  fast=$(PATH="$bin:$PATH" flk context --all --json --no-host)
  [[ ! -s $bin/calls ]] || fail "--no-host ran: $(cat "$bin/calls")"
  assert_eq '["address","lan_ip"]' "$(json_get host <<<"$fast" | ruby -rjson -e 'print JSON.generate(JSON.parse($stdin.read).keys.sort)')" \
    "host is just lan_ip and address"
  full=$(flk context --all --json)
  # names only: the host's real apps can change state between the two calls
  local names='print JSON.parse($stdin.read)["apps"].map { _1["name"] }.sort.join(" ")'
  assert_eq "$(ruby -rjson -e "$names" <<<"$full")" "$(ruby -rjson -e "$names" <<<"$fast")" "same apps"
  assert_contains "$(PATH="$bin:$PATH" flk context --no-host)" "$APP" "one app, text"
}

# G9: doctor --json reports flk's systemd units, installed or not.
test_doctor_json_services() {
  local d; d=$(flk doctor --json)
  assert_eq flk-net.service "$(json_get services.0.unit <<<"$d")" "first unit"
  assert_eq flk-machines.service "$(json_get services.1.unit <<<"$d")" "second unit"
  [[ $(json_get services.0.installed <<<"$d") =~ ^(true|false)$ ]] || fail "installed isn't a boolean"
}

# G4, G8, G10: the read-only host views parse and have their keys.
test_stats_disk_images_json() {
  flk machine stats --all --json | ruby -rjson -e 'a = JSON.parse($stdin.read); abort "not an array" unless a.is_a?(Array)
    a.each { |s| %w[app id state cpu_percent rss_mb memory_mb uptime_s pid].each { |k| abort "no #{k}" unless s.key?(k) } }' ||
    fail "machine stats --all --json"
  local out; out=$(flk machine stats --all 1 2>&1) && fail "--all took an ID"
  flk disk --json | ruby -rjson -e 'd = JSON.parse($stdin.read)
    abort "no state_dir bytes" unless d["state_dir"]["bytes"].is_a?(Integer)
    %w[images rootfs volumes logs external_volumes].each { |k| abort "no totals.#{k}" unless d["totals"][k]["apparent"] }
    abort "no app #{ARGV[0]}" unless d["apps"].any? { _1["app"] == ARGV[0] }' "$APP" || fail "disk --json"
  flk images --json | ruby -rjson -e 'abort "not an array" unless JSON.parse($stdin.read).is_a?(Array)' || fail "images --json"
}

# G13: a build that fails says, last, that no machine changed, and logs it.
test_failed_build_says_machines_unchanged() {
  stage_app hello build
  trap destroy_app EXIT
  printf 'FROM scratch\nRUN false\n' >"$APP_DIR/Dockerfile" # no shell: fails at once, no pull
  flk launch --no-deploy >/dev/null
  local out
  out=$(flk deploy 2>&1) && fail "a broken Dockerfile deployed"
  assert_contains "$(tail -n 2 <<<"$out" | head -n 1)" "Error: build failed; machines unchanged (no machines yet)" "error is the last thing said"
  assert_contains "$(tail -n 1 <<<"$out")" "Next: flk deploy (after fixing the build)" "then the next step"
  assert_contains "$out" 'failed at STEP 2/3 (RUN false): exit status 1' "the failing step, short"
  assert_contains "$out" "Build log: " "where the whole output is"
  local ev; ev=$(flk events --json | grep -F '"deploy.failed"' | tail -n 1)
  assert_contains "$(json_get detail <<<"$ev")" "build failed; machines unchanged (no machines yet): " "deploy.failed event"
  assert_eq 1 "$(json_get detail <<<"$ev" | wc -l)" "detail is one line"
  assert_eq "[]" "$(flk releases --json | tr -d ' \n')" "no release from the failed build"
}

# valheim BUGS #2: the cause of a failed build was 40 lines up and then
# gone. The build's own error line is shown just above flk's, it's in the
# event, and the whole output is kept.
test_failed_build_shows_its_error_and_keeps_a_log() {
  command -v podman >/dev/null && [[ ${FLK_ENGINE:-podman} == podman ]] || skip_test "podman only"
  podman image exists docker.io/library/alpine:3.20 || skip_test "needs docker.io/library/alpine:3.20 pulled"
  stage_app hello buildlog
  trap destroy_app EXIT
  printf 'FROM docker.io/library/alpine:3.20\nRUN for i in $(seq 50); do echo noise $i; done; echo "ERROR: pin is stale" >&2; exit 1\n' \
    >"$APP_DIR/Dockerfile"
  flk launch --no-deploy >/dev/null
  local out
  out=$(flk deploy 2>&1) && fail "a failing build deployed"
  assert_contains "$(tail -n 8 <<<"$out")" "ERROR: pin is stale" "the build's error, near the end"
  assert_contains "$(tail -n 8 <<<"$out")" "The build said:" "labelled"
  local ev log; ev=$(flk events --json | grep -F '"deploy.failed"' | tail -n 1)
  assert_contains "$(json_get detail <<<"$ev")" "ERROR: pin is stale" "the cause in the event"
  log=$(json_get log <<<"$ev")
  [[ $log == */builds/v1-failed-*.log && -f $log ]] || fail "event's log isn't a kept failed-build log: $log"
  assert_eq 50 "$(grep -c '^noise' "$log")" "the whole output in the log"
  assert_contains "$out" "Build log: $log" "the error names the same file"
  # lazyflk reads it through the CLI: no release yet, only the failed build
  assert_eq 50 "$(flk releases log | grep -c '^noise')" "releases log: the newest build, a failed one"
  assert_eq 50 "$(flk releases log --failed v1 | grep -c '^noise')" "releases log --failed v1"
  assert_eq 50 "$(flk releases log "$(basename "$log")" | grep -c '^noise')" "releases log FILE (the event's)"
  out=$(flk releases log v2 2>&1) && fail "releases log of a release that doesn't exist passed"
  assert_contains "$out" "Error: no build log of v2"
}

test_explain_failure_reads_the_failing_step() {
  local got; got=$(ruby -I"$FLK_SRC/lib" -rflk -e '
    out = ["[1/2] STEP 1/2: FROM steamcmd AS steam", "error: an earlier warning", "[1/2] STEP 2/2: RUN for try in 1 2 3; do steamcmd +app_update 896660 validate; done && check-the-pin",
           "Update state (0x61) downloading", "ERROR: Steam served build 25909431 but flk.toml pins 25730807", "",
           "Error: building at STEP \"RUN for try in 1 2 3; do steamcmd +app_update 896660 validate; done && check-the-pin\": while running runtime: exit status 1"].join("\n")
    said, step = Flk::Image.explain_failure(out, "fallback")
    puts said, step')
  assert_eq "ERROR: Steam served build 25909431 but flk.toml pins 25730807
failed at STEP 2/2 (RUN for try in 1 2 3; do steamcmd +app_update 896660 validat…): exit status 1" "$got" "explain_failure"
  got=$(ruby -I"$FLK_SRC/lib" -rflk -e 'said, step = Flk::Image.explain_failure("line 1\nflk: not enough space to build the rootfs in /x\n", "converting failed"); puts said, step')
  assert_eq "flk: not enough space to build the rootfs in /x
converting failed" "$got" "a step without podman's markers"
}

test_failed_build_logs_are_capped() {
  local d="$WORK/buildlogs-$RUN_ID"; mkdir -p "$d/builds"
  for t in 20261101T000000000Z 20261102T000000000Z 20261103T000000000Z 20261104T000000000Z 20261105T000000000Z; do
    touch "$d/builds/v4-failed-$t.log"
  done
  touch "$d/builds/v3.log"
  ruby -I"$FLK_SRC/lib" -rflk -e 'Flk::Image.prune_failed_logs(Struct.new(:dir).new(ARGV[0]))' "$d"
  assert_eq "v3.log v4-failed-20261103T000000000Z.log v4-failed-20261104T000000000Z.log v4-failed-20261105T000000000Z.log" \
    "$(cd "$d/builds" && echo *)" "the 3 newest failed logs (and release logs) kept"
}

test_build_hint_for_taken_ids() {
  local h; h=$(ruby -I"$FLK_SRC/lib" -rflk -e 'puts Flk::Image.build_hint(ARGV[0])' "groupadd: GID '1000' already exists")
  assert_contains "$h" "ubuntu:23.04 and later ship user \`ubuntu\` as 1000:1000"
  assert_eq "" "$(ruby -I"$FLK_SRC/lib" -rflk -e 'print Flk::Image.build_hint("all good")')" "no hint otherwise"
}

# G14: volumes create --owner sets the root's owner; without it the root
# waits for the image's mount point (owner_from_image).
test_volume_create_owner() {
  local d; d=$(mktemp -d "$WORK/owner.XXXX")
  flk volumes create owned --size 1 --path "$d/owned.ext4" --owner 1234:2345 >/dev/null
  assert_contains "$(debugfs -R "stat /" "$d/owned.ext4" 2>/dev/null)" "User:  1234   Group:  2345" "root owner"
  local v; v=$(flk volumes list --json | ruby -rjson -e 'puts JSON.generate(JSON.parse($stdin.read).find { _1["name"] == "owned" })')
  assert_eq null "$(json_get owner_from_image <<<"$v")" "--owner: nothing left to do"
  flk volumes destroy owned --delete-data >/dev/null
  flk volumes create plain --size 1 --path "$d/plain.ext4" --owner 77 >/dev/null
  assert_contains "$(debugfs -R "stat /" "$d/plain.ext4" 2>/dev/null)" "User:    77   Group:    77" "GID defaults to UID"
  flk volumes destroy plain --delete-data >/dev/null
  flk volumes create fresh --size 1 --path "$d/fresh.ext4" >/dev/null
  v=$(flk volumes list --json | ruby -rjson -e 'puts JSON.generate(JSON.parse($stdin.read).find { _1["name"] == "fresh" })')
  assert_eq true "$(json_get owner_from_image <<<"$v")" "no --owner: owner from the image later"
  flk volumes destroy fresh --delete-data >/dev/null
  assert_fails flk volumes create bad --owner developer
}

# App-level start/stop/restart, and machine verbs without an ID.
test_app_verbs_without_machines() {
  assert_contains "$(flk stop)" "Nothing of $APP is running"
  local out
  out=$(flk start 2>&1) && fail "start with no machines succeeded"
  assert_contains "$out" "$APP has no machines"
  assert_contains "$out" "Next: flk deploy"
  out=$(flk machine stop 2>&1) && fail "machine stop with no ID succeeded"
  assert_contains "$out" "$APP has no machines"
}

# flk doctor's "machines run under flk-machines.service" and the reboot
# check in reap rest on these two readers of /proc.
test_cgroup_unit_and_boot_time() {
  grep -q '^0::' /proc/self/cgroup || skip_test "no cgroup v2"
  local got; got=$(ruby -I"$FLK_SRC/lib" -rflk -e 'puts Flk::VM.cgroup_unit(Process.ppid)')
  assert_eq "$(sed -n 's|^0::.*/||p' /proc/$$/cgroup)" "$got" "cgroup unit of this shell"
  local bt; bt=$(ruby -I"$FLK_SRC/lib" -rflk -e 'puts Flk::Util.boot_time.to_i')
  assert_eq "$(awk '/^btime/ {print $2}' /proc/stat)" "$bt" "boot time"
}

# setup-host.sh --install-service's units, rendered into a scratch dir (no
# root, nothing enabled), must pass systemd-analyze verify, with flk-tmux
# ordered before flk-machines so stop-all runs before the server stops.
test_install_service_units_verify() {
  command -v systemd-analyze >/dev/null || skip_test "no systemd-analyze"
  local d; d=$(mktemp -d)
  awk '/^install_service\(\) \{/,/^}/' "$FLK_SRC/setup-host.sh" |
    sed -e "s|/etc/systemd/system|$d|g" -e '/^  systemctl /d' >"$d/fn.sh"
  (user=$USER bridge=flkbr0 subnet=172.30.0 taps=16 min_port=1024 src=$FLK_SRC self=$FLK_SRC/setup-host.sh
   sudo() { shift 3; "$@"; } # sudo -u USER -H CMD...
   source "$d/fn.sh"; install_service >/dev/null) || fail "install_service failed"
  local out; out=$(cd "$d" && systemd-analyze verify ./flk-tmux.service ./flk-machines.service ./flk-check.service ./flk-check.timer 2>&1 |
    grep -v -e CPUAccounting -e 'flk-net.service' || true)
  [[ -z $out ]] || fail "systemd-analyze verify: $out"
  # health checks: a oneshot each minute; a failing check (exit 2) isn't a failed unit
  grep -qF "$FLK_SRC/bin/flk check --all --due" "$d/flk-check.service" || fail "flk-check.service: $(grep ExecStart "$d/flk-check.service")"
  grep -q '^SuccessExitStatus=2' "$d/flk-check.service" || fail "flk-check.service would fail whenever a check fails"
  grep -q '^OnCalendar=minutely' "$d/flk-check.timer" || fail "flk-check.timer isn't every minute"
  grep -q 'flk-check.timer' <(awk '/^uninstall\(\) \{/,/^}/' "$FLK_SRC/setup-host.sh") || fail "--uninstall leaves flk-check.timer"
  grep -q '^After=.*flk-tmux.service' "$d/flk-machines.service" || fail "flk-machines isn't ordered after flk-tmux"
  grep -qF ' start-server \; set-option -g exit-empty off' "$d/flk-tmux.service" ||
    fail "flk-tmux ExecStart: $(grep ExecStart "$d/flk-tmux.service")"
  # one command installs and upgrades: --install-service runs the whole
  # setup (helper included) before the units, never only the units
  local helper_at units_at
  helper_at=$(grep -n '^install_port_helper$' "$FLK_SRC/setup-host.sh" | cut -d: -f1)
  units_at=$(grep -n '^  install_service$' "$FLK_SRC/setup-host.sh" | cut -d: -f1)
  [[ -n $helper_at && -n $units_at ]] && ((helper_at < units_at)) ||
    fail "--install-service doesn't run the setup (port helper at line ${helper_at:-?}) before the units (${units_at:-?})"
  grep -q -- '--install-service) .*exit' "$FLK_SRC/setup-host.sh" && fail "--install-service exits before the setup"
  grep -qF 'test -n "$${MAINPID}" || exit 0' "$d/flk-tmux.service" ||
    fail "flk-tmux ExecStop isn't guarded: installing it next to a running server would stop every machine"
  # A restart (needrestart) resumes the machines ExecStop stopped, but never
  # at boot or install, when flk-machines.service isn't active yet (it
  # resumes them itself). Run the rendered command with a fake systemctl
  # and ruby standing in for flk.
  local post; post=$(sed -n 's/^ExecStartPost=//p' "$d/flk-tmux.service")
  [[ $post == -/bin/sh* ]] || fail "flk-tmux ExecStartPost must start with '-' (a failed resume mustn't stop the unit): $post"
  grep -q '^TimeoutStartSec=20min' "$d/flk-tmux.service" || fail "flk-tmux needs flk-machines' start timeout for its resume"
  mkdir "$d/bin"
  printf '#!/bin/sh\n[ "$*" = "is-active --quiet flk-machines.service" ] && exit "$ACTIVE"; exit 2\n' >"$d/bin/systemctl"
  printf '#!/bin/sh\necho "$FLK_BRIDGE $*" >>"%s/ran"\n' "$d" >"$d/bin/ruby"
  chmod +x "$d/bin/systemctl" "$d/bin/ruby"
  post=${post#-}
  local rb=${post% "$FLK_SRC"/bin/flk resume*}
  rb=${rb##* }
  post=${post//"$rb "/"$d/bin/ruby "}
  ACTIVE=3 PATH="$d/bin:$PATH" eval "$post" || fail "ExecStartPost failed at boot"
  [[ ! -e $d/ran ]] || fail "ExecStartPost ran flk at boot (flk-machines not active yet): $(cat "$d/ran")"
  ACTIVE=0 PATH="$d/bin:$PATH" eval "$post" || fail "ExecStartPost failed after a restart"
  assert_eq "flkbr0 $FLK_SRC/bin/flk resume" "$(cat "$d/ran" 2>/dev/null)" "ExecStartPost after a restart"
  rm -rf "$d"
}

# Why flk-tmux.service unsets XDG_RUNTIME_DIR: tmux puts each pane in a
# tmux-spawn scope of the user's systemd when its *server* can reach it,
# whatever the client's environment. Without those, panes (machines) stay
# in the server's unit. A transient user unit stands in for flk-tmux.
test_tmux_panes_stay_in_the_server_unit() {
  systemctl --user show-environment >/dev/null 2>&1 || skip_test "no systemd --user"
  local unit="flkt-tmux-$RUN_ID" sock="flkt-unit-$RUN_ID"
  systemd-run --user -q --unit "$unit" -p Type=forking \
    -p UnsetEnvironment=XDG_RUNTIME_DIR -p UnsetEnvironment=DBUS_SESSION_BUS_ADDRESS \
    "$(command -v tmux)" -L "$sock" start-server \; set-option -g exit-empty off || skip_test "systemd-run --user failed"
  wait_until 5 tmux -L "$sock" display-message -p '#{pid}' || fail "the unit's tmux server never came up"
  tmux -L "$sock" new-session -d -s probe "exec sleep 60"
  local pane; pane=$(tmux -L "$sock" display-message -p -t probe '#{pane_pid}')
  local got; got=$(ruby -I"$FLK_SRC/lib" -rflk -e "puts Flk::VM.cgroup_unit($pane)")
  tmux -L "$sock" kill-server
  systemctl --user stop "$unit" 2>/dev/null || true
  systemctl --user reset-failed "$unit" 2>/dev/null || true
  assert_eq "$unit.service" "$got" "the pane's unit"
}

# valheim BUGS #4: who a release's app runs as, read from its rootfs the
# way /flk/init does (names from the image's /etc/passwd and /etc/group).
test_image_user_from_the_rootfs() {
  local d="$WORK/imguser-$RUN_ID"; mkdir -p "$d/root/flk" "$d/root/etc"
  printf 'root:x:0:0::/root:/bin/sh\nubuntu:x:1000:1000::/home/ubuntu:/bin/sh\n' >"$d/root/etc/passwd"
  printf 'root:x:0:\nstaff:x:50:\nubuntu:x:1000:\n' >"$d/root/etc/group"
  local u got
  for u in "" ubuntu ubuntu:staff 1234 1000 ghost ubuntu:nogroup; do
    printf '%s' "$u" >"$d/root/flk/user"
    rm -f "$d/img"; truncate -s 8M "$d/img"; mkfs.ext4 -q -F -d "$d/root" "$d/img" 2>/dev/null || PATH=$PATH:/sbin mkfs.ext4 -q -F -d "$d/root" "$d/img"
    got+="$u=$(ruby -I"$FLK_SRC/lib" -rflk -e 'u = Flk::ImageReport.user(ARGV[0]); print "#{u[:uid].inspect}:#{u[:gid].inspect}:#{u[:root]}"' "$d/img") "
  done
  assert_eq "=0:0:true ubuntu=1000:1000:false ubuntu:staff=1000:50:false 1234=1234:1234:false 1000=1000:1000:false ghost=nil:nil:false ubuntu:nogroup=nil:nil:false " \
    "$got" "ImageReport.user"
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

# mud BUGS #5: flk images prune removes only what flk doesn't keep. A fake
# engine stands in (the host's real store is left alone): one destroyed
# app's tags and a dangling image go; nothing else is touched.
test_images_prune() {
  local bin="$WORK/fakeeng-$RUN_ID" gone="flk.local/flkt-gone-$RUN_ID"
  mkdir -p "$bin"
  cat >"$bin/podman" <<SH
#!/bin/sh
echo "\$*" >>"$bin/calls"
case "\$*" in
  "images --format {{.Tag}} $gone") printf 'v1\nv2\n' ;;
  "images --format {{.Repository}}") echo "$gone" ;;
  "images -q --filter dangling=true") echo abc123 ;;
esac
exit 0
SH
  chmod +x "$bin/podman"
  local out
  out=$(FLK_ENGINE="$bin/podman" flk images prune --dry-run 2>&1) || fail "dry run failed: $out"
  assert_contains "$out" "Would remove 2 image tags:"
  assert_contains "$out" "$gone:v1"
  assert_contains "$out" "Would remove 1 dangling image"
  grep -qE '^(rmi|image prune)' "$bin/calls" && fail "the dry run removed something: $(cat "$bin/calls")"
  out=$(FLK_ENGINE="$bin/podman" flk images prune 2>&1) || fail "prune failed: $out"
  assert_eq "rmi $gone:v1
rmi $gone:v2
image prune -f" "$(grep -E '^(rmi|image prune)' "$bin/calls")" "what it removed"
}

# flk build: can init switch to the image's USER? Read from the rootfs as
# /flk/init would try it: util-linux setpriv, coreutils chroot, or neither
# (busybox applets know neither flag); the static init always can.
test_image_user_switch() {
  local d="$WORK/imgswitch-$RUN_ID" got="" c
  for c in setpriv chroot busybox busybox+agent static root; do
    rm -rf "$d"; mkdir -p "$d/root/flk" "$d/root/etc" "$d/root/bin" "$d/root/usr/bin"
    printf 'app:x:1100:1100::/home/app:/bin/sh\n' >"$d/root/etc/passwd"
    printf app >"$d/root/flk/user"
    [[ $c == root ]] && printf '' >"$d/root/flk/user"
    [[ $c == static ]] || printf 'stand-in shell\n' >"$d/root/bin/sh"
    [[ $c == busybox+agent ]] && printf 'agent\n' >"$d/root/flk/agent"
    printf 'busybox\n' >"$d/root/bin/busybox"
    ln -s /bin/busybox "$d/root/usr/bin/setpriv"; ln -s /bin/busybox "$d/root/usr/bin/chroot"
    case $c in
      setpriv) rm "$d/root/usr/bin/setpriv"; printf 'usage: setpriv --reuid UID\n' >"$d/root/usr/bin/setpriv" ;;
      chroot) rm "$d/root/usr/bin/chroot"; printf 'usage: chroot --userspec=USER:GROUP\n' >"$d/root/usr/bin/chroot" ;;
    esac
    truncate -s 8M "$d/img"; mkfs.ext4 -q -F -d "$d/root" "$d/img" 2>/dev/null || PATH=$PATH:/sbin mkfs.ext4 -q -F -d "$d/root" "$d/img"
    got+="$c=$(ruby -I"$FLK_SRC/lib" -rflk -e 'i = ARGV[0]; s = Flk::VolFS.stat(i, "/bin/sh").nil?
      print Flk::ImageReport.switch(i, Flk::ImageReport.user(i), s).inspect' "$d/img") "
  done
  assert_eq 'setpriv="setpriv" chroot="chroot" busybox="none" busybox+agent="agent" static="agent" root=nil ' \
    "$got" "ImageReport.switch"
}

# secrets import (KEY=VALUE lines on stdin) and unset; set and list are
# also in 20-mcshadow, with a machine.
test_secrets_import_and_unset() {
  names() { flk secrets list --json | ruby -rjson -e 'puts JSON.parse($stdin.read).map { _1["name"] }.join(" ")'; }
  flk secrets set A=1 --stage >/dev/null
  local out
  out=$(printf '# a comment\n\nB=two words\nC=x=y\n' | flk secrets import --stage) || fail "import: $out"
  assert_contains "$out" "Staged"
  assert_eq "A B C" "$(names)" "after import"
  assert_eq "$(printf 'x=y' | sha256sum | cut -c1-16)" \
    "$(flk secrets list --json | ruby -rjson -e 'puts JSON.parse($stdin.read).find { _1["name"] == "C" }["digest"]')" "a value keeps its own ="
  [[ $(flk secrets list) != *"two words"* ]] || fail "secrets list printed a value"
  out=$(printf 'D=4\nnot a pair\n' | flk secrets import --stage 2>&1) && fail "import took a line without ="
  assert_contains "$out" "bad line: not a pair"
  assert_eq "A B C" "$(names)" "a bad line changes nothing"
  out=$(flk secrets unset B NOPE 2>&1) || fail "unset: $out"   # no machine runs: nothing to restart
  assert_contains "$out" "no secret NOPE"
  assert_eq "A C" "$(names)" "after unset"
  flk secrets unset A C --stage >/dev/null
  assert_eq "[]" "$(flk secrets list --json | tr -d ' \n')" "all unset"
}

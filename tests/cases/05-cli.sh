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
  local topics; topics=$(ruby -I"$FLK_SRC/lib" -rflk -e 'puts Flk::Commands::TOPICS.map { _1.is_a?(Array) ? _1[0] : _1 }')
  assert_contains "$topics" remote "the topics come from the table"
  for t in $topics; do
    [[ -f $FLK_SRC/share/help/$t.md ]] || fail "no share/help/$t.md for the topic $t"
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

# G1: while another flk holds the lock (a deploy mid-roll), read commands
# return at once instead of waiting to tidy an exited machine; the tidy-up
# happens on the next look.
test_reads_dont_block_on_the_lock() {
  local mdir="$FLK_HOME/apps/$APP/machines/fakedead" marker="$WORK/locked.$$"
  ruby -e 'File.open(ARGV[0], File::RDWR | File::CREAT) { |f| f.flock(File::LOCK_EX); File.write(ARGV[1], "x"); sleep 20 }' \
    "$FLK_HOME/.lock" "$marker" &
  local holder=$!
  wait_until 5 test -e "$marker" || { kill "$holder"; fail "lock holder never started"; }
  # made with the lock held: any other flk on the host would reap it first
  mkdir -p "$mdir"
  printf '{"id":"fakedead","name":"fakedead","tap_index":98,"ip":"172.30.0.108","created_at":"2000-01-01T00:00:00Z","config":{"mounts":[],"ports":[{"proto":"tcp","port":45999,"internal_port":80}]}}' >"$mdir/machine.json"
  echo 1 >"$mdir/pid" # pid 1 isn't firecracker: the machine "exited on its own"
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
  assert_eq '["address","booted_at","lan_ip"]' "$(json_get host <<<"$fast" | ruby -rjson -e 'print JSON.generate(JSON.parse($stdin.read).keys.sort)')" \
    "host is just lan_ip, address and booted_at (files, no commands)"
  full=$(flk context --all --json)
  # names only: the host's real apps can change state between the two calls
  local names='print JSON.parse($stdin.read)["apps"].map { _1["name"] }.sort.join(" ")'
  assert_eq "$(ruby -rjson -e "$names" <<<"$full")" "$(ruby -rjson -e "$names" <<<"$fast")" "same apps"
  assert_contains "$(PATH="$bin:$PATH" flk context --no-host)" "$APP" "one app, text"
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

# Exit codes are part of the CLI (flk help --all): 1 for an error, with
# "Error:" on stderr; 130 when interrupted; 2 is flk check's (47-checks).
test_exit_codes() {
  local rc=0 err
  err=$("$FLK_BIN" -a "flkt-nosuch-$RUN_ID" status 2>&1 >/dev/null) || rc=$?
  assert_eq 1 "$rc" "an error"
  [[ $err == Error:* ]] || fail "an error doesn't start with 'Error:': $err"
  # interrupted while it waits its turn: a state dir of the test's own,
  # whose lock another process holds (the host's real lock is left alone)
  local home="$WORK/int-home-$RUN_ID" marker="$WORK/int-locked.$$"
  mkdir -p "$home"
  ruby -e 'File.open(ARGV[0], File::RDWR | File::CREAT) { |f| f.flock(File::LOCK_EX); File.write(ARGV[1], "x"); sleep 20 }' \
    "$home/.lock" "$marker" &
  local holder=$!
  wait_until 5 test -e "$marker" || { kill "$holder"; fail "lock holder never started"; }
  rc=0; FLK_HOME="$home" timeout --preserve-status -s INT 2 "$FLK_BIN" -a nosuch machine destroy x >/dev/null 2>&1 || rc=$?
  kill "$holder"; wait "$holder" 2>/dev/null || true
  rm -rf "$home" "$marker"
  assert_eq 130 "$rc" "Ctrl-C"
}

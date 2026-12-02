# The host as flk sees it: host checks and their events, the disk check,
# the kernel, doctor/stats/disk JSON, the systemd units. No VMs, no root.
TIER=fast

setup_file() {
  stage_app hello
  flk launch --no-deploy
}

teardown_file() { destroy_app; }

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

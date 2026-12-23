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
    %w[images rootfs volumes logs snapshots external_volumes].each { |k| abort "no totals.#{k}" unless d["totals"][k]["apparent"] }
    abort "no app #{ARGV[0]}" unless (a = d["apps"].find { _1["app"] == ARGV[0] })
    abort "no restore_leftovers" unless a["restore_leftovers"]["count"] == 0
    abort "no engine_store" unless d.key?("engine_store")
    f = d["filesystems"]["state_dir"]
    abort "no filesystems.state_dir" unless f["fstype"] && f["free_bytes"].is_a?(Integer) && f.key?("reflink") && f.key?("device")
    abort "no filesystems keys" unless %w[backup_dir backup_copy_to].all? { d["filesystems"].key?(_1) }' "$APP" || fail "disk --json"
  flk doctor --json | ruby -rjson -e 'c = JSON.parse($stdin.read)["checks"].find { _1["id"] == "image_store" }
    abort "no image_store check" unless c.nil? || %w[pass warn].include?(c["status"])' || fail "doctor's image_store"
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
  (user=$USER bridge=flkbr0 subnet=172.30.0 taps=16 min_port=1024 src=$FLK_SRC self=$FLK_SRC/setup-host.sh net=/usr/local/libexec/flk-net
   sudo() { shift 3; "$@"; } # sudo -u USER -H CMD...
   source "$d/fn.sh"; install_service >/dev/null) || fail "install_service failed"
  local out; out=$(cd "$d" && systemd-analyze verify ./flk-tmux.service ./flk-machines.service ./flk-check.service ./flk-check.timer 2>&1 |
    grep -v -e CPUAccounting -e 'flk-net.service' || true)
  [[ -z $out ]] || fail "systemd-analyze verify: $out"
  # root runs nothing from the checkout: the network unit runs the installed
  # copy, and every unit that runs bin/flk does so as the user
  assert_eq "ExecStart=/usr/local/libexec/flk-net up" "$(grep '^ExecStart=' "$d/flk-net.service")" "flk-net.service ExecStart"
  assert_eq "ExecStop=/usr/local/libexec/flk-net down" "$(grep '^ExecStop=' "$d/flk-net.service")" "flk-net.service ExecStop"
  local u
  for u in "$d"/*.service; do
    grep -q '^User=' "$u" || ! grep -E '^Exec' "$u" | grep -qF "$FLK_SRC" ||
      fail "$(basename "$u") runs a file of the checkout as root: $(grep -E '^Exec' "$u" | grep -F "$FLK_SRC")"
  done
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

# The network is libexec/flk-net: setup-host.sh installs a root-owned copy
# with the settings written in, and root runs only that (a user without
# sudo owns the checkout). Rendered here into a scratch dir and run with
# stand-ins for ip, nft and the rest, which log what they were called with.
render_net() { # DIR [UPLINK]: writes DIR/flk-net as setup-host.sh would
  awk '/^(render|install)_net\(\) \{/,/^}/' "$FLK_SRC/setup-host.sh" >"$1/fn.sh"
  (user=flkuser bridge=flkbr9 subnet=172.31.7 taps=3 uplink=${2:-} src=$FLK_SRC net=$1/flk-net
   chown() { :; }
   source "$1/fn.sh"; install_net) || fail "install_net failed"
}

test_the_installed_network_script_has_its_settings() {
  local d; d=$(mktemp -d)
  render_net "$d" eth7
  [[ -x $d/flk-net ]] || fail "the copy isn't executable"
  bash -n "$d/flk-net" || fail "the copy doesn't parse"
  ! grep -q '@FLK_' "$d/flk-net" || fail "a placeholder is left: $(grep '@FLK_' "$d/flk-net")"
  assert_contains "$(cat "$d/flk-net")" 'user="flkuser"'
  assert_contains "$(cat "$d/flk-net")" 'bridge="flkbr9"'
  assert_contains "$(cat "$d/flk-net")" 'subnet="172.31.7"'
  assert_contains "$(cat "$d/flk-net")" 'taps="3"'
  assert_contains "$(cat "$d/flk-net")" 'uplink="eth7"'
  assert_contains "$(cat "$d/flk-net")" "flk=\"$FLK_SRC/bin/flk\""
  # neither copy does anything for someone who isn't root
  local out
  out=$("$d/flk-net" up 2>&1) && fail "the copy ran without root"
  assert_contains "$out" "must run as root"
  out=$("$FLK_SRC/libexec/flk-net" up 2>&1) && fail "the checkout's file ran"
  assert_contains "$out" "must run as root"
  # and the checkout's file, never installed, refuses root too
  out=$(sed -e 's/^\[\[ \$EUID -eq 0 \]\].*//' "$FLK_SRC/libexec/flk-net" | bash -s up 2>&1) && fail "the file ran with its placeholders"
  assert_contains "$out" "not installed by setup-host.sh"
  rm -rf "$d"
}

test_the_network_script_up_and_down() {
  local d; d=$(mktemp -d); mkdir "$d/bin"
  render_net "$d"
  local c
  for c in ip nft sysctl sudo iptables; do
    cat >"$d/bin/$c" <<STUB
#!/bin/bash
echo "$c \$*" >>"$d/calls"
case "$c \$*" in
  "ip -o route get 1.1.1.1") echo "1.1.1.1 via 10.0.0.1 dev eth5 src 10.0.0.2 uid 0" ;;
  "ip link show "*) exit 1 ;;                # nothing is there yet
  "nft -f -") cat >"$d/ruleset" ;;
  "iptables -nL DOCKER-USER") exit 1 ;;      # no Docker
esac
exit 0
STUB
    chmod +x "$d/bin/$c"
  done
  # as it is installed, less the two lines that need root and fix PATH
  sed -e 's/^\[\[ \$EUID -eq 0 \]\].*//' -e "s|^export PATH=.*|export PATH=$d/bin:/usr/bin:/bin|" "$d/flk-net" >"$d/run"
  local out; out=$(bash "$d/run" up 2>&1) || fail "up failed: $out"
  assert_contains "$out" "✔ bridge flkbr9 (172.31.7.1/24)"
  assert_contains "$out" "✔ tap pool: 3 taps owned by flkuser"
  assert_contains "$out" "✔ NAT via eth5" "the uplink is found when none was set"
  local calls; calls=$(cat "$d/calls")
  assert_contains "$calls" "ip link add flkbr9 type bridge"
  assert_contains "$calls" "ip addr replace 172.31.7.1/24 dev flkbr9"
  assert_contains "$calls" "ip tuntap add dev flktap2 mode tap user flkuser"
  [[ $calls != *flktap3* ]] || fail "more taps than asked for"
  assert_contains "$calls" "ip link set flktap0 master flkbr9 up"
  assert_contains "$calls" "sysctl -qw net.ipv4.ip_forward=1"
  assert_contains "$calls" "sudo -u flkuser -H $FLK_SRC/bin/flk ports sync" "the port map is refilled as the user"
  local rules; rules=$(cat "$d/ruleset")
  assert_contains "$rules" 'ip saddr 172.31.7.0/24 oifname "eth5" masquerade'
  assert_contains "$rules" 'iifname "flkbr9" accept'
  assert_contains "$rules" "map addr_ports"
  # the table is the one setup-host.sh has always loaded: the same text as
  # on main before the move, but for the names
  assert_eq 37 "$(wc -l <"$d/ruleset")" "lines in the nft table"
  : >"$d/calls"
  mkdir -p "$d/net"; touch "$d/net/flktap0" "$d/net/flktap1" "$d/net/eth5"
  out=$(sed -e "s|/sys/class/net|$d/net|" "$d/run" | bash -s down 2>&1) || fail "down failed: $out"
  assert_contains "$out" "flk networking removed"
  calls=$(cat "$d/calls")
  assert_contains "$calls" "ip link del flktap1"
  assert_contains "$calls" "ip link del flkbr9"
  assert_contains "$calls" "nft delete table ip flk"
  [[ $calls != *"del eth5"* ]] || fail "down removed an interface that isn't flk's"
  rm -rf "$d"
}

# flk doctor: what flk-net.service runs as root must be the installed copy,
# and that copy this flk's.
test_doctor_on_what_the_network_unit_runs() {
  local out; out=$(ruby -I"$FLK_SRC/lib" -rflk -e '
    c = Flk::CLI.new
    ours = "# flk-net version: 7\n"
    good = "[Service]\nExecStart=/usr/local/libexec/flk-net up\nExecStop=/usr/local/libexec/flk-net down\n"
    old  = "[Service]\nExecStart=/home/u/flk/setup-host.sh\nExecStop=/home/u/flk/setup-host.sh --down\n"
    puts c.send(:net_unit_problem, good, ours, ours).inspect
    puts c.send(:net_unit_problem, old, ours, ours)
    puts c.send(:net_unit_problem, good, "# flk-net version: 6\n", ours)
    puts c.send(:net_unit_problem, good, nil, ours)
    real = File.read(File.join(ARGV[0], "libexec/flk-net"))
    puts c.send(:net_unit_problem, good, real, real).inspect' "$FLK_SRC")
  assert_eq nil "$(sed -n 1p <<<"$out")" "the installed copy, this version"
  assert_contains "$(sed -n 2p <<<"$out")" "runs /home/u/flk/setup-host.sh as root at every boot"
  assert_contains "$(sed -n 3p <<<"$out")" "(version 6) isn't this flk's (version 7)"
  assert_contains "$(sed -n 4p <<<"$out")" "is missing"
  assert_eq nil "$(sed -n 5p <<<"$out")" "the checkout's file has a version line"
}

# setup-host.sh says who it is for and what it would change before it
# changes anything; --plan does only that, without root.
test_setup_host_plan_and_who_it_is_for() {
  local sh="$FLK_SRC/setup-host.sh" out
  out=$("$sh" --plan --no-service) || fail "--plan failed: $out"
  assert_contains "$(head -n 1 <<<"$out")" "flk host setup, for user: $USER"
  assert_contains "$out" "sudo $sh --uninstall" "how to undo it, with the whole path"
  assert_contains "$out" "$USER ALL=(root) NOPASSWD: /usr/local/libexec/flk-ports" "the sudo rule in full"
  assert_contains "$out" "1. Packages"
  assert_contains "$out" "2. KVM access"
  assert_contains "$out" "5. Start at boot"
  assert_contains "$out" "left out (--no-service)"
  [[ $(tail -n 1 <<<"$out") == "Nothing was changed. To do it: sudo $sh --user $USER" ||
     $(tail -n 1 <<<"$out") == "Nothing to do: this host is set up for $USER." ]] || fail "last line: $(tail -n 1 <<<"$out")"
  # settings show in the plan
  out=$(FLK_BRIDGE=flkbr9x FLK_SUBNET=172.31.9 FLK_TAPS=4 FLK_MIN_PORT=2000 "$sh" --plan) || fail "--plan with settings failed"
  assert_contains "$out" "bridge flkbr9x, 172.31.9.1/24"
  assert_contains "$out" "4 tap devices (flktap0 to flktap3)"
  assert_contains "$out" "ports from 2000 up"
  [[ $(grep -c 'to do$' <<<"$out") -ge 1 ]] || fail "a bridge that isn't there isn't 'to do'"
  # who it is for
  out=$("$sh" 2>&1) && fail "ran without root"
  assert_contains "$out" "this needs root: sudo $sh"
  assert_contains "$out" "$sh --plan"
  out=$("$sh" --plan --user root 2>&1) && fail "accepted root as the flk user"
  assert_contains "$out" "not for root"
  out=$("$sh" --plan --user "no-such-user-$RUN_ID" 2>&1) && fail "accepted a user that doesn't exist"
  assert_contains "$out" "there is no user 'no-such-user-$RUN_ID'"
  out=$("$sh" --user 2>&1) && fail "accepted --user without a name"
  out=$("$sh" --sideways 2>&1) && fail "accepted an unknown option"
  assert_contains "$out" "--user NAME"
  assert_contains "$("$sh" --help)" "--plan"
  # a host that is someone else's: refused, with both ways on
  local other; other=$(sed -n 's/^user="\([^"@]*\)".*/\1/p' /usr/local/libexec/flk-net 2>/dev/null | head -1 || true)
  [[ -n $other ]] || other=$(sed -n 's/^Environment=.*FLK_USER=\([^ ]*\).*/\1/p' /etc/systemd/system/flk-net.service 2>/dev/null | head -1 || true)
  if [[ -n $other && $other != nobody ]] && getent passwd nobody >/dev/null; then
    out=$("$sh" --plan --user nobody 2>&1) && fail "planned a host of $other's for nobody"
    assert_contains "$out" "this host is set up for $other, not nobody"
    assert_contains "$out" "sudo $sh --uninstall"
  fi
}

# One list of commands and packages (share/packages.tsv) for sanity, the
# admin part, flk setup and doctor.
test_one_package_list() {
  local sh="$FLK_SRC/setup-host.sh" out tsv="$WORK/pk-$RUN_ID.tsv"
  # the file: six tab-separated fields, a known need, no command twice
  out=$(grep -v '^#' "$FLK_SRC/share/packages.tsv" | awk -F'\t' 'NF != 6 || $5 !~ /^(required|engine|docker|optional)$/ || seen[$1]++')
  [[ -z $out ]] || fail "share/packages.tsv has a bad line: $out"
  # flk reads it (worded for a user without sudo, so it reads the same for anyone running this)
  out=$(FLK_NO_SUDO=1 ruby -I"$FLK_SRC/lib" -rflk -e 'P = Flk::Packages
    puts P.package_for("mkfs.ext4", "apt"), P.package_for("ip", "dnf"), P.package_for("sysctl", "pacman"), P.package_for("nosuch", "apt")
    puts P.manager("ID=ubuntu\nID_LIKE=debian\n"), P.manager("ID=cachyos\nID_LIKE=arch\n"), P.manager("ID=\"rocky\"\nID_LIKE=\"rhel centos fedora\"\n"), P.manager("ID=void\n").inspect
    puts P.install_command(%w[tmux ruby tmux], "apt"), P.install_command(%w[tmux], "pacman"), P.install_command(%w[tmux], nil)
    puts P.all.count { _1["need"] == "optional" }')
  assert_eq "e2fsprogs iproute procps-ng nosuch" "$(sed -n 1,4p <<<"$out" | tr '\n' ' ' | sed 's/ $//')" "package names"
  assert_eq "apt pacman dnf nil" "$(sed -n 5,8p <<<"$out" | tr '\n' ' ' | sed 's/ $//')" "package managers"
  assert_eq "ask an admin to run: sudo apt install -y tmux ruby" "$(sed -n 9p <<<"$out")"
  assert_eq "ask an admin to run: sudo pacman -S --needed tmux" "$(sed -n 10p <<<"$out")"
  assert_eq "install: tmux" "$(sed -n 11p <<<"$out")"
  assert_eq 2 "$(sed -n 12p <<<"$out")" "optional packages (go, sshfs)"
  # sanity and the plan read the same file: a command that isn't there
  printf '%s\t%s\t%s\t%s\t%s\t%s\n' "no-such-cmd-$RUN_ID" pkg-a pkg-p pkg-d required "a test" \
    ruby ruby ruby ruby required "flk itself" "no-opt-$RUN_ID" opt-a opt-p opt-d optional "an optional test" >"$tsv"
  out=$(FLK_PACKAGES_TSV="$tsv" "$sh" --plan) || fail "--plan with a package list failed: $out"
  local pkg; pkg=$(ruby -I"$FLK_SRC/lib" -rflk -e 'puts({ "apt" => "pkg-a", "pacman" => "pkg-p", "dnf" => "pkg-d" }[Flk::Packages.manager] || "pkg-a")')
  assert_contains "$out" "install: $pkg"
  assert_contains "$out" "no-such-cmd-$RUN_ID a test" "what the missing command is for"
  assert_contains "$out" "optional, not installed unless you say so: ${pkg/pkg/opt}"
  [[ $out != *"install: ruby"* ]] || fail "a command that is there is to be installed"
  out=$(FLK_PACKAGES_TSV="$tsv" "$sh" --plan --with "no-opt-$RUN_ID")
  assert_contains "$out" "install: ${pkg/pkg/opt} (--with no-opt-$RUN_ID)"
  # on this host, set up as it is, nothing is missing
  assert_contains "$("$sh" --plan)" "everything flk needs is installed"
  rm -f "$tsv"
}

# At its end setup-host.sh checks, as root, what the flk user can't look
# at, and leaves the answers in a record anyone may read. Here: its
# functions, with stand-ins for ufw, iptables, firewall-cmd and visudo.
root_record() { # DIR: writes DIR/setup.json; stubs in DIR/bin decide what root "finds"
  awk '/^(root_check_[a-z]+|write_record|sudoers_line)\(\) \{/,/^}/' "$FLK_SRC/setup-host.sh" >"$1/fn.sh"
  grep -q '^sudoers_line() {' "$FLK_SRC/setup-host.sh" && grep '^sudoers_line() {' "$FLK_SRC/setup-host.sh" >>"$1/fn.sh"
  (PATH="$1/bin:$PATH" user=flkuser bridge=flkbr9 subnet=172.31.7 taps=3 min_port=2000 service=1 src=$FLK_SRC
   helper=/usr/local/libexec/flk-ports sudoers=$1/sudoers record=$1/setup.json
   chown() { :; }
   source "$1/fn.sh"; write_record)
}

test_root_checks_and_the_record() {
  local d; d=$(mktemp -d); mkdir "$d/bin"
  printf '#!/bin/sh\nprintf "Status: active\\n\\nAnywhere on flkbr9 ALLOW FWD Anywhere\\nAnywhere ALLOW FWD Anywhere on flkbr9\\n"\n' >"$d/bin/ufw"
  printf '#!/bin/sh\nexit 1\n' >"$d/bin/iptables"       # no DOCKER-USER chain
  printf '#!/bin/sh\nexit 1\n' >"$d/bin/firewall-cmd"   # not running
  # sudo-rs's visudo says so on stdout even with -q (Ubuntu 26.04)
  printf '#!/bin/sh\necho "$3: parsed OK"\nexit 0\n' >"$d/bin/visudo"
  chmod +x "$d"/bin/*
  echo "flkuser ALL=(root) NOPASSWD: /usr/local/libexec/flk-ports" >"$d/sudoers"
  local out; out=$(root_record "$d") || fail "write_record failed with everything in order: $out"
  assert_contains "$out" "✔ ufw allows forwarding on flkbr9"
  assert_contains "$out" "- firewalld is not running"
  assert_contains "$out" "✔ flkuser may run /usr/local/libexec/flk-ports without a password"
  local r; r=$(ruby -rjson -e 'r = JSON.parse(File.read(ARGV[0]))
    puts [r["schema"], r["user"], r["flk_version"] == ARGV[1], r["at"].match?(/\A\d{4}-\d\d-\d\dT[\d:]+Z\z/),
          r["settings"].values_at("bridge", "subnet", "taps", "min_port", "service").join("/"),
          r["checks"].map { |k, v| "#{k}=#{v["status"]}" }.join(",")].join(" ")' \
    "$d/setup.json" "$(ruby -I"$FLK_SRC/lib" -rflk -e 'print Flk::VERSION')") || fail "the record isn't JSON: $(cat "$d/setup.json")"
  assert_eq "1 flkuser true true flkbr9/172.31.7/3/2000/true ufw=pass,firewalld=skip,docker=skip,sudoers=pass" "$r" "the record"
  # one check per line, for readers without a JSON parser
  assert_eq 1 "$(grep -c '^ *"ufw": {"status": "pass", "detail": "ufw allows forwarding on flkbr9"},$' "$d/setup.json")"
  # something wrong: said, recorded, and the run fails
  printf '#!/bin/sh\necho "Status: active"\n' >"$d/bin/ufw"
  : >"$d/sudoers"
  out=$(root_record "$d") && fail "write_record passed with no ufw rules and no sudo rule"
  assert_contains "$out" "✘ ufw drops forwarded traffic and has no route rules for flkbr9"
  assert_contains "$(cat "$d/setup.json")" '"sudoers": {"status": "fail"'
  # flk doctor --json carries it
  out=$(FLK_SETUP_RECORD="$d/setup.json" "$FLK_BIN" doctor --json)
  assert_eq flkuser "$(json_get setup.user <<<"$out")"
  assert_eq fail "$(json_get setup.checks.ufw.status <<<"$out")"
  assert_eq null "$(FLK_SETUP_RECORD="$d/none.json" "$FLK_BIN" doctor --json | json_get setup)" "no record"
  rm -rf "$d"
}

# flk-sanity.sh, for a user without sudo: where `sudo -n` can't look, it
# reads root's record instead of leaving a warning that never goes away.
test_sanity_reads_roots_record() {
  local d; d=$(mktemp -d)
  echo "ENABLED=yes" >"$d/ufw.conf"; echo 'DEFAULT_FORWARD_POLICY="DROP"' >"$d/ufw"
  rec() { # STATUS DETAIL [USER]
    printf '{\n  "schema": 1,\n  "user": "%s",\n  "at": "2026-12-05T10:00:00Z",\n  "checks": {\n    "ufw": {"status": "%s", "detail": "%s"},\n    "docker": {"status": "%s", "detail": "DOCKER-USER says so"}\n  }\n}\n' \
      "${3:-$USER}" "$1" "$2" "$1" >"$d/setup.json"
  }
  run() { # FUNCTION: the check, with no sudo and the commands "installed"
    (FLK_SETUP_RECORD="$d/setup.json" FLK_UFW_CONF="$d/ufw.conf" FLK_UFW_DEFAULT="$d/ufw" NO_COLOR=1
     source "$FLK_SRC/flk-sanity.sh"
     sudo() { return 1; }; have() { true; }
     "$1")
  }
  rec pass "ufw allows forwarding on flkbr0"
  assert_contains "$(run check_ufw)" "✔ ufw allows forwarding on flkbr0 (checked by root, 2026-12-05)"
  assert_contains "$(run check_docker_forward)" "✔ DOCKER-USER says so (checked by root, 2026-12-05)"
  rec fail "ufw drops forwarded traffic and has no route rules for flkbr0"
  assert_contains "$(run check_ufw)" "✘ ufw drops forwarded traffic"
  # root looked while ufw was off; it was turned on since
  rec pass "ufw is installed but not active"
  assert_contains "$(run check_ufw)" "can't verify"
  rec pass "ufw allows forwarding on flkbr0"; sleep 1; touch "$d/ufw.conf"
  assert_contains "$(run check_ufw)" "! ufw was turned on or changed after root checked it (2026-12-05)"
  # someone else's record, or none: as before
  rec pass "ufw allows forwarding on flkbr0" someone-else
  assert_contains "$(run check_ufw)" "can't verify"
  rm "$d/setup.json"
  assert_contains "$(run check_ufw)" "can't verify"
  assert_contains "$(run check_docker_forward)" "can't verify DOCKER-USER rules without root"
  rm -rf "$d"
}

# install.sh, the user's one launch, for a user without sudo: it says what
# root has to do and hands over one command, waits for root's record, and
# goes on. Here always without sudo (FLK_NO_SUDO) and without --yes, so it
# can't change anything; a bridge name nobody has makes the root part "to do".
test_install_sh_hands_the_root_part_to_an_admin() {
  local sh="$FLK_SRC/install.sh" out rc=0 d; d=$(mktemp -d)
  out=$(FLK_NO_SUDO=1 FLK_BRIDGE=flkbr9x FLK_SUBNET=172.31.9 "$sh" --no-wait </dev/null 2>&1) || rc=$?
  assert_eq 2 "$rc" "exit status when the admin's part is still to do"
  assert_contains "$out" "flk install: for $USER on $(hostname)"
  assert_contains "$out" "bridge flkbr9x, 172.31.9.1/24"
  assert_contains "$out" "You can't use sudo here, so an admin has to run the root part:"
  assert_contains "$out" "    sudo $FLK_SRC/setup-host.sh --user $USER"
  assert_contains "$out" "$FLK_SRC/setup-host.sh --plan --user $USER" "the list to send ahead"
  assert_contains "$out" "Run $sh again when they have."
  # waiting: it goes on when root's record appears for this user
  FLK_NO_SUDO=1 FLK_BRIDGE=flkbr9x FLK_SUBNET=172.31.9 FLK_SETUP_RECORD="$d/setup.json" FLK_INSTALL_POLL=1 \
    "$sh" </dev/null >"$d/out" 2>&1 &
  local pid=$!
  wait_until 10 grep -q "Waiting for that" "$d/out" || { kill "$pid" 2>/dev/null; fail "it never waited: $(cat "$d/out")"; }
  printf '{\n  "schema": 1,\n  "user": "someone-else",\n  "at": "2026-12-05T10:00:00Z",\n}\n' >"$d/setup.json"
  sleep 3
  kill -0 "$pid" 2>/dev/null || fail "it went on at a record for another user: $(tail -3 "$d/out")"
  printf '{\n  "schema": 1,\n  "user": "%s",\n  "at": "2026-12-05T10:05:00Z",\n}\n' "$USER" >"$d/setup.json"
  rc=0; wait "$pid" || rc=$?
  out=$(cat "$d/out")
  assert_contains "$out" "The root part is done (2026-12-05T10:05:00Z)."
  # the bridge of this test still isn't there, so it says what is left and stops
  assert_contains "$out" "Some of the root part is still to do:"
  assert_eq 2 "$rc" "exit status with part of the root work left"
  # what it refuses
  out=$("$sh" --sideways 2>&1) && fail "accepted an unknown option"
  assert_contains "$("$sh" --help)" "--no-wait"
  # no terminal and no --yes: it never answers its own questions
  grep -q 'yes=1' <(grep -v -- '--yes|-y)' "$sh") && fail "something other than --yes sets yes"
  rm -rf "$d"
}

# spaceengineers BUGS.flk.md #10: flk stop-all --check asks each running
# app ([flk] before_host_stop) and stops nothing. The machines are faked:
# a process that looks like their firecracker, under a state dir of its own.
test_stop_all_check_asks_the_running_apps() {
  local hh="$WORK/stopcheck-$RUN_ID" a out rc=0 pids=()
  f() { FLK_HOME="$hh" "$FLK_BIN" "$@"; }
  for a in busy fine quiet down; do
    mkdir -p "$hh/apps/flkt-$a/machines/m$a" "$hh/src/$a"
    printf '{"id":"m%s","name":"m%s","tap_index":9,"created_at":"2000-01-01T00:00:00Z","config":{"mounts":[]}}' "$a" "$a" \
      >"$hh/apps/flkt-$a/machines/m$a/machine.json"
    printf '{"name":"flkt-%s","releases":[],"config_path":"%s"}' "$a" "$hh/src/$a/flk.toml" >"$hh/apps/flkt-$a/app.json"
    printf 'app = "flkt-%s"\n[build]\n  image = "x"\n' "$a" >"$hh/src/$a/flk.toml"
    [[ $a == down ]] && continue
    (exec -a firecracker tail -f /dev/null "/x/machines/m$a/fc.sock" >/dev/null 2>&1) &
    pids+=($!); echo $! >"$hh/apps/flkt-$a/machines/m$a/pid"
  done
  trap "kill ${pids[*]} 2>/dev/null || true" EXIT
  printf '[flk]\n  before_host_stop = "echo checking; cat players; test ! -s players"\n' >>"$hh/src/busy/flk.toml"
  printf '[flk]\n  before_host_stop = "echo $FLK_APP $FLK_MACHINES in $(basename $PWD)"\n' >>"$hh/src/fine/flk.toml"
  printf '[flk]\n  before_host_stop = "exit 1"\n' >>"$hh/src/down/flk.toml"
  echo "2 players on" >"$hh/src/busy/players"
  sleep 0.3
  out=$(f stop-all --check 2>&1) || rc=$?
  assert_eq 2 "$rc" "exit 2 when an app objects"
  assert_contains "$out" "Asking 3 running apps (nothing is stopped)"
  assert_contains "$out" "flkt-busy objects: 2 players on"
  assert_contains "$out" "flkt-fine: fine with a stop: flkt-fine mfine in fine"
  assert_contains "$out" "flkt-quiet: not asked (no [flk] before_host_stop"
  [[ $out != *flkt-down* ]] || fail "an app with nothing running was asked"
  assert_contains "$out" "1 app objects to a stop."
  kill -0 "${pids[@]}" || fail "--check stopped something"
  out=$(f stop-all --check --json) && fail "--json: exit 0 with an objection"
  assert_eq "flkt-busy:false:2 players on flkt-fine:true: flkt-quiet::" "$(ruby -rjson -e 'puts JSON.parse($stdin.read).map { |r|
    [r["app"], r["ok"], (r["detail"] unless r["ok"])].join(":") + (r["machines"].size == 1 ? "" : "!") }.join(" ")' <<<"$out")" "--json"
  : >"$hh/src/busy/players"
  out=$(f stop-all --check) || fail "exit 0 when nothing objects: $out"
  assert_contains "$out" "Nothing objects to a stop."
  out=$(f -a flkt-quiet stop-all --check) || fail "-a APP"
  assert_contains "$out" "Asking 1 running app "
  assert_contains "$(f -a flkt-busy config show --json)" '"before_host_stop": "echo checking'
  out=$(f stop-all --json 2>&1) && fail "--json without --check stopped the machines"
  assert_contains "$out" "--json goes with --check"
  out=$(f stop-all --check --suspend 2>&1) && fail "--check with --suspend"
  # --wait-hooks: asked again until nothing objects, or the time is over
  echo "1 player on" >"$hh/src/busy/players"; rc=0
  out=$(FLK_WAIT_HOOKS_EVERY=0.2 f stop-all --wait-hooks 1s 2>&1) || rc=$?
  assert_eq 2 "$rc" "exit 2 when the time is over"
  assert_contains "$out" "Waiting up to 1s for 1 app"
  assert_contains "$out" "flkt-busy objects: 1 player on"
  assert_contains "$out" "Still objecting after 1s: nothing was stopped"
  assert_eq 1 "$(grep -c "Waiting up to" <<<"$out")" "said once while nothing changed"
  kill -0 "${pids[@]}" || fail "--wait-hooks stopped something though an app objected"
  (sleep 0.7; : >"$hh/src/busy/players") &
  out=$(FLK_WAIT_HOOKS_EVERY=0.2 f stop-all --check --wait-hooks 20s 2>&1) || fail "--check --wait-hooks didn't see the app give way: $out"
  assert_contains "$out" "flkt-busy objects: 1 player on"
  assert_contains "$out" "Nothing objects to a stop."
  kill -0 "${pids[@]}" || fail "--check --wait-hooks stopped something"
  out=$(f stop-all --wait-hooks soon 2>&1) && fail "took 'soon' for a time"
  assert_contains "$out" "--wait-hooks takes a time"
  out=$(FLK_WAIT_HOOKS_EVERY=0.2 f stop-all --wait-hooks 20s 2>&1) || true
  assert_contains "$out" "==> Stopping 3 machines" "with nothing objecting it goes on to stop"
  kill "${pids[@]}" 2>/dev/null || true; sleep 0.2
  assert_contains "$(f stop-all --check)" "Nothing running"
}

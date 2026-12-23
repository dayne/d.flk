module Flk
  # flk version, help, completion, setup, doctor (and its checks)
  class CLI
    private

    def cmd_version(_args, o)
      return puts("flk #{VERSION}") unless o[:json]
      puts JSON.pretty_generate({ "schema" => JSON_SCHEMA, "version" => VERSION, "host" => Peer.self_name, "root" => ROOT,
                                  "subnet" => "#{Net::SUBNET}.0/24" })
    end

    def cmd_help(args, o)
      if o[:all]
        return puts(JSON.pretty_generate(Commands.to_h)) if o[:json]
        return puts(guide)
      end
      raise Error, "--json goes with --all: flk help --all --json" if o[:json]
      return puts(Commands.short_help) if args.empty?
      if Commands::TOPICS.key?(args[0])
        raise Error, "unexpected argument '#{args[1]}'" if args[1]
        return puts(topic(args[0]))
      end
      cmd = Commands.find(args[0]) or
        raise Error, "unknown command or topic '#{args[0]}'#{hint_for(Commands.suggest(args[0], Commands::LIST + Commands::TOPICS.keys.map { { name: _1 } }))} (see: flk help)"
      sub = args[1] && (Commands.find(args[1], Array(cmd[:subs])) or
                        raise Error, "unknown subcommand 'flk #{cmd[:name]} #{args[1]}' (see: flk help #{cmd[:name]})")
      puts Commands.command_help(cmd, sub)
    end

    def fill(text) = text.gsub("{{VERSION}}", VERSION).gsub("{{ROOT}}", ROOT).gsub("{{SRC}}", File.dirname(SHARE))

    def topic(name) = fill(File.read(File.join(SHARE, "help", "#{name}.md")))

    # share/guide.md with the generated command reference and the topic
    # pages spliced in.
    def guide
      pages = Commands::TOPICS.keys.map { topic(_1).sub(/\A# /, "## Guide: ") }.join("\n")
      fill(File.read(File.join(SHARE, "guide.md")))
          .gsub("{{TOPICS}}", Commands::TOPICS.keys.map { "`flk help #{_1}`" }.join(", "))
          .gsub("{{TOPIC_PAGES}}", pages)
          .gsub("{{COMMANDS}}", Commands.reference_md)
          .gsub("{{JSON_COMMANDS}}", Commands.json_summary)
          .gsub("{{EXIT_CODES}}", Commands::EXIT_CODES.map { |k, v| "- `#{k}`: #{v}" }.join("\n"))
          .gsub("{{MAX_KILL_TIMEOUT}}", AppConfig::MAX_KILL_TIMEOUT.to_s)
          .gsub("{{SCHEMA}}", JSON_SCHEMA.to_s)
          .gsub("{{EVENT_TYPES}}", Events::TYPES.map { |k, v| "- `#{k}`: #{v}" }.join("\n"))
          .gsub("{{EVENT_REASONS}}", Events::REASONS.map { |k, v| "- `#{k}`: #{v}" }.join("\n"))
    end

    def cmd_completion(args, _o)
      raise Error, "only bash is supported (zsh: autoload -U bashcompinit && bashcompinit, then the bash script)" unless args[0] == "bash"
      puts Commands.bash_completion
    end

    SETUP_BIN = File.expand_path("../../../bin/flk", __dir__).freeze

    # "Next: ..." after commands that change things, so nobody has to
    # remember the order. One line, plain, after the result.
    def cmd_setup(_args, o)
      setup_preflight_packages!
      # A snapshot loads only with the Firecracker that wrote it.
      held = App.all.flat_map(&:machines).select(&:suspended?)
      unless held.empty?
        raise Error, "#{held.size} machine#{'s are' if held.size > 1}#{' is' if held.size == 1} suspended " \
                     "(#{held.map { "#{_1.app.name} #{_1.id}" }.join(', ')}), and flk setup may replace Firecracker: " \
                     "a snapshot loads only with the one that wrote it. Start them first (flk resume, or " \
                     "flk -a APP machine start ID), then run flk setup again"
      end
      was = Kernel.info
      Util.sh!(File.join(LIBEXEC, "flk-fetch-assets"))
      now = Kernel.info
      if was && now && !Kernel.same?(was, now)
        puts "==> guest kernel: #{Kernel.name_against(was, now)} -> #{Kernel.name_against(now, was)}. " \
             "Running machines keep theirs until their next start (flk status says which)."
      end
      puts "==> flk-agent (flk exec): #{Agent.ensure! || 'not built'}"
      setup_post_fixes(o) # before doctor, so its report shows them done
      puts
      cmd_doctor([], {})
    end

    # Fail before the download, not halfway through (curl) or at the first
    # deploy (the rest).
    def setup_preflight_packages!
      missing = %w[curl tmux mkfs.ext4 fakeroot].reject { Util.which(_1) }.map { Packages.package_for(_1) }
      eng = begin; Image.engine; rescue Error; nil; end
      missing << "podman" unless eng
      return if missing.empty?

      raise Error.new("missing packages: #{missing.join(', ')}#{' (podman, or docker)' unless eng}",
                      next_steps: ["#{Util.setup_host_cmd} (it installs them)", "flk setup"])
    end

    def setup_post_fixes(o)
      fixes = {}
      fixes[:registries] = "podman short image names (FROM ruby:3.3 and friends)" if setup_needs_registries?
      fixes[:symlink]    = "flk PATH symlink (~/.local/bin/flk -> #{SETUP_BIN})"  if setup_needs_symlink?
      return if fixes.empty?

      if o[:fix]
        fixes.each_key { |k| setup_apply_fix!(k) }
      elsif $stdin.tty? && $stdout.tty?
        puts "\n#{fixes.size} auto-fixable item#{'s' if fixes.size > 1} (no root needed):"
        fixes.each_value { |v| puts "  - #{v}" }
        print "Apply now? [Y/n] "
        input = $stdin.gets.to_s.strip.downcase
        fixes.each_key { |k| setup_apply_fix!(k) } if input.empty? || input == "y"
      else
        puts "\nTip: re-run with `flk setup --fix` to apply the above automatically"
      end
    end

    def setup_needs_registries?
      eng = begin; Image.engine; rescue Error; nil; end
      eng && Image.podman?(eng) && !Image.short_names_resolve?
    end

    def setup_needs_symlink?
      target = File.expand_path("~/.local/bin/flk")
      return false if File.exist?(target) || File.symlink?(target)
      Util.which("flk").nil?
    end

    def setup_apply_fix!(key)
      case key
      when :registries
        path = File.expand_path(Image::REGISTRIES_DROPIN)
        FileUtils.mkdir_p(File.dirname(path))
        File.write(path, "unqualified-search-registries = [\"docker.io\"]\n")
        puts "==> Configured podman short image names (#{path})"
      when :symlink
        dir = File.expand_path("~/.local/bin")
        FileUtils.mkdir_p(dir)
        target = File.join(dir, "flk")
        File.symlink(SETUP_BIN, target)
        puts "==> Linked #{target} -> #{SETUP_BIN}"
        unless ENV["PATH"].split(File::PATH_SEPARATOR).include?(dir)
          puts "    #{dir} isn't on PATH in this shell: log in again (Ubuntu's ~/.profile adds it once it exists),"
          puts "    or add to your shell rc: export PATH=\"$HOME/.local/bin:$PATH\""
        end
      end
    end

    # --json prints {"ok", "checks": [{"label", "status", "hint"}]} for
    # scripts (flk-sanity.sh). status: pass, fail, or warn (works, but a
    # feature like port forwarding is off). ok is false only on a fail.
    def cmd_doctor(_args, o)
      results = doctor_checks
      ok = results.none? { _1["status"] == "fail" }
      if o[:json]
        return puts(JSON.pretty_generate("schema" => JSON_SCHEMA, "ok" => ok, "checks" => results,
                                         "services" => services_status, "kernel" => host_kernel,
                                         "memory" => host_memory, "setup" => host_setup))
      end
      icons = { "pass" => Util.green("✔"), "fail" => Util.red("✘"), "warn" => Util.yellow("!") }
      warns, main = results.partition { _1["status"] == "warn" }
      main.each { |c| puts "#{icons[c['status']]} #{c['label']}#{c['hint'] ? "  -> #{c['hint']}" : ''}" }
      puts(ok ? "\nReady to fly, locally." : "\nFix the ✘ items above.")
      if warns.any?
        puts "\nOptional (flk works without these):"
        warns.each { |c| puts "#{icons['warn']} #{c['label']}#{c['hint'] ? "  -> #{c['hint']}" : ''}" }
      end
    end

    SETUP_RECORD = "/etc/flk/setup.json".freeze

    # What setup-host.sh left when root last ran it: { user, at, version,
    # checks: { ufw: { status, detail }, ... } }. nil on a host set up
    # before it wrote one, or when it can't be read.
    def host_setup(path = ENV["FLK_SETUP_RECORD"] || SETUP_RECORD)
      r = JSON.parse(File.read(path))
      { "user" => r["user"], "at" => r["at"], "version" => r["flk_version"], "checks" => r["checks"] }
    rescue SystemCallError, JSON::ParserError
      nil
    end

    # The guest kernel machines boot from now on: { path, version, sha256 }.
    def host_kernel = Kernel.info&.then { { "path" => VM.kernel }.merge(_1) }

    def doctor_checks
      results = []
      # id: a name for what is checked that stays the same whatever the label
      # says (flk check --host follows a check by it); a check that finds
      # several problems repeats its id.
      record = lambda do |id, label, status, hint|
        hint = nil if status == "pass"
        # needs_root: the fix is root's to run (for a user without sudo: an admin's)
        results << { "id" => id, "label" => label, "status" => status, "hint" => hint, "needs_root" => hint.to_s.include?("sudo ") }
      end
      check = ->(id, label, ok, hint = nil) { record[id, label, ok ? "pass" : "fail", hint] }
      check["kvm", "/dev/kvm read/write", File.readable?("/dev/kvm") && File.writable?("/dev/kvm"),
            "#{Util.setup_host_cmd} (adds you to kvm group; log out/in)"]
      check["bridge", "bridge #{Net::BRIDGE}", Net.bridge_up?, Util.setup_host_cmd]
      taps = (0...Net::POOL).count { Net.tap_exists?(_1) }
      check["taps", "tap pool #{taps}/#{Net::POOL}", taps.positive?, Util.setup_host_cmd]
      fwd = (File.read("/proc/sys/net/ipv4/ip_forward").strip == "1" rescue false)
      check["ip_forward", "ipv4 forwarding", fwd, Util.setup_host_cmd]
      fc = begin; VM.firecracker_bin; rescue Error; nil; end
      check["firecracker", "firecracker #{fc}", !fc.nil?, "flk setup"]
      check["kernel", "guest kernel #{VM.kernel}", File.exist?(VM.kernel), "flk setup"]
      App.all.flat_map(&:machines).select(&:suspended?).each do |m|
        why = Snapshot.unfit(m) or next
        record["snapshot:#{m.id}", "#{m.app.name}: machine #{m.id} is suspended and its snapshot can't be loaded: #{why}", "warn",
               "flk -a #{m.app.name} machine start #{m.id} --cold (boots it; what was only in memory is lost)"]
      end
      %w[tmux mkfs.ext4 fakeroot].each do |bin|
        check["bin:#{bin}", bin, !Util.which(bin).nil?, Packages.hint(bin)]
      end
      eng = begin; Image.engine; rescue Error; nil; end
      check["engine", "container engine (#{eng || 'none'})", !eng.nil?, "#{Packages.hint('podman')} (or docker)"]
      if eng && Image.podman?(eng)
        if Image.short_names_resolve?
          record["short_names", "podman resolves short image names (FROM ruby:3.3)", "pass", nil]
        else
          record["short_names", "podman can't resolve short image names like FROM ruby:3.3 (full names work)", "warn", Image::REGISTRIES_FIX]
        end
      end
      if eng && (orphans = Image.orphan_repos).any?
        record["orphan_images", "#{orphans.size} destroyed app#{'s' if orphans.size > 1} still have container images", "warn", "flk apps prune"]
      end
      if eng && Image.podman?(eng)
        old = Image.storage_containers.select { (Time.now - Time.parse(_1[2].to_s) rescue 0) > 3600 }
        if old.any?
          record["build_containers", "#{old.size} build container#{'s' if old.size > 1} left over (interrupted builds?): #{old.map { _1[1] }.join(', ')}",
                 "warn", "if no build is running: #{Image.cleanup_command(old)}"]
        end
      end
      port_helper_check(record)
      boot_service_check(record)
      exit_hook_check(record)
      tmux_server_check(record)
      memory_check(record)
      disk_space_check(record)
      backup_check(record)
      image_store_check(record)
      services_check(record)
      address_check(record)
      huge_pages_check(record)
      agent_check(record)
      check_runner_check(record)
      results
    end

    # The host's memory and what machines are set to take of it, in MB:
    # { total_mb, available_mb, machines_mb, running_mb, reserve_mb }
    # (reserve_mb: the host's memory_reserve_mb, or nil). machines_mb is
    # the memory_mb of every machine that runs or should (flk resume would
    # start it); running_mb of those running now. A machine uses its
    # memory as its guest touches it, so available_mb already has what the
    # running ones took. nil where /proc/meminfo can't be read.
    def host_memory(meminfo = (File.read("/proc/meminfo") rescue ""))
      kb = meminfo.scan(/^(\w+):\s+(\d+) kB/).to_h { [_1, _2.to_i] }
      return nil unless kb["MemTotal"] && kb["MemAvailable"]
      ms = App.all.flat_map(&:machines)
      mb = ->(list) { list.sum { _1.config["memory_mb"].to_i } }
      running = ms.select(&:running?)
      { "total_mb" => kb["MemTotal"] / 1024, "available_mb" => kb["MemAvailable"] / 1024,
        "machines_mb" => mb[(running + ms.select { _1.desired_state == "started" }).uniq(&:id)], "running_mb" => mb[running],
        "reserve_mb" => (Host.settings["memory_reserve_mb"] rescue nil) } # a broken host.toml is doctor's own check
    end

    # How many MB the machines' memory (and `adding` more), with the
    # host's reserve, is past what the host has; nil when it fits or no
    # reserve is set. Counted from what machines are set to use, not from
    # what is free now: a guest takes its memory as it touches it.
    def memory_over(m, adding = 0)
      return nil unless m && m["reserve_mb"]
      over = m["machines_mb"] + adding + m["reserve_mb"] - m["total_mb"]
      over.positive? ? over : nil
    end

    MEM_GB = ->(v) { format("%.1fG", v / 1024.0) }

    # Before a deploy or a machine start that adds `adding` MB to what
    # machines are set to use: a note when that passes the host's reserve
    # (nexus is also a desk: a trial machine beside the game took what
    # the desktop needed). A warning; nothing is refused.
    def memory_reserve_note(adding, what)
      m = host_memory
      over = memory_over(m, adding) or return
      puts Util.yellow("note: with #{what}, machines are set to use #{MEM_GB[m['machines_mb'] + adding]} of this host's " \
                       "#{MEM_GB[m['total_mb']]}, and #{MEM_GB[m['reserve_mb']]} is reserved for the host (memory_reserve_mb): " \
                       "#{MEM_GB[over]} too much. Going on anyway; flk doctor has the numbers.")
    end

    # Told, and judged only against a reserve the host's owner set
    # (memory_reserve_mb): without one, how much is too much depends on
    # what the machines really use (flk machine stats).
    def memory_check(record)
      m = host_memory or return
      gb = MEM_GB
      label = "memory: #{gb[m['total_mb']]}, #{gb[m['available_mb']]} available; machines are set to use #{gb[m['machines_mb']]}"
      label += " (#{gb[m['running_mb']]} of it running now)" if m["running_mb"] != m["machines_mb"]
      label += "; #{gb[m['reserve_mb']]} reserved for the host" if m["reserve_mb"]
      if (over = memory_over(m))
        return record["memory", "#{label}: #{gb[over]} more than the host has", "warn",
                      "lower a machine's memory ([[vm]] memory_mb, then flk deploy), stop one (flk machine stop), " \
                      "or lower the reserve (flk config set memory_reserve_mb=MB)"]
      end
      record["memory", label, "pass", nil]
    end

    # Directories whose disks must be mounted while machines run: flk's
    # state dir and every external volume's. flk-machines.service lists
    # them as RequiresMountsFor= (start after the mounts, stop before them).
    def mount_dirs
      ext = App.all.flat_map(&:volumes).select { App.external_volume?(_1) }.map { File.dirname(_1["path"]) }
      ([ROOT] + ext).uniq
    end

    def boot_unit_mount_dirs = boot_unit_prop("RequiresMountsFor")

    def boot_unit_prop(name, unit = "flk-machines.service")
      (@boot_unit_props ||= {})[[name, unit]] ||= begin # asked once per mount dir in one doctor run
        out, st = Open3.capture2("systemctl", "show", "-p", name, "--value", unit, err: File::NULL)
        st.success? ? out.split : []
      rescue SystemCallError
        []
      end
    end

    # Why the boot service could start or stop machines without dir's disk,
    # as [problem, fix], or nil when it can't. A mount from /etc/fstab
    # (without nofail) is ordered before local-fs.target, and the service
    # (default dependencies) after it: those need nothing. RequiresMountsFor
    # is for the rest (nofail, network mounts).
    def mount_gap(dir)
      return ["#{dir} is missing: is its disk mounted?", "mount it, then flk doctor"] unless File.directory?(dir)
      return if boot_unit_mount_dirs.include?(dir)
      target, st = Open3.capture2("findmnt", "-n", "-o", "TARGET", "-T", dir, err: File::NULL)
      target = target.strip
      return if !st.success? || target.empty? || target == "/"
      unit = Util.run!("systemd-escape", "-p", "--suffix=mount", target).strip
      before = boot_unit_prop("Before", unit)
      return if before.include?("local-fs.target") || before.include?("flk-machines.service")
      return if before.include?("remote-fs.target") && boot_unit_prop("After").include?("remote-fs.target")
      if boot_unit_prop("SourcePath", unit).empty? && boot_unit_prop("FragmentPath", unit).empty?
        ["#{target} (holding #{dir}) isn't in /etc/fstab: after a reboot it won't be mounted and those machines won't start",
         "add #{target} to /etc/fstab"]
      else
        ["boot service doesn't wait for #{target} (holding #{dir}; nofail or network mount): " \
         "a reboot could start or stop machines without it",
         "#{Util.setup_host_cmd} (regenerates it)"]
      end
    rescue Error, SystemCallError
      nil # no findmnt/systemd: nothing to check
    end

    # The hook on flk's tmux server must run a flk that exists; a removed
    # checkout (git worktree) leaves it dangling and exits go unnoticed.
    def exit_hook_check(record)
      return if VM.tmux_sessions.empty? # nothing running: the next start installs it
      bin = VM.exit_hook_bin
      if bin.nil?
        record["exit_hook", "exit hook missing: machines that exit won't be noticed", "warn", "flk resume (re-installs it)"]
      elsif !File.executable?(bin)
        record["exit_hook", "exit hook runs #{bin}, which is gone", "warn", "flk resume (re-installs it)"]
      elsif bin != VM.hook_bin
        record["exit_hook", "exit hook runs #{bin}, not #{VM.hook_bin} (the boot service's flk)", "warn",
               "#{VM.hook_bin} resume (re-installs it)"]
      else
        record["exit_hook", "exit hook (#{bin})", "pass", nil]
      end
    end

    # flk's tmux server and its machines must live in flk-tmux.service (or
    # flk-machines.service, which started it before flk-tmux existed). A
    # server a login shell started lives in that session's scope (and tmux
    # may give each pane a tmux-spawn scope of the user's), which shutdown
    # kills alongside the boot service: the machines die before stop-all
    # can stop them.
    def tmux_server_check(record)
      return unless VM::SOCKET == "flk" && File.exist?("/etc/systemd/system/flk-machines.service")
      server = VM.tmux_server_pid or return
      # only machines on this tmux server: one started on another socket
      # (the tests' own) lives wherever that server does, and isn't ours to
      # stop at shutdown
      here = VM.tmux_sessions
      pids = [server] + App.all.flat_map(&:machines).select { _1.running? && here.include?(_1.session) }.map(&:pid)
      units = pids.filter_map { VM.cgroup_unit(_1) }.uniq
      return if units.empty?
      stray = units - [VM::SERVER_UNIT, "flk-machines.service"]
      if stray.empty?
        record["tmux_server", "machines run under #{units.join(', ')} (stopped gracefully at shutdown)", "pass", nil]
      else
        restart = VM.server_unit? ? "flk resume" : "sudo systemctl restart flk-machines.service"
        record["tmux_server", "flk's tmux server or machines run in #{stray.first(3).join(', ')}, not a flk service: " \
               "at shutdown they're killed, not stopped", "warn",
               "when they can stop: flk stop-all && #{VM::TMUX.join(' ')} kill-server && #{restart}"]
      end
    end

    # The host address setting and every bind address in use should be on
    # this host; one that isn't answers nothing (fine for a floating
    # address another host holds right now, so only a warn).
    def address_check(record)
      s = Host.settings
      local = Net.local_addresses
      wanted = s["address"] ? { s["address"] => "address in #{Host::PATH}" } : {}
      ps = Host.port_settings
      Array(ps["bind"]).each { wanted[_1] ||= "bind in #{Host::HOST_FILE}" }
      App.all.each do |a|
        a.machines.each { |m| Array(m.config["bind"]).each { wanted[_1] ||= "[flk] bind of #{a.name}" } }
      end
      wanted.delete("all")
      bound = (Array(ps["bind"]) - ["all"]).any? ||
              App.all.any? { |a| a.machines.any? { (Array(_1.config["bind"]) - ["all"]).any? } }
      if bound && Ports.available? && !Ports.per_address?
        record["bind_helper", "bind is set, but the port helper predates it: ports still answer on every host address", "warn",
               Util.setup_host_cmd]
      end
      wanted.each do |addr, why|
        if local.include?(addr)
          record["address:#{addr}", "#{addr} (#{why}) is on this host", "pass", nil]
        else
          record["address:#{addr}", "#{addr} (#{why}) isn't on this host: nothing answers there", "warn",
                 "add it to the interface (netplan), or ignore while another host holds it (floating address)"]
        end
      end
    rescue Error => e
      record["host_config", e.message, "warn", "fix #{Host::PATH}"]
    end

    # Only when some machine uses a 2M pool: will the ones that aren't
    # running fit when they start (after a reboot, say)?
    def huge_pages_check(record)
      ms = App.all.flat_map(&:machines).select { _1.config["huge_pages"] == "2M" }
      return if ms.empty?
      pool = VM.huge_pool
      waiting = ms.reject(&:running?).select { _1.desired_state == "started" }.sum { VM.huge_pages_needed(_1.config) }
      label = "huge pages: #{pool[:available]} of #{pool[:total]} (2M) free for #{ms.size} machine#{'s' if ms.size > 1} using them"
      if (why = VM.huge_pages_short(waiting, pool[:available]))
        record["huge_pages", "#{label}; machines that should run #{why.lines.first.strip}", "warn", why.lines[1..].map(&:strip).first(2).join(" && ")]
      else
        record["huge_pages", label, "pass", nil]
      end
    end

    FLK_UNITS = %w[flk-net.service flk-machines.service flk-tmux.service flk-check.timer flk-check.service].freeze

    # flk's systemd units as systemd sees them (no root needed). Units that
    # aren't installed have installed: false and nothing else to say.
    def services_status
      @services_status ||= FLK_UNITS.map do |u|
        out, st = Open3.capture2("systemctl", "show", u, "--timestamp=unix",
                                 "-p", "LoadState,UnitFileState,ActiveState,SubState,Result,StateChangeTimestamp",
                                 err: File::NULL)
        h = st.success? ? out.lines.to_h { _1.chomp.split("=", 2) } : {}
        since = h["StateChangeTimestamp"].to_s[/\A@(\d+)/, 1]
        { "unit" => u, "installed" => h["LoadState"] == "loaded", "enabled" => h["UnitFileState"] == "enabled",
          "active" => h["ActiveState"], "sub" => h["SubState"], "result" => h["Result"],
          "since" => since && Time.at(since.to_i).utc.iso8601 }
      end
    rescue SystemCallError
      @services_status = []
    end

    # A failed unit is worth a look; one that isn't installed is covered by
    # boot_service_check (and setup-host.sh).
    def services_check(record)
      services_status.select { _1["installed"] && _1["active"] == "failed" }.each do |s|
        record["service:#{s['unit']}", "#{s['unit']} failed (#{s['result']}) #{Util.ago(s['since']) if s['since']}".strip, "warn",
               "journalctl -u #{s['unit']} -b, then sudo systemctl restart #{s['unit']}"]
      end
    end

    # Only when some app has volumes: where `flk volumes backup` copies to.
    def backup_check(record)
      dir = Host.settings["backup_dir"]
      if dir.nil?
        return unless App.all.any? { _1.volumes.any? }
        record["backup_dir", "no backup_dir set: flk volumes backup needs --to DIR", "warn",
               "flk config set backup_dir=/path/to/backups"]
      elsif !File.directory?(dir) || !File.writable?(dir)
        record["backup_dir", "backup_dir #{dir} is missing or not writable (disk not mounted?)", "warn",
               "mount it, or: flk config set backup_dir=/new/path"]
      else
        backup_space_check(record, dir)
        backup_age_check(record, dir)
        backup_copy_check(record, dir)
      end
    rescue Error => e
      record["host_config", e.message, "warn", "fix #{Host::PATH}"]
    end

    # Will `keep` backups of every volume that has backups fit? Each takes
    # about its volume's used space; they can have the free space plus
    # what flk's backups there take now.
    def backup_space_check(record, root)
      free = Backup.free_bytes(root)
      now = 0
      steady = App.all.sum do |a|
        keep = Backup.keep((config_for(a.name)&.backup rescue nil)).most
        a.volumes.sum do |v|
          bs = Backup.list(root, a.name, v)
          now += bs.sum { _1["bytes_used"] }
          bs.empty? || !File.exist?(v["path"].to_s) ? 0 : keep * Backup.used_bytes(v["path"])
        end
      end
      room = free + now
      fs = fs_type(root)
      label = "backups go to #{root}: #{Backup.gb(now)} now, about #{Backup.gb(steady)} at their keep counts; " \
              "#{Backup.gb(free)} free; #{%w[xfs btrfs].include?(fs) ? "#{fs}: copies of volumes on it are instant" : "full copies (#{fs || '?'} has no reflinks)"}"
      if steady > room * 0.9
        record["backup_space", "#{label}: that's tight (#{(100.0 * steady / room).round}% of #{Backup.gb(room)})", "warn",
               "lower backup_keep / [flk.backup] keep (or their _daily, _weekly), or give #{root} more space"]
      else
        record["backup_space", label, "pass", nil]
      end
    end

    # Is there room where flk keeps its state and its volumes? Volume and
    # root disk files are sparse: they grow as the apps write, and a full
    # disk under them is an I/O error inside every machine on it. One line
    # per filesystem; a warning from disk_warn_percent used (default 90).
    def disk_space_check(record)
      limit = Host.settings["disk_warn_percent"] || 90
      seen = {}
      mount_dirs.each do |dir|
        out, st = Open3.capture2("df", "-P", "-B1", dir, err: File::NULL)
        next unless st.success?
        _dev, size, _used, avail, _pct, mount = out.lines.last.to_s.split(nil, 6)
        mount = mount.to_s.strip
        next if mount.empty? || size.to_i.zero? || seen[mount]
        seen[mount] = true
        pct = (100.0 * (size.to_i - avail.to_i) / size.to_i).round
        what = dir == ROOT ? "flk's state" : "volumes in #{dir}"
        label = "disk #{mount} (#{what}): #{pct}% used, #{Backup.gb(avail.to_i)} free"
        if pct >= limit
          record["disk:#{mount}", "#{label}: volumes and root disks grow as apps write, and a full disk stops them",
                 "warn", "flk disk (what flk uses), flk images prune, or more space; the limit is disk_warn_percent (#{limit})"]
        else
          record["disk:#{mount}", label, "pass", nil]
        end
      end
    rescue Error => e
      record["host_config", e.message, "warn", "fix #{Host::PATH}"]
    rescue SystemCallError
      nil # no df: nothing to say
    end

    # The engine's store grows with what flk no longer keeps (old releases'
    # images, destroyed apps', flk build's): say so once flk images prune
    # would free image_store_warn_gb (10) of it.
    def image_store_check(record)
      st = engine_store(max_age: 3600) or return # an hour old is new enough for a warning
      bytes = st["freeable_bytes"] or return
      limit = (Host.settings["image_store_warn_gb"] || 10).to_f
      if bytes >= limit * 1024**3
        record["image_store", "#{st['engine']}'s image store holds about #{Backup.gb(bytes)} flk no longer keeps " \
                              "(#{st['freeable_images']} images; the store is #{Backup.gb(st['bytes'].to_i)})", "warn",
               "flk images prune --dry-run, then flk images prune (base images and build caches stay)"]
      else
        record["image_store", "#{st['engine']}'s image store: #{Backup.gb(st['bytes'].to_i)}, nothing much to prune", "pass", nil]
      end
    rescue Error, SystemCallError
      nil
    end

    # With backup_warn_days: has every volume that is being backed up got
    # a backup that recent? flk doesn't know when backups should run (cron
    # does), so without the setting it says nothing; a volume that was
    # never backed up isn't one that is being backed up, nor is one in
    # [flk.backup] none.
    def backup_age_check(record, root)
      days = Host.settings["backup_warn_days"] or return
      old = App.all.flat_map do |a|
        none = no_backup_names(a)
        a.volumes.filter_map do |v|
          next if none.include?(v["name"])
          bs = Backup.list(root, a.name, v)
          newest = bs.filter_map { Backup.time_of(_1["created_at"]) }.max or next
          # counted from the last time a job found it still current (backup --if-changed)
          "#{a.name}/#{v['name']} (newest #{Util.ago(newest.utc.iso8601)})" if Time.now - Backup.fresh_at(bs) > days * 86_400
        end
      end
      if old.any?
        record["backup_age", "no backup in #{days} days: #{old.join(', ')}", "warn",
               "is the backup job running? By hand: flk -a APP volumes backup (a job that skips quiet days: backup --if-changed)"]
      else
        record["backup_age", "every backed-up volume has a backup from the last #{days} days", "pass", nil]
      end
    end

    # With backup_copy_to: is every backed-up volume's newest copy recent?
    # Without it, and with backups: they are all on this machine, some
    # perhaps on their volume's own disk, and nothing said so.
    def backup_copy_check(record, root)
      dest = Host.settings["backup_copy_to"] or return no_backup_copy_check(record, root)
      days = (Host.settings["backup_copy_warn_days"] || 8).to_f
      stale = App.all.flat_map do |a|
        none = no_backup_names(a)
        a.volumes.filter_map do |v|
          next if none.include?(v["name"])
          bs = Backup.list(root, a.name, v)
          next if bs.empty?
          t = Backup.copy_fresh_at(bs, Backup.remote?(dest) ? dest : File.expand_path(dest))
          "#{a.name}/#{v['name']} (#{t ? "newest copy #{Util.ago(t.utc.iso8601)}" : 'never copied'})" if t.nil? || Time.now - t > days * 86_400
        end
      end
      if stale.any?
        record["backup_copies", "backup copies to #{dest} are missing or older than #{days.to_i} days: #{stale.join(', ')}", "warn",
               "flk -a APP volumes copy (and check that backups run: flk -a APP volumes backups)"]
      else
        record["backup_copies", "backups are copied to #{dest}", "pass", nil]
      end
    end

    def no_backup_copy_check(record, root)
      vols = App.all.flat_map { |a| a.volumes.select { Backup.list(root, a.name, _1).any? }.map { [a, _1] } }
      return if vols.empty?
      same = vols.select { |_a, v| File.exist?(v["path"].to_s) && Backup.same_fs?(v["path"], root) }
                 .map { |a, v| "#{a.name}/#{v['name']}" }
      label = "backups are only in #{root}: no copy on another disk or host (backup_copy_to isn't set)"
      label += "; on their volume's own filesystem: #{same.join(', ')}" if same.any?
      record["backup_copies", label, "warn",
             "flk config set backup_copy_to=/another/disk/flk (or HOST:DIR over ssh), then flk -a APP volumes copy; flk help operate"]
    end

    # Optional: flk exec / ssh console need the agent in new releases.
    def agent_check(record)
      if File.exist?(Agent.path) && !Agent.stale?
        record["agent", "flk-agent built (flk exec in releases deployed from now on)", "pass", nil]
      elsif Agent.go
        record["agent", "flk-agent #{File.exist?(Agent.path) ? 'is older than its source' : 'not built yet'} (built at the next deploy)", "pass", nil]
      else
        record["agent", "no flk-agent and no Go to build it: releases get no flk exec / flk ssh console", "warn",
               "install Go (or set FLK_GO), then flk setup"]
      end
    end

    # Only when some machine's checks have an interval: they need the timer.
    # The timer also runs the host's own checks, so once it's installed it
    # has to keep running whether or not an app has an interval.
    def check_runner_check(record)
      ms = Checks.interval_machines
      return if ms.empty? && !Checks.timer_installed?
      problem, fix = Checks.runner_problem(ms)
      return record["check_runner", problem, "warn", fix] if problem
      label = ms.empty? ? "the host's checks run every #{HostChecks::EVERY / 60} minutes" : "checks with an interval run every minute"
      record["check_runner", "#{label} (#{Checks::TIMER})", "pass", nil]
    end

    # Optional: without it nothing comes back after a reboot.
    def boot_service_check(record)
      unit = "/etc/systemd/system/flk-machines.service"
      ok = File.exist?(unit) && system("systemctl", "is-enabled", "--quiet", "flk-machines.service", err: File::NULL)
      fix = Util.setup_host_cmd
      if !ok
        record["boot_service", "boot service: after a reboot the network and machines stay down", "warn", fix]
      elsif !File.exist?("/etc/systemd/system/#{VM::SERVER_UNIT}")
        record["boot_service", "boot service predates #{VM::SERVER_UNIT}: machines started from a shell can be killed, " \
               "not stopped, at shutdown", "warn", fix]
      elsif !File.read("/etc/systemd/system/#{VM::SERVER_UNIT}").include?("ExecStartPost=")
        record["boot_service", "#{VM::SERVER_UNIT} predates resuming after a restart: if it's restarted (needrestart after " \
               "an apt upgrade), every machine stays stopped until flk resume", "warn", fix]
      elsif (problem = net_unit_problem)
        record["boot_service", problem, "warn", fix]
      elsif (gaps = mount_dirs.filter_map { mount_gap(_1) }).any?
        gaps.each { |problem, how| record["boot_service", problem, "warn", how] }
      else
        record["boot_service", "boot service (machines come back after a reboot)", "pass", nil]
      end
    rescue SystemCallError
      record["boot_service", "boot service: systemctl not found", "warn", "after a reboot: #{Util.setup_host_cmd} && flk resume"]
    end

    NET_HELPER = "/usr/local/libexec/flk-net".freeze

    # What root runs for the network at boot must be the root-owned copy
    # setup-host.sh installs, and that copy must be this flk's. nil when
    # it is. (Arguments: for tests.)
    def net_unit_problem(unit = (File.read("/etc/systemd/system/flk-net.service") rescue ""),
                         installed = (File.read(NET_HELPER) rescue nil),
                         ours = File.read(File.join(LIBEXEC, "flk-net")))
      runs = unit[/^ExecStart=-?(\S+)/, 1]
      if runs != NET_HELPER
        return "flk-net.service runs #{runs || 'nothing'} as root at every boot: a file in a checkout, " \
               "which whoever owns the checkout can edit. This flk installs a root-owned copy instead"
      end
      v = ->(text) { text.to_s[/^# flk-net version: (\d+)/, 1] }
      return "#{NET_HELPER} is missing: the network won't come up at boot" unless installed
      return nil if v[installed] == v[ours]
      "#{NET_HELPER} (version #{v[installed] || '?'}) isn't this flk's (version #{v[ours]}): the network at boot is the older one"
    end

    # Optional: without it machines run, but [[services.ports]] isn't forwarded.
    def port_helper_check(record)
      fix = Util.setup_host_cmd
      if !Ports.available?
        record["port_helper", "port helper (forwarding [[services.ports]])", "warn", fix]
      elsif !system("sudo", "-n", "-l", Ports::HELPER, out: File::NULL, err: File::NULL)
        record["port_helper", "port helper usable without a password", "warn", fix]
      elsif !File.read(Ports::HELPER).match?(/^min_port=/)
        record["port_helper", "port helper up to date (host port guard)", "warn", fix]
      elsif VM.server_unit? && !File.read(Ports::HELPER).include?("start-tmux")
        record["port_helper", "port helper predates #{VM::SERVER_UNIT}: flk can't start its tmux server there", "warn", fix]
      else
        record["port_helper", "port helper (host ports from #{Ports.min_port})", "pass", nil]
      end
    rescue SystemCallError => e
      record["port_helper", "port helper: #{e.message}", "warn", fix]
    end
  end
end

module Flk
  # flk status, releases, apps, config show
  class CLI
    private

    def cmd_status(_args, o)
      reap_exited
      a = app
      rel = a.current_release
      mounted = SshMount.list.select { _1["app"] == a.name }
      if o[:json]
        return puts(JSON.pretty_generate("app" => { "name" => a.name, "release" => rel, "home" => a.dir,
                                                    "config_path" => a.meta["config_path"] },
                                         "machines" => a.machines.map { machine_json(_1) },
                                         # flk ssh mount: directories of its machines mounted on this host
                                         "ssh_mounts" => mounted))
      end
      puts "App"
      puts "  Name     = #{a.name}"
      puts "  Release  = #{rel ? "v#{rel['version']} (#{rel['tag']})" : 'none'}"
      puts "  Home     = #{a.dir}"
      puts "  Config   = #{a.meta['config_path'] || 'unknown (run flk deploy in the app directory once)'}"
      puts
      machine_table(a)
      kernel_note(a)
      checks_section(a)
      return if mounted.empty?
      puts "\nMounted on this host (flk ssh mount)"
      mounted.each do |r|
        note = [r["user"], ("read-only" if r["read_only"]), (r["state"] unless r["state"] == "ok")].compact.join(", ")
        puts "  #{r['machine']}:#{r['path']} at #{r['dir']} (#{note})"
      end
    end

    # Each running machine's [checks] as last seen (flk check, a deploy).
    # flk setup replaced the guest kernel while these ran: they keep the
    # one they booted until their next start.
    def kernel_note(a)
      host = Kernel.info or return
      old = a.machines.select { _1.running? && _1.h["kernel"] && !Kernel.same?(_1.h["kernel"], host) }
      return if old.empty?
      puts "  #{old.map(&:id).join(', ')} run#{'s' if old.size == 1} guest kernel " \
           "#{old.map { Kernel.name_against(_1.h['kernel'], host) }.uniq.join(', ')}; " \
           "the host's is #{Kernel.name_against(host, old.first.h['kernel'])} now (booted at the next start)"
    end

    def checks_section(a)
      rows = a.machines.select(&:running?).flat_map do |m|
        Checks.summary(m).map do |name, r|
          c = m.config["checks"].find { _1["name"] == name }
          result = if r["ok"].nil? then "– not checked since this boot (flk check)"
                   else "#{check_result_text(r)}#{", checked #{Util.ago(r['at'])}" unless r['type'] == 'log' && r['ok']}"
                   end
          every = r["interval"] && ((r["interval"] % 60).zero? ? "#{r['interval'] / 60}m" : "#{r['interval']}s")
          if r["gave_up"] then result += " · still failing after #{r['restarts']} restarts: left running"
          elsif r["on_failure"] then result += " · restarts the machine after #{r['failures']} failed run#{'s' unless r['failures'] == 1}#{" (#{r['restarts']} so far)" if r['restarts'].positive?}"
          end
          [m.id, name, check_what(c), every || "deploys only", result]
        end
      end
      return if rows.empty?
      puts "\nChecks"
      Util.table(%w[MACHINE CHECK WHAT EVERY RESULT], rows)
      problem, fix = Checks.runner_problem
      puts Util.yellow("  ⚠ #{problem}: #{fix}") if problem
    end

    def releases_list(_args, o)
      a = app
      rels = a.meta["releases"]
      cur = a.current_release&.dig("version")
      on = a.machines.map(&:release)
      rows = rels.map do |r|
        r.reject { |k, _| k == "config" }.merge("current" => r["version"] == cur, "image" => File.exist?(r["path"].to_s),
                                              "machines" => on.count(r["version"]),
                                              "build_log" => Image.build_log(a, r["version"]))
      end
      return puts(JSON.pretty_generate(rows)) if o[:json]
      return puts("No releases") if rows.empty?
      from = rows.any? { _1["origin"] } # only apps another host deploys here have the column
      Util.table([*%w[VERSION STATUS MACHINES SOURCE], *("FROM" if from), *%w[KERNEL CREATED]], rows.reverse.map do |r|
        status = if r["status"] == "failed" then "failed: #{r['failure']}"
                 elsif r["current"] then "current"
                 elsif r["image"] then "kept (flk releases rollback v#{r['version']})"
                 else "image pruned"
                 end
        ["v#{r['version']}", status, r["machines"], r["source"], *(Peer.origin_label(r["origin"]) || "-" if from),
         Kernel.name(r["kernel"]) || "-", Util.ago(r["created_at"])]
      end)
    end

    # A build's output: builds/vN.log or vN-failed-TIME.log (Image.build).
    def releases_log(args, o)
      raise Error, "log takes at most one release or log file (e.g. v3)" if args.size > 1
      a = app
      logs = Dir.glob(File.join(Image.log_dir(a), "v*.log"))
      ref = args.first
      path = if ref && File.basename(ref).match?(/\Av\d+(-failed-[0-9TZ]+)?\.log\z/)
               logs.find { File.basename(_1) == File.basename(ref) } or
                 raise(Error, "no build log #{File.basename(ref)} for #{a.name} (pruned: flk keeps the kept releases' " \
                              "logs and the last #{Image::FAILED_LOGS_KEPT} failed builds')")
             else
               v = ref && (ref[/\Av?(\d+)\z/, 1] or raise(Error, "expected a release like v3, or a log file name, got: #{ref}"))
               pick = logs.select do |f|
                 n, failed = File.basename(f).match(/\Av(\d+)(-failed-)?/)&.captures
                 (v.nil? || n == v) && (!o[:failed] || failed)
               end
               pick.max_by { File.mtime(_1) } or raise(Error, no_build_log(a, v, o[:failed]))
             end
      File.open(path) { IO.copy_stream(_1, $stdout) }
    end

    def no_build_log(a, v, failed)
      rel = v && a.meta["releases"].find { _1["version"] == v.to_i }
      why = if rel && !failed && rel["source"].to_s.start_with?("rollback") then "v#{v} is a rollback: it built nothing"
            elsif rel || v.nil? then "pruned, or from before flk kept build logs"
            else "no release or failed build v#{v}"
            end
      "no #{'failed ' if failed}build log#{" of v#{v}" if v} for #{a.name} (#{why}); " \
        "flk releases --json gives each release's build_log"
    end

    # A new release with an older one's image and machine config, rolled
    # out like a deploy (health checks included).
    def releases_rollback(args, o)
      raise Error, "rollback takes at most one release (e.g. v3)" if args.size > 1
      a = app
      cur = a.current_release or raise Error, "#{a.name} has no release yet"
      # machines a deploy --no-rollback left on a failed release: back to current
      stranded = a.machines.select { stranded_on_failed?(a, _1, cur) }
      target = if args[0]
                 v = args[0].delete_prefix("v")
                 raise Error, "'#{args[0]}' isn't a release (e.g. v3)" unless v.match?(/\A\d+\z/)
                 a.release(v.to_i) or raise Error, "#{a.name} has no release v#{v} (see: flk releases)"
               elsif stranded.any?
                 cur
               else
                 a.meta["releases"].reverse.find { _1["version"] < cur["version"] && _1["status"] != "failed" } or
                   raise Error, "no release before v#{cur['version']} to go back to"
               end
      raise Error, "v#{target['version']} is already the current release" if target["version"] == cur["version"] && stranded.empty?
      raise Error, "v#{target['version']} failed its health checks; pick another (flk releases)" if target["status"] == "failed"
      unless File.exist?(target["path"].to_s)
        kept = a.meta["releases"].select { File.exist?(_1["path"].to_s) }.map { "v#{_1['version']}" }
        raise Error, "v#{target['version']}'s image was pruned; releases with images: #{kept.join(', ')} " \
                     "(keep more with [flk] keep_releases)"
      end
      mconfig = target["config"]
      unless mconfig
        cfg = config_for(a.name) or raise Error, "v#{target['version']} predates recorded configs and flk can't find #{a.name}'s flk.toml"
        mconfig = cfg.machine_config
        warn Util.yellow("⚠ v#{target['version']} predates recorded configs: using #{cfg.path} as it is now")
      end
      cfg = config_for(a.name)
      restore = o[:with_volumes] ? volumes_of_release!(a, target) : {}
      pre = pre_deploy_backup(a, cfg, force: o[:with_volumes])
      version = nil
      Util.with_lock do
        machines = deploy_capacity!(a, mconfig)
        meta = a.meta
        version = meta["releases"].last["version"] + 1
        puts "==> Release v#{version} of #{a.name}: rollback to v#{target['version']}#{' with volumes' if o[:with_volumes]}"
        path = File.join(a.dir, "images", "v#{version}.ext4")
        Util.run!("cp", "--reflink=auto", "--sparse=always", target["path"], path)
        tag = "#{Image.repo(a.name)}:v#{version}"
        system(Image.engine, "tag", target["tag"], tag, out: File::NULL, err: File::NULL) rescue nil
        rel = { "version" => version, "tag" => tag, "path" => path, "source" => "rollback to v#{target['version']}",
                "rollback_of" => target["version"], "created_at" => Util.now, "config" => mconfig,
                "kernel" => Kernel.info }
        meta["releases"] << rel
        a.save_meta(meta)
        Events.because("rollback") { roll!(a, rel, mconfig, machines, no_rollback: o[:no_rollback], pre_backup: pre, restore: restore) }
      end
    ensure
      copy_deploy_backups(a, version, pre) if version # after the lock: a copy can take a while
      Image.prune(a, keep: (config_for(a.name)&.keep_releases || 2))
      puts Util.green("\n✔ #{a.name} is on v#{a.current_release['version']} (the image and config of v#{target['version']})")
      next_step("flk status", "flk releases")
    end

    # For rollback --with-volumes: { machine id => { volume id => backup
    # path } }, the newest before_deploy backup of each attached volume
    # taken while leaving target (its machine was on target then).
    def volumes_of_release!(a, target)
      root = Backup.root!(nil)
      missing = []
      out = a.machines.to_h do |m|
        vols = a.volumes.select { _1["attached_machine"] == m.id }
        [m.id, vols.to_h do |v|
          b = Backup.list(root, a.name, v).find do
            _1["reason"] == "before_deploy" && _1["release"] == target["version"] && _1["volume_id"] == v["id"]
          end
          missing << "#{v['name']} (machine #{m.id})" unless b
          [v["id"], b&.dig("path")]
        end]
      end
      if missing.any?
        raise Error, "no before-deploy backup from v#{target['version']} of: #{missing.join(', ')} " \
                     "(they're taken by deploys with [flk.backup] before_deploy = true, and pruned by keep; see flk volumes backups)"
      end
      out
    end

    # Is m on a failed release newer than cur (left there by deploy --no-rollback)?
    def stranded_on_failed?(a, m, cur)
      m.release.to_i > cur["version"] && a.release(m.release)&.dig("status") == "failed"
    end

    def apps_summary
      App.all.map do |a|
        ms = a.machines
        { "name" => a.name, "machines" => ms.size, "started" => ms.count(&:running?),
          "release" => a.current_release&.dig("version"), "config_path" => a.meta["config_path"] }
      end
    end

    def apps_list(_args, o)
      reap_exited
      apps = apps_summary
      return apps_list_peers(apps, o) if o[:peers]
      return puts(JSON.pretty_generate(apps)) if o[:json]
      return puts("No apps") if apps.empty?
      Util.table(%w[NAME MACHINES STARTED RELEASE],
                 apps.map { [_1["name"], _1["machines"], _1["started"], _1["release"] ? "v#{_1['release']}" : "-"] })
    end

    # --peers: this host's apps and every known peer's, each with its
    # "host" (the name -H takes here). A peer that can't be asked is
    # named on stderr and makes the exit 1; the others are still listed.
    def apps_list_peers(apps, o)
      peers = ask_peers(%w[apps list --json])
      rows = apps.map { _1.merge("host" => Peer.self_name) } +
             peers.flat_map { |p| Array(p["data"]).map { _1.merge("host" => p["name"]) } }
      if o[:json]
        puts JSON.pretty_generate(rows)
      elsif rows.empty?
        puts "No apps"
      else
        Util.table(%w[HOST NAME MACHINES STARTED RELEASE],
                   rows.map { [_1["host"], _1["name"], _1["machines"], _1["started"], _1["release"] ? "v#{_1['release']}" : "-"] })
      end
      missed = peers.select { _1["why"] }
      missed.each { warn "  #{_1['name']}: not listed: #{_1['why']}" }
      exit 1 if missed.any?
    end

    def apps_destroy(args, o)
      name = args.first
      a = App.new(name)
      raise Error, "no app '#{name}'" unless a.exists?
      unless o[:yes]
        raise Error, "no terminal to confirm on; pass --yes to destroy #{name}" unless $stdin.tty?
        print "Destroy #{name}, its #{a.machines.size} machine(s) and #{a.volumes.size} volume(s)? [y/N] "
        return puts("Aborted") unless $stdin.gets.to_s.strip.downcase == "y"
      end
      kept = a.volumes.select { App.external_volume?(_1) }
      Util.with_lock { a.machines.each { destroy_machine(_1, force: true) } }
      FileUtils.rm_rf(a.dir) # external volume files live outside it
      FileUtils.rm_rf(Peer.src_dir(ROOT, name)) # its directory, if another host sent it here
      Image.untag(name)
      Image.remove_trial(name)
      puts "Destroyed app #{name}"
      kept.each { puts "  kept external volume #{_1['name']} (#{_1['id']}): #{_1['path']}" }
      root = (Backup.root!(nil) rescue nil)
      bdir = root && File.join(root, name)
      return unless bdir && File.directory?(bdir)
      if o[:with_backups]
        delete_backups!(bdir)
        puts "  deleted its backups in #{bdir}"
      else
        puts "  kept its backups in #{bdir} (#{Backup.gb(du_tree(bdir)['bytes'])}); delete them with: flk apps prune --backups"
      end
    end

    # --only APP[,APP]: only these destroyed apps. --dry-run: say
    # what would go, with sizes, and remove nothing.
    def apps_prune(_args, o)
      only = Array(o[:only])
      only.each do |n|
        raise Error, "#{n} still exists: flk apps prune only removes what destroyed apps left (flk apps destroy #{n})" if App.new(n).exists?
      end
      pick = ->(list, name = :itself.to_proc) { only.empty? ? list : list.select { only.include?(name[_1]) } }
      names = pick[Image.orphan_repos]
      if names.any? && o[:dry_run]
        puts "Would remove the image tags of #{names.size} destroyed app#{'s' unless names.size == 1}: #{names.join(', ')}"
      elsif names.any?
        n = names.sum { Image.untag(_1) }
        puts "Removed #{n} image tag#{'s' unless n == 1} of #{names.size} destroyed app#{'s' unless names.size == 1}: #{names.join(', ')}"
      end
      root = o[:backups] || o[:to] ? Backup.root!(o[:to]) : (Backup.root!(nil) rescue nil)
      gone = root ? pick[gone_backup_dirs(root), ->(d) { File.basename(d) }] : []
      if gone.any? && o[:backups]
        gone.each do |d|
          size = Backup.gb(du_tree(d)["bytes"])
          if o[:dry_run]
            puts "Would delete backups of destroyed app #{File.basename(d)} (#{size}): #{d}"
          else
            delete_backups!(d)
            puts "Deleted backups of destroyed app #{File.basename(d)} (#{size}): #{d}"
          end
        end
      elsif gone.any?
        puts "#{gone.size} destroyed app#{'s' if gone.size > 1} still #{gone.size > 1 ? 'have' : 'has'} backups in #{root}: " \
             "#{gone.map { File.basename(_1) }.join(', ')} (flk apps prune --backups deletes them)"
      end
      puts "Nothing to prune" if names.empty? && gone.empty?
    end

    # Per-app dirs in a backup root whose app is gone and that hold only
    # flk's backup files (anything else there: left alone).
    def gone_backup_dirs(root)
      Dir.children(root).sort.filter_map do |n|
        d = File.join(root, n)
        next unless File.directory?(d) && App::NAME_RE.match?(n) && !App.new(n).exists?
        d if backup_files_only?(d)
      end
    end

    BACKUP_FILE_RE = /\A[a-z0-9_]+-\d{8}T\d{6}Z\.(?:ext4|json|fsck\.log|verify\.log|ext4\.partial)\z/

    def backup_files_only?(dir)
      Dir.children(dir).all? do |vol|
        vd = File.join(dir, vol)
        File.directory?(vd) && Dir.children(vd).all? { BACKUP_FILE_RE.match?(_1) && File.file?(File.join(vd, _1)) }
      end
    end

    def delete_backups!(dir)
      raise Error, "#{dir} holds files that aren't flk backups; not deleting it" unless backup_files_only?(dir)
      FileUtils.rm_rf(dir)
    end

    def config_show(_args, o)
      if o[:host]
        puts JSON.pretty_generate("file" => Host::PATH, "settings" => Host.settings)
      else
        rel = App.new(config.app).then { _1.exists? ? _1.current_release : nil }
        puts JSON.pretty_generate("file" => config.path, "parsed" => config.data, "machine_config" => config.machine_config,
                                  "preflight" => config.preflight, # [deploy] preflight, run on the host
                                  "before_roll" => config.before_roll,
                                  "local_before" => config.local_before, # run where flk deploy is typed
                                  "local_after" => config.local_after,
                                  "before_host_stop" => config.before_host_stop, # run by flk stop-all --check
                                  "warnings" => warning_strings(config),
                                  # what the deploy of the release the machines are on saw in its image (flk build: now)
                                  "image_warnings" => rel ? Array(rel["warnings"]) : nil)
      end
    end


    def config_set(args, _o)
      updates = args.map do |arg|
        key, _, raw = arg.partition("=")
        raise Error, "expected KEY=VALUE, got: #{arg}" unless arg.include?("=")
        host_key!(key)
        # a list key: KEY=A,B writes ["A", "B"]; one value stays a string
        next [key, raw.split(",").map(&:strip)] if Host::TYPES[key] == "list" && raw.include?(",")
        next [key, raw] unless Host::TYPES[key] == "number"
        [key, Integer(raw, 10)] rescue raise(Error, "#{key} must be a whole number, got: #{raw}")
      end.to_h

      lines = host_lines
      updates.each do |key, val|
        toml_val = case val
                   when Integer then val.to_s
                   when Array then "[#{val.map { toml_str(_1) }.join(', ')}]"
                   else toml_str(val)
                   end
        range = key_lines(lines, key)
        range ? lines[range] = ["#{key} = #{toml_val}\n"] : lines << "#{key} = #{toml_val}\n"
      end
      write_host_lines!(lines)
      updates.each { |k, v| puts "#{k} = #{v.inspect}  (#{Host::PATH})" }
      next_step("flk doctor")
    end

    def config_unset(args, _o)
      args.each { host_key!(_1) }
      lines = host_lines
      gone = args.select do |key|
        range = key_lines(lines, key) or next false
        lines.slice!(range)
        true
      end
      write_host_lines!(lines) if gone.any?
      (args - gone).each { puts "#{_1} wasn't set  (#{Host::PATH})" }
      gone.each { puts "#{_1} removed: flk's default applies  (#{Host::PATH})" }
      next_step("flk doctor")
    end

    def host_key!(key)
      if Host::TABLES.include?(key)
        raise Error, "[#{key}] is a table: flk config set and unset don't write those; edit #{Host::PATH} " \
                     "(see it with: flk config show --host)"
      end
      raise Error, "unknown config key '#{key}' (known: #{Host::SETTABLE.join(', ')})" unless Host::KEYS.include?(key)
    end

    def host_lines = File.exist?(Host::PATH) ? File.readlines(Host::PATH) : []
    def toml_str(v) = "\"#{v.gsub(/["\\]/) { "\\#{_1}" }}\""

    # The lines key's setting takes (a list may go on over several lines),
    # or nil.
    def key_lines(lines, key)
      i = lines.index { |l| l.match?(/\A\s*#{Regexp.escape(key)}\s*=/) } or return nil
      j = i
      if lines[i].split("=", 2).last.lstrip.start_with?("[")
        j += 1 while j < lines.size - 1 && !lines[j].sub(/#.*/, "").include?("]")
      end
      i..j
    end

    # Checks the result (bind, address...) before it replaces the file.
    def write_host_lines!(lines)
      path = Host::PATH
      FileUtils.mkdir_p(File.dirname(path))
      tmp = "#{path}.new"
      File.write(tmp, lines.join)
      begin
        Host.settings(tmp)
      rescue Error => e
        File.delete(tmp)
        raise Error, e.message.gsub(tmp, path)
      end
      File.rename(tmp, path)
    end
  end
end

module Flk
  # flk volumes backup, copy, backups, verify, restore
  class CLI
    private

    def backup_volumes(a, args) = args.empty? ? a.volumes : args.map { a.volume!(_1) }

    # Names of the app's volumes that are meant to have no backups
    # ([flk.backup] none); none when its flk.toml can't be found or read.
    def no_backup_names(a) = Array((config_for(a.name)&.backup rescue nil)&.dig("none"))

    # A volume as the lists show it: "no_backup" => true when meant so.
    def with_no_backup(a, vols)
      none = no_backup_names(a)
      none.empty? ? vols : vols.map { none.include?(_1["name"]) ? _1.merge("no_backup" => true) : _1 }
    end

    # The running machine using a volume, or nil.
    def volume_user(a, v)
      id = v["attached_machine"] or return nil
      a.machines.find { _1.id == id && _1.running? }
    end

    # The machine a volume mustn't be written under: running on it, or
    # suspended with it (its snapshot holds the filesystem's state in
    # memory; `flk machine stop` resumes it and stops it gracefully).
    def volume_holder(a, v)
      id = v["attached_machine"] or return nil
      a.machines.find { _1.id == id && (_1.running? || _1.suspended?) }
    end
    def held_by(m, v) = "machine #{m.id} [#{m.name}] #{m.suspended? ? 'is suspended with' : 'is using'} #{v['name']}; stop it first: flk machine stop #{m.id}"

    DEFAULT_BACKUP = { "mode" => "stop", "settle" => 5, "keep" => nil, "pre" => [], "post" => [] }.freeze

    # Copies each volume's image to the backup dir, keeping the app from
    # writing meanwhile as [flk.backup] says (AppConfig#backup).
    def volumes_backup(args, o)
      a = app
      vols = backup_volumes(a, args)
      raise Error, "#{a.name} has no volumes" if vols.empty?
      root = Backup.root!(o[:to])
      cfg = config_for(a.name)
      plan = cfg ? cfg.backup : DEFAULT_BACKUP
      if args.empty? && Array(plan["none"]).any?
        left, vols = vols.partition { plan["none"].include?(_1["name"]) }
        (plan["none"] - a.volumes.map { _1["name"] }).each { warn Util.yellow("  ⚠ [flk.backup] none names '#{_1}': #{a.name} has no such volume") }
        left.each { puts "==> #{a.name}/#{_1['name']}: left out ([flk.backup] none); to back it up anyway: flk volumes backup #{_1['name']}" }
        return if vols.empty?
      end
      if o[:mode]
        raise Error, "--mode must be stop, live or pause" unless AppConfig::BACKUP_MODES.include?(o[:mode])
        plan = plan.merge("mode" => o[:mode])
      end
      keep = Backup.keep(plan, o)
      total = vols.size
      missed = []
      if o[:if_changed]
        vols, missed = backup_changed(a, vols, root, plan, cfg&.dir || Dir.pwd, copy: !o[:no_copy])
        if vols.empty?
          raise Error, "#{missed.size} of #{total} copies failed (see above)" if missed.any?
          next_step("flk volumes backups")
          return
        end
      end
      failed = missed + vols.reject do |v|
        backup_one(a, v, root, plan, keep, cfg&.dir || Dir.pwd, check: !o[:no_check])
        if (dest = Host.settings["backup_copy_to"]) && !o[:no_copy]
          copy_one(a, v, root, Backup.copy_dest!(dest), nil, Backup.copy_keep)
        end
        true
      rescue Error => e
        warn Util.red("  ✘ #{v['name']}: #{e.message}")
        Events.emit(e.message.start_with?("copy to ") ? "backup.copy_failed" : "backup.failed",
                    app: a.name, machine: v["attached_machine"], detail: "#{v['name']}: #{e.message}",
                    fields: { "volume" => v["name"], "step" => backup_step(e.message) })
        false
      end
      raise Error, "#{failed.size} of #{total} volume backups failed (see above)" if failed.any?
      next_step("flk volumes backups#{" --to #{o[:to]}" if o[:to]}")
    end

    # Where a backup failed, for the event: space (no room for it), hook (a
    # pre or post hook), verify (the copy was made and failed its check),
    # copy_to (made, but not copied to backup_copy_to), copy (the rest).
    def backup_step(msg)
      case msg
      when /\Acopy to / then "copy_to"
      when /verify hook/ then "verify"
      when /\A(pre|post) hook/ then "hook"
      when /not enough space/ then "space"
      else "copy"
      end
    end

    SKIP_CODE = 10 # the [flk.backup] changed hook's "nothing new"

    # backup --if-changed: which of these volumes have something new since
    # their newest good backup? Returns those, and the skipped ones whose
    # missing copy to backup_copy_to failed. A volume with nothing new gets
    # no backup: its newest good one gets "checked_at" (the host's
    # backup-age checks count from it, so a quiet week doesn't warn but a
    # dead job does), a backup.skipped event goes out, and a copy to
    # backup_copy_to that is missing is made.
    #
    # Each volume by itself:
    # - no good backup yet: back up.
    # - idle (no machine is running on it and its image hasn't been
    #   written since that backup): skip, whatever the others do. A kept,
    #   unattached volume isn't copied again each time the app's running
    #   one changed.
    # - the rest (a machine runs on it, or it was written): the app's own
    #   test ([flk.backup] changed) is asked once for all of them. Exit
    #   SKIP_CODE skips them; any other exit, a failing or hanging hook, or
    #   no hook: back them up.
    def backup_changed(a, vols, root, plan, hook_dir, copy:)
      newest = vols.to_h { |v| [v["id"], Backup.list(root, a.name, v).find { Backup.good?(_1) }] }
      fresh, known = vols.partition { newest[_1["id"]].nil? }
      fresh.each { puts "  #{_1['name']} has no good backup yet: backing up" }
      why = {}
      idle, ask = known.partition do |v|
        made = Backup.time_of(newest[v["id"]]["created_at"])
        volume_user(a, v).nil? && File.exist?(v["path"]) && made && File.mtime(v["path"]) <= made
      end
      idle.each { why[_1["id"]] = "no machine running, and the volume wasn't written since" }
      if ask.any? && (cmd = plan["changed"])
        oldest = ask.map { Backup.time_of(newest[_1["id"]]["created_at"]) }.compact.min
        puts "==> Anything new? #{cmd}"
        code, out = Backup.run_hook_status(cmd, hook_dir, { "FLK_APP" => a.name, "FLK_VOLUMES" => ask.map { _1["name"] }.join(" "),
                                                            "FLK_NEWEST_BACKUP" => oldest.utc.iso8601,
                                                            "FLK_NEWEST_BACKUP_EPOCH" => oldest.to_i.to_s })
        out.each_line { puts "    #{_1.scrub.chomp}" }
        if code == SKIP_CODE
          said = out.scrub.lines.map(&:strip).reject(&:empty?).last
          ask.each { why[_1["id"]] = said ? "changed hook: #{said}" : "the changed hook said so" }
          idle += ask
          ask = []
        else
          puts "  #{code.nil? ? 'the hook timed out' : "exit #{code}"}: backing up" \
               "#{" (only exit #{SKIP_CODE} skips)" unless code&.zero?}"
        end
      end
      skip = vols.select { |v| idle.include?(v) } # in the order asked for
      dest = (d = Host.settings["backup_copy_to"]) && copy ? Backup.copy_dest!(d) : nil
      missed = skip.reject do |v|
        b = newest[v["id"]]
        Backup.update_meta(b["path"], "checked_at" => Util.now, "checked_detail" => why[v["id"]])
        puts "==> #{a.name}/#{v['name']}: nothing new since #{b['file']} (#{why[v['id']]}); no backup made"
        Events.emit("backup.skipped", app: a.name, machine: v["attached_machine"],
                                      detail: "#{v['name']}: nothing new since #{b['file']} (#{why[v['id']]})",
                                      fields: { "volume" => v["name"], "file" => b["file"], "why" => why[v["id"]] })
        if dest && Array(b["copies"]).none? { _1["ok"] && !_1["pruned_at"] && _1["to"] == dest }
          copy_one(a, v, root, dest, b["file"], Backup.copy_keep)
        end
        true
      rescue Error => e
        warn Util.red("  ✘ #{v['name']}: #{e.message}")
        Events.emit("backup.copy_failed", app: a.name, machine: v["attached_machine"], detail: "#{v['name']}: #{e.message}",
                                          fields: { "volume" => v["name"], "to" => dest })
        false
      end
      [vols - skip, missed]
    end

    # Returns the backup's path. fast: the machine is stopped for us (a
    # deploy), so copy at normal I/O priority.
    # soft_verify: a failing verify hook warns instead of raising.
    def backup_one(a, v, root, plan, keep, hook_dir, check:, fast: false, soft_verify: false, extra: {})
      src = v["path"]
      raise Error, "#{src} is missing (is its disk mounted?)" unless File.exist?(src)
      dir = Backup.dir_for(root, a.name, v)
      FileUtils.mkdir_p(dir)
      space = Backup.make_room!(src, root, a.name, v, keep)
      if space[:pruned].any?
        puts Util.yellow("  low on space in #{root}: pruned #{space[:pruned].size} old backup#{'s' if space[:pruned].size > 1} first " \
                         "(#{space[:pruned].join(', ')})")
      end
      if space[:steady] > space[:available]
        puts Util.yellow("  ⚠ #{keep.tiers? ? "up to #{keep.most}" : keep} backups of #{v['name']} will take about #{Backup.gb(space[:steady])}; " \
                         "#{root} has room for about #{Backup.gb(space[:available])} (lower keep, or free space)")
      end
      m = volume_user(a, v)
      # a suspended machine's volume is copied as it lies, like a live
      # copy: what the machine holds in memory isn't in it
      mode = m ? plan["mode"] : (volume_holder(a, v) ? "suspended" : "offline")
      dst = File.join(dir, "#{v['name']}-#{Time.now.utc.strftime(Backup::STAMP)}.ext4")
      raise Error, "#{File.basename(dst)} already exists (two backups in one second); try again" if File.exist?(dst)
      puts "==> #{a.name}/#{v['name']}: #{Backup.gb(Backup.used_bytes(src))} used, " \
           "#{m ? "machine #{m.id} running, mode #{mode}" : 'no machine running'} -> #{dst}"
      t0 = Time.now
      trimmed = {}
      window = backup_copy(m, src, dst, mode, plan, hook_dir, fast: fast, trim: -> { trimmed.merge!(backup_trim(a, v)) })
      took = Time.now - t0
      state, replayed = check ? Backup.check(dst) : ["unchecked", false]
      Backup.write_meta(dst, { "app" => a.name, "volume_id" => v["id"], "volume" => v["name"], "size_gb" => v["size_gb"],
                               "source" => src, "machine" => m&.id, "release" => m&.release, "mode" => mode,
                               "check" => state, "journal_replayed" => replayed,
                               "created_at" => Util.now, "seconds" => took.round(1),
                               "window_seconds" => window.round(1) }.merge(trimmed).merge(extra))
      what = { "stop" => "machine down", "pause" => "machine paused", "live" => "copied live" }[mode]
      puts "  #{Util.green('✔')} #{File.basename(dst)} in #{took.round(1)}s" \
           "#{" (#{what} #{window.round(1)}s)" if what}, fsck: #{state}#{' (journal replayed)' if replayed}"
      verified = nil
      if plan["verify"] && check && state != "errors"
        res = Backup.verify(Backup.list(root, a.name, v).find { _1["path"] == dst }, hook: plan["verify"], hook_dir: hook_dir,
                            env: { "FLK_APP" => a.name, "FLK_VOLUME" => v["name"],
                                   "FLK_BACKUP_REASON" => extra["reason"] || "backup" })
        verified = res["verify"]
        puts "  #{res['verify'] == 'clean' ? Util.green('✔') : Util.red('✘')} verify hook: #{res['verify']}"
        if res["verify"] != "clean" && soft_verify
          puts Util.yellow("  ⚠ the verify hook failed (#{res['verify_detail']}), but this machine's release never passed " \
                           "its health checks: nothing good to protect, going on")
        elsif res["verify"] != "clean"
          raise Error, "the verify hook failed for #{File.basename(dst)}: #{res['verify_detail']}"
        end
      end
      log = dst.sub(/\.ext4\z/, ".fsck.log")
      if state == "errors"
        puts Util.yellow("  ⚠ e2fsck found errors it couldn't fix in the copy (#{log}); keep older backups until you've checked it")
      elsif state == "repaired"
        puts Util.yellow("  ⚠ e2fsck had to repair the copy (#{log}): the app was writing, or the volume has damage")
      end
      if Backup.same_fs?(src, dir)
        puts "  note: same disk as the volume (covers mistakes and corruption, not a failed disk)"
      end
      pruned = Backup.prune(root, a.name, v, keep)
      puts "  pruned #{pruned.size} old backup#{'s' if pruned.size > 1} (keeping #{keep})" if pruned.any?
      Events.emit("backup.succeeded", app: a.name, machine: m&.id, release: m&.release,
                                      detail: "#{v['name']}: #{File.basename(dst)}, mode #{mode}, fsck #{state}, #{took.round(1)}s",
                                      fields: { "volume" => v["name"], "file" => File.basename(dst), "mode" => mode, "fsck" => state,
                                                "verify" => verified, "secs" => took.round(1), "window_secs" => window.round(1),
                                                **trimmed,
                                                "bytes" => Backup.used_bytes(dst),
                                                "reason" => extra["reason"] || "backup" })
      dst
    end

    # A volume mounted with discard is trimmed in its running machine just
    # before it is copied, so its image (and what is copied) holds only
    # what the volume holds. { "trimmed_bytes" => what the image gave back }
    # or {} (no discard, or the trim failed: that only warns).
    def backup_trim(a, v)
      m = volume_user(a, v) or return {}
      return {} unless Array(m.config["mounts"]).any? { _1["volume"] == v["id"] && _1["discard"] }
      r = trim_volume(a, v)
      puts "  trim: #{Backup.gb(r['freed_bytes'])} given back to the host in #{r['seconds']}s"
      { "trimmed_bytes" => r["freed_bytes"] }
    rescue Error => e
      puts Util.yellow("  ⚠ no trim before the copy: #{e.message}")
      {}
    end

    # The copy itself; returns how long the machine was down, paused or
    # (live) being copied. Post hooks run even when something failed, so a
    # save-off is always undone.
    #
    # Where the volume's filesystem has reflinks and the backup dir is on
    # another one, that window is only a reflink beside the volume
    # (Backup.grab); the copy to the backup dir follows when the machine
    # runs again and the post hooks are done.
    def backup_copy(m, src, dst, mode, plan, hook_dir, fast: false, trim: nil)
      unless m
        Backup.copy(src, dst, idle: !fast)
        return 0
      end
      aside = nil
      begin
        backup_hooks(m, plan["pre"], "pre", hook_dir)
        sleep plan["settle"] if mode != "stop" && plan["settle"].positive?
        trim&.call
        t = Time.now
        case mode
        when "stop"
          File.write(m.path("backup"), Process.pid.to_s)
          begin
            Events.because("backup") { VM.stop(m, keep_desired: true, sync_ports: false) }
            aside = Backup.grab(src, dst) # the machine is down: be quick
          ensure
            FileUtils.rm_f(m.path("backup"))
            window = Time.now - t
            Events.because("backup") { boot(m, "Machine #{m.id} [#{m.name}] started again after the backup") }
          end
        when "pause"
          VM.pause(m)
          Events.machine("machine.paused", m, "pause-mode backup")
          begin
            aside = Backup.grab(src, dst) # the machine is frozen: be quick
          ensure
            VM.resume(m)
            Events.machine("machine.resumed", m, "after the backup")
            window = Time.now - t
          end
        else
          aside = Backup.grab(src, dst, idle: true)
          window = Time.now - t
        end
      ensure
        begin
          backup_hooks(m, plan["post"], "post", hook_dir)
        rescue Error => e
          warn Util.red("  ✘ post hook: #{e.message}")
        end
        FileUtils.rm_f(Backup.aside_path(src)) unless aside # nothing will copy from it
      end
      if aside
        puts "  the volume as it was is beside it (a reflink); copying that to the backup dir"
        Backup.finish(aside, dst, idle: !fast)
      end
      window
    end

    # [flk.backup] pre/post hooks: host commands (in the flk.toml's dir, with
    # FLK_APP, FLK_MACHINE, FLK_MACHINE_IP set) or console lines.
    def backup_hooks(m, hooks, phase, dir)
      hooks.each do |h|
        if h["run"]
          puts "  #{phase}: #{h['run']}"
          env = { "FLK_APP" => m.app.name, "FLK_MACHINE" => m.id, "FLK_MACHINE_IP" => m.ip }
          pid = Process.spawn(env, "sh", "-c", h["run"], chdir: dir, in: File::NULL)
          unless Util.wait_for(120, 0.1) { Process.wait(pid, Process::WNOHANG) }
            VM.kill(pid, "KILL")
            Process.wait(pid)
            raise Error, "#{phase} hook timed out after 120s: #{h['run']}"
          end
          raise Error, "#{phase} hook failed (exit #{$?.exitstatus}): #{h['run']}" unless $?.success?
        else
          puts "  #{phase}: console: #{h['console']}"
          log = m.path("console.log")
          offset = File.size?(log) || 0
          VM.send_line(m, h["console"])
          wait_for_log(log, offset, Regexp.new(h["wait"]), h["console"], h["timeout"]) if h["wait"]
        end
      end
    end

    def volumes_copy(args, o)
      a = app
      root = Backup.root!(o[:to])
      dest = Backup.copy_dest!(o[:dest] || Host.settings["backup_copy_to"])
      keep = Backup.copy_keep(o)
      vols = backup_volumes(a, args)
      raise Error, "#{a.name} has no volumes" if vols.empty?
      failed = vols.reject do |v|
        copy_one(a, v, root, dest, o[:backup], keep)
        true
      rescue Error => e
        warn Util.red("  ✘ #{v['name']}: #{e.message}")
        Events.emit("backup.copy_failed", app: a.name, detail: "#{v['name']}: #{e.message}", fields: { "volume" => v["name"], "to" => dest })
        false
      end
      raise Error, "#{failed.size} of #{vols.size} copies failed (see above)" if failed.any?
      next_step("flk volumes backups")
    end

    def copy_one(a, v, root, dest, ref, keep)
      b = Backup.find!(root, a.name, v, ref)
      print "==> copy #{v['name']}/#{b['file']} to #{dest} "
      e = Backup.send_copy(b, dest, a.name, v["name"], keep: keep)
      raise Error, "copy to #{dest} failed: #{e['error']}" unless e["ok"]
      Events.emit("backup.copied", app: a.name, detail: "#{v['name']}: #{b['file']} to #{dest}#{' (already there)' if e['already']}",
                                   fields: { "volume" => v["name"], "file" => b["file"], "to" => dest, "secs" => e["seconds"] })
      puts "#{Util.green('✔')} #{e['already'] ? 'already there' : "#{e['seconds']}s"}" \
           "#{"; pruned #{e['pruned'].size} old cop#{e['pruned'].size == 1 ? 'y' : 'ies'} there (keeping #{keep})" if e['pruned'].any?}"
    rescue Error
      puts Util.red("✘") if b
      raise
    end

    # --all: every app's, in one call (a tool that watches the host needn't
    # start flk once per app); --latest: each volume's newest only.
    def volumes_backups(args, o)
      raise Error, "--all and -a don't go together" if o[:all] && @app_name
      raise Error, "--all lists every app's volumes: it takes no volume names" if o[:all] && args.any?
      root = Backup.root!(o[:to])
      apps = o[:all] ? App.all : [app]
      tiers = false
      rows = apps.flat_map do |a|
        keep = Backup.keep((config_for(a.name)&.backup rescue nil))
        tiers ||= keep.tiers?
        (o[:all] ? a.volumes : backup_volumes(a, args)).flat_map do |v|
          bs = Backup.list(root, a.name, v)
          as = Backup.kept(bs.map { _1["file"] }, keep, bad: bs.reject { |b| Backup.good?(b) }.map { _1["file"] })
          bs = bs.first(1) if o[:latest]
          bs.map { _1.merge("app" => a.name, "volume" => v["name"], "kept_as" => as.fetch(_1["file"], [])) }
        end
      end
      return puts(JSON.pretty_generate(rows)) if o[:json]
      return puts("No backups#{" of #{apps.first.name}" unless o[:all]} in #{root}") if rows.empty?
      kept = tiers ? ["KEPT AS"] : [] # with only a count, the list's order says it
      Util.table([*("APP" if o[:all]), *%w[VOLUME BACKUP CREATED USED MODE CHECK VERIFIED COPIES], *kept],
                 rows.map { [*(_1["app"] if o[:all]), _1["volume"], _1["file"], Util.ago(_1["created_at"]) + (_1["checked_at"] ? " (current #{Util.ago(_1['checked_at'])})" : ""), Backup.gb(_1["bytes_used"]),
                             _1["mode"] || "-", _1["check"] || "-",
                             _1["verified_at"] ? "#{_1['verify']} #{Util.ago(_1['verified_at'])}" : "-",
                             Array(_1["copies"]).reject { |c| c["pruned_at"] }.map { |c| "#{c['ok'] ? '' : 'FAILED '}#{c['to']}" }.join(", ").then { |s| s.empty? ? "-" : s },
                             *(kept.any? ? [_1["kept_as"].empty? ? "goes at the next backup" : _1["kept_as"].join(", ")] : [])] })
    end

    def volumes_verify(args, o)
      a = app
      root = Backup.root!(o[:to])
      cfg = config_for(a.name)
      hook = cfg&.backup&.dig("verify")
      raise Error, "--backup and --all don't go together" if o[:backup] && o[:all]
      results = backup_volumes(a, args).flat_map do |v|
        bs = o[:all] ? Backup.list(root, a.name, v) : [Backup.find!(root, a.name, v, o[:backup])]
        bs.map do |b|
          print "==> #{v['name']}/#{b['file']} " unless o[:json]
          $stdout.flush
          r = Backup.verify(b, hook: hook, hook_dir: cfg&.dir || Dir.pwd, env: { "FLK_APP" => a.name, "FLK_VOLUME" => v["name"], "FLK_BACKUP_REASON" => "verify" })
          puts "#{r['verify'] == 'clean' ? Util.green('✔') : Util.red('✘')} #{r['verify']}: #{r['verify_detail']}" unless o[:json]
          r.merge("volume" => v["name"], "file" => b["file"], "path" => b["path"])
        end
      end
      raise Error, "#{a.name} has no volumes" if results.empty? && !o[:json]
      if o[:json]
        puts JSON.pretty_generate(results)
      else
        puts "  (no [flk.backup] verify hook: e2fsck only)" unless hook
      end
      bad = results.reject { _1["verify"] == "clean" }
      raise Error, "#{bad.size} of #{results.size} backups aren't clean" if bad.any?
      next_step("flk volumes backups") unless o[:json]
    end

    # The volume a backup belongs to; with allow_gone, also one that was
    # destroyed (its backups are kept by name).
    def backup_volume!(a, ref, allow_gone: false)
      a.volume!(ref)
    rescue Error
      raise unless allow_gone && ref.match?(/\A[a-z0-9_]{1,30}\z/)
      { "name" => ref }
    end

    # A backup into a new, unattached volume, with nothing stopped. from:
    # the app whose backup it is, when that isn't a (--from-app).
    def restore_as(a, v, b, o, from: nil)
      name = volume_name!(o[:as] || v["name"])
      id = "vol_#{SecureRandom.hex(8)}"
      path = o[:path] ? external_path!(o[:path]) : File.join(a.dir, "volumes", "#{id}.ext4")
      raise Error, "#{path} already exists" if File.exist?(path)
      raise Error, "#{File.dirname(path)} doesn't exist" if o[:path] && !File.directory?(File.dirname(path))
      FileUtils.mkdir_p(File.dirname(path))
      Backup.room!(b["path"], File.dirname(path)) unless b["move"]
      puts "==> Restoring #{b['shown'] || b['file']} (#{Util.ago(b['created_at'])}) as new volume #{name}"
      t0 = Time.now
      begin
        place_backup(b, path)
        state, = Backup.check(path) if Backup.needs_recovery?(path) # an unchecked copy: replay its journal
      rescue StandardError
        FileUtils.rm_f(path)
        raise
      end
      raise Error, "e2fsck found errors it couldn't fix in #{path}" if state == "errors"
      register_volume(a, { "id" => id, "name" => name, "size_gb" => (File.size(path) / 1024.0**3).ceil, "path" => path,
                           "restored_from" => b["file"] }.merge(o[:path] ? { "external" => true } : {})
                                                         .merge(from ? { "restored_from_app" => from.name } : {}))
      puts "Restored #{b['file']} into #{id} (#{name}) in #{(Time.now - t0).round(1)}s#{", at #{path}" if o[:path]}. " +
           (if from then "#{from.name} and its #{v['name']} weren't touched."
            elsif b["shown"] then "Nothing else was changed."
            else "#{v['name']} wasn't touched."
            end)
      source = (config_for(a.name)&.mounts || []).any? { _1["source"] == name }
      if source
        puts Util.yellow("Note: #{name} is a [[mounts]] source, so the next machine that needs a #{name} volume may attach this one.")
      end
      return next_step("flk deploy   (a machine takes #{name})", "flk files ls #{name}:/   (look inside)") if from && source
      next_step(from || b["shown"] ? "flk files ls #{name}:/   (look inside)" : "debugfs -R 'ls -l /' #{path}   (look inside)",
                "flk volumes destroy #{name}   (when done)")
    end

    # restore --from-app APP: another app's backup becomes a new volume of
    # this one, inside flk's state, so apps destroy removes it
    # (../spaceengineers.flk BUGS.flk.md #2: a restore drill in a trial
    # app needed a file outside flk). APP may be gone; its backups remain.
    def restore_from_app(a, args, o)
      raise Error, "--from-app #{o[:from_app]} is this app: leave it out (--as NEW makes a new volume here)" if o[:from_app] == a.name
      src = App.new(o[:from_app])
      v = src.exists? ? backup_volume!(src, args[0], allow_gone: true) : { "name" => volume_name!(args[0]) }
      b = Backup.find!(Backup.root!(o[:to]), src.name, v, args[1])
      restore_as(a, v, b, o, from: src)
    end

    # restore --discard-previous: deletes the images earlier restores of
    # this volume kept aside. Restores nothing.
    def discard_previous(args, o)
      raise Error, "--discard-previous takes the volume alone: it deletes what earlier restores kept aside and restores nothing" \
        unless args.size == 1 && !o[:as] && !o[:from_app] && !o[:path] && !o[:to]
      a = app
      v = a.volume!(args[0])
      left = restore_leftovers(v)
      return puts("#{v['name']} has no image kept from before a restore") if left.empty?
      left.each do |l|
        FileUtils.rm_f(l["path"])
        puts "Deleted #{l['path']} (#{Backup.gb(l['bytes'])}#{", kept since #{Util.ago(l['at'])}" if l['at']})"
      end
      Events.emit("volume.restore_leftovers_deleted", app: a.name, machine: v["attached_machine"],
                                                      detail: "#{v['name']}: #{left.size} image#{'s' if left.size > 1} from before a restore",
                                                      fields: { "volume" => v["name"], "count" => left.size, "bytes" => left.sum { _1["bytes"] } })
      next_step("flk disk")
    end

    # restore --from FILE: an image file as the backup (a copy kept
    # somewhere else, a backup of another host). shown: what messages call
    # it; move: it's flk's own temporary file beside the volume, so it
    # becomes the volume and isn't copied.
    def file_backup(file, shown: nil, move: false)
      path = File.expand_path(file)
      shown ||= path
      raise Error, "#{shown} doesn't exist" unless File.exist?(path)
      raise Error, "#{shown} isn't a file" unless File.file?(path)
      raise Error, "#{shown} can't be read by #{Etc.getpwuid.name}" unless File.readable?(path)
      unless Backup.ext4?(path)
        raise Error, "#{shown} isn't an ext4 image: --from takes a volume's image, as flk volumes backup writes them (BACKUP_DIR/APP/VOLUME/*.ext4)"
      end
      { "file" => File.basename(shown), "path" => path, "created_at" => File.mtime(path).utc.iso8601, "shown" => shown, "move" => move }
    end

    def place_backup(b, dst) = b["move"] ? File.rename(b["path"], dst) : Backup.copy(b["path"], dst)

    FROM_ALONE = "--from FILE is the backup: it goes with the volume only (no BACKUP, --to or --from-app)"

    def volumes_restore(args, o)
      return discard_previous(args, o) if o[:discard_previous]
      raise Error, "restore takes a volume and optionally a backup" unless (1..2).cover?(args.size)
      raise Error, "--path goes with --as" if o[:path] && !o[:as] && !o[:from_app]
      raise Error, FROM_ALONE if o[:from] && (args.size != 1 || o[:to] || o[:from_app])
      a = app
      return restore_from_app(a, args, o) if o[:from_app]
      v = backup_volume!(a, args[0], allow_gone: o[:as])
      b = o[:from] ? file_backup(o[:from]) : Backup.find!(Backup.root!(o[:to]), a.name, v, args[1])
      return restore_as(a, v, b, o) if o[:as]
      restore_over(a, v, b)
    end

    # The far end of `flk volumes restore NAME --from FILE` typed on
    # another host: the image arrives as a tar stream on stdin, is unpacked
    # beside where the volume's image is (so it only has to be renamed)
    # and restored as --from does.
    def volumes_receive(args, o)
      raise Error, "receive takes one volume" unless args.size == 1
      a = app
      v = backup_volume!(a, args[0], allow_gone: o[:as])
      if o[:as]
        volume_name!(o[:as])
        dir = o[:path] ? File.dirname(external_path!(o[:path])) : File.join(a.dir, "volumes")
        raise Error, "#{dir} doesn't exist" if o[:path] && !File.directory?(dir)
        raise Error, "#{File.expand_path(o[:path])} already exists" if o[:path] && File.exist?(File.expand_path(o[:path]))
        FileUtils.mkdir_p(dir)
      else
        raise Error, "--path goes with --as" if o[:path]
        if (m = volume_holder(a, v)) # before anything is sent
          raise Error, held_by(m, v)
        end
        dir = File.dirname(v["path"])
      end
      need = o[:bytes].to_i
      free = Backup.free_bytes(dir)
      raise Error, "not enough space in #{dir}: the image needs about #{Backup.gb(need)}, #{Backup.gb(free)} is free" unless Backup.room?(need, free)
      tar = Util.which("tar") or raise Error, "tar is needed to receive an image"
      Dir.mktmpdir(".flk-receive-", dir) do |t|
        system(tar, "-x", "-S", "-C", t, "--no-same-owner", "-f", "-") or raise Error, "the image didn't arrive whole (tar failed): nothing was restored"
        got = Dir.children(t)
        raise Error, "expected one image in the stream, got #{got.size}: nothing was restored" unless got.size == 1
        b = file_backup(File.join(t, got.first), shown: o[:from] || got.first, move: true)
        o[:as] ? restore_as(a, v, b, o) : restore_over(a, v, b)
      end
    end

    def restore_over(a, v, b)
      if (m = volume_holder(a, v))
        raise Error, held_by(m, v)
      end
      dst = v["path"]
      raise Error, "#{b['shown']} is #{v['name']}'s own image" if b["shown"] && File.exist?(dst) && File.identical?(b["path"], dst)
      Backup.room!(b["path"], File.dirname(dst)) unless b["move"]
      aside = "#{dst}.before-restore-#{Time.now.utc.strftime(Backup::STAMP)}"
      puts "==> Restoring #{v['name']} from #{b['shown'] || b['file']} (#{Util.ago(b['created_at'])})"
      Util.with_lock do
        raise Error, "#{v['name']} is in use again" if volume_holder(a, v)
        place_backup(b, "#{dst}.restoring")
        if b["shown"] # not one of flk's checked backups: replay its journal, and refuse a broken one
          state, = Backup.check("#{dst}.restoring") if Backup.needs_recovery?("#{dst}.restoring")
          if state == "errors"
            FileUtils.rm_f("#{dst}.restoring")
            raise Error, "e2fsck found errors it couldn't fix in #{b['shown']} (#{Backup.log_path("#{dst}.restoring", 'fsck')}): " \
                         "#{v['name']} wasn't changed"
          end
        end
        File.rename(dst, aside) if File.exist?(dst)
        File.rename("#{dst}.restoring", dst)
        set_volume_size(a, v, dst)
        Events.emit("volume.restored", app: a.name, machine: v["attached_machine"], detail: "#{v['name']} from #{b['file']}")
      end
      puts "Restored #{v['name']}. The previous image is kept at #{aside}; when you're happy, delete it with: " \
           "flk volumes restore #{v['name']} --discard-previous"
      next_step(v["attached_machine"] ? "flk machine start #{v['attached_machine']}" : "flk deploy")
    end
  end
end

module Flk
  # flk resume, stop-all, disk, images
  class CLI
    private

    # flk peers: every known peer, asked at once.
    def cmd_peers(_args, o)
      mine = Peer.remote_apps
      names = (Peer.peers.keys + mine.values.map { _1["host"] }).uniq.sort
      here = { "version" => VERSION, "subnet" => "#{Net::SUBNET}.0/24" }
      rows = names.map do |n|
        Thread.new do
          row = { "name" => n, "dest" => Peer.dest(n), "reachable" => false, "flk_version" => nil, "schema" => nil, "host" => nil,
                  "subnet" => nil, "same_version" => nil, "same_subnet" => nil,
                  "apps" => mine.select { |_, v| v["host"] == n }.keys.sort, "why" => nil }
          begin
            hi = Peer.hello(n)
            row.merge!("reachable" => true, "flk_version" => hi["version"], "schema" => hi["schema"], "host" => hi["host"],
                       "subnet" => hi["subnet"], "same_version" => hi["version"] == here["version"],
                       "same_subnet" => hi["subnet"] == here["subnet"])
          rescue Error => e
            row["why"] = e.message
          end
          row
        end
      end.map(&:value)
      if o[:json]
        puts JSON.pretty_generate(rows)
      elsif rows.empty?
        puts "No peers: this host (#{Peer.self_name}) hasn't deployed to another, and #{Host::PATH} lists none under [peers]."
        puts "Next: flk help remote"
      else
        puts "This host: #{Peer.self_name}  flk #{VERSION}  machines on #{here['subnet']}"
        Util.table(%w[PEER DEST STATE FLK NAME-THERE SUBNET APPS], rows.map do |r|
          state = r["reachable"] ? Util.green("ok") : Util.red("unreachable")
          ver = r["flk_version"] ? "#{r['flk_version']}#{' (differs)' if r['same_version'] == false}" : "-"
          [r["name"], r["dest"], state, ver, r["host"] || "-", r["subnet"] || "-", r["apps"].join(",")]
        end)
        rows.reject { _1["reachable"] }.each { warn "  #{_1['name']}: #{_1['why']}" }
        rows.select { _1["reachable"] && _1["host"] != _1["name"] }.each do |r|
          puts "  #{r['name']} calls itself '#{r['host']}': that is the name [flk] host needs (or set name = \"#{r['name']}\" in host.toml there)"
        end
      end
      exit 1 if rows.any? { !_1["reachable"] }
    end

    # Runs `flk ARGV` (a --json command) on every known peer at once:
    # [{ "name", "reachable", "why", "data" }], data the parsed answer.
    def ask_peers(argv, timeout: 30)
      names = (Peer.peers.keys + Peer.remote_apps.values.map { _1["host"] }).uniq.sort - [Peer.self_name, Peer::LOCAL]
      names.map do |n|
        Thread.new do
          out, err, code = Peer.capture(n, argv, timeout: timeout)
          if code.zero?
            { "name" => n, "reachable" => true, "why" => nil, "data" => JSON.parse(out) }
          else
            why = err.lines.map(&:strip).reject(&:empty?).last.to_s
            { "name" => n, "reachable" => code != Peer::SSH_FAILED, "why" => why.empty? ? "flk #{argv.join(' ')} failed there (exit #{code})" : why, "data" => nil }
          end
        rescue JSON::ParserError
          { "name" => n, "reachable" => true, "why" => "flk #{argv.join(' ')} printed something else there (an older flk?)", "data" => nil }
        rescue Error => e
          { "name" => n, "reachable" => false, "why" => e.message, "data" => nil }
        end
      end.map(&:value)
    end

    def lifecycle_machines = (@app_name ? [app] : App.all).flat_map(&:machines)

    # The reason for a stop-all or resume: flk's units run them at
    # shutdown and boot (systemd sets INVOCATION_ID), people by hand.
    def host_or(by_hand) = ENV["INVOCATION_ID"].to_s.empty? ? by_hand : "host"

    def host_booted_at
      t = File.read("/proc/stat")[/^btime (\d+)/, 1]
      t && Time.at(t.to_i).utc.iso8601
    rescue SystemCallError
      nil
    end
    
    # What flk's units last did, and under which boot of the host (the
    # kernel's boot id, new at every boot): STATE/host-boot.json. Yields
    # the record before this run (nil: none yet) and stores what the block
    # returns merged over it. nil when the boot id can't be read.
    BOOT_ID_FILE = "/proc/sys/kernel/random/boot_id"
    def host_record(state)
      id = File.read(ENV["FLK_BOOT_ID_FILE"] || BOOT_ID_FILE).strip
      return nil if id.empty?
      FileUtils.mkdir_p(ROOT)
      File.open(File.join(ROOT, "host-boot.json"), File::RDWR | File::CREAT, 0o644) do |io|
        io.flock(File::LOCK_EX)
        was = (JSON.parse(io.read) rescue nil)
        was = nil unless was.is_a?(Hash)
        io.rewind
        io.truncate(0)
        io.write(JSON.generate("boot_id" => id, "state" => state, "at" => Util.now))
        yield was, id
      end
    rescue SystemCallError
      nil
    end
    
    # host.started, when a unit runs flk resume: a boot of the host is the
    # first one under a new boot id. A unit's stop-all records the id too,
    # so only a host that never ran either under this flk can't tell
    # (boot is left out then).
    def host_started(machines)
      return if ENV["INVOCATION_ID"].to_s.empty? || @app_name
      boot = host_record("started") { |was, id| was && was["boot_id"] != id }
      Events.emit("host.started", detail: { true => "the host booted", false => "flk's units were restarted" }[boot] || "flk's units started",
                  fields: { "boot" => boot, "booted_at" => host_booted_at, "machines" => machines })
    end
    
    # host.stopping, when a unit runs flk stop-all: once per stop (two of
    # flk's units run stop-all at a shutdown).
    def host_stopping(machines)
      return if ENV["INVOCATION_ID"].to_s.empty? || @app_name
      again = host_record("stopping") { |was, id| was && was["boot_id"] == id && was["state"] == "stopping" }
      return if again
      out, = Open3.capture2e("timeout", "5", "systemctl", "is-system-running") rescue nil
      down = out.nil? ? nil : out.strip == "stopping"
      Events.emit("host.stopping", detail: { true => "the host is shutting down", false => "flk's units are being stopped" }[down] || "flk's units are stopping",
                  fields: { "shutdown" => down, "machines" => machines })
    end
    
    def cmd_resume(_args, _o)
      todo = lifecycle_machines.select { _1.desired_state == "started" && !_1.running? }
      VM.ensure_server
      host_started(todo.size)
      return puts("Nothing to resume") if todo.empty?
      puts "==> Resuming #{todo.size} machine#{'s' if todo.size > 1}"
      failed = todo.reject do |m|
        Events.because(host_or("resume")) { boot(m, "#{m.app.name}: #{m.id} [#{m.name}] resumed") }
        true
      rescue AlreadyRunning # a restart policy's revive got there first (at boot)
        puts "  #{Util.green('✔')} #{m.app.name}: #{m.id} [#{m.name}] already running"
        true
      rescue SnapshotUnfit => e # nobody to ask: it stays suspended, its state isn't thrown away here
        Events.machine("machine.resume_failed", m, e.message)
        warn Util.red("  ✘ #{m.app.name}: #{m.id} [#{m.name}] stays suspended: #{e.message}")
        false
      rescue Error => e
        warn Util.red("  ✘ #{m.app.name}: #{m.id} [#{m.name}]: #{e.message}")
        false
      end
      raise Error, "#{failed.size} machine#{'s' if failed.size > 1} didn't resume (see above; flk help troubleshoot)" if failed.any?
      next_step("flk context --all")
    end

    # Graceful, in parallel (each gets its kill_timeout), and remembering
    # they should run: what the host does at shutdown.
    #
    # A machine whose app says on_host_stop = "suspend" (or any, with
    # --suspend) is suspended instead, and stopped the usual way when
    # that can't be done: going down must not fail on it.
    # flk stop-all --check: what a stop of the host would interrupt, as
    # the apps themselves say (spaceengineers BUGS.flk.md #10). Each app
    # with a running machine is asked through its [flk] before_host_stop
    # command, all at once; nothing is stopped.
    def stop_all_check(o)
      raise Error, "--check stops nothing: it doesn't go with --suspend" if o[:suspend]
      rows = o[:wait_hooks] ? wait_hooks(o) : ask_running_apps
      objecting = rows.count { _1["ok"] == false }
      if o[:json]
        puts JSON.pretty_generate(rows)
      elsif rows.empty?
        puts "Nothing running: a stop interrupts nothing"
      else
        puts "==> Asking #{rows.size} running app#{'s' if rows.size > 1} (nothing is stopped)" unless o[:wait_hooks]
        say_answers(rows)
        puts objecting.zero? ? "Nothing objects to a stop." : "#{objecting} app#{'s' if objecting > 1} object#{'s' if objecting == 1} to a stop."
      end
      exit Commands::CLI_CHECK_FAILED unless objecting.zero?
    end

    def say_answers(rows)
      rows.each do |r|
        said = r["detail"] ? ": #{r['detail']}" : ""
        puts case r["ok"]
             when true then "  #{Util.green('✔')} #{r['app']}: fine with a stop#{said}"
             when false then "  #{Util.red('✘')} #{r['app']} objects#{said}"
             else "  - #{r['app']}: not asked#{r['detail'] ? said : ' (no [flk] before_host_stop in its flk.toml)'}"
             end
      end
    end

    WAIT_HOOKS_EVERY = 15

    # --wait-hooks TIME: the apps are asked again every 15s until none
    # objects or TIME is over. Returns the last answers; what objects is
    # said when it changes (on stderr with --json).
    def wait_hooks(o)
      md = /\A(\d+)([smh]?)\z/.match(o[:wait_hooks]) or raise Error, "--wait-hooks takes a time: 90s, 10m, 2h (got '#{o[:wait_hooks]}')"
      limit = md[1].to_i * { "" => 1, "s" => 1, "m" => 60, "h" => 3600 }[md[2]]
      every = (ENV["FLK_WAIT_HOOKS_EVERY"] || WAIT_HOOKS_EVERY).to_f
      out = o[:json] ? $stderr : $stdout
      t0 = Time.now
      told = nil
      loop do
        rows = ask_running_apps
        no = rows.select { _1["ok"] == false }
        left = limit - (Time.now - t0)
        return rows if no.empty? || left <= 0
        now = no.map { "#{_1['app']} objects#{": #{_1['detail']}" if _1['detail']}" }
        if now != told
          out.puts "==> Waiting up to #{duration(left.ceil)} for #{no.size} app#{'s' if no.size > 1} (asked again every #{every.round}s; nothing is stopped)"
          now.each { out.puts "  #{Util.red('✘')} #{_1}" }
          out.flush
          told = now
        end
        sleep [every, left].min
      end
    end

    def ask_running_apps
      running = lifecycle_machines.select(&:running?).group_by { _1.app.name }
      running.map do |name, ms|
        Thread.new do
          row = { "app" => name, "machines" => ms.map(&:id), "command" => nil, "ok" => nil, "detail" => nil }
          begin
            cfg = config_for(name) or next row.merge("detail" => "flk can't find its flk.toml")
            cmd = cfg.before_host_stop or next row
            ok, last = ask_app(cmd, cfg.dir, "FLK_APP" => name, "FLK_MACHINES" => ms.map(&:id).join(" "))
            row.merge("command" => cmd, "ok" => ok, "detail" => last)
          rescue Error => e
            row.merge("detail" => e.message)
          end
        end
      end.map(&:value)
    end

    ASK_TIMEOUT = 60

    # Runs an app's command; [passed, its last line]. One that hangs is
    # stopped and counts as an objection: nobody answered for the app.
    def ask_app(cmd, dir, env)
      Open3.popen2e(env, "sh", "-c", cmd, chdir: dir, in: File::NULL, pgroup: true) do |_i, out, t|
        text = +""
        reader = Thread.new { out.each_line { text << _1 } rescue nil }
        unless t.join(ASK_TIMEOUT)
          Process.kill("TERM", -t.pid) rescue nil
          reader.join(2)
          next [false, "no answer in #{ASK_TIMEOUT}s"]
        end
        reader.join(2)
        last = text.scrub.lines.map(&:strip).reject(&:empty?).last
        st = t.value
        [st.success?, last || (st.success? ? nil : (st.exitstatus ? "exit #{st.exitstatus}" : "signal #{st.termsig}"))]
      end
    rescue SystemCallError => e
      [false, e.message]
    end

    def cmd_stop_all(_args, o)
      return stop_all_check(o) if o[:check]
      raise Error, "--json goes with --check" if o[:json]
      if o[:wait_hooks]
        no = wait_hooks(o).select { _1["ok"] == false }
        unless no.empty?
          say_answers(no)
          puts "Still objecting after #{o[:wait_hooks]}: nothing was stopped (flk stop-all stops them anyway)."
          exit Commands::CLI_CHECK_FAILED
        end
      end
      todo = lifecycle_machines.select(&:running?)
      host_stopping(todo.size)
      return puts("Nothing running") if todo.empty?
      puts "==> Stopping #{todo.size} machine#{'s' if todo.size > 1} (flk resume brings them back)"
      todo.map do |m|
        Thread.new do
          Events.because(host_or("stop-all")) do
            if o[:suspend] || m.config["on_host_stop"] == "suspend"
              begin
                info = VM.suspend(m, keep_desired: true, sync_ports: false)
                next puts("  #{m.app.name}: #{m.id} [#{m.name}] suspended (#{Backup.gb(info['bytes'].to_i)} of memory on disk)")
              rescue Error => e
                puts Util.yellow("  #{m.app.name}: #{m.id} [#{m.name}] not suspended, stopping it instead: #{e.message}")
              end
            end
            VM.stop(m, keep_desired: true, sync_ports: false)
            puts "  #{m.app.name}: #{m.id} [#{m.name}] stopped"
          end
        rescue StandardError => e
          warn "  #{m.app.name}: #{m.id} [#{m.name}]: #{e.message}"
        end
      end.each(&:join)
      Ports.sync!
    end

    # Allocated (sparse-aware) and apparent bytes of the files given.
    def du(paths)
      paths.each_with_object({ "bytes" => 0, "apparent" => 0 }) do |p, h|
        s = File.stat(p)
        next unless s.file?
        h["bytes"] += s.blocks * 512
        h["apparent"] += s.size
      rescue SystemCallError
        nil
      end
    end

    def du_tree(dir) = du(Dir.glob(File.join(dir, "**", "*"), File::FNM_DOTMATCH))

    def add_du(a, b) = { "bytes" => a["bytes"] + b["bytes"], "apparent" => a["apparent"] + b["apparent"] }

    DISK_KINDS = %w[images rootfs volumes logs snapshots external_volumes].freeze

    def cmd_disk(_args, o)
      zero = { "bytes" => 0, "apparent" => 0 }
      apps = App.all.map do |a|
        md = File.join(a.dir, "machines", "*")
        vols = a.volumes.map { _1["path"] }
        internal, external = vols.partition { _1.start_with?("#{ROOT}/") }
        h = { "app" => a.name,
              "images" => du(Dir[File.join(a.dir, "images", "*.ext4")]),
              "rootfs" => du(Dir[File.join(md, "{rootfs,config}.ext4")]),
              "volumes" => du(internal),
              "logs" => du(Dir[File.join(md, "{console.log,console.log.1,firecracker.log}")]),
              # a suspended machine's memory, and what a resumed one still holds of
              # it (deleted, but mapped by its Firecracker until it stops)
              "snapshots" => add_du(du(Dir[File.join(md, "snapshot", "*")]),
                                    a.machines.select(&:running?).filter_map { _1.h["snapshot_held"] }
                                     .reduce(zero) { add_du(_1, _2) }),
              "external_volumes" => du(external) }
        # images flk volumes restore kept aside (flk volumes restore NAME --discard-previous)
        left = a.volumes.flat_map { restore_leftovers(_1) }
        h["restore_leftovers"] = du(left.map { _1["path"] }).merge("count" => left.size)
        h["total"] = DISK_KINDS[0..4].map { h[_1] }.reduce(zero) { add_du(_1, _2) } # in the state dir
        h
      end
      totals = DISK_KINDS.to_h { |k| [k, apps.map { _1[k] }.reduce(zero) { add_du(_1, _2) }] }
      backups = begin
        dir = Host.settings["backup_dir"]
        if dir && File.directory?(dir)
          per = App.all.to_h do |a|
            vols = a.volumes.map { _1["name"] }.uniq.to_h do |n|
              files = Dir[File.join(dir, a.name, n, "*.ext4")].grep(%r{/#{n}-\d{8}T\d{6}Z\.ext4\z})
              [n, du(Dir[File.join(dir, a.name, n, "*")]).merge("count" => files.size)]
            end
            [a.name, du_tree(File.join(dir, a.name)).merge("volumes" => vols)]
          end
          { "dir" => dir, "apps" => per }.merge(per.values.reduce(zero) { add_du(_1, _2) })
        end
      rescue Error
        nil
      end
      store = engine_store
      copy_to = Host.settings["backup_copy_to"]
      doc = { "state_dir" => { "path" => ROOT }.merge(du_tree(ROOT)), "apps" => apps,
              "totals" => totals, "backups" => backups, "engine_store" => store,
              "filesystems" => { "state_dir" => fs_facts(ROOT), "backup_dir" => fs_facts(backups && backups["dir"]),
                                 "backup_copy_to" => if copy_to.nil? then nil
                                                     elsif Backup.remote?(copy_to) then { "path" => copy_to, "remote" => true }
                                                     else fs_facts(File.expand_path(copy_to))
                                                     end } }
      return puts(JSON.pretty_generate(doc)) if o[:json]
      gb = ->(h) { Backup.gb(h["bytes"]) }
      Util.table(%w[APP IMAGES ROOTFS VOLUMES LOGS SNAPSHOTS TOTAL EXTERNAL_VOLUMES],
                 apps.map { |a| [a["app"], *%w[images rootfs volumes logs snapshots total external_volumes].map { gb[a[_1]] }] })
      puts "\nState dir #{ROOT}: #{gb[doc['state_dir']]}"
      puts "Backups in #{backups['dir']}: #{gb[backups]}" if backups
      left = apps.select { _1["restore_leftovers"]["count"].positive? }
      if left.any?
        puts "Kept from before a restore: #{gb[left.map { _1['restore_leftovers'] }.reduce(zero) { add_du(_1, _2) }]} " \
             "(#{left.map { _1['app'] }.join(', ')}); delete with: flk -a APP volumes restore NAME --discard-previous"
      end
      if store && store["bytes"]
        puts "Container images in #{store['engine']}'s store (#{store['path']}): #{Backup.gb(store['bytes'])}" \
             "#{", of which flk images prune would free about #{Backup.gb(store['freeable_bytes'])}" if store['freeable_bytes'].to_i.positive?}"
      end
      puts "Container images: flk images"
    end

    def images_list(_args, o)
      rows = Image.list.map do |i|
        name = i["repo"].delete_prefix("flk.local/")
        a = App::NAME_RE.match?(name) ? App.new(name) : nil
        live = a&.exists?
        rel = i["tag"][/\Av(\d+)\z/, 1]&.to_i
        ms = live ? a.machines : []
        trial = i["tag"] == Image::TRIAL_TAG
        i.merge("app" => name, "release" => rel, "orphan" => !live && !trial, "trial" => trial,
                "current" => live && rel && a.current_release&.dig("version") == rel || false,
                "in_use" => !rel.nil? && ms.any? { _1.release == rel },
                "running" => !rel.nil? && ms.any? { _1.release == rel && _1.running? })
      end
      return puts(JSON.pretty_generate(rows)) if o[:json]
      return puts("No flk images") if rows.empty?
      Util.table(%w[REPO TAG SIZE CREATED STATUS], rows.map do |r|
        status = if r["trial"] then "flk build (not a release)"
                 elsif r["orphan"] then "orphan (flk apps prune)"
                 elsif r["running"] then "running"
                 elsif r["in_use"] then "in use (stopped)"
                 elsif r["current"] then "current"
                 else "kept (rollback)"
                 end
        [r["repo"], r["tag"], r["size_bytes"] ? Backup.gb(r["size_bytes"]) : "?", r["created_at"] ? Util.ago(r["created_at"]) : "?", status]
      end)
    end

    # Frees the engine's store of what flk doesn't keep (../mud
    # BUGS.flk.md #5: a general `podman image prune -a` took flk's kept
    # images and every base image, so each next deploy rebuilt from scratch).
    # What flk images prune removes now: { "tags" (image names), "images"
    # ([{ id, bytes, names, dangling }]: the images that go with them, and
    # the untagged ones nothing uses), "build_dirs", "bytes", "estimate"
    # (Image.freeable) }.
    def images_prune_plan
      gone = App.all.flat_map do |a|
        Image.prunable_tags(a, config_for(a.name)&.keep_releases || 2).map { "#{Image.repo(a.name)}:#{_1}" }
      end
      gone += Image.orphan_repos.flat_map { |n| Image.tags(n).map { "#{Image.repo(n)}:#{_1}" } }
      gone += Image.trial_tags
      trials = Dir.glob(File.join(ROOT, "build", "*")).reject { App.new(File.basename(_1)).exists? }
      dangling = Image.dangling_ids.map(&Image::SHORT_ID)
      names = Image.names_by_id
      untagged = names.select { |_id, ns| (ns - gone).empty? }.keys - dangling # every name it has goes
      free = Image.freeable(dangling + untagged)
      images = (untagged + dangling).map do |id|
        { "id" => id, "bytes" => free["images"][id], "names" => dangling.include?(id) ? [] : names[id], "dangling" => dangling.include?(id) }
      end
      { "tags" => gone, "images" => images, "build_dirs" => trials, "bytes" => free["bytes"], "estimate" => free["estimate"] }
    end

    # Frees the engine's store of what flk doesn't keep (../mud
    # BUGS.flk.md #5: a general `podman image prune -a` took flk's kept
    # images and every base image, so each next deploy rebuilt from scratch).
    def images_prune(_args, o)
      plan = images_prune_plan
      gone, trials = plan["tags"], plan["build_dirs"]
      dangling = plan["images"].select { _1["dangling"] }
      about = plan["bytes"] ? "about #{Backup.gb(plan['bytes'])}#{' at most (shared layers counted)' if plan['estimate'] == 'sizes'}" : nil
      if o[:dry_run]
        return puts(JSON.pretty_generate(plan.merge("dry_run" => true))) if o[:json]
        puts gone.empty? ? "No flk image tags to remove" : "Would remove #{gone.size} image tag#{'s' unless gone.size == 1}:"
        gone.each { puts "  #{_1}" }
        puts "Would remove #{dangling.size} dangling image#{'s' unless dangling.size == 1} (no tag, nothing uses them)"
        trials.each { puts "Would remove #{_1} (flk build's log; no such app)" }
        puts "Would free #{about} in #{File.basename(Image.engine)}'s store" if about
        return
      end
      out = o[:json] ? $stderr : $stdout
      gone.each { system(Image.engine, "rmi", _1, out: File::NULL, err: File::NULL) }
      out.puts "Removed #{gone.size} image tag#{'s' unless gone.size == 1}#{": #{gone.join(', ')}" if gone.any?}"
      trials.each { FileUtils.rm_rf(_1) }
      out.puts "Removed #{trials.size} flk build dir#{'s' unless trials.size == 1} of apps that don't exist" if trials.any?
      # untagging can leave images dangling: count again
      left = Image.dangling_ids
      Image.prune_dangling! if left.any?
      out.puts "Removed #{left.size} dangling image#{'s' unless left.size == 1}"
      out.puts "Freed #{about} in #{File.basename(Image.engine)}'s store" if about && plan["bytes"].positive?
      FileUtils.rm_f(ENGINE_STORE_CACHE) # what doctor remembers of the store is out of date
      return puts(JSON.pretty_generate(plan.merge("dry_run" => false))) if o[:json]
      next_step("flk images", "flk disk")
    end

    ENGINE_STORE_CACHE = File.join(ROOT, "engine-store.json")

    # The engine's store for flk disk and doctor: Image.store, and what
    # flk images prune would free of it. nil without an engine.
    #
    # Working it out asks the engine about every image (seconds on a host
    # with many), so doctor and context, which run all the time, take the
    # last answer when it is younger than max_age seconds ("at" says how
    # old); flk disk always asks, and anything that prunes drops it.
    def engine_store(max_age: nil)
      if max_age && (c = JSON.parse(File.read(ENGINE_STORE_CACHE)) rescue nil) &&
         (t = Backup.time_of(c["at"])) && Time.now - t < max_age && c["engine"] == File.basename(Image.engine)
        return c
      end
      st = Image.store or return nil
      plan = images_prune_plan
      st = st.merge("freeable_bytes" => plan["bytes"], "freeable_images" => plan["images"].size, "estimate" => plan["estimate"],
                    "prune" => "flk images prune", "at" => Util.now)
      Util.write_json(ENGINE_STORE_CACHE, st) rescue nil
      st
    rescue Error, SystemCallError
      nil
    end

    # Where a directory lives: { path, device, fstype, free_bytes, reflink
    # (can a file be cloned there; nil when it couldn't be told) }. nil for a path that isn't there.
    def fs_facts(path)
      return nil unless path && File.directory?(path)
      dev, type = Util.run!("findmnt", "-no", "SOURCE,FSTYPE", "-T", path).split
      { "path" => path, "device" => dev, "fstype" => type, "free_bytes" => Backup.free_bytes(path), "reflink" => reflink_there?(path, type) }
    rescue Error, SystemCallError
      { "path" => path, "device" => nil, "fstype" => nil, "free_bytes" => nil, "reflink" => nil }
    end

    # Read from the filesystem's own facts, nothing written: btrfs always
    # can; XFS when it was made with reflink=1; the rest can't.
    def reflink_there?(dir, type)
      case type
      when "btrfs" then true
      when "xfs"
        out, st = Open3.capture2e(Util.which("xfs_info") || "/usr/sbin/xfs_info", dir)
        st.success? ? out.include?("reflink=1") : nil
      else false
      end
    rescue SystemCallError
      nil
    end

    # The images flk volumes restore kept aside for a volume
    # (FILE.before-restore-TIME), newest first: [{ path, bytes, at }].
    def restore_leftovers(v)
      Dir.glob("#{v['path']}.before-restore-*").filter_map do |f|
        t = f[/\.before-restore-(\d{8}T\d{6}Z)\z/, 1] or next
        { "path" => f, "bytes" => Backup.used_bytes(f), "at" => (Backup.stamp_time(t).utc.iso8601 rescue nil) }
      end.sort_by { _1["path"] }.reverse
    rescue SystemCallError
      []
    end
  end
end

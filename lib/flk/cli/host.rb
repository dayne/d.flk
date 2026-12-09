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

    def lifecycle_machines = (@app_name ? [app] : App.all).flat_map(&:machines)

    # The reason for a stop-all or resume: flk's units run them at
    # shutdown and boot (systemd sets INVOCATION_ID), people by hand.
    def host_or(by_hand) = ENV["INVOCATION_ID"].to_s.empty? ? by_hand : "host"

    def cmd_resume(_args, _o)
      todo = lifecycle_machines.select { _1.desired_state == "started" && !_1.running? }
      VM.ensure_server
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
    def cmd_stop_all(_args, o)
      todo = lifecycle_machines.select(&:running?)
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
      doc = { "state_dir" => { "path" => ROOT }.merge(du_tree(ROOT)), "apps" => apps,
              "totals" => totals, "backups" => backups }
      return puts(JSON.pretty_generate(doc)) if o[:json]
      gb = ->(h) { Backup.gb(h["bytes"]) }
      Util.table(%w[APP IMAGES ROOTFS VOLUMES LOGS SNAPSHOTS TOTAL EXTERNAL_VOLUMES],
                 apps.map { |a| [a["app"], *%w[images rootfs volumes logs snapshots total external_volumes].map { gb[a[_1]] }] })
      puts "\nState dir #{ROOT}: #{gb[doc['state_dir']]}"
      puts "Backups in #{backups['dir']}: #{gb[backups]}" if backups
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
    def images_prune(_args, o)
      gone = App.all.flat_map do |a|
        Image.prunable_tags(a, config_for(a.name)&.keep_releases || 2).map { "#{Image.repo(a.name)}:#{_1}" }
      end
      orphans = Image.orphan_repos
      gone += orphans.flat_map { |n| Image.tags(n).map { "#{Image.repo(n)}:#{_1}" } }
      gone += Image.trial_tags
      trials = Dir.glob(File.join(ROOT, "build", "*")).reject { App.new(File.basename(_1)).exists? }
      dangling = Image.dangling_ids
      if o[:dry_run]
        puts gone.empty? ? "No flk image tags to remove" : "Would remove #{gone.size} image tag#{'s' unless gone.size == 1}:"
        gone.each { puts "  #{_1}" }
        puts "Would remove #{dangling.size} dangling image#{'s' unless dangling.size == 1} (no tag, nothing uses them)"
        trials.each { puts "Would remove #{_1} (flk build's log; no such app)" }
        return
      end
      gone.each { system(Image.engine, "rmi", _1, out: File::NULL, err: File::NULL) }
      puts "Removed #{gone.size} image tag#{'s' unless gone.size == 1}#{": #{gone.join(', ')}" if gone.any?}"
      trials.each { FileUtils.rm_rf(_1) }
      puts "Removed #{trials.size} flk build dir#{'s' unless trials.size == 1} of apps that don't exist" if trials.any?
      # untagging can leave images dangling: count again
      dangling = Image.dangling_ids
      Image.prune_dangling! if dangling.any?
      puts "Removed #{dangling.size} dangling image#{'s' unless dangling.size == 1}"
      next_step("flk images", "flk disk")
    end
  end
end

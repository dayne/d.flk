module Flk
  # flk context: what flk sees now, and the next steps
  class CLI
    # A next step: its text (next_steps keeps the plain strings), and for
    # next_steps_detail what it's about and its kind: problem, optional,
    # stopped (a machine stopped on purpose), setup (what a new app still
    # needs), info, ok.
    class Step < String
      attr_reader :kind, :app, :machine

      def initialize(text, kind, app: nil, machine: nil)
        super(text)
        @kind = kind
        @app = app
        @machine = machine
      end

      def detail(text = to_s) = { "text" => text, "app" => app, "machine" => machine, "kind" => kind }
    end

    private

    def step(text, kind, app: nil, machine: nil) = Step.new(text, kind, app: app, machine: machine)

    # Plain strings for next_steps, and next_steps_detail beside them.
    def steps_json(steps, prefix_app: false)
      plain = steps.map { prefix_app && _1.app ? "#{_1.app}: #{_1}" : String.new(_1) }
      detail = steps.zip(plain).map { |st, text| st.is_a?(Step) ? st.detail(text) : Step.new(st, "problem").detail(text) }
      [plain, detail]
    end

    def cmd_context(_args, o)
      reap_exited
      raise Error, "--peers goes with --all: flk context --all --peers" if o[:peers] && !o[:all]
      c = o[:all] ? host_context(no_host: o[:no_host]) : context(no_host: o[:no_host])
      peers_context(c, o) if o[:peers]
      return puts(JSON.pretty_generate(c)) if o[:json]
      puts(o[:all] ? host_context_text(c) : context_text(c))
      Array(c["peers"]).each do |p|
        puts "", "# Host #{p['name']}  (flk -H #{p['name']} ...)"
        puts p["context"] ? host_context_text(p["context"]).sub(/\A# flk host overview\n\n/, "") : "not asked: #{p['why']}"
      end
    end

    # --all --peers: every known peer's own `context --all` beside this
    # host's: c["peers"] = [{ name, reachable, why, context }], and "host"
    # on every app, here and there (the name -H takes on this host).
    def peers_context(c, o)
      c["apps"].each { _1["host"] = Peer.self_name }
      c["peers"] = ask_peers(["context", "--all", "--json", *("--no-host" if o[:no_host])], timeout: 60).map do |p|
        ctx = p.delete("data")
        Array(ctx && ctx["apps"]).each { _1["host"] = p["name"] }
        p.merge("context" => ctx)
      end
    end

    # Every app at once: what's running where, what's reachable, what's wrong.
    def host_context(no_host: false)
      host = no_host ? [] : doctor_checks
      steps = host.reject { _1["status"] == "pass" }.map { host_step(_1) }
      apps = App.all.map do |a|
        app_steps = []
        cfg = config_for(a.name)
        h = app_context(a, cfg, app_steps)
        steps.concat(app_steps.reject { _1.start_with?("all good") })
        h
      end
      plain, detail = steps_json(steps, prefix_app: true)
      { "schema" => JSON_SCHEMA,
        "flk" => { "version" => VERSION, "state_dir" => ROOT, "source" => File.dirname(SHARE), "kernel" => host_kernel },
        "mount_dirs" => mount_dirs,
        "host" => if no_host
                    { "lan_ip" => Net.host_lan_ip, "address" => Net.host_address, "booted_at" => host_booted_at }
                  else
                    { "ok" => host.none? { _1["status"] == "fail" }, "problems" => host.reject { _1["status"] == "pass" },
                      "lan_ip" => Net.host_lan_ip, "address" => Net.host_address, "booted_at" => host_booted_at, "boot_service" => host.any? { _1["id"] == "boot_service" && _1["status"] == "pass" },
                      "services" => services_status }
                  end,
        "apps" => apps, "next_steps" => plain, "next_steps_detail" => detail }
    end

    def host_step(p)
      step("#{p['status'] == 'fail' ? 'fix' : 'optional'}: #{p['label']} -> #{p['hint']}", p["status"] == "fail" ? "problem" : "optional")
    end

    def host_context_text(c)
      h = c["host"]
      health = if h.key?("ok")
                 "#{h['ok'] ? 'ready' : 'NOT ready'}, address #{h['address'] || h['lan_ip'] || '?'}, " \
                   "boot service #{h['boot_service'] ? 'installed' : 'missing'}"
               else
                 "not checked (--no-host), address #{h['address'] || h['lan_ip'] || '?'}"
               end
      out = ["# flk host overview", "",
             "flk #{c['flk']['version']}  state: #{c['flk']['state_dir']}  source: #{c['flk']['source']}",
             "host: #{health}", ""]
      return (out << "No apps. Start with: flk help first-app").join("\n") if c["apps"].empty?
      c["apps"].each do |a|
        ms = Array(a["machines"])
        rel = a["release"]
        out << "## #{a['name']}  (#{rel ? "v#{rel['version']}" : 'no release'}, #{ms.count { _1['state'] == 'started' }}/#{ms.size} started)"
        ms.each do |m|
          flag = m["state"] != "started" && m["desired_state"] == "started" ? "  <- should be running" : ""
          out << "  #{m['id']} [#{m['name']}] #{m['state']} #{m['ip']}#{m['internal_port'] ? ":#{m['internal_port']}" : ''}#{flag}"
        end
        Array(a["config_warnings"]).each { out << "  ⚠ #{File.basename(a['config_path'] || 'flk.toml')}: #{_1}" }
        Array(a.dig("ports", "active")).each { out << "  port #{Ports.label(_1)} -> #{_1['address'] || "LAN IP:#{_1['port']}"}" }
        Array(a.dig("ports", "blocked")).each { out << "  port #{_1['key']} blocked: #{_1['blocked']}" }
        vols = Array(a["volumes"])
        out << "  volumes: #{vols.map { "#{_1['name']} #{_1['size_gb']}GB#{' (external)' if _1['external']}" }.join(', ')}" if vols.any?
        out << ""
      end
      out << "## Needs attention"
      c["next_steps"].each { out << "- #{_1}" }
      out << "- nothing" if c["next_steps"].empty?
      out << "" << "Details for one app: flk context -a APP.  Commands by task: flk help cheatsheet"
      out.join("\n")
    end

    # Everything an agent (or a person) needs to pick the next command,
    # gathered without failing: problems become next_steps.
    def context(no_host: false)
      host = no_host ? [] : doctor_checks
      c = { "schema" => JSON_SCHEMA,
            "flk" => { "version" => VERSION, "state_dir" => ROOT, "source" => File.dirname(SHARE),
                       "reference" => "flk help --all", "kernel" => host_kernel },
            "host" => if no_host
                        { "lan_ip" => Net.host_lan_ip, "address" => Net.host_address, "booted_at" => host_booted_at }
                      else
                        { "ok" => host.none? { _1["status"] == "fail" }, "problems" => host.reject { _1["status"] == "pass" }, "booted_at" => host_booted_at }
                      end,
            "cwd" => Dir.pwd, "config" => nil, "app" => nil, "other_apps" => [], "next_steps" => [] }
      steps = c["next_steps"]
      Array(c["host"]["problems"]).each { steps << host_step(_1) }

      cfg = begin
        AppConfig.find
      rescue Error => e
        c["config"] = { "error" => e.message }
        steps << step("fix the config file: #{e.message}", "problem")
        nil
      end
      if cfg
        c["config"] = { "file" => cfg.path, "app" => (cfg.app rescue nil) }
        begin
          mc = cfg.machine_config
          c["config"]["machine_config"] = mc
        rescue Error => e
          c["config"]["error"] = e.message
          steps << step("fix #{File.basename(cfg.path)}: #{e.message}", "problem")
        end
      end

      name = @app_name || c.dig("config", "app")
      if name
        c["app"] = app_context(App.new(name), cfg&.app == name ? cfg : config_for(name), steps)
      elsif !c["config"]
        steps << step("no flk.toml or fly.toml in #{Dir.pwd}: cd to an app directory, pass -a APP, or create one with: flk launch", "info")
      end
      c["other_apps"] = apps_summary.reject { _1["name"] == name }
      c["next_steps"], c["next_steps_detail"] = steps_json(steps)
      c
    end

    def app_context(a, cfg, steps)
      st = ->(text, kind, machine: nil) { steps << step(text, kind, app: a.name, machine: machine) }
      h = { "name" => a.name, "registered" => a.exists?, "config_warnings" => warning_strings(cfg) }
      unless a.exists?
        cfg ? st["register the app: flk launch --no-deploy (then flk deploy)", "setup"] : st["app '#{a.name}' doesn't exist; see: flk apps list", "problem"]
        return h
      end
      h["config_warnings"].each { st["optional: #{File.basename(cfg.path)}: #{_1}", "optional"] }
      ms = a.machines
      rel = a.current_release
      h.merge!("home" => a.dir, "config_path" => a.meta["config_path"],
               "release" => rel, "releases" => a.meta["releases"].size, "scale" => a.meta["scale"],
               "machines" => ms.map { machine_json(_1) }, "volumes" => with_no_backup(a, a.volumes),
               "secrets" => a.secrets.keys)
      ports = ports_json
      h["ports"] = %w[active waiting blocked].to_h { |k| [k, ports[k].select { _1["app"] == a.name }] }

      # volumes [[mounts]] will need: one unattached per machine per source
      want = [ms.size, a.meta["scale"] || 1].max
      Array(cfg&.mounts).each do |mt|
        have = a.volumes.count { _1["name"] == mt["source"] }
        next if have >= want
        n = want - have
        st["[[mounts]] source '#{mt['source']}' needs #{n} more volume#{'s' if n > 1}: " \
           "flk volumes create #{mt['source']} --size 1#{" (run #{n} times)" if n > 1}", "setup"]
      end
      unless a.meta["config_path"]
        st["flk doesn't know where #{a.name}'s flk.toml is: run flk launch --no-deploy (or flk deploy) once in its directory", "setup"]
      end
      if rel.nil?
        st[cfg ? "deploy the first release: flk deploy" : "no release yet; run flk deploy from the app directory", "setup"]
      elsif ms.empty?
        st["no machines; flk deploy (or flk scale count 1)", "setup"]
      end
      ms.select(&:running?).each do |m|
        lp = restart_loop(m) or next
        st["machine #{m.id} [#{m.name}] keeps falling over: its restart policy brought it back #{lp['restarts']} times within " \
           "#{window_words(lp['window_secs'])} (and goes on doing so): flk logs -i #{m.id} --no-tail; flk events", "problem", machine: m.id]
      end
      ms.reject(&:running?).each do |m|
        if m.suspended?
          why = Snapshot.unfit(m)
          if why
            st["machine #{m.id} [#{m.name}] is suspended and its snapshot can't be used (#{why}); " \
               "boot it from its disks: flk machine start #{m.id} --cold", "problem", machine: m.id]
          elsif m.desired_state == "started"
            st["machine #{m.id} [#{m.name}] is suspended (stop-all) and should be running; bring it back: flk resume", "problem", machine: m.id]
          else
            st["machine #{m.id} [#{m.name}] is suspended; go on from its snapshot: flk machine start #{m.id}", "stopped", machine: m.id]
          end
        elsif m.h.dig("restarts", "gave_up_at")
          st["machine #{m.id} [#{m.name}] kept failing; its restart policy gave up after " \
             "#{m.h.dig('restarts', 'count')} restarts: flk logs -i #{m.id} --no-tail, fix, then flk machine start #{m.id}", "problem", machine: m.id]
        elsif m.desired_state == "started"
          st["machine #{m.id} [#{m.name}] should be running but isn't (it exited, or the host restarted); " \
             "see why: flk logs -i #{m.id} --no-tail; bring it back: flk resume", "problem", machine: m.id]
        else
          # older lazyflk matched this wording (" is stopped;"); newer reads kind "stopped"
          st["machine #{m.id} [#{m.name}] is stopped; start it: flk machine start #{m.id}", "stopped", machine: m.id]
        end
      end
      ms.select(&:running?).each do |m|
        acts = Checks.acts(m)
        Checks.results(m).each do |name, r|
          next if r["ok"] || Array(m.config["checks"]).none? { _1["name"] == name }
          gave_up = acts.dig(name, "gave_up") == true
          st["machine #{m.id} [#{m.name}]: check #{name} has been failing for #{Util.ago(r['since']).delete_suffix(' ago')}" \
             "#{" (#{r['detail']})" if r['detail']}" \
             "#{"; flk restarted the machine #{acts.dig(name, 'restarts')} times and stopped restarting it (it is left running)" if gave_up}; see flk logs -i #{m.id} --no-tail, then check again: flk check", "problem", machine: m.id]
        end
      end
      h["ports"]["blocked"].each { st["host port #{_1['key']} not forwarded: #{_1['blocked']}", "problem"] }
      h["ports"]["waiting"].each { st["host port #{_1['key']} is held by another machine; this one gets it when that stops", "info"] }
      if rel && rel["version"]
        # newer than current = a failed release that deploy --no-rollback left running
        failed, other = ms.partition { stranded_on_failed?(a, _1, rel) }
        failed.each do |m|
          st["machine #{m.id} [#{m.name}] is on v#{m.release}, which failed its health checks (left by --no-rollback): " \
             "see flk logs -i #{m.id} --no-tail; then flk releases rollback v#{rel['version']}, or fix and flk deploy", "problem", machine: m.id]
        end
        st["some machines run an older release; flk deploy rolls them", "optional"] if cfg && other.any? { _1.release != rel["version"] }
      end
      up = ms.select(&:running?)
      if up.any? && steps.none? { !_1.start_with?("optional:") }
        port = up.first.config["internal_port"]
        st["all good#{port ? "; try: curl http://#{up.first.ip}:#{port}/" : ''} (logs: flk logs)", "ok"]
      end
      h
    end

    def context_text(c)
      out = ["# flk context", "",
             "flk #{c['flk']['version']}  state: #{c['flk']['state_dir']}  full reference: flk help --all", "",
             "## Host", c["host"].key?("ok") ? (c["host"]["ok"] ? "ready" : "NOT ready") : "not checked (--no-host)"]
      Array(c["host"]["problems"]).each { out << "- #{_1['status']}: #{_1['label']} -> #{_1['hint']}" }
      out << "" << "## App" << "cwd: #{c['cwd']}"
      if (cf = c["config"])
        out << "config: #{cf['file'] || '(unreadable)'}#{" -- ERROR: #{cf['error']}" if cf['error']}"
      else
        out << "config: none in this directory"
      end
      if (a = c["app"])
        out << "app: #{a['name']}#{' (not registered)' unless a['registered']}"
        Array(a["config_warnings"]).each { out << "⚠ #{File.basename(a['config_path'] || 'flk.toml')}: #{_1}" }
        if a["registered"]
          rel = a["release"]
          out << "release: #{rel ? "v#{rel['version']} (#{rel['tag']}), #{a['releases']} total" : 'none'}"
          out << "machines: #{a['machines'].empty? ? 'none' : ''}"
          a["machines"].each do |m|
            out << "- #{m['id']} [#{m['name']}] #{m['state']} v#{m['release']} #{m['ip']}" \
                   "#{m['internal_port'] ? ":#{m['internal_port']}" : ''}"
          end
          out << "volumes: #{a['volumes'].map { "#{_1['name']}=#{_1['id']}(#{_1['attached_machine'] || 'free'})" }.join(', ').then { _1.empty? ? 'none' : _1 }}"
          out << "secrets: #{a['secrets'].empty? ? 'none' : a['secrets'].join(', ')}"
          ports = a["ports"]
          rows = ports["active"].map { "#{Ports.label(_1)} -> #{_1['ip']}:#{_1['internal_port']} (active; connect to #{_1['address'] || "host LAN IP:#{_1['port']}"}, not 127.0.0.1)" } +
                 ports["waiting"].map { "#{_1['key']} (waiting: held by another machine)" } +
                 ports["blocked"].map { "#{_1['key']} (blocked: #{_1['blocked']})" }
          out << "host ports: #{rows.empty? ? 'none' : rows.join('; ')}"
        end
      else
        out << "app: none (pass -a APP or cd to a directory with flk.toml)"
      end
      unless c["other_apps"].empty?
        out << "" << "## Other apps"
        c["other_apps"].each { out << "- #{_1['name']}: #{_1['started']}/#{_1['machines']} machines started" }
      end
      out << "" << "## Next steps"
      c["next_steps"].each { out << "- #{_1}" }
      out << "- nothing obvious; see: flk help" if c["next_steps"].empty?
      out.join("\n")
    end
  end
end

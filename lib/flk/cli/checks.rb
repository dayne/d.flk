module Flk
  # flk check: run health checks on running machines, now (lib/flk/checks.rb
  # keeps the results; the check kinds themselves are in cli/deploy.rb)
  class CLI
    private

    # --host: the host's own checks (doctor's), and only those. The
    # scheduled run (--all --due) does both: the machines' due checks and,
    # every HostChecks::EVERY seconds, the host's.
    def cmd_check(_args, o)
      raise Error, "--all and -a don't go together" if o[:all] && @app_name
      raise Error, "-i names one app's machine: leave out --all" if o[:all] && o[:instance]
      raise Error, "--host checks the host, not machines: leave out -a, -i and --all" if o[:host] && (@app_name || o[:instance] || o[:all])
      return check_test_notify(o) if o[:test_notify]
      started = Time.now
      ms = if o[:host] then []
           elsif o[:all] then App.all.reject { timer_leaves_alone?(_1, o) }.flat_map(&:machines)
           else o[:instance] ? [app.machine!(o[:instance])] : app.machines
           end
      rows = ms.flat_map do |m|
        check_machine(m, due: o[:due])
      rescue SystemCallError, JSON::ParserError
        [] # destroyed while we looked: nothing to say about it
      end
      host = o[:host] || (o[:all] && o[:due]) ? check_host(due: o[:due]) : []
      Checks.mark_run(started, rows) if o[:all] && o[:due]
      # a scheduled run prints the host checks that have something to say
      host = host.select { _1["status"] != "pass" || _1["changed"] } unless o[:host]
      if o[:json]
        puts JSON.pretty_generate(rows + host)
      elsif rows.empty? && host.empty?
        puts check_nothing_to_do(o)
      else
        show_app = o[:all]
        unless rows.empty?
          Util.table([("APP" if show_app), "MACHINE", "CHECK", "WHAT", "RESULT"].compact, rows.map do |r|
            [(r["app"] if show_app), r["machine"], r["name"], r["what"], check_result_text(r)].compact
          end)
        end
        unless host.empty?
          puts unless rows.empty?
          Util.table(["HOST CHECK", "RESULT"], host.map { [_1["name"], host_result_text(_1)] })
        end
      end
      exit Commands::CLI_CHECK_FAILED if (rows + host).any? { _1["ok"] == false }
    end

    # flk's own tests run their apps in this state dir and call `flk check
    # --due` themselves: the timer's run (systemd sets INVOCATION_ID)
    # passes by an app whose directory holds the file `no-timer`, or it
    # would count failures and restart a test's machine under it.
    def timer_leaves_alone?(a, o)
      o[:due] && !ENV["INVOCATION_ID"].to_s.empty? && File.exist?(File.join(a.dir, "no-timer"))
    end

    # The host's checks as rows shaped like a machine's: name is the
    # check's id, what its label, detail the fix; ok is false only for a
    # failure (a warning is something optional that's off, as in flk
    # doctor), status says which. Stores them and sends host.problem /
    # host.recovered when one changed. due: nothing unless their time
    # has come.
    HOST_CONFIRM = Float(ENV.fetch("FLK_HOST_CONFIRM", "3")) # seconds; tests shorten it

    def check_host(due: false)
      # Only the host's own settings give the host's own results: a process
      # that swapped them (FLK_HOST_CONFIG, as the tests do) would store
      # and report what isn't so.
      unless Host::PATH == Host::HOST_FILE
        return [] if due
        raise Error, "flk check --host keeps this host's results, and FLK_HOST_CONFIG points at other settings (#{Host::PATH}); to look only: flk doctor"
      end
      return [] if due && !HostChecks.due?
      found = doctor_checks
      if HostChecks.new_problem?(found)
        # a problem that wasn't there last time: look once more, as a
        # machine's failed check is tried twice
        sleep HOST_CONFIRM
        @services_status = nil
        found = HostChecks.better(found, doctor_checks)
      end
      HostChecks.record(found).map do |r|
        if r["changed"]
          Events.emit(r["changed"] == "recovered" ? "host.recovered" : "host.problem",
                      detail: "#{r['id']}: #{"#{r['status']}: " unless r['status'] == 'pass'}#{r['label']}#{" -> #{r['hint']}" if r['hint']}")
        end
        { "app" => nil, "machine" => nil, "name" => r["id"], "type" => "host", "what" => r["label"],
          "interval" => HostChecks::EVERY, "ok" => r["status"] != "fail", "status" => r["status"],
          "at" => Time.now.utc.iso8601, "since" => r["since"], "detail" => r["hint"], "changed" => r["changed"] }.compact
          .merge("app" => nil, "machine" => nil)
      end
    end

    def host_result_text(r)
      for_how_long = Util.ago(r["since"]).delete_suffix(" ago")
      case r["status"]
      when "pass" then "#{Util.green('✔')} #{r['what']}#{' (again)' if r['changed'] == 'recovered'}"
      else
        "#{r['status'] == 'fail' ? Util.red('✘') : Util.yellow('!')} #{r['what']}" \
        "#{" (for #{for_how_long})" unless r['changed']}#{"  -> #{r['detail']}" if r['detail']}"
      end
    end

    def check_nothing_to_do(o)
      return "No checks were due" if o[:due]
      return "No machine has [checks]" if o[:all]
      app.machines.empty? ? "No machines. Run: flk deploy" : "#{app.name} has no [checks] (flk help config)"
    end

    # One line per check: what it found, and since when.
    def check_result_text(r)
      return "#{check_result_text(r.except('action'))} · #{r['action'] == 'gave_up' ? 'restarts used up: left running' : r['action']}" if r["action"]
      return "– #{r['skipped']}" if r["skipped"]
      for_how_long = Util.ago(r["since"]).delete_suffix(" ago")
      if r["ok"]
        return "#{Util.green('✔')} found since this boot" if r["type"] == "log"
        "#{Util.green('✔')} ok#{r['changed'] == 'recovered' ? ' again' : " for #{for_how_long}"}"
      else
        "#{Util.red('✘')} failing#{" for #{for_how_long}" unless r['changed'] == 'failed'}#{": #{r['detail']}" if r['detail']}"
      end
    end

    # --test-notify: the host's notify command, run now with a sample
    # event, so it can be tried without waiting for something to fail.
    def check_test_notify(o)
      raise Error, "--test-notify runs the notify command and nothing else: leave out the other options" if o.except(:test_notify).any? || @app_name
      cmd = Host.settings["notify"] or
        raise Error.new("no notify command is set on this host", next_steps: ["flk config set notify=/path/to/command   (flk help host)"])
      ev = { "at" => Time.now.utc.iso8601(3), "app" => nil, "machine" => nil, "type" => "notify.test",
             "detail" => "a test from flk check --test-notify: nothing is wrong" }
      puts "==> Running: #{cmd}"
      code, out = Events.notify(ev, wait: true)
      puts out unless out.empty?
      raise Error, "the notify command exited #{code}#{' (no answer in 60s)' if code == 124}" unless code.zero?
      puts "The notify command exited 0. It is run for: #{(Host.settings['notify_events'] || Events::NOTIFY_DEFAULT).join(', ')}"
    end

    # on_failure = "restart" (a scheduled run only): what to do about a
    # check that was just recorded as failing. :restart once it has failed
    # `failures` runs in a row; after MAX_RESTARTS of those, :gave_up, said
    # once. A passing check forgets all of it.
    def check_act(m, c, result, acts)
      return acts.delete(c["name"]) && nil if result["ok"]
      a = acts[c["name"]] ||= { "restarts" => 0 }
      return nil if a["gave_up"] || result["failed_runs"].to_i < c["failures"]
      return :restart if a["restarts"] < Checks::MAX_RESTARTS
      a["gave_up"] = true
      Events.machine("check.gave_up", m, "#{c['name']} (#{check_what(c)}) still fails after #{a['restarts']} restarts: " \
                                         "flk leaves the machine running and restarts it no more until the check passes",
                     fields: { "check" => c["name"], "restarts" => a["restarts"] })
      :gave_up
    end

    # The restart itself, once for the machine however many checks ask.
    # Not while another flk command holds the lock (a deploy, a backup):
    # the next run asks again. What it prints goes to stderr, so --json
    # stays JSON. Returns a word for the rows: restarted, or why not.
    def check_restart(m, cs, acts)
      out = $stdout
      done = Util.with_lock(wait: false) do
        now = m.app.machines.find { _1.id == m.id }
        next "the machine was stopped or restarted meanwhile" unless now&.running? && now.h["started_at"] == m.h["started_at"]
        cs.each do |c|
          a = acts[c["name"]]
          a["restarts"] += 1
          Events.machine("check.restart", m, "#{c['name']} (#{check_what(c)}) failed #{c['failures'] == 1 ? 'a run' : "#{c['failures']} runs in a row"}: restarting the machine " \
                                             "(restart #{a['restarts']} of #{Checks::MAX_RESTARTS})",
                         fields: { "check" => c["name"], "failed_runs" => c["failures"], "restart" => a["restarts"], "of" => Checks::MAX_RESTARTS })
        end
        Checks.save_acts(m, acts)
        $stdout = $stderr
        Events.because("check") do
          VM.stop(now)
          boot(now, "Machine #{now.id} [#{now.name}] restarted (check #{cs.map { _1['name'] }.join(', ')} kept failing)")
        end
        "restarted"
      end
      done == :busy ? "not restarted now: another flk command is at work" : done
    rescue Error, SystemCallError => e
      warn "flk: restarting #{m.id} for its failing check: #{e.message}"
      "restart failed: #{e.message}"
    ensure
      $stdout = out
    end

    # Runs a machine's checks once (due: only those whose interval has come)
    # and stores what they found. A row per check looked at: its result, or
    # "skipped" and why. Events go out only when a result changes.
    def check_machine(m, due: false)
      cs = Array(m.config["checks"])
      row = lambda do |c, h|
        { "app" => m.app.name, "machine" => m.id, "name" => c["name"], "type" => c["type"],
          "what" => check_what(c), "interval" => c["interval"] }.merge(h)
      end
      unless m.running?
        return due ? [] : cs.map { row[_1, { "ok" => nil, "skipped" => "the machine is #{m.suspended? ? 'suspended' : 'stopped'}" }] }
      end
      boot = m.h["started_at"]
      booted = (Time.parse(boot.to_s) rescue Time.at(0))
      acts = Checks.acts(m)
      was = Marshal.load(Marshal.dump(acts))
      restart = []
      rows = cs.filter_map do |c|
        prev = Checks.results(m)[c["name"]]
        next if due && !Checks.due?(c, prev, booted)
        next row[c, prev.merge("changed" => nil)] if c["type"] == "log" && prev && prev["ok"] # a fact of this boot

        ok = check_once(m, c)
        detail = @check_detail
        unless ok
          # Not a failure to report: still booting, or flk itself is busy with it.
          skip = if prev.nil? && Checks.in_grace?(c, booted)
                   "starting: not passing yet, #{(Time.now - booted).round}s into its #{c['grace_period']}s grace period"
                 elsif (busy = check_machine_busy(m, boot))
                   "not checked: #{busy}"
                 end
          next row[c, { "ok" => nil, "skipped" => skip }] if skip
        end
        change = Checks.record(m, c, ok, detail)
        check_event(m, c, change, prev, detail)
        now = Checks.results(m)[c["name"]].to_h
        act = (check_act(m, c, now, acts) if c["on_failure"] && due)
        restart << c if act == :restart
        row[c, now.merge("changed" => change&.to_s).merge(act ? { "action" => act.to_s } : {})]
      end
      Checks.save_acts(m, acts) if acts != was
      unless restart.empty?
        did = check_restart(m, restart, acts)
        rows.each { _1["action"] = did if _1["action"] == "restart" }
      end
      rows
    end

    # One try; a failure is tried once more after 2s, so one slow answer
    # isn't a failed check. The log check reads the whole boot, however far
    # back its line is (flk logs --boot), not the deploy's last 256KB.
    def check_once(m, c)
      if c["type"] == "log"
        @check_detail = nil
        return true if boot_log_match?(m, Regexp.new(c["match"]))
        @check_detail = "no console line since boot matches /#{c['match']}/"
        return false
      end
      2.times do |i|
        sleep 2 if i == 1
        @check_detail = nil
        return true if check_passes?(m, c)
      end
      @check_detail ||= "no answer on #{c['type']} :#{c['port']}#{c['path']}" if c["port"]
      false
    end

    # Does this boot's console log match re? Read 1MB at a time, so a big
    # [flk] log_max_mb costs time and not memory. Only whole lines are
    # tried until the end (`$` is a line's end, not where a read stopped),
    # and each piece starts with the last lines of the one before, so a
    # match across two reads is found.
    LOG_PIECE = 1_048_576
    LOG_OVERLAP = 65_536

    def boot_log_match?(m, re)
      held = "".b
      boot_parts(m.path("console.log")).each do |file, from|
        File.open(file, "rb") do |f|
          f.seek(from)
          while (piece = f.read(LOG_PIECE))
            held << piece
            done = held.rindex("\n") or next
            return true if console_text(held[0..done]).match?(re)
            keep = done > LOG_OVERLAP ? held.index("\n", done - LOG_OVERLAP) + 1 : 0
            held = held[keep..]
          end
        end
      end
      console_text(held).match?(re)
    rescue SystemCallError
      false
    end

    # Why a failed try says nothing about the app: nil when it does.
    def check_machine_busy(m, boot)
      now = m.app.machines.find { _1.id == m.id }
      return "the machine was stopped or restarted meanwhile" unless now&.running? && now.h["started_at"] == boot
      return "flk is stopping the machine" if now.stopping?
      state = (VM.api(m.path("fc.sock"), "GET", "/")&.dig("state") rescue nil)
      "the machine is paused (a backup)" if state == "Paused"
    end

    def check_event(m, c, change, prev, detail)
      what = "#{c['name']} (#{check_what(c)})"
      case change
      when :failed then Events.machine("check.failed", m, "#{what}#{": #{detail}" if detail}")
      when :recovered
        Events.machine("check.recovered", m, "#{what} after #{Util.ago(prev['since']).delete_suffix(' ago')}")
      when :passed then Events.machine("check.passed", m, what)
      end
    end
  end
end

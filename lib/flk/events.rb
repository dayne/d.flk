module Flk
  # A history of what happened to apps and machines: one JSON object per
  # line in STATE/events.jsonl, appended by every flk process (lifecycle
  # commands, deploys, backups, the tmux exit hook), rotated to
  # events.jsonl.1 past MAX_BYTES. `flk events` reads and follows it.
  # Writing an event never fails the command that emits it.
  module Events
    MAX_BYTES = 4 * 1024 * 1024

    # The fixed set of types (documented in the guide); detail is free text.
    TYPES = {
      "machine.created" => "a new machine booted (deploy, scale)",
      "machine.started" => "a stopped machine booted (machine start, resume, after a backup)",
      "machine.updated" => "a machine booted on a new release or config (deploy, rollback)",
      "machine.restarted" => "the restart policy brought back a machine that exited",
      "machine.stopped" => "flk stopped a machine (reason: stop, deploy, backup, rollback, stop-all, host, restart...)",
      "machine.exited" => "a machine stopped on its own (detail: the app's exit status)",
      "machine.gave_up" => "the restart policy stopped restarting a machine",
      "machine.restart_loop" => "the restart policy brought a machine back 3 times within an hour (it goes on restarting it)",
      "machine.rolled_back" => "a machine that failed its health checks went back to its previous release",
      "machine.paused" => "a machine was frozen (pause-mode backup)",
      "machine.resumed" => "a frozen machine runs again (reason backup), or a suspended one went on from its snapshot (from: snapshot)",
      "machine.suspended" => "a machine's memory was written to disk and its process ended (machine suspend, stop-all); a start resumes it",
      "machine.resume_failed" => "a suspended machine's snapshot can't be used, and it was left suspended (detail: why)",
      "machine.destroyed" => "a machine was deleted",
      "check.passed" => "a health check passed: during a deploy, or the first time since a boot (flk check)",
      "check.failed" => "a health check failed: during a deploy, or one that passed before (flk check)",
      "check.recovered" => "a health check that was failing passes again (flk check)",
      "check.restart" => "a check with on_failure = \"restart\" failed enough runs in a row: flk restarts the machine " \
                         "(check, failed_runs, restart, of; flk-check.timer)",
      "check.gave_up" => "a check still fails after the restarts on_failure allows: the machine is left running (check, restarts)",
      "host.problem" => "a host check (what flk doctor checks) began to warn or fail (flk check --host, flk-check.timer); app is null",
      "host.recovered" => "a host check that warned or failed passes again; app is null",
      "host.started" => "a unit of flk ran flk resume (boot: true at a boot of the host, false at a restart of flk's units; booted_at, machines); app is null",
      "host.stopping" => "a unit of flk ran flk stop-all (shutdown: true when the host is shutting down, false when only flk's units stop; machines); app is null",
      "deploy.started" => "a deploy or rollback began rolling a release",
      "deploy.succeeded" => "every machine is on the new release",
      "deploy.failed" => "a deploy or rollback stopped (detail: why)",
      "backup.succeeded" => "a volume backup was made (detail: file, check)",
      "backup.failed" => "a volume backup failed",
      "backup.skipped" => "backup --if-changed found nothing new and made no backup (detail: since which one, and why)",
      "backup.copied" => "a backup was copied to backup_copy_to",
      "backup.copy_failed" => "copying a backup elsewhere failed",
      "volume.restore_leftovers_deleted" => "the images earlier restores kept aside were deleted (restore --discard-previous)",
      "volume.restored" => "a volume's data was replaced from a backup",
      "volume.seeded" => "an empty volume was filled from the image ([[mounts]] seed)",
      "port.forwarded" => "a host port now forwards to a machine",
      "port.dropped" => "a host port no longer forwards to that machine"
    }.freeze

    module_function

    # Not an event: the line `flk events --follow --json` prints once,
    # after the history it starts with and before the first new event.
    # Never stored, and no event has this type.
    LIVE = "follow.live"

    def path = File.join(ROOT, "events.jsonl")

    # log: a file with the whole story (a failed build's output).
    # kernel: the guest kernel a machine booted (boot events).
    # fields: the facts of the sentence in detail as keys of their own, for
    # tools (a backup's volume, file, secs; why a machine stopped). detail
    # is for people and may be reworded; the keys are the CLI's contract.
    def emit(type, app: nil, machine: nil, release: nil, detail: nil, log: nil, kernel: nil, fields: nil)
      raise ArgumentError, "unknown event type #{type}" unless TYPES.key?(type)
      ev = { "at" => Time.now.utc.iso8601(3), "app" => app, "machine" => machine, "type" => type }
      ev["release"] = release if release
      ev["detail"] = one_line(detail) if detail
      ev["log"] = log if log
      ev["kernel"] = kernel if kernel
      fields&.each { |k, v| ev[k.to_s] = v unless v.nil? || ev.key?(k.to_s) }
      FileUtils.mkdir_p(ROOT)
      rotate if (File.size?(path) || 0) > MAX_BYTES
      # one write of one short line with O_APPEND: whole lines, even from
      # several flk processes at once
      File.open(path, File::WRONLY | File::APPEND | File::CREAT, 0o644) { _1.write("#{JSON.generate(ev)}\n") }
      Hosts.changed! if type.start_with?("machine.")
      (notify(ev) rescue nil)
      ev
    rescue ArgumentError
      raise
    rescue StandardError
      nil
    end

    # ---------- the host's notify command (host.toml: notify, notify_events) ----------

    # What it is told when notify_events isn't set: something began to go
    # wrong, or is right again.
    NOTIFY_DEFAULT = %w[check.failed check.recovered check.restart check.gave_up host.problem host.recovered machine.gave_up machine.restart_loop].freeze
    NOTIFY_TIMEOUT = 60

    # An entry of notify_events: a type, a group ("check.*") or "*".
    def pattern?(s)
      s.is_a?(String) && (s == "*" || TYPES.key?(s) || (s.end_with?(".*") && TYPES.keys.any? { _1.start_with?(s.chomp("*")) }))
    end

    def notify?(type, list) = list.any? { _1 == "*" || _1 == type || (_1.end_with?(".*") && type.start_with?(_1.chomp("*"))) }

    def notify_log = File.join(ROOT, "notify.log")

    # Runs the host's notify command for ev, when it asks for that type:
    # the event as JSON on stdin (with "host"), FLK_EVENT, FLK_APP,
    # FLK_MACHINE, FLK_DETAIL and FLK_HOST set. It runs on its own, 60s at
    # most, and never holds up or fails the flk command that sent the
    # event; what it prints, and a line when it fails, go to notify.log.
    # wait: run it now whatever the type and return [exit status, output]
    # (flk check --test-notify).
    def notify(ev, wait: false)
      set = Host.settings
      cmd = set["notify"] or return nil
      return nil unless wait || notify?(ev["type"], set["notify_events"] || NOTIFY_DEFAULT)
      host = Peer.self_name
      env = { "FLK_EVENT" => ev["type"], "FLK_APP" => ev["app"].to_s, "FLK_MACHINE" => ev["machine"].to_s,
              "FLK_DETAIL" => ev["detail"].to_s, "FLK_HOST" => host }
      run = Util.which("timeout") ? "timeout #{NOTIFY_TIMEOUT} sh -c \"$1\"" : "sh -c \"$1\""
      body = JSON.generate(ev.merge("host" => host))
      if wait
        out, st = Open3.capture2e(env, "sh", "-c", run, "flk-notify", cmd, stdin_data: body, chdir: Dir.home)
        return [st.exitstatus || 1, out]
      end
      File.truncate(notify_log, 0) if (File.size?(notify_log) || 0) > 1024 * 1024
      r, w = IO.pipe
      pid = spawn(env, "sh", "-c", "#{run}; c=$?; [ $c -eq 0 ] || echo \"$(date -u +%FT%TZ) notify for $FLK_EVENT#{' ' unless ev['app'].nil?}$FLK_APP: exit $c\" >&2",
                  "flk-notify", cmd, in: r, out: [notify_log, "a"], err: [notify_log, "a"], chdir: Dir.home, pgroup: true)
      r.close
      w.write(body)
      w.close
      Process.detach(pid)
    ensure
      [r, w].each { _1.close unless _1.nil? || _1.closed? }
    end

    # Details are one line, whatever a cause brought (rsync, podman): its
    # lines joined with " · ".
    def one_line(s) = s.to_s.lines.map(&:strip).reject(&:empty?).join(" · ")

    # Why machines are being stopped and started right now, for the
    # "reason" of their events: the command doing it says so once
    # (Events.because("deploy") { ... }); the innermost one counts.
    REASONS = {
      "stop" => "flk machine stop: someone asked", "start" => "flk machine start",
      "restart" => "flk machine restart", "deploy" => "a deploy's roll",
      "rollback" => "going back to a release (by hand, or after failed health checks)",
      "backup" => "a stop- or pause-mode backup", "stop-all" => "flk stop-all by hand", "resume" => "flk resume",
      "host" => "flk's services on the host: shutdown, boot, or a restart of the units",
      "policy" => "the restart policy", "secrets" => "flk secrets set", "extend" => "flk machine extend --restart",
      "destroy" => "the machine is being deleted", "suspend" => "flk machine suspend",
      "check" => "a check with on_failure = \"restart\" kept failing"
    }.freeze
    WITH_REASON = { "machine.stopped" => "stop", "machine.started" => "start", "machine.updated" => "deploy",
                    "machine.rolled_back" => "rollback", "machine.restarted" => "policy",
                    "machine.paused" => "backup", "machine.resumed" => "backup", "machine.suspended" => "suspend" }.freeze

    #
    # Kept per thread: stop-all stops its machines in one thread each,
    # and the first one done must not take the reason from the rest.
    def because(reason)
      was = Thread.current[:flk_reason]
      Thread.current[:flk_reason] = reason
      yield
    ensure
      Thread.current[:flk_reason] = was
    end

    def machine(type, m, detail = nil, kernel: nil, fields: nil, reason: nil)
      fields = { "reason" => Thread.current[:flk_reason] || reason || WITH_REASON[type] }.merge(fields || {}) if WITH_REASON.key?(type)
      emit(type, app: m.app.name, machine: m.id, release: m.release, detail: detail, kernel: kernel, fields: fields)
    end

    def rotate
      File.open("#{path}.lock", File::RDWR | File::CREAT, 0o644) do |l|
        l.flock(File::LOCK_EX)
        File.rename(path, "#{path}.1") if (File.size?(path) || 0) > MAX_BYTES
      end
    end

    def parse(line)
      JSON.parse(line)
    rescue JSON::ParserError
      nil
    end

    # Events from the rotated and the current file, oldest first.
    def read(app: nil, since: nil)
      ["#{path}.1", path].flat_map { File.exist?(_1) ? File.readlines(_1) : [] }
                         .filter_map { parse(_1) }
                         .select { match?(_1, app, since) }
    end

    def match?(ev, app, since) = (app.nil? || ev["app"] == app) && (since.nil? || ev["at"].to_s >= since)

    # Yields the last `backlog` matching events (all since `since`, when
    # given), then new ones as they're appended, across rotations, until
    # interrupted. History and the live part come from one open file, so
    # nothing falls in between. `live` is called once between the two:
    # what was yielded before it is history, what comes after is new.
    def follow(app: nil, since: nil, backlog: 20, live: nil)
      f = File.exist?(path) ? File.open(path) : nil
      ino = f&.stat&.ino
      old = File.exist?("#{path}.1") ? File.readlines("#{path}.1") : []
      hist = (old + f&.read.to_s.lines).filter_map { parse(_1) }.select { match?(_1, app, since) }
      (since ? hist : hist.last(backlog)).each { yield _1 }
      live&.call
      pending = +""
      emit_lines = lambda do |chunk|
        pending << chunk
        *full, pending = pending.split("\n", -1)
        pending ||= +""
        full.each { |l| (ev = parse(l)) && match?(ev, app, since) && yield(ev) }
      end
      loop do
        emit_lines.call(f.read.to_s) if f
        now = (File.stat(path).ino rescue nil)
        if now && now != ino # rotated (or created): finish the old file, start the new one
          emit_lines.call(f.read.to_s) if f
          f&.close
          f = File.open(path)
          ino = now
          next
        end
        sleep 0.5
      end
    ensure
      f&.close
    end
  end
end

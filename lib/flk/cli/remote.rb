module Flk
  # Running a command on the host an app lives on (Peer,
  # docs/remote-design.md).
  #
  # Which host: -H NAME, else FLK_HOST, else [flk] host in the app's
  # flk.toml, else the host this one last deployed -a APP to. "local" (-H
  # or FLK_HOST) means here, whatever flk.toml says.
  #
  # -H and FLK_HOST send any command. The host found through flk.toml only
  # sends commands about the app. What is about a host keeps acting on
  # this one (host_level?): the HOST_LEVEL commands, host settings (config
  # set/unset, --host) and anything over every app (--all).
  class CLI
    private

    NEVER_REMOTE = %w[help completion peers].freeze
    # Not sent on flk.toml's word alone: they are about a host, not an app.
    HOST_LEVEL = %w[setup doctor version resume stop-all disk images apps ports].freeze
    # Can't work from another host: root, a listener or a mount on this one.
    REMOTE_REFUSED = {
      "setup" => "it installs flk's files on the host it runs on: run it there",
      "proxy" => "it would listen on the other host: reach the machine's port there, or use ssh -L",
      "ssh" => "its mounts and sockets are made on the host that runs the machine: run it there"
    }.freeze
    SYNCED = %w[launch deploy build].freeze    # send the app's directory first
    WANTS_STDIN = %w[secrets exec console].freeze # (`files cp` sends a local side itself: files_cp_across)

    # Sends the command to the app's host and returns true, or returns nil:
    # the command is for this host. Exits with the peer's status otherwise.
    def run_on_peer(argv)
      name = argv.first == "--version" ? "version" : argv.find { !_1.start_with?("-") }
      return nil if name.nil? || NEVER_REMOTE.include?(name)
      own = own_words(name, argv)
      host, explicit = target_host(name, own)
      return nil unless host
      return nil if own.intersect?(%w[-h --help]) # help is the same everywhere, and is here
      raise Error, "flk #{name} can't be sent to #{host}: #{REMOTE_REFUSED[name]}" if REMOTE_REFUSED[name]

      cfg = local_config
      app_name = @app_name || cfg&.app
      warn "flk: on #{host}#{" ([flk] host in #{File.basename(cfg.path)})" if !explicit && cfg&.host == host}" if $stderr.tty?

      code = (files_cp_across(host, argv, app_name) if name == "files") || (restore_across(host, argv, app_name) if name == "volumes")
      if code
        if code == Peer::SSH_FAILED
          warn "#{Util.red('Error:')} flk #{name == 'files' ? 'files cp' : 'volumes restore'} didn't run: no ssh connection to #{host} (#{[*Peer.ssh, Peer.dest(host)].join(' ')})"
          warn "Next: flk peers"
        end
        exit code unless code.zero?
        return true
      end

      go = lambda do
        dir = env = nil
        if SYNCED.include?(name)
          cfg = config_to_send(name, host, argv) || cfg
          dir, env = send_source(host, cfg, delete_ignored: own.include?("--delete-ignored"))
          argv -= ["--delete-ignored"] # this host's part of the command
        end
        remote_argv = [*(["-a", @app_name] if @app_name), *argv]
        # status, logs... in the app's directory here mean that app there
        remote_argv = ["-a", app_name, *argv] if !@app_name && app_name && !dir && !host_level?(name, own)
        Peer.run(host, remote_argv, dir: dir, env: env || {}, stdin: WANTS_STDIN.include?(name))
      end
      code = nil
      hooks_cfg = name == "deploy" ? (config_to_send(name, host, argv) || cfg) : nil
      if hooks_cfg
        # the hooks of the place the deploy is typed at run here, around
        # all of it: before anything is sent, and after it is over there
        with_local_deploy_hooks(hooks_cfg, hooks_cfg.app, host, skip: own.include?("--no-local-hooks"),
                                                                release: -> { peer_release(host, hooks_cfg.app) }) { (code = go.call).zero? }
      else
        code = go.call
      end
      if code == Peer::SSH_FAILED
        warn "#{Util.red('Error:')} flk #{name} didn't run: no ssh connection to #{host} (#{[*Peer.ssh, Peer.dest(host)].join(' ')})"
        warn "Next: flk peers   or, to act on this host: flk -H local #{argv.join(' ')}"
      end
      remember_peer_app(name, argv, host, cfg, code)
      exit code unless code.zero?
      true
    end

    # `flk files cp` for an app on another host: the side that isn't
    # VOL:PATH is a path here (spaceengineers BUGS.flk.md #5). The files
    # cross as a tar stream on the ssh that runs the peer's hidden `files
    # receive` (into the volume) or `files send` (out of it), which do
    # there what cp does here. Returns the exit status, or nil when the
    # command isn't such a copy: the peer then answers it as typed.
    def files_cp_across(host, argv, app_name)
      rest = argv.drop(argv.index("files") + 1)
      return nil unless rest.shift == "cp"
      o = parse_opts(Commands.find("cp", Commands.find("files")[:subs]), rest)
      return nil unless o && rest.size == 2 && rest.one? { VOL_REF.match?(_1) }
      raise Error, "no app: pass -a APP or run inside a directory with flk.toml/fly.toml" unless app_name
      tar = Util.which("tar") or raise Error, "tar is needed to copy files to or from #{host}"
      to_peer = ["-a", app_name, "files"]

      if VOL_REF.match?(rest[1]) # into the volume
        raise Error, "--backup is for copying out of a backup" if o[:backup]
        local = File.expand_path(rest[0])
        raise Error, "#{rest[0]} doesn't exist (on this host: #{Peer.self_name})" unless File.exist?(local) || File.symlink?(local)
        sendable!(local)
        puts "==> Sending #{local} to #{host}"
        code, packed = Peer.pipe(host, [*to_peer, "receive", rest[1], "--from", "#{Peer.self_name}:#{local}",
                                        *(["--owner", o[:owner]] if o[:owner])],
                                 feed: [tar, "-c", "-C", File.dirname(local), "-f", "-", "--", File.basename(local)])
        if code.zero? && packed > 1
          raise Error, "tar couldn't read all of #{local} (its messages are above): what reached #{rest[1]} on #{host} " \
                       "may lack files; correct it and copy again"
        end
        return code
      end

      raise Error, "--owner is for copying into a volume" if o[:owner]
      dst = rest[1]
      raise Error, "#{dst}: no such directory" if dst.end_with?("/") && !File.directory?(dst)
      into = File.directory?(dst) ? File.expand_path(dst) : File.dirname(File.expand_path(dst))
      raise Error, "#{into}: no such directory" unless File.directory?(into)
      Dir.mktmpdir(".flk-cp-", into) do |t|
        code, unpacked = Peer.pipe(host, [*to_peer, "send", rest[0], *(["--backup", o[:backup]] if o[:backup]), *(["--to", o[:to]] if o[:to])],
                                   drain: [tar, "-x", "-C", t, "--no-same-owner", "-f", "-"], quiet: true)
        return code unless code.zero?
        got = Dir.children(t)
        raise Error, "what #{host} sent for #{rest[0]} couldn't be unpacked in #{into}" unless unpacked.zero? && got.size == 1
        src = File.join(t, got.first)
        local = File.directory?(dst) ? File.join(into, got.first) : File.expand_path(dst)
        if File.directory?(src) && !File.symlink?(src)
          FileUtils.mkdir_p(local)
          Dir.children(src).each { FileUtils.mv(File.join(src, _1), local) }
        else
          File.rename(src, local)
        end
        puts "Copied #{rest[0]} on #{host} to #{local}"
      end
      0
    end

    # `volumes restore NAME --from FILE` for an app on a peer: FILE is on
    # this host. It crosses as a sparse tar stream to the peer's hidden
    # `volumes receive`, which restores it there. nil when the command
    # isn't that: the peer answers it as typed.
    def restore_across(host, argv, app_name)
      rest = argv.drop(argv.index("volumes") + 1)
      return nil unless rest.shift == "restore"
      o = parse_opts(Commands.find("restore", Commands.find("volumes")[:subs]), rest)
      return nil unless o && o[:from] && !o[:discard_previous]
      raise Error, FROM_ALONE if rest.size != 1 || o[:to] || o[:from_app]
      raise Error, "--path goes with --as" if o[:path] && !o[:as]
      raise Error, "no app: pass -a APP or run inside a directory with flk.toml/fly.toml" unless app_name
      tar = Util.which("tar") or raise Error, "tar is needed to send an image to #{host}"
      local = File.expand_path(o[:from])
      raise Error, "#{o[:from]} doesn't exist (on this host: #{Peer.self_name})" unless File.exist?(local)
      file_backup(local)
      real = File.realpath(local)
      bytes = Backup.used_bytes(real)
      puts "==> Sending #{local} (#{Backup.gb(bytes)}) to #{host}"
      code, packed = Peer.pipe(host, ["-a", app_name, "volumes", "receive", rest[0], "--from", "#{Peer.self_name}:#{local}", "--bytes", bytes.to_s,
                                      *(["--as", o[:as]] if o[:as]), *(["--path", o[:path]] if o[:path])],
                               feed: [tar, "-c", "-S", "-C", File.dirname(real), "-f", "-", "--", File.basename(real)])
      if code.zero? && packed.positive?
        raise Error, "tar couldn't read all of #{local} (its messages are above): what was restored on #{host} may be damaged; " \
                     "correct it and restore again"
      end
      code
    end

    # What `files cp` can put in a volume, checked before any of it is
    # sent: files, directories and symlinks that this user can read.
    def sendable!(local)
      Find.find(local) do |f|
        st = File.lstat(f)
        next if st.symlink?
        raise Error, "#{f}: only files, directories and symlinks can be copied" unless st.file? || st.directory?
        raise Error, "#{f} can't be read by #{Etc.getpwuid.name}: nothing was sent" unless File.readable?(f) && (!st.directory? || File.executable?(f))
      end
    end

    # The words of argv that are flk's to read: not what follows "--", and
    # for exec not the command to run or its options (spaceengineers
    # BUGS.flk.md #7: the -h of `flk exec -- df -h /data` was taken for
    # --help, which is answered on this host).
    def own_words(name, argv)
      own = (i = argv.index("--")) ? argv[0...i] : argv
      entry = Commands.find(name)
      at = own.index(name)
      return own unless entry && entry[:passthrough] && at
      rest = own.drop(at + 1)
      begin
        OptionParser.new do |p|
          Array(entry[:opts]).each { |o| p.on(*o) }
          p.on("-h", "--help")
        end.order!(rest)
      rescue OptionParser::ParseError
        return own
      end
      own[0...(own.size - rest.size)]
    end

    # The app's current release on the peer, or nil (not there yet, or no answer).
    def peer_release(host, app_name)
      out, _err, code = Peer.capture(host, ["-a", app_name, "status", "--json"], timeout: 10)
      code.zero? ? JSON.parse(out).dig("app", "release", "version") : nil
    rescue JSON::ParserError
      nil
    end

    # [host, explicit]: explicit when -H or FLK_HOST named it.
    def target_host(cmd_name, argv)
      named = @host_name || ENV["FLK_HOST"].to_s
      unless named.empty?
        return nil if named == Peer::LOCAL
        Peer.check_name!(named, @host_name ? "-H" : "FLK_HOST")
        return named == Peer.self_name ? nil : [named, true]
      end
      return nil if host_level?(cmd_name, argv)
      host = implied_host
      return nil if host.nil? || host == Peer.self_name
      if ENV["FLK_HOP"]
        raise Error, "this app's flk.toml says it runs on '#{host}', and this host, reached as that one, is called " \
                     "'#{Peer.self_name}': set name = \"#{host}\" in #{Host::PATH} here, or correct [flk] host"
      end
      [host, false]
    end

    # About a host, not about the app in this directory: flk.toml's word
    # doesn't send it anywhere. (`config set` writes host.toml; --host and
    # --all are `config show`'s, `check`'s, `events`' and `context`'s.)
    def host_level?(cmd_name, argv)
      HOST_LEVEL.include?(cmd_name) || argv.include?("--host") || argv.include?("--all") ||
        (cmd_name == "config" && argv.intersect?(%w[set unset]))
    end

    # The host an app is said to run on: flk.toml here, or the record of
    # where this host deployed -a APP to. An app that exists here is here.
    def implied_host
      cfg = local_config
      return cfg.host if cfg && (@app_name.nil? || cfg.app == @app_name)
      return nil unless @app_name
      return nil if File.directory?(File.join(ROOT, "apps", @app_name))
      Peer.remote_apps.dig(@app_name, "host")
    end

    # flk.toml in this directory, if it parses (a broken one is reported by
    # the command itself, on this host).
    def local_config
      return @local_config if defined?(@local_config)
      @local_config = begin
        AppConfig.find
      rescue Error
        nil
      end
    end

    # The config whose directory goes to the peer: the one here, or for -a
    # APP from another directory the one recorded at its last deploy.
    def config_to_send(name, host, argv)
      cfg = local_config
      return cfg if cfg && (@app_name.nil? || cfg.app == @app_name)
      if @app_name
        path = Peer.remote_apps.dig(@app_name, "config_path")
        return AppConfig.new(path) if path && File.exist?(path)
        raise Error, "flk doesn't know where #{@app_name}'s directory is on this host: run flk #{name} in it"
      end
      raise Error, "no flk.toml or fly.toml in #{Dir.pwd} to send to #{host}" unless name == "launch"
      new_config_for(host, argv)
    end

    # `flk -H PEER launch` in a directory without a config: write it here
    # (this is where the app is developed), naming the host.
    def new_config_for(host, argv)
      o = parse_opts(Commands.find("launch"), argv.dup.tap { _1.delete("launch") }) || {}
      name = o[:name] || File.basename(Dir.pwd).downcase.gsub(/[^a-z0-9-]+/, "-").gsub(/\A-+|-+\z/, "")[0, 63]
      App.new(name) # validates
      File.write("flk.toml", default_toml(name, o, host: host))
      puts "Created flk.toml (it runs on #{host}: [flk] host)"
      @local_config = AppConfig.find
    end

    # Copies the config's directory to the peer; returns where it is there
    # and the environment the peer's flk needs.
    def send_source(host, cfg, delete_ignored: false)
      cfg.app
      cfg.host # a bad value fails here, before anything is sent
      hi = Peer.hello(host)
      if hi["version"] != VERSION
        warn Util.yellow("flk here is #{VERSION}, on #{host} #{hi['version']}: a flk.toml key or option the older one lacks won't work")
      end
      if cfg.host && cfg.host != hi["host"]
        raise Error, "#{File.basename(cfg.path)} says the app runs on '#{cfg.host}', but that host calls itself '#{hi['host']}': " \
                     "use that name for [flk] host (host.toml [peers] here can map it to an ssh destination), " \
                     "or set name = \"#{cfg.host}\" in host.toml there"
      end
      origin = Peer.origin(cfg.dir)
      remote = Peer.src_dir(hi.fetch("root"), cfg.app)
      puts "==> Sending #{cfg.dir} to #{host}:#{remote}"
      warn_big_send(host, cfg.dir, Peer.to_send(host, cfg.dir, remote))
      gone = Peer.sync(host, cfg.dir, remote, delete_ignored: delete_ignored)
      if delete_ignored
        tops = gone.map { _1.split("/").first }.tally
        puts tops.empty? ? "    nothing on #{host} that #{Peer::IGNORE_FILE} names" : "    removed on #{host}: " +
          tops.map { |t, n| File.directory?(File.join(cfg.dir, t)) || n > 1 ? "#{t}/ (#{n} files and directories)" : t }.join(", ")
      end
      [remote, { "FLK_ORIGIN" => JSON.generate(origin) }]
    end

    SEND_WARN_MB = 1024

    # Before a large copy: how much, and where most of it is, while it can
    # still be stopped (a 20GB directory went to a peer before anyone
    # thought of .flkignore: spaceengineers BUGS.flk.md #4).
    def warn_big_send(host, dir, files)
      return unless files
      total = files.sum(&:first)
      limit = (ENV["FLK_SEND_WARN_MB"] || SEND_WARN_MB).to_i * 1024**2
      return if total < limit || limit.zero?
      top, bytes = files.group_by { _1[1].split("/").first }.transform_values { |fs| fs.sum(&:first) }.max_by(&:last)
      where = top && bytes > total / 2 ? ", #{Backup.gb(bytes)} of it in #{top}#{'/' if File.directory?(File.join(dir, top))}" : ""
      puts Util.yellow("    #{Backup.gb(total)} to copy to #{host}#{where}. What the build and the hooks don't need there " \
                       "belongs in #{Peer::IGNORE_FILE} (Ctrl-C stops the copy; --delete-ignored later removes what was sent).")
    end

    # After a launch or deploy there, -a APP finds the host from anywhere
    # on this one; after apps destroy there, it no longer does.
    def remember_peer_app(name, argv, host, cfg, code)
      if %w[launch deploy].include?(name) && cfg && code.zero?
        Peer.record_app(cfg.app, host, File.expand_path(cfg.path))
      elsif name == "apps" && argv.include?("destroy") && code.zero?
        (argv - %w[apps destroy]).reject { _1.start_with?("-") }.each { Peer.forget_app(_1) }
      end
    end

    # The marker left in a directory that was sent here: where it is from.
    def note_origin(cfg)
      o = Peer.origin_from_env or return nil
      File.write(File.join(cfg.dir, Peer::MARKER),
                 "This directory is a copy flk sent from #{o['host']}:#{o['path']} at #{Util.now}.\n" \
                 "Edit it there: the next flk deploy from #{o['host']} replaces what is here.\n")
      o
    rescue SystemCallError
      o
    end
  end
end

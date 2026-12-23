module Flk
  # Every command, described once. The CLI parses arguments from this table
  # (unknown options and extra arguments are errors), and all help output is
  # generated from it: `flk help`, `flk help CMD`, `flk CMD --help`,
  # `flk help --all` (Markdown reference) and `flk help --all --json`.
  #
  # Entry keys:
  #   name, aliases  how it's typed
  #   group          heading in `flk help`
  #   args           positionals: NAME required, [NAME] optional, NAME... one or more
  #   summary        one line
  #   opts           OptionParser#on arguments; the long switch names the key
  #                  ("--no-tail" -> :no_tail)
  #   notes          details for `flk help CMD` and the reference
  #   json           has --json output
  #   blocks         runs until interrupted (why, and what to do instead)
  #   subs           subcommands (same keys); default_sub runs when none given
  #   run            handler method; default cmd_NAME, or NAME_SUB for subs
  #   hidden         left out of the short `flk help`
  module Commands
    JSON_OPT = ["--json", "Print JSON instead of a table"].freeze
    CLI_CHECK_FAILED = 2 # flk check's exit code when a check fails
    BACKUP_TO_OPT = ["--to DIR", "Backup dir (default: backup_dir in ~/.config/flk/host.toml)"].freeze

    CONSOLE_OPTS = [["--send TEXT", "Type one line into the app's stdin, then return (no terminal needed)"],
                    ["--wait-log REGEX", "With --send: print console output until a line matches REGEX"],
                    ["--timeout SECONDS", Integer, "With --wait-log: give up after this long (default 10)"]].freeze

    GROUPS = ["Start here", "Setup", "Host", "Apps", "Machines", "Config & data"].freeze

    # `flk help TOPIC`: share/help/TOPIC.md, also appended to `flk help --all`
    TOPICS = {
      "cheatsheet" => "One screen: the commands you need, by task",
      "install" => "Setting up a host, from nothing to `flk doctor` passing",
      "first-app" => "Launch, configure, deploy and check an app",
      "operate" => "Day to day: changes, logs, consoles, reboots, disk, updates",
      "troubleshoot" => "Symptom -> cause -> command",
      "uninstall" => "Removing apps, host setup and files",
      "dockerfile" => "Writing a Dockerfile for flk: the guest is a VM, not a container",
      "host" => "Looking after the host while apps run: services, upgrades, disk space",
      "bugs" => "Reporting flk bugs from an app: the BUGS.flk.md format",
      "remote" => "An app written on one host and run on another: [flk] host, -H, what is sent"
    }.freeze

    LIST = [
      { name: "context", group: "Start here",
        opts: [["--all", "Every app on this host, not just the current one"], ["--json", "Print JSON"],
               ["--no-host", "Skip the host checks (flk doctor): cheap enough to poll; host is just lan_ip"],
               ["--peers", "With --all: the other flk hosts this one knows too (flk peers), each asked over ssh"]], json: true,
        summary: "What flk sees right now: host health, the current app, machines, ports, next steps",
        notes: ["Run this first. It resolves the app the same way other commands do (-a APP, or flk.toml / fly.toml in the current directory) and works even when there is none.",
                "Also tidies machines that exited on their own, like status does.",
                "--json: next_steps are plain strings; next_steps_detail has the same steps in the same order as " \
                "{text, app, machine, kind}, kind one of problem, optional, stopped (a machine stopped on purpose), " \
                "setup (what a new app still needs), info, ok.",
                "--all --peers --json adds peers: [{name, reachable, why, context}], context being that host's own " \
                "context --all --json (null when it couldn't be asked; why says so), and host on every app, here and there: " \
                "the name -H takes on this host."] },
      { name: "help", group: "Start here", args: "[COMMAND|TOPIC] [SUBCOMMAND]",
        opts: [["--all", "The full reference: concepts, every command, config, workflows, gotchas"],
               ["--json", "With --all: the command table as JSON"]],
        summary: "Show help for flk, a command, or a topic (#{TOPICS.keys.join(", ")})",
        notes: ["`flk COMMAND --help` is the same as `flk help COMMAND`."] },
      { name: "completion", group: "Start here", args: "SHELL",
        summary: "Print a tab-completion script (bash; zsh via bashcompinit)",
        notes: ["Install: echo 'source <(flk completion bash)' >> ~/.bashrc  (or, with bash-completion loaded: flk completion bash > ~/.local/share/bash-completion/completions/flk)",
                "zsh: autoload -U bashcompinit && bashcompinit && source <(flk completion bash)"] },

      { name: "setup", group: "Setup",
        opts: [["--fix", "Apply auto-fixable issues after setup: PATH symlink and podman short-name registries"]],
        summary: "Download firecracker + guest kernel (no root), then run doctor",
        notes: ["Root setup (bridge, taps, NAT, port helper, boot units) is separate: sudo #{SETUP_HOST}",
                "A newer guest kernel replaces the old one, and setup says so. Running machines keep the kernel they booted " \
                "until their next start; flk status names them, and each release and boot records its kernel (flk releases).",
                "--fix also creates ~/.local/bin/flk and configures podman short image names (FROM ruby:3.3) if either is missing. Safe to re-run."] },
      { name: "doctor", group: "Setup", opts: [JSON_OPT], json: true,
        summary: "Check host readiness",
        notes: ['--json prints {"schema", "ok", "checks": [{"id", "label", "status", "hint"}], "services": [...], "kernel", "memory"}; id names what is checked and stays the same while the label\'s wording and numbers change (a check that finds several problems repeats it); status is pass, fail or warn. warn means flk works but an optional feature (port forwarding) is off; ok is false only when a check fails.',
                'services: flk-net.service, flk-machines.service and flk-tmux.service as systemd sees them: {"unit", "installed", "enabled", "active", "sub", "result", "since"}.',
                'memory: {"total_mb", "available_mb", "machines_mb", "running_mb", "reserve_mb"}: the host\'s memory, what is free for more ' \
                "(a machine takes its memory as its guest uses it, so this already counts the running ones), the memory_mb of every " \
                "machine that runs or should, and of those running now; reserve_mb is the host setting memory_reserve_mb (null: unset). " \
                "Without a reserve flk only tells it; with one, the memory check warns when machines_mb plus the reserve " \
                "is more than total_mb."] },
      { name: "version", group: "Setup", summary: "Print the flk version", opts: [JSON_OPT], json: true,
        notes: ['--json prints {"schema", "version", "host", "root", "subnet"}: host is this host\'s name among flk hosts ' \
                "(name in host.toml, else the hostname), root its state dir, subnet its machines' network. " \
                "It is what one flk host asks another (flk peers).",
                "What changed in each version: #{File.join(File.dirname(SHARE), 'CHANGELOG.md')}. " \
                "Between releases the checkout can be ahead of it: git -C #{File.dirname(SHARE)} describe --tags."] },

      { name: "resume", group: "Host",
        summary: "Start every machine that should be running (after a reboot, or after stop-all)",
        notes: ["Should be running: started, restarted, deployed or scaled, and not stopped with `flk machine stop` since. A machine whose app exited counts too.",
                "flk-machines.service runs it at boot (sudo #{SETUP_HOST}).",
                "Run by a unit, it sends a host.started event first (boot: true at a boot of the host, false at a restart of flk's units).",
                "-a APP limits it to one app."] },
      { name: "stop-all", group: "Host",
        opts: [["--suspend", "Suspend every machine that can be, whatever its app's on_host_stop says"],
               ["--check", "Stop nothing: ask each running app whether a stop suits it now ([flk] before_host_stop)"],
               ["--wait-hooks TIME", "Ask the apps first and wait up to TIME (90s, 10m, 2h) until none objects; then stop them, " \
                                     "or with --check stop nothing"],
               JSON_OPT], json: true,
        summary: "Gracefully stop every running machine, remembering to resume them",
        notes: ["--check is for the one about to reboot the host or restart flk's units: it stops nothing. For each app with a " \
                "running machine it runs the app's [flk] before_host_stop command (on the host, in the app's directory, with " \
                "FLK_APP and FLK_MACHINES; 60s at most) and prints what each said. A command that exits non-zero objects, and " \
                "its last line is the reason (\"2 players on\"). Exit 0: nothing objects; exit 2: an app does. An app without " \
                "the key isn't asked. --json (with --check): [{ app, machines: [ID], command, ok (true, false, or null when " \
                "not asked), detail }]. The stop-all of a shutdown asks nobody: it can't be refused.",
                "--wait-hooks TIME asks the same question again every 15s until no app objects, for TIME at most, and says " \
                "who objects whenever that changes. flk stop-all --wait-hooks 10m then stops the machines; if an app still " \
                "objects after TIME nothing is stopped and the exit code is 2. With --check it only waits: " \
                "flk stop-all --check --wait-hooks 10m && sudo reboot. (--json prints the last answers; the waiting goes to stderr.)",
                "What the host does at shutdown (flk-machines.service): all machines stop in parallel, each with its kill_timeout, and `flk resume` brings them back.",
                "Run by a unit, it sends a host.stopping event first (shutdown: true when the host is going down, false when only flk's units stop).",
                "Machines of an app with [flk] on_host_stop = \"suspend\" are suspended instead (flk machine suspend): their memory " \
                "goes to disk and flk resume goes on from it, so the app doesn't start again. One that can't be suspended " \
                "(its release is from before flk 0.11, no room on disk) is stopped the usual way, and the output says why. " \
                "--suspend does that for every machine this once: before host maintenance, say.",
                "To stop a machine for good, use `flk machine stop`.",
                "-a APP limits it to one app."] },

      { name: "launch", group: "Apps",
        opts: [["--name NAME", "App name (default: directory name)"],
               ["--image IMAGE", "Use a prebuilt image instead of a Dockerfile"],
               ["--port PORT", Integer, "internal_port in the generated flk.toml (default 8080)"],
               ["--cpus N", Integer, "vCPUs in the generated flk.toml (default 1)"],
               ["--memory MB", Integer, "Memory in the generated flk.toml (default 256)"],
               ["--no-deploy", "Register the app but don't deploy"],
               ["--delete-ignored", "For an app on another host: remove from its copy there what .flkignore names"]],
        summary: "Create flk.toml (if missing) in the current directory, register the app, deploy",
        notes: ["An existing flk.toml or fly.toml is used as-is; the options only shape a new one.",
                "Deploys right away unless --no-deploy, or there's no Dockerfile / [build] image yet."] },
      { name: "build", group: "Apps",
        opts: [["--image IMAGE", "Inspect this image instead of building"], ["--json", "Print JSON"],
               ["--delete-ignored", "For an app on another host: remove from its copy there what .flkignore names"]], json: true,
        summary: "Build the image and rootfs as a deploy would, and say what flk will do with them (no release, no machines)",
        notes: ["Reads flk.toml / fly.toml like deploy, but needs no registered app: use it while writing a Dockerfile.",
                "Reports how the machine will boot (shell init, or the static one for images without /bin/sh), the command, " \
                "the user the app runs as and whether init can switch to it, whether flk exec will work, sizes, and what each " \
                "[[mounts]] destination holds in the image. Then the config's warnings.",
                "The image is tagged flk.local/APP:build (podman's layer cache makes the next deploy's build quick); the rootfs " \
                "is removed after, and the build's output is kept in the log it names.",
                "Exit 1 when the build fails, with the build's own error, as in deploy; with --json, stdout still gets an " \
                "object: ok false, error, and for a build failure said (its error lines), step and build_log.",
                "image_bytes is the image's unpacked size in the engine's store; rootfs_used_bytes what the disk holds.",
                "Remove builds with flk images prune (flk apps destroy for a registered app)."] },
      { name: "deploy", group: "Apps",
        opts: [["--image IMAGE", "Deploy this image instead of building"],
               ["--no-rollback", "Leave a machine that fails its health checks on the new release (to debug it)"],
               ["--no-backup", "Skip this deploy's [flk.backup] before_deploy backups (and so the volumes' way back)"],
               ["--no-preflight", "Skip the [deploy] preflight command"],
               ["--no-before-roll", "Skip the [deploy] before_roll command"],
               ["--no-local-hooks", "Skip the [deploy] local_before and local_after commands"],
               ["--delete-ignored", "For an app on another host: remove from its copy there what .flkignore names"]],
        summary: "Build the image and roll machines to a new release",
        notes: ["Reads flk.toml / fly.toml in the current directory, or with -a APP the file flk recorded at the app's last launch/deploy, so it works from anywhere.",
                "Creates machines on the first deploy (count from `flk scale count`, default 1); later deploys stop, update and reboot each machine in turn.",
                "With health checks ([checks], services tcp_checks/http_checks, http_service checks; type tcp, http, or flk's log, exec, udp, disk and memory), each machine must pass them before the next is updated. One that fails goes back to its previous release, the release is marked failed, and the deploy stops (exit 1).",
                "Without checks it waits up to 30s per machine for a tcp internal_port to accept connections, then warns but carries on. " \
                "A udp one can't be waited for: add a [checks] type = \"udp\" (or \"log\") to have the deploy wait for the app.",
                "With [deploy] preflight = \"CMD\", the deploy first runs CMD on the host in the config's directory (env FLK_APP, " \
                "FLK_RELEASE = the new version); a non-zero exit stops it before any backup or build, machines unchanged.",
                "With [deploy] before_roll = \"CMD\", it runs CMD the same way once the image is built, just before the first " \
                "machine is touched (also FLK_IMAGE, the new image's tag): for what a long build may have changed, such as " \
                "players joining. A non-zero exit stops the deploy with machines unchanged and no release; the image is kept, " \
                "so the next deploy's build comes from the cache. `flk releases rollback` runs neither command.",
                "With [deploy] local_before / local_after, those commands run on the host where flk deploy is typed (for an app on " \
                "another host: here, not there), before anything else and once the deploy is over, however it ended " \
                "(FLK_DEPLOY_RESULT = succeeded or failed). A failing local_before stops the deploy before it starts.",
                "Warns about flk.toml keys it doesn't know (typos).",
                "Volumes named in [[mounts]] must exist first: flk volumes create NAME --size 1 (one per machine).",
                "With [flk.backup] before_deploy, a backup that fails (its verify hook, say) stops the deploy and the machine " \
                "starts again on its old release; --no-backup deploys without it. When the machine's release never passed its " \
                "health checks, a failed verify only warns: there's nothing good on the volume to protect."] },
      { name: "status", group: "Apps", opts: [JSON_OPT], json: true,
        summary: "App and machine overview",
        notes: ["Also tidies machines that exited on their own and hands their host ports on.",
                "Checks: each running machine's [checks] as last seen by a deploy or flk check. In --json every machine has " \
                "checks: { NAME: { type, interval, ok, at, since, detail } }; ok is null until the check has run since the " \
                "machine booted (and for a stopped machine), since is when it began passing or failing.",
                "In --json every machine has kernel: { version, sha256 }, the guest kernel of its latest boot (null when it last " \
                "booted before flk recorded it). flk setup can replace the host's kernel while machines run: status then says " \
                "which machines still run the old one; they boot the new one at their next start."] },
      { name: "start", group: "Apps", summary: "Boot every stopped machine of the app (suspended ones go on from their snapshots)",
        notes: ["One machine: flk machine start ID."] },
      { name: "stop", group: "Apps",
        summary: "Stop every machine of the app gracefully; they stay stopped across reboots",
        notes: ["One machine: flk machine stop ID. Every app on the host: flk stop-all (flk resume brings them back)."] },
      { name: "restart", group: "Apps", summary: "Stop and boot every machine of the app, one at a time",
        notes: ["One machine: flk machine restart ID."] },
      { name: "releases", group: "Apps", default_sub: "list", summary: "Release history, and rollback",
        subs: [
          { name: "list", aliases: %w[ls], opts: [JSON_OPT], json: true,
            summary: "Releases, newest first: current, failed (and why), kept for rollback, or pruned",
            notes: ["KERNEL is the guest kernel the host had when the release was deployed; in --json, kernel: { version, sha256 } " \
                    "(absent on releases made before flk recorded it). What a machine runs now is in flk status --json."] },
          { name: "log", args: "[VERSION|FILE]",
            opts: [["--failed", "The newest failed build's log (of VERSION, if given)"]],
            summary: "Print a build's output (default: the newest build, failed or not)",
            notes: ["Every build's output is kept in APP/builds/: vN.log for each kept release, and the last 3 failed builds " \
                    "as vN-failed-TIME.log (a failed build reuses its version, so a failed first deploy has v1 failed logs " \
                    "and no release).",
                    "VERSION is vN or N; FILE is a log's name as releases --json (build_log) or a deploy.failed event (log) gives it.",
                    "Exit 1 with Error: when there's no such log (pruned with its release, a rollback, which builds nothing, " \
                    "or a release from before flk kept logs)."] },
          { name: "rollback", args: "[VERSION]",
            opts: [["--no-rollback", "If the old release fails its health checks, leave the machine on it"],
                   ["--with-volumes", "Also put the volumes back as they were on that release (from the backups " \
                                      "[flk.backup] before_deploy took when leaving it)"]],
            summary: "Roll machines back to an older release's image and config (default: the one before the current)",
            notes: ["Makes a new release (vN+1) from the old one, without building, and rolls it out like a deploy, health checks included.",
                    "If deploy --no-rollback left machines on a failed release, the default is the current (last good) release instead.",
                    "--with-volumes needs a before-deploy backup of every volume, taken when the machines left that release " \
                    "(see [flk.backup] before_deploy). The volumes' current data is backed up first, then replaced.",
                    "Only releases whose image is still kept can be used: the last two by default ([flk] keep_releases = N keeps more).",
                    "Volumes aren't touched unless --with-volumes; otherwise restore data with flk volumes restore."] }
        ] },
      { name: "peers", group: "Host", opts: [JSON_OPT], json: true,
        summary: "The other flk hosts this one knows, each asked over ssh: version, name, apps deployed there from here",
        notes: ["Known: [peers] in #{Host::PATH} (name = \"ssh destination\"), and every host an app was deployed to from here.",
                "A name that isn't listed is its own ssh destination, so `flk -H nexus status` needs no setup when `ssh nexus` works.",
                '--json: [{"name", "dest", "reachable", "flk_version", "schema", "host", "subnet", "same_version", ' \
                '"same_subnet", "apps", "why"}]; host is what the peer calls itself (what [flk] host must say), ' \
                "apps the ones this host deployed there, why the reason when it can't be asked.",
                "The same machine subnet on two hosts only matters once their machines must reach each other.",
                "Exits 1 when a peer can't be reached. See: flk help remote."] },
      { name: "disk", group: "Host", opts: [JSON_OPT], json: true,
        summary: "Disk space flk uses, per app: release images, machine disks, volumes, logs; and backups",
        notes: ["Sizes are allocated bytes (sparse files count only what they use); --json also gives apparent sizes.",
                "External volumes (--path / import) are counted apart: they're on other disks.",
                "Also: the container engine's image store and what flk images prune would free of it (--json: engine_store), " \
                "the images flk volumes restore kept aside (restore_leftovers, per app), and where the state dir, the backup dir " \
                "and backup_copy_to live (filesystems: device, fstype, free_bytes, reflink)."] },
      { name: "images", group: "Host", default_sub: "list", summary: "flk's container images, and pruning them",
        subs: [
          { name: "list", aliases: %w[ls], opts: [JSON_OPT], json: true,
            summary: "flk's container images (flk.local/APP:vN): size, whether a machine runs that release, orphans",
            notes: ["Read-only. Images of destroyed apps (orphan) go with flk images prune (or flk apps prune); " \
                    "deploys keep the last two per app. flk.local/APP:build is the last flk build (trial in --json)."] },
          { name: "prune", opts: [["--dry-run", "Only say what would go, and about how much that frees"], JSON_OPT], json: true,
            summary: "Free podman's (or docker's) store of what flk doesn't keep",
            notes: ["Removes the image tags a deploy would prune (past [flk] keep_releases, except releases a machine is on), " \
                    "the images of destroyed apps, flk build's images (APP:build; and its logs, for apps that aren't registered), and dangling images (no tag, no child). Base images and build caches stay, " \
                    "so the next deploy doesn't download or rebuild everything.",
                    "Use it instead of podman image prune -a, which also removes flk's kept images (rollback) and every base " \
                    "image. To prune the rest of the store and spare flk's: podman image prune -a --filter label!=flk.app " \
                    "(images flk built since it labels them: flk.app, flk.release; [build] image apps aren't labelled)."] }
        ] },
      { name: "apps", group: "Apps", default_sub: "list", summary: "List or destroy apps",
        subs: [
          { name: "list", aliases: %w[ls], opts: [JSON_OPT, ["--peers", "Also the apps on the other flk hosts this one knows (flk peers)"]],
            json: true, summary: "All apps on this host",
            notes: ["--peers asks every known peer over ssh at once and adds host to each app (--json too): the name -H takes " \
                    "here, so `flk -H HOST -a NAME status` is the next step. A peer that can't be asked is named on stderr " \
                    "and the command exits 1, with the other hosts' apps still listed."] },
          { name: "destroy", args: "NAME", opts: [["-y", "--yes", "Don't ask for confirmation"],
                                                  ["--with-backups", "Also delete its backups in backup_dir (kept by default)"]],
            summary: "Destroy an app, its machines and volumes",
            notes: ["Without a terminal (agents, scripts) --yes is required; otherwise it asks.",
                    "Its volume backups stay in backup_dir unless --with-backups: launch an app of the same name " \
                    "and flk volumes restore VOLUME --as NEW brings one back. Copies elsewhere (backup_copy_to) are never deleted."] },
          { name: "prune", opts: [["--backups", "Also delete backups (in backup_dir, or --to) of apps that no longer exist"], BACKUP_TO_OPT,
                                  ["--dry-run", "Only say what would go, with sizes"],
                                  ["--only APP", Array, "Only what these destroyed apps left (several: --only A,B)"]],
            summary: "Remove container images (and with --backups, backups) left behind by apps that no longer exist" }
        ] },
      { name: "config", group: "Apps", default_sub: "show", summary: "Inspect or set flk config",
        subs: [{ name: "show", opts: [["--json", "Accepted; the output is always JSON"],
                                      ["--host", "Show host settings (#{Host::PATH}) instead of app config"]], json: true,
                 summary: "Print the parsed flk.toml / fly.toml (or host config with --host)",
                 notes: ["warnings: what's wrong with the file (unknown keys, [[mounts]] sources that aren't volume names). " \
                         "image_warnings: what the deploy of the current release saw in its image ({code, message, fix}; " \
                         "null before a deploy); flk build checks the image as it is now."] },
               { name: "set", args: "KEY=VALUE...",
                 summary: "Set host-level config values in #{Host::PATH}",
                 notes: ["Known keys: #{Host::SETTABLE.join(', ')}. Tables (#{Host::TABLES.map { "[#{_1}]" }.join(', ')}) are " \
                         "edited in the file. flk help --all --json lists every key with its type (host_keys).",
                         "Examples: flk config set backup_dir=/mnt/backups   flk config set backup_keep=5   " \
                         "flk config set bind=10.0.0.5,10.0.0.6",
                         "bind=A,B (a comma) writes a list; one address stays a string.",
                         "For flk doctor and the host checks: disk_warn_percent (default 90) warns when a disk under flk's " \
                         "state or volumes is that full; backup_warn_days (unset: not checked) warns when a volume that has " \
                         "backups has none that recent, which is how a backup job that stopped shows.",
                         "memory_reserve_mb (unset: not checked): memory kept for the host itself, for a host that is also " \
                         "somebody's desk. flk doctor warns when the memory of the machines that run or should, plus this, is " \
                         "more than the host has; a deploy or flk machine start that would pass it says so and goes on.",
                         "notify=CMD: a command flk runs (sh -c, in your home directory, 60s at most) when something goes " \
                         "wrong or recovers, with the event as JSON on stdin (and host) and FLK_EVENT, FLK_APP, FLK_MACHINE, " \
                         "FLK_DETAIL, FLK_HOST set. notify_events=TYPE,TYPE chooses the events (a type, check.* for a group, " \
                         "* for all); unset: #{Events::NOTIFY_DEFAULT.join(', ')}. Try it: flk check --test-notify. " \
                         "Its output and failures are in #{File.join(ROOT, 'notify.log')}.",
                         "Values are written to #{Host::PATH} (created if missing), and checked before the file is " \
                         "replaced (a bad value leaves it unchanged). Run `flk doctor` to verify."] },
               { name: "unset", args: "KEY...",
                 summary: "Remove host-level config values from #{Host::PATH} (flk's defaults apply)",
                 notes: ["Known keys: #{Host::SETTABLE.join(', ')}. A key that isn't set is reported, not an error.",
                         "Checked like set before the file is replaced."] }] },

      { name: "machine", aliases: %w[machines m], group: "Machines", default_sub: "list",
        summary: "Manage machines (IDs accept a prefix or the machine name)",
        subs: [
          { name: "list", aliases: %w[ls], opts: [JSON_OPT], json: true, summary: "Machines of the app" },
          { name: "start", args: "[ID...]", opts: [["--cold", "A suspended machine: drop its snapshot and boot (what was only in memory is lost)"]],
            summary: "Boot machines; a suspended one goes on from its snapshot",
            notes: ["A suspended machine's snapshot is loaded and it runs on from where it was paused, with its clock set; " \
                    "the snapshot is used up by that. If it can't be used any more (flk setup replaced Firecracker, a disk of " \
                    "the machine was written meanwhile), start refuses and says why: flk never drops a snapshot quietly. " \
                    "--cold drops it and boots from the disks, which are then as a power cut would have left them."] },
          { name: "suspend", args: "[ID...]", opts: [JSON_OPT], json: true,
            summary: "Write a running machine's memory to disk and end its process; flk machine start goes on from there",
            notes: ["The guest is paused, its memory and device state go to machines/ID/snapshot/ (as large as memory_mb, " \
                    "less what was never used), and Firecracker exits: no RAM or CPU is used while suspended, and the " \
                    "start takes well under a second whatever the app's own start-up takes. The app sees a freeze and " \
                    "then a clock that jumped: connections it held are gone on the other side, so clients reconnect, and " \
                    "the app must reconnect what it holds itself.",
                    "It stays suspended across reboots until started. flk machine stop on it resumes it and stops it " \
                    "gracefully; so do deploy, secrets set and machine destroy, before they do their work. Its volumes " \
                    "can't be written meanwhile (restore, files cp): the snapshot holds their filesystems' state.",
                    "Refused, with the machine left running, for: huge_pages, a release built before flk 0.11 (its agent " \
                    "can't set the clock afterwards: deploy once more), a backup in progress, or no room for the memory file.",
                    "Not a backup and not a checkpoint: a snapshot is useless without the exact disks it was taken with.",
                    "--json: the machine as machine list --json shows it (state suspended, snapshot { at, bytes, " \
                    "apparent_bytes, fits, why })."] },
          { name: "stop", args: "[ID...]", summary: "Stop machines gracefully (SIGTERM to the app, kill after kill_timeout); they stay stopped across reboots" },
          { name: "restart", args: "[ID...]", summary: "Stop, then boot" },
          { name: "destroy", aliases: %w[rm], args: "ID...", opts: [["-f", "--force", "Stop it first if running"]],
            summary: "Delete machines (their volumes are kept, unattached)" },
          { name: "extend", args: "ID", opts: [["-s", "--size GB", Integer, "New size of the root disk in GB (required; grow only)"],
                                               ["--restart", "Stop a running machine for it, and start it again after"]],
            summary: "Grow a machine's root disk (/) and its filesystem; the machine must be stopped, or pass --restart",
            notes: ["For a machine whose / filled up with things installed or written after it booted. Files on / are kept.",
                    "It lasts until the next deploy or rollback, which start from the release image again. For room on " \
                    "every deploy, raise [flk] rootfs_extra_mb in flk.toml (MB free on / beyond the image's files; default 512); " \
                    "for data that should outlive deploys, use a volume ([[mounts]]).",
                    "The disk file is sparse: the new room takes host disk space only as it's used (flk disk)."] },
          { name: "hosts-sync", hidden: true,
            summary: "Rewrite the internal hosts block in running machines that want it (run by flk itself)" },
          { name: "revive", args: "ID", hidden: true,
            summary: "Restart a machine that exited on its own, per its restart policy (run by flk itself)" },
          { name: "stats", args: "[ID...]", opts: [["--all", "Every app's machines (no -a needed)"], JSON_OPT], json: true,
            summary: "CPU and memory use of machines (default: all of the app's)",
            notes: ["cpu_percent is over a 0.5s sample; 100 means one host CPU. rss_mb is what the VM really uses of its memory_mb."] },
          { name: "status", aliases: %w[show], args: "ID...", opts: [["--json", "Accepted; the output is always JSON"]], json: true,
            summary: "Machine record and state as JSON (an array when given several IDs)" },
          { name: "config", args: "ID...", opts: [["--json", "Accepted; the output is always JSON"]], json: true,
            summary: "The Firecracker VM config as JSON (an array when given several IDs)" }
        ] },
      { name: "scale", group: "Machines", summary: "Set the number of machines",
        subs: [{ name: "count", args: "N", summary: "Create or destroy machines to reach N",
                 notes: ["Each new machine needs its own unattached volume per [[mounts]] entry.",
                         "Before the first deploy this just records N."] }] },
      { name: "logs", group: "Machines",
        opts: [["-i", "--instance ID", "One machine (default: all)"],
               ["-n", "--lines N", Integer, "Lines of history (default 50; with --boot: all)"],
               ["--boot", "Only the latest boot, from its \"--- flk: booting\" line on"],
               ["-f", "--follow", "Keep following, even without a terminal"],
               ["--no-tail", "Print and exit, even in a terminal"]],
        summary: "Serial console output (app stdout/stderr and boot messages)",
        notes: ["Follows new output only when stdout is a terminal; piped or run by an agent it prints the last lines and exits.",
                "A follower (-f) keeps up with the app's machines: one made while it runs (a deploy after a machine destroy) " \
                "is followed from its first line, under a `==> FILE <==` line as tail prints between files, and a destroyed one " \
                "is dropped. With no machine left it waits for the next; it ends with an error when the app is destroyed, " \
                "or with -i when that machine is.",
                "Each machine keeps console.log and moves it to console.log.1 when it passes a size limit: " \
                "the app's [flk] log_max_mb, else the host's FLK_LOG_MAX_MB (default 10MB).",
                "--boot prints everything since the machine last booted (a start, a restart, a deploy), however much " \
                "the app has written since; -n N keeps the last N of those lines. " \
                "How this boot began: flk logs --boot | head -n 100. Whether it got ready: flk logs --boot | grep -m1 'Server ready'.",
                "--boot reads console.log.1 too when the boot began before the last rotation. " \
                "A boot older than both files has lost its first lines: flk prints what's kept and says so on stderr; " \
                "to keep more, raise [flk] log_max_mb in flk.toml and deploy."] },
      { name: "check", group: "Machines",
        opts: [["--all", "Every app's machines"],
               ["-i", "--instance ID", "One machine (default: all of the app's)"],
               ["--host", "The host's own checks (what flk doctor checks), kept and followed the same way"],
               ["--due", "Only checks with an interval, when their time has come (what #{Checks::TIMER} runs)"],
               ["--test-notify", "Run the host's notify command now with a sample event (type notify.test), and say how it went"], JSON_OPT],
        json: true, summary: "Run the [checks] of running machines now and keep what they find (flk status shows it)",
        notes: ["A deploy runs an app's [checks] once. flk check runs them again on the machines that are running, one try each " \
                "(a failed try is repeated once after 2s), and stores each result per machine: flk status and status --json " \
                "(checks) show it, with since when. Checks only report, unless one asks for more with on_failure (below).",
                "A check with on_failure = \"restart\" (and an interval) gets its machine restarted by the scheduled run " \
                "(--due; never by flk check typed by hand) once it has failed `failures` runs in a row (default 3: about three " \
                "minutes). Events: check.restart, then machine.stopped and machine.started with reason check. If it still fails " \
                "after #{Checks::MAX_RESTARTS} restarts flk sends check.gave_up once and leaves the machine running; a pass " \
                "starts the count again. A restart waits while another flk command (a deploy, a backup) is at work. " \
                "status --json shows on_failure, failures, failed_runs, restarts and gave_up for such a check; a row of " \
                "check --json gets action (restarted, gave_up, or why it wasn't restarted).",
                "The host's notify command (flk config set notify=CMD) is run for check.failed, check.recovered, check.restart, " \
                "check.gave_up, host.problem, host.recovered, machine.gave_up and machine.restart_loop (or the types in notify_events): flk help host. " \
                "--test-notify tries it.",
                "Events go out when a result changes: check.failed (it passed before), check.recovered, and check.passed for " \
                "the first pass since a boot. A check that keeps failing says so once.",
                "A check with interval = \"5m\" in flk.toml is run on its own: #{Checks::TIMER} " \
                "(sudo #{SETUP_HOST}) runs flk check --all --due every minute. A failing check is tried " \
                "every minute until it passes again. flk doctor says when checks have an interval and the timer isn't running.",
                "Not counted as failures: a check that hasn't passed yet within its grace_period after a boot (starting), " \
                "and a machine flk is stopping, restarting or has paused for a backup. Stopped machines are skipped.",
                "A log check is a fact of the boot: once its line is found it stays passed until the next boot. " \
                "It reads the whole boot's console output, like flk logs --boot.",
                "--json prints [{ app, machine, name, type, what, interval, ok, at, since, detail?, changed?, skipped? }]: " \
                "ok is null with skipped (a sentence: why it wasn't run or counted); changed is a word, or null when this run " \
                "changed nothing: failed, recovered or passed (the boot's first pass) for an app's check, problem or " \
                "recovered for a host row. Exit code #{CLI_CHECK_FAILED} when a check it ran is failing.",
                "--host runs the host's checks, the ones flk doctor shows (bridge, units, the port helper, room on the disks, " \
                "backups and their copies...), keeps each result, and sends an event when one changes: host.problem when a " \
                "check starts to warn or fail, host.recovered when it passes again (the first run only takes stock). " \
                "The timer's run (--all --due) includes them every #{HostChecks::EVERY / 60} minutes, so a host that " \
                "has the timer is watched without anyone running flk doctor. flk doctor and flk context look for themselves " \
                "and send nothing.",
                "Host rows in --json have the same fields: name is the check's id (as in flk doctor --json), type \"host\", " \
                "what its label, detail the fix, status pass, warn or fail; app and machine are null. ok is false, and the " \
                "exit code #{CLI_CHECK_FAILED}, only for a failure: a warning is an optional thing that's off, as in flk doctor."] },
      { name: "console", group: "Machines", args: "[ID]", opts: CONSOLE_OPTS,
        blocks: "attaches an interactive terminal; agents: use --send (and --wait-log), or `flk logs`",
        summary: "Attach to a machine's serial console, or --send one line to the app's stdin",
        notes: ["Detach with Ctrl-b d (Ctrl-b Ctrl-b d inside tmux). Attaching needs a terminal; --send doesn't.",
                "--send types TEXT and Enter into the app's stdin (needs [flk] stdin = \"console\", the default). " \
                "With --wait-log it then prints the console output until a line matches REGEX (exit 1 after --timeout). " \
                "The console echoes what you type; that echo is skipped when matching.",
                "It's the serial console, not a shell: you see app output and type to its stdin (server consoles: stop, say, op...). Ctrl-C here doesn't signal the app; use flk machine stop.",
                "For a shell in the machine, use flk ssh console; to run a command, flk exec."] },
      { name: "exec", group: "Machines", args: "CMD...", passthrough: true,
        opts: [["-i", "--instance ID", "Which machine (default: the app's first running one)"],
               ["--user USER", "Run as this user: a name, UID or UID:GID (default: root)"],
               ["--cwd DIR", "Working directory (default /)"],
               ["-t", "--tty", "Give it a terminal (needs one here): for interactive programs"],
               ["--stdin", "Pass this command's stdin to it (default: its stdin is empty)"],
               ["--timeout SECONDS", Integer, "Kill it after this long (exit status 124)"]],
        summary: "Run a command in a running machine and return its output and exit status",
        notes: ["Put -- before the command when it has options of its own: flk exec -- ls -la /data. " \
                "stdout and stderr stay apart, and flk exits with the command's status. No terminal needed.",
                "It runs beside the app (not as its child), with the app's environment, as root unless --user. " \
                "Ctrl-C is passed on to the command.",
                "Needs the flk agent in the machine: releases built since flk had exec include it (building it needs Go; see flk doctor)."] },
      { name: "ssh", group: "Machines", summary: "A shell in a running machine (flk ssh console), or its files mounted here (flk ssh mount)",
        subs: [{ name: "mount", args: "PATH DIR", run: :ssh_mount,
                 opts: [["-i", "--instance ID", "Which machine (default: the app's first running one)"],
                        ["--user USER", "Read and write as this user in the machine: a name, UID or UID:GID (default: root)"],
                        ["--read-only", "Nothing can be changed through the mount"],
                        ["-o", "--option OPTS", "More sshfs options, comma-separated (e.g. cache=no)"]],
                 summary: "Mount a directory of a running machine at DIR on this host (sshfs); no sshd, keys or network needed",
                 notes: ["Example: flk ssh mount /home/dev ./dev-home --user dev, then edit ./dev-home with your own tools; flk ssh unmount ./dev-home when done.",
                         "PATH is absolute in the machine: any directory, on a volume or not (what isn't on a volume is lost at the next deploy). " \
                         "DIR is made if missing and must be empty. Files are read and written as --user in the machine, and show here as yours.",
                         "The mount follows the machine through restarts and deploys by itself. While the machine is stopped, files there " \
                         "fail with I/O errors; it stays until flk ssh unmount (or the machine is destroyed, or this host reboots).",
                         "Needs sshfs on this host (sudo apt install sshfs), and the SFTP server program and sh in the image: " \
                         "in the Dockerfile, Ubuntu/Debian `RUN apt-get update && apt-get install -y --no-install-recommends openssh-sftp-server`, " \
                         "Alpine `RUN apk add --no-cache openssh-sftp-server`, Fedora `RUN dnf install -y openssh-server`; then flk deploy. " \
                         "No sshd: flk starts it through flk-agent, like flk exec. A whole example: #{File.join(File.dirname(SHARE), 'examples/devbox')}.",
                         "For editing and copying; a build or a database on it would be slow. To copy without mounting: " \
                         "flk files (a stopped machine's volume) or flk exec.",
                         "A symlink in the machine to an absolute path outside PATH is followed on this host (it names a host file). " \
                         "Don't mount a machine you don't trust and then follow its links."] },
               { name: "unmount", aliases: %w[umount], args: "[DIR]", run: :ssh_unmount,
                 opts: [["--all", "Every flk ssh mount of this app"],
                        ["--force", "Detach now even when something has files open there"]],
                 summary: "Take a flk ssh mount away (the directory stays, empty)" },
               { name: "mounts", opts: [JSON_OPT], json: true, run: :ssh_mounts,
                 summary: "The flk ssh mounts on this host, every app's",
                 notes: ["--json: [{ app, machine, user, path, dir, read_only, state }]; state is ok, \"machine stopped\" " \
                         "(files fail until it starts) or \"machine gone\" (unmount it). Read from the kernel's mount table: flk keeps no list."] },
               { name: "sftp-stdio", hidden: true, args: "[SSH_ARGS...]", run: :ssh_sftp_stdio, opts: [["--read-only", "Serve read-only"]],
                 summary: "What sshfs runs in place of ssh for flk ssh mount: the machine's SFTP server on stdin/stdout" },
               { name: "console", args: "[ID]", run: :ssh_console,
                 opts: [["-C", "--command CMD", "Run CMD (through sh -c) instead of an interactive shell"],
                        ["--user USER", "As this user (default: root)"]] + CONSOLE_OPTS,
                 summary: "An interactive shell in a machine (like fly ssh console); -C runs one command",
                 blocks: "an interactive shell needs a terminal; agents: use -C CMD or flk exec",
                 notes: ["The shell is bash if the image has it, else sh. Without -C it needs a terminal here.",
                         "--send/--wait-log type into the app's stdin over the serial console, as with flk console " \
                         "(kept for scripts that used flk ssh console as an alias of it)."] }] },
      { name: "proxy", group: "Machines", args: "LOCAL[:REMOTE] [ID]",
        opts: [["--bind ADDR", "Listen address (default 127.0.0.1; 0.0.0.0 exposes it on the LAN)"]],
        blocks: "forwards until Ctrl-C; run it in the background (`flk proxy 8080 &`) and kill it when done",
        summary: "Forward a local TCP port to a machine",
        notes: ["Rarely needed: machine IPs (172.30.0.x, see `flk status`) are reachable from the host directly."] },
      { name: "ports", group: "Machines", default_sub: "list", summary: "Host ports forwarded to machines ([[services.ports]])",
        subs: [
          { name: "list", aliases: %w[ls], opts: [JSON_OPT], json: true,
            summary: "Forwarded ports: active, waiting (another machine has it) or blocked (and why)" },
          { name: "sync", summary: "Rewrite the host's port map from the running machines" },
          { name: "reap", hidden: true,
            summary: "Tidy machines that exited on their own and hand their ports on (run automatically by flk's tmux hook)" }
        ] },

      { name: "secrets", group: "Config & data", default_sub: "list",
        summary: "App secrets, delivered to machines as env vars",
        notes: ["Changing secrets restarts running machines unless --stage is given."],
        subs: [
          { name: "list", aliases: %w[ls], opts: [JSON_OPT], json: true, summary: "Names and digests (never values)" },
          { name: "set", args: "KEY=VALUE...", opts: [["--stage", "Don't restart machines; applies on next start/deploy"]],
            summary: "Set secrets (VALUE '-' reads it from stdin)" },
          { name: "unset", args: "KEY...", opts: [["--stage", "Don't restart machines; applies on next start/deploy"]],
            summary: "Remove secrets" },
          { name: "import", opts: [["--stage", "Don't restart machines; applies on next start/deploy"]],
            summary: "Set secrets from KEY=VALUE lines on stdin" }
        ] },
      { name: "events", group: "Machines",
        opts: [["--all", "Every app (default: the app here or -a APP; every app when there's none)"],
               ["-f", "--follow", "Keep printing new events until interrupted"],
               ["--since TIME", "From this time on: ISO (2026-10-13T12:00:00Z) or a duration back (30s, 10m, 2h, 3d)"],
               ["-n", "--lines N", Integer, "How many recent events (default 50; with --since, all since then)"], JSON_OPT],
        json: true, summary: "What happened to apps and machines: starts, stops, exits, deploys, checks, backups, ports",
        notes: ["--json prints one object per line: { at, app, machine, type, release?, detail? }; " \
                "at is UTC with milliseconds, and --since TIME includes events at TIME (so a reconnecting reader may see one twice).",
                "--follow --json prints one line that is no event, { at, type: \"#{Events::LIVE}\" }, after the history it starts with " \
                "(--since, -n) and before the first new event, also when there is no history: what comes before it already " \
                "happened, what comes after is happening now.",
                "Types: #{Events::TYPES.keys.join(', ')}. The full list with meanings is in flk help --all.",
                "Kept in STATE/events.jsonl (rotated at 4MB to events.jsonl.1). --follow blocks by design; stop it with Ctrl-C."] },
      { name: "files", group: "Config & data",
        summary: "Files inside a volume (or a backup of one): list, read, copy in and out; no mount, no root",
        notes: ["VOL:PATH names a path in volume VOL (its name or ID); PATH is absolute inside it, default /. " \
                "Built on debugfs (e2fsprogs).",
                "Reading works any time: on a running machine's volume it shows what's on disk, which can lag a little; " \
                "--backup reads a backup instead. Writing (cp into a volume, rm, mkdir, chown) needs its machine stopped, " \
                "and ends with an e2fsck of the volume."],
        subs: [
          { name: "ls", args: "VOL[:PATH]", opts: [BACKUP_TO_OPT, ["--backup BACKUP", "Read a backup of VOL instead (latest, or part of its name)"], JSON_OPT],
            json: true, summary: "List a directory in a volume",
            notes: ["--json: [{ name, type (file, dir, symlink, other), size, uid, gid, mode (\"0644\"), mtime (to the minute) }]."] },
          { name: "cat", args: "VOL:PATH", opts: [BACKUP_TO_OPT, ["--backup BACKUP", "Read a backup of VOL instead"]],
            summary: "Print a file from a volume" },
          { name: "cp", args: "SRC DST",
            opts: [BACKUP_TO_OPT, ["--backup BACKUP", "When copying out: read a backup of VOL instead"],
                   ["--owner UID[:GID]", "When copying in: owner of the new files (default: the target directory's owner)"]],
            summary: "Copy a file or directory into or out of a volume (one side is VOL:PATH)",
            notes: ["Like cp -r: into an existing directory it goes inside it; a file in the volume is replaced. " \
                    "Modes come from the copied file (also when it replaces one: the local file's mode, not the old one's; " \
                    "chmod it first if needed); owners come from --owner or the directory copied into, not the host's user IDs.",
                    "Examples: flk files cp ./server.properties world:/ ; flk files cp world:/logs ./logs",
                    "For an app on another host ([flk] host, -H) the side that isn't VOL:PATH is a path on this host: " \
                    "the files cross over ssh as a tar stream. A local file named like VOL:PATH is written ./NAME:PATH."] },
          { name: "receive", args: "VOL:PATH", hidden: true,
            opts: [["--from LABEL", "What the files are called in messages (HOST:PATH)"],
                   ["--owner UID[:GID]", "Owner of the new files (default: the target directory's owner)"]],
            summary: "Copy the one file or directory of a tar stream on stdin into a volume " \
                     "(the far end of files cp from another host; run by flk itself)" },
          { name: "send", args: "VOL:PATH", hidden: true,
            opts: [BACKUP_TO_OPT, ["--backup BACKUP", "Read a backup of VOL instead"]],
            summary: "Write a file or directory of a volume to stdout as a tar stream " \
                     "(the far end of files cp to another host; run by flk itself)" },
          { name: "rm", args: "VOL:PATH", opts: [["-r", "--recursive", "Delete a directory and everything in it"]],
            summary: "Delete a file (or with -r, a directory) in a volume; its machine must be stopped" },
          { name: "mkdir", args: "VOL:PATH",
            opts: [["-p", "--parents", "Make missing parents too; no error if it exists"],
                   ["--owner UID[:GID]", "Owner (default: the parent directory's)"]],
            summary: "Make a directory in a volume; its machine must be stopped" },
          { name: "chown", args: "UID[:GID] VOL:PATH", opts: [["-r", "--recursive", "Everything under a directory too"]],
            summary: "Change the owner of files in a volume (numeric IDs); its machine must be stopped",
            notes: ["E.g. a volume made with --from-dir has a root-owned /: flk files chown 1000:1000 data:/"] }
        ] },
      { name: "volumes", aliases: %w[volume vol], group: "Config & data", default_sub: "list",
        summary: "Persistent disks (sparse ext4), one machine each",
        subs: [
          { name: "list", aliases: %w[ls], opts: [JSON_OPT], json: true, summary: "Volumes and what they're attached to",
            notes: ["A volume with images kept from before a restore says so (--json: restore_leftovers, with path, bytes and at); " \
                    "flk volumes restore NAME --discard-previous deletes them."] },
          { name: "create", args: "NAME",
            opts: [["-s", "--size GB", Integer, "Size in GB (default 1)"],
                   ["--path FILE", "Create the image at FILE (e.g. on a bigger disk) instead of flk's state dir; flk never deletes it"],
                   ["--from-dir DIR", "Fill it with a copy of DIR (owner/group IDs kept as-is)"],
                   ["--owner UID[:GID]", "Owner of the volume's root directory (GID defaults to UID)"]],
            summary: "Create a volume for [[mounts]] source = NAME",
            notes: ["Without --owner or --from-dir, the root takes the owner of the mount point in the image " \
                    "the first time a machine uses the volume, so a Dockerfile's `chown app /data` still works " \
                    "with the volume mounted over /data. With no such mount point (or a root-owned one), " \
                    "it takes the image's USER instead. A volume that already holds data is never re-owned."] },
          { name: "import", args: "NAME", opts: [["--path FILE", "An existing ext4 image file (required)"]],
            summary: "Register an existing ext4 image as a volume; flk never deletes it",
            notes: ["Size comes from the file. Don't mount it on the host while a machine uses it."] },
          { name: "destroy", aliases: %w[rm], args: "ID|NAME",
            opts: [["--delete-data", "Also delete an external (--path / import) volume's file"]],
            summary: "Delete an unattached volume and its data (external volumes: unregister, keep the file)" },
          { name: "backup", args: "[ID|NAME...]",
            opts: [BACKUP_TO_OPT, ["--keep N", Integer, "Keep this many backups per volume (default: [flk.backup] keep, host backup_keep, 7)"],
                   ["--keep-daily N", Integer, "Beside those, the newest good one of each of N days that have a backup (default: keep_daily, host backup_keep_daily, 0)"],
                   ["--keep-weekly N", Integer, "The same for N weeks (default: keep_weekly, host backup_keep_weekly, 0)"],
                   ["--mode MODE", "stop, live or pause: override [flk.backup] mode"],
                   ["--if-changed", "For a scheduled job: make no backup when nothing is new since the newest good one"],
                   ["--no-check", "Skip the e2fsck of the copy"],
                   ["--no-copy", "Don't copy it to backup_copy_to (host.toml) this time"]],
            summary: "Copy volumes (default: all of the app's) to the backup dir, then prune old copies",
            notes: ["A volume named in [flk.backup] none (a cache, what can be downloaded again) is left out unless you name it; " \
                    "deploys with before_deploy and doctor's age checks leave it out too, and flk volumes list says so (--json: no_backup).",
                    "How the app is kept from writing comes from [flk.backup] in flk.toml (see flk help --all): " \
                    "by default its machine is stopped for the copy and started again; " \
                    "mode = \"live\" with pre/post hooks (e.g. save-off / save-on) copies while it runs.",
                    "Copies are sparse, and instant on XFS/btrfs when the backup dir shares the volume's filesystem. " \
                    "With the volume on XFS/btrfs and the backup dir on another disk, the machine is stopped or paused only " \
                    "for an instant copy beside the volume; the copy to the backup dir follows once it runs again. " \
                    "The copy is checked with e2fsck (a copy of a running machine gets its journal replayed), which also frees " \
                    "the blocks of deleted files in it: a backup takes what the volume holds (df), not all it ever wrote.",
                    "With backup_copy_to in ~/.config/flk/host.toml, the new backup is then copied there too " \
                    "(see flk volumes copy); a failed copy makes the command fail, but the backup is kept."] },
          { name: "copy", args: "[ID|NAME...]",
            opts: [BACKUP_TO_OPT, ["--dest DEST", "Where to: a dir (another disk) or HOST:DIR (rsync over ssh) " \
                                                  "(default: backup_copy_to in ~/.config/flk/host.toml)"],
                   ["--backup BACKUP", "Which backup (default: the latest)"],
                   ["--keep N", Integer, "Copies kept at DEST per volume (default: backup_copy_keep, else backup_keep, 7)"],
                   ["--keep-daily N", Integer, "Beside those, one of each of N days (default: backup_copy_keep_daily, else backup_keep_daily, 0)"],
                   ["--keep-weekly N", Integer, "The same for N weeks (default: backup_copy_keep_weekly, else backup_keep_weekly, 0)"]],
            summary: "Copy backups to another disk or host (off this machine), then prune old copies there",
            notes: ["Copies go to DEST/APP/VOLUME/, like the backup dir. Ones already there are skipped, " \
                    "so it's safe to rerun. Remote copies use rsync over ssh with keys (BatchMode: no password prompts), " \
                    "resume when cut off, and run at idle I/O priority.",
                    "Each backup records its copies (copies in flk volumes backups --json); " \
                    "flk doctor warns when the newest copy is older than backup_copy_warn_days (8)."] },
          { name: "backups", args: "[ID|NAME...]",
            opts: [BACKUP_TO_OPT, ["--all", "Every app's volumes (no -a needed)"],
                   ["--latest", "Only each volume's newest backup"], JSON_OPT], json: true,
            summary: "List a volume's backups (default: all of the app's volumes), newest first",
            notes: ["--json: one row per backup, with app and volume. --all --latest --json is every volume's newest backup " \
                    "on this host in one call, for a tool that watches them (a volume without a backup has no row: " \
                    "flk volumes list names the volumes)."] },
          { name: "restore", args: "ID|NAME [BACKUP]",
            opts: [BACKUP_TO_OPT,
                   ["--as NEW", "Restore into a new volume NEW instead (no stop, the volume is untouched); " \
                                "names are lowercase letters, digits and underscores (e.g. world_restored)"],
                   ["--path FILE", "With --as: create the new volume's image at FILE (flk never deletes it)"],
                   ["--from-app APP", "Take the backup from APP's volume NAME, as a new volume of this app (named NAME, or --as NEW)"],
                   ["--from FILE", "Restore the image file FILE instead of a backup in the backup dir (a copy kept elsewhere); " \
                                   "for an app on another host, a file on this host"],
                   ["--discard-previous", "Restore nothing: delete the images earlier restores of this volume kept aside (FILE.before-restore-TIME)"]],
            summary: "Replace a volume's data with a backup (default: the latest); its machine must be stopped",
            notes: ["BACKUP is a file name from flk volumes backups, or part of it (e.g. its date). " \
                    "The current image is kept beside it as FILE.before-restore-TIME, not deleted: flk volumes list shows " \
                    "what is kept, and flk volumes restore NAME --discard-previous deletes it (and restores nothing).",
                    "--as NEW copies the backup into a new, unattached volume while everything keeps running: " \
                    "to test a restore or look inside (flk files ls NEW:/). " \
                    "NAME may be a volume that's gone (its backups remain). " \
                    "If NEW is a [[mounts]] source, the next machine that needs one may attach it.",
                    "--from-app APP is how a backup gets into another app: flk -a TRIAL volumes restore NAME --from-app APP " \
                    "copies APP's backup of NAME into a new volume of TRIAL (named NAME unless --as), on the same host. " \
                    "Nothing of APP is stopped or changed, APP may be an app that's gone, and the volume is TRIAL's own: " \
                    "flk apps destroy TRIAL removes it. For a restore drill: a trial app whose [[mounts]] source is that name, " \
                    "this command, then flk deploy.",
                    "--from FILE restores an ext4 image from anywhere: a copy at backup_copy_to, a backup made on another host. " \
                    "It is copied (FILE stays), its journal is replayed if it was taken from a running machine, and an image " \
                    "e2fsck can't repair is refused before the volume changes. With --as NEW it becomes a new volume. " \
                    "For an app on another host ([flk] host, -H) FILE is on this host and crosses over ssh " \
                    "(sparse: only the blocks in use are sent)."] },
          { name: "receive", args: "ID|NAME", hidden: true,
            opts: [["--from LABEL", "What the image is called in messages (HOST:FILE)"],
                   ["--bytes N", "Space the image takes, checked before any of it is read"],
                   ["--as NEW", "Restore into a new volume NEW"], ["--path FILE", "With --as: the new volume's image"]],
            summary: "Restore the one image of a tar stream on stdin " \
                     "(the far end of volumes restore --from on another host; run by flk itself)" },
          { name: "verify", args: "[ID|NAME...]",
            opts: [BACKUP_TO_OPT, ["--backup BACKUP", "Which backup (default: the latest); part of its file name works"],
                   ["--all", "Every backup of each volume"], JSON_OPT],
            summary: "Check backups without changing them: e2fsck -n, then the [flk.backup] verify hook",
            notes: ["The hook is a host command run in the flk.toml's directory with FLK_BACKUP (the image file), " \
                    "FLK_APP and FLK_VOLUME; exit 0 means good. It can read files with debugfs, e.g. " \
                    "debugfs -R 'stat /world/level.dat' \"$FLK_BACKUP\". flk volumes backup runs it too, after its own check.",
                    "The result is kept with the backup (verify, verified_at in flk volumes backups --json). " \
                    "Exits 1 when any backup isn't clean."] },
          { name: "move", args: "ID|NAME",
            opts: [["--dir DIR", "Move the image into DIR (e.g. a bigger disk, or XFS for instant backups)"],
                   ["--path FILE", "Move it to exactly FILE"]],
            summary: "Move a volume's image file to another directory or disk; its machine must be stopped",
            notes: ["A sparse copy, checked with e2fsck, then the volume points at it. The old file is deleted if it was in " \
                    "flk's state dir; an external one (--path / import) is kept for you to delete.",
                    "Moving into flk's state dir makes it an ordinary volume again. On another disk, the boot service must " \
                    "start after that disk is mounted (flk prints what to do if not)."] },
          { name: "extend", args: "ID|NAME", opts: [["-s", "--size GB", Integer, "New size in GB (required; grow only)"]],
            summary: "Grow a volume and its filesystem; its machine must be stopped" },
          { name: "trim", args: "[ID|NAME...]", opts: [JSON_OPT], json: true,
            summary: "Give the blocks of deleted files back to the host (default: every volume that can); its machine must be running",
            notes: ["For a volume mounted with [[mounts]] discard = true (flk only; Firecracker 1.17 or newer): the machine's " \
                    "filesystem discards its free blocks (what fstrim does) and the volume's image on the host shrinks to what " \
                    "the volume holds. Without it an image only grows, to every block the app ever wrote.",
                    "flk volumes backup does this itself just before it copies such a volume of a running machine. " \
                    "The machine needs a release deployed since flk 0.13 (its agent does the trim)."] }
        ] }
    ].freeze

    GLOBAL_OPTS = [["-a", "--app APP", "Act on this app instead of the one in ./flk.toml (any command)"],
                   ["-H", "--on-host HOST", "Run the command on another flk host, over ssh (or FLK_HOST; 'local' means here). " \
                                            "Without it, [flk] host in flk.toml decides for commands about the app: flk help remote"]].freeze

    EXIT_CODES = { 0 => "success", 1 => "error (message on stderr, starting with 'Error:')",
                   CLI_CHECK_FAILED => "flk check: it ran, and a health check is failing; flk stop-all --check: an app objects to a stop", 130 => "interrupted (Ctrl-C)" }.freeze

    module_function

    def all = LIST

    def find(name, list = LIST)
      list.find { |c| c[:name] == name || Array(c[:aliases]).include?(name) }
    end

    # CLI method for a command: :run, else cmd_NAME or NAME_SUB ("stop-all" -> cmd_stop_all)
    def handler(cmd, sub = nil)
      (sub || cmd)[:run] || (sub ? "#{cmd[:name]}_#{sub[:name]}" : "cmd_#{cmd[:name]}").tr("-", "_")
    end

    def names(list = LIST) = list.flat_map { [_1[:name], *Array(_1[:aliases])] }

    def suggest(word, list = LIST)
      DidYouMean::SpellChecker.new(dictionary: names(list)).correct(word).first
    rescue NameError
      nil
    end

    def key(opt)
      long = opt.find { _1.is_a?(String) && _1.start_with?("--") } or
        raise ArgumentError, "option without a long switch: #{opt.inspect}"
      long[/\A--([\w-]+)/, 1].tr("-", "_").to_sym
    end

    def switches(opt) = opt.select { _1.is_a?(String) && _1.start_with?("-") }
    def desc(opt) = opt.reject { !_1.is_a?(String) || _1.start_with?("-") }.join(" ")

    # [min, max] positional count from an args string; max nil = unbounded
    def arity(args)
      toks = args.to_s.split
      min = toks.count { !_1.start_with?("[") }
      max = toks.any? { _1.end_with?("...") || _1.end_with?("...]") } ? nil : toks.size
      [min, max]
    end

    def usage(cmd, sub = nil)
      e = sub || cmd
      opts = Array(e[:opts]).map { "[#{switches(_1).last}]" }
      sub_word = sub ? sub[:name] : (cmd[:subs] && "SUBCOMMAND")
      ["flk", cmd[:name], sub_word, e[:args], *opts].compact.reject(&:empty?).join(" ")
    end

    # ---------- rendering ----------

    def short_help
      out = ["flk: fly.io-style workflow for local Firecracker microVMs", "",
             "Usage: flk COMMAND [SUBCOMMAND] [ARGS] [-a APP] [-H HOST] [--help]", ""]
      GROUPS.each do |g|
        out << g
        LIST.select { _1[:group] == g && !_1[:hidden] }.each do |c|
          head = c[:subs] ? "#{c[:name]} #{c[:subs].reject { _1[:hidden] }.map { _1[:name] }.join('|')}" : [c[:name], c[:args]].compact.join(" ")
          out << (head.size > 30 ? "  #{head}\n  #{' ' * 31}#{c[:summary]}" : format("  %-30s %s", head, c[:summary]))
        end
        out << ""
      end
      out << "Guides: flk help TOPIC"
      TOPICS.each { |t, d| out << format("  %-30s %s", t, d) }
      out << ""
      out << "flk help COMMAND     details for one command (or: flk COMMAND --help)"
      out << "flk help --all       full reference: concepts, config, every command, the guides"
      out << "flk context          what flk sees right now, and what to do next (--all: whole host)"
      out << "State lives in #{ROOT}"
      out.join("\n")
    end

    def command_help(cmd, sub = nil)
      e = sub || cmd
      out = ["Usage: #{usage(cmd, sub)}", "", e[:summary]]
      aliases = Array(e[:aliases])
      out << "Aliases: #{aliases.join(', ')}" if aliases.any?
      out << "Blocks: #{e[:blocks]}" if e[:blocks]
      if !sub && cmd[:subs]
        out << "" << "Subcommands#{" (default: #{cmd[:default_sub]})" if cmd[:default_sub]}:"
        cmd[:subs].each do |s|
          u = usage(cmd, s).delete_prefix("flk #{cmd[:name]} ")
          out << (u.size > 34 ? "  #{u}\n  #{' ' * 35}#{s[:summary]}" : format("  %-34s %s", u, s[:summary]))
        end
      end
      if Array(e[:opts]).any?
        out << "" << "Options:"
        e[:opts].each { |o| out << format("  %-22s %s", switches(o).join(", "), desc(o)) }
      end
      notes = Array(sub ? sub[:notes] : nil) + Array(cmd[:notes])
      if notes.any?
        out << "" << "Notes:"
        notes.each { out << "  - #{_1}" }
      end
      out << "" << "Global: -a, --app APP   act on this app instead of the one in ./flk.toml"
      out << "        -H, --on-host HOST   run it on another flk host over ssh (flk help remote)"
      out.join("\n")
    end

    # Markdown command reference for `flk help --all`.
    def reference_md
      out = []
      GROUPS.each do |g|
        out << "### #{g}" << ""
        LIST.select { _1[:group] == g }.each do |c|
          entries = c[:subs] ? c[:subs].map { [c, _1] } : [[c, nil]]
          out << "#### flk #{c[:name]}" << ""
          out << c[:summary] + (c[:aliases] ? " (aliases: #{c[:aliases].join(', ')})" : "") << "" if c[:subs]
          entries.each do |cmd, sub|
            e = sub || cmd
            out << "- `#{usage(cmd, sub)}`: #{e[:summary]}"
            out << "  - aliases: #{e[:aliases].join(', ')}" if e[:aliases] && sub
            out << "  - aliases: #{cmd[:aliases].join(', ')}" if cmd[:aliases] && !sub
            out << "  - default when no subcommand is given" if sub && cmd[:default_sub] == sub[:name]
            Array(e[:opts]).each { |o| out << "  - `#{switches(o).join(', ')}`: #{desc(o)}" }
            out << "  - **blocks**: #{e[:blocks]}" if e[:blocks]
            Array(sub && sub[:notes]).each { out << "  - #{_1}" }
          end
          Array(c[:notes]).each { out << "- #{_1}" }
          out << ""
        end
      end
      out.join("\n")
    end

    # "`flk status`, ... take --json; `flk config show`, ... always print JSON"
    def json_summary
      flagged, always = [], []
      LIST.each do |c|
        (c[:subs] ? c[:subs].map { [c, _1] } : [[c, nil]]).each do |cmd, sub|
          e = sub || cmd
          next unless e[:json]
          name = "`flk #{[cmd[:name], sub&.dig(:name)].compact.join(' ')}`"
          (desc(Array(e[:opts]).find { switches(_1).include?("--json") }).start_with?("Accepted") ? always : flagged) << name
        end
      end
      "#{flagged.join(', ')} take `--json`; #{always.join(', ')} always print JSON"
    end

    # bash completion from the table: commands, subcommands, options, and
    # live app names (-a) and machine IDs (ID arguments).
    def bash_completion
      cmds = LIST.reject { _1[:hidden] }.flat_map { [_1[:name], *Array(_1[:aliases])] }
      cases = LIST.map do |c|
        subs = Array(c[:subs]).reject { _1[:hidden] }
        sub_cases = subs.map do |s|
          words = Array(s[:opts]).flat_map { switches(_1).map { |w| w.split.first } }
          ids = s[:args].to_s.include?("ID") ? " $(__flk_ids)" : ""
          "        #{s[:name]}) COMPREPLY=($(compgen -W \"#{words.join(' ')}#{ids}\" -- \"$cur\")) ;;"
        end
        words = Array(c[:opts]).flat_map { switches(_1).map { |w| w.split.first } }
        own = c[:args].to_s.include?("ID") ? " $(__flk_ids)" : ""
        own += " #{TOPICS.keys.join(' ')} #{cmds.join(' ')}" if c[:name] == "help"
        own += " bash" if c[:name] == "completion"
        body = if subs.any?
                 <<~SH.chomp
                   if [[ $cword -eq $((cmd_at + 1)) ]]; then
                         COMPREPLY=($(compgen -W "#{subs.map { _1[:name] }.join(' ')} #{words.join(' ')}" -- "$cur"))
                       else
                         case "${words[cmd_at + 1]}" in
                   #{sub_cases.join("
")}
                         esac
                       fi
                 SH
               else
                 %(COMPREPLY=($(compgen -W "#{words.join(' ')}#{own}" -- "$cur")))
               end
        "    #{[c[:name], *Array(c[:aliases])].join('|')})\n      #{body} ;;"
      end
      <<~SH
        # bash completion for flk (generated by `flk completion bash`)
        # IDs of the app named by -a on the line, or the one in this directory
        __flk_ids() {
          local i app=()
          for ((i = 1; i < ${#COMP_WORDS[@]} - 1; i++)); do
            [[ ${COMP_WORDS[i]} == -a || ${COMP_WORDS[i]} == --app ]] && app=(-a "${COMP_WORDS[i + 1]}")
          done
          flk "${app[@]}" machine list --json 2>/dev/null | sed -n 's/.*"id": "\\([0-9a-f]*\\)".*/\\1/p'
        }
        __flk_apps() { flk apps list --json 2>/dev/null | sed -n 's/.*"name": "\\([^"]*\\)".*/\\1/p'; }
        _flk() {
          local cur=${COMP_WORDS[COMP_CWORD]} prev=${COMP_WORDS[COMP_CWORD-1]} cword=$COMP_CWORD
          local words=("${COMP_WORDS[@]}") cmd_at=1
          case $prev in
            -a|--app) COMPREPLY=($(compgen -W "$(__flk_apps)" -- "$cur")); return ;;
            -i|--instance) COMPREPLY=($(compgen -W "$(__flk_ids)" -- "$cur")); return ;;
            --path|--from-dir) COMPREPLY=($(compgen -f -- "$cur")); return ;;
          esac
          while [[ ${words[cmd_at]} == -a || ${words[cmd_at]} == --app || ${words[cmd_at]} == -H || ${words[cmd_at]} == --on-host ]]; do cmd_at=$((cmd_at + 2)); done
          if [[ $cword -eq $cmd_at ]]; then
            COMPREPLY=($(compgen -W "#{cmds.join(' ')} --help --version -a" -- "$cur")); return
          fi
          case "${words[cmd_at]}" in
        #{cases.join("
")}
          esac
        }
        complete -F _flk flk
      SH
    end

    def to_h
      ser = lambda do |e, parent = nil|
        h = { "name" => e[:name], "usage" => parent ? usage(parent, e) : usage(e), "summary" => e[:summary] }
        h["aliases"] = e[:aliases] if e[:aliases]
        h["args"] = e[:args] if e[:args]
        h["options"] = Array(e[:opts]).map { |o| { "switches" => switches(o), "description" => desc(o) } }
        h["json"] = !!e[:json]
        h["blocks"] = e[:blocks] if e[:blocks]
        h["notes"] = e[:notes] if e[:notes]
        if e[:subs]
          h["default_subcommand"] = e[:default_sub]
          h["subcommands"] = e[:subs].map { ser.call(_1, e) }
        end
        h
      end
      {
        "schema" => JSON_SCHEMA, "version" => VERSION, "state_dir" => ROOT,
        "global_options" => GLOBAL_OPTS.map { { "switches" => switches(_1), "description" => desc(_1) } },
        "exit_codes" => EXIT_CODES.transform_keys(&:to_s),
        "commands" => LIST.map { ser.call(_1) },
        # flk.toml keys: { key, table, name, type, default, flk_only, read, doc }
        "config_keys" => ConfigKeys.all,
        # host.toml keys: { name, type (string, number, list, table), settable (by flk config set), min?, max? }
        "host_keys" => Host.keys_info,
        "topics" => TOPICS
      }
    end
  end
end

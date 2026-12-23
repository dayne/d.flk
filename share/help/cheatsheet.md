# flk cheat sheet

What's going on?
  flk context                        this app: machines, ports, what to do next
  flk context --all                  every app on this host
  flk doctor                         host health, each problem with its fix

Run an app (in its directory, with a Dockerfile, flk.toml or fly.toml)
  flk build                          build only: how it boots, as whom, mounts, warnings
  flk launch --no-deploy             write flk.toml if missing, register the app
  flk volumes create data --size 1   one per machine, for [[mounts]] source = "data"
  flk secrets set KEY=VALUE --stage  env vars kept out of flk.toml
  flk deploy                         build, then create or update the machines
  flk status                         machines, IPs, states

Look inside
  flk logs [-i ID] [-n 200] [-f]     app output and boot messages
  flk logs --boot | head -n 100      how the latest boot began, however much came after
  [flk] log_max_mb = N               MB of console.log a machine keeps before rotating (default 10)
  flk check [--all]                  run the [checks] now: does the app still answer? (exit 2: one fails)
  flk check --host                   the host's own checks (flk doctor's), and since when one has failed
  flk console [ID]                   type to the app (server consoles); leave: Ctrl-b d
  flk console --send "say hi"        one line to the app, no attaching (--wait-log REGEX: see the answer)
  flk machine status ID              everything flk knows about a machine

Start and stop
  flk stop|start|restart             every machine of the app; stop stays stopped, also across reboots
  flk machine stop|start|restart ID  one machine
  flk resume                         start everything that should be running
  flk stop-all                       stop everything gracefully; resume brings it back

Reach it
  http://MACHINE_IP:PORT             machine IPs (flk status) work from the host
  [flk] http_port = N                serve [http_service] on host port N (the LAN too)
  [[services.ports]] port = N        same for [[services]]; then: flk ports
  not 127.0.0.1                      use the host's LAN IP, or: flk proxy N [ID]
  [flk] bind = "10.47.11.3"          forward only on that host address (host.toml: bind, address)

Change things
  edit flk.toml, then flk deploy     flk config show: what flk understood
  flk scale count N                  new machines need their own volumes
  flk secrets set|unset ...          restarts machines (unless --stage)
  flk releases rollback [vN]         back to an older release (image + config)
  [checks.NAME] type = ...           log|tcp|http|exec|udp|disk|memory: deploys wait for them; failures roll back
  [checks.NAME] interval = "5m"      also while it runs (flk-check.timer); flk status shows the results
  [deploy] preflight = "CMD"         a host check before the build; non-zero stops the deploy
  [deploy] before_roll = "CMD"       a host check after the build, just before the machines; the same
  [deploy] local_before / local_after  commands where flk deploy is typed, around the whole deploy

Data
  flk volumes backup [NAME]          copy to backup_dir (~/.config/flk/host.toml) or --to DIR
  flk volumes backups                list them; restore NAME [BACKUP] with the machine stopped
  flk volumes verify [NAME]          check the latest backup (e2fsck -n + verify hook), no stop
  flk volumes restore NAME --as NEW  a backup into a new volume (test a restore, no stop)
  flk -a TRIAL volumes restore NAME --from-app APP   APP's backup as a volume of TRIAL (a restore drill)
  flk volumes copy [NAME]            latest backup to backup_copy_to (another disk/host)
  flk volumes move NAME --dir DIR    move a volume's file to another disk (machine stopped)
  flk files ls VOL[:PATH]            files in a volume (--backup B: in a backup); cat VOL:PATH
  flk files cp SRC DST               into/out of a volume, one side VOL:PATH (writes: machine stopped)
  flk ssh mount PATH DIR --user U    a running machine's directory, mounted here (sshfs); ssh unmount DIR
  flk volumes extend NAME --size GB  grow a volume (machine stopped)
  flk machine extend ID --size GB    grow a machine's / (stopped, or --restart); until the next deploy
  [flk] rootfs_extra_mb = N          MB free on / in every deploy (default 512)

Clean up
  flk apps destroy APP --yes         machines, volumes, images (external volume files are kept)
  flk apps prune                     images of apps that are already gone
  flk images prune [--dry-run]       free podman's store, keeping what flk needs (flk disk: how much)
                                     (not podman image prune -a: it takes flk's
                                     images and every base image)

More: flk COMMAND --help, flk help TOPIC (install, first-app, operate,
troubleshoot, dockerfile, host, bugs, uninstall), flk help --all for
everything.

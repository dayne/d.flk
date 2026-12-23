# Running apps day to day

**See what's there.** `flk context --all` lists every app, machine, IP and
port on the host, and what needs attention. In an app directory,
`flk context` and `flk status` cover that app; elsewhere add `-a APP`.

**Ship a change.** Edit code or `flk.toml`, then `flk deploy` from the app
directory. Each deploy is a new release (`flk releases`); machines are
updated one at a time. flk warns about flk.toml keys it doesn't know
(typos like `kill_timout`).

**Health checks and rollback.** With checks in flk.toml, a deploy waits
for each machine to pass them before updating the next:

    [checks.ready]
      type = "log"               # flk's own: a console line (game servers)
      match = "Done \\("
      grace_period = "3m"        # how long it may take (default 60s)
    [checks.port]
      type = "tcp"               # or "http" with path = "/health"
      port = 25565

A machine that fails goes back to its previous release, the new release is
marked failed (`flk releases` says why), and the deploy stops; `--no-rollback`
leaves it there to debug. fly's `[[services.tcp_checks]]`,
`[[services.http_checks]]` and `[[http_service.checks]]` work too.
`flk releases rollback [vN]` goes back to an older release's image and
config (default: the one before; or, when `--no-rollback` left machines on
a failed release, the last good one), as a new release with the same checks.
The last two images are kept; `[flk] keep_releases = N` keeps more.
Older ones go at the end of a deploy, from flk's state dir and from
podman's store, with the app's untagged build images.
Deploys and rollbacks boot the machines they update, stopped ones too.

**Health while running.** `started` only means the VM is alive. To know
whether the app still answers, give its checks an `interval`:

    [checks.port]
      type = "tcp"
      port = 25565
      interval = "5m"            # also try it every 5 minutes while it runs

`flk check` runs an app's checks now (`--all`: every app) and keeps each
result per machine; `flk status` shows them with how long each has been
passing or failing (`checks` in `status --json`), and `flk context` lists
a failing one under Next steps. With the boot units installed
(`sudo {{SRC}}/setup-host.sh`), `flk-check.timer` runs
the checks that have an interval, once a minute at most; a failing check
is tried every minute until it passes. `flk events` gets `check.failed`
when a check that passed stops passing and `check.recovered` when it's
back, once each, so a follower (`flk events -f --json`) can notify.

A check of `type = "disk"` watches room in the machine: with
`path = "/data"`, `max_percent = 90` and an interval it fails, and so
sends its event, when the volume mounted there is 90% full, while there
is still time to grow it (`flk volumes extend`, or `flk machine extend`
for `/`).

A check of `type = "memory"` watches memory in the machine the same
way: it fails when `max_percent` (default 90) of it is in use, and for
one run when the guest's kernel killed a process for memory, naming the
process. A game that grows until it is killed shows up here before
players report it; `[[vm]] memory_mb` is the fix.

**A check that restarts.** By default checks only report. A check with
`on_failure = "restart"` has the timer restart its machine once it has
failed 3 scheduled runs in a row (`failures = N` changes that):

    [checks.answers]
      type = "tcp"
      port = 25565
      interval = "1m"
      on_failure = "restart"     # after 3 failed runs: about 3 minutes
      failures = 3

After 3 restarts that didn't help, flk stops restarting, sends
`check.gave_up` and leaves the machine as it is until the check passes
again. `flk status` shows the count; `flk events` has `check.restart`
for each one. A restart waits while a deploy or a backup is at work,
and `flk check` typed by hand never restarts anything.

**Being told.** `flk config set notify=/path/to/command` names a
command the host runs when something goes wrong or recovers: a check
fails or recovers, a machine is restarted for its check or given up on,
a host check starts or stops warning, the restart policy gives up on a
machine. It gets the event as JSON on stdin (as in `flk events --json`,
plus `host`) and `FLK_EVENT`, `FLK_APP`, `FLK_MACHINE`, `FLK_DETAIL`
and `FLK_HOST` in its environment:

    #!/bin/sh
    # ~/bin/flk-alert: one line to ntfy
    curl -s -d "$FLK_HOST: $FLK_EVENT $FLK_APP $FLK_DETAIL" https://ntfy.example/flk

`flk check --test-notify` runs it now with a sample event (`type`
`notify.test`) and shows what it printed. `notify_events` chooses other
events (`flk config set notify_events=check.*,backup.failed`; `*` is
every event). The command runs on its own, for 60s at most, and never
holds up or fails the flk command that sent the event; its output and
a line for each failure are in `~/.local/share/flk/notify.log`.

The same timer watches the host: every 5 minutes it runs what
`flk doctor` checks (the bridge and units, the port helper, room on the
disks under flk's state and volumes, backups and their copies) and keeps
each result. `flk events --all` gets `host.problem` when one starts to
warn or fail and `host.recovered` when it passes again, once each.
`flk check --host` runs them by hand and shows since when each has been
failing. Some of them have a host setting (`flk config set`):
`memory_reserve_mb` (unset: when set, warn when the machines' memory
plus this much kept for the host itself is more than the host has),
`disk_warn_percent` (90: warn when a disk is that full) and
`backup_warn_days` (unset: when set, warn when a volume that is being
backed up has no backup that recent, which is how a backup job that
silently stopped shows). A job that runs `flk volumes backup
--if-changed` and finds nothing new keeps the check quiet without
copying: the age counts from its last look.

Checks only report: flk never restarts a machine over one. A check that
hasn't passed yet within its `grace_period` after a boot is "starting",
not failed, and machines that are stopped, stopping or paused for a
backup are left alone. A `log` check is a fact of the boot (found once,
it stays passed until the next boot); `tcp`, `http`, `udp` and `exec` are
tried again each time. `flk doctor` warns when checks have an interval
and the timer isn't installed or hasn't run for 5 minutes.

By default volumes aren't rolled back, by a failed deploy or by `releases
rollback`: only the image and config are. That matters when data on the
volume must match the image (game mods or server jars kept on the
volume): an automatic rollback would boot the old image on the new data.
For such upgrades take `flk volumes backup` first and deploy with
`--no-rollback`; to undo, stop the machine, `flk volumes restore NAME`,
then `flk releases rollback`. Or let flk do it: with `[flk.backup]
before_deploy = true` each deploy backs up the volumes while the machine
is stopped for the update, a failed health check puts them back with the
old release, and `flk releases rollback --with-volumes [vN]` restores
them later (after backing up what's there now).

**Logs.** `flk logs` shows the last 50 lines of every machine (`-n 500`
for more, `-i ID` for one, `-f` to follow). Logs rotate at 10MB
(`console.log.1` keeps the previous part) and survive restarts; an app
that writes more than that between restarts sets its own limit with
`[flk] log_max_mb` in flk.toml (applies at the next deploy).
`flk logs --boot` prints everything since the machine last booted, from
flk's `--- flk: booting` line on, so a server that has written for days
still shows how it started: `flk logs --boot | head -n 100`, or
`flk logs --boot | grep -m1 'Server ready'`.

**Talk to the app.** `flk console ID` attaches to its serial console: what
you type goes to the app's stdin (Minecraft: `say hi`, `stop`). Leave with
Ctrl-b d (Ctrl-b Ctrl-b d inside tmux). Ctrl-C there doesn't stop the app.
For one command without attaching: `flk console ID --send "say hi"`; add
`--wait-log "REGEX"` to print the app's answer (scripts and agents too).

**Stop and start.** `flk stop` stops every machine of the app and keeps
them stopped, across reboots too; `flk start` brings them back and
`flk restart` restarts them one at a time. For one machine:
`flk machine stop|start|restart ID` (without an ID it lists the machines).

**Crashes.** When an app crashes or exits non-zero, flk restarts it (1s, 2s,
4s... apart, 10 times in a row at most; `[[restart]]` in flk.toml changes
that, `policy = "never"` turns it off). The log shows each restart. If it
gives up, `flk context` says so: read `flk logs -i ID`, fix, then
`flk machine start ID`. An app that exits cleanly (status 0) stays
stopped but counts as "should be running": `flk resume` starts it again.

**Reboots.** With `flk-machines.service` installed (`flk doctor` checks),
machines stop gracefully at shutdown and come back at boot. Without it:
`sudo {{SRC}}/setup-host.sh`, then `flk resume`. Machines run in flk's
tmux server, which `flk-tmux.service` owns (flk starts it when needed), so
none lives in a login session that shutdown kills first; doctor warns if
one does. Restarting that unit (needrestart does after some apt upgrades)
stops the machines gracefully and starts them again: a short outage, not
a lasting one.

**Secrets and config.** `flk secrets set K=V` restarts running machines;
`--stage` waits for the next deploy or restart. `flk config show` prints the
config flk derived, `flk machine status ID` what a machine runs with.

**More machines.** `flk scale count N`. Each machine needs its own volume
per `[[mounts]]` entry: create them first. Host ports go to the first
running machine; the next takes over when it stops.

**LAN addresses.** Forwarded ports answer on every address the host has,
so a second address (say 10.47.11.3 next to the DHCP one, added with
netplan) works with no flk change. In `~/.config/flk/host.toml`:

    address = "10.47.11.3"   # what flk shows people (hints, ports, context)
    bind    = "10.47.11.3"   # forward ports only there, for every app

or per app, `[flk] bind = "10.47.11.3"` in flk.toml (a list works; `"all"`
undoes a host-wide bind), then `flk deploy`. Host settings apply at the
next `flk ports sync`. Two apps can then use the same port on different
addresses. `bind` needs the port helper from a current
`sudo {{SRC}}/setup-host.sh`; until then flk keeps forwarding on every
address and `flk doctor` says so. doctor also warns about an address
that isn't on this host (expected for a floating one another host holds).

**Big memory (game servers).** `[[vm]] huge_pages = "2M"` backs the
guest's memory with 2M pages from a pool you reserve once (root):
`sudo sysctl -w vm.nr_hugepages=N` plus the same line in `/etc/sysctl.d/`,
N = memory MB / 2 for every such machine. Fewer TLB misses for a big Java
heap, and the memory is never swapped; but it's held even when the VM is
stopped. flk refuses to start a machine without enough free pages and
prints the commands; `flk doctor` shows the pool. Without a pool, the
host-wide alternative is THP `always` (`/sys/kernel/mm/transparent_hugepage/enabled`).

**Disk.** Everything is under `{{ROOT}}`: two release images per app,
volumes (unless created with `--path`), logs. `flk apps prune` removes
images of destroyed apps. Volumes on other disks (`--path`):
put the disk in `/etc/fstab` (without `nofail`) and reboots mount it before
machines start, and stop machines before unmounting it. `flk doctor` warns
if a disk isn't covered, e.g. a `nofail` or network mount: then re-run
`sudo {{SRC}}/setup-host.sh` once.

**Backups.** Set where they go once, in `~/.config/flk/host.toml`:

    backup_dir  = "/data/flk-backups"   # ideally another disk than the volumes
    backup_keep = 7                     # per volume

(or: `flk config set backup_dir=/data/flk-backups backup_keep=7`, which
checks the values; `flk config show --host` prints the file.)

Then `flk volumes backup` copies all of the app's volumes there (sparse:
only used space), checks each copy with e2fsck (which also frees the blocks
of deleted files in the copy, so a backup is as big as what `df` shows in
the machine, not as all the volume ever wrote), and deletes the oldest past
`keep` (one a day or a week can stay longer: "A longer history" below). By default the machine is stopped for the copy and started again
(seconds to minutes of downtime, by size); `[flk.backup]` in flk.toml can
copy while it runs instead, with hooks that make the app save and pause
writing (`flk help --all`, Config). `flk volumes backups` lists them;
`flk volumes restore NAME [BACKUP]` (machine stopped) puts one back and
keeps the replaced image beside it. To test a backup without stopping
anything: `flk volumes verify NAME` (e2fsck read-only, plus the
`[flk.backup] verify` hook if set), or `flk volumes restore NAME --as
NEWNAME`, which copies it into a new volume and leaves everything else as
it is. For a full drill, restore it into a trial app and boot that: `flk
-a TRIAL volumes restore NAME --from-app APP` makes APP's backup a volume
of TRIAL (APP isn't touched; `flk apps destroy TRIAL` removes it again).

**Copies off this disk.** A backup on the same disk as the volume doesn't
survive that disk. Add `backup_copy_to = "/mnt/usb/flk"` (another disk) or
`"user@nas:/srv/flk"` (rsync over ssh, with a key: no password prompts) to
`~/.config/flk/host.toml`, and every `flk volumes backup` then copies the
new backup there too, keeping `backup_copy_keep` (default `backup_keep`) per
volume. `flk volumes copy` sends one by hand (it skips what's already
there), `flk volumes backups` shows where each backup's copy still is
(`--json`: a copy pruned there has `pruned_at`), and
`flk doctor` warns when a volume's newest copy is older than
`backup_copy_warn_days` (8). To restore from a copy, or from any image
file: `flk volumes restore NAME --from FILE` (with `--as NEW` for a new
volume); for an app on another host FILE is on the host you type at and
is sent over (`flk help remote`).

**Files in a volume.** `flk files ls|cat|cp|rm|mkdir|chown` work on a
volume's files without mounting it or root (`VOL:PATH`, e.g.
`flk files cp ./server.properties world:/`). Reading works any time, and
on backups with `--backup`; writing needs the machine stopped and ends
with an e2fsck. Copied-in files get the target directory's owner (or
`--owner UID:GID`), not your host user's.

**A running machine's files, mounted here.** `flk ssh mount` puts a
directory of a running machine on this host, to edit with your own tools
as a user of the machine. Nothing listens in the guest (no sshd, keys or
port): flk starts the image's SFTP server through flk-agent, like
`flk exec`. Once per image, add that program to the Dockerfile and deploy:

    # Ubuntu, Debian
    RUN apt-get update \
     && apt-get install -y --no-install-recommends openssh-sftp-server \
     && rm -rf /var/lib/apt/lists/*
    # Alpine:  RUN apk add --no-cache openssh-sftp-server
    # Fedora:  RUN dnf install -y openssh-server

Once per host, install sshfs (`sudo apt install sshfs`; Arch `sshfs`,
Fedora `fuse-sshfs`). Then:

    flk ssh mount /home/dev ./dev-home --user dev   # PATH in the machine, DIR here
    ls ./dev-home                                   # its files, as yours
    flk ssh mounts                                  # every mount, and its state
    flk ssh unmount ./dev-home

`--user` is who reads and writes in the machine (a name from its
`/etc/passwd`, or a UID; default root); the files show as yours here.
`--read-only` for looking only. DIR is made if missing and must be empty.
The mount comes back by itself after a restart or deploy; while the
machine is stopped, files there fail with I/O errors. Destroying the
machine unmounts it, and a host reboot drops every mount (mount again).
`flk status` lists an app's mounts. It's for editing and copying, not
for a build or a database. A whole app to try it with:
`{{SRC}}/examples/devbox`. `flk files` is the other half: a stopped
machine's volume, without the guest.

**Root disk.** A machine's `/` is a copy of the release image with
`[flk] rootfs_extra_mb` (default 512) of free space, and it's replaced on
every deploy. When it fills up (`flk exec -- df -h /`),
`flk machine extend ID --size GB --restart` grows it in place and keeps
its files until the next deploy; raise `rootfs_extra_mb` and deploy to
have the room every time. See `flk help troubleshoot`, "The machine's
disk is full".

**Volume files.** `flk volumes extend NAME --size GB` grows a volume
(machine stopped), and `flk volumes move NAME --dir DIR` moves its file to
another disk (machine stopped). Backups are full copies on ext4; with the
volumes and `backup_dir` on one XFS (or btrfs) filesystem they're reflinks:
instant, and taking space only as the volume changes, which also makes
`pause` mode and `before_deploy` cheap.

A volume's image only grows: deleting files in the machine frees nothing
on the host. With `discard = true` in the volume's `[[mounts]]` (then
`flk deploy`), `flk volumes trim` has the running machine give the blocks
of deleted files back, and every backup of the running machine does it
first. `du -h` on the image (its path: `flk volumes list --json`) shows
what it takes; `flk help --all`, Config, has the details.

On a schedule, with a systemd user timer (no root;
`loginctl enable-linger $USER` once so it runs while you're logged out):

    # ~/.config/systemd/user/flk-backup-APP.service
    [Service]
    Type=oneshot
    ExecStart={{SRC}}/bin/flk -a APP volumes backup

    # ~/.config/systemd/user/flk-backup-APP.timer
    [Timer]
    OnCalendar=*-*-* 04:00
    Persistent=true
    [Install]
    WantedBy=timers.target

    systemctl --user daemon-reload && systemctl --user enable --now flk-backup-APP.timer

A timer's PATH is not your shell's: it usually has no `~/.local/bin`. A
`[flk.backup]` hook (`pre`, `post`, `verify`, `changed`) that calls `flk`
or another tool of yours then fails there and works by hand; a `changed`
hook that fails this way backs up every time. Give the unit the PATH,
under `[Service]`:

    Environment=PATH=%h/.local/bin:/usr/local/bin:/usr/bin:/bin

or have the hook call flk by its full path. To see what a run printed:
`journalctl --user -u flk-backup-APP.service`.

**Quiet days.** A backup every night of a world nobody touched pushes
older, different backups out of `keep`. Have the job run
`flk -a APP volumes backup --if-changed` instead: it makes no backup when
nothing is new since the newest good one, and says so (`backup.skipped`
in `flk events`). What "new" means:
- no machine is running on the volume (a parked game): its image was
  written since that backup. Nothing to set up.
- a machine is running: flk can't tell, so it asks the app. In flk.toml,
  `[flk.backup] changed = "bin/anyone-played"`: exit 10 for "nothing
  new", anything else backs up (`flk help --all`, Config). Without the
  hook a running machine is always backed up.
Each volume is judged by itself: with no volume named, a kept volume
nobody writes is skipped while the app's running one is backed up.
A skip marks the newest backup as still current, and `flk doctor`'s
backup-age warnings count from that, so they stay quiet through a quiet
month and still show a job that died. If that backup's copy to
`backup_copy_to` is missing, the skipping run makes it.

**A volume that needs no backup.** A cache, or files the app downloads
again, can be left out: `none = ["cache"]` under `[flk.backup]` in
flk.toml. `flk volumes backup` then skips it (naming it still backs it
up), deploys with `before_deploy` don't copy it, doctor doesn't ask
about its age, and `flk volumes list` says it is meant that way, so a
volume without backups is one you chose, not one you forgot.

**A longer history.** `keep` counts backups, not days: three deploys
with `before_deploy` backups in one afternoon push three nights out of
it. To hold on to older days with few files, add tiers beside it, in
flk.toml for one app or in host.toml for all:

    [flk.backup]                  # host.toml: backup_keep = 3,
      keep = 3                    #   backup_keep_daily = 7,
      keep_daily = 7              #   backup_keep_weekly = 4
      keep_weekly = 4

That keeps the newest 3 whatever they are, the newest backup of each of
the last 7 days that have one, and the newest of each of the last 4
weeks that have one: at most 12 files (the newest is in all three). A
day or a week without a backup (a quiet one, with `--if-changed`) uses
no slot, so the history reaches further back, not less far. Days are
this host's days and weeks start on Monday. A backup whose check or
verify failed is never the one a day or week keeps. `flk volumes
backups` then says what each is kept as. The copies at `backup_copy_to`
follow the host's numbers (`backup_copy_keep_daily`,
`backup_copy_keep_weekly`, else the `backup_keep_*` ones), not the
app's. There are no monthly or yearly tiers: copy a backup you want for
good somewhere flk doesn't prune.

Machines deployed before flk had `live` backups write their cache out
lazily (up to 35s): redeploy them, or use `settle = 35` until then.

**Updating flk.** `git -C {{SRC}} pull`, then `flk setup` for a newer
firecracker or kernel. Running machines pick changes up on their next
deploy or restart. When `flk setup` brings another guest kernel it says
so; `flk status` then names the machines that still run the old one,
`flk releases` shows the kernel each release was deployed on, and the
event of the boot that changes kernels says `guest kernel NEW (was
OLD)`. What changed in flk itself is in `{{SRC}}/CHANGELOG.md`.

When something's wrong: flk help troubleshoot

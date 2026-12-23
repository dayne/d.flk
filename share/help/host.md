# Looking after a flk host while apps run

What's safe to do on the host, and what stops machines.

**flk's services.** Three systemd units and a timer, from
`sudo {{SRC}}/setup-host.sh` (without sudo yourself: an admin runs it
with `--user YOU`; `flk doctor` prints the whole command):
- `flk-net.service`: the bridge, the tap pool and the nft rules, by running
  `/usr/local/libexec/flk-net` (a root-owned copy `setup-host.sh` installs,
  never a file in the checkout). Its stop
  removes them (`flk-net down`) from under running machines:
  `flk stop-all` before restarting it, `flk resume` after.
- `flk-tmux.service`: flk's tmux server; every machine runs in it.
  Stopping it stops every machine gracefully; restarting it (needrestart
  does, after some apt upgrades) stops them and starts them again, a short
  outage. Units installed before that: doctor says so, and
  `flk resume` brings the machines back.
- `flk-machines.service`: `flk resume` at boot, `flk stop-all` at
  shutdown. Restarting it does the same: stop all, start all.
  `flk events --all` tells the two apart: `host.started` has `boot`
  (true at a boot), `host.stopping` has `shutdown`.
- `flk-check.timer`: every minute, `flk-check.service` runs
  `flk check --all --due`: the health checks that have an `interval` and
  are due, and every 5 minutes the host's own checks (what `flk doctor`
  checks; `host.problem` and `host.recovered` events when one changes).
  It touches a machine only for a check that asks for it
  (`on_failure = "restart"`); otherwise checks only report. The host's
  `notify` command is told about failures (`flk help operate`).

`flk doctor` checks they're installed and current; after updating flk,
re-run `setup-host.sh` when it says so (it doesn't stop machines).

**Upgrades.** `apt upgrade` is safe; expect a short stop of every machine
if needrestart restarts `flk-tmux.service`. To avoid even that, tell
needrestart to leave flk's units alone: a file in `/etc/needrestart/conf.d/`
with `$nrconf{override_rc}{qr(^flk-)} = 0;` (check with
`sudo needrestart -b -r l`), and restart them in a quiet moment. A host
kernel update needs no flk step: flk's firecracker and guest kernel are
its own downloads (`flk setup`), not the distro's.

**Reboots.** Machines stop gracefully at shutdown and come back at boot
(the services above). `flk stop-all` / `flk resume` do the same by hand.

**Before a reboot: ask the apps.** `flk stop-all --check` stops nothing.
It runs each running app's `[flk] before_host_stop` command and prints
what each said:

    $ flk stop-all --check
    ==> Asking 3 running apps (nothing is stopped)
      ✘ spaceengineers-flk objects: 2 players on
      ✔ minecraft-flk: fine with a stop: nobody on
      - mqtt-flk: not asked (no [flk] before_host_stop in its flk.toml)
    1 app objects to a stop.

Exit 0 means nothing objects, 2 that an app does (`--json` for a
script; `flk -H HOST stop-all --check` for another host). The shutdown
itself never asks: a reboot can't be refused, so check before typing it.

To wait for the apps instead of asking once, add `--wait-hooks TIME`
(`90s`, `10m`, `2h`). flk asks again every 15s and says who objects
whenever that changes:

    flk stop-all --check --wait-hooks 10m && sudo reboot
    flk stop-all --wait-hooks 10m      # wait, then stop the machines

If an app still objects when the time is over, nothing is stopped and
the exit code is 2.

**Suspend instead of stop.** A stop and a boot cost every app its own
start-up (a world loading, a JVM warming). With `[flk] on_host_stop =
"suspend"` in an app's flk.toml (then a deploy), `flk stop-all` writes
its machines' memory to disk and `flk resume` goes on from there: the
app never notices more than a freeze and a clock that jumped. That
covers a reboot, a restart of `flk-tmux.service` by needrestart, and
`flk stop-all --suspend` by hand before maintenance (every machine,
whatever its app says). What to know:
- it needs `memory_mb` of free disk per machine in flk's state dir, and
  a release built by flk 0.11 or later; a machine that can't be
  suspended is stopped the usual way and `stop-all` says why;
- players and other clients are disconnected, as by any network cut,
  and the app must reconnect what it holds itself (Steam, a bridge):
  try an app with `flk machine suspend ID`, wait some minutes, `flk
  machine start ID`, before giving it the key;
- a snapshot is tied to this host and its Firecracker, so `flk setup`
  refuses to run while a machine is suspended (start them first). A
  snapshot that can't be loaded any more leaves its machine suspended:
  `flk resume` and `flk doctor` say so and why (`flk machine start ID
  --cold` boots it from its disks);
- a resumed machine holds its memory file (deleted, still mapped) until
  it next stops; `flk disk` counts it under SNAPSHOTS;
- not for machines with `huge_pages`.

**Things that stop machines.** `flk stop-all` (or suspend them, above), `flk stop`, stopping or
restarting the services above, `tmux -L flk kill-server`, killing
firecracker processes, a reboot without the services, and a `stop`-mode
backup (for the copy only).

**Disk space.**
- `flk disk` shows what flk uses, per app: release images, machine disks,
  volumes, logs, snapshots of suspended machines, backups.
- A deploy needs about twice the image's size free next to flk's release
  images (not in /tmp).
- `flk disk` also shows podman's image store and how much of it
  `flk images prune` would free, and where the state dir, the backup dir
  and `backup_copy_to` live (`--json`: `filesystems`, with free space and
  whether files can be cloned there). `flk doctor` warns once 10GB can be
  freed (`image_store_warn_gb` in host.toml).
- `flk build` and `flk deploy` remove their own app's old build images
  from the store (each `flk build` used to leave the one before it there,
  untagged).
- `flk images prune` frees podman's store of what flk doesn't keep;
  `--dry-run` says what would go and about how much that frees.
  Don't use `podman image prune -a`: it removes flk's kept images (no
  rollback until the next deploy) and every base image (the next build
  downloads them again). To prune the rest of the store:
  `podman image prune -a --filter label!=flk.app`.
- Backups: `backup_dir`, `backup_keep` (with `backup_keep_daily`,
  `backup_keep_weekly`) and `backup_copy_to` in
  `~/.config/flk/host.toml` (`flk config set`); `flk apps prune --backups`
  removes those of destroyed apps.

**Backing up the host.** flk's state dir (`flk context` shows it) and any
external volume files. Machines' `rootfs.ext4` can be skipped: they're
copies of the release images, and start makes a missing one again.

**Where to look.** `flk events` (what happened, `--json`), `flk logs`,
`{{ROOT}}/hooks.log` (the exit hook), `journalctl -u flk-tmux -u
flk-machines -u flk-net`.

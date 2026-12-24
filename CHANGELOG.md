# Changelog

What changed in flk, by version, for someone who runs it or reads its
CLI from a tool. Newest first. The reasons and the decisions behind each
change are in `docs/history.md`; open work is in `TODO.md`.

How versions work:

- `flk version` prints the version (`Flk::VERSION` in `lib/flk/util.rb`).
  `flk context --json` and `flk help --all --json` carry it as `version`.
- The number is `0.MINOR.PATCH`. A release that adds a command, an
  option, a flk.toml key or a JSON field raises MINOR. A release with
  only fixes raises PATCH.
- The CLI and its JSON only grow. A rename, a removal or a type change
  would be listed under "Changed", and would also raise `"schema"` in
  the JSON.
- Work merged to main since the last release is under "Unreleased". A
  release moves it under a new version heading, sets `Flk::VERSION` and
  gets the tag `vX.Y.Z`.
- "On the host" lists what to run once after updating. A change to the
  guest (flk's init or agent) reaches a machine at its next deploy.

Versions 0.1.0 to 0.5.0 were named afterwards, on 2026-11-21, from
`docs/history.md` and the git log. flk reported 0.1.0 the whole time,
so the commit named in each heading is what identifies them.

## Unreleased

## 0.25.1 (2026-12-23)

Fixed:

- A `type = "memory"` check needed `cat` in the image: on one without
  it the deploy failed with "cat: not found in the machine". flk-agent
  now reads `/proc` itself (releases deployed from now on; an older
  release still uses `cat`, and the failure says to redeploy).
- "1 failed runs" in `flk status` and in the `check.restart` event of a
  check with `failures = 1`.
- `flk context` after a check gave up: the step now says that flk
  restarted the machine 3 times and stopped restarting it.

## 0.25.0 (2026-12-23)

Added:

- A check of `type = "memory"` (`max_percent`, default 90): fails when
  that much of the machine's memory is in use, and for one run when the
  guest's kernel killed a process for memory since the last look,
  naming the process. Measured in the guest through flk-agent; works
  with `interval`, `on_failure` and the notify command like any check.
- `machine.restart_loop`: an event when the restart policy brought a
  machine back 3 times within an hour (the policy goes on restarting
  it; its own count starts over after 10 minutes up, so such a machine
  never reached `machine.gave_up`). Sent once per loop and to the
  notify command by default. While it lasts, a machine's JSON (`status`,
  `machine list`, `context`) has `restart_loop: {at, restarts,
  window_secs}` (null otherwise) and `flk context` names it.

## 0.24.0 (2026-12-22)

Added:

- `flk apps list --peers` and `flk context --all --peers`: this host's
  apps and those of every peer it knows (`flk peers`), each asked over
  ssh at once. `apps list --peers --json` adds `host` to each row (the
  name `-H` takes here). `context --all --peers --json` adds `peers`:
  `[{name, reachable, why, context}]`, `context` being that host's own
  `context --all --json`, and `host` on every app. A peer that can't be
  asked is named with the reason and the others are still shown (`apps
  list --peers` then exits 1). Without `--peers` nothing changed.

## 0.23.0 (2026-12-22)

Added:

- `[flk.backup] none = ["VOLUME"]` in flk.toml: volumes that are meant
  to have no backups (a cache, files that can be downloaded again).
  `flk volumes backup` without names leaves them out and says so,
  `before_deploy` doesn't copy them, and doctor's `backup_age` and
  `backup_copies` checks pass them by. `flk volumes list` marks them;
  `--json` there and the volumes of `flk context --json` have
  `no_backup: true`. Naming one (`flk volumes backup NAME`) still backs
  it up; its old backups are kept. Read from the flk.toml as it is, no
  deploy needed.

## 0.22.0 (2026-12-22)

Added:

- A check can restart its machine: `on_failure = "restart"` on a check
  with an `interval`, and `failures = N` (default 3). The scheduled
  run (`flk-check.timer`) restarts the machine once the check has
  failed that many runs in a row, at most 3 times; then it sends
  `check.gave_up` and leaves the machine running until the check
  passes again. `flk check` typed by hand restarts nothing. New
  events `check.restart` and `check.gave_up`; `machine.stopped` and
  `machine.started` carry reason `check`. A check with the key has
  `on_failure`, `failures`, `failed_runs`, `restarts` and `gave_up` in
  `status --json`, and a row of `check --json` may have `action`.
- A notify command for the host: `flk config set notify=CMD` runs CMD
  when a check fails or recovers, a machine is restarted for its check
  or given up on, a host check starts or stops warning, or the restart
  policy gives up on a machine. The event is JSON on stdin (with
  `host`), and `FLK_EVENT`, `FLK_APP`, `FLK_MACHINE`, `FLK_DETAIL`,
  `FLK_HOST` are set. `notify_events` chooses other events;
  `flk check --test-notify` tries the command. Its output is in
  `notify.log` in flk's state dir.

## 0.21.0 (2026-12-22)

Added:

- `flk stop-all --wait-hooks TIME` (`90s`, `10m`, `2h`): asks each
  running app's `[flk] before_host_stop` again every 15s until none
  objects, then stops the machines; with `--check` it only waits
  (`flk stop-all --check --wait-hooks 10m && sudo reboot`). If an app
  still objects after TIME, nothing is stopped and the exit code is 2
  (spaceengineers #10).

## 0.20.0 (2026-12-22)

Added:

- `flk volumes restore NAME --from FILE`: restore an ext4 image from
  anywhere (a copy at `backup_copy_to`, a backup made on another
  host), over the volume or with `--as NEW` as a new one. FILE is
  copied, its journal is replayed if needed, and an image e2fsck can't
  repair is refused before the volume changes. For an app on another
  host (`[flk] host`, `-H`) FILE is on the host the command is typed
  at and crosses over ssh, sparse (the last part of R4). Both hosts
  need this version.

Fixed:

- A check of an image whose name doesn't end in `.ext4` (a `--path`
  volume) could write e2fsck's output over the image; the log now
  always goes beside it.

## 0.19.0 (2026-12-22)

Added:

- `flk volumes backups --all`: every app's backups in one call, and
  `--latest`: only each volume's newest (asked by mud's host session
  and lazyflk). `flk volumes backups --all --latest --json` is 0.17s
  on mud where one call per app was 0.17s each. Every row of
  `volumes backups --json` now has `app`.

## 0.18.1 (2026-12-22)

Fixed:

- `flk doctor` (and so `flk context` with host checks, and the check
  timer's host checks) takes about a quarter of the CPU time: 0.34s
  where it took 1.4s on mud (asked by mud's host session; a doctor
  every 5 minutes was a blip the game machines felt). `podman info` is
  asked once and its answer kept in the state dir (`short-names.json`)
  until podman or a registries file changes; destroyed apps' images
  come from one `podman images` call, not one per app; the boot unit
  is asked once. The output is unchanged.

## 0.18.0 (2026-12-22)

Added:

- A host setting, `memory_reserve_mb`: memory kept for the host itself,
  for a host that is also somebody's desk (asked by nexus). `flk doctor`
  and the host checks warn (`memory`) when the memory of the machines
  that run or should, plus the reserve, is more than the host has; a
  deploy or `flk machine start` that would pass it prints a note and
  goes on. Nothing is refused. `memory` in `flk doctor --json` has
  `reserve_mb` (null when unset). Unset, nothing changes. Set it with
  `flk config set memory_reserve_mb=MB`.

## 0.17.0 (2026-12-22)

Added:

- `flk stop-all --check [--json]`: a check before a planned stop or
  reboot of the host, which stops nothing (spaceengineers #10). It runs
  the new flk.toml key `[flk] before_host_stop = "CMD"` of every app
  with a running machine (on the host, in the app's directory, with
  `FLK_APP` and `FLK_MACHINES`, 60s at most) and prints what each said.
  A command that exits non-zero objects, and its last line is the
  reason. Exit 0 when nothing objects, 2 when an app does. JSON: `[{
  app, machines, command, ok, detail }]`, `ok` null for an app without
  the key. `config show` has `before_host_stop`. The stop-all of a
  shutdown asks nobody. (`flk help host`.)
- `--delete-ignored` on `launch`, `deploy` and `build`, for an app on
  another host: removes from the peer's copy of the app's directory
  what `.flkignore` names, and says what it removed (spaceengineers
  #4). Without it, ignored paths on the peer stay as before.
- Before copying more than 1GB of an app's directory to another host,
  flk says how much and where most of it is. (One more ssh connection
  per send, to measure.)

## 0.16.1 (2026-12-22)

Fixed:

- `flk exec -- CMD -h ...` for an app on another host runs CMD there
  (spaceengineers #7). The command's own `-h` or `--help` was taken for
  flk's, which is answered on this host: "app not found". The same for
  `--all` and `--host` in the command, and without the `--`.

## 0.16.0 (2026-12-22)

Added:

- `flk files cp` for an app on another host (`[flk] host`, `-H`) takes
  its local side from the host it is typed at (spaceengineers #5): `flk
  files cp ./file VOL:/dir/` sends this host's file into the volume on
  the peer, `flk files cp VOL:/dir ./here` brings it back, `--backup`
  and `--owner` as on one host. It reaches a stopped machine's volume
  from the desk. Until now both sides were read on the peer. Both hosts
  need this version. (`flk help remote`.)

Fixed:

- `flk logs -f` follows the app's machines, not the log files it found
  when it started (spaceengineers #8): a machine made while it runs is
  followed from its first line, a destroyed one is dropped, and with no
  machine left it waits for the next. It ends with an error (exit 1)
  when the app is destroyed, or with `-i ID` when that machine is. For
  a tool that reads the stream: the first output of a new machine comes
  after an empty line and a `==> FILE <==` line, as tail prints between
  files; an app with several machines had those already. A follower on
  another host gets this when that host is updated.
- A restore leftover's `at` (`volumes list --json`, `flk disk --json`)
  is the time in the file's name. On a host not on UTC it was off by
  the host's offset, and `volumes restore NAME --discard-previous`
  could say "kept since -1d ago" (reported by lazyflk).

## 0.15.0 (2026-12-21)

Added:

- A boot of the host can be told from a restart of flk's units (asked
  by lazyflk). Two new events, both with `app` null: `host.started`
  when a unit runs `flk resume`, with `boot` (`true` at a boot, `false`
  at a restart of the units), `booted_at` and `machines`; and
  `host.stopping` when a unit runs `flk stop-all`, with `shutdown`
  (`true` when the host is going down) and `machines`. The machine
  events after them keep `reason: "host"`. A resume or stop-all by hand
  sends neither. No change to the units: nothing to run on the host.
  The first `host.started` on a host has no `boot`, because flk had no
  record to compare with yet.
- `host.booted_at` in `flk context --json` and `flk context --all
  --json` (also with `--no-host`): when the host booted.

## 0.14.0 (2026-12-21)

Disk space you can see and free (asked by nexus's agent, lazyflk and
spaceengineers #9).

Added:

- `flk disk` shows the container engine's image store and what
  `flk images prune` would free of it. `--json`: `engine_store`
  (`engine`, `path`, `bytes`, `images`, `freeable_bytes`,
  `freeable_images`, `estimate`, `prune`, `at`).
- `flk disk --json`: `filesystems`, for `state_dir`, `backup_dir` and
  `backup_copy_to`: `path`, `device`, `fstype`, `free_bytes`, `reflink`
  (a remote copy destination: `path` and `remote`).
- `flk doctor`: check `image_store`, a warning once `flk images prune`
  would free 10GB. Host setting `image_store_warn_gb` changes that. It
  works from figures up to an hour old (`flk disk` refreshes them), so
  doctor stays quick.
- `flk images prune --dry-run` says about how much would be freed, and
  `--json` (with or without `--dry-run`) gives `tags`, `images` (`id`,
  `bytes`, `names`, `dangling`), `build_dirs`, `bytes`, `estimate`
  (`layers`: shared layers not counted; `sizes`: whole image sizes, an
  upper bound) and `dry_run`.
- The images `flk volumes restore` keeps aside can be seen and deleted:
  `flk volumes list` names them (`--json`: `restore_leftovers` on the
  volume, with `path`, `bytes`, `at`), `flk disk --json` counts them per
  app (`restore_leftovers`), and `flk volumes restore NAME
  --discard-previous` deletes them (it restores nothing). Event
  `volume.restore_leftovers_deleted`.
- `flk apps prune --dry-run` (what would go, with sizes) and `--only
  APP[,APP]` (only what those destroyed apps left).

Changed:

- `flk build` and `flk deploy` remove their app's old build images from
  the engine's store. Each `flk build` moves the tag `APP:build` to its
  new image and used to leave the one before untagged there, until
  someone ran `flk images prune` (63GB on one host). Only untagged
  images carrying the app's `flk.app` label go; other apps' images, base
  images and build caches stay. A removal that fails only warns.

## 0.13.1 (2026-12-21)

Fixed:

- The first copy of a volume to a remote `backup_copy_to` (HOST:DIR) no
  longer depends on how the far side words a missing directory. Behind a
  restricted ssh key (`rrsync`) that arrives as a protocol error, which
  flk only understood because the text still held "No such file or
  directory". Now, when no backup of the volume has a copy there on
  record, a listing that fails means "nothing there yet" and the copy
  goes on (a host that can't be reached fails at the copy, as before).
  With copies on record, a failed listing is still an error.

## 0.13.0 (2026-12-21)

Added:

- `[[mounts]] discard = true` (flk only): the volume's drive takes
  discards, so a volume's image on the host can shrink again to what the
  volume holds. Off by default. Needs Firecracker 1.17 or newer; a
  machine with the key isn't started on an older one, with a message that
  says so. (spaceengineers #6, part 2)
- `flk volumes trim [ID|NAME...] [--json]`: has the running machine give
  the blocks of deleted files back to the host, for volumes mounted with
  `discard`. `--json`: `volume`, `machine`, `trimmed_bytes`,
  `freed_bytes`, `bytes_used`, `seconds`.
- `flk volumes backup` trims such a volume of a running machine just
  before it copies it. The backup's row (`flk volumes backups --json`)
  and the `backup.succeeded` event get `trimmed_bytes`. A trim that fails
  only warns; the backup goes on.

On the host:

- Nothing to run. The trim is done by flk's agent in the machine, which
  a machine gets at its next `flk deploy`: add `discard = true` and
  deploy once.

## 0.12.1 (2026-12-21)

Fixed:

- `flk volumes backup --if-changed` with several volumes decides for each
  one by itself. Before, one changed volume meant a backup of all of
  them, so an app's kept, unattached volumes were copied again every
  time its running one had changed. Now a volume no machine is running
  on, whose image wasn't written since its newest good backup, is
  skipped (`backup.skipped`, `checked_at`) while the others are backed
  up; the `[flk.backup] changed` hook is asked only about the others
  (`FLK_VOLUMES`). (spaceengineers #11)

## 0.12.0 (2026-12-21)

Backups: as big as what the volume holds, and on XFS or btrfs the
machine waits only for a reflink.

### Added

- `window_seconds` in a backup's row (`flk volumes backups --json`) and
  `window_secs` in `backup.succeeded`: how long the machine was
  stopped, paused or (live) being copied. `seconds` and `secs` stay
  the whole backup.
- `flk doctor` warns when there are backups and `backup_copy_to`
  isn't set: every backup is then on this machine only. It names the
  volumes whose backups share the volume's own filesystem. A host
  that watches its checks (`flk check --host`) gets one
  `host.problem` for it.

### Changed

- A backup of a volume on XFS or btrfs to a backup dir on another
  filesystem stops or pauses the machine only for a reflink beside
  the volume (`VOLUME.ext4.backup-snap`, no time whatever the size);
  the copy to the backup dir is made from that once the machine runs
  again, then it is deleted. Before, the machine waited for the whole
  copy. A live backup is taken the same way, so it is the volume at
  one moment. Nothing changes where the volume's filesystem has no
  reflinks (ext4), or where the backup dir shares it.
- A backup takes what the volume's filesystem holds, not every block
  the volume ever wrote: the check of the copy (`e2fsck`) now frees
  the blocks of deleted files in it. A server that rewrites its save
  filled its volume's image within days, and each backup was that
  size. `--no-check` leaves the copy as the image is. The volume
  itself is not changed, and not smaller.

## 0.11.1 (2026-12-12)

### Fixed

- `flk stop-all` gave some machines' `machine.stopped` (or
  `machine.suspended`) event the reason `stop` instead of `stop-all` or
  `host`, mostly the machine that took longest to stop. Each event has
  the right reason now.

## 0.11.0 (2026-12-09)

Machine snapshots: a machine suspended to disk goes on in under a
second, by hand or when the host stops.

### Added

- Machine snapshots: `flk machine suspend ID` writes a running
  machine's memory to disk and ends its process; `flk machine start ID`
  loads it and the guest goes on where it was paused, in under a second,
  with its clock set. `--cold` on start drops the snapshot and boots.
  A snapshot is never dropped quietly: `machine stop`, `deploy`,
  `secrets set` and `machine destroy` resume a suspended machine first
  and stop it gracefully, its volumes and root disk can't be written,
  and a snapshot that can't be loaded makes `start` refuse and say why.
  Not for `huge_pages`. `flk help --all`, Mental model.
- `flk disk` has a SNAPSHOTS column (`snapshots` per app and in
  `totals` with `--json`): the memory of suspended machines, and what a
  resumed machine still holds of it until it stops. It is part of the
  app's total. `flk doctor` warns about a suspended machine whose
  snapshot can't be loaded (`snapshot:ID`), and `flk setup` refuses to
  run while a machine is suspended: a new Firecracker couldn't load its
  snapshot. `flk check` says "suspended" for such a machine's checks.
- `[flk] on_host_stop = "suspend"`: `flk stop-all` (the host shutting
  down, flk's units restarted) suspends the app's machines and `flk
  resume` goes on from the snapshots. `flk stop-all --suspend` does it
  for every machine once. A machine that can't be suspended is stopped
  as before. `flk help host`, "Suspend instead of stop".
- JSON: a machine's `state` and `desired_state` can be `suspended`;
  machines have `snapshot` (`{ at, bytes, apparent_bytes, fits, why }`
  or null) and `resumed_at`. Events: `machine.suspended` (`reason`,
  `secs`, `bytes`), `machine.resume_failed`, and `machine.resumed` with
  `from: "snapshot"` and `away_secs`. Backups of a suspended machine's
  volume have `mode` `suspended`. Tools that treat every state other
  than `started` as "stopped" need no change; ones that list the states
  do.

### On the host

- Apps get the agent that snapshots need at their next deploy. Until
  then `flk machine suspend` refuses for them and `stop-all` stops them
  as before.

## 0.10.0 (2026-12-08)

Backups kept by day and week beside the newest ones; a follower of
events is told where its history ends. Nothing to run on the host.

### Added

- Backups kept by day and week, beside the newest N: `[flk.backup]
  keep_daily = N` and `keep_weekly = N` in flk.toml, `backup_keep_daily`
  and `backup_keep_weekly` in host.toml, `--keep-daily N` and
  `--keep-weekly N` on `flk volumes backup`. Beside the newest `keep`,
  the newest good backup of each of the last N days, and weeks, that
  have one stays; a day or week without a backup uses no slot. Unset
  (0), nothing changes. Copies at `backup_copy_to` have
  `backup_copy_keep_daily` and `backup_copy_keep_weekly` (default: the
  `backup_keep_*` ones) and the same options on `flk volumes copy`.
  `flk help operate`, "A longer history".
- `flk events --follow --json` prints one line that is no event,
  `{ "at", "type": "follow.live" }`, between the history it starts with
  (`--since`, `-n`) and the first new event, also when there is no
  history. A reader that follows with `--since` can tell the backlog
  from what happens now without comparing clocks. Readers that skip
  types they don't know need no change; one that doesn't must skip this
  one (asked by gamebus).
- `flk volumes backups --json`: each backup has `kept_as`, a list of
  `last`, `daily`, `weekly` (empty: it goes at the next backup). The
  table shows it as a column when a tier is set.

### Fixed

- A backup whose record (`.json`) is missing showed a `created_at`
  that was off by the host's distance from UTC.

## 0.9.0 (2026-12-05)

Installing for a user without sudo, in one launch each for the user and
the admin; hooks around a deploy; backups that skip quiet days; events
that tools can read without parsing sentences.

### Added

- `install.sh`: one run from a clean system to "ready", as the user who
  will use flk. It lists the steps and asks before doing them. For the
  two that need root it runs `sudo setup-host.sh --user YOU` when you
  have sudo; when you don't, it prints that command for an admin and
  waits, then carries on by itself once they have run it (`--no-wait`:
  stop instead). The rest is `flk setup --fix`. A shell opened before
  you were added to the kvm group is handled (`sg kvm`), so no log-out
  in the middle. Only `--yes` answers its questions; without a terminal
  it changes nothing unasked.
- `setup-host.sh` says who it is for and what it will change before it
  changes anything, in words for an admin who doesn't know flk:
  - `--user NAME`: the user flk is set up for (default: whoever ran
    sudo). Root itself, a name that doesn't exist, and a host already
    set up for someone else are refused.
  - `--plan`: only show the plan; needs no root, so the user can send
    it to the admin.
  - At a terminal it asks before each part that has something to do
    (KVM access; the root-owned scripts and the sudo rule; the network;
    the units). A no stops there. `--yes` asks nothing, and without a
    terminal it behaves as before.
  - The systemd units are part of a plain run now (`--install-service`
    still works and means the same); `--no-service` leaves them out.
  - It installs the packages flk needs that are missing (part 1 of the
    plan, with the exact commands), so there is no separate install
    step. `--packages-only` does just that. Go and sshfs are optional:
    asked about at a terminal (default no), or `--with go,sshfs`.
- At its end `setup-host.sh` checks its own work as root (the ufw route
  rules, firewalld's zone, Docker's `DOCKER-USER` rules, the sudo rule),
  prints the results, and keeps them in `/etc/flk/setup.json`
  (root-owned, readable by all; `--uninstall` removes it). A check that
  fails makes the run fail. `flk-sanity.sh` reads the record where it
  can't look itself, so a user without sudo no longer gets firewall
  warnings that never go away; `flk doctor --json` has it as `setup`:
  `{ user, at, version, checks }`, null before the first such run.
- Root fixes are worded for who reads them, with whole paths and the
  user's name: `sudo /path/setup-host.sh --user NAME`, or, for a user
  without sudo (not in sudo, wheel or admin), "ask an admin to run:
  sudo ...". In `flk doctor`, `flk-sanity.sh` and flk's errors.
  `flk doctor --json`: `needs_root` on each check. `flk-sanity.sh` no
  longer makes every missing package a step of its own: the host setup,
  which installs them, is the one step.
- One list of the commands flk needs and their package per distro,
  `share/packages.tsv`, read by `flk-sanity.sh`, `setup-host.sh`, `flk
  setup` and `flk doctor`. Doctor's fix for a missing command is now the
  install command for this distro (`sudo apt install -y tmux`).
- `[deploy] before_roll = "CMD"`: a host command `flk deploy` runs once
  the image is built, just before it touches the first machine (env
  `FLK_APP`, `FLK_RELEASE`, `FLK_IMAGE`). A non-zero exit stops the
  deploy with machines unchanged and no release; the image is kept, so
  the next deploy's build comes from the cache. `flk deploy
  --no-before-roll` skips it; `flk config show` has `before_roll`
  (spaceengineers #3).
- `[deploy] local_before = "CMD"` and `local_after = "CMD"`: commands
  run on the host where `flk deploy` is typed, around the whole deploy,
  also when the app runs on another host. `local_before` failing stops
  the deploy before anything is sent or built; `local_after` runs
  however it ended, with `FLK_DEPLOY_RESULT` = `succeeded` or `failed`
  (also `FLK_APP`, `FLK_DEPLOY_HOST`, `FLK_RELEASE`).
  `flk deploy --no-local-hooks` skips them; `flk config show` has both
  (gamebus #5).
- A deploy stopped by Ctrl-C or TERM during the roll sends a
  `deploy.failed` event ("interrupted during the roll ...", with where
  each machine was left), so a `deploy.started` always gets its end.
  `flk help remote` says what a deploy sent to another host does when
  the flk that sent it goes away.
- `flk volumes backup --if-changed`, for scheduled jobs: no backup is
  made when nothing is new since the newest good one. With no machine
  running that is decided from the volume's image; for a running
  machine the app says, with `[flk.backup] changed = "CMD"` (exit 10:
  nothing new). A skip sends a `backup.skipped` event, sets `checked_at`
  on that backup (`volumes backups --json`; "current ... ago" in the
  list), and makes its copy to `backup_copy_to` if that is missing.
  `flk doctor`'s backup-age and backup-copy warnings count from
  `checked_at`, so a job that skips quiet days doesn't trip them and a
  job that died still does (gamebus #4, minecraft #11, valheim #7).
- `flk -a TRIAL volumes restore NAME [BACKUP] --from-app APP`: another
  app's backup becomes a new volume of this app (named NAME, or `--as
  NEW`), inside flk's state, so `flk apps destroy TRIAL` removes it. APP
  isn't touched and may be an app that's gone. For a restore drill in a
  trial app, with no file outside flk (spaceengineers #2). The volume
  records `restored_from_app` (`flk volumes list --json`).
- Events carry their facts as keys beside `detail` (`flk events
  --json`), so tools needn't parse the sentence: `backup.succeeded` has
  `volume`, `file`, `mode`, `fsck`, `verify`, `secs`, `bytes`, `reason`;
  `backup.failed` has `volume` and `step`; `backup.skipped`,
  `backup.copied` and `backup.copy_failed` have theirs (gamebus #1;
  `flk help --all`, Events).
- A stop says why: `machine.stopped` and the start-side events after it
  (`machine.started`, `machine.updated`, `machine.rolled_back`,
  `machine.restarted`, `machine.paused`, `machine.resumed`) have
  `reason`: `stop`, `start`, `restart`, `deploy`, `rollback`, `backup`,
  `stop-all`, `resume`, `host` (flk's units: shutdown, boot), `policy`,
  `secrets`, `extend`, `destroy` (gamebus #2).
- `-H PEER` commands notice a host that is gone: flk's ssh uses
  `ServerAliveInterval=15` and `ServerAliveCountMax=3`, so `logs -f` and
  `events -f` end with an error within about a minute. A flk that is
  killed (TERM, HUP) ends its ssh child first (gamebus #3).
- `FLK_SSH` is a supported setting, not only a test hook: the ssh
  command for `-H` and `[flk] host`, split as a shell would, so it can
  carry options such as a shared connection (`ControlMaster`). rsync
  uses it too; flk's own options come after it (gamebus #6; `flk help
  remote`). No behavior changed.
- `flk doctor` shows the host's memory: total, available, and how much
  the machines are set to use. In `flk doctor --json` it is `memory`:
  `{ total_mb, available_mb, machines_mb, running_mb }` (spaceengineers
  #1). `flk -H PEER doctor` answers "is there room on that host".
- Durations in flk.toml (`interval`, `grace_period`, `timeout`,
  `kill_timeout`) take hours and combined forms: `"1h"`, `"1h30m"`.
  The error for one that can't be read names the forms (enshrouded #6).
- `flk help --all --json` has `host_keys`: every `host.toml` key with its
  `type` (string, number, list, table), whether `flk config set` can
  write it (`settable`), and `min`/`max` where there is a range.
  `config set peers=...` and `config unset peers` now say that `[peers]`
  is a table to edit in the file (before: a value the settings then
  refused), and the "Known keys" in their help no longer list it.
  `flk help check` names the values of `changed` for app checks and for
  host rows (asked by lazyflk).

### Fixed

- A deploy stopped by a signal during its build (TERM: the flk on
  another host that sent it was killed, or a service manager) left the
  build running until its current step wrote something. The build stops
  with it now.
- `flk-net.service` ran the checkout's `setup-host.sh` as root at
  every boot (and that run copied the checkout's port helper into
  place), so whoever could edit the checkout could become root. The
  networking is now `libexec/flk-net`; `setup-host.sh` installs a
  root-owned copy, `/usr/local/libexec/flk-net`, with the settings
  written in, and the unit runs that. `flk doctor` warns while a host's
  unit still runs a checkout's script, and when the installed copy isn't
  this flk's. `FLK_UPLINK` given to `setup-host.sh` is now kept for
  boots too.

### On the host

- Once, on every host: `sudo CHECKOUT/setup-host.sh --user YOU` (safe
  with machines running; port forwards drop for a moment). It replaces
  the boot unit that ran the checkout's script as root with a
  root-owned copy, and writes root's record. Until then the old unit
  keeps working as before, and `flk doctor` shows a warning under "boot
  service". An admin can read what it will change first, without root:
  `CHECKOUT/setup-host.sh --plan --user YOU`.
- Backup jobs that should skip quiet days: add `--if-changed` to their
  `flk volumes backup` line (`flk help operate`, "Quiet days").

## 0.8.0 (2026-11-25)

An app written on one host and run on another, over ssh.

### Added

- `[flk] host = "NAME"` in flk.toml: the app runs on that flk host. From
  another host, the commands about the app (`status`, `logs`, `deploy`,
  `secrets`, `volumes`...) are sent there over ssh; on that host the key
  changes nothing. `flk help remote` is the guide.
- `-H HOST` (`--on-host HOST`) and `FLK_HOST`: run any command on another
  flk host. `local` means this one, whatever flk.toml says.
- `flk launch`, `flk deploy` and `flk build` for an app on another host
  first send the directory holding flk.toml (not `.git`, nor what
  `.flkignore` lists) into `src/APP/` of that host's state dir, then
  build and deploy there.
- Releases record where they were sent from: `origin: {host, path,
  commit, dirty}` in `flk releases --json`, and a FROM column in `flk
  releases` for apps that have one.
- `flk peers [--json]`: the other flk hosts this one knows, each asked
  for its version, name and machine subnet.
- `flk version --json`: `{schema, version, host, root, subnet}`.
- host.toml: `name` (this host's name among flk hosts; default the
  hostname) and `[peers]` (`name = "ssh destination"`).
- Environment: `FLK_HOST`, `FLK_SSH`, `FLK_REMOTE_FLK`.
- `flk apps destroy` also removes the directory another host sent for
  the app.

### On the host

- Both hosts need this version for a deploy from one to the other; `flk
  peers` shows each one's. Nothing to install: it uses ssh and rsync.

## 0.7.0 (2026-11-24)

The guest kernel on record, checks of the host on a schedule, and a
check for a disk filling up in a machine.

### Added

- Each release and each boot records the guest kernel: `kernel:
  {version, sha256}` in `flk releases --json` and per machine in
  `flk status --json`. `flk releases` has a KERNEL column.
- `flk setup` says when it replaced the guest kernel, and `flk status`
  names the machines that still run the old one.
- The events of a boot carry `kernel`, and their `detail` says when the
  machine booted another kernel than before.
- `flk doctor --json` has `kernel`, and `flk context --json` has
  `flk.kernel`: the kernel machines boot from now on.
- Host checks on a schedule: `flk-check.timer` now also runs what
  `flk doctor` checks, every 5 minutes, and `flk check --host` runs them
  by hand. Events `host.problem` and `host.recovered` say when one
  changes; their `app` is null.
- `flk doctor --json`: every check has an `id` that stays the same
  while its label changes.
- Checks of `type = "disk"`: `path` and `max_percent` (default 90). The
  check fails when the filesystem under that directory in the machine
  is that full, and says how full. With an `interval` it warns before a
  volume or root disk fills up.
- Two doctor checks: room on the disks under flk's state and volumes
  (host setting `disk_warn_percent`, default 90), and, with the host
  setting `backup_warn_days`, a backed-up volume with no recent backup.

### Fixed

- `flk doctor` warned that machines weren't in a flk service when a
  machine ran on another tmux socket (the test suite's).

### On the host

- Nothing to run where `flk-check.timer` is installed: its next run
  includes the host checks.

## 0.6.0 (2026-11-21)

Health while running, and a machine's log since its boot.

### Added

- `[checks.NAME] interval = "5m"`: a check with an interval is tried
  again while the machine runs, not only at a deploy.
- `flk check [-i ID] [--all] [--due] [--json]` runs an app's checks now.
  It exits 2 when a check fails.
- `flk status` has a Checks table, and `flk status --json` and
  `flk machine list --json` have `checks` per machine:
  `{NAME: {type, interval, ok, at, since, detail}}`.
- Events: `check.recovered` is new. `check.failed` and `check.passed`
  now also come from `flk check`.
- `flk context` lists a failing check as a problem. `flk doctor` warns
  when checks have an interval and nothing runs them.
- `flk-check.timer` and `flk-check.service`: systemd runs the due checks
  every minute.
- `flk logs --boot [-n N]`: a machine's log from its latest boot on,
  from `console.log.1` too when the boot began before the last rotation.
- `[flk] log_max_mb = N`: an app's own size limit for `console.log`
  (default: the host's `FLK_LOG_MAX_MB`, 10).
- `CHANGELOG.md`, and version numbers that change.

### Fixed

- The guest's init sometimes logged `app exited with status 0` for an
  app that failed right at its start (1 boot in 60 on the reference
  host), so `[[restart]] policy = "on-failure"` could leave a crashed
  app stopped.
- A `log` check or `flk console --wait-log` whose regex has a character
  outside ASCII raised an error on a log with such bytes.
- `flk check`'s `log` check reads a boot 1MB at a time, so a large log
  no longer costs memory.

### On the host

- `sudo ./setup-host.sh --install-service` installs `flk-check.timer`.
  It doesn't stop machines.
- The init fix and `interval` reach an app at its next deploy.

## 0.5.0 (2026-11-17, commit 54772bf)

A running machine's directory, mounted on the host.

### Added

- `flk ssh mount PATH DIR [--user U] [--read-only]` mounts a directory
  of a running machine on the host with sshfs. Nothing listens in the
  guest: the image brings `sftp-server`, and flk starts it through its
  agent.
- `flk ssh unmount DIR|--all [--force]` and `flk ssh mounts [--json]`.
  `flk status --json` has `ssh_mounts`.
- `examples/devbox`: a whole app that uses it, with the Dockerfile lines
  for each distro in `flk help dockerfile`.

### On the host

- Optional: the `sshfs` package (`fuse-sshfs` on Fedora).

## 0.4.0 (2026-11-11, commit 2ebd093)

Making apps: build without deploying, more kinds of checks, and what
flkforge and lazyflk asked for.

### Added

- `flk build`: build the image and its root filesystem and report on it
  (user, command, sizes, mounts) without deploying.
- Image warnings at build and deploy: no user switch possible, no CMD, a
  mount over files in the image, a volume the app's user can't write, a
  `[[mounts]] source` that isn't a valid volume name.
- Checks of `type = "exec"` (a command in the guest) and `type = "udp"`
  (`send` or `send_hex`, and `expect`).
- `[deploy] preflight`: a host command that can stop a deploy before
  anything changes.
- `[[mounts]] seed = true`: a new, empty volume is filled from the image
  at its mount point.
- `flk help --all --json` has `config_keys`: every flk.toml key with its
  type, default and description.
- `flk machine extend ID --size GB` grows a machine's root disk in
  place.
- `flk releases log [VERSION|FILE] [--failed]` prints a build log.
- `flk context --json` has `next_steps_detail`, which says what kind
  each next step is.
- `flk config set` takes lists (`bind=A,B`), and `flk config unset KEY`.

### Fixed

- A non-root `USER` ran as root on busybox-based images (Alpine): the
  agent now switches users when the image's `setpriv` can't.
- `flk volumes backups` listed copies at `backup_copy_to` that a prune
  had deleted. Pruned copies carry `pruned_at` in `--json`.

### On the host

- Nothing to run. The `USER` fix reaches an app at its next deploy.

## 0.3.0 (2026-11-05, commit fbfbe93)

Reliability: every bug the real apps reported in their `BUGS.flk.md`.

### Added

- Every build is logged per release, and a failed build prints what the
  build said first. `flk releases --json` has `build_log`, and the
  `deploy.failed` event has `log`.
- flk's images carry the labels `flk.app` and `flk.release`, and
  `flk images prune` removes the ones no release uses.
- `flk deploy --no-backup` skips the `before_deploy` backups. The
  `[flk.backup] verify` hook gets `FLK_BACKUP_REASON`.
- Help topics: `flk help dockerfile`, `flk help host`, `flk help bugs`.
  The guide lists every variable the guest gets.

### Fixed

- A restart of `flk-tmux.service` (an unattended upgrade did one)
  stopped every machine and nothing started them again. The unit now
  resumes them.
- Root filesystem builds worked in `/tmp`, which can be a RAM disk. They
  work next to their output, stream the export, and check free space
  first.
- Any `http` check crashed the deploy.
- A `log` check ending in `$` never matched.
- A new volume stayed root's when the image had no mount point for it.
  It takes the image's `USER`.
- An Alpine image with a `USER` died at boot (its `setpriv` has no
  `--reuid`).
- `flk exec` right after a boot crashed with a backtrace. It waits for
  the agent.
- A failed `before_deploy` verify blocked the deploy that would fix a
  broken first release, and a failed `before_deploy` backup left the
  machine stopped.
- Every start and deploy of an app with a UDP `internal_port` waited 30
  seconds for a TCP listener.
- `before_deploy` backups weren't copied to `backup_copy_to`.
- A machine whose root disk file is missing is given a new one from its
  release image at start.

### On the host

- `sudo ./setup-host.sh --install-service` once more, for the
  `flk-tmux.service` that resumes machines. `flk doctor` warns about the
  old unit.

## 0.2.0 (2026-10-16, commit 6958961)

Safer deploys, backups you can trust, files, events, exec, names between
apps, and a first install that leads the way.

### Added

- Deploys wait for health checks (`[checks]`, fly's service checks, and
  flk's `type = "log"`). A machine that fails goes back to its previous
  release, and the release is marked failed.
- `flk releases rollback [vN]`, and `[flk] keep_releases`.
- flk.toml typos warn, with a suggestion. `flk context` carries the
  warnings.
- `[[vm]] huge_pages = "2M"`.
- Backups:
  - `flk volumes verify`, and `flk volumes restore --as NEW` to restore
    next to the live volume.
  - Copies to another disk or host: `backup_copy_to`, and
    `flk volumes copy`.
  - Space checks before a backup, and in `flk doctor` and `flk disk`.
  - `[flk.backup] before_deploy = true`: a failed deploy restores the
    volumes too, and `flk releases rollback --with-volumes`.
  - `flk volumes move VOL --to DIR`.
  - `flk apps destroy --with-backups`, and `flk apps prune --backups`.
- `flk files ls|cat|cp|rm|mkdir|chown`: a volume's files, or a backup's,
  without root and without mounting.
- `flk events [--follow] [--json]`: a history of what happened.
- `flk exec` and `flk ssh console`: commands and a shell in a running
  machine, through flk's agent over vsock.
- Images without `/bin/sh` (distroless, scratch) boot, with a static
  init.
- `[flk] internal_hosts = true`: `APP.internal` names between machines.
  Machine JSON has `internal_names`.
- `flk stop`, `flk start` and `flk restart` for a whole app.
- `flk volumes create --owner UID:GID`.
- `flk config set` and `flk config show --host` for host settings.
- Install: `flk-sanity.sh` lists every step in order, and
  `flk setup --fix` adds the PATH link and podman's short names.
- `flk-tmux.service` owns flk's tmux server, and
  `setup-host.sh --install-service` runs the whole host setup in one
  root command.

### Fixed

- Backups no longer push the host's page cache out.
- A failed build or deploy says that nothing changed.
- Fedora and RHEL images failed to build (files with mode 0000), and a
  root filesystem lost its file capabilities.
- After a reboot, a start that lost a race could kill the machine that
  won it.

### On the host

- `sudo ./setup-host.sh --install-service` once more, for
  `flk-tmux.service`.
- `flk exec` needs Go to build the agent, and works in releases built
  since.

## 0.1.0 (2026-10-12, commit 6183c62)

The base: fly.io's workflow on one host.

- `flk launch`, `flk deploy`, `flk status`, `flk logs`, `flk console`,
  `flk machine`, `flk scale count`, `flk volumes`, `flk secrets`,
  `flk releases` and `flk proxy`, reading `flk.toml` or an unchanged
  `fly.toml`.
- Each machine is a Firecracker microVM on flk's own tmux server, with
  volumes as ext4 files and secrets on a config drive.
- `[[services.ports]]` and `[flk] http_port` forward host ports, with a
  guard for ports the host uses. A host `address`, and `bind` to forward
  on chosen addresses only.
- Reboots: machines record what should run. `flk resume`,
  `flk stop-all`, and `flk-machines.service` at boot and shutdown.
- `[[restart]]` policy `on-failure`, `always` or `never`, with retries
  and backoff. A machine that exits on its own is noticed at once.
- A stop is graceful: the app gets SIGTERM and `kill_timeout`, and its
  volumes are unmounted cleanly.
- Volume backups: `flk volumes backup` (stop, live or pause, with
  hooks), `backups`, `restore` and `extend`. Volumes outside flk's state
  directory (`--path`, `--from-dir`, `import`).
- A CLI that explains itself: one command table behind all parsing and
  help, `flk context`, `flk help --all [--json]`, `--json` on listing
  commands, `Next:` lines, guides by stage, bash completion, and
  `flk doctor [--json]`.
- For tools (lazyflk): `flk console --send TEXT [--wait-log REGEX]`,
  `-a APP` from anywhere, `flk machine stats`, `flk disk`,
  `flk images`, `"schema"` in the JSON, and read commands that never
  wait on flk's lock.
- `console.log` rotates to `console.log.1` past `FLK_LOG_MAX_MB`.

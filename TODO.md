# TODO

Open work on flk, the tool. Each entry says where the issue is caught
today, and where a fix could go. The order of work is in `PLAN.md`; what's
done (and the decisions behind it) is in `docs/history.md`; host and
game-server work is in `~/mud`.

## Reported by apps (index)

Apps file flk bugs in their own `BUGS.flk.md` (full text, cause and test
there). This index keeps them in view. At the start of a flk session, read
every `~/*/BUGS.flk.md` "Open" section and update this list. When one is
fixed, set its `Status: fixed in <commit>: ...` line in the app's file (the
workflow in its header), and the app's owner confirms. Last checked
2026-12-22.

| Report | Title | Where it's planned |
|---|---|---|
| mud #6 | Restarting flk-tmux.service stops every VM; nothing resumes them | R1: fixed in f7f9b4a (history.md); in effect on mud (units reinstalled, doctor clean 2026-11-08) |
| enshrouded #1 | rootfs build works in /tmp (a RAM tmpfs on mud) | R1: fixed, on main since 7f0317f (history.md) |
| valheim #2 | A failed build hides its own error and keeps no log | R1: fixed, on main since 7f0317f (history.md) |
| valheim #4 | A volume flk makes on its own stays root's (no mount point in the image) | R1: fixed, on main since 7f0317f (history.md) |
| valheim #5 | A before_deploy verify failure blocks the deploy that fixes a first start | R1: fixed, on main since 7f0317f (history.md) |
| valheim #6 | Boot waits 30s for TCP on a UDP-only internal_port | R1: fixed, on main since 7f0317f (history.md) |
| enshrouded #2 | before_deploy backups aren't copied to backup_copy_to | R1: fixed, on main since 7f0317f (history.md) |
| mud #4 | Recreate a missing rootfs.ext4 from the release image | R1: fixed, on main since 7f0317f (history.md) |
| mud #5 | Protect flk's podman images from `podman image prune -a` | R1: done, on main since 7f0317f (history.md) |
| valheim #1 | A health check for UDP-only servers (udp / a2s) | M6: `type = "udp"`, on main since d49b4a8; valheim to confirm |
| valheim #3 | A pre-deploy check the app owns (`[deploy] preflight`) | M6: `[deploy] preflight`, on main since d49b4a8; valheim to confirm |
| flkforge #1 | Any `type = "http"` check crashed deploy (NameError) | fixed, on main since 7f0317f; flkforge confirmed (history.md) |
| spaceengineers #1 | The host's free memory in `flk doctor` | done, on main 92c1bdc (`memory` in doctor and its JSON); spaceengineers to confirm |
| spaceengineers #2 | A backup can't be restored into another app without a file outside flk | done, on main a95f74b: `flk -a TRIAL volumes restore NAME --from-app APP` (same host; across hosts is still R4); spaceengineers to confirm |
| spaceengineers #3 | A check just before the roll, not only before the build | done, on main 94cf7b5: `[deploy] before_roll`, `--no-before-roll`; `flk help remote` says what a cut-off deploy does (and a cut-off build now stops on the peer); spaceengineers to confirm |
| gamebus #1 | Backup events with fields, not only a sentence | done, on main 4d0e0dd: keys beside `detail` on the backup events (`volume`, `file`, `mode`, `fsck`, `verify`, `secs`, `bytes`, `reason`; `step` on a failure); no `timer` reason (flk has no timer); gamebus to confirm |
| gamebus #2 | A stop that says why | done, on main 4d0e0dd: `reason` on `machine.stopped` and the start-side events; gamebus to confirm |
| gamebus #3 | A follower of another host that notices the host is gone | done, on main 4d0e0dd: ServerAlive options on flk's ssh; a killed flk ends its ssh. Not tried on a real outage |
| gamebus #4 | "Is this backup worth taking?" as a flk hook | done, on main afb96d6: `flk volumes backup --if-changed`, `[flk.backup] changed`, `backup.skipped`, age checks count from `checked_at` (tiered keeping: on main 2026-12-07, `keep_daily` / `keep_weekly`); gamebus to confirm |
| gamebus #5 | A deploy hook that runs where `flk deploy` was typed | done, on main 14d3109: `[deploy] local_before` / `local_after`, `--no-local-hooks`; results are `succeeded` and `failed` (no `rolled_back`); gamebus to confirm |
| gamebus #6 | The hub sets `FLK_SSH` to share one ssh connection: keep it working, or document a way to add ssh options | done, on main 18c0458: `FLK_SSH` is documented as supported (guide, `flk help remote`) and tested with options, for ssh and rsync; no `FLK_SSH_OPTS` or host.toml key; gamebus to confirm |
| gamebus #7 | `events -f --since`: say where the backlog ends and live begins | done, on main e589365: `events --follow --json` prints `{ at, type: "follow.live" }` once between the history and new events, also with no history; nothing in plain text; gamebus to confirm |
| enshrouded #6 | Durations: accept hours (`"1h"`), and name the units in the error | done, on main 92c1bdc (`"1h"`, `"1h30m"`); enshrouded to confirm |
| minecraft #11 | Backup-age warnings for an app that skips backups on purpose | done, on main afb96d6: `flk volumes backup --if-changed`, `[flk.backup] changed`, `backup.skipped`, age checks count from `checked_at` (its option b; no per-app override); minecraft to confirm |
| valheim #7 | A machine stopped on purpose still needs nightly backups to keep the host check quiet | done, on main afb96d6: `flk volumes backup --if-changed`, `[flk.backup] changed`, `backup.skipped`, age checks count from `checked_at` (its job runs `--if-changed`; no rule without a job); valheim to confirm |
| flkforge #2 | A log check ending in `$` never matched (`\r\r\n` line ends) | fixed, on main since 7f0317f; flkforge confirmed (history.md) |
| enshrouded #4 | `volumes backups` still lists copies that were pruned there | fixed in 56721dc (history.md) |
| enshrouded #3 | No current health for a long-running machine; its boot scrolls out of `flk logs` | Health while running: on main since a4654bc (`interval`, `flk check`, `checks` in status, `flk-check.timer`); enshrouded to adopt and confirm; `flk logs --boot` on main since 2f5f00f; `[flk] log_max_mb` on main since 53483cd; all in 0.6.0 |
| minecraft #12 | `flk stop-all` loses its reason on all but the first machines | fixed in 4d72782, on main and in 0.11.1 (2026-12-12): the reason is kept per thread; tests in 07-events and 30-scale; minecraft to confirm. Its question, a reason of its own for a restart of flk's units (`flk-restart`?), is answered another way in 069825a, flk 0.15.0 (2026-12-21): the reason stays `host`, and a `host.started` / `host.stopping` event before the machines' says which it was (`boot`, `shutdown`). Before that: flk can tell (`systemctl is-system-running` says `stopping` at a shutdown; only `flk-tmux.service`'s `ExecStartPost` resumes after a restart), but it is a new reason for gamebus and a change to the units (setup-host.sh on both hosts) |
| spaceengineers #6 | A backup's size follows every block the volume ever wrote, not what it holds (no discard, so no `fstrim`) | three parts (plan agreed with Dayne 2026-12-21); 1 and 3 are on main and in 0.12.0 (2026-12-21); spaceengineers confirmed the first backup on nexus the same day (paused 0.1s, 2.34GB where the one before was 4.98GB; none with players on yet). 1: the backup's check frees unused blocks in the copy (fa1bb75). 3: with the volume on XFS/btrfs and the backups elsewhere, the machine waits only for a reflink beside the volume (a1ed5c6; tried on nexus 2026-12-21 with `flkt-bksize`, btrfs to XFS, 2GB, pause mode: paused 1.7s with 0.11.1, 0.0s with the branch, 7.0s in all; after deleting 1.5GB in the machine the backup took 0.5GB, not 2.1GB; the trial is destroyed). 2: discard passed to the volume's image: `[[mounts]] discard = true`, `flk volumes trim`, and a trim before each backup of a running machine; in 6b8cfd2, flk 0.13.0 (2026-12-21); tried on mud with `flkt-discard` (Firecracker 1.18.0 takes the drive, a trim took an image from 1266MB to 66MB, suspend and resume work) and on nexus with `flkt-trim` (btrfs volume, backups on XFS: an image went 2067MB to 567MB, a pause backup trimmed in 0.07s and paused 0.0s); spaceengineers closed #6 on 2026-12-21 and is not turning discard on for `sedata` now (the gain is at most 2.8GB of host disk; it would try it on an empty server first), so no real app uses it yet. Beside flk: moving `sedata` onto the backups' XFS was proposed (`nexus:nexus.bm/nexus-mud.relay.md` #6); Dayne, 2026-12-21: that is for the Space Engineers and mud host sessions to coordinate, not for flk's developer |
| spaceengineers #5 | `flk files cp` from the desk reads SRC on the peer | in 3a7e60c, flk 0.16.0 (2026-12-22): the side that isn't VOL:PATH is on the host the command is typed at, both ways, as a tar stream over the ssh (hidden `files receive` / `files send` on the peer; part of R4); tested with the fake peer (09-remote) and tried against nexus with `flkt-xfer` (no machine; a directory with a 30MB file in 0.9s, back out identical, the errors; the trial is destroyed) |
| spaceengineers #8 | `flk logs -f` stays on a destroyed machine's console; the app's new machine is never followed | in 3a7e60c, flk 0.16.0 (2026-12-22): the follower is flk's own (no `tail -F`), lists the app's machines every second, takes up a new one from its first line and drops a destroyed one; `--boot -f` too; exit 1 when the app (or with `-i` the machine) is gone. gamebus's follower of nexus gets it when nexus has it; it will see one `==> FILE <==` line at a replacement |
| spaceengineers #7 | `flk exec -- CMD -h ...` from the desk: "app not found" | fixed in e7901c9, flk 0.16.1 (2026-12-22). Cause: the peer dispatch looked for `-h`/`--help` (answered on this host) and `--all`/`--host` in the whole command line, the command's own options included; it now reads only flk's words (before `--`, and for exec before the command). Tests in 09-remote and 48-remote |
| spaceengineers #4 | A directory sent before it was in `.flkignore` stays on the peer, with no flk way to remove it | in a3bef27, flk 0.17.0 (2026-12-22) (shape agreed with Dayne that day: warn and clean, no listing command): `--delete-ignored` on launch, deploy and build removes from the peer's copy what `.flkignore` names and prints it; a send of more than 1GB says how much and where before it copies (an rsync dry run). Still no command that lists the peer's `src/APP` |
| spaceengineers #11 | `volumes backup --if-changed` with no volume named backs up the app's idle, unattached volumes too whenever the running one has changed (its two kept volumes got 34 identical backups, 168GB of nexus's backup dir) | cause read 2026-12-21: `backup_skipped?` is all volumes or none, by design ("one run stops the machine once"); fixed in 7c78827, flk 0.12.1 (2026-12-21): each volume is judged by itself, an idle one (no machine, image not written since its newest good backup) is skipped while the others are backed up, and the `changed` hook is asked about the others only. on nexus its timer names `sedata`, so the per-volume skip is not shown on a real app; its hourly runs skip again since it fixed its hook's PATH (2026-12-21) |
| spaceengineers #9 | The image `volumes restore` keeps aside (`VOLUME.ext4.before-restore-TIME`) can't be listed or deleted from the desk | in 7e05bcf, flk 0.14.0 (2026-12-21): `volumes list` and `flk disk --json` show them (`restore_leftovers`), `flk volumes restore NAME --discard-previous` deletes them and restores nothing |
| spaceengineers #10 | A host reboot doesn't ask the apps (`flk stop-all --check`, running each app's hook) | in a3bef27, flk 0.17.0 (2026-12-22) (Dayne chose a key of its own over reusing `before_roll`): `flk stop-all --check [--json]` runs each running app's `[flk] before_host_stop`, stops nothing, exit 2 when an app objects. `--wait-hooks TIME` in flk 0.21.0 (2026-12-22) (asks again every 15s until none objects; then stops, or with `--check` only waits; exit 2 and nothing stopped when the time is over); nexus's parked asks (an occupancy check type, `flk notify`) stay parked |
| nexus's agent (2026-12-21, `nexus:nexus.bm/nexus-mud.relay.md` #1 and #8; mud's sessions answer in that file only) | A deploy leaves each superseded build image untagged in podman's store (63G on nexus until `flk images prune` was run); the store in `flk disk` and a doctor warning; a host memory reserve (`host.toml`) that doctor, deploys and launches count; a doctor warning when `backup_copy_to` is unset; restore leftovers (spaceengineers #9) | the doctor warning is on main, 7e26395, in 0.12.0. in 7e05bcf, flk 0.14.0 (2026-12-21): `flk build` and a deploy prune their app's untagged build images (the cause, found 2026-12-21: each `flk build` moves `APP:build` and left the image before it untagged; untagging a release leaves nothing); podman's store in `flk disk` with a doctor warning (`image_store_warn_gb`, 10); restore leftovers listed and deleted (`restore --discard-previous`). The host memory reserve: in eb25483, flk 0.18.0 (2026-12-22): host setting `memory_reserve_mb`, a doctor and host-check warning, a note at a deploy and at `machine start`; it warns and never refuses; not set on either host (the value on nexus is its owner's). Building on one host and shipping the release to another, and a balloon: not planned |
| spaceengineers (2026-12-21, asked by message) | `flk apps prune --backups` has no dry run and takes every destroyed app's backups: a `--dry-run` and a filter by app would let one session remove only its own trials' backups | in 7e05bcf, flk 0.14.0 (2026-12-21): `--dry-run` and `--only APP[,APP]` (not `--app`, which is flk's global option) |
| mud host session (2026-12-21, `nexus:nexus.bm/nexus-mud.relay.md` #13) | The first copy of a new volume to a remote `backup_copy_to` behind a restricted key (`rrsync`) rests on an error's wording: `Backup.copies_at` takes "No such file or directory" in rsync's output as "no copies yet", and under rrsync 3.5.2 the missing directory comes back as exit 12 (a protocol error) whose text happens to hold those words | fixed in a60551d, flk 0.13.1 (2026-12-21): with no copy on record at that destination for the volume, a failed listing counts as empty and the push makes the directory; with copies on record it still raises. Worked before too (mud host session tested the listing, push and prune against `rrsync -no-lock -absolute`, rsync 3.5.2; nexus still to test over its real key). |
| spaceengineers (2026-12-21, a note) | Seen once, not reproduced: `status` and `volumes list` disagreeing on attachments after a rollback | nothing to do unless it is seen again |
| minecraft #8 | Huge pages: fixed in 553b1a3; move to Resolved once a pool is tested | Machines |
| enshrouded #5 | Dedicate a host address to one machine (all its traffic in, its traffic out as that address) | Not needed now (enshrouded, 2026-11-15: the relay was the player's own firewall); a low-priority idea, notes in `docs/dedicated-address-notes.md` (LAN addresses) |

- [x] **`volumes restore --from FILE`, also across hosts** (the last
  part of R4; Dayne, 2026-12-22). In flk 0.20.0
  (2026-12-22): an image file as the backup, over the
  volume or `--as NEW`; for an app on a peer the file is on the host
  typed at and crosses as a sparse tar stream to the peer's hidden
  `volumes receive`. Additive, to tell lazyflk: the `--from FILE`
  option.

## Reliability (PLAN.md R1)

Decided with Dayne on 2026-11-04. Each fix lands with the test its report
describes (tests/cases, `flkt-*` apps only), then the report's status line
is updated. Every change must be a no-op for apps that don't use it, or
plainly safer for them: main's `bin/flk` runs the real apps' boot, exit
hook and cron backups.

All of R1 is done and on main since 7f0317f (2026-11-05,
docs/history.md).

## Setup and host checks

- [x] **`flk doctor` cost 1.4s of CPU on mud** (asked by mud's host
  session, 2026-12-22: mud-health ran it every 5 minutes and the game
  machines felt it). Profiled that day: `podman info` 0.63s (it asks
  dpkg about each helper), then one `podman images` per flk.local
  repository (0.1s each, six of them), ruby and flk 0.15s. In ac60d46, flk
  0.18.1 (2026-12-22): the `podman info` answer is kept
  until podman or a registries file changes, one image listing, the
  boot unit asked once: 0.34s, same output. No `--quick` mode: nothing
  is skipped.
- [x] **One cheap call for every app's newest backups** (mud's host
  session, 2026-12-22; also lazyflk's sprint 7 item 6). Machines are
  already cheap in one call: `flk context --all --json --no-host`
  (0.2s on mud). Backups take `flk volumes backups` once per app
  (0.17s each). In flk 0.19.0 (2026-12-22):
  `flk volumes backups --all [--latest] --json`, `app` on every row.

- [ ] **The new host setup, once on mud and on nexus** (Dayne):
  `sudo /home/dayne/flk/setup-host.sh --user dayne` on mud and `sudo
  /home/dayne/Projects/d.flk/setup-host.sh --user dayne` on nexus. Until
  then `flk-net.service` there runs the checkout's `setup-host.sh` as
  root at boot, and doctor's "boot service" line warns. Port forwards
  drop for a moment.
- [ ] **Left over from the install for a user without sudo** (on main
  721e8c9, 2026-12-05; `docs/history.md`, `docs/install-wizard-plan.md`
  "The trial"). Not yet seen: how the admin part reads to an admin who
  doesn't know flk (ask the one on singularity); `setup-host.sh` with
  an active ufw; a machine booting through `flk-tmux.service` before
  the user has logged in again; `install.sh` for a user who has sudo
  (it then runs the root part itself: only its hand-over is tested).
- [ ] **Firewall and distro paths are untested on real hosts.** Only Ubuntu
  with Docker's firewall rules has been run end to end. These were written
  blind and need one pass each on a real host:
  - **ufw** (Ubuntu with `sudo ufw enable`): `setup-host.sh` adds
    `ufw route allow in on flkbr0` / `out on flkbr0` rules (`firewall_allow`);
    `flk-sanity.sh` checks them (`check_ufw`).
  - **firewalld** (Fedora default): `setup-host.sh` puts the bridge in the
    `trusted` zone; `flk-sanity.sh` checks it (`check_firewalld`).
  - Packages, sanity and `flk setup --fix` are covered on Ubuntu, Arch and
    Fedora by tests 60–62, as a normal user, with the install command
    sanity suggests (in a microVM: no KVM, bridge or firewall there, so not
    the rest).
  - *How to test:* on each host, start from a clean install, run
    `./flk-sanity.sh` and run the install command it suggests, then
    `sudo ./setup-host.sh`, `flk setup`, and `tests/run.sh`.
    What to look for: the VMs get network (the `test_guest_egress_nat_and_dns`
    and `test_reachable_on_host_lan_ip` tests), the forwarded ports work
    with the firewall on, `sudo ./setup-host.sh --down` removes the
    rules it added (`firewall_remove`), and sanity's checks pass or point at the right fix.
  - *Suggested hosts:* Fedora (covers firewalld and dnf), Arch (pacman), and
    Ubuntu with ufw enabled.
  - *Symptom if broken:* machines boot but have no network (another
    firewall's FORWARD drop wins over flk's nft accept), or forwarded host
    ports time out.
  - Real-host runs are host work, tracked in `~/mud`
    (`docs/flk-system-notes.md`). flk's part is below.

## For lazyflk (TUI, github.com/dayne/d.lazyflk; spec in its SPEC.md section 9)

lazyflk only uses flk's CLI, so what it needs are flk changes. Every new
JSON field is additive: lazyflk ignores unknown fields and treats missing
ones as "not supported by this flk", so nothing existing may change
shape. G1–G16 are done (`docs/history.md`; G15–G16 in git log).

Checked 2026-12-22 against lazyflk's code (`~/d.lazyflk` at f241cc0, its
0.11.0): it reads every entry ticked below (it took them from this
list and `CHANGELOG.md`; its own "From flk" notes stop at 2026-11-24).
Sprint 7's items 5 and 6 are built since (flk 0.23.0, 0.19.0). Still open: "Apps on
another host" (it uses no `flk peers` or `-H` yet; one view of both
hosts is `--peers`, flk 0.24.0). flk 0.16.0 and the exec fix of 0.16.1 are in its `TODO.md`
("From flk 0.16.0", 2026-12-22).

- [x] **Reported by lazyflk, 2026-12-23 (its sprint 15; small).** All
  three fixed 2026-12-23 on branch `lazyflk-s15`, not merged (1: the
  agent reads /proc itself, `mem` op). Seen on
  mud with flk 0.25.0 on test apps since destroyed:
  1. A `type = "memory"` check needs `cat` in the guest. On an image
     without one (`tests/apps/static`: scratch with one busybox at
     `/busybox`) the first deploy failed its health checks with "check
     mem (memory under 90%) didn't pass within 60s (last try: in machine
     ID: cat: not found in the machine (PATH=...))". Either read
     /proc/meminfo through flk-agent itself, or say in the failure and in
     `flk help operate` that the check needs `cat` in the image.
  2. `flk status` prints "restarts the machine after 1 failed runs":
     "1 failed run". The same in the `check.restart` event's detail
     ("failed 1 runs in a row").
  3. A wish, not a bug: once a check gave up, the next step in
     `flk context` still reads only "check alive has been failing for
     11s (exit 1); see flk logs ..., then check again". It could say
     that flk restarted the machine 3 times and stopped (`gave_up` is in
     `status --json`, which lazyflk shows on the machine's check line).

- [x] **Reported by lazyflk, 2026-12-22 (its sprint 11; a bug, small).**
  A restore leftover's `at` was off by the host's UTC offset. Seen on mud
  (UTC-9) with flk 0.15.0 on `flkt-lazyflk-s11` (since destroyed): the
  file `world...ext4.before-restore-20261222T195122Z` came back in
  `volumes list --json` as `"at": "2026-12-23T04:51:22Z"`, and
  `volumes restore world --discard-previous` printed "kept since -1d
  ago". Cause: `restore_leftovers` (`lib/flk/cli/host.rb`) read the
  `Z` as text and the time as local. Fixed in 7d73e00, flk 0.16.0 (2026-12-22) (the
  name's time is read with its zone; test in 26-backup-tools). lazyflk's fixture
  `volumes-flkt-lazyflk-s11.json` has the wrong time as flk gave it.
- [x] **Asked by lazyflk, 2026-12-21 (its sprint 10: what came back
  after a reboot; lazyflk `TODO.md`).** In 069825a, flk 0.15.0 (2026-12-21), both
  ways it offered:
  1. A boot of the host apart from a restart of flk's units: the events
     `host.started` (`boot`, `booted_at`, `machines`) and
     `host.stopping` (`shutdown`, `machines`), app null, sent when a
     unit runs `flk resume` / `flk stop-all`; and `host.booted_at` in
     `context --json` and `context --all --json`. flk tells a boot by
     the kernel's boot id (kept in `STATE/host-boot.json`), a shutdown
     by `systemctl is-system-running`; the units are unchanged. Tested
     with a faked boot id and systemctl (07-events); a real boot is
     first seen at the next reboot of a host.
  2. minecraft-flk's `reason: "stop"` at mud's reboot of 2026-12-11
     01:26Z: a stop that lost its reason, minecraft #12 (the slowest
     machine of a stop-all), fixed a day later in 4d72782, flk 0.11.1.
     Not meant; old events keep it.
- [ ] **A memory reserve for the host (flk 0.18.0, 2026-12-22, asked by nexus;
  nothing asked by lazyflk).** Additive, to tell lazyflk: host key
  `memory_reserve_mb` (through `host_keys`); `memory.reserve_mb` in
  `flk doctor --json` (null: unset); the `memory` check can now be
  `warn`, so it can show under Needs attention like any host check.
- [x] **Asked by lazyflk, 2026-12-21 (its sprint 7: a host Backups tab
  and a Disk screen that says what can be freed; lazyflk `TODO.md`).**
  All additive; none blocks lazyflk, which shows less until they exist.
  Items 1 to 4 are in 7e05bcf, flk 0.14.0 (2026-12-21):
  `images prune --dry-run --json` (`images[].bytes`, `bytes`,
  `estimate`), `engine_store` and `filesystems` in `flk disk --json`,
  `restore_leftovers` per app there and per volume in `volumes list
  --json`; the command that removes them is `volumes restore NAME
  --discard-previous`. Item 6 is in 0.19.0, item 5 in 0.23.0.
  1. `flk images prune --dry-run --json` with bytes: what a prune would
     free (`{ images: [{ id, bytes }], bytes }` or only the total).
     Today the dry run gives a count.
  2. podman's store in `flk disk --json` (accepted already from nexus's
     agent, above): lazyflk would list it under "can be freed".
  3. The images `volumes restore` keeps aside
     (`VOLUME.ext4.before-restore-TIME`, spaceengineers #9) in
     `flk disk --json`, with their bytes, and the command that removes
     them in `help --all --json`.
  4. In `flk disk --json`, for the state dir, the backup dir and
     `backup_copy_to`: `device`, `fstype`, `free_bytes`, `reflink`
     (true/false). lazyflk could say "the copy is on the same disk as
     the backups" and "this backup stops the machine for the whole
     copy" without reading the host itself.
  5. Whether a volume is meant to be backed up. The schedule is a user
     timer flk doesn't know, so a volume with no backup may be meant or
     missed (on mud: `gate_tailscale`, `ncm`, `redditp/home`). An idea:
     `[flk.backup] none = ["VOLUME"]` or a key on the mount, shown in
     `volumes list --json`; lazyflk shows such volumes dim until then.
     In flk 0.23.0 (2026-12-22): `[flk.backup] none = ["VOLUME"]`;
     `no_backup: true` in `volumes list --json` and in the volumes of
     `context --json`; lazyflk told.
  6. Maybe, only if lazyflk's Backups tab proves slow: every app's
     backups in one call (`flk volumes backups --all --json`). It makes
     one call per app today. In flk 0.19.0 (2026-12-22;
     mud's host session asked too): `--all`, `--latest`, and `app` on
     every row; lazyflk told.
- [x] **Machine snapshots (flk 0.11.0, 2026-12-09).** To
  tell lazyflk, gamebus and flkforge: a machine's `state` (and
  `desired_state`) can be `suspended`: no process, a snapshot to go on
  from. `machine list/status --json` and `context --json` machines have
  `snapshot` (`{ at, bytes, apparent_bytes, fits, why }` or null) and
  `resumed_at`. New commands: `flk machine suspend [ID...] [--json]`,
  `flk machine start ID --cold`, `flk stop-all --suspend`. Events:
  `machine.suspended` (the machine is down: `reason`, `secs`, `bytes`),
  then `machine.resumed` with `from: "snapshot"` (it is up again; not
  the end of a backup's pause, which has no `from`), or
  `machine.resume_failed`. gamebus: a suspend is "offline", a resumed
  from a snapshot is "online" without a boot.
- [x] **A line between history and live in `events --follow --json`
  (on main e589365, 2026-12-07; asked by gamebus #7).** To
  tell lazyflk: its follower (`events --all --json --follow`) now gets
  one line `{ "at", "type": "follow.live" }` after the backlog. It has
  no `app` or `machine` and is no event: skip it, or draw it as the
  "live from here" rule. Until then it shows as one odd row per start.
- [x] **Backups kept by day and week (on main, 2026-12-07).** Additive, to tell lazyflk: `volumes backups --json`
  rows have `kept_as` (`["last", "daily", "weekly"]`, those that apply;
  empty: pruned at the next backup). New host keys
  (`backup_keep_daily`, `backup_keep_weekly`, `backup_copy_keep_daily`,
  `backup_copy_keep_weekly`: numbers, 0 to 3650) arrive through
  `host_keys`; new flk.toml keys `[flk.backup] keep_daily`,
  `keep_weekly` through the config keys.
- [x] **Host keys with types (on main 5e9745d, 2026-12-05;
  asked by lazyflk).** Additive, to tell lazyflk: `flk help --all
  --json` has `host_keys`: `[{ name, type (string, number, list,
  table), settable, min?, max? }]`, so its host settings form needn't
  know key names or guess numbers from their endings. `config set` and
  `unset` refuse a table key (`peers`) with "[peers] is a table...";
  their "Known keys" note lists the settable ones only. `flk help
  check` says `changed` is a word or null: `failed`, `recovered`,
  `passed` for an app's check, `problem` or `recovered` for a host row;
  `skipped` is a sentence.
- [x] **Deploy hooks of this host (on main 14d3109,
  2026-12-05).** Additive, to tell lazyflk: `flk config show` has
  `local_before` and `local_after` beside `preflight`; `flk deploy
  --no-local-hooks`. A deploy lazyflk starts runs them on the host
  lazyflk runs on.
- [x] **Fields on events (on main 4d0e0dd, 2026-12-05).**
  Additive, to tell lazyflk: in `flk events --json`, `machine.stopped`
  and the start-side events have `reason` (`stop`, `deploy`, `backup`,
  `rollback`, `host`...: a stop inside a deploy or backup can be shown
  as planned), and the backup events have their facts as keys (`volume`,
  `file`, `mode`, `fsck`, `verify`, `secs`, `bytes`, `reason`, `step`,
  `why`, `to`). `flk help --all`, Events.
- [x] **Backups that were skipped (on main afb96d6,
  2026-12-05).** Additive, to tell lazyflk: a backup in `volumes backups
  --json` may have `checked_at` and `checked_detail` (a later `backup
  --if-changed` found nothing new since it: show the backup as current
  as of then, not as old); a new event type `backup.skipped`.
- [x] **A restore from another app (on main a95f74b,
  2026-12-04).** Additive, to tell lazyflk: `flk volumes restore NAME
  --from-app APP [--as NEW]`; a volume made that way has
  `restored_from_app` beside `restored_from` in `volumes list --json`.
- [x] **The host's setup record and root fixes (on main 6170a95,
  2026-12-05).** Additive, to tell lazyflk: `flk doctor --json` has
  `setup`: `{ user, at, version, checks: { ufw, firewalld, docker,
  sudoers: { status, detail } } }` or null, and each entry of `checks`
  has `needs_root` (the fix is root's: for a user without sudo, an
  admin's). Hints for root fixes now read `sudo /path/setup-host.sh
  --user NAME`, or "ask an admin to run: ..." without sudo.
- [x] **`before_roll` and interrupted rolls (on main 94cf7b5,
  2026-12-02).** Additive, to tell lazyflk: `flk config show` has
  `before_roll` beside `preflight`; `flk deploy --no-before-roll`; a
  `deploy.failed` event whose detail starts "before_roll failed" (no
  machine was touched) or "interrupted during the roll" (machines left
  where they were).
- [x] **Host memory (on main 92c1bdc, 2026-12-02).** Additive, to
  tell lazyflk: `flk doctor --json` has `memory`: `{ total_mb,
  available_mb, machines_mb, running_mb }`, and a `memory` check (always
  `pass`) whose label says the same. With `-H HOST` it is that host's.
- [ ] **Apps on another host (flk 0.8.0, main `b3618cf`, 2026-11-25).**
  Additive, to tell lazyflk: `flk peers --json`;
  `flk version --json` (`host`); `origin` on a release; `-H HOST` /
  `FLK_HOST` on every command, so a second host is the same CLI with one
  more option. One list over both hosts (R5) is in flk 0.24.0
  (2026-12-22): `flk apps list --peers [--json]`
  (`host` on each row) and `flk context --all --peers [--json]`
  (`peers: [{name, reachable, why, context}]`, `host` on each app);
  lazyflk and gamebus told. gamebus: `flk -H nexus events
  --all -f --json` is nexus's stream (a follower cut off here stops
  there).

- [x] **Health while running** (flk, 2026-11-20, on main since a4654bc;
  lazyflk's planned "Health while running"). New and additive:
  - `flk status --json` and `flk machine list --json`: every machine has
    `checks: { NAME: { type, interval, ok, at, since, detail } }`, one
    entry per `[checks.NAME]`. `ok` is true, false, or null (not run
    since this boot, or the machine is stopped); `since` is when it began
    passing or failing; `interval` is seconds, null for a check only
    deploys run. Absent on an older flk.
  - `flk check [-i ID] [--all] [--due] --json` runs them now ("Check
    now"): `[{ app, machine, name, type, what, interval, ok, at, since,
    detail?, changed?, skipped? }]`; exit 2 when one fails, so don't
    treat 2 as an error.
  - Events: `check.failed` and `check.passed` now also come from
    `flk check` (not only deploys), and `check.recovered` is new.
  - `flk context --json`: a failing check is a next step of kind
    `problem` with its `machine`; the "timer not installed / not running"
    note comes with the host checks (`flk doctor --json` has the same
    label, and `services` lists `flk-check.timer` and
    `flk-check.service`).
- [x] **Host checks while the host runs** (flk, 2026-11-22, main
  `8db719c`; nothing asked yet). New and additive:
  - Events `host.problem` and `host.recovered` on `flk events --all`
    (`-f --json` too): a host check began to warn or fail, or passes
    again. Their `app` and `machine` are null (the first events without
    an app), and `detail` is `ID: STATUS: label -> fix`. Good for Needs
    attention.
  - `flk doctor --json` and `flk context --json` (`host.problems`):
    every check has an `id` (`bridge`, `port_helper`, `disk:/data`...)
    that stays the same while the label changes; key on it, not on the
    label.
  - `flk check --host [--json]` runs them now: rows like a machine
    check's, with `type: "host"`, `name` the id, `status` pass, warn or
    fail, `since`; exit 2 only when one fails.
  - Host settings `disk_warn_percent` and `backup_warn_days`
    (`flk config set`, `config show --host`).
  - A new check type, `disk` (main `749544c`): in `checks` it has
    `type: "disk"` like any other; `flk check --json` rows have `what`
    such as `disk /data under 90%`, and a failing one's `detail` says
    how full.
- [x] **`flk logs --boot`** (flk, 2026-11-20, on main since 2f5f00f;
  nothing asked yet). New and additive: `flk logs [-i ID] --boot [-n N]
  [--no-tail|-f]` prints a machine's log from its latest `--- flk:
  booting ID (release vN) at TIME ---` line on, across the rotation;
  all of it, or the last N lines with `-n`. With several machines each
  part has tail's `==> FILE <==` header, so use `-i`. When the boot's
  start is older than both log files, flk prints what's kept, with a
  note on stderr. lazyflk's log viewer could open at the boot, or offer
  "this boot" next to the last lines.
- [x] **`[flk] log_max_mb`** (flk, 2026-11-21, on main since 53483cd;
  nothing asked, nothing to do). A new flk.toml key: the app's own size
  limit for `console.log`. Additive: `config show --json` has
  `machine_config.log_max_mb` and `machine status ID` has
  `config.log_max_mb` (a number, or null for the host's limit). The log
  files and `flk logs` are as before; a machine can now keep more than
  20MB of log, so read it through `flk logs`, not whole into memory.
- [x] **The guest kernel, recorded** (flk, 2026-11-22, main
  `ce7cf79`; nothing asked yet). Additive: `kernel: { version,
  sha256 }` on each machine in `flk status --json` and `flk machine list
  --json` (its latest boot; null before flk recorded it) and on each
  release in `flk releases --json` (absent on older ones); `kernel` (a
  name, e.g. `"6.18.56+"`) on the events of a boot; `kernel: { path,
  version, sha256 }` in `flk doctor --json` and as `flk.kernel` in `flk
  context --json` (the host's, what machines boot from now on). lazyflk
  could mark a running machine whose `kernel.sha256` isn't the host's
  ("boots a newer kernel at its next start").
- [x] **Mounted directories** (flk, 2026-11-17, on main since ed47eab;
  nothing asked yet). New and additive: `flk ssh mount PATH DIR [--user
  U] [--read-only]`, `flk ssh unmount DIR|--all [--force]`, `flk ssh
  mounts --json` (`[{ app, machine, user, path, dir, read_only, state }]`,
  state `ok`, `machine stopped` or `machine gone`; every app's), and
  `ssh_mounts` (the same rows, this app's) in `flk status --json`.
  lazyflk could list an app's mounts and offer unmount. Handed over
  (2026-11-17): a note is in lazyflk's `TODO.md` ("From flk ed47eab");
  its session wasn't running, so nothing was sent.
- [x] **Host settings from the CLI** (flk, 2026-10-15; nothing asked yet).
  New and additive: `flk config set KEY=VALUE...` writes
  `~/.config/flk/host.toml` (keys checked; bind/address validated before
  the file is replaced), and `flk config show --host` prints
  `{"file", "settings"}`. lazyflk could offer a host settings form (e.g.
  backup_dir from doctor's "no backup_dir set" warning, whose hint is now
  `flk config set backup_dir=...`). `flk setup --fix` also exists.
  Handed over: a note is in lazyflk's `TODO.md` ("From flk 21ffec9 and
  7cb3ddb"); close this when lazyflk has it.

- [x] **Root disk size and `flk machine extend`** (flk, 2026-11-11;
  nothing asked yet). New and additive: machines in `machine list --json`,
  `status --json` and `context --json` have `root_disk_mb` (the size of
  `/`, null when the disk file is missing), and
  `flk machine extend ID --size GB [--restart]` grows it in place until
  the next deploy. lazyflk could show the size and offer the extend.
- [x] **Say which next steps are only information** (done, on main:
  `next_steps_detail`, history.md) (lazyflk,
  2026-11-11). `context --json` lists "machine ID [NAME] is stopped;
  start it: flk machine start ID" for a machine the admin stopped
  (`desired_state` stopped), next to real problems. lazyflk now shows
  those as one quiet line ("3 apps stopped") instead of a Needs attention
  entry each, and tells them apart by the wording plus the machine's
  state. Asked, additive: next to `next_steps` (strings, unchanged), a
  `next_steps_detail` list of `{text, app, machine, kind}` with kind e.g.
  `problem`, `optional`, `stopped`; or leave such steps out of
  `next_steps` and let `desired_state` speak. Until then a change to that
  sentence makes them Needs attention entries again (nothing breaks).

- [x] **A command that prints a build log** (lazyflk, 2026-11-11; done
  on main: `flk releases log [VERSION|FILE] [--failed]`).
  `releases --json` has `build_log` and `deploy.failed` events have
  `log`, both paths under the state dir, which lazyflk doesn't read (the
  CLI is its only interface). So today it can only show the path. Asked:
  something like `flk releases log [vN]` (default: the latest build,
  failed ones included; `--failed` or the failed log's name to pick one),
  printing the file, exit 1 with `Error:` when it's pruned. lazyflk would
  open it in its log viewer from a failed deploy's event, a failed job
  and the Releases tab.

- [x] **`config set`: lists, and unsetting a key** (lazyflk, 2026-11-11;
  done, on main: `bind=A,B`, `flk config unset KEY...`).
  lazyflk's host settings form (host menu c) runs `flk config set
  KEY=VALUE...` for what changed. Two things it can't do: `bind` with
  more than one address (config set writes one string, so the form
  leaves a multi-address bind to the file), and removing a key (an
  emptied field is skipped). Asked, additive: `bind=A,B` written as a
  list, and `flk config unset KEY...` (or `KEY=` meaning unset), checked
  like set is before the file is replaced.

## For flkforge (image wizard, ~/d.flkforge; PLAN.md M6)

flkforge (past its M4 by 2026-11-10: the wizard, a CLI for agents,
flk-run, 52 snippets, `import` of a hand-written app, a hub of shared
recipes in git repos, and a proposal to start it from lazyflk) is a CLI
and TUI wizard that writes a Dockerfile and
flk.toml from reusable snippets, explaining each choice as it goes. Where
flk lacks something below it works around it today (a seeding script,
parsing `help --all` text), so each item lets it drop a workaround. Like lazyflk it uses only flk's CLI, so these are
flk changes, all additive and opt-in. flkforge records what it needs in
its own `BUGS.flk.md`. The setpriv entry under Machines came out of the
same review.

- [x] **Asked of flkforge (2026-11-17): an image that `flk ssh mount`
  can mount.** Done there the same day: `core/sftp-mount` (d.flkforge
  ca7daa6), an opt-in snippet that adds only the SFTP server package
  (apt and apk `openssh-sftp-server`, dnf `openssh-server`; no sshd, no
  port), refuses a base without `/bin/sh`, and adds the `flk ssh mount`
  step after the deploy. Not part of its dev-sandbox by default. It
  tried a real mount with flk ed47eab (d.flkforge 5ef8c80): an Ubuntu
  base, write from the host, a restart, unmount, destroy; nothing to
  file. Debian and Alpine bases were only built.
- [x] **`flk build`: build and inspect without deploying** (M6, on
  main; history.md). Was: Today an image
  is only built by `deploy`, which needs a registered app and touches
  machines. flkforge's `check` (and anyone writing a Dockerfile) wants:
  `flk build [DIR] [--json]` builds the image and rootfs as deploy would,
  keeps no release, and reports what flk will do with it: `user`, `cmd`,
  `entrypoint`, `workdir`, `has_sh` (shell init or the static one),
  `can_switch_user` (setpriv / chroot --userspec / agent), whether the agent
  went in, image and rootfs sizes, and the problems below as warnings. Exit
  1 on a build failure, with podman's error as in deploy.
- [x] **Image warnings at build and deploy** (M6, on main;
  history.md). Was: Things flk can see but only
  logs at boot today, or not at all. Each should be a warning with its fix,
  in `flk build`, `deploy` and `flk config show`:
  - non-root USER with no way to switch (see Machines);
  - no CMD/ENTRYPOINT (the machine boots `/bin/sh` and exits);
  - a `[[mounts]]` destination the image already has files in (the
    volume hides them);
  - USER non-root and the volume's root owned by root with no mount point
    owned by that user in the image (valheim.flk BUGS #4): suggest
    `flk volumes create ... --owner UID:GID`.
- [ ] **Checks, designed as one piece.** Three new kinds share config,
  events, `Next:` lines and rollback, so design them together (decided
  2026-11-04):
  - Done, on main (d49b4a8, 2026-11-11): `type = "exec"` (`command`
    list or `sh -c` string, `user`, `timeout`; through the agent, the
    command's last line in the failure; config warns when there's no
    agent), `type = "udp"` (`port`, `send`/`send_hex`, `expect` regex on
    the reply bytes; a closed port fails at once), and `[deploy] preflight`
    (before the backups and the build, `FLK_APP`/`FLK_RELEASE`, `deploy
    --no-preflight`, `preflight` in `config show`). No `a2s` type: any
    reply to A2S_INFO, the info or the challenge, means the server
    answers, so it's a documented `send_hex` recipe for `udp` (core flk
    stays protocol-neutral). valheim #1 still to confirm that Valheim
    answers on 2457 with `-public 0`.
  - Health while running (enshrouded #3; built 2026-11-20, on main
    since a4654bc; history.md and `docs/health-design.md`, "As built"):
    `interval = "5m"` per check, `flk check [--all] [--due]`, the last
    result per machine in `flk status` and `status --json` (`checks:
    {NAME: {type, interval, ok, at, since, detail}}`), `check.failed` /
    `check.recovered` events on a change, and `flk-check.timer` to run
    them. flkforge could offer an interval with its checks, and its
    status snippets could read `checks` in place of scraping logs.
    Host checks run on the same timer since 2026-11-22 (main
    `8db719c`). `on_failure = "restart"` (with `failures`) and the host's
    `notify` command: in flk 0.22.0 (2026-12-22; health-design.md,
    "As built: restart and notify"). A check of `type = "memory"` and
    the `machine.restart_loop` event (`restart_loop` in a machine's
    JSON): in flk 0.25.0 (2026-12-23); lazyflk and gamebus told,
    flkforge to tell.
    Additive, to tell lazyflk, gamebus and flkforge: check keys
    `on_failure`, `failures`; events `check.restart`, `check.gave_up`;
    reason `check` on machine events; `on_failure`, `failures`,
    `failed_runs`, `restarts`, `gave_up` in a check of `status --json`;
    `action` in a row of `check --json`; host keys `notify`,
    `notify_events`; `flk check --test-notify`.
  - Checks of `type = "disk"` (2026-11-22, main `749544c`;
    history.md): `path`, `max_percent` (in `config_keys`). A volume
    snippet could add one with an interval for the volume's mount point.
  - `[flk] log_max_mb` (2026-11-21, on main since 53483cd; history.md):
    a new key in `help --all --json`'s `config_keys`. A game-server
    recipe could set it when the server logs a lot between restarts.
- [x] **Seed a new volume from the image** (M6, 2026-11-11; history.md).
  `[[mounts]] seed = true`: a volume that's empty when its machine is
  about to boot gets what the image has at `destination`, owners and
  modes included, host-side (debugfs under fakeroot, then `mkfs.ext4 -d`).
  flkforge's core/home-volume can drop its seeding script.
- [x] **flk.toml keys as JSON** (M6, 2026-11-11; history.md).
  `flk help --all --json` has `config_keys`: `{ key, table, name, type,
  default, flk_only, read, doc }` for every key the parser knows, from the
  table its unknown-key warnings use (`lib/flk/config_keys.rb`).
  `00-config` checks the guide names every key flk reads and that the
  listed defaults are the parser's. Not there: the flk version a key
  appeared in (a key's presence in the list is the answer to "does this
  flk support X"; since 0.6.0, `CHANGELOG.md` says which version added a
  key).
- [x] **A `[[mounts]] source` that isn't a volume name passes config**
  (done, on main: a config warning).
  `flk volumes create` takes only `[a-z0-9_]{1,30}`
  (`lib/flk/cli/volumes.rb`), but `flk config show` accepts
  `source = "my-data"` with no warning, so the first sign is the deploy's
  "not enough free volumes" hint, whose `volumes create` then fails.
  Check it in config (an error, or a warning that names the rule), with
  the other image warnings. Found 2026-11-10 from flkforge's question
  (its `core/volume` and a `volume-name` rule match flk's exactly since
  d.flkforge 3d75219; tell flkforge when config checks it).
- [ ] **Ideas, not yet asked for:** `flk config show --file PATH` (check a
  file outside cwd); a `flk ssh config APP` that prints an
  `~/.ssh/config` entry for editors' remote modes (when the image runs
  sshd); per-app LAN addresses for dev boxes are M5's managed extra
  addresses, not a separate feature.

## LAN addresses and failover (PLAN.md M5)

Forwarded ports answer on every address the host owns (the DNAT rule
matches `fib daddr type local`), or only on `bind` addresses (host.toml,
`[flk] bind`). To build:

- [ ] **Managed extra addresses.** Instead of hand-editing netplan, flk-net
  could add/remove listed LAN addresses (`ip addr add ... ` + gratuitous
  ARP) from a root-owned config; doctor checks nobody else answers ARP for
  them (`arping -D`) and that they're outside the DHCP pool (warn only).
- [ ] **A dedicated address** (enshrouded #5; reviewed 2026-11-15, not
  scheduled). A host address given to one machine as 1:1 NAT: what's sent
  to it goes to the machine, and the machine's traffic leaves as it. For
  servers whose ports can't be listed (Enshrouded: Steam networking on a
  random UDP port per start). Notes for the planning session, with a
  by-hand test, the security questions of forwarding everything, and
  other shapes (a routed address, a bridged tap):
  `docs/dedicated-address-notes.md`. Decided: root names the addresses
  that may be dedicated (baked into the helper). Open: what's forwarded
  in. Nobody needs it now: enshrouded found its relay problem was the
  player's own firewall (ufw on the PC, 2026-11-15), and Steam connects
  direct again under today's rules. A low-priority idea until an app
  asks again.
- [ ] **keepalived (VRRP) hooks.** A floating address held by the active
  host: `flk host activate` / `flk host deactivate` (resume or stop-all
  the apps tied to that address) for keepalived's notify scripts, and
  `flk host check --address IP` as its health check (machines running,
  ports mapped). A sample keepalived.conf in `share/help/`.
- [ ] **Data for failover.** The hard part: the standby needs the volumes.
  Steps: copy volumes on a clean stop (`flk volumes sync --to HOST`,
  rsync of the stopped sparse file), then maybe DRBD or shared storage.
  Must make split brain impossible: never start an app whose volume
  another host may hold (a lease/fence, or refuse unless this host holds
  the floating address).

## Snapshots

- [ ] **Volume snapshots.** Backups and extend are done; instant
  snapshots need volumes on a reflink filesystem (an XFS LV for flk's
  volumes: `cp --reflink` is instant, so `pause` mode freezes the VM for
  milliseconds) or LVM thin volumes (root helper). Then: backups to the
  NAS / a second drive as just another `--to`, or rsync/restic of
  backup_dir; an in-guest `sync`/fsfreeze through `flk exec`.
- [ ] **Snapshots of machines** (Firecracker snapshot/restore): suspend and
  sub-second resume. **Picked up again on 2026-12-08** (Dayne: a
  needrestart restart of `flk-tmux.service` after an apt upgrade cost
  every game a cold start). In flk 0.11.0 (2026-12-09).
  Built from `docs/snapshot-design.md`:
  its "Decided" section has Dayne's answers, "Order of work" the steps.
  Steps 1 to 3 are built and tested there. A full-size copy of minecraft
  suspended and resumed cleanly after 2 and 20 minutes ("Measured on a
  real server"). Left: the same trial for each Steam game before it
  gets `on_host_stop = "suspend"` (their Steam session is the unknown),
  a real player on a suspended server, and tests for the refusals that
  need a full disk or an old agent.

## Guest kernels

One guest kernel serves the whole host: `flk setup`
(`libexec/flk-fetch-assets`) downloads Firecracker's CI kernel (6.18.56 on
mud) and its `.config` to `kernel/vmlinux`; `FLK_KERNEL` overrides it, but
for every app at once. flk puts no modules in the guest, so a feature
must be built in (`=y`).

- [ ] **Parked: per-app guest kernels (for `CONFIG_NTSYNC`).**
  enshrouded.flk measured Wine's sync overhead on 2026-11-08 (its
  `docs/ops-log.md`, TODO "Future considerations"). Plain Wine with ntsync
  (`/dev/ntsync`, Wine 11 / recent GE-Proton) would need `CONFIG_NTSYNC=y`,
  which the CI kernel doesn't set. Dayne parked it: revisit only on
  performance problems, and no request is filed. The cheaper option comes
  first and needs nothing from flk: GE-Proton's fsync uses `futex_waitv`,
  which the current kernel has. If ntsync is still wanted after that:
  - `[flk] kernel = "NAME"` (flk only, opt-in): this app's machines boot
    `kernel/NAME/vmlinux` (with its `.config`). Apps without the key keep
    the default, so real apps are unaffected.
  - `flk kernel add NAME PATH|URL` installs one; later maybe
    `flk kernel build NAME --enable NTSYNC`: the CI config's kernel version
    from kernel.org with the extra options (no root, but a compiler
    toolchain, and every kernel update becomes flk's to rebuild). The
    first one, built by hand on mud, is host work (`~/mud`).
  - doctor and `config show` warn when an app names a missing kernel, or
    (with a `.config`) one that lacks an option the app lists; deploy
    says which kernel it boots.
  - Guest side: both inits mount devtmpfs, so `/dev/ntsync` appears by
    itself. Check its mode: the driver should create it 0666 since 6.14
    (unverified). If not, init needs a `chmod` for a non-root USER.
  - *Test:* a `flkt-*` app with `kernel = "ntsync"` sees `/dev/ntsync`
    and can open it as its USER; an app without the key boots the default
    kernel, unchanged.

- [x] **Releases and boots record their kernel** (2026-11-22, main
  `ce7cf79`; history.md, Machines). Left for per-app kernels,
  which need a way to choose one: `flk setup` keeping the previous
  kernel (`vmlinux.prev`) so a machine can go back to it.

## Machines

- [ ] **A roll that finishes without its client** (idea, 2026-12-02; not
  asked for). A deploy killed during the roll stops where it is; the
  machine being updated can be left stopped. It could ignore TERM/HUP
  from `==> Updating` on and finish (or put the machine back). Today:
  `deploy.failed` says where machines were left, `flk help remote` says
  to use tmux.

- [x] **`flk ssh mount`: a running machine's directory mounted on the
  host** (Dayne's idea, 2026-11-17; on main since ed47eab; history.md).
  Follow-ups, none asked for yet:
  - Decided 2026-11-17 (Dayne): no SFTP server in flk-agent; the agent
    stays small. The image brings `sftp-server` (one package) and `sh`.
    Checked that day: all 7 real apps' images have `sh`, none has
    `sftp-server`; none of them needs mounting (the feature is for
    another person's flk host, one app). flkforge was asked to offer the
    package in its dev-box snippets (For flkforge).
  - The stand-in as a public command, an ssh-shaped `flk ssh run HOST
    CMD...`: `rsync -e`, `sftp -S` and `scp -S` then work against a
    running machine with nothing new in flk (tried by hand 2026-11-17:
    rsync both ways and an sftp session through `flk exec --stdin`). fly's
    `ssh sftp get|put|shell` could follow.
  - Mounts are gone after a host reboot (nothing remounts them). If that
    matters: a list to remount from at `flk resume`.
  - sshfs's upstream is in maintenance mode; it's packaged everywhere
    and nothing else mounts SFTP without root.
- [ ] **Grow a root disk without stopping the machine.**
  `flk machine extend` needs the machine stopped (`--restart` does both).
  Firecracker can tell a running guest its drive grew (PATCH
  `/drives/rootfs`), and ext4 grows while mounted, but something in the
  guest has to ask for it: images rarely have `resize2fs`, so flk-agent
  would do the `EXT4_IOC_RESIZE_FS` ioctl itself. Untested; only for
  releases built with that agent. Related: nothing warns before `/`
  fills up (`flk machine stats` could carry the guest's `df /`).
- [x] **A non-root USER runs as root on busybox images** (fixed, on
  main: flk-agent `run-as`, after setpriv, before chroot;
  history.md). Was:
  `share/init.sh` (`start_app`) switches to the image's USER with
  util-linux `setpriv`, else `chroot --userspec`, else it logs
  `WARNING: can't switch to user ...; running as root` and runs the app as
  root. Alpine and other busybox images have neither, so a Dockerfile
  with `USER app` runs as root there, and the only sign is one line in
  the boot log. (Found 2026-11-04 in the flkforge design review.) Worse
  until the R1 valheim #4 work: Alpine 3.20's busybox *has* a `setpriv`
  applet, without `--reuid`; init called it and the app died at boot.
  init now checks for `--reuid` first (so: root, with the warning).
  - *Fix:* the agent already switches users when it's PID 1
    (`agent/init.go`, `lookupUser`). Give it a mode init.sh can exec,
    e.g. `/flk/agent run-as USER -- /flk/cmd` (resolves names from the
    image's /etc/passwd and sets the groups), and try it after setpriv and
    before chroot. Without the agent (no Go on the host), keep today's
    order. Also warn at build/deploy (For flkforge: image warnings) so it
    isn't only in the boot log.
  - *Real apps:* this changes behaviour on their next deploy only if
    their image has a non-root USER and no setpriv. From their
    Dockerfiles: the four games are Ubuntu-based (util-linux, so setpriv)
    and mqtt-flk (Alpine) sets no USER. Confirm with
    `flk -a APP exec sh -c 'cat /flk/user; command -v setpriv'` before
    merging.
  - *Test:* `43-volume-owner` boots an Alpine image with `USER app` and
    expects the fallback warning today; with the fix, its CMD should
    print `id -u` = 1100, not 0.

- [ ] **flk's tmux server keeps its groups.** The server now stays up when idle
  (for the exit hook). If it lacks `kvm` and no machines run, flk restarts it
  by itself; with machines running it still says to stop them and run
  `tmux -L flk kill-server`.
- [ ] **Huge pages on a real pool.** `[[vm]] huge_pages = "2M"` is built
  and tested without a pool; booting on one needs root to reserve it
  (`tests/cases/45-hugepages.sh` runs when a pool exists).

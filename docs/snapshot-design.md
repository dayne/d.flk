# Machine snapshots: suspend and resume (design draft)

**Status: parked by Dayne on 2026-12-05, to pick up later. Nothing is
built.** The design is agreed as far as "Decided" at the end says; start
at "Order of work", step 1. Drafted 2026-11-24. The numbers under
"Measured" are from a spike on mud that day, driving Firecracker's
snapshot API by hand on a `flkt-snap` app; no flk code changed. Points
marked *(not verified)* come from Firecracker's documentation or from
memory, not from that spike. "Open" at the end lists what Dayne decides.

## What it's for

A machine is either running or cold. Stopping it throws away everything
in memory; starting it is a boot plus the app's own start (a JVM warming
up, a world loading, Wine and Steam for Enshrouded).

A snapshot writes the machine's memory and device state to disk and ends
the Firecracker process. Starting the machine again loads that file, and
the guest goes on from the instruction it was paused at.

Uses on mud, in the order they'd be built:

1. **Suspend one machine by hand** and start it again later:
   opencode-sandbox (its value is running processes and open sessions),
   and parking a game nobody is playing to free its RAM (valheim-flk,
   gate-flk, ncm sit stopped today).
2. **Host shutdown and reboot**: `flk stop-all` suspends the apps that
   ask for it, `flk resume` restores them, and a kernel update costs the
   games seconds instead of a cold start each.
3. Later, not in this design: suspend when idle and wake on connect
   (fly's `auto_stop_machines = "suspend"`). It needs something on the
   host listening on the app's port while the machine is down, which flk
   doesn't have.

Not for:

- **Backups.** The snapshot holds memory, not disks. It is useless
  without the exact disks it was taken with.
- **A checkpoint to go back to.** That needs a copy of every disk at the
  same instant: volume snapshots first (TODO.md, Snapshots).
- **Moving a machine to another host** (M5). A snapshot is tied to the
  CPU, the Firecracker build and the paths of this host *(not verified)*.
- **Starting several machines from one snapshot.** Two guests with the
  same memory share random state, machine ids and open connections.

## Measured (mud, 2026-11-24, Firecracker 1.17.0)

Test machine: 2 CPUs, `memory_mb = 6144`, a Python process holding 4G of
touched memory behind an HTTP server, no volumes.

| Step | Result |
|---|---|
| Cold boot until the app answers | about 6s (4.9s of it the app filling memory) |
| Pause | 14ms |
| Write the snapshot (`Full`) | 2.7s: a 6.0G memory file and a 26K state file |
| Restore, memory file in the host's page cache | 45ms from starting Firecracker to the first HTTP answer |
| Restore, memory file evicted from the cache | 90ms |
| Read every page of the 4G after a restore | 1.4s cached, 2.4s from disk, then 0.02s |

What it showed:

- **It works with what flk already does**: the same tap, IP and MAC, the
  same drive paths, the vsock socket made again at load. No change on
  the host's network side.
- **The memory file is `memory_mb` in size, whatever the guest uses**,
  and Firecracker writes it whole (6.1G on disk for 4G in use).
- **Loading is lazy.** Firecracker maps the file and the guest's pages
  come in as they're touched, which is why the restore takes
  milliseconds. The file therefore has to stay until the machine stops.
- **The guest's clock stops.** After the restores it was 22s and 96s
  behind the host and stayed there. Something has to set it.
- **The same snapshot loads twice** if the root disk is put back as it
  was. flk won't offer that (see "One snapshot, used once").
- **Firecracker won't write the memory file to a pipe** (`Cannot perform
  truncate on the memory backing file`), so nothing can be compressed
  while it's written.

Not measured: a machine with volumes, `flk exec` after a restore, a real
JVM or game server, a restore after a real host reboot, huge pages.

## Measured on a real server (nexus, 2026-12-08, Firecracker 1.18.0)

Step 2 of the order of work. A copy of `minecraft-flk` as `flkt-mc`:
the same image, 4 CPUs, `memory = "11gb"`, an 8G pre-touched heap, the
world from the backup of 2026-12-07 (22GB used), Fabric with Geyser. On
nexus, because mud had 10G of memory free and the copy takes 9.4G; its
disk is NVMe with btrfs. No ports to the LAN and no players: the world
ticked 256 force-loaded chunks instead (`pause-when-empty-seconds=-1`
in the copy).

| | Away 2 minutes | Away 20 minutes |
|---|---|---|
| Suspend, all of it | 6.9s (6.7s writing) | 6.6s (6.4s writing) |
| Memory file on disk, of 11G | 3.0G | 4.4G |
| `machine start` returned after | 0.26s | 0.32s |
| First answer to a status ping, from the start | 0.31s | 0.52s |
| Guest clock against the host's | same second | same second |
| A TCP connection held open across it | still answered | still answered |
| `save-all flush` after | 0.4s | 0.4s |
| Tick time after (target 50ms) | 0.5ms, empty and paused | 1.9ms, P99 2.7ms: as before |
| Lines in the server's log about it | none | none |

For comparison: a cold boot until Geyser's last line took 18s there,
with nobody's chunks to load, and a graceful stop 8s.

What it showed:

- **Minecraft doesn't notice.** No watchdog (`max-tick-time` is 60s and
  it was away 20 minutes), no "Can't keep up", no error, no restart by
  mc-run. Java measures ticks with the monotonic clock, which doesn't
  move while suspended; only the wall clock jumps, and the agent sets
  it. Uptime in the guest went on from where it was.
- **The write takes the same time whatever the guest holds** (the file
  is written whole, 11G in about 6.5s on that disk), so `memory_mb`
  and the disk's speed give the suspend time. The holes decide the
  space: a pre-touched but mostly empty heap is zeros. A server that
  has run for days will be nearer 11G.
- **zstd -3 made 553M of the 3.0G in 7.5s** (4 threads): as long again
  as the suspend. Right to leave it out of version 1.
- **A resumed machine starts small**: its Firecracker held 1G after the
  first resume and 2.2G two minutes after the second, against 9.4G
  before. Pages come back as they are touched.
- **An idle TCP connection survives.** One held from the host with
  nothing sent while away still got its answer after 20 minutes. A
  player's client sends keep-alives and gives up after 30s, so players
  are still disconnected; the server only learns it after the resume.
- The volume passed `e2fsck -fn` after two suspends, the resumes and a
  graceful stop.

Not shown: players (nobody could join the copy), Bedrock clients, a
heap filled by days of play, mud's own disk for 11G (6G took 2.7s
there in November), and the Steam games (enshrouded, valheim,
vintagestory, spaceengineers), which hold a session with Steam that
may not outlive the freeze. Each wants its own copy before it gets
`on_host_stop = "suspend"`.

## Size and write cost: gzip, zstd, or holes

The memory file is the cost of this feature: `memory_mb` of disk per
suspended machine (11G for minecraft-flk), written at every suspend. The
question was whether gzip would cut both the size and the writing.

Measured on a 6.0G memory file made for the purpose: 2G never touched
(zeros), 2G random bytes (can't be compressed), 2G text-like records
(compress well). The file was in the page cache, the output went to the
same disk, 8 cores.

| Method | Time | Size on disk |
|---|---|---|
| none (as Firecracker writes it) | 2.7s (the write itself) | 6.1G |
| sparse copy (`cp --sparse=always`) | +1.3s | 4.2G |
| `gzip -1` | +57s | 2.6G |
| `gzip -6` | +81s | 2.4G |
| `zstd -1` | +4.0s | 2.2G |
| `zstd -1 -T0` (all cores) | +2.9s | 2.2G |
| `zstd -3 -T0` | +3.1s | 2.2G |
| back to a file: `gunzip` | 12.5s | |
| back to a file: `zstd -d --sparse` | 3.2s | |

What that says:

- **gzip is the wrong tool here.** The disk takes 2.3GB/s; gzip manages
  about 100MB/s on one core. It makes a suspend 20 to 30 times longer,
  not shorter, and ends up larger than zstd.
- **No compressor saves writing**, because Firecracker can't write to a
  pipe: the full file is written first and compressed after. Compression
  adds time and, until the raw file is removed, disk.
- **A compressed file can't be mapped.** It has to be written back out
  in full before the load: 3 to 4s with zstd for 6G, against 90ms. That
  gives up the lazy restore, the best property measured.
- **Holes are nearly free and cost nothing at restore.** Dropping the
  all-zero blocks took the file from 6.0G to 4.2G, it stays a normal
  file that Firecracker maps, and the bytes compare equal. In place,
  that is `fallocate --dig-holes` *(the in-place form wasn't timed; the
  sparse copy was)*.
- **How well real memory compresses isn't known.** The 2.2G here is the
  2G of random bytes plus almost nothing for the rest; a JVM heap or a
  game's memory is neither. It needs a snapshot of a real server to say.

Decision proposed:

1. **Version 1: no compression. Write the file, then dig holes.** The
   restore stays at tens of milliseconds, and a machine sized well above
   what it uses gets most of the saving anyway.
2. **Later, if disk is the problem: zstd for machines parked for long**,
   never gzip. `flk machine suspend --compress`, or a pass some time
   after the suspend, turns `mem` into `mem.zst`; the start writes it
   back first and says how long that takes. This is a trade of seconds
   at start for gigabytes at rest, right for a sandbox parked for a
   week, wrong for a host reboot. Decide after measuring a real server.
3. **The other way to make it smaller is in the guest**: have it give
   back free memory and page cache before the snapshot (Firecracker's
   balloon), so those pages are zeros and become holes *(not verified,
   and flk has no balloon today)*. Parked.

`memory_mb` itself is the first lever: a machine given 11G that uses 6G
writes 11G.

## How it works

### Suspend

`flk machine suspend ID`, for a running machine:

1. Refuse early if: the machine has `huge_pages` (see "Limits"), its
   agent can't set the clock (it booted before this feature), a backup
   has it paused, or the disk hasn't room for `memory_mb` plus a margin.
2. Ask the guest to `sync` (through flk-agent), so that if the snapshot
   is ever lost the disks are as good as they can be.
3. Pause (`PATCH /vm`), then `PUT /snapshot/create` with
   `snapshot_type: Full`, into `machines/ID/snapshot/` as `state` and
   `mem`, mode 0600 (it is the guest's memory: secrets included).
4. End the Firecracker process and tidy as `VM.stop` does (tmux session,
   pid file, sockets), then dig the holes and write `snapshot/meta.json`
   last: the file that makes the snapshot count.
5. `Ports.sync!`, so its host ports go as on a stop. Event:
   `machine.suspended`.

If any step fails before the process is ended, flk resumes the guest and
the machine keeps running. `desired_state` becomes `suspended`.

### Start

`flk machine start ID` (and `flk resume`, the exit hook, every path
through `VM.start`) on a machine with a snapshot:

1. Check the snapshot still fits (next section). If it does:
2. Launch Firecracker in the tmux session as today, with the log pipe,
   but skip the config drive, boot source and drives, and
   `PUT /snapshot/load` with the memory file as a `File` backend and
   `resume_vm: true`.
3. Set the guest's clock through flk-agent, and write `--- flk: resumed
   ID at TIME (suspended for N) ---` to console.log.
4. Unlink `snapshot/` (see below), `Ports.sync!`, event
   `machine.resumed`.

It is the same boot going on: `started_at`, the kernel on record and
`checks.json` stay, and `resumed_at` is added. `flk logs --boot` still
starts at the boot line.

### One snapshot, used once

The disks move on the moment the guest runs again, so the snapshot is
spent at the load. flk unlinks its files right after a load that worked.
Firecracker keeps the memory file open and mapped, so:

- a restored machine holds up to `memory_mb` of disk, unseen by `du`,
  until it next stops. `flk disk` should count it;
- a crash after the load leaves no snapshot, and the next start is a
  cold boot from disks in the state of a power cut, which is the truth.

### When the snapshot no longer fits

`meta.json` records what the snapshot depends on: the release, the
Firecracker binary (version and sha256), the machine's spec (`vm.json`),
the config drive's sha256, and the size and mtime of the root disk and
of each volume file once Firecracker has exited.

**A snapshot holds state the disks don't have** (a game world not yet
saved). Losing it equals pulling the plug on the app. So the rule is:

> flk never drops a snapshot quietly. It restores it, or it refuses and
> says what to do.

- **Anything that would change the machine while suspended** restores it
  first and then does what it does today to a running machine, a
  graceful stop included: `flk deploy`, `flk secrets set` without
  `--stage`, `flk machine stop`, `flk machine destroy`, `flk scale`
  down, a stop-mode backup or `flk volumes restore`, `flk files` writes.
  Reads (`flk files ls/cat`, `live` backups) see the disks as they are,
  which is crash-consistent, and say so.
- **A snapshot that can't be loaded** (Firecracker was upgraded, a disk
  changed behind flk's back, the load fails): `flk machine start`
  refuses and names the reason. `flk machine start ID --cold` drops the
  snapshot and boots, and its event says state was lost.
- **`flk setup`** refuses to replace the Firecracker binary while a
  machine is suspended (start and stop them first, or `--force`), and
  `flk doctor` lists suspended machines whose snapshot no longer fits.
- **`flk resume` at boot** can't ask anyone. For a snapshot that doesn't
  fit it leaves the machine suspended and emits `machine.resume_failed`,
  rather than choosing to lose state at 3am. *(Open: or boot it cold.)*

### The clock

The guest's wall clock resumes at the pause and doesn't correct itself
(measured). After the load flk sets it through flk-agent: a new request
with the host's time, since an image can't be relied on to have `date`.

Guest changes reach a machine only at its next boot (PLAN, rules), so a
machine that booted before this feature has an agent that can't do it.
Suspend refuses for such a machine: "boot it once more (`flk machine
restart`) to suspend it". No snapshot with a wrong clock is ever made.

The monotonic clock doesn't jump, so timers in the app see no gap; the
app's view of wall time jumps forward once, as after an NTP step.

### What the app sees

A freeze, then the world has moved on. Connections it held are dead on
the far side: clients reconnect; the app's own outbound sessions (Steam,
an MQTT bridge) must notice and reconnect by themselves. **Whether each
game server does that well is the main thing not known**, and it decides
use 2. It is tested per app, on a copy, before that app gets the option.

### Everything else that looks at a machine

- **State.** `state` gains `suspended` (no process, a snapshot that
  counts). `flk status`, `flk machine list` and `flk context` show it
  with the snapshot's time and size.
- **Restart policy and the exit hook.** A suspend isn't an exit: the
  `stopping` marker covers it, and no pid file is left.
- **Checks.** A suspended machine isn't run and isn't failing, like a
  stopped one. After a resume a check's first try waits for its
  `grace_period` again.
- **Backups.** A scheduled backup of a suspended machine's volume copies
  the file as it is (what `live` mode does to a running one) and records
  that. It doesn't restore the machine to stop it.
- **Events.** `machine.suspended`, `machine.resumed`,
  `machine.resume_failed`.

## Interface

| | |
|---|---|
| `flk machine suspend ID` | snapshot and end the process. `--json` for the result. Ends with `Next: flk machine start ID` |
| `flk machine start ID` | restores if a snapshot is there and fits; says "resumed" or "started" |
| `flk machine start ID --cold` | drop the snapshot and boot |
| `[flk] on_host_stop = "suspend"` | opt-in per app: `flk stop-all` suspends its machines; `flk resume` restores them. Default `"stop"`, today's behaviour |

- No `flk machine resume`: `flk resume` already means "bring back what
  stop-all stopped", and one start verb that does the right thing is
  easier for tools.
- `flk stop-all` falls back to today's graceful stop for a machine it
  can't suspend (no room, huge pages, an old agent, the write failing)
  and says so. The shutdown unit allows 330s (`TimeoutStopSec`);
  machines suspend in parallel and share the disk, so stop-all checks
  the sum of their memory against free space and against that time
  before it starts, at the measured 2.3GB/s as a first guess.
- JSON, all additive: `state: "suspended"`, `desired_state:
  "suspended"`, and on a machine `snapshot: { at, bytes, apparent_bytes,
  fits, why }` or null, `resumed_at`. A new value of `state` is the one
  change a reader could trip on: it goes to lazyflk ("For lazyflk"),
  flkforge and gamebus with the commit, as usual.
- Real apps are unaffected until someone runs `suspend` or sets the key.

## Limits in version 1

- **No huge pages.** Suspend refuses a `huge_pages` machine: restoring
  one needs a page-fault handler process, not a mapped file *(not
  verified)*. minecraft #8's note already expected this. It matters for
  minecraft-flk if it ever moves to the 2M pool.
- **One host, one Firecracker build.** An upgrade in between means
  start-and-stop first.
- **Disk.** Room for `memory_mb` per suspended machine under
  `FLK_HOME`. mud's restic backup should skip `machines/*/snapshot/`
  (a note for `~/mud`).
- **No compression** (above).

## Order of work

1. **`flk machine suspend`, restore in `VM.start`, `--cold`**, with
   `meta.json`, the fit check, the agent's set-clock request, the state
   and its JSON, the events, holes. Tests on `flkt-*` apps: a counter in
   memory survives; a volume written before the suspend and after the
   resume is intact (`fsck` clean); `flk exec` works after; the clock is
   right within a second; each "restore first" command; a changed disk
   and a changed binary refuse; `--cold` boots; no room refuses and the
   machine keeps running.
2. **Measure a real server** (done for minecraft, 2026-12-08: "Measured
   on a real server"): a copy of a game as a `flkt-*` app
   (`mcshadow` is too small to tell): suspend time, holes, zstd ratio,
   and how it behaves after 2 and after 20 minutes away.
3. **`[flk] on_host_stop = "suspend"`**: stop-all and resume, the
   fallbacks, the time and space check. Test with
   `13-host-restart.sh`'s method.
4. Parked: zstd for long-parked machines, the balloon, suspend when
   idle with wake on connect, huge pages.

## Decided (Dayne, 2026-12-05)

- **Compression:** none in version 1 (not gzip); zstd only later, for
  long-parked machines.
- **A snapshot that doesn't fit at boot:** the machine stays suspended
  and flk says so. It does not boot cold on its own.
- **`flk machine stop` on a suspended machine:** restore, then stop
  gracefully. Nothing is lost; it takes a restore and the app's
  shutdown.
- **Where snapshots live:** in the machine's directory. No
  `snapshot_dir`.

## Open (Dayne)

- **Which apps get `on_host_stop = "suspend"`**, after step 2 of the
  order of work shows how each behaves.

## Before picking it up

Written against main as of 2026-11-24. Since then main gained remote
hosts (`-H`, `[flk] host`), checks while running, `[deploy] before_roll`
and the `deploy.failed` event of an interrupted roll. Read the design
against those first: a suspended machine on a peer, `flk check` and the
check timer on a suspended machine, and a deploy to an app with one.

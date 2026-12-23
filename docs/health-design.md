# Health while running (design draft)

**Status: steps 1 and 2 of the proposal are built (2026-11-20, on main
since a4654bc): `flk check`, the results in `flk status`, the change
events, `interval` with `--due`, and `flk-check.timer`. Step 3, host
checks, is built too (2026-11-22). What was built and what was decided
on the way is under "As built" below. Of the per-machine watches, disk
fill is built as a check type (`type = "disk"`, 2026-11-22). Acting on a
failure (`on_failure = "restart"`) and the host's notify command are
built (2026-12-22, "As built: restart and notify" below), and so are
memory in the guest and restart loops (2026-12-22, "As built: memory
and restart loops"). Not built: the MQTT bridge.** Drafted 2026-11-11. Decided with Dayne that day: checks report
and don't act; the MQTT bridge waits until its purpose is clearer. M6
step 3 built the check kinds that run at deploy (`exec`, `udp`,
`[deploy] preflight`); this is the part after that: who runs checks while
the apps run, what else it watches, and how lazyflk, gamebus and MQTT
read the results.

## As built: memory and restart loops (2026-12-22)

Decided with Dayne that day: memory is a check type an app asks for
(like disk), and a restart loop is an event flk sends by itself.

- **`type = "memory"`**, `max_percent` (default 90): `cat /proc/meminfo
  /proc/vmstat` in the guest through flk-agent as root. In use is
  MemTotal minus MemAvailable. The `oom_kill` count of vmstat is kept
  per boot in `machines/ID/oom.json`; a higher count than last time
  fails that one run ("the kernel killed a process for memory", with
  the name from the console log when it is there). A run by hand
  (`flk check`) sees and records it like the timer's.
- **`machine.restart_loop`**: the policy's count in a row starts over
  after 10 minutes up, so a machine that falls over every quarter of an
  hour is restarted for ever and `machine.gave_up` never comes. flk now
  keeps the times of the policy's restarts (`restart_times` in the
  machine's record) and sends the event at the third within an hour,
  once per loop; it goes on restarting. `restart_loop: {at, restarts,
  window_secs}` in a machine's JSON while it lasts, a "keeps falling
  over" step in `flk context`, and the event is among notify's
  defaults. A start by a person, a deploy, or an hour with fewer than
  three restarts ends it.

## As built: restart and notify (2026-12-22)

Decided with Dayne that day: restart after 3 failed runs in a row, give
up after 3 restarts, and a host-wide notify command for problem events.

- **`on_failure = "restart"`** on a check with an `interval` (not
  `log`), with `failures = N` (default 3). Each recorded failure counts
  in the result (`failed_runs`, this boot). Only the scheduled run
  (`flk check --due`) acts: a person typing `flk check` never restarts
  a machine. The restart is `VM.stop` and a boot under flk's lock,
  taken without waiting: while a deploy or a backup holds it, the next
  minute asks again. Events: `check.restart` (fields `check`,
  `failed_runs`, `restart`, `of`), then the machine's own with reason
  `check`.
- **The limit** lives beside the results in `machines/ID/check-acts.json`
  (`{NAME: {restarts, gave_up}}`), because results belong to one boot
  and the restarts are boots. After 3 restarts the next time the count
  is reached sends `check.gave_up` once; a pass removes the entry.
  After a restart the check waits out its `grace_period` again, so
  three restarts take at least 3 x (grace + failures minutes).
- **`notify = "CMD"`** and `notify_events` in host.toml. `Events.emit`
  starts the command detached (its own process group, `timeout 60`),
  the event as JSON on stdin with `host` added; output and a line per
  failure go to `STATE/notify.log` (emptied past 1MB). Default types:
  check.failed, check.recovered, check.restart, check.gave_up,
  host.problem, host.recovered, machine.gave_up. `flk check
  --test-notify` runs it in the foreground with a `notify.test` event
  (never stored, not an event type). Per-app hooks were not built
  (Dayne: host-wide only).

## As built (2026-11-20)

- **Results** live in `machines/ID/checks.json`: `{ "boot": the
  machine's started_at, "checks": { NAME: { ok, at, since, detail } } }`.
  They belong to one boot: after another boot the file no longer matches
  and counts as empty, so `VM.start` didn't have to change. A deploy
  writes what its own checks found; `flk check` writes the rest.
- **One try, confirmed once.** `flk check` tries each check once; a
  failed try is repeated after 2s before it counts, so one slow answer
  from a busy game server isn't an event.
- **Events only on a change**, and once even when two flk processes see
  it (the store is locked per machine): `check.failed` (it passed before,
  or it's the boot's first result), `check.recovered` (new), and
  `check.passed` for the first pass since a boot, so a follower hears
  "ready" after a host reboot too, not only after a deploy.
- **Due** (`--due`): only checks with an `interval`. The first try of a
  boot waits for the check's own `grace_period`; after that, every
  `interval` (15s early rather than a minute late). A failing check is
  tried at every run, so recovery shows within a minute whatever the
  interval. A `log` check that passed isn't read again this boot.
- **Not a failure**: a check that hasn't passed yet inside its
  `grace_period` after a boot ("starting"); a machine that stopped or
  booted again during the try; one flk is stopping (`stopping` marker);
  one paused for a backup (Firecracker says `Paused`). None is stored.
- **The log check reads the whole boot** (as `flk logs --boot`), not the
  deploy's last 256KB, so a chatty server's ready line is still found.
  The deploy-time check is unchanged.
- **The runner** is `flk-check.service` (oneshot, `flk check --all
  --due`) on `flk-check.timer` (`OnCalendar=minutely`), installed by
  `--install-service`. It writes `STATE/check-run.json` each run.
  `flk doctor` (and so `flk context`) warns when some machine's checks
  have an interval and the timer isn't installed or hasn't run for 5
  minutes; with no interval anywhere it says nothing.
- **Exit code 2** from `flk check` when a check it ran is failing (the
  unit counts 2 as success). `flk context` lists a failing check as a
  `problem` step.
- **`interval` was a fly key flk ignored**; it now means what it means
  on fly. No real app had it, so nothing started running on its own.
  The timer's shortest period is a minute: a shorter interval runs every
  minute.

## As built: host checks (2026-11-22)

- **They are doctor's checks**, not a second list. Each doctor check
  got an `id` that names what is checked and stays the same while its
  label's wording and numbers change (`bridge`, `port_helper`,
  `disk:/data`, `address:10.47.11.3`, `service:flk-net.service`...);
  `flk doctor --json` has it. A check that finds several problems
  repeats its id, and counts as its worst.
- **Results** live in `STATE/host-checks.json`: `{ at, checks: { ID: {
  status, label, hint, since } } }`. Only `flk check` writes it (`--host`
  by hand, `--all --due` on the timer, every 5 minutes); `flk doctor`
  and `flk context` look for themselves and send nothing, so lazyflk's
  polling isn't a runner.
- **Events on a change**: `host.problem` when a check that passed warns
  or fails, or a warning becomes a failure; `host.recovered` when it
  passes again, or doctor no longer reports it (its subject is gone).
  `app` and `machine` are null. The first run takes stock and sends
  nothing: a host that has warned for months has no news.
- **A new problem is looked at twice**, 3 seconds apart, and counts
  only if both looks find it (a machine's failed check is tried twice
  too).
- **Rows** of `flk check --host --json` have the fields of a machine's
  check: `name` (the id), `type: "host"`, `what` (the label), `detail`
  (the fix), `status`. `ok` is false, and the exit code 2, only for a
  failure: a warning is an optional thing that's off, as in doctor.
- **Two checks were added** for what the draft listed and doctor didn't
  know: room on the disks under flk's state and volumes
  (`disk_warn_percent`, 90), and the age of the newest backup of each
  backed-up volume (`backup_warn_days`, unset: flk doesn't know when
  backups should run, so it says nothing until told). Podman storage
  growth isn't checked.
- **The watcher**: with the timer installed, doctor warns when it
  hasn't run for 5 minutes, now also when no app has an interval.
- **Found on the way**: doctor counted machines on another tmux socket
  (the tests') as "not in a flk service". On a host that runs the test
  suite the scheduled run still sees what the tests' apps do to the
  host (their volumes' disks, their bind addresses), because tests
  share the state dir.

## As built: disk fill in a machine (2026-11-22)

A check type, not something flk does to every machine by itself: an app
asks for it, as for every other check, so machines that didn't ask are
never run commands in. `[checks.NAME] type = "disk"`, `path` (default
`/`), `max_percent` (default 90). flk runs `df -P -k PATH` in the guest
through flk-agent as root and fails the check when the filesystem is
that full or more: "/data is 93% full (limit 90%), 68MB free". An image
without `df` fails it with df's own error, at the deploy that adds the
check. The host can't measure this from outside: a mounted ext4 image's
free count on disk is stale. Inodes aren't looked at.

## The problem

Checks run only during a deploy. After that, `flk status` says a machine
is `started` (its Firecracker process is alive), not that the app inside
answers. A game server that hangs with its process up looks fine to flk,
lazyflk and gamebus (enshrouded #3). Today the game repos' own status
tools scrape logs to find out.

flk has no daemon: every command runs and exits. The boot service
(`flk-tmux.service`) and the exit hook start machines and handle a machine
whose process dies (`machine.exited`, `machine.gave_up`). Nothing runs on
a schedule except the games' cron backups.

## Proposal: `flk check`, then one host timer

Revised from "a `flk-health` daemon" after a closer look. Build it in
three steps; each is useful by itself.

1. **`flk check [APP | --all]`**: run the checks of each running
   machine once, now. Store the last result per machine and check
   (`machines/ID/checks.json`: `{NAME: {ok, at, since, detail}}`), and
   emit `check.failed` / `check.recovered` events only when a result
   changes. `flk status --json` shows the stored results with their age.
   This is the whole engine, and it's testable in the fast tests. A user
   or lazyflk can run it by hand.
2. **One timer per host**, installed by `setup-host.sh --install-service`
   next to the boot units: `flk check --all --due` every minute. `--due`
   runs only the checks whose `interval` (opt-in per check, e.g. `"5m"`)
   has passed. It's a oneshot, not a daemon: nothing to crash or leak,
   the same code path as step 1, and the same user and state as every
   other flk command. The cost is one Ruby start a minute.
3. **Host checks** in the same run (below), emitting `host.*` events on a
   change.

Why not the other runners:
- A systemd timer per app: N units to keep in step with app configs
  (launch, destroy, config changes, a rename), for no gain over one timer
  that reads every app's config.
- A long-running `flk-health` service: needed only for checks more often
  than once a minute, or for state held in memory. Neither applies.
  Keep the name and the M5 role (`flk host check` for keepalived) in
  mind; a oneshot serves that too.
- The guest checks itself through flk-agent: no use when the guest is
  wedged, which is the case that matters most. It also needs every guest
  rebooted onto a new agent, and it can't do host-side kinds (tcp from
  outside, udp). Exec checks still run in the guest, but the host
  decides when.

### Decisions to make

- **Checks report; they don't act** (decided 2026-11-11). A failed interval check changes
  status and emits an event. It doesn't restart a machine. An opt-in
  `on_failure = "restart"` (after N failures in a row) can come later,
  once the reporting has run on the real apps for a while. Restarting a
  game server with players on it is not something to do by default.
- **The log check stays a boot fact.** It passed once this boot, so it
  stays passed. tcp, http, udp and exec run again each interval.
- **Grace after a start**: an interval check doesn't run until the
  machine has passed its deploy checks, or a set time after boot has
  passed for machines started without a deploy, so a slow game boot isn't
  a failure.
- **Who watches the watcher**: record the last run in `STATE`.
  `flk doctor` and `flk context` say when the timer isn't installed, or
  hasn't run in 5 minutes while apps have interval checks. Otherwise
  stale results look healthy.
- **Paused, stopped and on hold**: skip checks while a machine isn't
  meant to answer, such as during a backup with a stop, during a deploy,
  or while paused.

## What else it could watch

Each item is a check result or a `host.*` event on a change, never a new
kind of output. They're listed with the most useful first.

Per machine (exec through the agent, so only on guests with it):
- Volume and root disk fill (`df` in the guest). A full volume is the
  most likely way a game server dies quietly.
- Memory pressure in the guest (`/proc/meminfo`, OOM kills in the
  kernel log).
- A restart loop: several `machine.restarted` in a short time. flk
  already gives up after a limit (`machine.gave_up`), so this is an
  earlier warning.

Per host (what `flk doctor` knows today, run on a schedule):
- Free space where flk keeps images, volumes and backups.
- Backups: none succeeded within the schedule (with a margin), or the last
  copy off the disk failed. A silent cron failure is the risk now.
- The boot units and network (bridge, NAT) still in place after an OS
  update.
- Podman storage growth (`flk images prune` suggests itself).

Not in scope: CPU and network graphs, history, or alert routing. That
belongs to a monitoring tool. flk reports state and changes, and others
store, graph and notify.

## lazyflk

lazyflk reads; it never runs checks on a schedule. It's a UI that's
open only some of the time, so it can't be the runner. What it gets:
- A health mark per machine in the tree, from `checks` in
  `flk status --json` (its TODO already plans this, "Health while
  running").
- `check.failed` / `check.recovered` / `host.*` through the `events -f
  --json` stream it already follows, for Needs attention.
- A "Check now" key that runs `flk check APP`.
- The "runner not installed" or "stale" note from `flk context --json`
  (a next step with `kind`).

All of it is additive JSON, so record it in "For lazyflk" as usual.

## MQTT: outside flk core

flk core stays free of a broker. flk's integration surface is its event
log and JSON (`events -f --json`, `status --json`); whatever publishes
to MQTT reads those. Reasons:
- Every flk host would need a broker or a dead config option, and flk's
  install and tests would gain a network dependency.
- The broker on mud is itself a flk app (`mqtt-flk`). flk depending on
  one of its own apps to report its own health is circular: when flk is
  in trouble, the broker may be too.
- It already works this way: gamebus follows flk's events and publishes
  game status to MQTT and Discord.

Where the bridge lives:
- **gamebus, extended** to forward `check.*` and `host.*` events for its
  games. Cheap, and it fits the games now. But gamebus is about games,
  and it wouldn't cover `mqtt-flk` or `opencode-sandbox`.
- **A small separate bridge** (`flk-mqtt`, or a gamebus mode for every
  app): `events --all -f --json` to `HOST/flk/APP/...` topics, plus a
  retained per-machine health topic. This is better if Home Assistant or
  anything other than games should see flk's health. Its home is a
  separate repo, as with gamebus.
- Optional later, in flk: a generic `[host] notify = "CMD"` hook that
  runs a command with the event as JSON on stdin when a check changes.
  It needs no broker and covers ntfy, mail or `mosquitto_pub` from a
  script, without anything having to follow the stream. Add it only if a
  follower turns out to be a burden.

Deferred (2026-11-11) until its purpose is clearer. Leaning: flk emits; a separate bridge publishes. Start by
extending gamebus for the games, and split a generic bridge out when a
non-game consumer wants it.

## Order, when it's picked up

1. M6 step 3 (deploy time): `exec`, `udp`, `[deploy] preflight`.
2. `flk check` with `checks.json`, `status --json` `checks`, and the
   change events (`check.recovered` is new).
3. The host timer with `--due` and `interval`, plus the doctor and
   context notes for a stale or missing runner.
4. Host checks (`host.*` events).
5. lazyflk and gamebus pick them up, each in its own repo.
6. Maybe later: `on_failure = "restart"` and a `notify` hook.

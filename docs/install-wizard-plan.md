# Installing flk for a user without sudo: plan

**Status: steps 1 to 6 are built and on main (2026-12-05).
Step 7, the trial on the Ubuntu server, is next.
See "As built" at the end for where it differs from the plan.** Reviewed with Dayne that
day; "Decided" lists what he agreed to. Points marked *(to verify)* are
my reading of the code, not something I ran.

## The goal

One launch for the person who will use flk, one launch for the person
with sudo, on a clean system. Each explains every step before it does
it and asks. The person who uses flk may have no sudo at all: their
wizard then says exactly what the admin has to run, waits, and goes on
by itself when that is done.

First real target: a remote Ubuntu server, flk user without sudo, a
second person running the sudo part.

## What is wrong today

A fresh install takes about three sudo commands, two re-logins and three
or more runs of `flk-sanity.sh` (`share/help/install.md`). For a user
without sudo:

1. **The admin's run sets up the admin.** `setup-host.sh` takes the user
   from `SUDO_USER`: taps, the kvm group, the sudoers rule and the
   units' `User=` all go to whoever typed sudo, unless they knew to pass
   `FLK_USER=`. Nothing is shown first.
2. **The boot unit runs the user's file as root.** `flk-net.service` has
   `ExecStart=CHECKOUT/setup-host.sh`, and the checkout is the user's.
   Editing it gives root at the next boot. (The port helper already has
   a root-owned copy for this reason.)
3. **Every fix reads "sudo ..."**, some with a relative path, as if the
   reader could run it.
4. **Sanity never says "ready"**: its ufw and Docker checks need `sudo
   -n`, so they stay warnings.
5. **No plan to review**: sudoers, groups, firewall rules and sysctl are
   changed without being listed first.

And for everyone: plain `setup-host.sh` does half the job and tells you
to run it again; packages are a separate sudo step though sanity knows
the list; the package list is kept in three places.

## Decided (Dayne, 2026-12-05)

- A root-owned copy of the networking script; the boot unit runs that,
  not the checkout. Costs one `--install-service` run on mud and on
  nexus, and one after any flk update that changes the script.
- The admin part installs the required packages, and offers Go and
  sshfs as optional.
- One new script for the user (`install.sh`); `setup-host.sh` stays the
  admin part, so existing documents, hints and units keep working.

## The two parts, as they will look

**The user runs** `./install.sh` in the checkout:

    flk install: for dayne on ubuntu-box (Ubuntu 24.04)

    1. Packages            missing: ruby tmux podman nftables fakeroot     needs root
    2. Host setup          kvm group, bridge, 16 taps, NAT, port helper,
                           boot units                                      needs root
    3. Downloads           firecracker and a guest kernel (150MB) into
                           ~/.local/share/flk
    4. flk on your PATH    ~/.local/bin/flk
    5. Podman short names  so FROM ruby:3.3 resolves
    6. Check               flk doctor

    Steps 1 and 2 need root, and you can't use sudo here.
    Ask an admin to run this (it shows them the same list and asks first):

        sudo /home/dayne/flk/setup-host.sh --user dayne

    Waiting for that. Ctrl-C is safe: run ./install.sh again any time.

With sudo it asks "Run steps 1 and 2 now with sudo? [Y/n]" instead and
runs the same command itself. After the root part it carries on with 3
to 6, asking before each, and ends with `flk doctor`'s report and `Next:
flk help first-app`.

**The admin runs** `sudo /path/setup-host.sh --user NAME`: it prints
what it will change for NAME (packages with the exact install command,
the group, the network devices, the nft table, the sudoers line in
full, the units, the firewall rules that apply on this host), asks once
per group of changes, does them, checks its own work as root, and ends
with "Done. Tell NAME to carry on."

## Order of work

Each step is useful by itself and ends with tests. Steps 1 to 3 change
`setup-host.sh`; 4 and 5 the checks; 6 is the new script.

### 0. Facts first (no code)

- About the target, read-only, by Dayne or the admin: Ubuntu version;
  bare metal or a VM (`grep -c -E 'vmx|svm' /proc/cpuinfo`, `ls
  /dev/kvm`); `ufw status`; whether Docker is there; where the user's
  home is (a network home with root squash would stop root reading the
  checkout).
- Two experiments on a `flkt-*` machine in a scratch Ubuntu VM, since
  they decide how many re-logins the wizard needs:
  - **kvm without a new login** *(to verify)*: machines run in
    `flk-tmux.service`, which systemd starts with the user's current
    groups. If a machine boots while the user's shell still lacks kvm,
    the wizard needs no re-login and doctor's kvm check should ask the
    unit, not the shell.
  - **rootless podman for a fresh user** *(to verify)*: whether a user
    made with `useradd` on Ubuntu Server has subuid/subgid ranges and
    `uidmap`, and what `podman info` says when not. If it needs root,
    it is one more line in the admin's plan.

### 1. A root-owned networking script

- Move bridge, taps, nft table, firewall holes and `--down` out of
  `setup-host.sh` into `libexec/flk-net`. `setup-host.sh` installs it as
  `/usr/local/libexec/flk-net` (root-owned, 0755) with the user, bridge,
  subnet, tap count and port floor written in, as it does for
  `flk-ports`.
- `flk-net.service` runs that copy (`ExecStart`, `ExecStop ... down`).
  No unit or sudoers line names a file in the checkout as root any more.
  The units that run `bin/flk` do so as the user; that stays.
- `flk doctor`: the boot-unit check warns when `flk-net.service` still
  points into a checkout, or when the installed copy differs from the
  checkout's (a version line in the file, as `flk-ports` is checked).
- Tests: `03-host.sh` renders the units in a scratch dir already: assert
  no `ExecStart` as root under the checkout; the installed copy has no
  placeholder left. Doctor's two new warnings, with fake unit files.
- After the merge: one `sudo setup-host.sh --install-service` on mud and
  on nexus (Dayne runs it; machines keep running, as today).

### 2. `setup-host.sh`: who it is for, and the plan first

- `--user NAME`. Without it, `SUDO_USER` as today, but the first line
  printed is always "Setting up flk for NAME". Root with neither is
  refused, as today. A NAME that doesn't exist, or is root, is refused.
- It prints the plan before changing anything: only what this run would
  change ("bridge flkbr0: there already" otherwise). `--plan` prints it
  and exits, needs no root, and is what `install.sh` shows the user.
- At a terminal it asks before each group (packages; group and network;
  sudoers and helper; units; firewall). `--yes` asks nothing. Without a
  terminal it goes on as today, so the units' and scripts' existing
  calls don't change.
- The full install (network and units) becomes what a person gets by
  default. `--install-service` stays and means the same; the boot unit
  no longer calls this script (step 1), so "network only" is
  `flk-net`'s job.
- Tests: `--plan` as a normal user in the fast tier (output for a host
  with nothing, and for mud as it is: "nothing to do"); wrong and
  missing `--user`.

### 3. Packages in the admin part, one list

- One table of commands and their package per distro
  (`share/packages.tsv`), read by `flk-sanity.sh`, `setup-host.sh`,
  `flk setup` and `flk doctor`. Today sanity, setup and doctor each
  have their own.
- The plan's first group: the required packages that are missing, with
  the exact command; then "optional: Go (flk exec, ssh console), sshfs
  (flk ssh mount)", asked separately, default no.
- If step 0 says so: subuid/subgid for the user, in the same group.
- Tests: the install tier (60 to 62) already runs sanity's command per
  distro; it moves to `setup-host.sh --yes --user flkuser`.

### 4. What root checked, kept for the user

- At the end the admin part checks as root what the user can't: the ufw
  route rules, Docker's `DOCKER-USER` rules, firewalld's zone, the
  sudoers rule. It writes `/etc/flk/setup.json` (root-owned, readable
  by all): user, settings, flk version, each check's result, the time.
- `flk-sanity.sh` and `flk doctor` use `sudo -n` when it works and
  otherwise that record ("ufw allows forwarding on flkbr0 (checked by
  root 2026-12-05)"). A record older than the firewall's own config
  file is a warning that names the admin command.
- `flk doctor --json`: `setup: { user, at, version }`, additive (a note
  for lazyflk).
- Tests: sanity and doctor with a fake record and no sudo.

### 5. Fixes worded for the reader

- One function decides how a root fix is shown: with sudo available
  (`sudo -n true`, or membership of sudo/wheel/admin), `sudo
  /abs/path/setup-host.sh --user NAME`; without, "ask an admin to run:
  ..." with the same command. Absolute paths everywhere (sanity prints
  `./setup-host.sh` today). Used by sanity, doctor, `flk ports`, the
  huge pages hint and `Util.setup_host_cmd`.
- `flk doctor --json`: `needs_root: true` on a check whose fix is the
  admin's, additive.
- Tests: the hints with and without sudo (a fake `sudo` on PATH).

### 6. `install.sh`, the user's one launch

- Bash, no ruby needed to start. It runs sanity's checks and
  `setup-host.sh --plan`, shows the numbered list above, and then per
  step: explain, ask, do, check.
- Root steps: with sudo, one `sudo setup-host.sh --user NAME` (the
  admin part asks its own questions). Without, it prints the command
  and waits, looking every few seconds for `/etc/flk/setup.json` to
  appear or change; then it goes on. Interrupted, a rerun starts from
  the checks, so it resumes without keeping state of its own.
- User steps, each today's code: `flk setup`'s download, the PATH link,
  podman short names, shell completion (asked, default no), `flk
  doctor`.
- No re-login if step 0 allows: it calls flk by absolute path, and ends
  with the one line to paste if `~/.local/bin` isn't on PATH in this
  shell.
- `--yes` for no questions (the tests, and a user who has read it
  once).
- `flk setup` stays, for updates. `share/help/install.md` becomes: run
  `./install.sh`; the steps by hand below it.
- Tests, in the install tier VMs: two users, one with sudo and one
  without. The user's `install.sh` prints the admin command and waits;
  the admin runs it with `--yes`; the first run continues to "ready"
  (KVM, bridge and taps still fail in a VM without nested
  virtualization, as today's install tests expect). Assert the user
  never ran sudo beyond the port helper.

### 7. The trial on the Ubuntu server

- Dayne or the admin: make the user (no sudo), clone the checkout as
  that user, give me ssh as that user.
- I run `./install.sh` there and record what it says. The admin runs
  the one command it prints. I watch the wizard carry on, then run `flk
  doctor`, a `flkt-*` hello app, and `tests/run.sh --no-install`.
- What it settles: the plan's wording for a real admin, ufw on a real
  host (`TODO.md`, "Firewall and distro paths are untested"), the
  re-login question on real hardware, and whether the handoff works
  when two people are involved. Findings go back into steps 2 to 6
  before the merge.
- My limits there are the usual ones: no sudo, `flkt-*` apps only,
  nothing of the host's own touched.

### 8. Writing it down

`share/help/install.md`, `README.md`, `AGENTS.md` ("only `sudo
./setup-host.sh` needs root" stays true; add "for another user:
`--user`"), `CHANGELOG.md` with an "On the host" line for step 1,
`docs/history.md`, and the notes for lazyflk in `TODO.md`.

## Branches

- `install-root-copy`: step 1 alone. It is a fix that stands without
  the rest and is the only step existing hosts must act on.
- `install-wizard`: steps 2 to 6 and 8, merged after the trial (7).

## Decided later (Dayne, 2026-12-05)

- **Step 4's record:** yes, `/etc/flk/setup.json`.
- **Waiting in step 6:** the user's wizard waits and carries on by
  itself.
- **The admin on the target is someone else, who doesn't know flk.** So
  the admin part explains a lot: what flk is in two lines, why each
  change is needed, what it does not touch, and how to undo all of it
  (`--uninstall`). The same text is what `--plan` prints, so the user
  can send it ahead.

## The target, as found (2026-12-05, read-only over ssh)

`singularity`: Ubuntu 26.04.1 LTS, kernel 7.0.0-43, x86_64, bare metal
(8 CPUs with vmx/svm, `/dev/kvm` there, group kvm), 16G of memory, 87G
free on `/`. The flk user is `modzer0`: no sudo, not in kvm, bash, a
local home, subuid and subgid ranges present. Already installed: ruby,
tmux, podman (with newuidmap), nftables, fakeroot, curl, e2fsprogs,
git. Not installed: Go, sshfs, Docker. ufw is installed and disabled; no
firewalld. No bridge yet. A checkout is at `~/d.flk`. It has tailscale.

So on this host the admin's part is the kvm group, the network, the
helper and the units; no packages. The second experiment of step 0
(rootless podman for a fresh user) is answered for Ubuntu 26.04: the
ranges are there.

## As built (2026-12-05)

Where it differs from the order of work above:

- **Parts of the admin's plan:** 1 packages, 2 KVM access, 3 the two
  root-owned scripts and the sudo rule, 4 the network, 5 the units. A no
  at a part stops the run there (exit 3); it doesn't skip the part.
- **A host has one flk user.** `setup-host.sh --user B` on a host set up
  for A is refused, with both ways on (refresh for A, or `--uninstall`).
- **"Has sudo" is decided by group** (sudo, wheel, admin), never by
  asking sudo: a refused `sudo -n true` is logged as an incident, and
  doctor runs every few minutes. A user with a sudo rule of their own
  outside those groups reads "ask an admin to run: ...".
- **`install.sh` asks once for the user's part**, not per step: it is
  `flk setup --fix`, three small changes in the user's home. The root
  part asks per part (through `setup-host.sh`).
- **Without a terminal `install.sh` changes nothing unless `--yes`.**
  (`setup-host.sh` without a terminal goes on as before, for existing
  scripts and the boot unit of older installs.)
- **No re-login in the middle:** a shell that predates the kvm group
  runs flk through `sg kvm`; the wizard says at the end to log in again.
  The experiment "a machine boots through flk-tmux.service before a
  re-login" is still to do, on the trial host.
- **Not tested here:** `setup-host.sh` as real root past the packages
  (its questions, the units, the record written by a real run), and
  `install.sh` past the hand-over. The install VMs have no KVM and no
  systemd. Covered: the plan, the package install on three distros,
  `flk-net` up and down in a private network namespace, the record and
  the checks with stand-ins, the wait and hand-over with a fake record.
  The trial is where the rest is first run.

## The trial (2026-12-05, singularity: Ubuntu 26.04, user without sudo)

It worked in one launch each. `./install.sh` listed the root part and
waited; the admin ran `sudo .../setup-host.sh --user modzer0` (114
minutes later); the wizard saw the record within seconds, asked its one
question, downloaded Firecracker and the kernel, and ended with every
check passing (exit 0). From a new login: `flk doctor` and
`flk-sanity.sh` clean, a `flkt-hello` machine booted with a volume,
answered on its address, reached the internet, and was destroyed.
`tests/run.sh --no-install` there: 300 pass, 2 skipped (no huge page
pool; the host's podman registries can't be hidden).

This was the first real root run of the new `setup-host.sh` and the
first real `flk-net up`: the units, the sudo rule, the bridge and the
record all came out right.

Found and fixed:

- Ubuntu 26.04's sudo is sudo-rs, and its `visudo -cq` prints "parsed
  OK" on stdout: that text became the sudoers check's status in the
  record. Nothing read it wrongly, but the record was wrong.
- `install.sh` said the PATH note three times at the end.
- One test assumed whoever runs the tests has sudo.
- A tmux server started before the kvm group keeps the old groups even
  after a new login (the VM tests were skipped the first time for this
  reason). `install.sh` now says so.

Not seen: the admin's own screen (what they were asked and answered),
so the wording for an admin is still judged only by us. ufw was
installed but inactive, so an active ufw on a real host is still
untested. "A machine boots through flk-tmux.service before a re-login"
was not tried: the hello app ran from a new login.

For a test run over ssh there: start it with a terminal (tmux, or `ssh
-t`). A background job without one ignores Ctrl-C, and
`05-cli/test_exit_codes` sends exactly that.

## Step 8, done (2026-12-05)

The README's quick start is `./install.sh`; help and command notes name
a plain `setup-host.sh` (the old `--install-service` still works); the
reasons and decisions are in `docs/history.md` ("Setup and host
checks"); what is left is in `TODO.md` under the same heading. This
plan is finished.

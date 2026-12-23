# An app written on one host, run on another

flk runs an app on the host where you type `flk deploy`. With one line in
`flk.toml`, the app's directory can stay on the host where you work while
the app runs on another flk host, reached over ssh:

    [flk]
      host = "nexus"

From then on, in that directory:

    flk launch           # first time: sends the directory, registers and deploys there
    flk deploy           # sends the directory, then builds and deploys on nexus
    flk status           # every command about the app runs on nexus
    flk logs -f
    flk secrets set TOKEN=-  < token.txt
    flk volumes backup data

and from any other directory on this host, once it has been deployed:
`flk -a APP status`.

## What it needs

- `ssh nexus` works from this host with a key, no password prompt.
- flk on both hosts, the same version (`flk peers` shows both). The
  peer needs `flk` on its `PATH` or in `~/.local/bin` (`flk setup --fix`).
- `rsync` on both hosts.
- The name in `[flk] host` is **what the other host calls itself**: its
  hostname, or `name = "..."` in its `~/.config/flk/host.toml`. That is how
  the copy of `flk.toml` on that host knows it is at home. If ssh needs
  another address for it, map the name on this host:

      # ~/.config/flk/host.toml
      [peers]
        nexus = "dayne@10.47.11.85"

  `flk peers` asks each peer for its name and version.

The peer's login shell doesn't matter (bash, zsh, fish).

## Which host a command goes to

1. `-H HOST` (or `--on-host HOST`), for any command: `flk -H nexus doctor`,
   `flk -H nexus apps list`, `flk -H nexus context --all`.
2. else `FLK_HOST=HOST` in the environment, the same.
3. else `[flk] host` in this directory's `flk.toml`, for commands about the
   app. Commands about a host (`doctor`, `version`, `disk`, `images`,
   `apps`, `ports`, `resume`, `stop-all`) still act on this one.
4. else, with `-a APP` for an app that isn't on this host: the host it was
   last deployed to from here.

`-H local` (or `FLK_HOST=local`) means this host, whatever `flk.toml`
says. On the host named in `[flk] host` the key changes nothing.

`help`, `completion` and `flk peers` always run here. `setup`, `proxy` and
`flk ssh` can't be sent: they install, listen or mount on the host they
run on, so run them there (`ssh nexus`, then flk).

At a terminal flk says where a command went (`flk: on nexus`, on stderr).
Output, exit codes and `--json` are the peer's own. A command cut off here
(Ctrl-C on `flk logs -f`, a closed connection) is stopped there too.

**Your own ssh options.** `FLK_SSH` is the ssh command flk uses, split
as a shell would: `FLK_SSH="ssh -o ControlMaster=auto -o
ControlPersist=120 -o ControlPath=$XDG_RUNTIME_DIR/flk-ssh/%C"` makes
many flk commands share one connection instead of logging in each time
(a tool that follows logs and events, say). flk's own options come after
yours; the directory sent before a deploy goes through the same command.
Options for one host are better in `~/.ssh/config`.

**When the other host goes away.** flk's ssh asks the peer every 15
seconds whether it is still there. If the host loses power or its
network, a command that only reads (`flk -H PEER logs -f`, `events -f`)
ends with an error within about a minute instead of sitting silent for
hours: a caller that restarts its follower when it exits needs nothing
more. And when flk itself is killed (TERM, HUP), it ends its ssh first,
so no ssh is left holding the caller's pipe.

Standard input reaches `secrets set KEY=-`, `secrets import` and `exec`.
For other commands flk leaves it alone, so `flk` in a shell loop doesn't
eat the loop's input.

## What a deploy sends

`flk launch`, `flk deploy` and `flk build` first copy the directory that
holds `flk.toml` to the peer, into `src/APP/` in its flk state dir
(`flk version --json` there prints `root`), then run there:

- **everything goes**, except `.git` and what `.flkignore` lists (one
  pattern per line, as in `.gitignore`). Hooks run on the peer
  (`[deploy] preflight` and `before_roll`, `[flk.backup] verify` and
  `pre`/`post`), in that
  copy, so they need the repo's scripts and settings. Two run on this
  host instead, around the deploy: `[deploy] local_before` and
  `local_after` (`flk help --all`, Config), for what only this host can
  do, such as telling a service here that a stop is planned. A gitignored
  `site.env` is sent; add it to `.flkignore` if it must not leave this
  host;
- a file that is gone here is removed there; one that `.flkignore` names
  is left alone there (logs a hook writes, say). That includes what was
  sent before it was ignored: `--delete-ignored` on `launch`, `deploy`
  or `build` removes from the peer's copy everything `.flkignore` names
  and says what it removed (`flk build --delete-ignored` to clear it
  without a release);
- when more than 1GB is about to be copied, flk says how much and where
  most of it is before it starts, so a directory the peer doesn't need
  can go into `.flkignore` first (Ctrl-C stops the copy);
- the build runs on the peer, with its container engine. Nothing is built
  here;
- the copy on the peer has a `.flk-origin` file saying where it is from.
  Edit here, not there: the next deploy replaces it.

Each release made this way records its origin. `flk releases` shows a
FROM column (`mud@1a2b3c4d5e6f+`: host, commit, `+` for uncommitted
changes); `--json` has `origin: { host, path, commit, dirty }`.

## When flk here goes away during a deploy

The deploy runs on the peer; flk here only watches it. If flk here is
killed, or its terminal or the connection closes, the peer's flk is
stopped (as with any command), and what that means depends on when:

- **during the preflight or the build**: both stop, the build's command
  too. No release is recorded and no machine was touched. `flk deploy`
  again starts over; the build's finished steps come from the cache.
- **during the roll**: it stops where it is, and nothing is put back. A
  machine already updated stays on the new release; the one being
  updated may be left stopped; the rest are untouched. A `deploy.failed`
  event says where each machine was left. Look with `flk status`, then
  `flk deploy` again (or `flk releases rollback`).

So a deploy that must not be cut short (a long build, a laptop that may
sleep) is best run in tmux here, or on the peer itself. To stop a deploy
on purpose, do it before `==> Updating`: with `[deploy] before_roll` a
check of your own decides at that point (`flk help deploy`).

## On the peer itself

The app is an ordinary app there: `ssh nexus`, then `flk -a APP status`,
`flk context --all`, cron jobs for `flk volumes backup`. Its boot service
starts it after a reboot whether or not this host is up. Host paths in
hooks and in `host.toml` (`backup_dir`, `backup_copy_to`) are the peer's.

Hooks must run on the peer's system: keep them to `sh` or bash, and read
host settings from a file in the repo, never from this host's paths.

## Files into and out of a volume there

`flk files cp` takes its local side from the host it is typed at:

    flk files cp ./world.zip sedata:/import/     # this host's file, into the volume on nexus
    flk files cp sedata:/Saves ./saves           # out of it, to this host
    flk files cp sedata:/Saves ./saves --backup latest

The files cross as a tar stream over the same ssh; nothing is left on
the peer beside the volume. Copying in needs the volume's machine
stopped, as it does on one host, and is how a stopped machine's volume
is reached from here. Both hosts need a flk that has this (an older
peer answers "unknown subcommand 'flk files receive'"). To copy between
the peer's own filesystem and a volume, run `flk files cp` on the peer.

## A backup from this host into a volume there

`flk volumes restore NAME --from FILE` restores an image file, and for
an app on another host FILE is on the host the command is typed at:

    flk volumes restore sedata --from /data/backup/flk-nexus/spaceengineers-flk/sedata/sedata-20261222T100000Z.ext4
    flk volumes restore sedata --from ./sedata.ext4 --as sedata_look   # a new volume, nothing stopped

This is how a copy kept on this host (the peer's `backup_copy_to`)
gets back when the peer's own backups are gone. The image crosses over
the same ssh, sparse: only its blocks in use are sent. The peer checks
first that the volume's machine is stopped and that the image fits,
unpacks it beside the volume, replays its journal if it needs that,
and keeps the replaced image aside as any restore does. Both hosts
need a flk that has this (an older peer answers "unknown subcommand"). A backup in the peer's own backup dir needs
none of this: `flk volumes restore NAME [BACKUP]` finds it there.

## Every host in one list

`flk apps list --peers` lists this host's apps and those of every peer
it knows (`flk peers`), with a HOST column; `flk context --all --peers`
is the overview of each host, one after the other. Each peer is asked
over ssh, all at once.

- `apps list --peers --json`: the usual rows, each with `host`, the
  name `-H` takes here (`flk -H HOST -a NAME status`).
- `context --all --peers --json`: this host's overview, plus `peers`:
  `[{ name, reachable, why, context }]`, `context` being that host's own
  `context --all --json`. Every app, here and there, has `host`.
  `--no-host` is passed on.
- A peer that can't be asked is named with the reason (`why`; on stderr
  for `apps list`, which then exits 1), and the others are still shown.

## Not yet

- Events from every host in one stream (`flk -H HOST events --all -f`
  is each host's own).
- Moving an app and its volume from one host to another.

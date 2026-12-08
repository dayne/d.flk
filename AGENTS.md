# Working with flk (for AI agents)

flk runs fly.io-style apps as local Firecracker microVMs. Its CLI explains
itself, so ask it instead of guessing:

1. `flk context` (or `flk context --json`): host health, the app in the
   current directory, its machines, volumes and ports, plus the next steps
   that apply right now.
2. `flk help --all`: the full reference. Concepts, every command and option,
   the flk.toml subset, workflows, gotchas, exit codes. `--json` prints the
   command table.
3. `flk help COMMAND` (or `flk COMMAND --help`) for a single command.
4. `flk context --all` for every app on the host; `flk help troubleshoot`
   maps symptoms to commands; `flk help cheatsheet` is one screen by task.

Things to know:

- No flk command waits on a missing terminal: `flk logs` prints and exits,
  `flk apps destroy` needs `--yes`, and `flk console` refuses to attach (use
  `flk console ID --send TEXT --wait-log REGEX` to talk to the app, and
  `flk logs`). `flk proxy` blocks by design and is rarely needed, because
  machine IPs are reachable from the host.
- Listing commands take `--json`. Unknown options and extra arguments are
  errors, never silently ignored.
- `flk launch` reads `flk.toml` from the current directory; after that,
  `flk -a APP deploy` works from anywhere (flk records the config path).
- Only `sudo ./setup-host.sh` needs root. Don't run it unless `flk context`
  or `flk doctor` says to, and ask the user first. `./install.sh` runs it
  too (through sudo): never start that with `--yes` on a host you weren't
  asked to set up. For another user: `setup-host.sh --user NAME`;
  `--plan` shows what it would change, without root.

Working on flk itself:

- Commands are defined in `lib/flk/commands.rb`. The CLI parses arguments
  and generates all help from that table, so add new commands and options
  there first, then write the handler in `lib/flk/cli/GROUP.rb`, one file
  per command group (`machines.rb`, `volumes.rb`, `backups.rb`...).
  Dispatch, option parsing and app lookup are in `lib/flk/cli.rb`. The
  long-form reference text is `share/guide.md`; guides by stage are
  `share/help/*.md` (add new ones to `Commands::TOPICS`). Commands that
  change things end with a `Next:` line (`next_step`).
- lazyflk, the terminal UI, is its own repo (github.com/dayne/d.lazyflk;
  `~/d.lazyflk` on the reference host). It uses only flk's CLI, so CLI and
  JSON changes are its API: keep them additive, and record what it needs
  in `TODO.md` ("For lazyflk"). Other tools read the CLI too: flkforge
  (the app wizard, `~/d.flkforge`; its needs are "For flkforge" and PLAN
  M6), gamebus (`~/m.gamebus`: `events --all -f --json`, `apps list
  --json`, `status --json`, `logs --no-tail`) and the game repos' own
  scripts.
- Tests: `tests/run.sh --fast` (no VMs, no root), `tests/run.sh --no-install`
  (those and the VM tests: the everyday run) and `tests/run.sh` for the
  full run, which adds an install in a VM of each distro (minutes each). The runner sets `FLK_HOST=local` and a fake ssh, so no test
  command can reach another host; trying a checkout on a real peer is done
  by hand, with `flkt-*` apps (`docs/remote-design.md`, "On a real peer").
  Never leave an `flk.toml` in the checkout's root. `./flk-sanity.sh` checks the host. Open issues are in `TODO.md`,
  the order in `PLAN.md`, what's done and decided in `docs/history.md`.
- Apps report flk bugs in their own `BUGS.flk.md` (`~/*/BUGS.flk.md` on
  the reference host). At the start of a session, read their "Open"
  sections and keep the index in `TODO.md` ("Reported by apps") current.
  When you fix one, update its status line in the app's file; never edit
  anything else in an app repo.
- Versions: `CHANGELOG.md` lists what changed in each version, for people
  who run flk and tools that read it. A change they can see (a command,
  an option, a flk.toml key, a JSON field, a fix, a step on the host)
  adds a line under "Unreleased", in the same branch as the change. A
  release is Dayne's call: move "Unreleased" under `## X.Y.Z (DATE)`,
  set `Flk::VERSION` (`lib/flk/util.rb`), commit as "Release X.Y.Z", and
  tag the commit on main `vX.Y.Z` (Dayne pushes the tag). New things
  raise MINOR, fixes alone raise PATCH.
- nexus, the second flk host, follows this one: after a merge or release
  here, bring it up to date with `ssh nexus "sh -c 'git -C
  ~/Projects/d.flk pull-mud'"` (a pull on nexus from its git remote
  `mud`, not a push from here; `docs/remote-design.md`, "Keeping the
  hosts on one version"), then check with `flk -H nexus version --json`.
- Commit, never push. Dayne pushes every repo by hand: end with what's
  waiting (`git log --oneline origin/main..main`), and leave git remotes,
  SSH keys and agents alone, even if a push or fetch fails.

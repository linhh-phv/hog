# hog

> **What is eating your Mac, who owns it, and is it safe to stop?** — a menu bar app and CLI for developers.

Activity Monitor shows many columns (Memory, Real Mem, Compressed, Cached Files, Wired, Swap…) but not *which of them
matters* or *what you can close*. Most of the memory on a developer machine is held by things that open no port and
have unhelpful names: language servers inside VS Code windows, a `watchman` nobody uses any more, Claude Code sessions
idle for hours, a container restarting in a loop.

hog answers four questions, in this order:

1. **Is the machine short of memory — or hot?** — one sentence, based on memory pressure, compression and swap, and on
   macOS's own thermal assessment and CPU use (what uses the most CPU, including macOS itself), with the CPU/GPU
   temperature in °C and the fan speed.
2. **What is eating it, and who owns it?** — grouped by app → VS Code window → Claude session / project.
3. **Can I stop it, and what do I lose?** — suggestions backed by measurements, never guesses.
4. **What does this number mean?** — every number has a plain-language explanation, with the Activity Monitor name.

And one thing it does by itself: **decide when a heavy command may run.** Tests and builds started through `hog run`, or by any
Claude Code session once `hog gate` is its hook, start at once when there is memory for them and wait in line when there is not, so
many of them never run the machine into the ground.

![hog menu](docs/design/compact/app/menu-main-light.png)

The cat in the menu bar runs faster the harder the machine works, turns red when there is no room for another heavy command, and
carries the number of commands waiting in line. The menu shows each of them, with why it waits and a button to stop it, let it go
first or go on.

hog started as `lps` (list processes by listening port); `hog ports` keeps that view.

## Install (from source)

Requires macOS 26+ on Apple Silicon and Swift 6.2+ (Xcode 26 or later, or its command line tools). The menu bar app uses the
system's Liquid Glass.

```bash
git clone https://github.com/linhh-phv/hog.git
cd hog
scripts/install.sh        # Hog.app in your user Applications folder, ~/.local/bin/hog, and the background part at login
open -a Hog               # start the menu bar app
```

`scripts/build-app.sh` only builds `dist/Hog.app` (ad-hoc signed) without installing anything. Running `install.sh` again updates: the
new build is tried first, swapped in whole, and the previous version goes back if it does not come up. `scripts/uninstall.sh` removes it.

## Use

```bash
hog                          # state, RAM/CPU/swap/heat, what is worth stopping, what is running by project
hog --all                    # every group and every process (same-name processes on one line)
hog --json                   # snapshot (compact; --pretty to read, --brief for Claude, --full for everything)
                             # --fast skips VS Code/watchman and the current CPU sample
hog explain <item|pid|port>  # every measurement, which rules fired and why, what the safety gates say
hog explain <term>           # what a number means (hog explain terms)
hog explain <item> --share   # cleaned-up info to paste when asking an assistant what something is
hog explain system           # measure macOS/system processes once with top (~2 s)
hog ports | hog orphans      # listening ports grouped by project (the old lps view)
hog stop <item|pid|port|container>
hog stop --yes --plan <id>   # run a plan a person agreed to (valid 10 minutes)
hog run --ram 3 -- swift test  # heavy command: now if there is memory, else when there is
hog queue                    # what runs, what waits and why (--json); hog queue cancel|first|resume <number>, off, on
hog gate                     # hook for Claude Code: heavy commands of every session get in line by themselves
hog catalog list|show|check · hog rules list|check · hog version · hog help
```

Language follows the system (Vietnamese or English); set `HOG_LANG=vi|en` or `--lang` to choose.
Commands hog calls are looked up by absolute path (apps get no shell `PATH`); add your own in
`~/.config/hog/config.json`: `{"commands": {"code": ["/path/to/code"]}}`.

The first time the app looks at processes in Desktop, Documents or Downloads, macOS asks for access: hog reads
`package.json` / `.git` there to name the project. Nothing is changed or sent anywhere.
Exit codes: `0` done · `1` error · `2` usage · `3` needs a person's agreement · `4` blocked by a safety gate. `hog run` returns the
command's own code, or `75` no turn yet (nothing was run) · `127` cannot run it · `130` cancelled · `137` stopped.

## Heavy commands

`hog run --ram <GB> -- <command…>` asks for a turn. `--ram` is the peak of the command and everything it starts. It begins when
the memory measured free, minus what is kept back and what running commands have reserved but not used yet, is enough. Programs
outside the queue count by themselves: they lower what is free. There is no server: each command is a small file in a folder all
callers share, and every `hog run` applies the same rules.

While it runs, hog watches the whole process tree. When the machine runs short, one command after the other is **paused**, goes on when
there is room, and is stopped only if that was not enough. `--ram` is what is kept for a command, not a limit: one that needs more
goes on, but gives way first. Only when a single process holds more than all the memory of the machine is the command stopped for that:
macOS squeezes and swaps, so the free level may still look fine, but it hardly ever gets done like that. Something that is about to take
all the memory within a second is held at once, whoever's turn it is.
`--cap <GB>` adds a limit the kernel enforces, for tools that may ask for one huge block.

Something that works a screen or measures time (Maestro, `xcodebuild test`, Playwright, `hyperfine`…) goes wrong when the CPU is taken: a tap comes too late
and the test fails though nothing is broken. hog sees such programs run, and as long as one does, there is a place next to it for one other command, and for more only while a quarter of the
CPU is idle, averaged over seconds. `--calm` says it for a whole command, `--alone` keeps everybody else out. Which programs those are is data, in `Resources/calm/`.

Commands that use less than half a gigabyte are left alone whatever they do. A bigger one that holds something open outside the machine is treated with
care: a `psql` paused in the middle of a transaction would keep the tables of a server locked for everyone, so it gives way after everybody else and is
paused for seconds, not minutes. If it has to be stopped its connection is cut first, while whatever feeds it stands still, so that the server drops what was
half done instead of keeping half of it. Which programs those are (database clients, migrations, infrastructure tools) is data, in `Resources/outside/`.
Scripts that are stopped still run their `trap … EXIT`, and never go on with their next line.

### Every Claude Code session

Several sessions on one machine do not know about each other. Make `hog-gate`, a small script that
`install.sh` puts there, their hook, in `~/.claude/settings.json`:

```json
{ "hooks": { "PreToolUse": [ { "matcher": "Bash", "hooks": [ { "type": "command", "command": "\"$HOME/.local/bin/hog-gate\"", "timeout": 20 } ] } ] } }
```

Light commands pass untouched. A heavy one (tests, builds, type checks, also inside scripts) gets one line in front that asks for a
turn, in the session's own shell, so `cd`, functions and exit codes stay what they were. With no room it waits in the background, and
the session is told its place in line and why. One that a session stands and waits for goes before what came up to three minutes
earlier: those are mostly over within seconds. How much a command needs is learnt from earlier runs, so nobody has to say it. Commands that would stop everybody's processes (`pkill -f node`, `kill -9 -1`, `reboot`) are refused, with
the way to do it.

`hog-gate` asks `hog gate`. When hog is missing, broken or hangs, it asks the command written in `~/.config/hog/gate-fallback` instead, if
there is one, and otherwise lets the command run: a broken gate must never hold a session.

A command is wrongly taken for heavy? Say why it is light: `HOG_LIGHT="only prints the config" make test`. Off for an hour:
`hog queue off`. Permission rules like `Bash(yarn test:*)` see the command with the added line.

### Always there

A small background part (`hog keeper`, no window) is started at login and started again by macOS the moment it dies. Nothing depends
on it to queue or to be watched; it picks up what falls through: a command whose watcher was killed while it was paused, a big one
that did not come through the hook, or something big a session left running.

It also keeps a machine that is plugged in from falling asleep while commands run or stand in line, and for a quarter of an hour after
the last one. The display goes dark as usual, and closing the lid still puts the machine to sleep. `"keepAwake": false` under `queue`
switches that off. `hog keeper status` says whether the background part lives, and whether it keeps the machine awake.

Limits live in `~/.config/hog/config.json` under `queue`; exit codes, limits and the reasons behind them are in the
[design](docs/architecture/run-queue-vi.md) (Vietnamese). Two of them are about you: `busyHours` says when you sit at the machine (more is kept
free then), and `unattended` names folders whose Claude sessions work on their own. While you are there, commands of all other sessions, and those you
type, go before theirs and need only the memory that is really free. Nothing is stopped to make room for them. When memory runs short later, commands of the
sessions in `unattended` give way first; and every ten minutes one of theirs has a turn, so none waits for ever.

```json
{ "queue": { "busyHours": { "days": [1, 2, 3, 4, 5], "ranges": [["08:00", "18:00"]] }, "unattended": ["~/agents"] } }
```

## Safety

hog decides on its own only about commands handed to it, with `hog run` or by the hook above. For everything else it measures and explains, and a person
decides. Stopping those always goes through the same gates, in the CLI, in the app and for Claude:

- never hog itself or anything running it; never processes of other users or macOS itself; never `sudo`;
- something owned by another window or Claude session needs a confirmation that names the owner;
- the process identity (PID + start time) is re-read right before signalling — a reused PID is never hit;
- SIGTERM first; hog **never** escalates to SIGKILL on its own — that is a new plan and a new "yes";
- containers with a restart policy get it set to `no` (and read back) before they are stopped;
- stopping never deletes anything; every stop is logged to `~/.local/state/hog/actions.jsonl`;
- "unused" is only said when it was measured (connections, age, CPU, how much is still in RAM…).

Sensors are read-only and never start anything (no Docker CLI, `watchman --no-spawn`, sockets checked first). One
exception: when `code --status` hangs, hog removes the `Code --status` processes and temp files that call itself
left behind, and stops asking until VS Code restarts (`~/.local/state/hog/vscode-status-timeout`).
hog sends nothing over the network.

Temperatures and fans come from the SMC, read without root and **read-only**: hog never controls the fans. These sensors
are unofficial — Apple does not publish their keys, and they differ per chip — so the keys are data (below). A chip with
no table gets no degrees rather than a guess. The M1 Pro keys were checked on a real Mac; the other M1 chips (same keys)
and M2–M4 come from the open-source [Stats](https://github.com/exelban/stats) app and are marked unverified.

## Data, not code

What hog knows lives in JSON files, one per entry, in Vietnamese and English:

- `Sources/HogCore/Resources/catalog/` — what a process is and what stopping it does;
- `Sources/HogCore/Resources/rules/` — when to suggest, watch or protect (three-valued logic: a missing measurement never
  supports a stop);
- `Sources/HogCore/Resources/queue/` — which tools are heavy, how to recognise them, and how much memory they usually take;
- `Sources/HogCore/Resources/explain/` — the glossary and the one-line headlines;
- `Sources/HogCore/Resources/smc/` — which SMC keys are the CPU and GPU temperatures, per chip
  (`machdep.cpu.brand_string`).

**Something hog does not know?** The app lists big unknown things under "Not known yet"; open one and press *Copy info*
(or run `hog explain <item> --share`). The copied text has no project names, directories, window titles or secrets.
Paste it into a chat with Claude (or any assistant), and add the answer as a catalog entry. hog itself never calls an
assistant and sends nothing anywhere.

Local additions go to `~/.config/hog/catalog.d/`, `rules.d/`, `smc.d/`, `queue.d/`, `outside.d/` and `calm.d/` next to it (same id overrides; hard protections
cannot be overridden). Data files cannot contain commands. A file that cannot be read, is not a regular file or is larger than 1 MiB
is skipped with a warning, and so is a folder that cannot be listed. Check them with `hog catalog check` / `hog rules check`; every warning is also in `hog --json`.

## Develop

```bash
swift build
swift test
swift run hog
swift run HogBar --render /tmp/hog-render --sample   # PNGs of the menu, light and dark
```

Design (Vietnamese): [docs/architecture/design-vi.md](docs/architecture/design-vi.md) ·
the queue: [docs/architecture/run-queue-vi.md](docs/architecture/run-queue-vi.md) ·
UI: [docs/design/design-system.md](docs/design/design-system.md) · conventions: [CLAUDE.md](CLAUDE.md).

## License

MIT — see [LICENSE](LICENSE).

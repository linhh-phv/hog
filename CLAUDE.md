# CLAUDE.md — hog

hog tells a macOS developer what is eating the machine (RAM incl. compressed memory, CPU), who owns it (app, VS Code
window, project, Claude session), explains every number in plain words, and stops things only through hard safety gates. Commands
handed to `hog run`, or sent into the queue by the Claude Code hook `hog gate`, are the exception: hog itself decides when they run, pauses them, and stops them
([run-queue-vi.md](docs/architecture/run-queue-vi.md)).

The design is the source of truth: [docs/architecture/design-vi.md](docs/architecture/design-vi.md) (Vietnamese). When the
implementation has to differ from it, update the design in the same change.

## Layout

- `Sources/HogCore/` — everything: sensors, ownership, rules, catalog, explanations, stop planner + safety gates.
- `Sources/HogCore/Queue/` — the run queue: rules (`Admission`, `JobGuard`: pure, no system calls), tickets on disk, probes, the
  runner, `KnownPrograms` (those that hold something open elsewhere: their command gives way last and is stopped in a careful order; and those that need a calm machine, like
  tests of a screen: others get in more slowly next to them), and `Keeper` (the always-on part, `hog keeper`; next to it `StayAwake`: the machine does not fall asleep while there is work, and `PortUse`: somebody takes all of its network ports). Both watch a command through `CommandTree`, which never lets them wait for macOS.
  The ticket format is a contract with other tools that share the queue: only add optional fields. What the app shows of it is computed
  here too (`QueueOverview`, `QueueButton`, `QueueWatch`, `QueueNews`, `MachineLoad`).
- `Sources/HogCore/Menu/` — what the menu shows, as one value (`MenuModel`): made from a scan (`MenuScan`, once per scan) and the queue's look (every second: pure, lists no process,
  reads no file). All of the menu's words are here (`MenuText`), in both languages; the app only draws. `MenuModel.sample` gives the scenes the menu was designed around.
  `MenuSteady` (when lines may change their order, when buttons rest) and `MenuPress` (what a press leads to, and what is said about it) are rules too, with tests: not in the app. `MenuSpoken` is what VoiceOver reads.
- `Sources/HogCore/Gate/` — reads shell lines: which commands are heavy (`HeavyScan`), which stop too much (`KillRules`), and what the
  hook answers (`Gate`). Pure except for reading scripts and the queue. It leans towards finding too much.
- `Sources/hog/` — the CLI. Thin: parses arguments, calls `HogCore`, prints.
- `Sources/HogBar/` — the menu bar app. Thin, like the CLI. UI tokens in `Theme.swift` mirror docs/design/design-system.md.
- `scripts/` — `build-app.sh` (dist/Hog.app, ad-hoc signed), `install.sh` (installs or updates for the current user, goes back when the
  new build does not come up), `uninstall.sh`, `hog-gate` (what a Claude Code hook calls; falls back when hog itself is broken).
- `Sources/HogCore/Resources/{catalog,rules,explain,smc,queue,outside,calm,notices}/` — data, one JSON file per entry. Never code-like: no commands.
  Explanation texts are plain words, one point per line (`\n`, shown as bullets), ≤ 150 characters each (design 5.2).
- `Tests/HogCoreTests/` — Swift Testing. Fixtures in `Tests/HogCoreTests/Fixtures/` are **sanitized** real outputs.

## Commands

```bash
swift build          # debug build
swift test           # all tests
swift run hog        # run the CLI
```

## Rules

- No third-party dependencies (`Package.swift` has no `dependencies`).
- Measure, don't guess: a value that could not be measured is `nil`/`null`, never `0` or `false`.
- Sensors are read-only and must never start a service (`watchman --no-spawn --no-local`, no Docker CLI, check sockets first).
  Only exception: cleaning up exactly what a timed-out `code --status` left behind (`ExternalSensors.cleanUpCodeStatus`).
- The SMC (temperatures, fans) is only ever read: key info (9) and read key (5), never write (6) — no fan control.
- External commands go through `Command.run` (own process group, timeout kills the group; the CLI forwards Ctrl-C).
- Tests only signal processes the test itself spawned. Never touch real processes of the machine.
- `hog run` must not crash or hang while a command runs: no force unwraps, no trapping conversions, no external command in the
  waiting and watching loops. Its tests use fake machine numbers (`HOG_QUEUE_TEST`) and their own queue folder: fake numbers with the
  real queue or real sessions would pause real commands.
- `hog gate` runs before every command of every session: no network, no other program, milliseconds, at most 5 s. When hog fails it exits 1 without
  output and the command runs. Never print a half answer. The original command is passed on word for word.
- This repo is public: no real names, work emails, company or private project names, or machine paths in code, fixtures,
  docs or commit messages. Fixtures use fake user, project and path names (`me`, `web-app`).
- Commits: Conventional Commits in English (`feat(core): …`, `test(sensors): …`, `docs: …`).

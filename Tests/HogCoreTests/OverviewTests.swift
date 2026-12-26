import Foundation
import Testing
@testable import HogCore

/// What the compact menu and `hog` show.
@Suite struct OverviewTests {
    let catalog: Catalog = .load(DataSource(bundledDirectory: DataSource.standard("catalog").bundledDirectory, localDirectory: nil))

    func proc(_ pid: Int32, _ exe: String, mb: Int64, cpu: Double? = nil, project: String? = nil, owner: String? = nil,
              item: String? = nil, catalogId: String? = nil, port: Int? = nil, path: String? = nil) -> ProcessRecord {
        ProcessRecord(pid: pid, exe: Measured(exe), exePath: Measured(path), footprintBytes: Measured(mb * 1_000_000), cpu: ProcessCPU(nowPct: Measured(cpu)),
                      project: Measured(project), net: ProcessNet(listen: port.map { [ListenSocket(addr: "*", port: $0)] } ?? []),
                      catalogId: Measured(catalogId), ownerId: Measured(owner), itemId: Measured(item))
    }

    func snapshot(_ processes: [ProcessRecord], owners: [Owner] = [], items: [Item] = [], findings: [Finding] = [],
                  pressure: Pressure = .normal, thermal: ThermalState = .nominal, idle: Double = 90) -> Snapshot {
        var s = SampleSnapshot.make()
        s.lang = .en
        s.host.ncpu = 4
        s.processes = processes; s.owners = owners; s.items = items; s.findings = findings
        s.memory.pressure = Measured(pressure)
        s.memory.usedBytes = Measured(12_000_000_000)
        s.cpu = CPUInfo(idlePct: Measured(idle), thermal: Measured(thermal), top: Measured([CPUUser(id: "system", label: "macOS", pct: 30, count: 0)]))
        return s
    }

    @Test func groupsByProjectIncludingWindowVotes() throws {
        // A VS Code window with no title-derived project: most of its processes work in web-app, so the window does too.
        let owners = [Owner(id: "app:code", kind: .app, label: "Visual Studio Code"),
                      Owner(id: "vscode:1", kind: .vscodeWindow, label: "window 1", parent: "app:code")]
        let o = Overview.make(snapshot([
            proc(1, "Code Helper (Renderer)", mb: 800, cpu: 2, owner: "vscode:1", catalogId: "vscode-renderer"),
            proc(2, "node", mb: 300, cpu: 1, project: "web-app", owner: "vscode:1", port: 3000),
            proc(3, "zsh", mb: 5, project: "web-app", owner: "vscode:1"),
            proc(4, "Code", mb: 150, owner: "app:code"),
        ], owners: owners), catalog: catalog)
        let web = try #require(o.groups.first { $0.id == "project:web-app" })
        #expect(web.kind == .project && web.processCount == 3 && web.bytes == 1_105_000_000)
        #expect(web.entries.first?.name == "VS Code window", "catalog name without the part in brackets")
        #expect(web.entries.contains { $0.name == "node" && $0.detail == "port 3000" && $0.unknown })
        #expect(o.groups.contains { $0.id == "app:code" && $0.processCount == 1 }, "the app's own process stays with the app")
        #expect(o.groups.last?.kind == .system && o.groups.last?.cpu == 7.5, "CPU as a share of the whole machine: 30 % of a core / 4")
        #expect(web.cpu == 0.75)
    }

    @Test func smallAppsGoToOtherAndSameNamesMerge() throws {
        let owners = [Owner(id: "app:chrome", kind: .app, label: "Google Chrome"), Owner(id: "app:dock", kind: .app, label: "Dock")]
        let o = Overview.make(snapshot([
            proc(1, "Google Chrome Helper", mb: 300, owner: "app:chrome"), proc(2, "Google Chrome Helper", mb: 200, owner: "app:chrome"),
            proc(3, "Dock", mb: 40, cpu: 0.5, owner: "app:dock"), proc(4, "cron", mb: 2),
        ], owners: owners), catalog: catalog)
        let chrome = try #require(o.groups.first { $0.id == "app:chrome" })
        #expect(chrome.entries.count == 1 && chrome.entries[0].pids.count == 2 && chrome.entries[0].bytes == 500_000_000 && !chrome.entries[0].isOneThing, "no button that stops one of the two")
        #expect(chrome.summary == "2 processes")
        #expect(chrome.entries[0].name == "Helper", "the app's name is not repeated on its own lines")
        #expect(!o.groups.contains { $0.id == "app:dock" }, "a small app goes to Other")
        let other = try #require(o.groups.first { $0.kind == .other })
        #expect(other.processCount == 2 && other.entries.contains { $0.name == "Dock" && !$0.unknown })
        #expect(other.summary == "2 processes" && Overview.make(snapshot([proc(1, "Finder", mb: 900, owner: "app:dock")], owners: owners),
                                                                 catalog: catalog).groups[0].summary == "1 process")
        #expect(o.groups.firstIndex { $0.kind == .other }! > o.groups.firstIndex { $0.id == "app:chrome" }!, "Other after the named groups")
    }

    @Test func cleanupsWithShortReasons() throws {
        func finding(_ id: String, _ verdict: Verdict, _ rules: [String], _ strategy: StopStrategy = .signal) -> Finding {
            Finding(itemId: id, verdict: verdict, confidence: .high, rules: rules, reason: "r", evidence: [:], unmeasured: [],
                    stop: StopAdvice(strategy: strategy, respawns: nil, effect: "e"))
        }
        let items = [
            Item(id: "a", kind: .process, label: "node", pids: [1], footprintBytes: Measured(400_000_000), facts: ["cpu.now_pct": .double(88), "cpu.avg_pct": .double(80), "age_s": .int(7_200)]),
            Item(id: "b", kind: .process, label: "watchman", catalogId: "watchman", pids: [2], footprintBytes: Measured(300_000_000),
                 facts: ["age_s": .int(10_800)]),
            Item(id: "c", kind: .claudeSession, label: "Claude", pids: [3], footprintBytes: Measured(200_000_000), facts: ["session.idle_s": .int(7_200)]),
        ]
        let o = Overview.make(snapshot([proc(1, "node", mb: 400, project: "api", item: "a"), proc(2, "watchman", mb: 300, item: "b"),
                                        proc(3, "claude", mb: 200, project: "hub", item: "c")],
                                       items: items,
                                       findings: [finding("a", .watch, ["cpu-heavy"]), finding("b", .mayStop, ["watchman-no-subscribers"], .watchmanShutdown),
                                                  finding("c", .mayStop, ["claude-session-abandoned"], .manual)]), catalog: catalog)
        #expect(o.cleanups.map(\.itemId) == ["b", "c", "a"], "may-stop first, biggest first")
        #expect(o.cleanups[0].why == "up 3 hours" && o.cleanups[0].whyKind == .idle && o.cleanups[0].name == "Watchman" && o.cleanups[0].preselected)
        #expect(o.cleanups[1].why == "idle 2 hours" && o.cleanups[1].manual && !o.cleanups[1].preselected && o.cleanups[1].project == "hub")
        #expect(o.cleanups[2].why == "22 % CPU" && o.cleanups[2].whyKind == .heavy && !o.cleanups[2].preselected)
        #expect(o.reclaimable == 500_000_000 && o.cleanups.map(\.isSure) == [true, true, false], "only what hog is sure of is promised")
        #expect(o.status.title == "Machine fine" && o.status.detail.contains("2 worth stopping"))
        let group = try #require(o.groups.first { $0.id == "project:api" })
        #expect(group.entries.first?.cleanup?.itemId == "a", "a suggested item keeps its own line")
    }

    @Test func aContainerIsCalledByItsOwnName() {
        let items = ["web-app-db", "queue"].map { Item(id: "ctr:" + $0, kind: .container, label: $0, catalogId: "docker-container", pids: []) }
        let findings = items.map { Finding(itemId: $0.id, verdict: .watch, confidence: .low, rules: ["container-no-clients"], reason: "r", evidence: [:], unmeasured: [], stop: StopAdvice(strategy: .dockerContainer, respawns: nil, effect: "e")) }
        #expect(Set(Overview.make(snapshot([], items: items, findings: findings), catalog: catalog).cleanups.map(\.name)) == ["web-app-db", "queue"])
    }

    @Test func statusWords() {
        func status(_ p: Pressure, _ t: ThermalState, idle: Double = 90) -> Overview.Status {
            Overview.make(snapshot([proc(1, "x", mb: 10)], pressure: p, thermal: t, idle: idle), catalog: catalog).status
        }
        #expect(status(.critical, .nominal).tone == .critical && status(.critical, .nominal).title == "Machine struggling")
        #expect(status(.normal, .critical).tone == .critical)
        #expect(status(.warn, .nominal).title == "Machine under strain" && status(.warn, .nominal).detail.contains("Short of memory"))
        #expect(status(.normal, .serious).title == "Machine hot" && status(.normal, .serious).detail.contains("Running hot"))
        #expect(status(.normal, .nominal, idle: 10).title == "Fine, CPU busy")
        #expect(status(.normal, .nominal).title == "Machine fine" && status(.normal, .nominal).detail == "Nothing worth stopping")
    }

    @Test func memoryUsedLikeActivityMonitor() {
        var s = RawSystem(memTotalBytes: 16 << 30, ncpu: 8, pageSize: 16384)
        #expect(s.usedBytes == nil, "not measured: no number")
        s.appMemoryBytes = 6_000; s.wiredBytes = 2_000; s.compressorBytes = 1_000
        #expect(s.usedBytes == 9_000)
        #expect(SystemReader.read().usedBytes.map { $0 > 0 && $0 <= SystemReader.read().memTotalBytes } == true)
    }

    @Test func unknownOnlyForBigProgramsNothingExplains() {
        let o = Overview.make(snapshot([
            proc(1, "mystery", mb: 300, path: "/opt/tools/mystery"),
            proc(2, "tiny", mb: 5, path: "/opt/tools/tiny"),
            proc(3, "cfprefsd", mb: 40, path: "/usr/sbin/cfprefsd"),
            proc(4, "Helper", mb: 90, path: "/Applications/Some.app/Contents/MacOS/Helper"),
            proc(5, "Google Chrome", mb: 90, path: "/private/var/folders/x/Google Chrome.app.bundle/Contents/MacOS/Google Chrome"),
        ]), catalog: catalog)
        let unknown = o.groups.flatMap(\.entries).filter(\.unknown).map(\.name)
        #expect(unknown == ["mystery"], "not small, not macOS, not inside an app bundle")
    }

    @Test func otherAddsUpSameNamesFromSmallApps() throws {
        let owners = [Owner(id: "app:a", kind: .app, label: "A"), Owner(id: "app:b", kind: .app, label: "B")]
        let o = Overview.make(snapshot([proc(1, "helper", mb: 10, owner: "app:a"), proc(2, "helper", mb: 20, owner: "app:b")], owners: owners),
                              catalog: catalog)
        let other = try #require(o.groups.first { $0.kind == .other })
        let helper = try #require(other.entries.first { $0.name == "helper" })
        #expect(helper.pids.sorted() == [1, 2] && helper.bytes == 30_000_000, "two small apps' same-named helpers: none dropped")
    }

    @Test func shortReasonsStayShort() {
        let rules = ["watchman-no-subscribers", "claude-session-abandoned", "cpu-heavy", "container-restart-high", "duplicate-language-server", "memory-heavy"]
        let item = Item(id: "x", kind: .process, label: "x", pids: [1], facts: ["age_s": .int(36_000), "session.idle_s": .int(36_000), "cpu.now_pct": .double(400)])
        for lang in [Lang.vi, .en] {
            for r in rules {
                let f = Finding(itemId: "x", verdict: .mayStop, confidence: .high, rules: [r], reason: "", evidence: [:], unmeasured: [],
                                stop: StopAdvice(strategy: .signal, respawns: nil, effect: ""))
                let (why, _) = Overview.shortReason(f, item, lang, cores: 8, held: 1300 << 20)
                #expect(why.split(separator: " ").count <= 3, "\(lang) \(r): \(why)")
            }
        }
    }

    @Test func notesSayWhatWasNotMeasured() {
        var s = snapshot([])
        s.sensors = [SensorStatus(name: "docker", status: .unavailable, tookMs: 1, note: "socket missing"),
                     SensorStatus(name: "watchman", status: .ok, tookMs: 1)]
        s.warnings = ["catalog/x.json: bad JSON"]
        let notes = Overview.make(s, catalog: catalog).notes
        #expect(notes == ["Docker — the engine is stopped (not an error).", "Data: catalog/x.json: bad JSON"])
    }

    @Test func infoFindingsAreNotCleanups() {
        let item = Item(id: "a", kind: .process, label: "node", pids: [1], footprintBytes: Measured(400_000_000))
        let f = Finding(itemId: "a", verdict: .info, confidence: .high, rules: ["x"], reason: "r", evidence: [:], unmeasured: [],
                        stop: StopAdvice(strategy: .signal, respawns: nil, effect: "e"))
        #expect(Overview.make(snapshot([proc(1, "node", mb: 400, item: "a")], items: [item], findings: [f]), catalog: catalog).cleanups.isEmpty)
    }

    @Test func chromeCloneIsChrome() {
        #expect(Ownership.appName("/private/var/folders/x/Google Chrome.app.bundle/Contents/MacOS/Google Chrome") == "Google Chrome")
        #expect(Ownership.appName("/Applications/A.app/Contents/Frameworks/B.app/Contents/MacOS/B") == "A", "outermost")
        #expect(Ownership.appBundle("/Applications/A.app/Contents/MacOS/A") == "/Applications/A.app")
        #expect(Ownership.appName("/usr/bin/zsh") == nil)
    }

    @Test func whatTheParentRestartsIsNotACleanup() {
        func finding(_ id: String, _ v: Verdict, _ respawns: Respawns) -> Finding {
            Finding(itemId: id, verdict: v, confidence: .high, rules: ["dormant-large"], reason: "r", evidence: [:], unmeasured: [],
                    stop: StopAdvice(strategy: .manual, respawns: respawns, effect: "e"))
        }
        let ids = ["gpu", "tool", "server", "orphan"]
        let items = ids.enumerated().map { i, id in Item(id: id, kind: .process, label: id, pids: [Int32(i + 1)], footprintBytes: Measured(700_000_000)) }
        let o = Overview.make(snapshot(ids.enumerated().map { i, id in proc(Int32(i + 1), id, mb: 700, item: id) }, items: items,
                                       findings: [finding("gpu", .watch, .byParent), finding("tool", .watch, .never),
                                                  finding("server", .ask, .byParent), finding("orphan", .mayStop, .byParent)]), catalog: catalog)
        #expect(!o.cleanups.contains { $0.itemId == "gpu" }, "VS Code starts its GPU process again at once: stopping it frees nothing")
        #expect(!o.cleanups.contains { $0.itemId == "server" }, "ask, restarted by its parent: nothing to gain either")
        #expect(o.cleanups.contains { $0.itemId == "orphan" }, "may-stop is suggested whatever restarts it: its rule already weighed that")
        #expect(o.cleanups.contains { $0.itemId == "tool" })
    }

    @Test func entriesSayWhatTheyAre() throws {
        let o = Overview.make(snapshot([proc(1, "watchman", mb: 300, catalogId: "watchman"), proc(2, "mystery", mb: 300)]), catalog: catalog)
        let entries = o.groups.flatMap(\.entries)
        #expect(try #require(entries.first { $0.name == "Watchman" }).summary?.isEmpty == false, "from the catalog")
        #expect(try #require(entries.first { $0.name == "mystery" }).summary == nil, "unknown: no made-up sentence")
    }

    /// Labels on running things (user 2026-10-27): only from what hog concluded; the strongest wins on a line of several.
    @Test func safetyLabelsComeFromConclusions() throws {
        let items = [
            Item(id: "w", kind: .process, label: "watchman", catalogId: "watchman", pids: [1], footprintBytes: Measured(300_000_000)),
            Item(id: "t", kind: .process, label: "tsserver", catalogId: "tsserver", pids: [2], ownerId: "vscode:1",
                 protection: Protection(level: .soft, rules: ["protect-busy-owner"])),
            Item(id: "n", kind: .process, label: "node", pids: [3], ownerId: "vscode:1", protection: Protection(level: .soft, rules: ["protect-busy-owner"])),
            Item(id: "f", kind: .process, label: "Finder", pids: [4], protection: Protection(level: .hard, rules: ["protect-foreign"])),
            Item(id: "z", kind: .process, label: "zsh", catalogId: "shell", pids: [5], ownerId: "vscode:1",
                 protection: Protection(level: .soft, rules: ["protect-busy-owner"])),
        ]
        let findings = [Finding(itemId: "w", verdict: .mayStop, confidence: .high, rules: ["watchman-no-subscribers"], reason: "r", evidence: [:],
                                unmeasured: [], stop: StopAdvice(strategy: .watchmanShutdown, respawns: .onDemand, effect: "e"))]
        let o = Overview.make(snapshot([
            proc(1, "watchman", mb: 300, item: "w", catalogId: "watchman"),
            proc(2, "node", mb: 900, project: "web-app", item: "t", catalogId: "tsserver"),
            proc(3, "node", mb: 200, project: "web-app", item: "n"),
            proc(4, "Finder", mb: 200, item: "f"),
            proc(5, "zsh", mb: 5, project: "web-app", item: "z", catalogId: "shell"),
            proc(6, "zsh", mb: 5, project: "web-app", catalogId: "shell"),
            proc(7, "grep", mb: 2, project: "web-app"),
        ], items: items, findings: findings), catalog: catalog)
        let entries = Dictionary(o.groups.flatMap(\.entries).map { ($0.name, $0) }, uniquingKeysWith: { a, _ in a })
        #expect(entries["Watchman"]?.safety == .canStop, "pre-checked suggestion")
        #expect(entries["TypeScript server"]?.safety == .restarts, "its parent starts it again: stronger than in use")
        #expect(entries["node"]?.safety == .inUse)
        #expect(entries["Finder"]?.safety == .keep)
        #expect(entries["Shell"]?.safety == .inUse && entries["Shell"]?.pids.count == 2, "one protected shell labels the line")
        #expect(entries["Shell"]?.itemId == "z" && entries["Shell"]?.isOneThing == false, "it carries the first one's number, and a button would stop that one without saying so")
        #expect(entries["grep"].map { $0.safety == nil } == true, "no conclusion, no label")
        #expect(Overview.Safety.keep > .restarts && Overview.Safety.restarts > .inUse && Overview.Safety.inUse > .canStop)

        // An orphaned language server (may-stop) has no parent left to restart it: never "comes back" (reviewer). With the
        // catalog's real advice (tsserver is `stop: manual`) the row shows its reason, no label; a signal-stoppable one "can stop".
        let ts = try #require(catalog.entries["tsserver"])
        #expect(ts.stop.strategy == .manual && ts.respawns == .byParent)
        func orphan(_ strategy: StopStrategy) -> Overview.Entry? {
            Overview.make(snapshot([proc(8, "node", mb: 900, item: "o", catalogId: "tsserver")],
                items: [Item(id: "o", kind: .process, label: "tsserver", catalogId: "tsserver", pids: [8])],
                findings: [Finding(itemId: "o", verdict: .mayStop, confidence: .high, rules: ["orphan-quiet"], reason: "r", evidence: [:],
                                   unmeasured: [], stop: StopAdvice(strategy: strategy, respawns: ts.respawns, effect: "e"))]), catalog: catalog)
                .groups.flatMap(\.entries).first { $0.itemId == "o" }
        }
        let manual = try #require(orphan(ts.stop.strategy))
        #expect(manual.safety == nil && manual.cleanup?.manual == true, "not \"comes back\": the reason shows instead")
        #expect(orphan(.signal)?.safety == .canStop)
        #expect(Format.safety(.canStop, .vi) == "có thể tắt" && Format.safety(.restarts, .vi) == "tắt vô ích")
        // Every page says what stopping costs, with or without a suggestion: the catalog's effect, none when hog does not know.
        #expect(entries["TypeScript server"]?.stopEffect?.contains("starts it again") == true, "no finding, still explained")
        #expect(entries["node"].map { $0.stopEffect == nil } == true)
        for s in [Overview.Safety.keep, .restarts, .inUse, .canStop] {
            for lang in Lang.allCases { #expect(!Format.safetyMeaning(s, lang).isEmpty && Format.safetyMeaning(s, lang).count <= 150) }
        }
    }
}

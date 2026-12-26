import Foundation
import Testing
@testable import HogCore

/// "Nên tắt" and what cannot be stopped, from a made-up scan and the bundled catalog.
@Suite struct MenuCleanupTests {
    let catalog: Catalog = .load(DataSource(bundledDirectory: DataSource.standard("catalog").bundledDirectory, localDirectory: nil))
    let notices = NoticeEntry.load(DataSource(bundledDirectory: DataSource.standard("notices").bundledDirectory, localDirectory: nil))

    func stop(_ strategy: StopStrategy, _ respawns: Respawns = .never) -> StopAdvice { StopAdvice(strategy: strategy, respawns: respawns, effect: "") }
    func finding(_ item: String, _ rules: [String], _ verdict: Verdict = .mayStop, reason: String = "Không ai dùng tới nó.", _ advice: StopAdvice? = nil) -> Finding {
        Finding(itemId: item, verdict: verdict, confidence: .high, rules: rules, reason: reason, evidence: [:], unmeasured: [], stop: advice ?? stop(.signal))
    }
    func thing(_ pid: Int32, _ exe: String, mb: Int64, catalogId: String? = nil, orphan: Bool = false, project: String? = nil, port: Int? = nil, ageS: Int = 54_000,
               kind: ItemKind = .process) -> (ProcessRecord, Item) {
        let id = "proc:\(pid):1"
        return (ProcessRecord(pid: pid, ppid: Measured(1), exe: Measured(exe), footprintBytes: Measured(mb << 20), project: Measured(project), orphan: Measured(orphan),
                              net: ProcessNet(listen: port.map { [ListenSocket(addr: "*", port: $0)] } ?? []), catalogId: Measured(catalogId), itemId: Measured(id)),
                Item(id: id, kind: kind, label: exe, catalogId: catalogId, pids: [pid], footprintBytes: Measured(mb << 20), facts: ["age_s": .int(Int64(ageS))]))
    }
    func snapshot(_ things: [(ProcessRecord, Item)], _ findings: [Finding], _ lang: Lang = .vi) -> Snapshot {
        var s = SampleSnapshot.make()
        (s.lang, s.host.ncpu, s.owners) = (lang, 8, [])
        (s.processes, s.items, s.findings) = (things.map(\.0), things.map(\.1), findings)
        return s
    }
    func cleanups(_ s: Snapshot) -> [MenuCleanup] { MenuCleanup.make(s, overview: Overview.make(s, catalog: catalog), catalog: catalog, lang: s.lang) }
    func cleanups(_ things: [(ProcessRecord, Item)], _ findings: [Finding], _ lang: Lang = .vi) -> [MenuCleanup] { cleanups(snapshot(things, findings, lang)) }
    var watchman: (ProcessRecord, Item) { thing(500, "watchman", mb: 1843, catalogId: "watchman", ageS: 10_800) }
    var vite: (ProcessRecord, Item) { thing(600, "node", mb: 410, catalogId: "vite-dev", orphan: true, project: "design-kit", port: 5173) }
    var adb: (ProcessRecord, Item) { thing(700, "adb", mb: 14, catalogId: "adb-server", orphan: true) }
    var python: (ProcessRecord, Item) { thing(701, "python3", mb: 10, orphan: true) }

    @Test func watchmanWithNoClientsIsCleanedAtOnePress() throws {
        let c = try #require(cleanups([watchman], [finding("proc:500:1", ["watchman-no-subscribers"], .mayStop, reason: "Watchman đã chạy 3 giờ mà không công cụ nào dùng tới nó.", stop(.watchmanShutdown, .onDemand))]).first)
        #expect(c.id == "proc:500:1" && c.itemIds == ["proc:500:1"] && c.pids == [500] && c.name == "Watchman" && c.tag == .noClients && c.tagText == "0 client" && c.detail == "file watcher · chạy 3 giờ")
        #expect(c.losesNothing && c.sheet == nil && !c.manual && !c.isSmall && c.bytes == 1843 << 20)
        #expect(c.loses == MenuPoint("Tắt: không mất gì.", "Lần sau có công cụ cần, nó tự bật lại và quét lại thư mục một lần. macOS chỉ tự bật lại nó khi nó bị lỗi, không phải khi bạn tắt."))
        #expect(c.what == MenuPoint("Watchman", "Báo cho các công cụ lập trình (Metro, Jest…) biết file nào vừa được sửa. Watchman đã chạy 3 giờ mà không công cụ nào dùng tới nó."))
        let asked = try #require(cleanups([watchman], [finding("proc:500:1", ["watchman-no-subscribers"], .ask, stop(.watchmanShutdown, .onDemand))]).first)
        #expect(asked.unsure == "chưa chắc" && !asked.losesNothing && asked.sheet == nil && c.unsure == nil && asked.what == MenuPoint("Watchman", "Không ai dùng tới nó."), "the same signs, but it belongs to somebody who may be at work")
        #expect(cleanups([watchman], [finding("proc:500:1", ["memory-heavy"], .watch, stop(.watchmanShutdown, .onDemand))]).isEmpty, "big is no reason by itself")
        #expect(cleanups([watchman], [finding("proc:500:1", ["watchman-no-subscribers"], .mayStop, stop(.watchmanShutdown, .onDemand))], .en).first?.tagText == "0 clients")
    }

    @Test func aDevServerSomebodyLeftIsAskedAboutAndSaysWhatIsLost() throws {
        let c = try #require(cleanups([vite], [finding("proc:600:1", ["orphan-quiet"])]).first)
        #expect(c.name == "Vite dev server · design-kit" && c.title == "Vite dev server" && c.tag == .orphan(count: 1) && c.tagText == "orphan" && c.detail == "design-kit :5173 · chạy 15 giờ" && c.what == MenuPoint("Orphan process", "· không ai dùng tới nó."))
        #expect(!c.losesNothing && c.loses == MenuPoint("Tắt thì mất:", "trang xem thử ở localhost ngắt kết nối."))
        let sheet = try #require(c.sheet)
        #expect(sheet.title == "Tắt Vite dev server · design-kit?" && sheet.confirm == "Tắt")
        #expect(sheet.points == [MenuPoint("Mất:", "trang xem thử ở localhost ngắt kết nối."), MenuPoint("Không mất:", "code và file đã lưu."), MenuPoint(nil, "Cần lại thì chạy lại lệnh dev của dự án.")])
        #expect(cleanups([vite], [finding("proc:600:1", ["orphan-quiet"])], .en).first?.sheet?.points.map(\.lead) == ["Lost:", "Kept:", nil])
    }

    @Test func smallOrphansAreOneLineAndAskFirst() throws {
        let both = cleanups([adb, python], [finding("proc:700:1", ["orphan-quiet"]), finding("proc:701:1", ["orphan-quiet"])])
        let c = try #require(both.first)
        #expect(both.count == 1 && c.id == "small-orphans" && c.itemIds == ["proc:700:1", "proc:701:1"] && c.pids == [700, 701] && c.name == "adb + python3" && c.tag == .orphan(count: 2) && c.tagText == "orphan ×2")
        #expect(c.isSmall && c.bytes == 24 << 20 && c.detail == "chạy 15 giờ · rất nhẹ" && c.what.lead == "2 orphan process")
        #expect(!c.losesNothing && c.sheet?.title == "Tắt 2 orphan process?" && c.loses == MenuText.smallLoss(.vi), "hog does not know the Python program: it asks")
        let alone = try #require(cleanups([adb], [finding("proc:700:1", ["orphan-quiet"])]).first)
        #expect(!alone.losesNothing && alone.isSmall && alone.id == "proc:700:1" && alone.name == "adb server" && alone.sheet?.points.count == 2, "a phone that is connected to it loses its connection")
        let big = cleanups([vite, adb, python], [finding("proc:600:1", ["orphan-quiet"]), finding("proc:700:1", ["orphan-quiet"]), finding("proc:701:1", ["orphan-quiet"])])
        #expect(big.map(\.id) == ["proc:600:1", "small-orphans"] && !big[0].isSmall, "one worth its own line stays apart")
    }

    /// The words under the name say why it is listed, for somebody who does not know what a client is, too.
    @Test func theLineSaysWhyItIsWorthStopping() throws {
        let c = try #require(cleanups([watchman], [finding("proc:500:1", ["watchman-no-subscribers"], .mayStop, stop(.watchmanShutdown, .onDemand))]).first)
        #expect(MenuText.why(c, .vi) == "0 client: không app nào đang dùng" && MenuText.why(c, .en).hasSuffix(": no app uses it"))
        #expect(MenuText.identity(c) == "PID 500 · " + c.detail && !c.detail.isEmpty, "what there was no room for is under it")
        var orphan = c
        (orphan.tag, orphan.tagText, orphan.detail) = (.orphan(count: 1), "orphan", "web-app :5173 · chạy 5 giờ")
        #expect(MenuText.why(orphan, .vi) == "orphan · web-app :5173 · chạy 5 giờ" && MenuText.identity(orphan) == "PID 500 · web-app :5173 · chạy 5 giờ", "in full, where the line may be cut")
        (orphan.detail, orphan.pids) = ("", [])
        #expect(MenuText.why(orphan, .vi) == "orphan" && MenuText.identity(orphan) == nil)
        #expect(MenuText.spoken(c, .vi).contains("0 client: không app nào đang dùng, giữ "), "\(MenuText.spoken(c, .vi))")
        // Not sure: no connection right now is what was measured, and two containers have to be told apart.
        var container = c
        (container.unsure, container.detail) = ("chưa chắc", "shop · hay bị sập")
        #expect(MenuText.why(container, .vi) == "0 client · shop · hay bị sập" && MenuText.why(container, .en) == "0 client · shop · hay bị sập")
    }

    /// A wrong "Tắt" stops somebody's work, a missing one costs nothing: what hog is not sure of is shown, and that is all.
    @Test func whatHogIsNotSureOfHasNothingToPress() throws {
        let server = thing(900, "server", mb: 700, orphan: true, project: "api", port: 8080), found = finding("proc:900:1", ["orphan-unknown"], .watch, reason: "hog chưa biết nó là gì.")
        let all = cleanups([watchman, server], [finding("proc:500:1", ["watchman-no-subscribers"], .mayStop, stop(.watchmanShutdown, .onDemand)), found]), c = try #require(all.last)
        #expect(all.map(\.id) == ["proc:500:1", "proc:900:1"] && all.offered.map(\.id) == ["proc:500:1"], "the sure ones first")
        #expect(c.unsure == "chưa chắc" && c.sheet == nil && !c.losesNothing && !c.isSmall && c.tagText == "orphan" && c.loses == MenuText.stopYourself(.vi) && c.what == MenuPoint("Orphan process", "· hog chưa biết nó là gì."))
        #expect(!c.stopsAtOnce([]) && MenuText.spoken(c, .vi).contains("chưa chắc") && !MenuText.spoken(c, .vi).contains("giữ"))
        // It is no help to a job that waits for memory either: nobody says that it may be stopped.
        let room = MenuRoom(availableGb: 4, keptGb: 3.2, claimedGb: 0, floorGb: 2.4)
        var (mine, sure) = (c, all[0])
        (mine.gainBytes, sure.gainBytes) = (1 << 30, 1 << 30)
        #expect(MenuAdvice.fix(room, asked: 1, cleanups: [mine], .vi) == nil && MenuAdvice.fix(room, asked: 1, cleanups: [sure, mine], .vi)?.cleanupId == "proc:500:1")
        #expect(cleanups([server], [found], .en).first?.unsure == "not sure")
    }

    /// Not offered, and not a dead end either: whoever knows better gets to the page that can stop it.
    @Test func whatHogIsNotSureOfLeadsToWhereItCanBeStopped() throws {
        let server = thing(900, "server", mb: 700, orphan: true, project: "api"), container = Item(id: "ctr:abc", kind: .container, label: "web-app-db", catalogId: "docker-container", pids: [])
        var s = snapshot([watchman, server], [finding("proc:500:1", ["watchman-no-subscribers"], .mayStop, stop(.watchmanShutdown, .onDemand)), finding("proc:900:1", ["orphan-unknown"], .watch),
                                              finding("ctr:abc", ["container-no-clients"], .watch, reason: "Container chạy đã 3 ngày.\nKhông ai kết nối.", stop(.dockerContainer, .supervisor))])
        s.items.append(container)
        let all = cleanups(s), usage = MenuUsage.make(s, overview: Overview.make(s, catalog: catalog), queue: QueueOverview(), cleanups: all, lang: .vi)
        #expect(all.map(\.id) == ["proc:500:1", "proc:900:1", "ctr:abc"])
        let at = try #require(usage.place(of: all[1])), line = usage.rows.first { $0.id == at.row }?.lines.first { $0.id == at.line }
        #expect(line?.pids == [900] && line?.entry?.itemId == "proc:900:1" && usage.place(of: all[0])?.row == "cleanup:Watchman")
        #expect(usage.place(of: all[2]) == nil && all[2].name == "web-app-db" && all[2].loses.text == "chạy docker stop web-app-db.", "no page of the menu shows a container")
        #expect(all[2].what == MenuPoint("Docker container", "Container chạy đã 3 ngày. Không ai kết nối."), "one line, whatever the rules wrote")
    }

    @Test func whatOnlyAPersonCanCloseSaysHowAndOffersNoButton() throws {
        let session = thing(800, "claude", mb: 300, catalogId: "claude-code-session", kind: .claudeSession)
        let c = try #require(cleanups([session], [finding("proc:800:1", ["claude-session-abandoned"], .mayStop, stop(.manual))]).first)
        #expect(c.manual && !c.losesNothing && c.sheet?.confirm == "" && c.sheet?.points.count == 2 && c.sheet?.title.hasPrefix("Tự đóng") == true)
        #expect(!c.stopsAtOnce([]))
        // How long it has been idle is what counts, and was cut off beside the wide button: "web-app · r…".
        var (tab, idle) = session
        (tab.project, idle.facts["session.idle_s"]) = (Measured("web-app"), .int(10_800))
        func abandoned(_ rules: [String], _ lang: Lang) -> MenuCleanup? { cleanups([(tab, idle)], [finding("proc:800:1", rules, .mayStop, stop(.manual))], lang).first }
        #expect(abandoned(["claude-session-abandoned"], .vi).map { [$0.tagText, $0.detail] } == ["rảnh 3 giờ", "web-app"] && abandoned(["claude-session-abandoned"], .en).map { [$0.tagText, $0.detail] } == ["idle 3 hours", "web-app"])
        #expect(abandoned(["dormant-large"], .vi).map { [$0.tagText, $0.detail] } == ["để không", "web-app · chạy 15 giờ"], "how long it runs is no tag")
        // With only signs nobody is told to close it: it is shown, and its page says how.
        let app = try #require(cleanups([session], [finding("proc:800:1", ["dormant-large"], .watch, stop(.manual))]).first)
        #expect(app.unsure == "chưa chắc" && app.sheet == nil && [app].offered.isEmpty && app.loses == MenuText.stopYourself(isManual: true, .vi))
        // What macOS starts again goes only with a step more, and that is said first.
        var (record, job) = thing(810, "daemon", mb: 900)
        (record.orphan, job.facts["launchd.label"]) = (Measured(false), .string("com.vendor.daemon"))
        let how = try #require(cleanups([(record, job)], [finding("proc:810:1", ["watchman-no-subscribers"], .mayStop, stop(.manual))]).first?.sheet)
        #expect(how.points.first?.lead == "Cách tắt:" && how.points.first?.text.hasSuffix("hog không tự làm):") == true && how.command?.hasPrefix("launchctl bootout gui/") == true && how.command?.hasSuffix("com.vendor.daemon") == true && how.confirm.isEmpty)
        // launchd did not say whether it starts it again: then neither does hog, and the card does not say both.
        #expect(how.points.first?.text.contains("hog chưa biết nó có tự bật lại không") == true && !how.points.dropFirst().contains { $0.text.contains("bật lại") }, "\(how.points)")
        job.facts["launchd.restarts_after_stop"] = .bool(true)
        let sure = try #require(cleanups([(record, job)], [finding("proc:810:1", ["watchman-no-subscribers"], .mayStop, stop(.manual))]).first?.sheet)
        #expect(sure.points.first?.text.hasPrefix("launchd sẽ bật lại nó nếu chỉ tắt.") == true)
    }

    /// What still lies in RAM macOS could compress: it counts as available, so stopping it adds nothing. What is compressed gives back what it takes in the compressor.
    @Test func whatStoppingItGivesIsWhatItTakesInTheCompressor() throws {
        func gain(resident: Double?, compressor: Int64? = 4 << 30, stored: Int64? = 10 << 30, child: (mb: Int64, resident: Double)? = nil) -> Int64? {
            var (record, item) = watchman
            record.residentRatio = Measured(resident)
            var things = [(record, item)]
            if let child {
                var (p, i) = thing(501, "helper", mb: child.mb)
                (p.ppid, p.residentRatio) = (Measured(500), Measured(child.resident))
                things.append((p, i))
            }
            var s = snapshot(things, [finding("proc:500:1", ["watchman-no-subscribers"], .mayStop, stop(.watchmanShutdown, .onDemand))])
            (s.memory.compressorBytes, s.memory.compressedStoredBytes) = (Measured(compressor), Measured(stored))
            return cleanups(s).first?.gainBytes
        }
        #expect(gain(resident: 1) == 0 && gain(resident: 0) == Int64(Double(1843 << 20) * 0.4), "0,4 of what is stored is what it takes")
        #expect(gain(resident: 0.5) == Int64(Double(1843 << 20) * 0.5 * 0.4))
        #expect(gain(resident: 1, child: (1000, 0)) == 0, "its line says what it holds alone, and so does this")
        #expect(gain(resident: nil) == nil && gain(resident: 0, compressor: nil) == nil && gain(resident: 0, stored: 0) == nil, "not measured is not 0")
        #expect(MenuText.gain(bytes: 1843 << 20, gainGb: 0.8, .vi) == MenuPoint("Giữ 1,8 GB", "tính cả phần đã nén hoặc ở swap. Tắt nó thì RAM khả dụng thêm chừng 0,8 GB."))
        #expect(MenuText.gain(bytes: 900 << 20, gainGb: 0, .vi) == MenuPoint("Giữ 900 MB", "mà macOS vốn nén lại được khi cần, nên tắt nó thì RAM khả dụng gần như không đổi."))
    }

    @Test func onePressNeverSkipsASafetyGate() throws {
        func plan(_ gates: [GateCheck], action: StopAction = .watchmanShutdown, reason: String? = "nobody uses it", unmeasured: [String] = []) -> StopPlan {
            StopPlan(planId: "p", createdAt: Date(), expiresAt: Date(), identity: .process(500, startSec: 1, startUsec: 0), action: action, label: "watchman", itemId: "proc:500:1", rules: [], reason: reason, evidence: [:],
                     unmeasured: unmeasured, effect: "", steps: [], gates: gates)
        }
        let c = try #require(cleanups([watchman], [finding("proc:500:1", ["watchman-no-subscribers"], .mayStop, stop(.watchmanShutdown, .onDemand))]).first)
        let agreed = GateCheck(gate: "G7", result: .confirm, reason: "a person agrees")
        #expect(c.stopsAtOnce([plan([GateCheck(gate: "G1", result: .pass, reason: ""), agreed])]), "pressing the button is the agreement")
        #expect(!c.stopsAtOnce([plan([GateCheck(gate: "G1", result: .block, reason: "it is hog itself")])]), "a gate that says no")
        #expect(!c.stopsAtOnce([plan([GateCheck(gate: "G2", result: .confirm, reason: "another owner"), agreed])]) && !c.stopsAtOnce([plan([agreed], unmeasured: ["net.established"])]))
        #expect(!c.stopsAtOnce([plan([agreed], reason: nil)]) && !c.stopsAtOnce([plan([agreed], action: .manual)]) && !c.stopsAtOnce([]), "nothing planned is nothing agreed to")
        var asks = c
        asks.losesNothing = false
        #expect(!asks.stopsAtOnce([plan([agreed])]))
    }

    // MARK: the data

    @Test func theCatalogNamesWhatLosesNothingOneByOne() {
        #expect(catalog.warnings.isEmpty, "\(catalog.warnings)")
        #expect(catalog.entries.values.filter { $0.losesNothing == true }.map(\.id).sorted() == ["watchman"])
        for e in catalog.entries.values {
            let missing = (e.loses?.missingLanguages ?? []) + (e.keeps?.missingLanguages ?? [])
            #expect(missing.isEmpty, "\(e.id)")
            #expect((e.loses == nil) == (e.keeps == nil), "\(e.id): what is lost and what is kept are said together")
            if e.losesNothing == true { #expect(e.respawns == .onDemand && e.stop.strategy != .manual && e.loses == nil, "\(e.id): whoever needs it starts it again") }
        }
    }

    @Test func noticesLoadAndOnlyOpenSystemSettings() throws {
        #expect(notices.warnings.isEmpty && notices.entries.map(\.id) == ["spotlight"], "\(notices.warnings)")
        #expect(notices.entries.allSatisfy { $0.settingsUrl?.hasPrefix("x-apple.systempreferences:") != false })
        let dir = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("hog-notices-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        func entry(_ extra: String) -> String {
            #"{"id":"x","name":{"vi":"X","en":"X"},"processes":["x"],"min_cpu_pct":5,"detail":{"vi":"a","en":"a"},"what":{"vi":"a","en":"a"},"why_not":{"vi":"a","en":"a"},"provenance":{"added":"2026-12-25","source":"docs","verified":false}\#(extra)}"#
        }
        try Data(entry("").utf8).write(to: dir.appendingPathComponent("good.json"))
        try Data(entry(#","settings_url":"https://example.com""#).utf8).write(to: dir.appendingPathComponent("link.json"))
        try Data(entry(#","command":"killall x""#).utf8).write(to: dir.appendingPathComponent("code.json"))
        let read = NoticeEntry.load(DataSource(bundledDirectory: dir, localDirectory: nil))
        #expect(read.entries.count == 1 && read.warnings.map(\.file).sorted() == ["code.json", "link.json"], "\(read.warnings)")
    }

    @Test func spotlightIsToldAboutWhileItUsesTheCPU() throws {
        func overview(mds: Double) -> Overview {
            var s = SampleSnapshot.make()
            (s.lang, s.host.ncpu) = (.vi, 8)
            s.cpu = CPUInfo(idlePct: Measured(60), thermal: Measured(.nominal), systemPct: 200, system: [CPUUser(id: "mds_stores", label: "mds_stores", pct: mds, count: 1), CPUUser(id: "mds", label: "mds", pct: 16, count: 1),
                                                                                                    CPUUser(id: "WindowServer", label: "WindowServer", pct: 40, count: 1)], restPct: 16)
            return Overview.make(s, catalog: catalog)
        }
        let n = try #require(MenuNotice.make(overview: overview(mds: 96), entries: notices.entries, cores: 8, lang: .vi).first)
        #expect(n.id == "spotlight" && n.name == "Spotlight" && n.tagText == "CPU cao" && n.measure == "1,1 / 8 core" && n.detail == "đang index · tự xong" && n.what.lead == "mds_stores")
        #expect(n.whyNot == MenuPoint("Không tắt được:", "kill thì macOS bật lại và index từ đầu.") && n.tip?.lead == "Cách bớt hẳn:" && n.settingsURL == "x-apple.systempreferences:com.apple.Spotlight-Settings.extension")
        #expect(n.processes.contains("mds") && MenuNotice.make(overview: overview(mds: 96), entries: notices.entries, cores: 8, lang: .en).first?.measure == "1.1 / 8 cores")
        #expect(MenuNotice.make(overview: overview(mds: 40), entries: notices.entries, cores: 8, lang: .vi).isEmpty, "7 % of the machine is what Spotlight always does")
    }

    @Test func whatTheMenuSaysAfterwards() {
        #expect(MenuText.cleaned("watchman", gainGb: 0.7, .vi) == "Đã tắt watchman · trả lại chừng 0,7 GB." && MenuText.cleaned("watchman", gainGb: 0.7, .en) == "Stopped watchman · gave back about 0.7 GB.")
        #expect(MenuText.cleaned("watchman", gainGb: nil, .en) == "Stopped watchman." && MenuText.cleaned("watchman", gainGb: 0, .vi) == "Đã tắt watchman.", "not known, and next to nothing: nothing to say")
        #expect(MenuText.removed("Jest · web-app", .vi) == "Jest · web-app không còn trong queue." && MenuText.isRunning("Jest · web-app", .en) == "Jest · web-app is running.")
        #expect(MenuText.movedFirst("Jest · web-app", shortGb: 0.6, .vi) == "Jest · web-app lên đầu queue. Còn thiếu 0,6 GB RAM." && MenuText.movedFirst("Jest · web-app", shortGb: 0, .vi) == "Jest · web-app lên đầu queue.")
        #expect(MenuText.resumed("swift build · web-app", .vi) == "swift build · web-app chạy tiếp. Máy có thể khựng vì RAM còn thiếu." && MenuText.stopped("Jest · web-app", usedGb: 1.1, .vi) == "Đã dừng Jest · web-app · trả 1,1 GB.")
    }
}

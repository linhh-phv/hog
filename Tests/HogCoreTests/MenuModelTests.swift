import Foundation
import Testing
@testable import HogCore

/// The whole menu from a scan and the queue's look, as the app makes it: once for a scan, and every second for the queue.
@Suite struct MenuModelTests {
    let catalog: Catalog = .load(DataSource(bundledDirectory: DataSource.standard("catalog").bundledDirectory, localDirectory: nil))
    let notices = NoticeEntry.load(DataSource(bundledDirectory: DataSource.standard("notices").bundledDirectory, localDirectory: nil)).entries
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    var nowMs: Double { now.timeIntervalSince1970 * 1000 }

    /// Somebody is at the machine, and the sessions opened under `/work/agents` work on their own.
    var policy: QueuePolicy {
        var p = QueuePolicy()
        p.busyHours = .init(days: Array(0...6), ranges: [["00:00", "24:00"]])
        p.busy = QueueLimits(budgetPct: 50, keepFreePct: 30, brakePct: 20)
        p.unattended = ["/work/agents"]
        return p
    }

    func proc(_ pid: Int32, _ exe: String, mb: Int64, cpu: Double = 0, parent: Int32 = 1, project: String? = nil, cwd: String? = nil, item: String? = nil, catalogId: String? = nil) -> ProcessRecord {
        ProcessRecord(pid: pid, ppid: Measured(parent), exe: Measured(exe), footprintBytes: Measured(mb << 20), cpu: ProcessCPU(nowPct: Measured(cpu)), cwd: Measured(cwd), project: Measured(project),
                      catalogId: Measured(catalogId), itemId: Measured(item))
    }

    /// Two Claude sessions, one of them working alone; that one runs Jest for `web-app` from the folder that keeps its checkouts. Watchman has no clients, and Spotlight indexes.
    func snapshot() -> Snapshot {
        var s = SampleSnapshot.make()
        (s.lang, s.host.ncpu, s.owners, s.takenAt) = (.vi, 8, [], now.addingTimeInterval(-3))
        s.processes = [
            proc(200, "claude", mb: 300, cpu: 4, project: "workspace", cwd: "/work/agents/workspace", item: "claude:200"), proc(210, "claude", mb: 290, project: "api", cwd: "/work/me/api", item: "claude:210"),
            proc(300, "bash", mb: 5, parent: 200, project: "workspace"), proc(301, "node", mb: 1400, cpu: 176, parent: 300, project: "workspace"),
            proc(400, "tsserver", mb: 400, project: "web-app"),
            proc(500, "watchman", mb: 1843, item: "proc:500:1", catalogId: "watchman"),
        ]
        // A tenth of it lies in RAM, and what is compressed takes four tenths of its size there: 663 MB more once it is gone.
        s.processes[s.processes.count - 1].residentRatio = Measured(0.1)
        (s.memory.compressorBytes, s.memory.compressedStoredBytes) = (Measured(4 << 30), Measured(10 << 30))
        s.items = [Item(id: "claude:200", kind: .claudeSession, label: "Claude", pids: [200]), Item(id: "claude:210", kind: .claudeSession, label: "Claude", pids: [210]),
                   Item(id: "proc:500:1", kind: .process, label: "watchman", catalogId: "watchman", pids: [500], footprintBytes: Measured(1843 << 20), facts: ["age_s": .int(10_800)])]
        s.findings = [Finding(itemId: "proc:500:1", verdict: .mayStop, confidence: .high, rules: ["watchman-no-subscribers"], reason: "Watchman đã chạy 3 giờ mà không công cụ nào dùng tới nó.", evidence: [:], unmeasured: [],
                              stop: StopAdvice(strategy: .watchmanShutdown, respawns: .onDemand, effect: ""))]
        (s.memory.pressure, s.memory.swapUsedBytes) = (Measured(.warn), Measured(3 << 30))
        s.cpu = CPUInfo(idlePct: Measured(55.5), thermal: Measured(.nominal), systemPct: 160, system: [CPUUser(id: "mds_stores", label: "mds_stores", pct: 112, count: 1), CPUUser(id: "WindowServer", label: "WindowServer", pct: 32, count: 1)],
                        restPct: 16)
        return s
    }

    var running: Ticket {
        var t = Ticket(id: 9, state: .running, rank: 1 + Courtesy.behind, at: nowMs - 500_000, ram: 2.4, name: "jest --ci", place: "hub", since: nowMs - 30_000, used: 1.4, by: "hog", root: ProcessMark(pid: 300, sec: 0, usec: 0))
        (t.project, t.tool, t.unattended) = ("web-app", "Jest", true)
        return t
    }
    var mine: Ticket {
        var t = Ticket(id: 21, rank: 1, at: nowMs - 492_000, ram: 1.5, name: "go test ./... -race", place: "api", by: "hog")
        (t.project, t.tool, t.unattended, t.front) = ("api", "Go test", false, nowMs - 100_000)
        return t
    }
    func look(_ tickets: [Ticket], freeGb: Double? = 4.9, cpuIdle: Double? = 50) -> QueueOverview {
        QueueOverview.make(tickets: tickets, machine: MachineState(totalGb: 16, freePct: freeGb.map { $0 / 16 * 100 }, pressure: 2, cpuIdlePct: cpuIdle), policy: policy, at: now, lang: .vi)
    }
    func scan(_ tickets: [Ticket]) -> MenuScan {
        let s = snapshot()
        return MenuScan.make(s, overview: Overview.make(s, catalog: catalog), catalog: catalog, notices: notices, queue: look(tickets), policy: policy)
    }

    @Test func theWholeMenuFromAScanAndTheQueue() throws {
        let q = look([running, mine]), m = MenuModel.make(scan: scan([running, mine]), queue: q, at: now, lang: .vi)
        // The person's own job is first in line and 600 MB short; Watchman holds 1,8 GB that nobody uses.
        #expect(m.status == MenuStatus(tone: .act, title: "Job của bạn chờ RAM", detail: "Thiếu 0,6 GB RAM · tắt Watchman là đủ."))
        #expect(m.meters.availableGb == 4.9 && m.meters.keptGb == 4.0 && m.meters.claimedGb == 0 && m.meters.roomGb == 0.9 && m.queue.roomGb == m.meters.roomGb, "the tile and the queue show one sum")
        #expect(m.meters.cpuBusyPct == 50 && m.meters.cpu.word == "vừa" && abs((m.usage?.cpuPct ?? 0) - 44.5) < 1e-9 && m.meters.swapBytes == 3 << 30 && m.meters.pressure == .warn && m.meters.totalGb == 16)
        let usage = try #require(m.usage)
        #expect(usage.rows.first { $0.id == "project:web-app" }?.lines.first?.name == "Jest · node + bash", "called from the folder that keeps the checkouts, shown with its project")
        #expect(usage.rows.first { $0.kind == .sessions }?.name == "Claude Code ×2" && usage.rows.first { $0.kind == .sessions }?.summary == "2 session · 1 tự chạy")
        #expect(usage.rows.contains { $0.cleanupId == "proc:500:1" && $0.flag == .cleanable } && usage.rows.contains { $0.id == "notice:spotlight" } && usage.rows.allSatisfy { $0.id != "project:workspace" })
        #expect(m.cleanups.map(\.id) == ["proc:500:1"] && m.cleanups[0].losesNothing && m.reclaimableBytes == 1843 << 20 && m.notices.map(\.id) == ["spotlight"])
        guard case .short(let card)? = m.queue.waiting.first?.slot else { Issue.record("\(String(describing: m.queue.waiting.first?.slot))"); return }
        #expect(card.fix?.cleanupId == "proc:500:1" && card.fix?.isEnough == true && card.fix?.text.plain == "Tắt Watchman là đủ (thêm chừng 0,6 GB).")
        #expect(m.queue.yours == .init(running: 0, waiting: 1) && m.queue.running.first?.owner == .unattended && !m.isPending && m.takenAt == now.addingTimeInterval(-3))
        #expect(m.processCount != nil && m.selfBytes != nil)
    }

    @Test func theQueueMovesEverySecondOnTheSameScan() {
        let scan = scan([running, mine])
        // Watchman was cleaned up and the memory is back: the job gets in. The scan is the old one, the queue is not.
        var started = mine
        (started.state, started.since, started.used, started.front) = (.running, nowMs + 2000, 0.2, nil)
        let later = now.addingTimeInterval(5), q = QueueOverview.make(tickets: [running, started], machine: MachineState(totalGb: 16, freePct: 42, pressure: 2, cpuIdlePct: 50), policy: policy, at: later, lang: .vi)
        let m = MenuModel.make(scan: scan, queue: q, at: later, lang: .vi)
        #expect(m.queue.waiting.isEmpty && m.queue.running.count == 2 && m.queue.yours == .init(running: 1, waiting: 0) && m.meters.availableGb == 6.7)
        #expect(m.status.detail == "Job của bạn đang chạy." && m.status.tone == .working, "\(m.status)")
        #expect(m.usage == scan.usage && m.meters.cpuBusyPct == 50, "what runs is of the scan's moment, the tile is of this one")
        var full = q
        full.machine.cpuIdlePct = 3
        let hot = MenuModel.make(scan: scan, queue: full, at: later, lang: .vi)
        #expect(hot.meters.cpuBusyPct == 97 && hot.meters.cpu.word == "cao" && hot.status.title == MenuText.fullCapacity(.vi), "the tile and the line at the top say what the queue waits for")
        full.machine.cpuIdlePct = nil
        #expect(MenuModel.make(scan: scan, queue: full, at: later, lang: .vi).meters.cpuBusyPct == 44.5, "not measured just now: what the scan said")
        #expect([0.0, 39, 40, 69, 70, 100].map { MenuText.cpuWord(busyPct: $0, .vi) } == ["thấp", "thấp", "vừa", "vừa", "cao", "cao"])
    }

    /// The scan may be hours old when the menu opens, and it does not come again while macOS runs out of memory. The queue looks every second.
    @Test func pressureIsThatOfTheLastLookAndNotOfTheScan() {
        var old = scan([])
        old.overview.pressure = .critical
        var q = look([])
        (q.machine.pressure, q.machine.freePct) = (1, 60)
        let m = MenuModel.make(scan: old, queue: q, at: now, lang: .vi)
        #expect(m.meters.pressure == .normal && m.status.tone != .critical, "\(m.status)")
        (old.overview.pressure, q.machine.pressure) = (.normal, 4)
        #expect(MenuModel.make(scan: old, queue: q, at: now, lang: .vi).status == MenuStatus(tone: .critical, title: "Máy thiếu RAM", detail: "Nên tắt Watchman, đang giữ 1,8 GB RAM.", brief: "Nên tắt Watchman."))
        q.machine.pressure = nil
        old.overview.pressure = .warn
        #expect(MenuModel.make(scan: old, queue: q, at: now, lang: .vi).meters.pressure == .warn, "not measured just now: what the scan said")
    }

    @Test func beforeTheFirstScanTheQueueIsShownAndTheRestIsLeftOpen() {
        let m = MenuModel.make(scan: nil, queue: look([running, mine]), at: now, lang: .vi)
        #expect(m.isPending && m.usage == nil && m.cleanups.isEmpty && m.reclaimableBytes == nil && m.processCount == nil && m.meters.swapBytes == nil && m.meters.memoryUsedBytes == nil && m.takenAt == now)
        #expect(m.queue.waiting.count == 1 && m.meters.availableGb == 4.9 && m.meters.cpuBusyPct == 50 && m.meters.roomGb == 0.9)
        guard case .short(let card)? = m.queue.waiting.first?.slot else { Issue.record("no card"); return }
        #expect(card.fix == nil && card.holder?.lead == "Jest · web-app" && m.status == MenuStatus(tone: .working, title: "Máy đang chạy job", detail: "Job của bạn chờ RAM · thiếu 0,6 GB."))
        let empty = MenuModel.make(scan: nil, queue: look([], freeGb: nil, cpuIdle: nil), at: now, lang: .en)
        #expect(empty.status.title == "Scanning" && empty.meters.availableGb == nil && empty.meters.cpuBusyPct == nil && empty.queue.emptyText == "No heavy jobs.", "nothing measured is not a machine that is fine")
    }

    @Test func whatIsTooSmallToMatterCanBeLeftOut() {
        var scan = scan([])
        var small = scan.cleanups[0]
        (small.id, small.itemIds, small.bytes, small.isSmall) = ("small-orphans", ["proc:700:1", "proc:701:1"], 24 << 20, true)
        scan.cleanups.append(small)
        let all = MenuModel.make(scan: scan, queue: look([]), at: now, lang: .vi), without = MenuModel.make(scan: scan, queue: look([]), showsSmall: false, at: now, lang: .vi)
        #expect(all.cleanups.map(\.id) == ["proc:500:1", "small-orphans"] && all.reclaimableBytes == 1867 << 20)
        #expect(without.cleanups.map(\.id) == ["proc:500:1"] && without.reclaimableBytes == 1843 << 20, "nor counted in what could be freed")
    }

    /// The line at the top said 1,7 GB and the head of the list "giữ 2,6 GB": the second had a Claude session in it that hog does not close.
    @Test func whatOnlyThePersonCanCloseIsCountedApart() {
        var scan = scan([]), session = scan.cleanups[0]
        (session.id, session.itemIds, session.bytes, session.manual, session.losesNothing) = ("claude:300", ["claude:300"], 922 << 20, true, false)
        scan.cleanups.append(session)
        func menu(_ lang: Lang = .vi) -> MenuModel { MenuModel.make(scan: scan, queue: look([]), at: now, lang: lang) }
        #expect(MenuText.holds(menu(), .vi) == "1 thứ · giữ 1,8 GB RAM · 922 MB bạn tự đóng" && menu().status.detail == "Nên tắt Watchman, đang giữ 1,8 GB RAM.", "\(menu().status.detail)")
        scan.cleanups.removeFirst()
        #expect(MenuText.holds(menu(), .vi) == "922 MB bạn tự đóng" && MenuText.holds(menu(), .en) == "922 MB to close yourself" && !menu().status.detail.lowercased().contains("tắt"), "\(menu().status.detail)")
        scan.cleanups[0].bytes = nil
        #expect(MenuText.holds(menu(), .vi) == nil, "a container: nobody measured it, and that is not 0 GB")
    }

    @Test func sessionsThatWorkAloneAreToldApartByWhereTheyWereOpened() {
        #expect(scan([]).sessions == MenuSessions(all: 2, unattended: 1))
        let s = snapshot(), nobody = MenuScan.make(s, overview: Overview.make(s, catalog: catalog), catalog: catalog, notices: notices, queue: look([]), policy: QueuePolicy())
        #expect(nobody.sessions == MenuSessions(all: 2, unattended: nil) && nobody.usage.rows.first { $0.kind == .sessions }?.summary == "2 session")
        let m = MenuModel.make(scan: scan([]), queue: look([]), at: now, lang: .vi)
        #expect(m.queue.emptyText == "Không có job nặng nào. hog đang theo dõi 2 Claude session: bạn và 1 session tự chạy.")
    }

    // MARK: fixed words

    @Test func everyLabelIsThereInBothLanguages() {
        for label in MenuLabel.allCases {
            #expect(!MenuText.label(label, .vi).isEmpty && !MenuText.label(label, .en).isEmpty, "\(label)")
        }
        #expect(MenuText.label(.cleanUp, .vi) == "Nên tắt" && MenuText.label(.clean, .vi) == "Tắt" && MenuText.label(.clean, .en) == "Stop" && MenuText.label(.yours, .vi) == "của bạn", "a button says what it does")
    }

    @Test func linesWithNumbersInThem() {
        var job = MenuQueue.Job(id: 1, title: "Go test · api", note: "./... -race", state: .waiting(position: 1), askedGb: 1.5, since: now.addingTimeInterval(-492), command: "go test ./... -race")
        #expect(MenuText.waits(job, at: now, .vi) == "cần 1,5 GB RAM · chờ 8:12")
        job.since = now.addingTimeInterval(-5)
        #expect(MenuText.waits(job, at: now, .en) == "needs 1.5 GB RAM · waiting 0:05")
        job.overLimit = "vượt hạn mức 8 GB"
        #expect(MenuText.waits(job, at: now, .vi) == "cần 1,5 GB", "what it is over is said next to it, in another colour, and both have to fit")
        (job.overLimit, job.untilAway) = (nil, true)
        #expect(MenuText.waits(job, at: now, .vi) == "cần 1,5 GB RAM · chờ lúc vắng máy")
        #expect(MenuText.holding(3.8, .vi) == "giữ 3,8 GB RAM" && MenuText.roomFor(0.9, .vi) == "còn nhận được 0,9 GB RAM" && MenuText.roomFor(0, .en) == "room for 0 GB of RAM")
        #expect(MenuText.shortSlot(0.6, .vi) == ("Thiếu", "0,6 GB") && MenuText.shortSlot(0.6, .en) == ("0.6 GB", "short"))
        #expect(MenuText.working(.cancel, isWaiting: true, .vi) == "Đang bỏ…" && MenuText.working(.cancel, isWaiting: false, .vi) == "Đang dừng…" && MenuText.working(.first, isWaiting: true, .en) == "Moving up…")
        #expect(MenuText.pid(40122, owner: .you, .vi) == "PID 40122 · session của bạn" && MenuText.pid(40122, owner: nil, .vi) == "PID 40122" && MenuText.pids([84521, 34381]) == "PID 84521, 34381")
        #expect(MenuText.more(processes: 213, .vi) == "Tất cả 213 process" && MenuText.more(processes: 213, .en) == "All 213 processes" && MenuText.all(processes: 1, .en) == "1 process")
        #expect(MenuText.rest(.init(count: 5, bytes: 2 << 30, cpuPct: 3), .vi) == "5 nhóm khác · 2 GB · 3 %" && MenuText.rest(.init(count: 1, bytes: 300 << 20, cpuPct: 0.4), .en) == "1 more group · 300 MB · <1 %")
        #expect(MenuText.ofTotal(16, .vi) == "/ 16 GB" && MenuText.usesRAM(22 << 20, .vi) == "Tự dùng 22 MB RAM" && MenuText.updated("10:52:07", .en) == "Updated 10:52:07")
        #expect(MenuText.queueOff(until: now.addingTimeInterval(41.5 * 60), at: now, .vi) == "Đang tắt, còn 42 phút.")
        #expect(MenuText.hint(.first, owner: .you, position: 3, .vi).hasPrefix("Đưa lên đầu queue; tự chạy") && MenuText.hint(.first, owner: .unattended, position: 1, .vi).hasPrefix("Bỏ hạn mức"))
        let sheet = MenuText.queueOffSheet(look([running, mine]), .vi)
        #expect(sheet.title == "Tắt queue?" && sheet.confirm == "Tắt" && sheet.points.first?.text.hasPrefix("1 job đang chờ") == true && MenuText.queueOffSheet(look([]), .vi).points.first?.text == "Giờ không có job nào đang chờ.")
    }
}

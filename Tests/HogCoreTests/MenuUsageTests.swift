import Foundation
import Testing
@testable import HogCore

/// What runs, as the menu lists it. A made-up scan of a machine with 8 cores: an editor, a Claude session opened where checkouts are kept (`workspace`), a job that session runs for
/// `web-app`, a file watcher nobody uses, and macOS's own programs.
@Suite struct MenuUsageTests {
    let catalog: Catalog = .load(DataSource(bundledDirectory: DataSource.standard("catalog").bundledDirectory, localDirectory: nil))
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    var nowMs: Double { now.timeIntervalSince1970 * 1000 }

    func proc(_ pid: Int32, _ exe: String, mb: Int64, cpu: Double = 0, parent: Int32 = 1, project: String? = nil, owner: String? = nil, item: String? = nil) -> ProcessRecord {
        ProcessRecord(pid: pid, ppid: Measured(parent), exe: Measured(exe), footprintBytes: Measured(mb * 1_000_000), cpu: ProcessCPU(nowPct: Measured(cpu)), project: Measured(project),
                      ownerId: Measured(owner), itemId: Measured(item))
    }

    /// CPU in % of one core, as a scan has it: 340 of 800 in all, so the machine is 42,5 % busy.
    func snapshot(pressure: Pressure = .normal) -> Snapshot {
        var s = SampleSnapshot.make()
        (s.lang, s.host.ncpu) = (.vi, 8)
        s.owners = [Owner(id: "app:code", kind: .app, label: "Visual Studio Code"), Owner(id: "app:dock", kind: .app, label: "Dock")]
        s.processes = [
            proc(100, "Code Helper", mb: 1000, cpu: 8, owner: "app:code"), proc(101, "Code Helper", mb: 1000, cpu: 8, owner: "app:code"),
            proc(200, "claude", mb: 300, cpu: 4, project: "workspace", item: "claude:200"),
            proc(300, "bash", mb: 5, parent: 200, project: "workspace"), proc(301, "node", mb: 600, cpu: 80, parent: 300, project: "workspace"), proc(302, "node", mb: 500, cpu: 64, parent: 301, project: "workspace"),
            proc(400, "tsserver", mb: 400, project: "web-app"),
            proc(500, "watchman", mb: 1800), proc(600, "Dock", mb: 40, owner: "app:dock"),
        ]
        s.items = [Item(id: "claude:200", kind: .claudeSession, label: "Claude", pids: [200])]
        s.findings = []
        s.memory.pressure = Measured(pressure)
        s.cpu = CPUInfo(idlePct: Measured(57.5), thermal: Measured(.nominal), systemPct: 160, system: [CPUUser(id: "mds_stores", label: "mds_stores", pct: 96, count: 1), CPUUser(id: "WindowServer", label: "WindowServer", pct: 40, count: 1)],
                        restPct: 16)
        return s
    }

    func queue(_ tickets: [Ticket], freeGb: Double = 9) -> QueueOverview {
        QueueOverview.make(tickets: tickets, machine: MachineState(totalGb: 16, freePct: freeGb / 16 * 100, pressure: 1, cpuIdlePct: 57.5), policy: QueuePolicy(), at: now, lang: .vi)
    }
    func job(_ id: Int32 = 9, root: Int32 = 300, project: String? = "Web-App", frozen: Bool? = nil) -> Ticket {
        var t = Ticket(id: id, state: .running, at: nowMs - 60_000, ram: 2, name: "jest --ci", place: "hub", since: nowMs - 50_000, used: 1.1, frozen: frozen, by: "hog", root: ProcessMark(pid: root, sec: 0, usec: 0))
        (t.project, t.tool) = (project, "Jest")
        return t
    }
    var watchman: MenuCleanup {
        MenuCleanup(id: "watchman", name: "watchman", tag: .noClients, tagText: "0 client", detail: "file watcher · rảnh 3 giờ", bytes: 1_800_000_000, pids: [500], what: MenuPoint("watchman", "là file watcher."),
                    loses: MenuPoint(nil, ""), losesNothing: true)
    }
    var spotlight: MenuNotice {
        MenuNotice(id: "spotlight", name: "Spotlight", tagText: "CPU cao", measure: "", detail: "đang index · tự xong", what: MenuPoint("mds_stores", "lập index."), whyNot: MenuPoint(nil, ""), processes: ["mds_stores", "mds"])
    }
    func usage(_ tickets: [Ticket] = [], cleanups: [MenuCleanup] = [], notices: [MenuNotice] = [], pressure: Pressure = .normal, freeGb: Double = 9) -> (usage: MenuUsage, overview: Overview) {
        let s = snapshot(pressure: pressure), o = Overview.make(s, catalog: catalog)
        return (MenuUsage.make(s, overview: o, queue: queue(tickets, freeGb: freeGb), sessions: MenuSessions(all: 1, unattended: nil), cleanups: cleanups, notices: notices, lang: .vi), o)
    }
    func row(_ u: MenuUsage, _ id: String) -> MenuUsage.Row? { u.rows.first { $0.id == id } }
    func close(_ a: Double?, _ b: Double) -> Bool { a.map { abs($0 - b) < 1e-9 } ?? false }

    @Test func everyLineOfCPUAddsUpToTheTileWhateverIsMoved() throws {
        let plain = usage(), moved = usage([job()], cleanups: [watchman], notices: [spotlight])
        let before = moved.overview.groups.compactMap(\.cpu).reduce(0, +) + (moved.overview.cpuUnassigned ?? 0)
        #expect(close(moved.overview.cpuUsed, 42.5) && close(before, 42.5), "the scan itself adds up: \(before)")
        for u in [plain.usage, moved.usage] {
            #expect(close(u.cpuPct, 42.5), "\(u.cpuPct)")
            #expect(u.rows.reduce(Int64(0)) { $0 + ($1.bytes ?? 0) } == 5_645_000_000, "and nothing of the memory is lost or counted twice")
            for r in u.rows { #expect(close(r.lines.compactMap(\.cpuPct).reduce(0, +), r.cpuPct ?? 0) && r.lines.compactMap(\.bytes).reduce(0, +) == r.bytes ?? 0, "\(r.id): its lines are all of it") }
            let system = try #require(u.system)
            #expect(close(system.lines.compactMap(\.cpuPct).reduce(0, +), system.cpuPct ?? -1), "macOS's own programs with the small ones as one line")
        }
        let meters = MenuMeters.make(overview: moved.overview, queue: queue([job()]), front: nil, cores: 8, isCritical: false, lang: .vi)
        #expect(close(meters.cpuBusyPct, moved.usage.cpuPct), "measured at the same moment, the tile is what the lines add up to")
    }

    @Test func aJobGoesToTheProjectItWorksForWithEverythingItStarted() throws {
        let u = usage([job()]).usage
        let web = try #require(row(u, "project:web-app")), line = try #require(web.lines.first { $0.id == "job:9" })
        #expect(web.bytes == 1_505_000_000 && close(web.cpuPct, 18) && web.kind == .project && web.name == "web-app", "the row that was there, whatever case the ticket writes it in")
        #expect(line.name == "Jest · node + bash" && line.pids == [300, 301, 302] && line.bytes == 1_105_000_000 && close(line.cpuPct, 18))
        #expect(web.advice?.lead == "Job trong queue của dự án." && web.summary.hasPrefix("Jest · node + bash"))
        #expect(row(u, "project:workspace") == nil, "nothing of its own is left where it was called from")
        let fresh = try #require(row(usage([job(project: "api")]).usage, "project:api"))
        #expect(fresh.bytes == 1_105_000_000 && fresh.lines.count == 1, "a project that had no row gets one")
        #expect(row(usage([job(project: nil)]).usage, "project:hub")?.lines.contains { $0.id == "job:9" } == true, "a ticket that names no project: its place")
        #expect(usage([job(root: 4242)]).usage.rows.contains { $0.lines.contains { $0.id == "job:9" } } == false, "a job the scan did not see moves nothing")
    }

    @Test func theClaudeSessionsAreOneLine() throws {
        let sessions = try #require(row(usage().usage, "sessions"))
        #expect(sessions.kind == .sessions && sessions.name == "Claude Code ×1" && sessions.bytes == 300_000_000 && close(sessions.cpuPct, 0.5) && sessions.summary == "1 session")
        #expect(sessions.lines.map(\.name) == ["Claude session · workspace"] && sessions.advice?.lead == "Chính các session Claude.")
        let workspace = try #require(row(usage().usage, "project:workspace"))
        #expect(workspace.bytes == 1_105_000_000 && !workspace.lines.contains { $0.pids.contains(200) }, "what the session started stays with the project")
        #expect(MenuText.sessions(4, unattended: 3, .vi) == "4 session · 3 tự chạy" && MenuText.sessions(1, unattended: 0, .en) == "1 session" && MenuText.sessions(2, unattended: nil, .en) == "2 sessions")
    }

    @Test func somethingWorthCleaningUpGetsALineOfItsOwn() throws {
        let u = usage(cleanups: [watchman]).usage
        let tool = try #require(row(u, "cleanup:watchman"))
        #expect(tool.project == nil)
        #expect(tool.kind == .tool && tool.flag == .cleanable && tool.cleanupId == "watchman" && tool.bytes == 1_800_000_000 && tool.summary == "file watcher · rảnh 3 giờ" && tool.advice?.lead == "watchman")
        #expect(tool.lines.first?.entry?.pids == [500], "its page of one process is still reachable")
        let other = try #require(u.rows.first { $0.kind == .other })
        #expect(other.bytes == 40_000_000 && other.summary == "1 process" && u.sorted(by: .ram).last?.id == other.id && u.sorted(by: .cpu).last?.id == other.id)
        var small = watchman
        (small.id, small.bytes) = ("small", 24_000_000)
        #expect(row(usage(cleanups: [small]).usage, "cleanup:small") == nil, "too small for a line among what runs")
        var gone = watchman
        gone.pids = [4242]
        #expect(row(usage(cleanups: [gone]).usage, "cleanup:watchman") == nil)
    }

    /// Two language servers of closed windows were two rows "TypeScri…", and nobody could tell which was which.
    @Test func twoOfAKindAreOneRow() throws {
        func server(_ pid: Int32, _ project: String) -> MenuCleanup {
            MenuCleanup(id: "proc:\(pid)", name: "TypeScript server · \(project)", title: "TypeScript server", tag: .orphan(count: 1), tagText: "orphan", detail: "\(project) · chạy 5 giờ", bytes: 400_000_000, pids: [pid],
                        what: MenuPoint("Orphan process", "·"), loses: MenuPoint(nil, ""), losesNothing: false, project: project)
        }
        let one = try #require(row(usage(cleanups: [server(400, "web-app")]).usage, "cleanup:TypeScript server"))
        #expect(one.name == "TypeScript server" && one.project == "web-app" && one.cleanupId == "proc:400" && one.summary == "web-app · chạy 5 giờ")
        let u = usage(cleanups: [server(400, "web-app"), server(302, "design-kit")]).usage, two = try #require(row(u, "cleanup:TypeScript server"))
        #expect(two.name == "TypeScript server ×2" && two.lines.map(\.name) == ["TypeScript server · design-kit", "TypeScript server · web-app"] && two.bytes == 900_000_000 && two.flag == .cleanable)
        #expect(two.cleanupId == nil && two.project == nil && two.summary.isEmpty && two.advice?.text == "Mỗi cái có nút riêng ở mục Nên tắt.", "no button that would stop only one of them")
        #expect(u.place(of: server(302, "design-kit"))?.row == "cleanup:TypeScript server")
    }

    /// Somebody reads the page of a process while its line becomes another one: an editor has connected to it, or it stands in "Nên tắt" by now. The page said that it had ended.
    @Test func aPageFindsItsProcessAgainWhenTheLineHasAnotherName() throws {
        var s = snapshot()
        let index = try #require(s.processes.firstIndex { $0.pid == 400 }), item = "proc:400:1"
        s.processes[index].itemId = Measured(item)
        s.items.append(Item(id: item, kind: .process, label: "tsserver", pids: [400]))
        let u = MenuUsage.make(s, overview: Overview.make(s, catalog: catalog), queue: queue([]), lang: .vi)
        let row = try #require(u.rows.first { $0.id == "project:web-app" }), its = try #require(row.lines.first { $0.pids == [400] })
        #expect(its.entry?.itemId == item && u.line(its.id, in: row.id)?.entry == its.entry)
        #expect(u.line("name:tsserver#orphan somebody", in: row.id, item: item)?.entry == its.entry && u.line(its.id, in: "cleanup:tsserver", item: item)?.row.id == row.id, "another id, another row")
        #expect(u.line("name:tsserver#orphan somebody", in: row.id) == nil && u.line("gone", in: row.id, item: "proc:400:9") == nil, "nobody knows what it was; and gone is gone")
        // Another one of that name has the old id by now.
        let app = try #require(u.rows.first { $0.id == "app:code" }), other = try #require(app.lines.first { $0.entry != nil })
        #expect(u.line(other.id, in: app.id, item: item)?.entry == its.entry && u.line(other.id, in: app.id)?.entry == other.entry)
    }

    /// At 5,2 % it had a row, at 4,8 % it had none, and everything below jumped.
    @Test func whatHasARowKeepsItDownToALittleLess() throws {
        func shot(cpu: Double) -> MenuUsage {
            var s = snapshot()
            s.processes += [proc(711, "spinner", mb: 3, cpu: cpu), proc(710, "loginwindow", mb: 150)]
            return MenuUsage.make(s, overview: Overview.make(s, catalog: catalog), queue: queue([]), before: last, lang: .vi)
        }
        var last: MenuUsage?
        func has(_ u: MenuUsage) -> Bool { u.rows.contains { $0.name == "spinner" } }
        #expect(!has(shot(cpu: 38)), "4,75 % and new: one of the small ones")
        let big = shot(cpu: 42)
        last = big
        #expect(has(big) && has(shot(cpu: 38)) && !has(shot(cpu: 20)), "it stays until it is clearly small")
    }

    @Test func macOSAndWhatBelongsToNobodyStandBelowTheOthers() throws {
        let plain = usage().usage, system = try #require(plain.system)
        #expect(close(system.cpuPct, 20) && system.bytes == nil && system.lines.map(\.name) == ["mds_stores", "WindowServer", "Khác"] && close(system.lines.last?.cpuPct, 3))
        #expect(close(plain.unassigned?.cpuPct, 2) && plain.unassigned?.bytes == nil && plain.unassigned?.hint?.contains("kernel_task") == true)
        let told = usage(notices: [spotlight]).usage, rest = try #require(told.system), row = try #require(row(told, "notice:spotlight"))
        #expect(close(rest.cpuPct, 8) && rest.lines.map(\.name) == ["WindowServer", "Khác"] && close(row.cpuPct, 12) && row.flag == .cpuHigh && row.kind == .system && row.bytes == nil && row.summary == "đang index · tự xong")
        var s = snapshot()
        (s.cpu.systemPct, s.cpu.system) = (nil, nil)
        let o = Overview.make(s, catalog: catalog), unknown = MenuUsage.make(s, overview: o, queue: queue([]), lang: .vi)
        #expect(unknown.unassigned == nil && close(unknown.system?.cpuPct, 2) && unknown.system?.lines.isEmpty == true, "macOS's own part is not known: no line says 0")
    }

    @Test func whileTheMachineIsShortThePausedJobsProjectIsWhereTheMemoryIs() {
        #expect(row(usage([job(frozen: true)], freeGb: 2.0).usage, "project:web-app")?.flag == .ramHigh)
        #expect(row(usage([job(frozen: true)], pressure: .critical).usage, "project:web-app")?.flag == .ramHigh)
        #expect(row(usage([job(frozen: true)]).usage, "project:web-app")?.flag == nil && row(usage([job()], freeGb: 2.0).usage, "project:web-app")?.flag == nil)
    }

    // MARK: the three numbers

    @Test func theNumbersAtTheTopAreTheQueuesOwn() throws {
        let o = usage().overview, q = queue([job()], freeGb: 6.2)
        let front = try #require(q.sum.map { MenuRoom($0) })
        let m = MenuMeters.make(overview: o, queue: q, front: front, cores: 8, isCritical: false, lang: .vi)
        #expect(m.totalGb == 16 && m.availableGb == 6.2 && m.keptGb == 3.2 && m.claimedGb == 0.9 && m.roomGb == 2.1 && m.safeFloorGb == 2.4, "nobody at the machine: 20 % kept, the brake at 15 %")
        #expect(m.ram.level == .ok && m.ram.fill == 6.2 / 16 && m.ram.points[1] == MenuPoint("hog quyết theo số này:", "trừ 3,2 GB chừa cho máy, 0,9 GB job đang chạy đặt trước, còn nhận được 2,1 GB."))
        #expect(m.cpu.level == .ok && m.cpu.word == "vừa" && m.cpu.points.first?.lead == "CPU idle 58 %" && m.pressure == .normal)
        #expect(m.swapBytes == o.swapUsed && m.swap.word != nil)
        let low = MenuMeters.make(overview: o, queue: q, front: MenuRoom(availableGb: 2.0, keptGb: 3.2, claimedGb: 0, floorGb: 2.4), cores: 8, isCritical: true, lang: .vi)
        #expect(low.ram.level == .critical && low.roomGb == 0)
        #expect(MenuMeters.make(overview: o, queue: q, front: MenuRoom(availableGb: 4.0, keptGb: 3.2, claimedGb: 0, floorGb: 2.4), cores: 8, isCritical: false, lang: .vi).ram.level == .warn, "less than 1 GB above what is kept")
    }

    @Test func beforeTheFirstScanOnlyWhatTheQueueMeasuredIsShown() {
        let q = queue([], freeGb: 9), m = MenuMeters.make(overview: nil, queue: q, front: q.sum.map { MenuRoom($0) }, cores: 8, isCritical: false, lang: .vi)
        #expect(m.totalGb == 16 && m.availableGb == 9 && m.cpuBusyPct == 42.5 && m.pressure == .normal, "the queue's look knows these")
        #expect(m.swapBytes == nil && m.swap.fill == nil && m.swap.word == nil && m.memoryUsedBytes == nil, "and nobody knows these yet: not 0")
        #expect(m.ram.points.count == 3, "no Memory Used to compare with")
        let blind = QueueOverview.make(tickets: [], machine: MachineState(totalGb: 16, freePct: nil), policy: QueuePolicy(), at: now, lang: .vi)
        let none = MenuMeters.make(overview: nil, queue: blind, front: nil, cores: 8, isCritical: false, lang: .vi)
        #expect(none.availableGb == nil && none.roomGb == nil && none.ram.fill == nil && none.ram.points.isEmpty && none.cpuBusyPct == nil && none.cpu.word == nil)
    }

    @Test func swapIsRedOnlyWhileTheMachineIsShortNow() {
        var o = usage().overview
        o.swapUsed = 5 << 30
        let q = queue([])
        #expect(MenuMeters.make(overview: o, queue: q, front: nil, cores: 8, isCritical: false, lang: .vi).swap == .init(level: .mid, word: "cao", fill: 5.0 / 6, points: MenuText.swapPoints(bytes: 5 << 30, .vi)))
        #expect(MenuMeters.make(overview: o, queue: q, front: nil, cores: 8, isCritical: true, lang: .vi).swap.level == .critical)
        #expect(MenuText.swapPoints(bytes: 0, .vi) == [MenuPoint("Swap 0 GB", "· macOS chưa phải đẩy RAM xuống ổ đĩa.")])
    }

    /// A simulator had 236 processes, 2,4 GB and a fifth of the machine in "Khác", which stands last whatever is in it: nobody saw it on the first page.
    @Test func whatIsNotSmallDoesNotDrownAmongTheSmall() throws {
        var s = snapshot()
        s.processes += (0..<5).map { proc(700 + Int32($0), "SimDaemon", mb: 200, cpu: 1) } + [proc(710, "loginwindow", mb: 150), proc(711, "spinner", mb: 3, cpu: 60)]
        let o = Overview.make(s, catalog: catalog), u = MenuUsage.make(s, overview: o, queue: queue([]), lang: .vi)
        let big = try #require(u.rows.first { $0.name == "SimDaemon" }), busy = try #require(u.rows.first { $0.name == "spinner" }), small = try #require(u.rows.first { $0.kind == .other })
        #expect(big.kind == .app && big.bytes == 1_000_000_000 && big.summary == "5 process" && big.lines.count == 1)
        #expect(close(busy.cpuPct, 7.5))
        let left = small.lines.map(\.name), byRam = u.sorted(by: .ram).map(\.id), byCpu = u.sorted(by: .cpu).map(\.id)
        #expect(left.contains("loginwindow") && !left.contains("spinner") && !left.contains { $0.hasPrefix("SimDaemon") })
        #expect(byRam.last == small.id && byRam.prefix(5).contains(big.id) && byCpu.prefix(5).contains(busy.id))
        let shown: [Double] = u.rows.compactMap(\.cpuPct) + [u.system?.cpuPct, u.unassigned?.cpuPct].compactMap { $0 }
        let measured: [Double] = o.groups.compactMap(\.cpu) + [o.cpuUnassigned].compactMap { $0 }
        let sum = shown.reduce(0, +), all = measured.reduce(0, +)
        #expect(close(sum, all), "moved, and not counted twice: \(sum) \(all)")
    }

    @Test func anOpenedRowShowsWhatIsWorthReading() {
        let lines: [MenuUsage.Line] = (1...27).map { (i: Int) -> MenuUsage.Line in
            let pids: [Int32] = i == 27 ? [1, 2] : [Int32(i)], mb = Int64(400 - i * 10)
            return MenuUsage.Line(id: "\(i)", name: "p\(i)", bytes: mb << 20, cpuPct: 1, pids: pids)
        }
        var row = MenuUsage.Row(id: "r", kind: .project, name: "web-app", bytes: nil, cpuPct: nil, lines: lines)
        let brief = row.brief(6, by: .ram, .vi)
        let rest: Int64 = lines.dropFirst(6).compactMap(\.bytes).reduce(0, +)
        #expect(brief.count == 7 && brief.prefix(6).map(\.id) == lines.prefix(6).map(\.id))
        #expect(brief.last?.name == "22 process khác" && brief.last?.bytes == rest && brief.last?.entry == nil)
        #expect(close(brief.last?.cpuPct, 21))
        row.lines = Array(lines.prefix(7))
        #expect(row.brief(6, by: .ram, .en) == row.lines, "one more is no longer than the line that would stand for it")
        // The one that used most of the CPU stood 20th by memory, and was one of "191 process khác".
        row.lines = lines
        row.lines[19].cpuPct = 9.8
        let seen = row.brief(6, by: .ram, .vi), byCPU = row.brief(6, by: .cpu, .vi)
        #expect(seen.count == 8 && seen[6].id == "20" && seen.last?.name == "21 process khác", "what is not small is told by its name: \(seen.map(\.name))")
        #expect(byCPU.first?.id == "20" && byCPU.count == 7 && byCPU.last?.name == "22 process khác", "and stands first in the column the list is sorted by")
        for b in [seen, byCPU] { #expect(b.compactMap(\.bytes).reduce(0, +) == row.lines.compactMap(\.bytes).reduce(0, +) && close(b.compactMap(\.cpuPct).reduce(0, +), 35.8)) }
        #expect(MenuText.others(1, .en) == "1 other process" && MenuText.others(2, .en) == "2 other processes")
    }

    // MARK: the line at the top

    @Test func theLineAtTheTopFollowsFromTheRest() {
        // Each scene's line is worked out from its own queue, numbers and cleanups: the same way as on a real machine.
        for scene in MenuModel.Scene.allCases {
            for lang in Lang.allCases {
                let m = MenuModel.sample(scene, at: now, lang: lang)
                let made = MenuStatus.make(availableGb: m.meters.availableGb, floorGb: m.meters.safeFloorGb, pressure: m.meters.pressure, cpuBusyPct: m.meters.cpuBusyPct, usage: m.usage, queue: m.queue, cleanups: m.cleanups,
                                           notices: m.notices, lang: lang)
                #expect(made == m.status, "\(scene) \(lang)")
            }
        }
    }

    @Test func theLineAtTheTopInWhatTheScenesDoNotShow() {
        let idle = MenuModel.sample(.idle, at: now), busy = MenuModel.sample(.busy, at: now), fourth = MenuModel.sample(.yoursFourth, at: now)
        func status(_ m: MenuModel, available: Double? = 9, pressure: Pressure? = .normal, cpu: Double? = 9, usage: Bool = true, queue: MenuQueue? = nil, cleanups: [MenuCleanup] = []) -> MenuStatus {
            MenuStatus.make(availableGb: available, floorGb: 3.2, pressure: pressure, cpuBusyPct: cpu, usage: usage ? m.usage : nil, queue: queue ?? m.queue, cleanups: cleanups, notices: [], lang: .vi)
        }
        #expect(status(idle, usage: false) == MenuStatus(tone: .working, title: "Đang quét máy", detail: "Queue vẫn chạy bình thường."), "no scan yet is not a machine that is fine")
        #expect(status(idle, cpu: 45) == MenuStatus(tone: .ok, title: "Máy ổn", detail: "Không cần làm gì."))
        #expect(status(idle, cpu: 96).title == "Máy chạy hết công suất" && status(idle, cpu: 96).tone == .working)
        #expect(status(idle, available: 2.9) == MenuStatus(tone: .critical, title: "Máy thiếu RAM", detail: "RAM khả dụng 2,9 GB, dưới mức an toàn 3,2 GB."))
        #expect(status(idle, available: nil, pressure: .critical).detail == "macOS báo memory pressure cao.")
        #expect(status(idle, cleanups: [watchman]) == MenuStatus(tone: .ok, title: "Máy ổn", detail: "Nên tắt watchman, đang giữ 1,7 GB RAM.", brief: "Nên tắt watchman."), "what, and how much of what")
        #expect(status(busy, usage: false).detail == "Queue chờ RAM. Không cần làm gì.", "the queue needs no scan")
        #expect(status(busy, cleanups: [watchman]).detail == "Queue chờ RAM · nên tắt watchman, giữ 1,7 GB." && status(busy, cleanups: [watchman]).brief == "Queue chờ RAM · nên tắt watchman.")
        // More than one are counted, and what they hold is added up: one name would say that it is only that one.
        var second = watchman
        (second.id, second.name, second.bytes) = ("server", "TypeScript server · web-app", 300 << 20)
        #expect(status(idle, cleanups: [watchman, second]).detail == "Nên tắt 2 thứ, đang giữ 2 GB RAM.")
        // Called what its line calls it: the project is there, and would not fit here.
        second.title = "TypeScript server"
        #expect(status(idle, cleanups: [second]).detail == "Nên tắt TypeScript server, đang giữ 300 MB RAM.")
        second.bytes = 40 << 20
        #expect(status(idle, cleanups: [second]) == MenuStatus(tone: .ok, title: "Máy ổn", detail: "Không cần làm gì.") || status(idle, cleanups: [second]).detail == "Không cần làm gì.", "not worth a word")
        // One thing on that line, and first what a press can change.
        let spotlight = MenuModel.sample(.cleanup, at: now).notices
        func noticed(_ c: [MenuCleanup]) -> MenuStatus { MenuStatus.make(availableGb: 9, floorGb: 3.2, pressure: .normal, cpuBusyPct: 45, usage: idle.usage, queue: idle.queue, cleanups: c, notices: spotlight, lang: .vi) }
        #expect(noticed([]) == MenuStatus(tone: .ok, title: "Máy ổn", detail: "Spotlight đang ăn CPU.") && noticed([watchman]).detail == "Nên tắt watchman, đang giữ 1,7 GB RAM.")
        // What only a person can close is not for hog to stop.
        var session = watchman
        (session.id, session.manual, session.losesNothing) = ("claude", true, false)
        #expect(status(idle, cleanups: [session]).detail == "Không cần làm gì." && status(idle, cleanups: [session, watchman]).detail == "Nên tắt watchman, đang giữ 1,7 GB RAM.")
        // A session's job is first, and one press lets it in: that is what the line says, whoever's job it is.
        var helped = busy.queue
        helped.waiting[0].owner = .unattended
        helped.waiting[0].shortOf = .init(shortGb: 1.6, roomGb: 0, askedGb: 2, text: [], fix: .init(cleanupId: "watchman", text: [], isEnough: true))
        #expect(status(busy, queue: helped, cleanups: [watchman]) == MenuStatus(tone: .act, title: "Queue chờ RAM", detail: "Thiếu 1,6 GB RAM · tắt watchman là đủ."))
        // The memory is back, and hog waits a moment to see whether it stays.
        let tight = MenuModel.sample(.tight, at: now)
        #expect(status(tight, available: 9.5) == MenuStatus(tone: .working, title: "hog đang cho 1 job nghỉ", detail: "Đủ RAM là tự chạy tiếp.") && status(tight, available: 2.9).tone == .critical)
        #expect(status(tight, available: 9.5, cleanups: [watchman]).detail == "Đủ RAM là tự chạy tiếp · nên tắt watchman, giữ 1,7 GB.", "and what would help it")
        var later = fourth.queue
        later.waiting.removeFirst()
        (later.waiting[0].slot, later.waiting[0].shortOf) = (.button(QueueButton(ask: .first, losesWork: false)), nil)
        later.yours = .init(running: 1, waiting: 3)
        #expect(status(fourth, cpu: 74, queue: later).detail == "3 job của bạn đang chờ · 1 đang chạy.", "none of them is first and short: how many wait")
        later.waiting.removeAll { $0.owner == .you }
        later.yours = .init(running: 1, waiting: 0)
        #expect(status(fourth, cpu: 74, queue: later) == MenuStatus(tone: .working, title: "Máy đang chạy job", detail: "Job của bạn đang chạy."))
        later.yours = nil
        #expect(status(fourth, cpu: 74, queue: later).detail == "Queue chờ RAM. Không cần làm gì." || status(fourth, cpu: 74, queue: later).detail == "Không cần làm gì.")
    }

    /// "Jobs are running" only when one does; a full disk is what a person has to do something about; and what waits until nobody is there is nothing to speak of.
    @Test func theLineAtTheTopDoesNotSpeakOfWhatIsNotThere() {
        let idle = MenuModel.sample(.idle, at: now), busy = MenuModel.sample(.busy, at: now)
        func status(_ queue: MenuQueue, cpu: Double = 45, usage: Bool = true) -> MenuStatus {
            MenuStatus.make(availableGb: 9, floorGb: 3.2, pressure: .normal, cpuBusyPct: cpu, usage: usage ? idle.usage : nil, queue: queue, cleanups: [], notices: [], lang: .vi)
        }
        var q = busy.queue
        (q.running, q.yours) = ([], nil)
        #expect(status(q) == MenuStatus(tone: .working, title: "Máy ổn", detail: "Queue chờ RAM. Không cần làm gì."), "they wait, and none runs")
        q.waiting[0].wait = .disk(free: 5, needed: 8)
        #expect(status(q) == MenuStatus(tone: .act, title: "Ổ đĩa sắp đầy", detail: "Queue chờ tới khi có thêm chỗ trống."))
        q.running = busy.queue.running
        #expect(status(q).tone == .act && status(q).title == "Ổ đĩa sắp đầy", "whatever else goes on: this is for a person to do")
        q.running = []
        q.waiting = q.waiting.prefix(1).map { var job = $0; (job.untilAway, job.wait) = (true, nil); return job }
        #expect(status(q) == MenuStatus(tone: .ok, title: "Máy ổn", detail: "Không cần làm gì.") && status(q, cpu: 9).title == "Máy rảnh" && status(q, usage: false).title == "Đang quét máy")
    }
}

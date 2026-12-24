import Foundation
import Testing
@testable import HogCore

/// What the menu bar app shows about the queue: pure, with made-up tickets and numbers.
@Suite struct QueueOverviewTests {
    let now = Date(timeIntervalSince1970: 1_800_000_000)

    func ticket(_ id: Int32, _ state: Ticket.State = .running, ram: Double = 2, used: Double? = nil, rank: Int = 1, frozen: Bool? = nil, name: String = "swift test", why: String? = nil) -> Ticket {
        Ticket(id: id, state: state, rank: rank, at: now.timeIntervalSince1970 * 1000 - Double(100 - id) * 1000, ram: ram, name: name, place: "web-app",
               since: state == .running ? now.timeIntervalSince1970 * 1000 - 60_000 : nil, used: used, why: why, frozen: frozen)
    }
    func machine(free: Double? = 80, pressure: Int? = 1, cpuIdle: Double? = 90, disk: Double? = 100) -> MachineState {
        MachineState(totalGb: 16, freePct: free, pressure: pressure, cpuIdlePct: cpuIdle, diskFreeGb: disk)
    }
    func make(_ tickets: [Ticket], _ m: MachineState? = nil, off: Date? = nil, _ lang: Lang = .vi) -> QueueOverview {
        QueueOverview.make(tickets: tickets, machine: m ?? machine(), policy: QueuePolicy(), at: now, offUntil: off, lang: lang)
    }

    @Test func sortsIntoRunningPausedAndWaitingInTheOrderTheyGetIn() {
        let o = make([ticket(1, used: 1.4), ticket(2, frozen: true), ticket(5, .waiting, why: "đứng sau 1 việc"), ticket(4, .waiting), ticket(9, .waiting, rank: 0)])
        #expect(o.running.map(\.id) == [1] && o.paused.map(\.id) == [2] && o.waiting.map(\.id) == [9, 4, 5] && o.total == 5)
        #expect(o.waiting.map(\.state) == [.waiting(position: 1), .waiting(position: 2), .waiting(position: 3)])
        #expect(o.running[0].usedGb == 1.4 && o.running[0].since == now.addingTimeInterval(-60) && o.running[0].why == nil)
        #expect(o.waiting[2].why == "đứng sau 1 việc" && o.waiting[2].since == now.addingTimeInterval(-95))
        #expect(make([]).isEmpty)
    }

    @Test func roomIsWhatTheQueueItselfWouldGive() throws {
        #expect(try #require(make([]).roomGb).rounded() == 10, "80 % free of 16 GB, 20 % kept back")
        let busy = try #require(make([ticket(1, ram: 8, used: 8)]).roomGb)
        #expect(abs(busy - 1.6) < 0.01, "what running commands may hold together is the tighter limit: \(busy)")
        #expect(make([], machine(free: 5)).roomGb == 0)
        #expect(make([], machine(free: nil)).roomGb == nil)
    }

    @Test func fullMeansNotEvenASmallCommandGetsInAndSaysWhy() {
        #expect(make([]).accepting && make([ticket(1, ram: 3, used: 3)]).accepting)
        #expect(make([ticket(1, ram: 9, used: 3)]).full == .held, "reserved up to the budget")
        #expect(make([], machine(free: 22)).full == .memory && make([], machine(pressure: 2)).full == .memory && make([], machine(disk: 3)).full == .disk)
        #expect(make([ticket(1, used: 2)], machine(cpuIdle: 5)).full == .cpu && make([], machine(cpuIdle: 5)).accepting, "with nothing running, the CPU is somebody else's")
        #expect(make([ticket(1, used: 2, frozen: true)]).full == .memory, "a paused one goes first")
        #expect(make([ticket(1, .waiting), ticket(2, .waiting)]).accepting, "a line is not a full machine")
        #expect(make([], machine(free: nil)).accepting, "unknown is not full")
        #expect(make([], machine(free: 5), off: now.addingTimeInterval(600)).accepting, "switched off: everything runs")
        var solo = ticket(1, used: 2)
        solo.alone = true
        #expect(make([solo]).alone && make([solo]).accepting && !make([]).alone, "waiting for one command is not a full machine either")
    }

    @Test func oneLineSaysWhereThingsStand() {
        #expect(make([]).headline(.vi) == "Còn chỗ cho 9,6 GB nữa")
        #expect(make([], machine(free: 5)).headline(.vi) == "Chưa đủ RAM cho lệnh nặng mới")
        #expect(make([], machine(free: nil)).headline(.en).contains("not measured"))
        let off = make([], off: now.addingTimeInterval(41 * 60 + 5))
        #expect(off.offLeft(at: now, .vi) == "còn 42 phút" && off.headline(.vi) == "Đang tạm ngưng điều phối" && make([]).offLeft(at: now, .vi) == nil)
        // It stands beside the title of a narrow module: short in both languages, and different for each reason.
        for lang in [Lang.vi, .en] {
            let lines = [QueueOverview.Full.memory, .cpu, .disk, .held].map { why in
                var o = QueueOverview()
                o.full = why
                return o.headline(lang)
            }
            #expect(Set(lines).count == 4 && lines.allSatisfy { $0.count <= 30 }, "\(lines)")
        }
    }

    @Test func saysWhenAnotherToolCoordinates() {
        var mine = ticket(1)
        #expect(make([mine]).byBackup && !make([]).byBackup)
        mine.by = "hog"
        #expect(!make([mine, ticket(2)]).byBackup)
    }

    @Test func loadIsTheWorseOfCpuAndMemory() {
        #expect(MachineLoad.level(cpuBusyPct: 30, freePct: 80, brakePct: 15) == 0.3)
        #expect(MachineLoad.level(cpuBusyPct: 10, freePct: 15, brakePct: 15) == 1)
        #expect(MachineLoad.level(cpuBusyPct: 10, freePct: 2, brakePct: 15) == 1 && MachineLoad.level(cpuBusyPct: 0, freePct: 95, brakePct: 15) == 0)
        #expect(MachineLoad.level(cpuBusyPct: nil, freePct: 37.5, brakePct: 15) == 0.5)
        #expect(MachineLoad.level(cpuBusyPct: nil, freePct: nil, brakePct: 15) == nil && MachineLoad.level(cpuBusyPct: .nan, freePct: nil, brakePct: 15) == nil)
    }

    @Test func readingsAreFollowedWithoutJumps() {
        var s = SmoothedLoad(settleS: 3)
        #expect(s.add(0.2, at: now) == 0.2, "starts where the machine is")
        let a = s.add(1, at: now.addingTimeInterval(1)), b = s.add(1, at: now.addingTimeInterval(2))
        #expect(a > 0.4 && a < 0.5 && b > a && b < 0.7)
        for i in 3..<30 { s.add(1, at: now.addingTimeInterval(Double(i))) }
        #expect(s.value > 0.99)
        #expect(s.add(.nan, at: now.addingTimeInterval(31)) == s.value)
        #expect(s.add(0.1, at: now.addingTimeInterval(3600)) == 0.1, "after sleep there is nothing to be smooth with")
    }

    @Test func aColourDoesNotFlicker() {
        var f = SteadyFlag(holdS: 3)
        #expect(!f.add(true, at: now) && !f.add(true, at: now.addingTimeInterval(2)))
        #expect(!f.add(false, at: now.addingTimeInterval(2.5)) && !f.add(true, at: now.addingTimeInterval(4)), "it has to last")
        #expect(f.add(true, at: now.addingTimeInterval(7)) && f.add(false, at: now.addingTimeInterval(8)) && !f.add(false, at: now.addingTimeInterval(11)))
    }

    @Test(arguments: [
        ("nice -n 15 node node_modules/jest/bin/jest.js --shard=1/3 --maxWorkers=1", "jest --shard=1/3 --maxWorkers=1", "Chạy test"),
        ("perl ./tools/limit.pl 230 node_modules/.bin/jest --config ./a/jest.config.js", "jest --config jest.config.js", "Chạy test"),
        ("nice -n 15 corepack yarn lint", "yarn lint", "Soát mã"), ("npx tsc --noEmit", "tsc --noEmit", "Kiểm kiểu dữ liệu"),
        ("swift test --filter Queue", "swift test --filter Queue", "Chạy test"), ("CI=1 bash ./scripts/build.sh", "build.sh", "Dựng bản"),
        ("xcrun xcodebuild -scheme App build", "xcodebuild -scheme App build", "Dựng app"),
    ])
    func commandsReadLikeWords(_ raw: String, _ name: String, _ kind: String) {
        let r = CommandWords.read(raw, .vi)
        #expect(r.name == name && r.kind == kind, "\(r)")
    }

    @Test func aNameSomebodyTypedStays() {
        #expect(CommandWords.read("web-app: kiểm bản mới", .vi).name == "web-app: kiểm bản mới")
        for odd in ["", "bash", "nice -n", "perl x", "A=1"] { #expect(CommandWords.read(odd, .en).name == odd) }
    }
}

/// What the queue did on its own, told once and in one message.
@Suite struct QueueNewsTests {
    func log(_ lines: [String]) -> Data { Data(lines.joined(separator: "\n").utf8) }
    func line(_ at: String, _ event: String, name: String = "swift test", code: Int? = nil, note: String? = nil) -> String {
        #"{"at":"2026-12-24T\#(at)Z","event":"\#(event)","id":7,"name":"\#(name)","place":"web-app","ram":2"# + (code.map { ",\"code\":\($0)" } ?? "") + (note.map { ",\"note\":\"\($0)\"" } ?? "") + "}"
    }
    let start = ISO8601DateFormatter().date(from: "2026-12-24T10:00:00Z")!

    @Test func onlyWhatHogDidByItselfIsNews() {
        let items = QueueNews.read(log([
            line("09:59:59", "pause", note: "12 %"), line("10:00:01", "start"), line("10:00:02", "pause", note: "12 %"), "not json", "",
            line("10:00:03", "resume"), line("10:00:04", "end", code: 0), line("10:00:05", "end", code: 1), line("10:00:06", "end", code: 130, note: "cancelled"),
            line("10:00:07", "end", code: 137, note: "too much"), line("10:00:08", "blocked", note: "pkill node"), line("10:00:09", "something-new"),
        ]), since: start)
        #expect(items.map(\.kind) == [.paused, .stopped, .blocked])
        #expect(items[0].note == "12 %" && items[1].note == "too much")
        #expect(QueueNews.read(Data(), since: start).isEmpty)
    }

    @Test func oneIsToldInFullManyAreCounted() throws {
        let one = try #require(QueueNews.message(QueueNews.read(log([line("10:00:02", "pause", note: "12 %")]), since: start), .vi))
        #expect(one.title == "hog tạm dừng một lệnh" && one.body == "swift test\nMáy chỉ còn trống 12 % RAM. Đủ chỗ thì lệnh tự chạy tiếp, không mất gì.")
        let many = try #require(QueueNews.message(QueueNews.read(log((1...6).map { line("10:00:0\($0)", $0 < 5 ? "pause" : "end", name: "job \($0)", code: 137, note: "x") }), since: start), .en))
        #expect(many.title == "hog stepped in 6 times" && many.body == "paused 4 · stopped 2\njob 1, job 2, job 3 and 3 more")
        #expect(QueueNews.message([], .vi) == nil)
    }
}

/// The whole look, with a queue folder and a log of its own and made-up machine numbers.
@Suite struct QueueWatchTests {
    @Test func looksAtTicketsNumbersAndTheLog() async throws {
        let dir = NSTemporaryDirectory() + "hog-watch-test-\(UUID().uuidString)"
        defer { try? FileManager.default.removeItem(atPath: dir) }
        let store = TicketStore(directory: dir + "/queue"), log = QueueLog(file: dir + "/log.jsonl"), start = Date(timeIntervalSince1970: 1_800_000_000)
        #expect(store.prepare())
        var t = Ticket(id: getpid(), state: .running, at: 1, ram: 2, name: "swift test", since: 2, used: 1)
        store.save(t)
        let watch = QueueWatch(environment: ["HOG_QUEUE_DIR": store.directory, "HOG_QUEUE_LOG": log.file, "HOG_QUEUE_POLICY": "{}", "HOG_QUEUE_TEST": #"{"freePct":37.5,"cpuIdle":90}"#], from: start)
        func entry(_ event: String, _ s: Double, _ note: String? = nil, code: Int32? = nil) -> QueueLog.Entry {
            var e = QueueLog.Entry(event: event, ticket: t, code: code, note: note)
            e.at = start.addingTimeInterval(s)
            return e
        }
        log.append(entry("pause", -30, "old"))
        let a = await watch.look(at: start, lang: .en)
        #expect(a.queue.running.map(\.id) == [getpid()] && a.queue.running[0].kind == "Running tests" && a.news.isEmpty, "what happened before is not news")
        #expect(a.load == 0.5 && a.pressure == .normal)
        log.append(entry("pause", 5, "12 %"))
        #expect(await watch.look(at: start.addingTimeInterval(6), lang: .en).news.map(\.note) == ["12 %"])
        #expect(await watch.look(at: start.addingTimeInterval(7), lang: .en).news.isEmpty, "told once")
        log.append(entry("end", 5, "too much", code: 137))
        #expect(await watch.look(at: start.addingTimeInterval(8), lang: .en).news.map(\.kind) == [.stopped], "written later in the same second")
        t.frozen = true
        store.save(t)
        #expect(await watch.look(at: start.addingTimeInterval(9), lang: .en).queue.paused.count == 1)
    }
}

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
        #expect(make([], machine(free: 22)).full == .memory && make([], machine(pressure: 4)).full == .memory && make([], machine(pressure: 2)).accepting && make([], machine(disk: 3)).full == .disk)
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
        #expect(make([], machine(free: 5)).headline(.vi) == "Chưa đủ RAM cho job nặng mới")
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
            #expect(lines.allSatisfy { $0.contains("job") && !$0.contains("lệnh") }, "called what the menu calls them: \(lines)")
        }
    }

    @Test func saysWhenAnotherToolCoordinates() {
        var mine = ticket(1)
        #expect(make([mine]).byBackup && !make([]).byBackup)
        mine.by = "hog"
        #expect(!make([mine, ticket(2)]).byBackup)
    }

    /// While hog stops a command everything of it stands still for a moment. That is no pause: nothing waits for memory, the machine is not full, and there is nothing left to press.
    @Test func oneOnItsWayOutIsNotPaused() {
        var out = ticket(1, used: 1.4, frozen: true)
        out.leaving = now.timeIntervalSince1970 * 1000 - 2000
        let o = make([out, ticket(2, used: 1)])
        #expect(o.running.map(\.id) == [1, 2] && o.running.map(\.isLeaving) == [true, false] && o.paused.isEmpty && o.accepting)
        #expect(QueueButton.all(for: o.running[0]).isEmpty && QueueButton.all(for: o.running[1]).map(\.ask) == [.cancel])
        #expect(make([out], machine(free: 5)).full == .memory, "what it holds is still held")
        out.leaving = nil
        #expect(make([out]).paused.map(\.id) == [1] && make([out]).full == .memory)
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

    @Test func tellsADescriptionFromACommand() {
        for said in ["Run the unit tests", "Build app with --release", "kiểm bản mới", "web-app: check it", "run the tests"] { #expect(CommandWords.isDescription(said), "\(said)") }
        for typed in ["swift test", "yarn lint", "make all", "npx tsc --noEmit", "CI=1 bash ./build.sh", "./build.sh now", "Xcode", "node", "", "cat a | grep the"] {
            #expect(!CommandWords.isDescription(typed), "\(typed)")
        }
        #expect(make([ticket(1, name: "Run the unit tests")]).running[0].isDescribed && !make([ticket(1)]).running[0].isDescribed)
        #expect(make([ticket(1, name: "Run the unit tests")]).running[0].kind == "Chạy test")
        var kept = ticket(1, name: "Some Helper Program")
        kept.by = TicketStore.heir
        #expect(!make([kept]).running[0].isDescribed, "the keeper only knows what the program is called")
    }

    @Test func switchingOffSaysWhatItSetsLoose() throws {
        #expect(make([]).offWarning(.vi) == nil && make([ticket(1, used: 1)]).offWarning(.vi) == nil, "nothing changes for what runs")
        #expect(make([ticket(1, .waiting), ticket(2, .waiting)]).offWarning(.vi) == "2 job đang chờ sẽ lần lượt chạy ngay, hog chỉ còn can thiệp khi máy sắp cạn hẳn RAM.")
        #expect(try #require(make([ticket(1, .waiting), ticket(2, frozen: true)]).offWarning(.vi)).hasPrefix("1 job đang chờ và 1 job đang nghỉ sẽ"))
        #expect(try #require(make([ticket(2, frozen: true)]).offWarning(.en)).hasPrefix("1 paused job will"))
    }

    @Test func aNameSomebodyTypedStays() {
        #expect(CommandWords.read("web-app: kiểm bản mới", .vi).name == "web-app: kiểm bản mới")
        for odd in ["", "bash", "nice -n", "perl x", "A=1"] { #expect(CommandWords.read(odd, .en).name == odd) }
    }
}

/// What a person can press, where it stands, and when it rests.
@Suite struct QueueButtonTests {
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    func command(_ state: QueueOverview.Command.State, id: Int32 = 1, rescued: Bool = false) -> QueueOverview.Command {
        .init(id: id, name: "swift test", place: "web-app", state: state, askedGb: 2, rescued: rescued, since: now)
    }
    func asks(_ c: QueueOverview.Command, _ side: QueueButton.Side, keeperDown: Bool = false) -> [QueueControl.Ask] {
        QueueButton.all(for: c, keeperDown: keeperDown).filter { $0.side == side }.map(\.ask)
    }

    @Test func whatEndsACommandIsNeverWhereWhatHelpsItWas() {
        #expect(asks(command(.running), .leading) == [.cancel] && asks(command(.running), .trailing) == [])
        #expect(asks(command(.paused), .leading) == [.cancel] && asks(command(.paused), .trailing) == [.resume])
        #expect(asks(command(.waiting(position: 1)), .leading) == [.cancel] && asks(command(.waiting(position: 1)), .trailing) == [.first], "nobody is in front of it, but there may be room that it does not get by itself")
        var wanted = command(.waiting(position: 1))
        wanted.isWanted = true
        #expect(asks(wanted, .leading) == [.cancel] && asks(wanted, .trailing) == [], "said already")
        #expect(asks(command(.waiting(position: 2)), .leading) == [.cancel] && asks(command(.waiting(position: 2)), .trailing) == [.first])
    }

    @Test func asksOnceMoreOnlyWhenWorkIsLost() {
        let losing = { (s: QueueOverview.Command.State) in QueueButton.all(for: self.command(s)).filter(\.losesWork).map(\.ask) }
        #expect(losing(.running) == [.cancel] && losing(.paused) == [.cancel] && losing(.waiting(position: 2)) == [])
    }

    @Test func withoutTheKeeperOnlyWhatStillWorksIsOffered() {
        #expect(QueueButton.all(for: command(.running, rescued: true), keeperDown: true).isEmpty)
        #expect(QueueButton.all(for: command(.paused, rescued: true), keeperDown: true).map(\.ask) == [.resume], "waking it needs nobody")
        #expect(QueueButton.all(for: command(.running, rescued: true)).count == 1 && QueueButton.all(for: command(.running), keeperDown: true).count == 1)
    }

    @Test func buttonsRestForASecondAfterAChange() {
        var l = QueueLocks()
        func at(_ s: Double) -> Date { now.addingTimeInterval(s) }
        l.add([command(.paused), command(.waiting(position: 2), id: 2)], at: now)
        #expect(l.locked(at: now).isEmpty, "a new line has not changed")
        l.add([command(.running), command(.waiting(position: 2), id: 2)], at: at(5))
        #expect(l.locked(at: at(5)) == [1] && l.locked(at: at(5.9)) == [1] && l.locked(at: at(6)).isEmpty)
        l.add([command(.running), command(.waiting(position: 1), id: 2)], at: at(5.5))
        #expect(l.locked(at: at(5.6)) == [1, 2], "moving up in the line changes what is offered too")
        l.add([command(.running)], at: at(5.7))
        #expect(l.locked(at: at(5.7)) == [1], "gone")
        l.add([command(.running)], at: at(-60))
        #expect(l.locked(at: at(-60)).isEmpty, "a clock set back does not lock for a minute")
    }
}

/// What the queue did on its own, told once and in one message.
@Suite struct QueueNewsTests {
    func log(_ lines: [String]) -> Data { Data(lines.joined(separator: "\n").utf8) }
    func line(_ at: String, _ event: String, id: Int = 7, name: String = "swift test", code: Int? = nil, note: String? = nil, why: String? = nil, kind: String? = nil) -> String {
        #"{"at":"2026-12-24T\#(at)Z","event":"\#(event)","id":\#(id),"name":"\#(name)","place":"web-app","ram":2"# + (code.map { ",\"code\":\($0)" } ?? "")
            + [("note", note), ("why", why), ("kind", kind)].compactMap { k, v in v.map { ",\"\(k)\":\"\($0)\"" } }.joined() + "}"
    }
    let start = ISO8601DateFormatter().date(from: "2026-12-24T10:00:00Z")!
    func read(_ lines: [String]) -> [QueueNews.Item] { QueueNews.read(log(lines), since: start) }

    @Test func onlyWhatHogDidByItselfIsNews() {
        let items = read([
            line("09:59:59", "pause", note: "12 %"), line("10:00:01", "start"), line("10:00:02", "pause", note: "12 %", why: "memory"), "not json", "",
            line("10:00:02", "pause", id: 8, note: "50 %", why: "burst"),
            line("10:00:03", "resume"), line("10:00:04", "end", code: 0), line("10:00:05", "end", code: 1), line("10:00:06", "end", code: 130, note: "x", why: "cancelled"),
            line("10:00:06", "end", code: 143, note: "x", why: "signal"), line("10:00:06", "end", code: 137),
            line("10:00:07", "end", code: 137, note: "too much"), line("10:00:08", "blocked", note: "pkill node"), line("10:00:09", "something-new"),
            line("10:00:10", "end", code: 137, note: "x", why: "share"), line("10:00:11", "end", code: 137, note: "x", why: "a later reason"),
        ])
        #expect(items.map(\.kind) == [.paused, .stopped, .blocked, .stopped, .stopped])
        #expect(items.map(\.cause) == [nil, nil, nil, .share, nil])
        #expect(QueueNews.read(Data(), since: start).isEmpty)
    }

    @Test func aPersonReadsASentenceAndNotTheLog() throws {
        let one = try #require(QueueNews.message(read([line("10:00:02", "pause", note: "12 %")]), .vi))
        #expect(one.title == "Chạy test · web-app" && one.body == "Máy thiếu RAM nên hog cho job này nghỉ. Đủ chỗ thì nó tự chạy tiếp, không mất gì.")
        var bodies: Set<String> = []
        for why in ["memory", "share", "size", "burst", "paused", nil] {
            let m = try #require(QueueNews.message(read([line("10:00:02", "end", code: 137, note: "use `--ram`", why: why)]), .vi))
            #expect(m.title == "Chạy test · web-app" && !m.body.contains("--ram") && m.body.hasSuffix("Claude đã được báo."))
            bodies.insert(m.body)
        }
        #expect(bodies.count == 6 && bodies.contains("Máy hết RAM nên hog dừng hẳn job này. Claude đã được báo."))
        // Claude's own words say little to a person when hog knows the tool.
        #expect(try #require(QueueNews.message(read([line("10:00:02", "pause", name: "Verify the changes", kind: "swift+eslint")]), .vi)).title == "Soát mã · web-app")
        #expect(try #require(QueueNews.message(read([line("10:00:02", "pause", name: "Verify the changes")]), .vi)).title == "Verify the changes · web-app")
        let blocked = try #require(QueueNews.message(read([line("10:00:02", "blocked", name: "pkill -f node", note: "pkill")]), .vi))
        #expect(blocked.title == "Chặn lệnh dừng chương trình · web-app" && !blocked.body.contains("pkill"))
    }

    /// Something runs now that whoever sits there feels, because they asked for it: so the session says. They hear of it at once. That nothing is built this time is only written down.
    @Test func whatIsSaidInThePersonsNameIsTold() throws {
        let asked = read([line("10:00:02", "start", name: "xcodebuild -scheme A build", note: "asked: build it now, please", why: "leave", kind: "xcode:all")]), m = try #require(QueueNews.message(asked, .en))
        #expect(asked.map(\.kind) == [.asked] && m.body.contains("“build it now, please”") && m.title.hasSuffix(" · web-app"), "\(m)")
        #expect(read([line("10:00:02", "leave", name: "simctl boot", note: "asked: show it to me", why: "leave")]).map(\.said) == ["show it to me"], "a simulator has no ticket")
        #expect(read([line("10:00:02", "start", note: "asked: build it now, please"), line("10:00:03", "start", note: "no build: only lists the films", why: "leave")]).isEmpty, "nobody was there, or nothing is built")
        // As another runner writes it that shares the queue, for the time when hog itself is broken and only the menu is left.
        let other = #"{"at":"2026-12-24T10:00:04Z","event":"leave","id":7,"name":"make app","note":"asked: build it now","place":"hub","ram":0,"why":"leave"}"#
        #expect(read([other]).map(\.said) == ["build it now"])
    }

    @Test func manyAreCounted() throws {
        let many = try #require(QueueNews.message(read((1...6).map { line("10:00:0\($0)", $0 < 5 ? "pause" : "end", id: $0 + 1, name: "Job \($0)", code: 137, note: "x") }), .en))
        #expect(many.title == "hog stepped in on 6 commands" && many.body == "Paused 4 · stopped 2\nJob 1 · web-app, Job 2 · web-app, Job 3 · web-app and 3 more")
        #expect(QueueNews.message([], .vi) == nil)
    }

    @Test func aCommandPausedAgainAndAgainIsToldOnceInTenMinutes() throws {
        var d = QueueDigest()
        func at(_ s: Double) -> Date { start.addingTimeInterval(s) }
        func pause(_ s: Double, id: Int32 = 7) -> QueueNews.Item { .init(kind: .paused, at: at(s), id: id, name: "swift test", place: "web-app") }
        d.add([pause(1)], at: at(1))
        let first = try #require(d.due(.vi, at: at(1)))
        #expect(d.due(.vi, at: at(2)) == first, "nothing is lost while macOS has not allowed it yet")
        d.posted(at: at(2))
        for s in [5.0, 14, 31, 400] { d.add([pause(s)], at: at(s)); #expect(d.due(.vi, at: at(s)) == nil) }
        d.add([pause(402, id: 8)], at: at(402))
        #expect(try #require(d.due(.vi, at: at(402))).id != first.id, "another command is news")
        d.posted(at: at(402))
        d.add([pause(602)], at: at(602))
        #expect(d.due(.vi, at: at(602))?.id == first.id, "the new one takes the place of the old one")
    }

    @Test func triesOfTheSameBlockedCommandAreOne() {
        var d = QueueDigest()
        let tries = (1...4).map { QueueNews.Item(kind: .blocked, at: start, id: Int32(100 + $0), name: "pkill -f node", place: "web-app") }
        d.add(Array(tries.prefix(2)), at: start)
        d.add(Array(tries.suffix(2)), at: start.addingTimeInterval(20))
        #expect(d.pending.count == 1)
        d.add([.init(kind: .blocked, at: start, id: 9, name: "pkill -f python", place: "web-app")], at: start.addingTimeInterval(21))
        #expect(d.pending.count == 2)
    }

    @Test func onlyTheEndOfACommandIsToldAndOldNewsIsDropped() {
        var d = QueueDigest()
        d.add([.init(kind: .paused, at: start, id: 7, name: "swift test", place: ""), .init(kind: .stopped, at: start, id: 7, name: "swift test", place: "", cause: .memory)], at: start)
        #expect(d.pending.map(\.kind) == [.stopped] && d.due(.vi, at: start)?.title == "Chạy test")
        d.posted(at: start)
        d.add([.init(kind: .stopped, at: start, id: 8, name: "a", place: "")], at: start.addingTimeInterval(5))
        #expect(d.due(.vi, at: start.addingTimeInterval(9)) == nil && d.due(.vi, at: start.addingTimeInterval(10)) != nil, "ten quiet seconds")
        d.add([.init(kind: .paused, at: start.addingTimeInterval(20), id: 9, name: "b", place: "")], at: start.addingTimeInterval(20))
        d.add([], at: start.addingTimeInterval(700))
        #expect(d.pending.map(\.id) == [8], "it is not paused any more")
        d.add([], at: start.addingTimeInterval(4000))
        #expect(d.pending.isEmpty)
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
        #expect(await watch.look(at: start.addingTimeInterval(6), lang: .en).news.map(\.kind) == [.paused])
        #expect(await watch.look(at: start.addingTimeInterval(7), lang: .en).news.isEmpty, "told once")
        log.append(entry("end", 5, "too much", code: 137))
        #expect(await watch.look(at: start.addingTimeInterval(8), lang: .en).news.map(\.kind) == [.stopped], "written later in the same second")
        t.frozen = true
        store.save(t)
        #expect(await watch.look(at: start.addingTimeInterval(9), lang: .en).queue.paused.count == 1)
    }
}

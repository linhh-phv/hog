import Darwin
import Foundation
import Testing
@testable import HogCore

/// Run queue: tickets on disk, shared with other tools. Every test has its own folder.
@Suite struct QueueStoreTests {
    func withStore(_ body: (TicketStore) throws -> Void) throws {
        let dir = NSTemporaryDirectory() + "hog-queue-test-\(UUID().uuidString)"
        defer { try? FileManager.default.removeItem(atPath: dir) }
        let store = TicketStore(directory: dir)
        #expect(store.prepare())
        try body(store)
    }

    /// A PID that existed a moment ago and is gone.
    func deadPid() throws -> Int32 {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/true")
        try p.run()
        p.waitUntilExit()
        return p.processIdentifier
    }

    /// Exactly what the JavaScript side writes: integer milliseconds, no `frozen`, no `by`, and a field hog does not know.
    @Test func readsATicketWrittenByTheOtherTool() throws {
        try withStore { store in
            let me = getpid(), now = Int(TicketStore.nowMs())
            let json = #"{"id":\#(me),"state":"running","rank":1,"at":\#(now - 9000),"ram":3.5,"alone":false,"name":"yarn jest src/ui","where":"web-app/login","beat":\#(now),"since":\#(now - 8000),"used":1.25,"peak":1.5,"later":true}"#
            try Data(json.utf8).write(to: URL(fileURLWithPath: store.file(me)))
            let t = try #require(store.all().first)
            #expect(t.id == me && t.state == .running && t.ram == 3.5 && t.place == "web-app/login" && t.used == 1.25 && !t.isFrozen)
            #expect(Admission.roomGb([t], totalGb: 16, freePct: 40, limits: QueuePolicy().idle) < 1, "its unused share is counted")
        }
    }

    @Test func writesTheFieldsTheOtherToolReads() throws {
        try withStore { store in
            var t = Ticket(id: getpid(), rank: 2, at: 1_793_000_000_000, ram: 2, name: "swift test", place: "tool", by: "hog")
            t.state = .running
            t.since = 1_793_000_001_000
            t.frozen = true
            #expect(store.save(t))
            let o = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: store.file(t.id)))) as? [String: Any])
            for key in ["id", "state", "rank", "at", "ram", "alone", "name", "where", "beat", "since"] { #expect(o[key] != nil, "\(key)") }
            #expect(o["state"] as? String == "running", "a paused command still counts as running for a reader that does not know `frozen`")
            #expect(o["why"] == nil && o["used"] == nil, "unset fields are left out")
            #expect(store.all().first?.isFrozen == true)
        }
    }

    @Test func aDeadOwnerNeverBlocksAnyone() throws {
        try withStore { store in
            let dead = try deadPid()
            #expect(store.save(Ticket(id: dead, state: .running, at: 1, ram: 12, name: "gone")))
            #expect(store.all().isEmpty)
            #expect(access(store.file(dead), F_OK) != 0, "and its file is removed")
        }
    }

    @Test func aRecycledPidIsNotTheOwner() throws {
        try withStore { store in
            // This test process is alive but is not a queue command, and the ticket has not been touched for an hour.
            let old = Int(TicketStore.nowMs()) - 3_600_000
            try Data(#"{"id":\#(getpid()),"state":"running","rank":1,"at":\#(old),"ram":9,"alone":false,"name":"x","where":"","beat":\#(old)}"#.utf8).write(to: URL(fileURLWithPath: store.file(getpid())))
            #expect(store.all().isEmpty)
        }
    }

    @Test func damagedFilesAreSkipped() throws {
        try withStore { store in
            try Data("{half".utf8).write(to: URL(fileURLWithPath: store.file(getpid())))
            try Data("x".utf8).write(to: URL(fileURLWithPath: store.directory + "/notes.json"))
            #expect(store.all().isEmpty)
        }
    }

    @Test func cancelIsAFileTheOwnerSees() throws {
        try withStore { store in
            #expect(!store.cancelAsked(77))
            #expect(store.askCancel(77) && store.cancelAsked(77))
            store.drop(77)
            #expect(!store.cancelAsked(77))
        }
    }

    @Test func aRequestIsReadOnceAndGoesWithTheTicket() throws {
        try withStore { store in
            let c = QueueControl(store: store), me = getpid()
            #expect(!c.ask(.cancel, me) && !store.cancelAsked(me), "nothing has that number: the next one that gets it must not be stopped for it")
            store.save(Ticket(id: me, at: 1, ram: 1, name: "x"))
            #expect(c.ask(.first, me) && store.takeFlag("first", me) && !store.takeFlag("first", me))
            #expect(c.ask(.resume, me) && c.ask(.cancel, me))
            store.drop(me)
            #expect(!store.takeFlag("resume", me) && !store.cancelAsked(me))
            #expect(!c.ask(.first, 0))
        }
    }

    @Test func theSwitchEndsByItself() throws {
        try withStore { store in
            let c = QueueControl(store: store), now = Date()
            #expect(c.offUntil() == nil)
            #expect(c.turnOff(minutes: 60, now: now) && c.offUntil(now: now) != nil)
            #expect(c.offUntil(now: now.addingTimeInterval(3601)) == nil, "forgotten switches turn themselves back on")
            c.turnOn()
            #expect(c.offUntil(now: now) == nil)
            for junk in ["", "soon", "99999999999999", "-5"] {
                FileManager.default.createFile(atPath: c.switchFile, contents: Data(junk.utf8))
                #expect(c.offUntil() == nil, "\(junk)")
            }
        }
    }

    @Test func onlyOneDecidesAtATime() throws {
        try withStore { store in
            #expect(store.exclusively { 1 } == 1)
            #expect(mkdir(store.directory + "/lock", 0o700) == 0)
            #expect(store.exclusively(waitS: 0.2) { 1 } == nil, "someone else is deciding")
            var old = [timeval(tv_sec: Int(time(nil)) - 60, tv_usec: 0), timeval(tv_sec: Int(time(nil)) - 60, tv_usec: 0)]
            #expect(utimes(store.directory + "/lock", &old) == 0)
            #expect(store.exclusively(waitS: 2) { 2 } == 2, "a lock left by a dead process is taken over")
            #expect(access(store.directory + "/lock", F_OK) != 0)
        }
    }

    /// Somebody cleans up /tmp while commands wait.
    @Test func theFolderComesBackWhenSomebodyRemovedIt() throws {
        try withStore { store in
            try FileManager.default.removeItem(atPath: store.directory)
            #expect(store.exclusively(waitS: 1) { store.save(Ticket(id: getpid(), at: 1, ram: 1, name: "x")) } == true)
        }
    }

    @Test func aFolderThatIsNotOursIsRefused() throws {
        let link = NSTemporaryDirectory() + "hog-queue-link-\(UUID().uuidString)"
        defer { unlink(link) }
        #expect(symlink("/tmp", link) == 0)
        #expect(!TicketStore(directory: link).prepare(), "a link could point anywhere")
        #expect(!TicketStore(directory: "/usr").prepare(), "owned by another user")
    }

    /// macOS lets one user run some 2,600 processes. A ticket that is too long to be read would leave them all standing still.
    @Test func aPausedCommandWithVeryManyProcessesIsStillRead() throws {
        try withStore { store in
            let held = (0..<2700).map { ProcessMark(pid: 90_000 + $0, sec: 1_793_000_000, usec: 999_999) }
            #expect(store.save(Ticket(id: getpid(), state: .running, at: 1, ram: 1, name: "x", since: 1, frozen: true, by: "hog", held: held)))
            #expect(store.all().first?.held?.count == 2700)
        }
    }

    @Test func whatIsLoggedLaterIsThereBeforeHogEnds() throws {
        let file = NSTemporaryDirectory() + "hog-queue-log-\(UUID().uuidString).jsonl", log = QueueLog(file: file)
        defer { unlink(file) }
        for n in 0..<20 { log.later(.init(event: "end", ticket: Ticket(id: 5, at: 1, ram: Double(n), name: "job"))) }
        log.flush(withinMs: 5000)
        let lines = try String(contentsOfFile: file, encoding: .utf8).split(separator: "\n")
        #expect(lines.count == 20 && lines.last?.contains(#""ram":19"#) == true, "all of it, in order")
    }

    @Test func logKeepsTheEndAndNeverFails() throws {
        let file = NSTemporaryDirectory() + "hog-queue-log-\(UUID().uuidString).jsonl"
        defer { unlink(file) }
        try Data(String(repeating: String(repeating: "x", count: 999) + "\n", count: 400).utf8).write(to: URL(fileURLWithPath: file))
        let t = Ticket(id: 5, at: 1, ram: 1, name: "job", place: "tool")
        QueueLog(file: file).append(.init(event: "end", ticket: t, peak: 0.5, code: 0))
        let text = try String(contentsOfFile: file, encoding: .utf8)
        #expect(text.hasSuffix("\n") && text.split(separator: "\n").last?.contains(#""event":"end""#) == true)
        QueueLog(file: "/dev/null/no/way.jsonl").append(.init(event: "end", ticket: t))
    }
}

/// Run queue: what the guard does as memory changes. Pure; no memory is really used.
@Suite struct JobGuardTests {
    let limits = QueueLimits(budgetPct: 60, keepFreePct: 20, brakePct: 15)

    func job(_ id: Int32, since: Double, frozen: Bool? = nil, by: String? = "hog") -> Ticket {
        Ticket(id: id, state: .running, at: since, ram: 3, name: "job-\(id)", since: since, frozen: frozen, by: by)
    }

    func input(_ ms: Double, used: Double = 1, cpu: Double? = nil, free: Double? = 60, pressure: Int? = 1, cancel: Bool = false) -> JobGuard.Input {
        .init(ms: ms, usedGb: used, cpuS: cpu ?? ms / 1000, biggest: "node", biggestGb: used, machine: MachineState(totalGb: 16, freePct: free, pressure: pressure), limits: limits, cancelAsked: cancel)
    }

    @Test func passingWhatItAskedForStopsItAtOnce() {
        var g = JobGuard(me: 1, askedGb: 2, startedMs: 0)
        #expect(g.step(input(100, used: 2.1), tickets: { [] }) == .none, "10 % of grace")
        #expect(g.step(input(200, used: 2.3), tickets: { [] }) == .stop(.overAsked(used: 2.3, asked: 2, biggest: "node", biggestGb: 2.3)))
    }

    @Test func shortForAWhilePausesTheLastOneInOnly() {
        let all = [job(1, since: 10), job(2, since: 20)]
        var first = JobGuard(me: 1, askedGb: 3, startedMs: 0), second = JobGuard(me: 2, askedGb: 3, startedMs: 0)
        for ms in stride(from: 0.0, to: 3000, by: 500) {
            #expect(first.step(input(ms, free: 14), tickets: { all }) == .none && second.step(input(ms, free: 14), tickets: { all }) == .none)
        }
        #expect(first.step(input(3000, free: 14), tickets: { all }) == .none, "the other one gives way")
        #expect(second.step(input(3000, free: 14), tickets: { all }) == .pause)
        #expect(second.isPaused)
    }

    /// Number 3 came in last, but whoever watches it hangs.
    @Test func aTurnNobodyTakesGoesToTheNextOne() {
        let all = [job(1, since: 10), job(2, since: 20), job(3, since: 30)]
        var first = JobGuard(me: 1, askedGb: 3, startedMs: 0), second = JobGuard(me: 2, askedGb: 3, startedMs: 0)
        func both(_ ms: Double, _ tickets: [Ticket], free: Double = 14) -> [JobGuard.Action] {
            [first.step(input(ms, free: free), tickets: { tickets }), second.step(input(ms, free: free), tickets: { tickets })]
        }
        for ms in stride(from: 0.0, through: 5500, by: 500) { #expect(both(ms, all) == [.none, .none], "number 3 has \(6000 - ms) ms left") }
        #expect(both(6000, all) == [.none, .pause])
        let rest = [all[0], job(2, since: 20, frozen: true), all[2]]
        for ms in stride(from: 6500.0, through: 12_000, by: 500) { #expect(first.step(input(ms, free: 14), tickets: { rest }) == .none, "what number 2 did has to be seen first, and number 3 has its turn again") }
        #expect(first.step(input(12_500, free: 14), tickets: { rest }) == .pause, "still short: the one after that as well")
    }

    @Test func whoGivesWayInTimeIsNotFollowedByOthers() {
        let before = [job(1, since: 10), job(2, since: 20), job(3, since: 30)]
        let after = [before[0], before[1], job(3, since: 30, frozen: true)]
        var second = JobGuard(me: 2, askedGb: 3, startedMs: 0)
        for ms in stride(from: 0.0, through: 3000, by: 500) { #expect(second.step(input(ms, free: 14), tickets: { before }) == .none) }
        #expect(second.step(input(3500, free: 16), tickets: { after }) == .none, "that was enough")
        for ms in stride(from: 4000.0, through: 6500, by: 500) { #expect(second.step(input(ms, free: 14), tickets: { after }) == .none, "short again: counted from the start") }
        #expect(second.step(input(7000, free: 14), tickets: { after }) == .pause)
    }

    @Test func withMemoryAboutToRunOutTheNextOneWaitsOnlyASecond() {
        let all = [job(1, since: 10), job(2, since: 20)]
        var first = JobGuard(me: 1, askedGb: 3, startedMs: 0)
        #expect(first.step(input(0, free: 5), tickets: { all }) == .none)
        #expect(first.step(input(900, free: 5), tickets: { all }) == .none)
        #expect(first.step(input(1000, free: 5), tickets: { all }) == .pause)
    }

    @Test func aShortDipIsIgnored() {
        var g = JobGuard(me: 1, askedGb: 3, startedMs: 0)
        #expect(g.step(input(0, free: 14), tickets: { [] }) == .none)
        #expect(g.step(input(1000, free: 16), tickets: { [] }) == .none)
        #expect(g.step(input(3500, free: 14), tickets: { [] }) == .none, "counted again from here")
    }

    /// The level is still fine, but at this speed the memory is gone within a second.
    @Test func aFastFallIsStoppedBeforeTheLevelIsLow() {
        var g = JobGuard(me: 1, askedGb: 12, startedMs: 0)
        var action = JobGuard.Action.none, at = 0.0, free = 90.0
        while action == .none, at < 2000 {
            at += 50
            free -= 4  // 80 points a second: 13 GB/s on a 16 GB machine
            action = g.step(input(at, used: (90 - free) / 100 * 16, free: free), tickets: { [self.job(1, since: 1), self.job(9, since: 99)] })
        }
        #expect(action == .pause, "it is the one growing, even though 9 came in later")
        #expect(free > limits.brakePct, "paused at \(free) % free")
    }

    @Test func goesOnWhenThereIsRoomAgain() {
        var g = JobGuard(me: 1, askedGb: 3, startedMs: 0, brakeMs: 1000)
        _ = g.step(input(0, free: 14), tickets: { [] })
        #expect(g.step(input(1000, free: 14), tickets: { [] }) == .pause)
        let frozen = [job(1, since: 1, frozen: true)]
        for ms in stride(from: 1250.0, to: 2750, by: 250) { #expect(g.step(input(ms, free: 18), tickets: { frozen }) == .none, "not before it has lasted") }
        #expect(g.step(input(2750, free: 18), tickets: { frozen }) == .resume)
        #expect(!g.isPaused)
    }

    @Test func pausedOnesGoOnOneAtATimeOldestFirst() {
        let frozen = [job(1, since: 1, frozen: true), job(2, since: 2, frozen: true)]
        var g = JobGuard(me: 2, askedGb: 3, startedMs: 0, brakeMs: 100)
        _ = g.step(input(0, free: 14), tickets: { [] })
        #expect(g.step(input(100, free: 14), tickets: { [] }) == .pause)
        _ = g.step(input(200, free: 50), tickets: { frozen })
        #expect(g.step(input(900, free: 50), tickets: { frozen }) == .none, "number 1 first")
        let second = [job(1, since: 1), frozen[1]]
        #expect(g.step(input(1000, free: 50), tickets: { second }) == .none, "both of them counted on the same room: what number 1 takes has to be seen first")
        #expect(g.step(input(1100, free: 50), tickets: { second }) == .resume)
    }

    /// Ctrl-Z in the terminal of a paused `hog run`: it cannot let its command go on, and nobody waits for it.
    @Test func aWatcherThatDoesNotLookKeepsNobodyPaused() {
        var stuck = job(1, since: 1, frozen: true), mine = job(2, since: 2, frozen: true)
        (stuck.beat, mine.beat) = (1_000_000, 1_020_000)
        var g = JobGuard(me: 2, askedGb: 3, startedMs: 1_000_000, brakeMs: 100)
        _ = g.step(input(1_000_000, free: 14), tickets: { [] })
        #expect(g.step(input(1_000_100, free: 14), tickets: { [] }) == .pause)
        for ms in stride(from: 1_001_000.0, through: 1_020_000, by: 1000) { #expect(g.step(input(ms, free: 80), tickets: { [stuck, mine] }) == .none, "it may only be slow") }
        #expect(g.step(input(1_020_250, free: 80), tickets: { [stuck, mine] }) == .none)
        #expect(g.step(input(1_020_500, free: 80), tickets: { [stuck, mine] }) == .resume)
    }

    /// Everybody had been paused for a minute, the machine had settled at 16 %, and one look says 14: that is no reason to stop all of them, or any.
    @Test func aMomentBelowTheBrakeStopsNobody() {
        let line = [job(1, since: 1, frozen: true), job(2, since: 2, frozen: true), job(3, since: 3, frozen: true)]
        func paused(_ id: Int32) -> JobGuard {
            var g = JobGuard(me: id, askedGb: 3, startedMs: 0)
            let nobodyGoesOn = line + [job(4, since: 0)]  // it runs, and may still give something back
            #expect(g.step(input(0, free: 5), tickets: { [self.job(id, since: Double(id))] }) == .pause)
            for ms in stride(from: 250.0, through: 60_000, by: 250) { #expect(g.step(input(ms, free: 16), tickets: { nobodyGoesOn }) == .none) }
            return g
        }
        for dip in [14.0, 9] {
            var all = [paused(1), paused(2), paused(3)]
            for (ms, free) in [(60_250.0, dip), (60_500, dip), (60_750, 16), (61_000, dip), (61_250, 16)] {
                for n in all.indices { #expect(all[n].step(input(ms, free: free), tickets: { line }) == .none, "\(dip) % at \(ms)") }
            }
        }
        // Short for good: after ten seconds, one at a time, and each time the machine gets three to show what that was worth.
        var all = [paused(1), paused(2), paused(3)], tickets = line, stopped: [Double] = []
        for ms in stride(from: 60_250.0, through: 90_000, by: 250) {
            for n in all.indices where tickets.contains(where: { $0.id == n + 1 }) {
                guard all[n].step(input(ms, free: 13), tickets: { tickets }) == .stop(.machineLow(freePct: 13)) else { continue }
                stopped.append(ms)
                #expect(n + 1 == 4 - stopped.count, "the last one in first")
                tickets.removeAll { $0.id == n + 1 }
            }
        }
        #expect(stopped == [71_250, 74_500, 77_750], "\(stopped)")
        // About to go down: after one second, and one second in between.
        (all, tickets, stopped) = ([paused(1), paused(2), paused(3)], line, [])
        for ms in stride(from: 60_250.0, through: 70_000, by: 250) {
            for n in all.indices where tickets.contains(where: { $0.id == n + 1 }) {
                guard all[n].step(input(ms, free: 6), tickets: { tickets }) == .stop(.machineLow(freePct: 6)) else { continue }
                stopped.append(ms)
                tickets.removeAll { $0.id == n + 1 }
            }
        }
        #expect(stopped == [61_250, 62_500, 63_750], "\(stopped)")
    }

    /// Paused in the same second, they have been paused for too long in the same second as well.
    @Test func pausedForTooLongTheyGoOneAtATimeToo() {
        let line = [job(1, since: 1, frozen: true), job(2, since: 2, frozen: true)]
        var one = JobGuard(me: 1, askedGb: 3, startedMs: 0), two = JobGuard(me: 2, askedGb: 3, startedMs: 0)
        #expect(one.step(input(0, free: 5), tickets: { [] }) == .pause && two.step(input(0, free: 5), tickets: { [] }) == .pause)
        let runs = line + [job(3, since: 3)]
        for ms in stride(from: 1000.0, through: 900_000, by: 1000) { #expect(one.step(input(ms, free: 16), tickets: { runs }) == .none && two.step(input(ms, free: 16), tickets: { runs }) == .none) }
        #expect(two.step(input(901_000, free: 16), tickets: { runs }) == .stop(.pausedTooLong(minutes: 15)))
        #expect(one.step(input(901_000, free: 16), tickets: { runs }) == .none)
        for ms in stride(from: 902_000.0, through: 904_000, by: 1000) { #expect(one.step(input(ms, free: 30), tickets: { [line[0]] }) == .none) }
        #expect(one.step(input(905_000, free: 30), tickets: { [line[0]] }) == .resume, "with what the other one gave back")
    }

    /// The lid was closed with the machine short of memory. Then every ticket is as old as every other, and everybody takes the others for gone.
    @Test func afterASleepTheOthersMaySayFirstThatTheyAreBack() {
        let t0 = 1_000_000.0, wake = t0 + 60_000
        func ticket(_ id: Int32, frozen: Bool?, beat: Double) -> Ticket {
            var t = job(id, since: t0 - 100 + Double(id), frozen: frozen)
            (t.beat, t.firm) = (beat, id == 9 ? true : nil)
            return t
        }
        for (id, worksOutside) in [(Int32(1), false), (2, false), (9, true)] {
            var g = JobGuard(me: id, askedGb: 5, startedMs: t0)
            func at(_ ms: Double, _ beat: Double) -> JobGuard.Action {
                var i = input(ms, used: 2, free: 13)
                i.worksOutside = worksOutside
                return g.step(i, tickets: { [ticket(1, frozen: true, beat: beat), ticket(2, frozen: true, beat: beat), ticket(9, frozen: nil, beat: beat)] })
            }
            for ms in stride(from: t0, through: t0 + 7000, by: 250) { _ = at(ms, ms) }
            var stopped: Double?
            for ms in stride(from: wake, through: wake + 20_000, by: 250) where stopped == nil {
                if case .stop = at(ms, ms < wake + 750 ? t0 + 7000 : ms) { stopped = ms - wake }
            }
            // Nobody leaves in this test, so each one goes when its turn comes: number 2 came in last, number 1, and what works outside after both.
            switch id {
            case 2: #expect((stopped ?? 0) >= 3000 && (stopped ?? 99_999) < 7000, "\(stopped ?? -1)")
            case 1: #expect((stopped ?? 0) >= 6000, "\(stopped ?? -1)")
            default: #expect((stopped ?? 99_999) > 15_000, "\(stopped ?? -1)")
            }
        }
    }

    /// The machine is so choked that whoever watches gets to look three times a minute. Every look comes after a long absence, and something has to be done all the same.
    @Test(arguments: [(16_000.0, 8.0), (25_000, 5), (40_000, 12)]) func looksThatAreFarApartStillSaveTheMachine(apart: Double, free: Double) {
        var g = JobGuard(me: 1, askedGb: 5, startedMs: 1_000_000)
        for n in 0..<8 {
            let ms = 1_000_000 + Double(n) * apart
            if case .stop = g.step(input(ms, used: 3, free: free), tickets: { [self.job(1, since: 1)] }) { #expect(n >= 1); return }
        }
        Issue.record("nobody was stopped in \(8 * apart / 1000) s")
    }

    /// Eight o'clock: from now on more is kept free. What has run all night goes on by what it was let in with.
    @Test func theClockAloneStopsNobody() {
        let night = QueueLimits(budgetPct: 60, keepFreePct: 20, brakePct: 15), day = QueueLimits(budgetPct: 25, keepFreePct: 30, brakePct: 20)
        #expect(day.keeping(brakePct: night.brakePct).brakePct == 15 && day.keeping(brakePct: 15).keepFreePct == 30)
        #expect(night.keeping(brakePct: day.brakePct).brakePct == 15, "and it is not held to more than others are")
    }

    /// One that keeps crossing half a gigabyte steps in and out of the line in front of the others.
    @Test func aSizeThatFlickersDoesNotHoldUpTheLine() {
        var other = job(2, since: 20)
        var g = JobGuard(me: 1, askedGb: 3, startedMs: 0), paused: Double?
        for ms in stride(from: 0.0, through: 20_000, by: 250) where paused == nil {
            other.used = Int(ms / 250) % 2 == 0 ? 0.51 : 0.49
            if g.step(input(ms, free: 14), tickets: { [self.job(1, since: 10), other] }) == .pause { paused = ms }
        }
        #expect(paused != nil && (paused ?? 0) <= 6000, "\(paused ?? -1)")
    }

    /// One that works outside may be paused and go on again and again while memory runs out. That is no reason for the others to wait.
    @Test func onlyAnEndPutsOffTheNextStop() {
        var g = JobGuard(me: 1, askedGb: 3, startedMs: 0), other = firm(2, since: 20)
        #expect(g.step(input(0, free: 5), tickets: { [self.job(1, since: 10), other] }) == .pause)
        for ms in stride(from: 250.0, to: 2000, by: 250) {
            other.frozen = Int(ms / 250) % 2 == 0 ? true : nil
            #expect(g.step(input(ms, free: 5), tickets: { [self.job(1, since: 10, frozen: true), other] }) == .none)
        }
        #expect(g.step(input(2000, free: 5), tickets: { [self.job(1, since: 10, frozen: true), other] }) == .stop(.machineLow(freePct: 5)))
    }

    /// Somebody ended the big step of a paused command.
    @Test func pausedWithNothingBigLeftItGoesOn() {
        var g = JobGuard(me: 1, askedGb: 3, startedMs: 0, brakeMs: 100)
        _ = g.step(input(0, used: 2, free: 14), tickets: { [] })
        #expect(g.step(input(100, used: 2, free: 14), tickets: { [] }) == .pause)
        #expect(g.step(input(350, used: 0.1, free: 14), tickets: { [] }) == .resume, "it would only keep new ones out")
        #expect(g.step(input(600, used: 0.1, free: 8), tickets: { [] }) == .none)

        // Only a part of it is gone: it still has its place in the line, and is not forgotten there.
        var half = JobGuard(me: 1, askedGb: 3, startedMs: 0)
        #expect(half.step(input(0, used: 2, free: 5), tickets: { [] }) == .pause)
        for ms in stride(from: 1000.0, through: 900_000, by: 1000) { #expect(half.step(input(ms, used: 0.4, free: 16), tickets: { [self.job(2, since: 2)] }) == .none) }
        #expect(half.step(input(901_000, used: 0.4, free: 16), tickets: { [self.job(2, since: 2)] }) == .stop(.pausedTooLong(minutes: 15)))
    }

    /// All of them paused, and the machine just above the brake: nothing changes any more by itself.
    @Test func withEverybodyPausedTheFirstOneGoesOnInTheEnd() {
        let line = [job(1, since: 1, frozen: true), job(2, since: 2, frozen: true)]
        var one = JobGuard(me: 1, askedGb: 3, startedMs: 0), two = JobGuard(me: 2, askedGb: 3, startedMs: 0)
        #expect(one.step(input(0, free: 5), tickets: { [] }) == .pause && two.step(input(0, free: 5), tickets: { [] }) == .pause)
        for ms in stride(from: 250.0, to: 33_000, by: 250) { #expect(one.step(input(ms, free: 15), tickets: { line }) == .none && two.step(input(ms, free: 15), tickets: { line }) == .none) }
        #expect(two.step(input(33_000, free: 15), tickets: { line }) == .none)
        #expect(one.step(input(33_000, free: 15), tickets: { line }) == .resume)
        // It makes the machine short again: one of them gives way for good, and the other one gets done.
        let running = [job(1, since: 1), line[1]]
        for ms in stride(from: 33_250.0, to: 43_250, by: 250) { #expect(two.step(input(ms, free: 14), tickets: { running }) == .none) }
        #expect(two.step(input(43_250, free: 14), tickets: { running }) == .stop(.machineLow(freePct: 14)))
    }

    /// Where a command is paused is where the level stays: at the brake, and the number flickers.
    @Test func aLevelThatFlickersAtTheBrakeIsDecidedAllTheSame() {
        func ends(_ levels: [Double]) -> (JobGuard.Action, Double) {
            var g = JobGuard(me: 1, askedGb: 3, startedMs: 0)
            for ms in stride(from: 0.0, through: 3000, by: 250) { if g.step(input(ms, free: 14), tickets: { [] }) == .pause { break } }
            #expect(g.isPaused)
            for ms in stride(from: 3250.0, through: 900_000, by: 250) {
                let action = g.step(input(ms, free: levels[Int(ms / 250) % levels.count]), tickets: { [] })
                if action != .none { return (action, ms) }
            }
            return (.none, 0)
        }
        let mostlyShort = ends([14, 15, 14, 14, 15]), mostlyFine = ends([15, 16, 14, 16, 15, 16])
        guard case .stop(.machineLow) = mostlyShort.0 else { Issue.record("\(mostlyShort)"); return }
        #expect(mostlyShort.1 <= 14_000, "\(mostlyShort)")
        #expect(mostlyFine.0 == .resume && mostlyFine.1 <= 40_000, "\(mostlyFine)")
    }

    /// A server that stays, or something small, is not going to give anything back.
    @Test func nobodyWaitsForRoomThatNobodyWillGive() {
        for (other, needs) in [(job(2, since: 20), 21.0), (small(2), 17), (server(2), 17)] {
            var g = JobGuard(me: 1, askedGb: 3, startedMs: 0, brakeMs: 100)
            _ = g.step(input(0, free: 14), tickets: { [] })
            #expect(g.step(input(100, free: 14), tickets: { [] }) == .pause)
            let all = [job(1, since: 10, frozen: true), other]
            for ms in [350.0, 600, 850] { #expect(g.step(input(ms, free: needs - 1), tickets: { all }) == .none) }
            _ = g.step(input(1100, free: needs), tickets: { all })
            #expect(g.step(input(1350, free: needs), tickets: { all }) == .resume, "\(needs) %")
        }
    }

    func small(_ id: Int32) -> Ticket {
        var t = job(id, since: 20)
        t.used = 0.1
        return t
    }

    func server(_ id: Int32) -> Ticket { Ticket(id: id, state: .running, at: 20, ram: 2, name: "server", since: 20, used: 2, soft: true, by: TicketStore.heir) }

    @Test func stoppedOnlyWhenPausingWasNotEnough() {
        var g = JobGuard(me: 1, askedGb: 3, startedMs: 0, brakeMs: 1000, graceMs: 5000)
        _ = g.step(input(0, free: 10), tickets: { [] })
        #expect(g.step(input(1000, free: 10), tickets: { [] }) == .pause)
        let frozen = [job(1, since: 1, frozen: true)]
        #expect(g.step(input(4000, free: 10), tickets: { frozen }) == .none)
        #expect(g.step(input(6100, free: 10), tickets: { frozen }) == .stop(.machineLow(freePct: 10)))
    }

    /// Another tool's guard cannot pause; hog must not wait for it for ever.
    @Test func doesNotWaitForeverForAnotherTool() {
        let all = [job(1, since: 1, frozen: true), job(2, since: 2, by: nil)]
        var g = JobGuard(me: 1, askedGb: 3, startedMs: 0, brakeMs: 100, graceMs: 1000)
        _ = g.step(input(0, free: 10), tickets: { [] })
        #expect(g.step(input(100, free: 10), tickets: { [] }) == .pause)
        #expect(g.step(input(1200, free: 10), tickets: { all }) == .stop(.machineLow(freePct: 10)))
    }

    @Test func criticalPressureCountsEvenWithoutALevel() {
        var g = JobGuard(me: 1, askedGb: 3, startedMs: 0)
        #expect(g.step(input(0, free: nil, pressure: 4), tickets: { [] }) == .none)
        #expect(g.step(input(1500, free: nil, pressure: 4), tickets: { [] }) == .pause, "half the usual wait")
        var calm = JobGuard(me: 1, askedGb: 3, startedMs: 0)
        for ms in stride(from: 0.0, to: 9000, by: 1000) { #expect(calm.step(input(ms, free: nil), tickets: { [] }) == .none) }
    }

    @Test func hungAndCancelled() {
        var g = JobGuard(me: 1, askedGb: 3, startedMs: 0, stuckMinutes: 1)
        #expect(g.step(input(59_000, cpu: 0), tickets: { [] }) == .none)
        #expect(g.step(input(61_000, cpu: 0), tickets: { [] }) == .stop(.stuck(minutes: 1)))
        #expect(g.step(input(61_100, cancel: true), tickets: { [] }) == .stop(.cancelled))
    }

    /// hog guessed the share: the command is not to blame for passing it, and does not keep others out by needing less.
    @Test func aGuessFollowsWhatIsReallyUsed() {
        var big = JobGuard(me: 1, askedGb: 3, soft: true, startedMs: 0)
        #expect(big.step(input(1000, used: 5), tickets: { [] }) == .share(6) && big.askedGb == 6)
        #expect(big.step(input(130_000, used: 1), tickets: { [] }) == .none, "its peak counts, not the moment")
        var small = JobGuard(me: 1, askedGb: 3, soft: true, startedMs: 0)
        for ms in stride(from: 1000.0, to: 120_000, by: 1000) { #expect(small.step(input(ms, used: 0.5), tickets: { [] }) == .none, "the guess still counts") }
        #expect(small.step(input(121_000, used: 0.5), tickets: { [] }) == .share(0.6))
        #expect(small.step(input(122_000, used: 0.5), tickets: { [] }) == .none && small.nextDelayMs(at: 122_000) == 250)
        #expect(small.step(input(130_000, used: 0.5, free: 14), tickets: { [] }) == .none)
        #expect(small.step(input(133_000, used: 0.5, free: 14), tickets: { [] }) == .pause, "the machine comes first all the same")
    }

    @Test func aQuietCommandWithAGuessedShareIsLeftAlone() {
        var g = JobGuard(me: 1, askedGb: 3, soft: true, startedMs: 0, stuckMinutes: 1)
        #expect(g.step(input(59_000, used: 2, cpu: 0), tickets: { [] }) == .none)
        #expect(g.step(input(61_000, used: 1, cpu: 0), tickets: { [] }) == .idle && g.askedGb == 1.2, "it only gives its place back")
        #expect(g.step(input(62_000, used: 1, cpu: 0), tickets: { [] }) == .none)
        var strict = JobGuard(me: 1, askedGb: 3, startedMs: 0)
        strict.settle(1)
        #expect(strict.askedGb == 3, "the caller's number stays")
    }

    /// The lid is closed for half an hour, or somebody stops hog itself and lets it go on later.
    @Test func timeNobodyWatchedIsNotTimeItDidNothing() {
        var g = JobGuard(me: 1, askedGb: 3, startedMs: 0, stuckMinutes: 1)
        for ms in stride(from: 1000.0, through: 30_000, by: 1000) { #expect(g.step(input(ms, cpu: 0), tickets: { [] }) == .none) }
        #expect(g.step(input(1_830_000, cpu: 0.1), tickets: { [] }) == .none, "it has had no time to use the CPU")
        for ms in stride(from: 1_831_000.0, through: 1_854_000, by: 1000) { #expect(g.step(input(ms, cpu: 0.1), tickets: { [] }) == .none) }
        #expect(g.step(input(1_860_000, cpu: 0.1), tickets: { [] }) == .stop(.stuck(minutes: 1)), "30 seconds before, 30 after")

        // Paused when the lid was closed: it still gets its time to go on.
        var p = JobGuard(me: 1, askedGb: 3, startedMs: 0, brakeMs: 100)
        _ = p.step(input(0, free: 14), tickets: { [] })
        #expect(p.step(input(100, free: 14), tickets: { [] }) == .pause)
        #expect(p.step(input(3_600_000, free: 14), tickets: { [] }) == .none, "not paused for an hour")

        // The clock is set back: the brake still works.
        var c = JobGuard(me: 1, askedGb: 3, startedMs: 100_000)
        _ = c.step(input(100_000, free: 14), tickets: { [] })
        for ms in stride(from: 500.0, to: 3000, by: 500) { #expect(c.step(input(ms, free: 14), tickets: { [] }) == .none) }
        #expect(c.step(input(3500, free: 14), tickets: { [] }) == .pause)

        // Looks far apart because the machine is choking are still a watch.
        var slow = JobGuard(me: 1, askedGb: 3, startedMs: 0)
        #expect(slow.step(input(0, free: 14), tickets: { [] }) == .none)
        #expect(slow.step(input(7000, free: 14), tickets: { [] }) == .pause)
    }

    @Test func switchedOffOnlyTheLastResortIsLeft() {
        func off(_ ms: Double, used: Double = 1, free: Double? = 60) -> JobGuard.Input {
            var i = input(ms, used: used, cpu: 0, free: free)
            i.switchedOff = true
            return i
        }
        var g = JobGuard(me: 1, askedGb: 1, startedMs: 0, stuckMinutes: 1, brakeMs: 500)
        for ms in stride(from: 0.0, through: 120_000, by: 1000) { #expect(g.step(off(ms, used: 3, free: 12), tickets: { [] }) == .none, "over its share, quiet, below the brake: nobody minds") }
        #expect(g.step(off(121_000, free: 6), tickets: { [] }) == .pause, "but the machine does not go down")
        #expect(g.step(off(121_200, free: 12), tickets: { [] }) == .none)
        #expect(g.step(off(122_000, free: 12), tickets: { [] }) == .none, "a little more than that has to be free")
        #expect(g.step(off(122_200, free: 14), tickets: { [] }) == .none)
        #expect(g.step(off(122_700, free: 14), tickets: { [] }) == .resume)
        #expect(g.step(off(123_000, free: 5), tickets: { [] }) == .pause)
        for ms in stride(from: 123_500.0, to: 125_000, by: 500) { #expect(g.step(off(ms, free: 5), tickets: { [] }) == .none) }
        #expect(g.step(off(125_000, free: 5), tickets: { [] }) == .stop(.machineLow(freePct: 5)), "whoever switched it off did not mean that")

        var paused = JobGuard(me: 1, askedGb: 3, startedMs: 0, brakeMs: 100)
        _ = paused.step(input(0, free: 14), tickets: { [] })
        #expect(paused.step(input(100, free: 14), tickets: { [] }) == .pause)
        #expect(paused.step(off(300, free: 14), tickets: { [] }) == .none)
        #expect(paused.step(off(400, free: 14), tickets: { [] }) == .resume, "switched off while it was paused")

        // With just a little more than the last resort: not at once, but not stopped for having waited either.
        var low = JobGuard(me: 1, askedGb: 3, startedMs: 0)
        _ = low.step(input(0, free: 5), tickets: { [] })
        for ms in stride(from: 250.0, to: 30_000, by: 250) { #expect(low.step(off(ms, free: 11), tickets: { [] }) == .none) }
        for ms in stride(from: 30_000.0, to: 33_000, by: 250) { #expect(low.step(off(ms, free: 11), tickets: { [] }) == .none) }
        #expect(low.step(off(33_000, free: 11), tickets: { [] }) == .resume)
    }

    /// Pausing gives nothing back, it only stops the growth: with the machine about to go down that has no time to help.
    @Test func aPauseHasLittleTimeWhenTheMachineIsAboutToGoDown() {
        var g = JobGuard(me: 1, askedGb: 3, startedMs: 0)
        #expect(g.step(input(0, free: 5), tickets: { [] }) == .pause)
        for ms in stride(from: 500.0, to: 2000, by: 500) { #expect(g.step(input(ms, free: 5), tickets: { [] }) == .none) }
        #expect(g.step(input(2000, free: 5), tickets: { [] }) == .stop(.machineLow(freePct: 5)))

        // Falling fast is a reason to pause, not yet one to stop.
        var fast = JobGuard(me: 1, askedGb: 9, startedMs: 0)
        for (n, free) in [60.0, 52, 44, 36].enumerated() { #expect(fast.step(input(Double(n) * 100, used: 2, free: free), tickets: { [] }) == (n < 3 ? .none : .pause)) }
        for ms in stride(from: 400.0, to: 1300, by: 100) { #expect(fast.step(input(ms, used: 2, free: 24), tickets: { [] }) == .none) }
        // Nor for one that has been paused for long: somebody opens a big app.
        var old = JobGuard(me: 1, askedGb: 9, startedMs: 0)
        #expect(old.step(input(0, used: 2, free: 5), tickets: { [] }) == .pause)
        for ms in stride(from: 250.0, through: 30_000, by: 250) { #expect(old.step(input(ms, used: 2, free: 16), tickets: { [] }) == .none) }
        for (n, free) in [45.0, 38, 31, 25, 25, 25, 18, 18].enumerated() { #expect(old.step(input(30_250 + Double(n) * 250, used: 2, free: free), tickets: { [] }) == .none, "\(free) %") }

        // One at a time, the last one in first.
        var two = JobGuard(me: 1, askedGb: 3, startedMs: 0), other = job(2, since: 20, frozen: true)
        #expect(two.step(input(0, free: 5), tickets: { [] }) == .pause)
        #expect(two.step(input(2000, free: 5), tickets: { [self.job(1, since: 10, frozen: true), other] }) == .none, "the other one's turn")
        other.leaving = 3900
        #expect(two.step(input(4100, free: 5), tickets: { [self.job(1, since: 10, frozen: true), other] }) == .none, "which is on its way out")
        other.leaving = nil
        for ms in stride(from: 4200.0, to: 7100, by: 100) { #expect(two.step(input(ms, free: 5), tickets: { [self.job(1, since: 10, frozen: true), other] }) == .none, "\(ms)") }
        #expect(two.step(input(7100, free: 5), tickets: { [self.job(1, since: 10, frozen: true), other] }) == .stop(.machineLow(freePct: 5)), "or not, for three seconds")
    }

    /// macOS counts the memory of a command that ended as free only when what was squeezed out has come back. It is there all the same.
    @Test func memoryThatLiesThereUnusedIsRoom() {
        func roomy(_ ms: Double, _ gb: Double, used: Double = 2, free: Double = 12) -> JobGuard.Input {
            var i = input(ms, used: used, free: free)
            i.machine.unusedGb = gb
            return i
        }
        var g = JobGuard(me: 1, askedGb: 5, startedMs: 0)
        for ms in stride(from: 0.0, to: 20_000, by: 500) { #expect(g.step(roomy(ms, 0.9, free: 8), tickets: { [] }) == .none, "somebody else has just been stopped") }
        #expect(g.step(roomy(20_000, 0.1), tickets: { [] }) == .none)
        #expect(g.step(roomy(23_000, 0.1), tickets: { [] }) == .pause, "used up again")
        for ms in stride(from: 23_500.0, to: 32_000, by: 500) { #expect(g.step(roomy(ms, 0.1), tickets: { [] }) == .none) }
        for ms in stride(from: 32_000.0, to: 35_000, by: 500) { #expect(g.step(roomy(ms, 1.2), tickets: { [] }) == .none) }
        #expect(g.step(roomy(35_000, 1.2), tickets: { [] }) == .resume, "enough for half of what it has to bring back")

        var big = JobGuard(me: 1, askedGb: 9, startedMs: 0, brakeMs: 100)
        _ = big.step(roomy(0, 0, used: 6), tickets: { [] })
        #expect(big.step(roomy(100, 0, used: 6), tickets: { [] }) == .pause)
        for ms in stride(from: 1000.0, to: 9000, by: 1000) { #expect(big.step(roomy(ms, 1.2, used: 6), tickets: { [] }) == .none, "not enough for this one, but no reason to stop it") }
    }

    /// Whatever it does: pausing or stopping it would give nothing back.
    @Test func aSmallCommandIsLeftAlone() {
        for (works, off) in [(false, false), (true, false), (true, true)] {
            for free in [60.0, 14, 11, 9, 4, 1] {
                var g = JobGuard(me: 1, askedGb: 1, startedMs: 0, stuckMinutes: 1)
                for ms in stride(from: 0.0, to: 100_000, by: 1000) {
                    #expect(g.step(works ? outside(ms, used: 0.4, free: free, off: off) : input(ms, used: 0.4, cpu: 0, free: free), tickets: { [] }) == .none, "\(free) % free, works outside: \(works)")
                }
            }
        }
        var alone = JobGuard(me: 1, askedGb: 1, alone: true, startedMs: 0, stuckMinutes: 1)
        _ = alone.step(input(0, used: 0.1, cpu: 0), tickets: { [] })
        for ms in stride(from: 5000.0, through: 60_000, by: 5000) { #expect(alone.step(input(ms, used: 0.1, cpu: 0), tickets: { [] }) == .none) }
        #expect(alone.step(input(61_000, used: 0.1, cpu: 0), tickets: { [] }) == .stop(.stuck(minutes: 1)), "it keeps everybody waiting")

        // Nor does anybody wait for it to give way.
        var tiny = job(2, since: 20)
        tiny.used = 0.1
        var g = JobGuard(me: 1, askedGb: 3, startedMs: 0)
        _ = g.step(input(0, free: 14), tickets: { [tiny] })
        #expect(g.step(input(3000, free: 14), tickets: { [self.job(1, since: 10), tiny] }) == .pause)

        // Loading a batch of data, a gigabyte a second, with the machine about to go down: still small. Then it is not.
        let others = [job(1, since: 10), job(2, since: 20)]
        var growing = JobGuard(me: 1, askedGb: 9, startedMs: 0)
        #expect(growing.step(input(0, used: 0.1, free: 9), tickets: { others }) == .none)
        #expect(growing.step(input(200, used: 0.4, free: 9), tickets: { others }) == .none)
        #expect(growing.step(input(250, used: 0.55, free: 9), tickets: { others }) == .pause, "not its turn, but it is the one that grows")
    }

    /// While a guessed share is raised at every look, the machine is still watched.
    @Test func growingPastAGuessDoesNotHideTheBrake() {
        var g = JobGuard(me: 1, askedGb: 0.5, soft: true, startedMs: 0)
        var used = 0.4, free = 40.0, seen: [JobGuard.Action] = []
        for n in 0..<12 where seen.last != .pause {
            seen.append(g.step(input(Double(n) * 50, used: used, free: free), tickets: { [self.job(9, since: 99)] }))
            (used, free) = (used * 1.5, free - 4)
        }
        #expect(seen.last == .pause && seen.contains { if case .share = $0 { true } else { false } }, "\(seen)")
    }

    /// It holds something open elsewhere.
    func outside(_ ms: Double, used: Double = 0.2, free: Double? = 60, cancel: Bool = false, off: Bool = false) -> JobGuard.Input {
        var i = input(ms, used: used, cpu: 0, free: free, cancel: cancel)
        (i.worksOutside, i.switchedOff) = (true, off)
        return i
    }

    func firm(_ id: Int32, since: Double) -> Ticket {
        var t = job(id, since: since)
        t.firm = true
        return t
    }

    @Test func passingItsShareIsNoReasonToCutOffWorkElsewhere() {
        var g = JobGuard(me: 1, askedGb: 1, startedMs: 0)
        for ms in stride(from: 0.0, to: 5000, by: 500) { #expect(g.step(outside(ms, used: 3), tickets: { [] }) == .none) }
        #expect(g.step(outside(5000, used: 3, cancel: true), tickets: { [] }) == .stop(.cancelled), "a person may always stop it")
        #expect(g.step(input(5500, used: 3), tickets: { [] }) == .stop(.overAsked(used: 3, asked: 1, biggest: "node", biggestGb: 3)), "done elsewhere: the usual rules")
    }

    /// Below the brake, but not about to go down.
    @Test func whatWorksOutsideGivesWayAfterEverybodyElse() {
        let other = job(2, since: 20, frozen: true)
        var g = JobGuard(me: 1, askedGb: 5, startedMs: 0)
        for ms in stride(from: 0.0, to: 23_000, by: 500) { #expect(g.step(outside(ms, used: 4, free: 12), tickets: { [firm(1, since: 10), other] }) == .none, "\(ms): somebody else is there, though paused") }
        #expect(g.step(outside(23_000, used: 4, free: 12), tickets: { [firm(1, since: 10), other] }) == .stop(.machineLow(freePct: 12)), "had plenty of time to give way, and did not")

        // Two of them: one at a time, the last one in first.
        let both = [firm(1, since: 10), firm(2, since: 20)]
        var first = JobGuard(me: 1, askedGb: 5, startedMs: 0), second = JobGuard(me: 2, askedGb: 5, startedMs: 0)
        for ms in stride(from: 0.0, to: 13_000, by: 500) {
            #expect(first.step(outside(ms, used: 4, free: 12), tickets: { both }) == .none && second.step(outside(ms, used: 4, free: 12), tickets: { both }) == .none)
        }
        #expect(second.step(outside(13_000, used: 4, free: 12), tickets: { both }) == .stop(.machineLow(freePct: 12)), "not paused: that would keep others out over there")
        #expect(first.step(outside(13_000, used: 4, free: 12), tickets: { both }) == .none)

        var better = JobGuard(me: 1, askedGb: 5, startedMs: 0)
        for ms in stride(from: 0.0, to: 200_000, by: 500) { #expect(better.step(outside(ms, used: 4, free: Int(ms) % 10_000 == 0 ? 15.2 : 14.8), tickets: { [] }) == .none, "\(ms): there was room in between") }
    }

    /// The machine is about to go down.
    @Test func whatWorksOutsideIsPausedForAMomentOnly() {
        let mine = firm(1, since: 10), other = job(2, since: 20), paused = job(2, since: 20, frozen: true)
        var g = JobGuard(me: 1, askedGb: 5, startedMs: 0)
        for ms in stride(from: 0.0, to: 5000, by: 250) { #expect(g.step(outside(ms, used: 4, free: 5), tickets: { [mine, other] }) == .none, "the other one first") }
        #expect(g.step(outside(5000, used: 4, free: 5), tickets: { [mine, other] }) == .pause, "which does not do it")
        var leaving = paused
        leaving.leaving = 5250
        for ms in stride(from: 5250.0, to: 8000, by: 250) { #expect(g.step(outside(ms, used: 4, free: 5), tickets: { [mine, leaving] }) == .none) }
        #expect(g.step(outside(8000, used: 4, free: 5), tickets: { [mine, leaving] }) == .resume, "three seconds, and somebody else is on the way out")
        for ms in stride(from: 8250.0, to: 9000, by: 250) { #expect(g.step(outside(ms, used: 4, free: 5), tickets: { [mine, leaving] }) == .none, "no reason to keep it standing still again and again") }
        for ms in stride(from: 9000.0, to: 10_000, by: 250) { #expect(g.step(outside(ms, used: 4, free: 5), tickets: { [mine] }) == .none, "that may have been enough") }
        #expect(g.step(outside(10_000, used: 4, free: 5), tickets: { [mine] }) == .pause)
        for ms in stride(from: 10_250.0, to: 13_000, by: 250) { #expect(g.step(outside(ms, used: 4, free: 5), tickets: { [mine] }) == .none) }
        #expect(g.step(outside(13_000, used: 4, free: 5), tickets: { [mine] }) == .stop(.machineLow(freePct: 5)), "nobody else is left")

        // Whoever watches the other one hangs. The machine does not wait for that.
        var alone = JobGuard(me: 1, askedGb: 5, startedMs: 0)
        for ms in stride(from: 0.0, to: 5000, by: 250) { #expect(alone.step(outside(ms, used: 4, free: 5), tickets: { [mine, paused] }) == .none) }
        #expect(alone.step(outside(5000, used: 4, free: 5), tickets: { [mine, paused] }) == .pause)
        for ms in stride(from: 5250.0, to: 8000, by: 250) { #expect(alone.step(outside(ms, used: 4, free: 5), tickets: { [mine, paused] }) == .none) }
        #expect(alone.step(outside(8000, used: 4, free: 5), tickets: { [mine, paused] }) == .stop(.machineLow(freePct: 5)))

        // One that takes memory fast is paused at once all the same.
        var grows = JobGuard(me: 1, askedGb: 9, startedMs: 0)
        #expect(grows.step(outside(0, used: 1, free: 5), tickets: { [mine, other] }) == .none)
        #expect(grows.step(outside(250, used: 1.2, free: 5), tickets: { [mine, other] }) == .pause)

        var saved = JobGuard(me: 1, askedGb: 5, startedMs: 0)
        for ms in stride(from: 0.0, to: 1000, by: 250) { #expect(saved.step(outside(ms, used: 4, free: 5), tickets: { [mine] }) == .none, "a number that only flickered would keep others out for nothing") }
        #expect(saved.step(outside(1000, used: 4, free: 5), tickets: { [mine] }) == .pause)
        #expect(saved.step(outside(1500, used: 4, free: 12), tickets: { [mine] }) == .none)
        #expect(saved.step(outside(2000, used: 4, free: 12), tickets: { [mine] }) == .resume, "still short, but not going down")

        // Paused like any other command, and only then it turned out what it is doing.
        var late = JobGuard(me: 1, askedGb: 5, startedMs: 0)
        _ = late.step(input(0, used: 4, free: 14), tickets: { [] })
        #expect(late.step(input(3000, used: 4, free: 14), tickets: { [] }) == .pause)
        #expect(late.step(outside(3100, used: 4, free: 14), tickets: { [] }) == .resume)

        // The lid was closed in that moment: one look is not enough to judge by.
        var slept = JobGuard(me: 1, askedGb: 5, startedMs: 0)
        _ = slept.step(outside(0, used: 4, free: 5), tickets: { [mine] })
        #expect(slept.step(outside(1000, used: 4, free: 5), tickets: { [mine] }) == .pause)
        #expect(slept.step(outside(3_600_000, used: 4, free: 5), tickets: { [mine] }) == .none)

        var off = JobGuard(me: 1, askedGb: 5, startedMs: 0)
        #expect(off.step(outside(0, used: 4, free: 12, off: true), tickets: { [] }) == .none)
        _ = off.step(outside(500, used: 4, free: 5, off: true), tickets: { [] })
        #expect(off.step(outside(1500, used: 4, free: 5, off: true), tickets: { [] }) == .pause, "switched off, the last resort is left")
    }

    @Test func waitingForAServerIsNotDoingNothing() {
        var g = JobGuard(me: 1, askedGb: 5, startedMs: 0, stuckMinutes: 1)
        for ms in stride(from: 0.0, through: 200_000, by: 1000) { #expect(g.step(outside(ms, used: 3), tickets: { [] }) == .none) }
        for ms in stride(from: 201_000.0, through: 260_000, by: 1000) { #expect(g.step(input(ms, used: 3, cpu: 0), tickets: { [] }) == .none) }
        #expect(g.step(input(262_000, used: 3, cpu: 0), tickets: { [] }) == .stop(.stuck(minutes: 1)))
    }

    @Test func looksMoreOftenWhenItMatters() {
        var g = JobGuard(me: 1, askedGb: 3, startedMs: 0)
        _ = g.step(input(100), tickets: { [] })
        #expect(g.nextDelayMs(at: 100) == 50, "just started")
        _ = g.step(input(10_000), tickets: { [] })
        #expect(g.nextDelayMs(at: 10_000) == 250, "calm")
        _ = g.step(input(10_250, used: 2), tickets: { [] })
        #expect(g.nextDelayMs(at: 10_250) == 50, "near what it asked for")
        _ = g.step(input(20_000, used: 1, free: 22), tickets: { [] })
        #expect(g.nextDelayMs(at: 20_000) == 50, "the machine is near the brake")
    }

    @Test func treeKeepsOrphansAndDropsRecycledPids() {
        func row(_ pid: Int32, _ ppid: Int32, _ start: Int64 = 1) -> ProcessTree.Row { .init(id: .init(pid: pid, sec: start, usec: 0), ppid: ppid) }
        var seen = Set<ProcessTree.Identity>()
        func pids(_ rows: [ProcessTree.Row]) -> [Int32] { ProcessTree.select(root: 100, rows: rows, seen: &seen, me: 7).map(\.id.pid).sorted() }
        #expect(pids([row(100, 7), row(101, 100), row(102, 101), row(200, 1), row(7, 1)]) == [100, 101, 102])
        #expect(pids([row(101, 1), row(102, 101), row(200, 1)]) == [101, 102], "the parent died; its children were handed to PID 1")
        #expect(pids([row(101, 1, 9), row(102, 1), row(200, 1)]) == [102], "PID 101 is another process now")
    }

    /// Everything between it and the shell has ended before anybody looked.
    @Test func whatIsLeftInTheShellsOwnGroupBelongsToIt() {
        func row(_ pid: Int32, _ ppid: Int32, _ group: Int32, _ start: Int64 = 1) -> ProcessTree.Row { .init(id: .init(pid: pid, sec: start, usec: 0), ppid: ppid, pgid: group) }
        var seen = Set<ProcessTree.Identity>()
        let shell = ProcessTree.Identity(pid: 100, sec: 1, usec: 0)
        func pids(_ rows: [ProcessTree.Row]) -> [Int32] { ProcessTree.select(root: 0, group: 100, leader: shell, rows: rows, seen: &seen, me: 7).map(\.id.pid).sorted() }
        #expect(pids([row(100, 50, 100), row(103, 1, 100), row(104, 103, 104), row(200, 1, 200)]) == [100, 103, 104])
        #expect(pids([row(103, 1, 100), row(104, 103, 104), row(200, 1, 200)]) == [103, 104], "the shell itself is gone")
        seen = []
        #expect(pids([row(105, 1, 100)]) == [105], "first look after the shell has ended")
        seen = []
        #expect(pids([row(100, 1, 100, 9), row(106, 100, 100)]) == [], "the number went to another process, and to its group")
    }

    @Test func aRootThatSharesItsGroupHasNoneOfItsOwn() throws {
        let p = Process()  // started in the group of this test
        p.executableURL = URL(fileURLWithPath: "/bin/sleep")
        p.arguments = ["5"]
        try p.run()
        defer { p.terminate() }
        let mark = try #require(ProcessMark(living: p.processIdentifier)), info = try #require(ProcessReader.bsdInfo(p.processIdentifier))
        #expect(ProcessTree.ownGroup(of: mark) == (info.pgid == p.processIdentifier ? info.pgid : nil))
        #expect(ProcessTree.ownGroup(of: ProcessMark(pid: mark.pid, sec: mark.sec - 5, usec: 0)) == nil, "another process")
    }

    /// Each step is over before the next look, so only the parent remembers what it used.
    @Test func manyShortStepsCountAsWork() throws {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", "for i in 1 2 3 4; do /usr/bin/perl -e '$i=0; $i++ while $i < 3000000'; done; /bin/sleep 20; :"]
        try p.run()
        defer { p.terminate() }
        var tree = ProcessTree(root: p.processIdentifier)
        let until = Date().addingTimeInterval(15)
        while Date() < until, !tree.members().contains(where: { $0.name == "sleep" }) { usleep(20_000) }
        let members = tree.members()
        #expect(members.count == 2, "the shell and what it runs now: \(members)")
        #expect(Double(members.reduce(0) { $0 + $1.cpuNs }) / 1e9 > 0.1, "\(members)")
        for m in members where m.name == "sleep" { kill(m.pid, SIGTERM) }
    }

    @Test func fallIsMeasuredOverTime() {
        var t = FreeTrend()
        t.add(ms: 0, freePct: 80)
        #expect(t.fallPerSecond == 0)
        t.add(ms: 500, freePct: 60)
        #expect(t.fallPerSecond == 40 && t.seconds(until: 20) == 1)
        t.add(ms: 400, freePct: 10)
        #expect(t.fallPerSecond == 0, "the clock moved back: start again")
    }
}

/// The runner itself, inside this process: cases that need to choose the moment.
@Suite struct QueueRunnerTests {
    /// The command is long gone when hog first looks at it, so the kernel has nothing left to report. hog must not wait for ever.
    @Test func aCommandThatEndedBeforeTheFirstLookIsCollected() {
        let dir = NSTemporaryDirectory() + "hog-queue-test-\(UUID().uuidString)"
        defer { try? FileManager.default.removeItem(atPath: dir) }
        let done = DispatchSemaphore(value: 0)
        nonisolated(unsafe) var code: Int32 = -1
        Thread.detachNewThread {
            let store = TicketStore(directory: dir)
            _ = store.prepare()
            var runner = QueueRunner(store: store, policy: QueuePolicy(), probe: MachineProbe(["HOG_QUEUE_TEST": #"{"freePct":80,"tickMs":20}"#]),
                                     log: QueueLog(file: dir + "/log.jsonl"), lang: .en, environment: ["PATH": "/usr/bin:/bin"], say: { _ in })
            runner.afterSpawn = { usleep(300_000) }
            var me = Ticket(id: getpid(), state: .running, at: TicketStore.nowMs(), ram: 1, name: "true")
            let request = RunRequest(command: ["/bin/sh", "-c", "exit 6"])
            code = runner.watch(&me, command: request.command, request)
            done.signal()
        }
        #expect(done.wait(timeout: .now() + 5) == .success, "hog hung on a command that had already ended")
        #expect(code == 6)
    }

    @Test func delaysNeverTrap() {
        #expect(QueueRunner.delay(ms: .nan).tv_nsec == 250_000_000 && QueueRunner.delay(ms: .infinity).tv_nsec == 250_000_000)
        #expect(QueueRunner.delay(ms: -5).tv_nsec == 1_000_000 && QueueRunner.delay(ms: 1e12).tv_sec == 60)
    }
}

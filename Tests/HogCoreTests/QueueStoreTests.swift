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
        for ms in stride(from: 6500.0, through: 8500, by: 500) { #expect(first.step(input(ms, free: 14), tickets: { rest }) == .none) }
        #expect(first.step(input(9000, free: 14), tickets: { rest }) == .pause, "still short: the one after that as well")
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
        #expect(g.step(input(1500, free: 18), tickets: { frozen }) == .none, "not before it has lasted")
        #expect(g.step(input(2500, free: 18), tickets: { frozen }) == .resume)
        #expect(!g.isPaused)
    }

    @Test func pausedOnesGoOnOneAtATimeOldestFirst() {
        let frozen = [job(1, since: 1, frozen: true), job(2, since: 2, frozen: true)]
        var g = JobGuard(me: 2, askedGb: 3, startedMs: 0, brakeMs: 100)
        _ = g.step(input(0, free: 14), tickets: { [] })
        #expect(g.step(input(100, free: 14), tickets: { [] }) == .pause)
        _ = g.step(input(200, free: 50), tickets: { frozen })
        #expect(g.step(input(900, free: 50), tickets: { frozen }) == .none, "number 1 first")
        #expect(g.step(input(1000, free: 50), tickets: { [self.job(1, since: 1), frozen[1]] }) == .resume)
    }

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
        #expect(g.step(off(121_600, free: 9), tickets: { [] }) == .none, "a little more than that has to be free")
        #expect(g.step(off(121_800, free: 12), tickets: { [] }) == .resume)

        var paused = JobGuard(me: 1, askedGb: 3, startedMs: 0, brakeMs: 100)
        _ = paused.step(input(0, free: 14), tickets: { [] })
        #expect(paused.step(input(100, free: 14), tickets: { [] }) == .pause)
        #expect(paused.step(off(300, free: 14), tickets: { [] }) == .resume, "switched off while it was paused")
    }

    @Test func workOutsideTheMachineIsNotInterrupted() {
        func outside(_ ms: Double, used: Double = 0.2, free: Double? = 60, cancel: Bool = false) -> JobGuard.Input {
            var i = input(ms, used: used, cpu: 0, free: free, cancel: cancel)
            i.isOutside = true
            return i
        }
        var g = JobGuard(me: 1, askedGb: 1, startedMs: 0, stuckMinutes: 1)
        for ms in stride(from: 0.0, through: 200_000, by: 1000) { #expect(g.step(outside(ms, free: 14), tickets: { [] }) == .none, "short of memory, and waiting for the server without using the CPU") }
        #expect(g.step(outside(201_000, free: 3), tickets: { [] }) == .none, "pausing it would free nothing")
        #expect(g.step(outside(202_000, used: 1.5), tickets: { [] }) == .none, "over its share: not now")
        #expect(g.step(input(203_000, used: 1.5), tickets: { [] }) == .stop(.overAsked(used: 1.5, asked: 1, biggest: "node", biggestGb: 1.5)), "done outside: the usual rules")

        // Big itself, and the machine is about to go down with it: that is the last resort, and it lasts until there is room.
        var me = job(1, since: 10)
        me.firm = true
        let mine = me, other = job(2, since: 20)
        var big = JobGuard(me: 1, askedGb: 5, startedMs: 0, brakeMs: 300, graceMs: 1000)
        for ms in [0.0, 200, 400] { #expect(big.step(outside(ms, used: 4, free: 12), tickets: { [mine] }) == .none, "below the brake is not enough") }
        #expect(big.step(outside(600, used: 4, free: 5), tickets: { [mine, other] }) == .none, "the other one first")
        #expect(big.step(outside(800, used: 4, free: 5), tickets: { [mine, other] }) == .pause, "which does not do it")
        me.frozen = true
        let paused = me
        for ms in stride(from: 1000.0, through: 9000, by: 500) { #expect(big.step(outside(ms, used: 4, free: 8), tickets: { [paused] }) == .none, "still short: neither let go nor stopped") }
        _ = big.step(outside(9500, used: 4, free: 40), tickets: { [paused] })
        #expect(big.step(outside(9900, used: 4, free: 40), tickets: { [paused] }) == .resume)
        #expect(big.step(outside(10_000, used: 4, cancel: true), tickets: { [paused] }) == .stop(.cancelled), "a person may always stop it")

        // Only part of it works outside: the rest is a command like any other, but waiting for a server is not doing nothing.
        var mixed = JobGuard(me: 1, askedGb: 5, startedMs: 0, stuckMinutes: 1, brakeMs: 300)
        func part(_ ms: Double, free: Double = 60) -> JobGuard.Input {
            var i = input(ms, used: 3, cpu: 0, free: free)
            i.worksOutside = true
            return i
        }
        for ms in stride(from: 0.0, through: 120_000, by: 1000) { #expect(mixed.step(part(ms), tickets: { [] }) == .none) }
        #expect(mixed.step(part(130_000, free: 14), tickets: { [] }) == .none)
        #expect(mixed.step(part(130_400, free: 14), tickets: { [] }) == .pause)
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

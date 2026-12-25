import Darwin
import Foundation
import os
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
            let asked = TicketStore.nowMs()
            #expect(c.ask(.first, me) && store.takeFlag("first", me).map { abs($0 - asked) < 60_000 } == true && store.takeFlag("first", me) == nil)
            #expect(c.ask(.resume, me) && c.ask(.cancel, me))
            store.drop(me)
            #expect(store.takeFlag("resume", me) == nil && !store.cancelAsked(me))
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
            #expect(store.exclusively { _ in 1 } == 1)
            #expect(mkdir(store.directory + "/lock", 0o700) == 0)
            #expect(store.exclusively(waitS: 0.2) { _ in 1 } == nil, "someone else is deciding")
            var old = [timeval(tv_sec: Int(time(nil)) - 60, tv_usec: 0), timeval(tv_sec: Int(time(nil)) - 60, tv_usec: 0)]
            #expect(utimes(store.directory + "/lock", &old) == 0)
            #expect(store.exclusively(waitS: 2) { _ in 2 } == 2, "a lock left by a dead process is taken over")
            #expect(access(store.directory + "/lock", F_OK) != 0)
            #expect(mkdir(store.directory + "/lock", 0o700) == 0)
            var ahead = [timeval(tv_sec: Int(time(nil)) + 3600, tv_usec: 0), timeval(tv_sec: Int(time(nil)) + 3600, tv_usec: 0)]
            #expect(utimes(store.directory + "/lock", &ahead) == 0)
            #expect(store.exclusively(waitS: 2) { _ in 3 } == 3, "from before the clock was set back")
        }
    }

    /// Nothing of hog leaves a folder or a link where the lock is. With one there nobody would ever get in, so it goes out of the way.
    @Test func whatIsNoLockGoesOutOfTheWay() throws {
        try withStore { store in
            let deciding = store.directory + "/deciding", older = store.directory + "/lock"
            for (name, make) in [("a folder", { mkdir(deciding, 0o700) }), ("a link", { symlink("/tmp", deciding) }), ("not readable", { close(open(deciding, O_CREAT, 0)) }), ("a pipe", { mkfifo(deciding, 0o600) })] as [(String, () -> Int32)] {
                unlink(deciding)
                #expect(make() == 0)
                #expect(store.exclusively(waitS: 1) { $0.isOurs } == true, "\(name)")
            }
            for (name, make) in [("a file", { close(open(older, O_CREAT, 0o600)) }), ("a folder with something in it", { mkdir(older, 0o700) + mkdir(older + "/x", 0o700) }), ("a link to nowhere", { symlink("/nonexistent/x", older) })] as [(String, () -> Int32)] {
                #expect(make() == 0)
                var old = [timeval(tv_sec: Int(time(nil)) - 60, tv_usec: 0), timeval(tv_sec: Int(time(nil)) - 60, tv_usec: 0)], st = stat()
                #expect(lutimes(older, &old) == 0)
                #expect(store.exclusively(waitS: 1) { $0.isOurs } == true && lstat(older, &st) != 0, "\(name)")
            }
        }
    }

    /// One from before there were two locks takes only the second from whoever stands still.
    @Test func whoLosesTheSecondLockHasLostBoth() throws {
        try withStore { store in
            let older = store.directory + "/lock"
            #expect(store.exclusively { lock in lock.isOurs && rmdir(older) == 0 && !lock.isOurs && mkdir(older, 0o700) == 0 && !lock.isOurs } == true)
        }
    }

    /// There are two locks. Whoever has lost the first by the time it gets the second still gives that one back, or all others stand still until it is old. Not one that somebody else has made since.
    @Test func theSecondLockGoesWithWhoeverMadeIt() throws {
        try withStore { store in
            let older = store.directory + "/lock", there = { access(older, F_OK) == 0 }
            #expect(store.exclusively { lock in Self.replaceLock(store); return !lock.isOurs && there() } == true)
            #expect(!there())
            #expect(store.exclusively { _ in rmdir(older) == 0 && mkdir(older, 0o700) == 0 } == true)
            #expect(there(), "this is somebody else's")
        }
    }

    /// As somebody does who has waited for too long (`DecisionLock.replace`).
    static func replaceLock(_ store: TicketStore) {
        FileManager.default.createFile(atPath: store.directory + "/other", contents: Data())
        rename(store.directory + "/other", store.directory + "/deciding")
    }

    /// The kernel gives the lock back with the process, so a dead one keeps nobody waiting. One that lives and stands still — stopped, or on a machine that is choked by swapping — is replaced after a few
    /// seconds, and what it decides after that is not written down: others have decided in the meantime.
    @Test func whoStandsStillWhileItDecidesLosesTheLock() throws {
        try withStore { store in
            var first: DecisionLock?
            #expect(store.exclusively { first = $0; return $0.isOurs } == true)
            #expect(first?.isOurs == true && store.exclusively(waitS: 0.3) { _ in 1 } == nil, "held for as long as somebody has it")
            #expect(store.exclusively(waitS: 3, staleMs: 300) { $0.isOurs } == true, "but not for ever")
            #expect(first?.isOurs == false, "and whoever had it knows")
            first = nil
            #expect(store.exclusively(waitS: 0) { _ in 1 } == 1, "given back, as when a process ends")
            // Somebody is at it, one after the other, and each only for a moment: none of them hangs.
            let line = DispatchQueue(label: "others"), stop = OSAllocatedUnfairLock(initialState: false), stolen = OSAllocatedUnfairLock(initialState: 0)
            line.async { while !stop.withLock({ $0 }) { _ = store.exclusively { lock in usleep(40_000); if !lock.isOurs { stolen.withLock { $0 += 1 } } } } }
            for _ in 0..<5 { _ = store.exclusively(waitS: 0.5, staleMs: 300) { _ in usleep(1000) } }
            stop.withLock { $0 = true }
            line.sync {}
            #expect(stolen.withLock { $0 } == 0)
        }
    }

    /// Each reads a number, adds one and writes it back.
    @Test func nobodyDecidesOnOldNumbers() throws {
        try withStore { store in
            let file = store.directory + "/number", each = 40, many = 6
            try Data("0".utf8).write(to: URL(fileURLWithPath: file))
            DispatchQueue.concurrentPerform(iterations: many) { _ in
                var left = each
                while left > 0 {
                    let done = store.exclusively { lock -> Bool in
                        guard let n = Int((try? String(contentsOfFile: file, encoding: .utf8)) ?? ""), lock.isOurs else { return false }
                        return (try? Data("\(n + 1)".utf8).write(to: URL(fileURLWithPath: file), options: .atomic)) != nil
                    }
                    if done == true { left -= 1 }
                }
            }
            #expect(try String(contentsOfFile: file, encoding: .utf8) == "\(each * many)")
        }
    }

    /// A hook is killed after five seconds, on a choked machine perhaps in the middle of taking a dead ticket over.
    @Test func whatWasTakenOverHalfwayIsFoundAgain() throws {
        try withStore { store in
            let dead = try deadPid(), claimed = "\(store.directory)/.\(dead).claimed"
            #expect(store.save(Ticket(id: dead, state: .running, at: 1, ram: 12, name: "gone")) && rename(store.file(dead), claimed) == 0)
            #expect(store.all().isEmpty && access(claimed, F_OK) == 0, "whoever took it may still be at it")
            usleep(5_200_000)
            _ = store.all()
            #expect(store.all().isEmpty && access(claimed, F_OK) != 0 && access(store.file(dead), F_OK) != 0, "back in its place, and gone from there like any dead ticket")
        }
    }

    /// Somebody cleans up /tmp while commands wait.
    @Test func theFolderComesBackWhenSomebodyRemovedIt() throws {
        try withStore { store in
            try FileManager.default.removeItem(atPath: store.directory)
            #expect(store.exclusively(waitS: 1) { _ in store.save(Ticket(id: getpid(), at: 1, ram: 1, name: "x")) } == true)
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
        var st = stat()
        #expect(chmod(file, 0o644) == 0 && QueueLog(file: file).append(.init(event: "end", ticket: t)) == () && stat(file, &st) == 0 && st.st_mode & 0o777 == 0o600, "it holds command lines: one that an older hog left open is closed")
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

    /// A bundler that read a build folder of 42 GB into memory, on a machine of 16. macOS squeezed it and wrote it away, so the level never fell below 28 %: held for its speed it was let go on after
    /// three or four seconds each time.
    @Test func moreThanTheMachineHasIsStoppedHoweverMuchIsFree() {
        for (asked, perSecond) in [(4.0, 0.9), (4, 6), (12, 0.2), (nil, 0.9)] as [(Double?, Double)] {
            var g = JobGuard(me: 1, askedGb: asked ?? 3, soft: asked == nil, startedMs: 0), used = 2.0, ms = 0.0, isPaused = false, stopped: StopReason?
            while ms < 200_000, stopped == nil {
                ms += 250
                if !isPaused { used += perSecond / 4 }
                switch g.step(input(ms, used: used, free: max(28, 60 - used)), tickets: { [self.job(1, since: 0, frozen: isPaused)] }) {
                case .pause: isPaused = true
                case .resume: isPaused = false
                case .stop(let reason): stopped = reason
                default: break
                }
            }
            #expect(stopped == .tooBig(name: "node", gb: used, total: 16) && used > 16 && used < 16 + max(1.5, perSecond * 1.5), "asked \(asked ?? 0), \(perSecond) GB a second: \(String(describing: stopped)) at \(used)")
        }
        let reason = StopReason.tooBig(name: "node", gb: 17.9, total: 16)
        #expect(reason.urgent && reason.code == QueueCode.stopped && reason.key == "size")
        #expect(reason.text(.vi).hasPrefix("node giữ 17,9 GB, nhiều hơn toàn bộ RAM của máy (16,0 GB)") && !reason.text(.vi).contains("--ram"), "more room would not help: \(reason.text(.vi))")
        #expect(reason.text(.en).hasPrefix("node holds 17.9 GB, more than all the memory of this machine (16.0 GB)") && !reason.text(.en).contains("--ram"))
    }

    @Test func moreThanTheMachineHasForAMomentOrElsewhereIsNoReason() {
        func stops(_ seconds: Double = 20, _ look: (Double) -> JobGuard.Input) -> Bool {
            var g = JobGuard(me: 1, askedGb: 4, startedMs: 0)
            return stride(from: 250.0, through: seconds * 1000, by: 250).contains { ms in if case .stop = g.step(look(ms), tickets: { [self.job(1, since: 0)] }) { true } else { false } }
        }
        #expect(stops { self.input($0, used: 17) })
        #expect(!stops { self.input($0, used: 15.9) }, "a machine that is squeezed, but it may get done")
        #expect(!stops { var i = self.input($0, used: 28); i.biggestGb = 4; return i }, "seven workers that read the same 3.5 GB: what they share counts for each of them")
        #expect(!stops { self.input($0, used: $0.truncatingRemainder(dividingBy: 2000) < 1000 ? 17 : 3) }, "one odd number decides nothing, nor half a second of them")
        #expect(!stops { var i = self.input($0, used: 17); i.isFresh = $0 < 500; return i }, "macOS has not answered since")
        #expect(!stops { var i = self.input($0, used: 17); i.worksOutside = true; return i }, "cut off half-way over there: that goes by what the machine has left")
        #expect(!stops { var i = self.input($0, used: 17); i.switchedOff = true; return i }, "whoever switched the queue off wants nobody stopped while there is room")
        #expect(!stops { var i = self.input($0, used: 3); i.machine.totalGb = 0; return i }, "not measured is no reason")
        // The clock was set back in between: that is no second either.
        var g = JobGuard(me: 1, askedGb: 4, startedMs: 0), late = JobGuard(me: 1, askedGb: 4, startedMs: 0)
        for ms in [500_000.0, 1000, 1500] { if case .stop = g.step(input(ms, used: 17), tickets: { [] }) { Issue.record("after \(ms)") } }
        #expect([500_000.0, 1000, 1500, 2100].map { late.step(input($0, used: 17), tickets: { [] }) }.last == .stop(.tooBig(name: "node", gb: 17, total: 16)))
    }

    /// The caller was wrong by a little and the machine has room: it goes on. Those who wait are told that more is taken, and it is the first to give way.
    @Test func moreThanItAskedForIsFineWhileThereIsRoom() {
        var g = JobGuard(me: 1, askedGb: 2, startedMs: 0)
        #expect(g.step(input(100, used: 1.9), tickets: { [] }) == .none && g.askedGb == 2)
        #expect(g.step(input(1000, used: 2.1), tickets: { [] }) == .share(2.1 * 1.2) && !g.isOver, "a tenth more is still what it said")
        #expect(g.step(input(2000, used: 2.3), tickets: { [] }) == .none && g.isOver)
        #expect(g.step(input(3000, used: 3.1), tickets: { [] }) == .share(3.1 * 1.2) && g.isOver)
        for ms in stride(from: 4000.0, through: 300_000, by: 1000) { #expect(g.step(input(ms, used: 1.5), tickets: { [] }) == (ms == 123_000 ? .share(2) : .none) && !g.isOver, "\(ms)") }
        #expect(g.askedGb == 2, "that has been over for minutes")

        // It came in before the other one, but the other one keeps to what it said.
        var mine = job(1, since: 10)
        mine.over = true
        let all = [mine, job(2, since: 20)]
        var over = JobGuard(me: 1, askedGb: 2, startedMs: 0), within = JobGuard(me: 2, askedGb: 3, startedMs: 0)
        #expect(over.step(input(0, used: 3, free: 14), tickets: { all }) == .share(3 * 1.2) && within.step(input(0, used: 3, free: 14), tickets: { all }) == .none)
        for ms in stride(from: 500.0, to: 3000, by: 500) { #expect(over.step(input(ms, used: 3, free: 14), tickets: { all }) == .none && within.step(input(ms, used: 3, free: 14), tickets: { all }) == .none) }
        #expect(within.step(input(3000, used: 3, free: 14), tickets: { all }) == .none && over.step(input(3000, used: 3, free: 14), tickets: { all }) == .pause)
    }

    /// One command that takes memory as fast as given, up to `target`, from `calm` on, on a machine that has `before` percent free without it. `late`: by how much the look with that number
    /// (counted from `calm` on) comes later than planned.
    func explode(_ perSecond: Double, before: Double, asked: Double, guessed: Bool, calm: Double = 0, target: Double = 20, late: (Int) -> Double = { _ in 0 })
        -> (lowest: Double, stopped: StopReason?, left: Double, pauses: Int) {
        var g = JobGuard(me: 1, askedGb: asked, soft: guessed, fromNothing: true, startedMs: 0), ms = 0.0, used = min(0.3, target), isPaused = false, lowest = before, pauses = 0, n = 0
        func free() -> Double { max(0, before - used / 16 * 100) }
        while ms < 1_200_000 {
            var wait = g.nextDelayMs(at: ms)
            if ms + wait > calm { wait += late(n); n += 1 }
            let took = max(0, ms + wait - max(calm, ms))
            ms += wait
            if !isPaused { used = min(max(used, target), used + perSecond * took / 1000) }
            lowest = min(lowest, free())
            switch g.step(input(ms, used: used, free: free().rounded()), tickets: { [self.job(1, since: 1, frozen: isPaused ? true : nil)] }) {
            case .pause:
                (isPaused, pauses) = (true, pauses + 1)
                used = min(max(used, target), used + perSecond * 0.07)  // for as long as the signal takes: that was measured
                lowest = min(lowest, free())
            case .resume: isPaused = false
            case .stop(let reason): return (lowest, reason, free().rounded(), pauses)
            case .none, .share, .idle: break
            }
            if used >= target, target < 20, !isPaused, ms > calm + 60_000 { break }
        }
        return (lowest, nil, free().rounded(), pauses)
    }

    /// 15 GB in a second and a half: that has taken a machine down. Whatever it asked for, and however much is free when it begins, it is held before the memory is gone, and
    /// stopped once the machine really has no more to give.
    @Test(arguments: [0.5, 2, 5, 10, 13], [90.0, 75, 40, 33]) func whateverRunsAwayIsHeldInTime(perSecond: Double, before: Double) {
        for (calm, guessed) in [(0.0, false), (10_000, false), (100_000, false), (0, true), (10_000, true), (100_000, true)] {
            let r = explode(perSecond, before: before, asked: 2, guessed: guessed, calm: calm)
            #expect(["memory", "burst"].contains(r.stopped?.key ?? "") && r.lowest > 8, "\(perSecond) GB a second from \(before) %, calm for \(calm) ms, guessed: \(guessed): \(r)")
        }
    }

    /// The machine is busy, and whoever watches gets to look later than planned: the very look that would have made sure. A look that has seen it once has to be enough.
    @Test func whateverRunsAwayIsHeldThoughTheNextLookComesLate() {
        for before in [80.0, 60, 50, 45] {
            for speed in [5.0, 8, 13] {
                for guessed in [false, true] {
                    // The first look after it began may see little of it yet, or nothing.
                    for n in 1...3 {
                        let r = explode(speed, before: before, asked: 2, guessed: guessed, calm: 4000, late: { $0 == n ? 300 : 0 })
                        #expect(r.lowest > 4, "look \(n) late, \(speed) GB a second from \(before) %, guessed: \(guessed): \(r)")
                    }
                }
            }
        }
        // At work from the first moment on, and the first look comes late: all of that it has taken since it was started.
        for guessed in [false, true] {
            let r = explode(13, before: 40, asked: 2, guessed: guessed, late: { $0 == 0 ? 200 : 0 })
            #expect(r.lowest > 8, "guessed: \(guessed): \(r)")
        }
        // Less free than hog had guessed for it, so it went in with what there was.
        #expect(explode(13, before: 30, asked: 1.3, guessed: true).lowest > 5)
    }

    /// From an evening's log: they needed a tenth, a fifth, a quarter more than was said for them, on machines that never came near the brake.
    @Test func whoNeedsALittleMoreIsNotTouched() {
        for (perSecond, before, asked, target) in [(0.5, 34.0, 2.0, 2.5), (0.4, 33, 2, 2.4), (1, 40, 1.7, 2.2), (1.5, 50, 2.8, 3.3), (2, 50, 1.7, 2.1), (0.3, 36, 2.4, 3)] {
            let r = explode(perSecond, before: before, asked: asked, guessed: false, target: target)
            #expect(r.stopped == nil && r.pauses == 0, "\(perSecond) GB a second to \(target), asked for \(asked), from \(before) %: \(r)")
        }
    }

    /// Twelve gigabytes a second, again and again. Each time it goes on is a gamble, and with a quarter of the machine left that is one too many.
    @Test func whatRanAwayGoesOnOnlyWithRoomForItToDoSoAgain() {
        func held(_ free: Double, asked: Double = 2, worksOutside: Bool = false, others: [Ticket] = [], for seconds: Double = 60) -> (action: JobGuard.Action, after: Double) {
            var g = JobGuard(me: 1, askedGb: asked, startedMs: 0)
            func at(_ ms: Double, _ used: Double, _ free: Double) -> JobGuard.Action {
                var i = input(ms, used: used, free: free)
                i.worksOutside = worksOutside
                let mine = job(1, since: 1, frozen: g.isPaused ? true : nil)
                return g.step(i, tickets: { [mine] + others })
            }
            for ms in stride(from: 0.0, through: 1000, by: 50) { _ = at(ms, 0.5, 60) }
            // Three times with plenty of room, and once more. Each time it takes at least 0.6 GB nobody had seen it use before.
            var ms = 1000.0, used = 0.5
            for time in 1...4 {
                while !g.isPaused, ms < 60_000 { (ms, used) = (ms + 50, used + 0.62); _ = at(ms, used, 60) }
                while time < 4, g.isPaused, ms < 60_000 { ms += 250; _ = at(ms, used, 60) }
            }
            #expect(g.isPaused && g.isOver == (asked == 2) && used > 3 && used < 4.5, "\(used) GB after \(ms) ms")
            let since = ms
            for ms in stride(from: since + 250, through: since + seconds * 1000, by: 250) {
                let action = at(ms, used, free)
                if case .share = action { continue }
                if action != .none { return (action, ms - since) }
            }
            return (.none, seconds * 1000)
        }
        func isTooFast(_ a: JobGuard.Action) -> Bool { if case .stop(.ranAway) = a { true } else { false } }
        #expect(held(40).action == .resume && held(40).after < 5000, "4.8 GB above the last resort, and it takes three at once")
        let alone = held(28)
        #expect(isTooFast(alone.action) && alone.after > 15_000 && alone.after < 35_000, "nobody else is going to make room, and it has stood still for half a minute, all in all: \(alone)")
        // Somebody else is: it waits for that, but everybody waits with it, so not for ever. Not at all for one that has nothing to give.
        let hopeful = held(28, others: [job(2, since: 20)], for: 600)
        #expect(isTooFast(hopeful.action) && hopeful.after > 180_000 && hopeful.after < 200_000, "\(hopeful)")
        var small = job(2, since: 20)
        small.used = 0.6
        let hopeless = held(20, others: [small], for: 600)
        #expect(isTooFast(hopeless.action) && hopeless.after < 40_000, "\(hopeless)")
        // What it holds open elsewhere keeps others out over there: it cannot wait for long. As long as it only takes what was said for it, it goes on, unless the machine is
        // near the brake. Beyond that the machine has to stand a look that comes late.
        let elsewhere = held(28, asked: 5, worksOutside: true), narrow = held(16, asked: 5, worksOutside: true), beyond = held(28, worksOutside: true)
        #expect(elsewhere.action == .resume && elsewhere.after >= 1000 && elsewhere.after < 4000, "\(elsewhere)")
        #expect(isTooFast(narrow.action) && narrow.after >= 3000 && narrow.after < 4000, "\(narrow)")
        #expect(isTooFast(beyond.action) && beyond.after >= 3000 && beyond.after < 4000, "\(beyond)")
        #expect(held(40, worksOutside: true).action == .resume)
        // At the speed programs load things nothing is different.
        var usual = JobGuard(me: 1, askedGb: 1, startedMs: 0)
        for n in 0...20 where !usual.isPaused { _ = usual.step(input(Double(n) * 50, used: 0.1 + Double(n) * 0.1, free: (36 - Double(n) * 0.625).rounded()), tickets: { [] }) }
        #expect(usual.isPaused)
        for ms in stride(from: 1250.0, to: 4000, by: 250) { _ = usual.step(input(ms, used: 2, free: 24), tickets: { [] }) }
        #expect((4000...5500).contains { ms in ms % 250 == 0 && usual.step(input(Double(ms), used: 2, free: 24), tickets: { [] }) == .resume })
    }

    /// One command that holds `base` for a while and then loads blocks as fast as a process can, `apart` from each other, and works on with them. `level`: what the machine has
    /// free without it, at that moment. `late`: by how much the first look after it went on comes later than planned, `everyLate`: every one, `lateOnce`: the first one from that moment on, `hiccup`: one every so often.
    /// `guess`: what hog had guessed when it had to be let in with less.
    func load(_ blocks: [Double], speeds: [Double] = [], asked: Double, guessed: Bool = false, guess: Double? = nil, base: Double = 0.4, at start: Double = 70_000, apart: Double = 15_000, perSecond: Double = 13,
              worksOutside: Bool = false, leastMs: Double = JobGuard.soonestMs, late: Double = 0, everyLate: Double = 0, lateOnce: [(at: Double, ms: Double)] = [], hiccup: (every: Double, ms: Double)? = nil, tail: Double = 200_000, others: (Double) -> [Ticket] = { _ in [] }, level: (Double) -> Double)
        -> (stopped: StopReason?, lowest: Double, pauses: Int, stood: Double, most: Double) {
        var g = JobGuard(me: 1, askedGb: asked, soft: guessed, guessedGb: guess, fromNothing: true, startedMs: 0, leastMs: leastMs)
        var ms = 0.0, ran = 0.0, isPaused = false, lowest = 100.0, pauses = 0, stood = 0.0, longest = 0.0, wentOn = false, lateOnce = lateOnce, hiccupAt = 0.0
        func speed(_ n: Int) -> Double { n < speeds.count ? speeds[n] : perSecond }
        func holds() -> Double { blocks.enumerated().reduce(min(base, ran / 5000)) { $0 + min($1.element, max(0, ran - start - Double($1.offset) * apart) / 1000 * speed($1.offset)) } }
        while ran < start + Double(blocks.count) * apart + tail {
            var wait = g.nextDelayMs(at: ms) + (wentOn ? late : 0) + everyLate
            if let next = lateOnce.first, ms + wait >= next.at { wait += next.ms; lateOnce.removeFirst() }
            if let hiccup, ms >= hiccupAt { (wait, hiccupAt) = (wait + hiccup.ms, ms + hiccup.every) }
            ms += wait
            wentOn = false
            if isPaused { stood += wait } else { (ran, longest, stood) = (ran + wait, max(longest, stood), 0) }
            let free = max(0, level(ms) - holds() / 16 * 100)
            lowest = min(lowest, free)
            var i = input(ms, used: holds(), free: free.rounded())
            i.worksOutside = worksOutside
            switch g.step(i, tickets: { [self.job(1, since: 1, frozen: isPaused ? true : nil)] + others(ms) }) {
            case .pause:
                (isPaused, pauses, ran) = (true, pauses + 1, ran + 70)  // for as long as the signal takes
                lowest = min(lowest, max(0, level(ms) - holds() / 16 * 100))
            case .resume: (isPaused, wentOn) = (false, true)
            case .stop(let why): return (why, lowest, pauses, max(longest, stood), holds())
            case .none, .share, .idle: break
            }
        }
        return (nil, lowest, pauses, longest, holds())
    }

    /// It was let in because the machine has what it asked for. So it may take that as fast as it can, in one block or in three, and is not stopped with a third of the machine free.
    @Test func whatItAskedForItMayLoadAtAnySpeed() {
        for outside in [false, true] {
            for guessed in [false, true] {
                for (blocks, base, asked, before) in [([1.3, 1.3, 1.5], 0.4, 5.0, 52.0), ([4.2], 0.8, 5, 57), ([4.2], 0.8, 6, 65), ([5.1], 0.8, 6, 70), ([2, 2, 2], 0.5, 6.5, 65)] {
                    let r = load(blocks, asked: asked, guessed: guessed, base: base, worksOutside: outside) { _ in before }
                    #expect(r.stopped == nil && r.stood < 5000 && r.pauses <= 6, "\(blocks) of \(asked), guessed: \(guessed), outside: \(outside): \(r)")
                }
            }
        }
    }

    /// Three blocks one after the other are three blocks: what comes next is about as big as one of them.
    @Test func blocksThatEndedAreNotOneThatNeverEnds() {
        let r = load([1.3, 1.3, 1.5], asked: 3, guessed: true) { _ in 52 }
        #expect(r.stopped == nil && r.stood < 5000 && r.most > 4, "more than hog had guessed: \(r)")
        // Somebody runs for hours next to it, and has little to give. It does not stand there and wait for that.
        var server = job(2, since: 20)
        server.used = 0.8
        let next = load([1.4, 1.4, 1.5], asked: 2, guessed: true, apart: 10_000, others: { _ in [server] }) { _ in 55 }
        #expect(next.stopped == nil && next.stood < 10_000, "\(next)")
    }

    /// It waits for the room that the other one holds. That one ends: its ticket is gone at once, and the level takes seconds to say so. That is not the moment to give up on it.
    @Test func whoWaitsForOthersGoesOnWhenTheyEnd() {
        for (pausedAt, asked, guessed) in [(-1.0, 4.0, false), (60_000, 4, false), (-1, 4, true)] {
            let r = load([3.6], asked: asked, guessed: guessed, base: 0.3, at: 10_000, others: { ms in
                var other = self.job(2, since: 20, frozen: ms >= pausedAt && ms < pausedAt + 3000 && pausedAt > 0 ? true : nil)
                other.used = 5
                return ms < 100_000 ? [other] : []
            }) { ms in ms < 100_000 ? 39.5 : min(75, 39.5 + (ms - 100_000) / 3000 * 35.5) }
            #expect(r.stopped == nil && r.stood > 60_000 && r.stood < 100_000, "the other one paused at \(pausedAt), guessed: \(guessed): \(r)")
        }
    }

    /// It said two gigabytes, takes eight, as fast as it can, and the first look after it was let go on comes late. The machine has to stand that, whatever it holds open elsewhere.
    @Test func oneLateLookAfterItWentOnIsNotTheEnd() {
        for outside in [false, true] {
            for (perSecond, late) in [(8.0, 200.0), (13, 100), (13, 200)] {
                for before in [45.0, 50, 60] {
                    let r = load([7.6], asked: 2, at: 20_000, perSecond: perSecond, worksOutside: outside, late: late) { _ in before }
                    #expect(["memory", "burst"].contains(r.stopped?.key ?? "") && r.lowest > 5, "\(perSecond) GB a second, \(late) ms late, from \(before) %, outside: \(outside): \(r)")
                }
            }
        }
    }

    /// The machine is choked: every look comes a third of a second late. hog knows, and lets nothing go on that could take all there is until the next one.
    @Test func whereEveryLookIsLateItTakesMoreRoomToGoOn() {
        for outside in [false, true] {
            for before in [55.0, 65, 75] {
                let calm = load([2, 2], asked: 6, at: 20_000, worksOutside: outside) { _ in before }
                #expect(calm.stopped == nil, "\(before) %, outside: \(outside): \(calm)")
                let r = load([12], asked: 4, at: 20_000, worksOutside: outside, everyLate: 330) { _ in before }
                #expect(["memory", "burst"].contains(r.stopped?.key ?? "") && r.lowest > 5 || !outside && r.stopped?.key == "paused" && r.lowest > 5, "\(before) %, outside: \(outside): \(r)")
            }
        }
        // It stands still for as long as that lasts, and is not stopped for it: there is enough for all it does until a look that comes in time.
        let choked = load([2], asked: 2, base: 1, perSecond: 8, lateOnce: Array(repeating: (at: 69_000, ms: 150), count: 800)) { _ in 46.8 }
        #expect(choked.stopped == nil && choked.stood > 240_000 && choked.stood < 340_000, "\(choked)")
        // Two looks have seen how fast this one is. Then it is not taken for the fastest there is: at the speed programs work at it goes on in a moment.
        for late in [110.0, 200] {
            for phase in stride(from: 0.0, to: 200, by: 40) {
                let r = load([2], asked: 9, base: 1.2, at: 70_000 + phase, perSecond: 2.5, everyLate: late) { _ in 44 }
                #expect(r.stopped == nil && r.stood < 5000, "\(late) ms late, \(phase): \(r)")
            }
        }
    }

    /// A look that came late a few seconds before says that the next one may, too: it stands still a little longer. That passes, and is never what it is stopped for, with half of the
    /// machine free.
    @Test func aLookThatCameLateIsNothingToStopItFor() {
        for outside in [false, true] {
            for (blocks, asked, level) in [([1.3], 5.0, 57.5), ([1.3], 9, 57.5), ([1, 1, 1], 5, 50), ([2.4], 2, 60)] {
                for before in [500.0, 5000, 50_000] {
                    let r = load(blocks, asked: asked, base: 0.7, worksOutside: outside, lateOnce: [(70_000 - before, 350)]) { _ in level }
                    #expect(r.stopped == nil && r.stood < (outside ? 4000 : 40_000), "\(blocks) of \(asked), \(before) ms before, outside: \(outside): \(r)")
                }
            }
        }
        // The very look that sees it, or one while it stands still; or one every ten seconds, for as long as it stands there.
        let cases: [([Double], Double, Double, Double, Double, Bool)] = [([3.2], 2, 0.5, 8, 51, false), ([2], 2, 1, 8, 46.8, false), ([1.3], 9, 0.7, 13, 57.5, true), ([1.3], 9, 0.7, 13, 48, true)]
        let moments: [[(at: Double, ms: Double)]] = [[(70_000, 350)], [(70_200, 350)], [(70_200, 350), (70_600, 350)], [(70_990, 350)], [(70_000, 350), (71_700, 350)]]
        for (blocks, asked, base, perSecond, level, outside) in cases {
            for lateOnce in moments {
                let r = load(blocks, asked: asked, base: base, perSecond: perSecond, worksOutside: outside, lateOnce: lateOnce) { _ in level }
                #expect(r.stopped == nil && r.stood < (outside ? 6100 : 40_000), "\(blocks) of \(asked), outside: \(outside), \(lateOnce): \(r)")
            }
            let r = load(blocks, asked: asked, base: base, perSecond: perSecond, worksOutside: outside, hiccup: (10_000, 300)) { _ in level }
            #expect(r.stopped == nil && r.stood < (outside ? 6100 : 40_000), "\(blocks) of \(asked), outside: \(outside), a late one every ten seconds: \(r)")
        }
        // Where every look comes late nobody goes by what hog only guessed: it takes six where hog had guessed three.
        #expect(load([6], asked: 3, guessed: true, base: 0.3, perSecond: 8, everyLate: 200) { _ in 45 }.lowest > 3)
        // Pausing itself takes a while on a busy machine. That is hog's own work, and what stands still takes nothing in it.
        var g = JobGuard(me: 1, askedGb: 9, startedMs: 0)
        for ms in stride(from: 0.0, through: 3000, by: 50) { _ = g.step(input(ms, used: 0.5, free: 60), tickets: { [] }) }
        #expect(g.step(input(3050, used: 1.6, free: 45), tickets: { [] }) == .pause)
        for ms in stride(from: 4200.0, to: 60_000, by: 250) where g.isPaused { _ = g.step(input(ms, used: 1.6, free: 45), tickets: { [] }) }
        #expect(!g.isPaused, "4.8 GB above the last resort, and it took one")
    }

    /// The worst of the last minute, whatever came after it.
    @Test func howLateTheLooksWere() {
        var g = JobGuard(me: 1, askedGb: 2, startedMs: 0), ms = 0.0
        func look(late: Double) { ms += g.nextDelayMs(at: ms) + late; _ = g.step(input(ms, used: 0.1, free: 80), tickets: { [] }) }
        func worst(_ within: Double) -> Double { (g.late(input(ms, used: 0.1, free: 80), withinMs: within) * 100).rounded() / 100 }
        look(late: 0)
        #expect(worst(60_000) == 0)
        look(late: 400)
        let first = ms
        #expect(worst(60_000) == 0.4)
        while ms < first + 50_000 { look(late: 0) }
        look(late: 380)
        #expect(worst(60_000) == 0.4 && worst(10_000) == 0.38)
        while ms < first + 61_000 { look(late: 0) }
        #expect(worst(60_000) == 0.38, "the worst one is over, the one after it is not")
        look(late: 7000)
        #expect(worst(10_000) == JobGuard.latestS, "nobody looked for seconds: as late as it gets")
        // The always-on part looks less often, and says so: that is not being late.
        var seldom = JobGuard(me: 1, askedGb: 2, soft: true, startedMs: 0, leastMs: 100), at = 0.0
        for _ in 0..<50 { #expect(seldom.nextDelayMs(at: at) >= 100); at += seldom.nextDelayMs(at: at); _ = seldom.step(input(at, used: 0.1, free: 20), tickets: { [] }) }
        #expect(seldom.late(input(at, used: 0.1, free: 20), withinMs: 60_000) == 0)
        look(late: 200_000)
        #expect(worst(60_000) == 0, "the machine slept")
    }

    /// It holds a transaction open somewhere, and what it takes is what it asked for. Near the brake it still has to leave room for a look that comes late.
    @Test func whatWorksOutsideDoesNotGoOnWhereALateLookIsTheEnd() {
        for perSecond in [3.0, 5, 8, 13] {
            for before in stride(from: 24.0, through: 60, by: 2) {
                for late in [0.0, 200] {
                    let r = load([4], asked: 5, base: 0.6, perSecond: perSecond, worksOutside: true, late: late, others: { _ in [self.job(2, since: 20)] }) { _ in before }
                    #expect(r.lowest > 3, "\(perSecond) GB a second from \(before) %, \(late) ms late: \(r)")
                    if before >= 50 { #expect(r.stopped == nil && r.stood < 4000, "\(perSecond) GB a second from \(before) %, \(late) ms late: \(r)") }
                }
            }
        }
        // One big block, all of it within what its caller said, and a third of the machine is left once it is there: nothing it is stopped for.
        for phase in stride(from: 0.0, to: 200, by: 20) {
            for (block, before) in [(4.2, 65.0), (3.3, 55)] {
                let r = load([block], asked: 9, base: 0.7, at: 70_000 + phase, worksOutside: true) { _ in before }
                #expect(r.stopped == nil && r.stood < 4000, "\(block) GB from \(before) %, \(phase): \(r)")
            }
        }
        // It has just taken memory as fast as it can, and then a little more slowly. What it did first still counts: it may do that again.
        for apart in stride(from: 2500.0, through: 4500, by: 100) {
            let r = load([4.5, 3.3, 5], speeds: [13, 1.6, 13], asked: 3, base: 1, at: 66_250, apart: apart, worksOutside: true, late: 180) { _ in 77.4 }
            #expect(r.lowest > 3, "\(apart) ms apart: \(r)")
        }
        // A small block as fast as it can, and then steadily more, all within what its caller said. For the small one alone it is not stopped with a quarter of the machine left.
        for level in [60.0, 62, 64] {
            let r = load([1.7, 3.5], speeds: [13, 1.6], asked: 9, base: 0.7, apart: 2000, worksOutside: true) { _ in level }
            #expect(r.stopped == nil && r.stood < 6100, "\(level) %: \(r)")
        }
        // More than its caller said, all of it loaded: with a third of the machine left there is room for as much again.
        for phase in stride(from: 0.0, to: 200, by: 20) {
            let r = load([4.1], asked: 4.2, base: 3, at: 70_000 + phase, worksOutside: true) { _ in 79.5 }
            #expect(r.stopped == nil && r.stood < 4000, "\(phase): \(r)")
        }
        // With less it does not go on: it does that again, and the very look that would see it, the first one in a minute, comes late.
        for level in [70.0, 72, 74] {
            for at in stride(from: 31_500.0, through: 32_600, by: 50) {
                let r = load([4.1, 6], asked: 4.2, base: 3, at: 22_000, apart: 6000, worksOutside: true, lateOnce: [(at, 180)], tail: 3000) { _ in level }
                #expect(r.lowest > 4, "\(level) %, a late look at \(at) ms: \(r)")
            }
        }
        // One block more than its caller said, on a machine with a quarter of its memory left: like any other command it goes on.
        for (block, perSecond) in [(0.7, 8.75), (0.8, 13)] {
            let r = load([block], asked: 2, base: 2, perSecond: perSecond, worksOutside: true) { _ in 42 }
            #expect(r.stopped == nil && r.stood < 4000, "\(r)")
        }
    }

    /// It waits for its three seconds to be over, and just then somebody else begins to take the rest. It does not go on by what was there a second ago.
    @Test func whatWorksOutsideDoesNotGoOnWhileTheLevelFalls() {
        for from in stride(from: 70_500.0, through: 73_500, by: 250) {
            let r = load([1.3], asked: 4, base: 2.9, worksOutside: true, lateOnce: [(50_000, 350)]) { ms in 54.25 - min(14, max(0, ms - from) / 1000 * 14) }
            #expect(r.lowest > 5 && (from > 73_250 || r.stopped != nil), "falling from \(from) on: \(r)")
        }
    }

    /// It ran away a moment ago and stands still, and then the machine is about to go down. Another one is to go first: it is not stopped in the same moment for what it did before. Nor
    /// when the level went down and is on its way up again.
    @Test func whatWorksOutsideLetsOthersGoFirst() {
        func stand(from: Double = 46, others: [Ticket], _ level: (Double) -> Double) -> (action: JobGuard.Action, after: Double) {
            var g = JobGuard(me: 1, askedGb: 9, startedMs: 0)
            func at(_ ms: Double, _ used: Double, _ free: Double) -> JobGuard.Action {
                var i = input(ms, used: used, free: free)
                i.worksOutside = true
                let mine = job(1, since: 10, frozen: g.isPaused ? true : nil)
                return g.step(i, tickets: { [mine] + others })
            }
            for ms in stride(from: 0.0, through: 100_000, by: 250) { _ = at(ms, 0.7, 50) }
            #expect(at(100_050, 1.4, from) == .pause)
            for held in stride(from: 250.0, through: 20_000, by: 250) {
                let action = at(100_050 + held, 1.4, level(held))
                if action != .none { return (action, held) }
            }
            return (.none, 20_000)
        }
        var big = job(2, since: 20, frozen: true)
        big.used = 5
        let low = stand(others: [big]) { $0 < 600 ? 46 : 8 }
        #expect(low.action == .stop(.machineLow(freePct: 8)) && low.after > 5000, "\(low): the other one has had its time, and is still there")
        // The other one ran away only after it did: that fall is over, and it is going to give way.
        for later in stride(from: 1300.0, through: 2800, by: 250) {
            // It took a little more until the signal got there: the first level is higher than the next ones.
            for first in [20.0, 22, 24] {
                let waits = stand(from: first, others: [big]) { $0 < later ? 20 : $0 <= 4000 ? 9 : 35 }
                #expect(waits.action == .resume && waits.after < 6000, "\(later), \(first): \(waits)")
            }
        }
        // Its watcher hangs, and the level goes on falling: nobody waits for that one then.
        let falls = stand(others: [big]) { $0 < 600 ? 46 : max(0, 9 - ($0 - 600) / 1000 * 1.5) }
        #expect(falls.action != .none && falls.after >= 3000 && falls.after < 4000, "\(falls)")
        // One step down is not a fall: it still waits, and the memory of the other one comes back.
        for step in stride(from: 1500.0, through: 3000, by: 250) {
            let waits = stand(others: [big]) { $0 < 600 ? 46 : $0 < step ? 8 : $0 <= 3500 ? 7 : min(40, (7 + ($0 - 3500) / 1000 * 30).rounded()) }
            #expect(waits.action == .resume && waits.after < 6000, "\(step): \(waits)")
        }
        let back = stand(others: []) { $0 < 500 ? 46 : $0 <= 2500 ? 8 : min(40, 8 + ($0 - 2500) / 50) }
        #expect(back.action == .resume && back.after < 6000, "\(back)")
    }

    /// Whoever watches many looks less often. What has just been let go on is looked at as often as by anybody else.
    @Test func whatTheAlwaysOnPartLetsGoOnIsWatchedClosely() {
        for phase in stride(from: 0.0, to: 250, by: 10) {
            let r = load([12], asked: 3, guessed: true, base: 0.7, at: 70_000 + phase, leastMs: 100) { _ in 29 }
            #expect(r.lowest > 4, "\(phase): \(r)")
        }
    }

    /// There was less free than hog had guessed for it, so it was let in with that. It takes what hog had guessed, and the machine is still above the brake.
    @Test func letInWithLessItMayStillTakeWhatWasGuessed() {
        let r = load([2.4], asked: 1.5, guessed: true, guess: 3, base: 0.3, at: 5000, perSecond: 8) { _ in 36 }
        #expect(r.stopped == nil && r.stood < 5000, "\(r)")
        #expect(load([2.4], asked: 1.5, guessed: true, base: 0.3, at: 5000, perSecond: 8) { _ in 36 }.stopped != nil, "it would not without that")
    }

    /// It loaded something when it began. A minute later another program takes the machine to the brake for a moment: that has nothing to do with it.
    @Test func aBlockFromLongAgoIsForgotten() {
        func dip(_ ms: Double) -> Double { ms < 100_000 ? 45 : ms < 116_000 ? max(24, 45 - (ms - 100_000) / 10_000 * 21) : ms < 118_000 ? 24 + (ms - 116_000) / 500 : 28 }
        for (asked, guessed) in [(1.8, false), (1, true)] {
            let r = load([1.3], asked: asked, guessed: guessed, base: 0.3, at: 10_000, level: dip)
            #expect(r.stopped == nil && r.stood > 3000 && r.stood < 40_000, "asked \(asked), guessed: \(guessed): \(r)")
        }
    }

    /// It took six gigabytes, gave them back, and minutes later others were let in on them. It has no more right to them than anybody else then.
    @Test func whatOthersWereLetInOnIsNoLongerItsOwn() {
        for asked in [2.0, 7] {
            var g = JobGuard(me: 1, askedGb: asked, startedMs: 0)
            for ms in stride(from: 0.0, through: 10_000, by: 250) { _ = g.step(input(ms, used: 0.5 + ms / 2000, free: 60), tickets: { [] }) }
            for ms in stride(from: 10_250.0, through: 200_000, by: 250) { _ = g.step(input(ms, used: 0.5, free: ms < 150_000 ? 60 : 40), tickets: { [] }) }
            #expect(!g.isPaused && g.askedGb == asked)
            var used = 0.5, ms = 200_000.0
            while used < 5, !g.isPaused { (ms, used) = (ms + 50, used + 0.65); _ = g.step(input(ms, used: used, free: (40 - (used - 0.5) / 0.16).rounded()), tickets: { [] }) }
            #expect(g.isPaused && (asked == 2 ? used < 2 : used > 2.5), "asked for \(asked), held at \(used) GB")
        }
    }

    /// Six gigabytes already, and a sixth of that on top in the blink of an eye: little for its size, half of what the machine has left.
    @Test func howMuchAtOnceIsTooMuchDependsOnWhatIsLeft() {
        for (free, isPaused) in [(22.0, true), (60, false)] {
            var g = JobGuard(me: 1, askedGb: 3, startedMs: 0)
            for ms in stride(from: 0.0, through: 60_000, by: 500) { _ = g.step(input(ms, used: min(5.5, ms / 5000), free: free + 7), tickets: { [] }) }
            for n in 1...4 { _ = g.step(input(60_000 + Double(n) * 50, used: 5.5 + Double(n) * 0.28, free: free + 7 - Double(n) * 1.75), tickets: { [] }) }
            #expect(g.isPaused == isPaused, "\(free) % free")
        }
    }

    /// hog had guessed three gigabytes, and it holds seven: that is what the memory is short for, not the small one that came later and keeps to its word.
    @Test func farMoreThanGuessedGivesWayFirst() {
        var g = JobGuard(me: 1, askedGb: 3, soft: true, startedMs: 0)
        _ = g.step(input(0, used: 3), tickets: { [] })
        #expect(g.step(input(60_000, used: 5.9), tickets: { [] }) == .share(5.9 * 1.2) && !g.isOver, "guesses are not that good")
        _ = g.step(input(120_000, used: 7), tickets: { [] })
        #expect(g.isOver)
    }

    /// A picture, a model, a big file: one block that is there in the blink of an eye, let go and loaded again. That is as much as it is, and not what it could be at that speed.
    @Test func oneBigBlockIsNoMoreThanThatBlock() {
        var g = JobGuard(me: 1, askedGb: 2, startedMs: 0), pauses = 0, ms = 0.0
        func look(_ used: Double, _ times: Int) {
            for _ in 0..<times {
                ms += 50
                switch g.step(input(ms, used: used, free: 30), tickets: { [] }) {
                case .pause: pauses += 1
                case .stop(let why): Issue.record("\(why) at \(ms) ms")
                default: break
                }
            }
        }
        look(2.1, 1300)
        for _ in 0..<20 { look(2.9, 200); look(1.2, 100) }
        #expect(pauses <= 1 && !g.isPaused, "\(pauses) pauses")
    }

    /// Two commands. The one that came later keeps to its own; the older one ran away, and that is what the memory is short for.
    @Test func whatRanAwayGivesWayBeforeWhoCameLater() {
        var g = JobGuard(me: 1, askedGb: 1, soft: true, startedMs: 0)
        for ms in stride(from: 0.0, through: 1000, by: 50) { _ = g.step(input(ms, used: 1, free: 60), tickets: { [] }) }
        #expect(!g.isOver && g.step(input(1050, used: 1.7, free: 56), tickets: { [] }) == .pause && g.isOver)
        var mine = job(1, since: 10, frozen: true)
        mine.over = true
        let later = job(2, since: 20, frozen: true)
        #expect(Admission.givingWay([mine, later]).map(\.id) == [1, 2])
    }

    /// Two gigabytes in a second, on a machine that had just as much to give. It asked for them.
    @Test func whatWasSetAsideForItItMayTakeAtOnce() {
        for (asked, action) in [(2.5, JobGuard.Action.none), (1, .pause)] {
            var g = JobGuard(me: 1, askedGb: asked, startedMs: 0), got: [JobGuard.Action] = []
            for n in 0...20 { got.append(g.step(input(Double(n) * 50, used: 0.1 + Double(n) * 0.1, free: (36 - Double(n) * 0.625).rounded()), tickets: { [] })) }
            #expect(got.contains(.pause) == (action == .pause), "asked for \(asked): \(got)")
        }
        // Ten minutes later others have been let in on what it did not use.
        var late = JobGuard(me: 1, askedGb: 2.5, startedMs: 0), got: [JobGuard.Action] = []
        for ms in stride(from: 0.0, through: 600_000, by: 1000) { _ = late.step(input(ms, used: 0.1, free: 36), tickets: { [] }) }
        for n in 1...20 { got.append(late.step(input(600_000 + Double(n) * 50, used: 0.1 + Double(n) * 0.1, free: (36 - Double(n) * 0.625).rounded()), tickets: { [] })) }
        #expect(got.contains(.pause), "\(got)")

        // A person has just said: go on.
        var told = JobGuard(me: 1, askedGb: 1, startedMs: 0)
        _ = told.step(input(0, used: 1, free: 14), tickets: { [] })
        #expect(told.step(input(3000, used: 1, free: 14), tickets: { [] }) == .pause)
        var go = input(3100, used: 1, free: 36)
        go.resumeAsked = true
        #expect(told.step(go, tickets: { [] }) == .resume)
        for n in 1...20 { #expect(told.step(input(3100 + Double(n) * 50, used: 1 + Double(n) * 0.1, free: (36 - Double(n) * 0.625).rounded()), tickets: { [] }) != .pause) }
    }

    /// Somebody else has just been stopped: macOS still says 16 %, and there are gigabytes nobody uses.
    @Test func memoryThatLiesThereUnusedIsRoomToGrow() {
        for (unused, isPaused) in [(0.1, true), (4, false)] {
            var g = JobGuard(me: 1, askedGb: 1, startedMs: 0)
            for n in 0..<20 where !g.isPaused {
                var i = input(Double(n) * 100, used: 0.9 + Double(n) * 0.06, free: 16)
                i.machine.unusedGb = unused
                _ = g.step(i, tickets: { [] })
            }
            #expect(g.isOver && g.isPaused == isPaused, "\(unused) GB unused")
        }
    }

    /// Nobody can tell how much is left, so the caller's word is all there is.
    @Test func withoutALevelItsWordCounts() {
        var g = JobGuard(me: 1, askedGb: 2, startedMs: 0)
        #expect(g.step(input(100, used: 2.1, free: nil), tickets: { [] }) == .share(2.1 * 1.2))
        for ms in stride(from: 200.0, to: 3100, by: 100) { #expect(g.step(input(ms, used: 2.3, free: nil), tickets: { [] }) == .none, "one number that could not be read is nothing") }
        #expect(g.step(input(3100, used: 2.3, free: nil), tickets: { [] }) == .stop(.overAsked(used: 2.3, asked: 2, biggest: "node", biggestGb: 2.3)))
        var once = JobGuard(me: 1, askedGb: 2, startedMs: 0)
        _ = once.step(input(0, used: 2.3), tickets: { [] })
        for ms in stride(from: 250.0, to: 60_000, by: 250) { #expect(once.step(input(ms, used: 2.3, free: Int(ms) % 2000 == 0 ? nil : 60), tickets: { [] }) == .none) }
    }

    /// macOS did not say for eight seconds what runs. What the command took in all that time it did not take in the last one.
    @Test func anOldAnswerSaysNothingAboutSpeed() {
        var g = JobGuard(me: 1, askedGb: 2, startedMs: 0)
        for ms in stride(from: 0.0, through: 70_000, by: 500) { _ = g.step(input(ms, used: 1.9, free: 26), tickets: { [] }) }
        for n in 1...16 {
            var i = input(70_000 + Double(n) * 500, used: 1.9, free: (26 - Double(n) * 0.35).rounded())
            i.isFresh = false
            #expect(g.step(i, tickets: { [] }) == .none)
        }
        #expect(g.step(input(78_100, used: 2.75, free: 20), tickets: { [] }) == .share(2.75 * 1.2), "a tenth of a gigabyte a second")
    }

    /// It once took more than was said for it. That is over, and others wait for the memory.
    @Test func whatItNoLongerTakesBeyondItsWordIsGivenBack() {
        var g = JobGuard(me: 1, askedGb: 2, startedMs: 0)
        _ = g.step(input(1000, used: 1), tickets: { [] })
        #expect(g.step(input(60_000, used: 3.4), tickets: { [] }) == .share(3.4 * 1.2))
        for ms in stride(from: 61_000.0, to: 180_000, by: 1000) { #expect(g.step(input(ms, used: 0.9), tickets: { [] }) == .none) }
        #expect(g.step(input(180_000, used: 0.9), tickets: { [] }) == .share(2), "never less than was said")
        for ms in stride(from: 181_000.0, to: 600_000, by: 1000) { #expect(g.step(input(ms, used: 0.9), tickets: { [] }) == .none) }
        #expect(g.step(input(600_000, used: 2.5), tickets: { [] }) == .share(3), "and again when it needs it again")
    }

    /// Seven commands said they need next to nothing, and each one grows to just below half a gigabyte.
    @Test func manySmallOnesThatTakeMoreThanTheySaidGiveWayToo() {
        var g = JobGuard(me: 1, askedGb: 0.1, startedMs: 0), honest = JobGuard(me: 2, askedGb: 0.5, startedMs: 0)
        var mine = job(1, since: 10), other = job(2, since: 20)
        (mine.over, mine.used, other.used) = (true, 0.4, 0.4)
        for ms in stride(from: 0.0, to: 3000, by: 500) { #expect(g.step(input(ms, used: 0.4, free: 14), tickets: { [mine, other] }) != .pause) }
        #expect(g.step(input(3000, used: 0.4, free: 14), tickets: { [mine, other] }) == .pause)
        for ms in stride(from: 0.0, to: 30_000, by: 500) { #expect(honest.step(input(ms, used: 0.4, free: 14), tickets: { [mine, other] }) == .none, "small, and as it said") }
        var tiny = JobGuard(me: 1, askedGb: 0.1, startedMs: 0)
        for ms in stride(from: 0.0, to: 30_000, by: 500) { #expect(tiny.step(input(ms, used: 0.2, free: 14), tickets: { [mine] }) != .pause, "nothing to gain") }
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

    /// The lid is opened for two seconds and closed again. Everybody has been away for minutes once more, and nobody may take the others for gone.
    @Test func twoSleepsInARowAreStillSleeps() {
        for awake in [1000.0, 2000, 2750, 4000] {
            var g = JobGuard(me: 1, askedGb: 5, startedMs: 1_000_000)
            func at(_ ms: Double, beat: Double) -> JobGuard.Action {
                g.step(input(ms, used: 2, free: 14), tickets: { [Int32(1), 2].map { id in var t = self.job(id, since: Double(id) * 10, frozen: true); t.beat = beat; return t } })
            }
            for ms in stride(from: 1_000_000.0, through: 1_009_000, by: 250) { _ = at(ms, beat: ms) }
            let first = 1_609_000.0, second = first + awake + 600_000
            for ms in stride(from: first, through: first + awake, by: 250) { #expect(at(ms, beat: 1_009_000) == .none || ms >= first + 3000) }
            for ms in stride(from: second, to: second + 3000, by: 250) { #expect(at(ms, beat: first) == .none, "awake for \(awake) ms, then \(ms - second) ms after the second sleep") }
        }
    }

    /// The machine is so choked that whoever watches gets to look three times a minute, or two and three times in a row and then not for long again. Something has to be
    /// done all the same.
    @Test(arguments: [16_000.0, 25_000, 40_000], [1, 2, 3, 8]) func looksThatAreFarApartStillSaveTheMachine(apart: Double, inARow: Int) {
        for free in [5.0, 8, 12] {
            var g = JobGuard(me: 1, askedGb: 5, startedMs: 1_000_000), stoppedAt: Int?
            for n in 0..<8 where stoppedAt == nil {
                for look in 0..<inARow where stoppedAt == nil {
                    let ms = 1_000_000 + Double(n) * apart + Double(look) * 250
                    if case .stop = g.step(input(ms, used: 3, free: free), tickets: { [self.job(1, since: 1)] }) { stoppedAt = n }
                }
            }
            #expect((stoppedAt ?? 0) >= 1, "\(free) %, stopped at \(stoppedAt.map(String.init) ?? "never")")
        }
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

    @Test func aPersonMayAlwaysStopIt() {
        var g = JobGuard(me: 1, askedGb: 3, startedMs: 0)
        #expect(g.step(input(59_000), tickets: { [] }) == .none)
        #expect(g.step(input(59_100, cancel: true), tickets: { [] }) == .stop(.cancelled))
    }

    /// hog guessed the share: the command is not to blame for passing it, and does not keep others out by needing less.
    @Test func aGuessFollowsWhatIsReallyUsed() {
        var big = JobGuard(me: 1, askedGb: 3, soft: true, startedMs: 0)
        #expect(big.step(input(1000, used: 5), tickets: { [] }) == .share(6) && big.askedGb == 6)
        #expect(big.step(input(130_000, used: 1), tickets: { [] }) == .none, "its peak counts, not the moment")
        var small = JobGuard(me: 1, askedGb: 3, soft: true, startedMs: 0)
        for ms in stride(from: 1000.0, to: 120_000, by: 1000) { #expect(small.step(input(ms, used: 0.5), tickets: { [] }) == .none, "the guess still counts") }
        #expect(small.step(input(121_000, used: 0.5), tickets: { [] }) == .share(0.6))
        #expect(small.step(input(122_000, used: 0.5, free: 90), tickets: { [] }) == .none && small.nextDelayMs(at: 122_000) == 250)
        #expect(small.step(input(130_000, used: 0.5, free: 14), tickets: { [] }) == .none)
        #expect(small.step(input(133_000, used: 0.5, free: 14), tickets: { [] }) == .pause, "the machine comes first all the same")
    }

    /// It waits for a phone, a build on another machine, somebody's answer; or it hangs. From here that looks the same.
    @Test(arguments: [true, false]) func aQuietCommandOnlyGivesItsPlaceBack(guessed: Bool) {
        var g = JobGuard(me: 1, askedGb: 3, soft: guessed, startedMs: 0, stuckMinutes: 1)
        #expect(g.step(input(59_000, used: 2, cpu: 0), tickets: { [] }) == .none && g.askedGb == 3)
        #expect(!g.isQuiet)
        #expect(g.step(input(61_000, used: 1, cpu: 0), tickets: { [] }) == .idle && g.askedGb == 1.2 && g.isQuiet)
        #expect(g.step(input(62_000, used: 1, cpu: 0), tickets: { [] }) == .none && g.isQuiet)
        #expect(g.step(input(63_000, used: 2.5, cpu: 5), tickets: { [] }) == .share(3) && !g.isOver && !g.isQuiet, "at work again, within what its caller said")
        #expect(g.step(input(64_000, used: 3.5, cpu: 9), tickets: { [] }) == .share(3.5 * 1.2) && g.isOver == !guessed)
    }

    /// The lid is closed for half an hour, or somebody stops hog itself and lets it go on later.
    @Test func timeNobodyWatchedIsNotTimeItDidNothing() {
        var g = JobGuard(me: 1, askedGb: 3, startedMs: 0, stuckMinutes: 1)
        for ms in stride(from: 1000.0, through: 30_000, by: 1000) { #expect(g.step(input(ms, cpu: 0), tickets: { [] }) == .none) }
        #expect(g.step(input(1_830_000, cpu: 0.1), tickets: { [] }) == .none, "it has had no time to use the CPU")
        for ms in stride(from: 1_831_000.0, through: 1_854_000, by: 1000) { #expect(g.step(input(ms, cpu: 0.1), tickets: { [] }) == .none) }
        #expect(g.step(input(1_860_000, cpu: 0.1), tickets: { [] }) == .idle, "30 seconds before, 30 after")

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
                    let action = g.step(works ? outside(ms, used: 0.4, free: free, off: off) : input(ms, used: 0.4, cpu: 0, free: free), tickets: { [] })
                    #expect(action == .none || action == .idle, "\(action) with \(free) % free, works outside: \(works)")
                }
            }
        }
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
        #expect(g.step(outside(0, used: 3), tickets: { [] }) == .share(3 * 1.2))
        for ms in stride(from: 500.0, to: 5000, by: 500) { #expect(g.step(outside(ms, used: 3), tickets: { [] }) == .none) }
        #expect(g.step(outside(5000, used: 3, cancel: true), tickets: { [] }) == .stop(.cancelled), "a person may always stop it")
        #expect(g.step(outside(5250, used: 12), tickets: { [] }) == .pause, "nine gigabytes at once: nobody is served by a machine that goes down")
        for ms in stride(from: 5500.0, to: 6250, by: 250) { #expect(g.step(outside(ms, used: 12), tickets: { [] }) == .none) }
        #expect(g.step(outside(6250, used: 12), tickets: { [] }) == .resume, "for a moment, there is enough for that once more")
        for ms in stride(from: 6400.0, to: 9000, by: 100) { #expect(g.step(outside(ms, used: 12, free: nil), tickets: { [] }) == .none, "nor where nothing can be measured") }
        _ = g.step(outside(9000, used: 12), tickets: { [] })
        #expect(g.step(input(9100, used: 21), tickets: { [] }) == .pause, "done elsewhere: the usual rules")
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
        #expect(g.step(input(262_000, used: 3, cpu: 0), tickets: { [] }) == .idle)
    }

    @Test func looksMoreOftenWhenItMatters() {
        var g = JobGuard(me: 1, askedGb: 3, startedMs: 0)
        _ = g.step(input(100), tickets: { [] })
        #expect(g.nextDelayMs(at: 100) == 50, "just started")
        _ = g.step(input(10_000, free: 90), tickets: { [] })
        #expect(g.nextDelayMs(at: 10_000) == 250, "calm")
        _ = g.step(input(10_250, used: 2, free: 90), tickets: { [] })
        #expect(g.nextDelayMs(at: 10_250) == 50, "a gigabyte at once")
        // The less there is left the closer the looks: something that takes all it can is seen before a third of it is gone.
        var last = 250.0, ms = 11_000.0
        for free in [60.0, 50, 40, 30] {
            for _ in 0..<5 { ms += 500; _ = g.step(input(ms, used: 2, free: free), tickets: { [] }) }
            let next = g.nextDelayMs(at: ms)
            #expect(next < last && next / 1000 * JobGuard.fastestGb <= (free - limits.floorPct) / 100 * 16 / 3 + 1e-9, "\(free) %: \(next) ms")
            last = next
        }
        _ = g.step(input(30_000, used: 1, free: 22), tickets: { [] })
        #expect(g.nextDelayMs(at: 30_000) == 50, "the machine is near the brake")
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
            code = runner.watch(&me, command: request.command, request, .init(request, [], runner))
            done.signal()
        }
        #expect(done.wait(timeout: .now() + 5) == .success, "hog hung on a command that had already ended")
        #expect(code == 6)
    }

    /// It stood still while it wrote down that it runs, and somebody else has decided in the meantime without knowing: it takes that back, and looks once more.
    @Test func whoStandsStillWhileItWritesDoesNotGoIn() throws {
        let dir = NSTemporaryDirectory() + "hog-queue-test-\(UUID().uuidString)", store = TicketStore(directory: dir)
        defer { try? FileManager.default.removeItem(atPath: dir) }
        #expect(store.prepare())
        var runner = QueueRunner(store: store, policy: QueuePolicy(), probe: MachineProbe(["HOG_QUEUE_TEST": #"{"freePct":80,"cpuIdle":100,"tickMs":100}"#]), log: QueueLog(file: dir + "/log.jsonl"), lang: .en,
                                 environment: ["PATH": "/usr/bin:/bin"], say: { _ in })
        let other = getppid()
        for isOff in [false, true] {
            // What its ticket says, from one look to the next.
            let seen = OSAllocatedUnfairLock(initialState: [Ticket.State]()), entered = OSAllocatedUnfairLock(initialState: 0)
            let note: @Sendable () -> Void = {
                guard let state = store.all().first(where: { $0.id == getpid() })?.state else { return }
                seen.withLock { if $0.last != state { $0.append(state) } }
            }
            runner.afterEntering = {
                note()
                // The other one takes the lock, does not see that this one runs, and goes in.
                guard entered.withLock({ $0 += 1; return $0 }) == 1 else { return }
                QueueStoreTests.replaceLock(store)
                store.save(Ticket(id: other, state: .running, at: 1, ram: 9, alone: true, name: "other", since: TicketStore.nowMs(), by: "hog"))
            }
            if isOff { #expect(QueueControl(store: store).turnOff(minutes: 1)) }
            var me = Ticket(id: getpid(), at: TicketStore.nowMs(), ram: 9, name: "me", by: "hog")
            store.save(me)
            let request = RunRequest(command: ["true"]), start = Date()
            var waiting = QueueRunner.Waiting(request, [], runner)
            let code = runner.waitTurn(&me, request, folderOk: true, &waiting, wanted: {
                note()
                if entered.withLock({ $0 }) > 0 { store.drop(other) }
                return Date().timeIntervalSince(start) < 20
            })
            #expect(code == nil && me.state == .running && seen.withLock { $0 } == [.waiting, .running, .waiting, .running], "\(isOff): \(seen.withLock { $0 })")
            store.drop(getpid())
        }
    }

    /// Its simulator is not in its tree. What that holds is written into the ticket for as long as it is open, also while nothing works it.
    @Test func whatItsSimulatorHoldsIsInTheTicket() {
        let dir = NSTemporaryDirectory() + "hog-queue-test-\(UUID().uuidString)", store = TicketStore(directory: dir), done = DispatchSemaphore(value: 0)
        defer { try? FileManager.default.removeItem(atPath: dir) }
        #expect(store.prepare())
        let held = OSAllocatedUnfairLock(initialState: 2.0)
        Thread.detachNewThread {
            var runner = QueueRunner(store: store, policy: QueuePolicy(), probe: MachineProbe(["HOG_QUEUE_TEST": #"{"freePct":80,"tickMs":20}"#]),
                                     log: QueueLog(file: dir + "/log.jsonl"), lang: .en, environment: ["PATH": "/usr/bin:/bin"], say: { _ in })
            runner.simulatorsGb = { _ in held.withLock { $0 } }
            runner.simulatorsEveryMs = 100
            var me = Ticket(id: getpid(), state: .running, at: TicketStore.nowMs(), ram: 3, name: "test", by: "hog")
            me.asksCalm = true
            let request = RunRequest(command: ["/bin/sleep", "3"])
            _ = runner.watch(&me, command: request.command, request, .init(request, [], runner))
            done.signal()
        }
        func ticket() -> Ticket? { store.all().first }
        func eventually(_ ready: () -> Bool) -> Bool {
            let until = Date().addingTimeInterval(2.5)
            while Date() < until { if ready() { return true }; usleep(10_000) }
            return ready()
        }
        #expect(eventually { ticket()?.elsewhere == 2 }, "\(String(describing: ticket()))")
        held.withLock { $0 = 0 }
        #expect(eventually { ticket() != nil && ticket()?.elsewhere == nil }, "it was closed: \(String(describing: ticket()))")
        #expect(done.wait(timeout: .now() + 20) == .success)
    }

    @Test func delaysNeverTrap() {
        #expect(QueueRunner.delay(ms: .nan).tv_nsec == 250_000_000 && QueueRunner.delay(ms: .infinity).tv_nsec == 250_000_000)
        #expect(QueueRunner.delay(ms: -5).tv_nsec == 1_000_000 && QueueRunner.delay(ms: 1e12).tv_sec == 60)
    }
}

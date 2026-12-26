import Darwin
import Foundation
import Testing
import os
@testable import HogCore

/// Rules that are tried out where they are written (`Admission`, `Courtesy`, `QueuePolicy.limits`) have to be used where a command waits, runs and is watched. Each test here is about one such
/// place: without that line it fails. Fake numbers for the machine, a queue folder of its own, and only processes the test itself started. One at a time: some of them measure time.
@Suite(.serialized) struct WiringTests {
    /// Where a session was opened that works on its own (`policy`).
    static let own = ["/work/box/a"]

    final class Box {
        let dir = NSTemporaryDirectory() + "hog-wiring-test-\(UUID().uuidString)"
        var store: TicketStore { TicketStore(directory: dir + "/queue") }
        var machine: String { dir + "/machine.json" }
        var log: String { dir + "/log.jsonl" }

        init(freePct: Double = 80) throws {
            try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
            #expect(store.prepare())
            // Small commands are treated like big ones, and a pause gets a second and a half to help.
            try Data(#"{"freePct":\#(freePct),"tickMs":20,"brakeMs":100,"graceMs":1500,"worthGb":0}"#.utf8).write(to: URL(fileURLWithPath: machine), options: .atomic)
        }
        deinit { try? FileManager.default.removeItem(atPath: dir) }

        func runner(busy: Bool = true) -> QueueRunner { WiringTests.runner(store, machine, log, busy: busy) }
    }

    /// Somebody is at the machine all day, or never, whatever the clock says; what is opened under `/work/box` works on its own.
    static func policy(busy: Bool) -> QueuePolicy {
        var p = QueuePolicy()
        if busy { p.busyHours = .init(days: Array(0...6), ranges: [["00:00", "24:00"]]) }
        p.unattended = ["/work/box"]
        return p
    }

    static func runner(_ store: TicketStore, _ machine: String, _ log: String, busy: Bool = true) -> QueueRunner {
        QueueRunner(store: store, policy: policy(busy: busy), probe: MachineProbe(["HOG_QUEUE_TEST": machine]), log: QueueLog(file: log), lang: .en, environment: ["PATH": "/usr/bin:/bin"], say: { _ in })
    }

    static func request(ram: Double, rank: Int = 1) -> RunRequest {
        var r = RunRequest(command: ["/usr/bin/true"])
        (r.ramGb, r.rank) = (ram, rank)
        return r
    }

    /// A command that runs, watched inside this process as `hog run` watches its own. `rank`: what it was let in with; `folders`: where the sessions were opened that it is for.
    static func watch(_ box: Box, busy: Bool = true, id: Int32, rank: Int, folders: [String], ended: DispatchSemaphore, code: OSAllocatedUnfairLock<Int32?>) {
        let (store, machine, log) = (box.store, box.machine, box.log)
        Thread.detachNewThread {
            let runner = runner(store, machine, log, busy: busy), request = RunRequest(command: ["/bin/sleep", "30"])
            var me = Ticket(id: id, state: .running, rank: rank, at: TicketStore.nowMs(), ram: 1, name: "c\(id)", by: "hog")
            let result = runner.watch(&me, command: request.command, request, .init(request, folders, runner))
            code.withLock { $0 = result }
            ended.signal()
        }
    }

    func eventually(_ s: Double = 5, _ ready: () -> Bool) -> Bool {
        let until = Date().addingTimeInterval(s)
        while Date() < until { if ready() { return true }; usleep(10_000) }
        return ready()
    }

    // MARK: what runs

    /// Somebody sits down at the machine while a command of a session runs that works on its own, or gets up. Its rank follows the hour: it is the first to give way only while somebody is there.
    @Test(arguments: [true, false]) func theRankOfWhatRunsFollowsWhoIsAtTheMachine(busy: Bool) throws {
        let box = try Box(), ended = DispatchSemaphore(value: 0), code = OSAllocatedUnfairLock<Int32?>(initialState: nil)
        let (before, after) = busy ? (1, 1 + Courtesy.behind) : (1 + Courtesy.behind, 1)
        Self.watch(box, busy: busy, id: getpid(), rank: before, folders: Self.own, ended: ended, code: code)
        #expect(eventually { box.store.all().first?.rank == after }, "\(String(describing: box.store.all().first))")
        box.store.askCancel(getpid())
        #expect(ended.wait(timeout: .now() + 15) == .success)
    }

    /// 17 % of the memory are free: under the brake of the hour (20), above that of any other hour (15). One of theirs gives way, as it is there to. The person's own command does not stand still for
    /// it: what is written down about pauses names theirs and nothing else.
    @Test func whatGoesFirstRunsOnWhereTheirsGivesWay() throws {
        // That low from the first look on: a level that falls to it at once would pause everything for a moment, whatever its brake.
        let box = try Box(freePct: 17), mine = getpid(), theirs = getppid()
        let ended = [DispatchSemaphore(value: 0), DispatchSemaphore(value: 0)]
        let codes = [OSAllocatedUnfairLock<Int32?>(initialState: nil), OSAllocatedUnfairLock<Int32?>(initialState: nil)]
        Self.watch(box, id: mine, rank: 1, folders: [], ended: ended[0], code: codes[0])
        Self.watch(box, id: theirs, rank: 1 + Courtesy.behind, folders: Self.own, ended: ended[1], code: codes[1])
        #expect(ended[1].wait(timeout: .now() + 20) == .success && codes[1].withLock { $0 } == QueueCode.stopped, "theirs was paused, and stopped when that did not help")
        QueueLog(file: box.log).flush()
        let paused = ((try? String(contentsOfFile: box.log, encoding: .utf8)) ?? "").split(separator: "\n").filter { $0.contains(#""event":"pause""#) }
        #expect(paused.count == 1 && paused.first?.contains(#""id":\#(theirs),"#) == true, "\(paused)")
        #expect(box.store.all().first { $0.id == mine }?.isFrozen == false)
        box.store.askCancel(mine)
        #expect(ended[0].wait(timeout: .now() + 15) == .success)
    }

    // MARK: what the keeper watches

    /// A command of such a session that the keeper looks after, found when nobody was at the machine. Somebody sits down: from the next look on it gives way before everybody else's. They get up: as before.
    @Test func whatTheKeeperWatchesChangesRankWithTheHourToo() throws {
        let box = try KeeperTests.Box(), pid = try box.start("/bin/sleep", ["30"])
        box.store.save(Ticket(id: pid, state: .running, rank: 2, at: 1, ram: 2, name: "server", since: 1, soft: true, by: TicketStore.heir, root: ProcessMark(living: pid)))
        var k = box.keeper(), clock = 1000.0
        (k.policy, k.folders) = (Self.policy(busy: true), { _ in Self.own })
        // Looks until the ticket says so: an answer of macOS that comes late is used at the next look.
        func rank(becomes rank: Int) -> Bool {
            for _ in 0..<40 {
                _ = k.look(at: clock)
                clock += 150
                if eventually(0.1, { box.store.all().first?.rank == rank }) { return true }
            }
            return false
        }
        #expect(rank(becomes: 2 + Courtesy.behind), "somebody sat down: \(String(describing: box.store.all().first))")
        k.policy = Self.policy(busy: false)
        #expect(rank(becomes: 2), "and got up again: \(String(describing: box.store.all().first))")
    }

    /// The same 17 % where the keeper watches: of two commands it looks after the session's own stands still, and everybody else's runs on.
    @Test func whatTheKeeperWatchesForEverybodyElseRunsOnWhereTheirsGivesWay() throws {
        let box = try KeeperTests.Box(), own = try box.start("/bin/sleep", ["30"]), other = try box.start("/bin/sleep", ["30"]), stands = KeeperTests().isStopped
        try box.setMachine(17)
        for (pid, rank) in [(own, 2 + Courtesy.behind), (other, 2)] {
            box.store.save(Ticket(id: pid, state: .running, rank: rank, at: 1, ram: 2, name: "server", since: 1, soft: true, by: TicketStore.heir, root: ProcessMark(living: pid)))
        }
        var k = box.keeper(), clock = 1000.0, paused = false
        (k.policy, k.folders) = (Self.policy(busy: true), { $0 == own ? Self.own : [] })
        func look() { _ = k.look(at: clock); clock += 150 }
        for _ in 0..<40 where !paused { look(); paused = eventually(0.1) { stands(own) } }
        #expect(paused, "17 % is under the brake of the hour")
        // Fifteen times as long as it takes the next one in line to be paused.
        for _ in 0..<10 { look(); usleep(20_000) }
        #expect(!stands(other) && box.store.all().first { $0.id == other }?.isFrozen == false, "\(box.store.all())")
    }

    // MARK: what waits

    /// A session put it first while it waited (`QueueControl.Ask.ahead`). That is a place in the line and no more: once it runs it is one of theirs again, and gives way with them, before everybody else's.
    @Test func whatASessionPutFirstIsOneOfTheirsAgainOnceItRuns() throws {
        let box = try Box(), runner = box.runner(), request = Self.request(ram: 1)
        var waiting = QueueRunner.Waiting(request, Self.own, runner)
        var me = try #require(runner.ticket(request, waiting))
        // The queue's share is 4 GB while somebody is there, and another command holds all of it.
        box.store.save(Ticket(id: getppid(), state: .running, at: 1, ram: 4, name: "theirs", since: TicketStore.nowMs(), used: 4, by: "hog"))
        box.store.save(me)
        #expect(box.store.setFlag(QueueControl.Ask.ahead.rawValue, me.id))
        guard case .again = runner.look(&me, request, folderOk: true, &waiting) else { Issue.record("it did not wait: \(me)"); return }
        #expect(me.rank < 0 && me.lineOnly == true && me.state == .waiting, "\(me)")
        box.store.drop(getppid())
        guard case .go = runner.look(&me, request, folderOk: true, &waiting) else { Issue.record("no turn: \(me.why ?? "")"); return }
        #expect(me.rank == 1 + Courtesy.behind && me.lineOnly == nil, "\(me)")
        let written = box.store.all().first
        #expect(written?.state == .running && written?.rank == 1 + Courtesy.behind && written?.lineOnly == nil, "what the others read: \(String(describing: written))")
    }

    /// Three minutes later that is over: it goes back to where it was, and stands in front of nobody for it any more.
    @Test func whatASessionPutFirstGoesBackAfterThreeMinutes() throws {
        let box = try Box(freePct: 21), runner = box.runner(), request = Self.request(ram: 4), now = TicketStore.nowMs()
        func looked(afterS s: Double) throws -> Ticket {
            var waiting = QueueRunner.Waiting(request, Self.own, runner)
            var me = try #require(runner.ticket(request, waiting))
            (me.rank, me.lineOnly, me.front) = (Admission.rank(firstAt: now - s * 1000, bySession: true), true, now - s * 1000)
            _ = runner.look(&me, request, folderOk: true, &waiting)
            #expect(me.state == .waiting)
            return me
        }
        let (early, late) = (try looked(afterS: 60), try looked(afterS: 200))
        #expect(early.rank < 0 && early.lineOnly == true, "\(early)")
        #expect(late.rank == 1 + Courtesy.behind && late.lineOnly == nil && (late.front ?? now) >= now, "\(late)")
    }

    /// The person pressed "first", and then a session says the same of it. What the person said stands: it still needs nothing but the memory that is there, and it is first for good, not for three minutes.
    @Test func whatAPersonPutFirstIsNotTakenBackByASession() throws {
        // 30 % are kept back, 21 are free: it waits, whoever put it first.
        let box = try Box(freePct: 21), runner = box.runner(), request = Self.request(ram: 4)
        var waiting = QueueRunner.Waiting(request, Self.own, runner)
        var me = try #require(runner.ticket(request, waiting))
        box.store.save(me)
        #expect(box.store.setFlag(QueueControl.Ask.first.rawValue, me.id))
        _ = runner.look(&me, request, folderOk: true, &waiting)
        let pressed = me.rank
        #expect(pressed < 0 && me.lineOnly == nil && me.state == .waiting, "\(me)")
        #expect(box.store.setFlag(QueueControl.Ask.ahead.rawValue, me.id))
        _ = runner.look(&me, request, folderOk: true, &waiting)
        #expect(me.rank == pressed && me.lineOnly == nil && me.state == .waiting, "\(me)")
        #expect(access(box.store.flagFile(QueueControl.Ask.ahead.rawValue, me.id), F_OK) != 0, "heard once, not asked again at every look")
    }

    /// It was told to let others go first (`--yield`), and has done so for a quarter of an hour: from then on it stands in line like any other. Time the machine slept is no waiting.
    @Test func whoLetsOthersGoFirstStandsInLineLikeAnyOtherAfterAQuarterOfAnHour() throws {
        // 20 % are kept back, 21 are free: it waits.
        let box = try Box(freePct: 21), runner = box.runner(busy: false), request = Self.request(ram: 4, rank: 2)
        func rank(afterMinutes waited: Double, asleep: Double = 0) throws -> Int {
            var waiting = QueueRunner.Waiting(request, [], runner)
            var me = try #require(runner.ticket(request, waiting))
            me.at -= waited * 60_000
            waiting.away = asleep * 60_000
            _ = runner.look(&me, request, folderOk: true, &waiting)
            #expect(me.state == .waiting)
            return me.rank
        }
        let (early, late, slept) = (try rank(afterMinutes: 14), try rank(afterMinutes: 16), try rank(afterMinutes: 16, asleep: 5))
        #expect(early == 2 && late == 1)
        #expect(slept == 2, "of those sixteen minutes it waited eleven")
    }

    /// One of theirs has had its turn and did not get in. When that was stays in its ticket after the turn is over (`Ticket.dueAt`): the next turn is for one that has had none, not for the same one again.
    @Test func whoHasHadItsTurnLeavesTheNextToOneThatHasNot() throws {
        let box = try Box(freePct: 21), runner = box.runner(), request = Self.request(ram: 4), now = TicketStore.nowMs()
        var waiting = QueueRunner.Waiting(request, Self.own, runner), fresh = waiting
        var had = try #require(runner.ticket(request, waiting)), none = had
        (had.at, had.dueAt) = (now - 20 * 60_000, now - 4 * 60_000)
        (none.id, none.at) = (getppid(), now - 10 * 60_000)
        for t in [had, none] { box.store.save(t) }
        // Nobody of them has got in for eleven minutes.
        box.store.save(Courtesy.Head(since: now - 11 * 60_000, beat: now))
        _ = runner.look(&had, request, folderOk: true, &waiting)
        #expect(had.dueAt == now - 4 * 60_000 && had.rank == 1 + Courtesy.behind && had.lineOnly == nil, "\(had)")
        _ = runner.look(&none, request, folderOk: true, &fresh)
        #expect(none.rank == 1 && none.lineOnly == true, "its turn: \(none)")
    }

    /// A person's command stands behind one of theirs whose turn has come. It hears why: otherwise that looks like a queue that has forgotten who goes first.
    @Test func whoWaitsBehindOneWhoseTurnHasComeHearsWhy() throws {
        let box = try Box(), runner = box.runner(), request = Self.request(ram: 1)
        func why(lineOnly: Bool?) throws -> String? {
            var theirs = Ticket(id: getppid(), rank: 1, at: TicketStore.nowMs() - 700_000, ram: 1, name: "theirs", by: "hog")
            theirs.lineOnly = lineOnly
            box.store.save(theirs)
            var waiting = QueueRunner.Waiting(request, [], runner)
            var me = try #require(runner.ticket(request, waiting))
            _ = runner.look(&me, request, folderOk: true, &waiting)
            return me.why
        }
        let (behindATurn, behindAnother) = (try why(lineOnly: true), try why(lineOnly: nil))
        #expect(behindATurn == "behind 1 other command (one has let others go first for 10 minutes: what is freed is kept for it, 3 minutes at most)")
        #expect(behindAnother == "behind 1 other command")
    }

    // MARK: what the session and the person are told

    /// Somebody is at the machine, and there is less room than hog guesses that their command needs, but enough to go in with (`Admission.instead`). The gate does not send it to the background and
    /// say that it waits: it will not. 30 % are kept back, so 40 % free leave 1.6 GB, and 35 leave 0.8.
    @Test func whoGoesInWithWhatThereIsIsNotToldThatItWaits() throws {
        let box = try GateTests.Box()
        func entry(freePct: Double, session folder: String, away: Bool = false) throws -> GateAnswer.Entry {
            var gate = box.gate(freePct: freePct)
            (gate.policy, gate.folders) = (Self.policy(busy: true), { [folder] })
            let answer = gate.answer(GateCall(command: "yarn test", cwd: "/", input: ["command": "yarn test", "run_in_background": away]))
            guard case .enter(let e) = answer else { throw GateTests.Unexpected(answer: answer) }
            return e
        }
        let goes = try entry(freePct: 40, session: "/work/app"), stoodFor = try entry(freePct: 40, session: Self.own[0]), theirs = try entry(freePct: 40, session: Self.own[0], away: true), tooLittle = try entry(freePct: 35, session: "/work/app")
        #expect(theirs.background && theirs.context != nil, "there is not room for all that hog guesses, and whoever stands behind hears that it waits")
        #expect(!goes.background && goes.context == nil && !stoodFor.background && stoodFor.context == nil, "\(goes), and a session that works on its own and does nothing else until it has the result: \(stoodFor)")
        #expect(tooLittle.background && tooLittle.context != nil, "with less than a gigabyte no guess goes in")
    }

    /// What a session put first is not what the person asked for: the menu does not say "you put this one first", and still offers them to do so.
    @Test func whatASessionPutFirstIsStillForThePersonToPutFirst() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000), ms = now.timeIntervalSince1970 * 1000
        func shown(bySession: Bool) throws -> QueueOverview.Command {
            var t = Ticket(id: 7, rank: Admission.rank(firstAt: ms - 1000, bySession: bySession), at: ms - 60_000, ram: 2, name: "swift test")
            t.lineOnly = bySession ? true : nil
            return try #require(QueueOverview.make(tickets: [t], machine: MachineState(totalGb: 16, freePct: 21), policy: QueuePolicy(), at: now, lang: .en).waiting.first)
        }
        let (theirs, mine) = (try shown(bySession: true), try shown(bySession: false))
        #expect(!theirs.isWanted && QueueButton.all(for: theirs).map(\.ask) == [.cancel, .first])
        #expect(mine.isWanted && QueueButton.all(for: mine).map(\.ask) == [.cancel], "said already")
    }

    // MARK: on time

    /// The thread that watches a command is one of those macOS runs on time (`OnTime`), from before its first look. Whoever asked for the command is not.
    @Test func whoeverWatchesACommandIsOnTimeFromTheFirstLook() throws {
        let box = try Box(), (store, machine, log) = (box.store, box.machine, box.log)
        let ended = DispatchSemaphore(value: 0), isOn = OSAllocatedUnfairLock<Bool?>(initialState: nil)
        Thread.detachNewThread {
            var runner = Self.runner(store, machine, log)
            runner.afterSpawn = { isOn.withLock { $0 = OnTime.isOn } }
            let request = RunRequest(command: ["/usr/bin/true"])
            var me = Ticket(id: getpid(), state: .running, at: TicketStore.nowMs(), ram: 1, name: "true", by: "hog")
            _ = runner.watch(&me, command: request.command, request, .init(request, [], runner))
            ended.signal()
        }
        #expect(ended.wait(timeout: .now() + 15) == .success)
        #expect(isOn.withLock { $0 } == true && !OnTime.isOn)
    }

    /// The keeper stops a command on a thread of its own (`Keeper.Ending`), while it goes on watching the others. That thread ends what is taking the machine down: it does not wait behind everything else either.
    @Test func whoeverStopsACommandForTheKeeperIsOnTime() {
        let isOn = OSAllocatedUnfairLock<Bool?>(initialState: nil)
        let ending = Keeper.Ending { isOn.withLock { $0 = OnTime.isOn } }
        ending.wait(until: .now() + 10)
        #expect(ending.isOver && isOn.withLock { $0 } == true)
    }
}

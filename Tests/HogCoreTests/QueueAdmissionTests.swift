import Foundation
import Testing
@testable import HogCore

/// Run queue: who gets in, who waits, who gives way. Pure rules, fake numbers only.
@Suite struct QueueAdmissionTests {
    func ticket(_ id: Int32, _ change: (inout Ticket) -> Void = { _ in }) -> Ticket {
        var t = Ticket(id: id, at: Double(id), ram: 3, name: "job-\(id)")
        change(&t)
        return t
    }

    func machine(free: Double? = 80, pressure: Int? = 1, cpuIdle: Double? = 100, disk: Double? = 100) -> MachineState {
        MachineState(totalGb: 16, freePct: free, pressure: pressure, cpuIdlePct: cpuIdle, diskFreeGb: disk)
    }

    func verdict(_ me: Ticket, _ all: [Ticket], _ m: MachineState? = nil, busy: Bool = false) -> String {
        let p = QueuePolicy()
        return Admission.decide(me, among: all, machine: m ?? machine(), policy: p, mode: busy ? .busy : .idle, limits: busy ? p.busy : p.idle)?.kind ?? "go"
    }

    @Test func busyHoursFollowThePolicy() throws {
        var p = QueuePolicy()
        p.busyHours = .init(days: [1, 2, 3, 4, 5], ranges: [["08:00", "11:15"], ["12:30", "18:00"]])
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = try #require(TimeZone(identifier: "UTC"))
        func mode(_ s: String) throws -> QueuePolicy.Mode { p.mode(at: try #require(ISO8601DateFormatter().date(from: s + ":00Z")), calendar: utc).mode }
        #expect(try mode("2026-10-22T09:00") == .busy)
        #expect(try mode("2026-10-22T11:15") == .idle)
        #expect(try mode("2026-10-22T12:29") == .idle)
        #expect(try mode("2026-10-22T17:59") == .busy)
        #expect(try mode("2026-10-22T18:00") == .idle)
        #expect(try mode("2026-10-24T10:00") == .idle, "Saturday")
        #expect(QueuePolicy().mode(at: Date()).mode == .idle, "no busy hours given")
    }

    @Test func brakeIsNeverBelowTheLevelAMachineDiedAt() {
        var p = QueuePolicy()
        p.idle.brakePct = 5
        #expect(p.mode(at: Date()).limits.brakePct == QueuePolicy.lowestBrakePct)
    }

    @Test func firstComeFirstServedUrgentAheadYieldingLast() {
        let all = [ticket(5), ticket(3), ticket(9) { $0.rank = 0 }, ticket(1) { $0.rank = 2 }]
        #expect(Admission.waiting(all).map(\.id) == [9, 3, 5, 1])
        #expect(verdict(all[2], all) == "go")
        #expect(verdict(all[0], all) == "behind2")
    }

    @Test func entersOnlyWhenRoomIsLeftAfterWhatOthersStillMayUse() {
        let me = ticket(10)
        #expect(verdict(me, [me]) == "go")
        // 6.4 GB free, 3.2 kept: 3 fit. The other one asked for 4 and uses 1, so 3 more are spoken for.
        var other = ticket(2) { $0.state = .running; $0.ram = 4; $0.used = 1 }
        #expect(verdict(me, [me], machine(free: 40)) == "go")
        #expect(verdict(me, [me, other], machine(free: 40)) == "room")
        #expect(abs(Admission.roomGb([me, other], totalGb: 16, freePct: 40, limits: QueuePolicy().idle) - 0.2) < 1e-9)
        other.used = 4
        #expect(verdict(me, [me, other], machine(free: 40)) == "go", "all it asked for is already in the measured free memory")
    }

    /// The required case: a program outside the queue eats memory, so the measured free level drops and the next command waits.
    @Test func memoryUsedOutsideTheQueueMakesCommandsWait() {
        let me = ticket(10)
        #expect(verdict(me, [me], machine(free: 60)) == "go")
        #expect(verdict(me, [me], machine(free: 35)) == "room", "no other ticket exists: only the machine changed")
    }

    @Test func lessIsAllowedWhileSomeoneIsAtTheMachine() {
        let me = ticket(10)
        let other = ticket(2) { $0.state = .running; $0.used = 3 }
        #expect(verdict(me, [me, other]) == "go")
        #expect(verdict(me, [me, other], busy: true) == "budget", "3 + 3 GB passes 4 GB")
        #expect(verdict(me, [me, ticket(2) { $0.state = .running; $0.ram = 1; $0.used = 1 }], busy: true) == "go")
        #expect(verdict(me, [me], machine(free: 45)) == "go")
        #expect(verdict(me, [me], machine(free: 45), busy: true) == "room")
    }

    /// Ctrl-Z in the terminal of a paused `hog run`: nobody waits for that person to come back.
    @Test func aPausedCommandWhoseWatcherStandsStillKeepsNobodyOut() {
        let now = TicketStore.nowMs(), me = ticket(10)
        let paused = ticket(2) { $0.state = .running; $0.ram = 1; $0.used = 1; $0.frozen = true; $0.beat = now - 1000 }
        #expect(verdict(me, [me, paused]) == "paused")
        #expect(verdict(me, [me, ticket(2) { $0 = paused; $0.beat = now - 25_000 }]) == "go")
        #expect(verdict(me, [me, ticket(2) { $0 = paused; $0.beat = now - 25_000 }], machine(free: 35)) == "room", "what it holds is still counted")
    }

    @Test func pressureDiskAndCPU() {
        let me = ticket(10)
        let other = ticket(2) { $0.state = .running; $0.ram = 1; $0.used = 1 }
        #expect(verdict(me, [me], machine(pressure: 2)) == "pressure")
        #expect(verdict(me, [me], machine(disk: 3)) == "disk")
        #expect(verdict(me, [me], machine(cpuIdle: 5)) == "go", "the only command does not wait for the CPU")
        #expect(verdict(me, [me, other], machine(cpuIdle: 5)) == "cpu")
    }

    /// At night all that runs here has stepped back already, and one more may use what is left. An urgent one gets its part from the others, whatever the hour.
    @Test func theCPUKeepsFewerOutAtNightAndNeverAnUrgentOne() {
        let other = ticket(2) { $0.state = .running; $0.ram = 1; $0.used = 1 }, me = ticket(10), urgent = ticket(11) { $0.rank = 0 }
        for (idle, atNight, byDay) in [(5.0, "cpu", "cpu"), (12, "go", "cpu"), (30, "go", "go")] {
            #expect(verdict(me, [me, other], machine(cpuIdle: idle)) == atNight && verdict(me, [me, other], machine(cpuIdle: idle), busy: true) == byDay, "\(idle) % idle")
            #expect(verdict(urgent, [urgent, other], machine(cpuIdle: idle), busy: true) == "go")
        }
        #expect(verdict(urgent, [urgent, other], machine(free: 25, cpuIdle: 5)) == "room", "memory is another matter")
        #expect([(QueuePolicy.Mode.idle, 1), (.idle, 0), (.busy, 2), (.busy, -1)].map { QueuePolicy.niceness($0, rank: $1) } == [10, 5, 15, 10])
    }

    @Test func unmeasuredMemoryMeansOneAtATimeNeverStuck() {
        let me = ticket(10)
        #expect(verdict(me, [me], machine(free: nil)) == "go")
        #expect(verdict(me, [me, ticket(2) { $0.state = .running; $0.ram = 1 }], machine(free: nil)) == "unmeasured")
    }

    @Test func aloneMeansAlone() {
        let other = ticket(2) { $0.state = .running; $0.ram = 1 }
        let me = ticket(10) { $0.alone = true }
        #expect(verdict(me, [me, other]) == "solo")
        #expect(verdict(me, [me]) == "go")
        let next = ticket(11) { $0.ram = 1 }
        #expect(verdict(next, [next, ticket(10) { $0.alone = true; $0.state = .running }]) == "solo")
    }

    @Test func aPausedCommandGoesBeforeNewOnes() {
        let me = ticket(10) { $0.ram = 0.5 }
        #expect(verdict(me, [me, ticket(2) { $0.state = .running; $0.ram = 1; $0.frozen = true }]) == "paused")
    }

    @Test func lowestRankThenLastInGivesWay() {
        let a = ticket(1) { $0.state = .running; $0.since = 10 }, b = ticket(2) { $0.state = .running; $0.since = 20 }
        let c = ticket(3) { $0.state = .running; $0.since = 5; $0.rank = 2 }
        #expect(Admission.givingWay([a, b, ticket(4)]).map(\.id) == [2, 1])
        #expect(Admission.givingWay([a, b, c]).map(\.id) == [3, 2, 1])
        #expect(Admission.givingWay([ticket(4)]).isEmpty)
    }

    @Test func policyFileOverridesOnlyWhatItNames() throws {
        let given = QueuePolicy.load(environment: ["HOG_QUEUE_POLICY": #"{"defaultRamGb": 2, "busyHours": {"days": [1], "ranges": [["08:00", "09:00"]]}}"#], home: "/nonexistent")
        #expect(given.warning == nil && given.policy.defaultRamGb == 2 && given.policy.busyHours.days == [1] && given.policy.minDiskGb == 8)
        // Limits written down before there was one for the CPU: then the general one counts.
        let old = QueuePolicy.load(environment: ["HOG_QUEUE_POLICY": #"{"cpuIdlePct": 30, "idle": {"budgetPct": 60, "keepFreePct": 20, "brakePct": 15}, "busy": {"budgetPct": 25, "keepFreePct": 30, "brakePct": 20, "cpuIdlePct": 40}}"#], home: "/nonexistent")
        #expect(old.warning == nil && old.policy.cpuIdlePct == 30 && old.policy.idle.cpuIdlePct == nil && old.policy.busy.cpuIdlePct == 40)
        #expect(QueuePolicy.load(environment: ["HOG_QUEUE_POLICY": "{oops"], home: "/nonexistent").warning != nil)
        #expect(QueuePolicy.load(environment: ["HOG_QUEUE_POLICY": "/nonexistent/x.json"], home: "/nonexistent").warning != nil)
        #expect(QueuePolicy.load(environment: [:], home: "/nonexistent") == (QueuePolicy(), nil))
    }

    @Test func textsInBothLanguages() {
        #expect(WaitReason.room(asked: 3, room: 0.5, free: 5, kept: 3.2).text(.vi) == "cần 3,0 GB, máy chỉ còn cho thêm được 0,5 GB (trống 5,0 GB, chừa 3,2 GB cho máy)")
        #expect(WaitReason.behind(2).text(.en) == "behind 2 other commands")
        #expect(QueueText.span(ms: 185_000, .vi) == "3p05s" && QueueText.span(ms: 7_800_000, .en) == "2h10m" && QueueText.span(ms: .nan, .en) == "0s")
    }
}

private func == (a: (policy: QueuePolicy, warning: String?), b: (QueuePolicy, String?)) -> Bool { a.policy == b.0 && a.warning == b.1 }

@Suite struct QueueThroughputTests {
    /// `ago` seconds in the line or running, seen from `now`.
    private func t(_ id: Int32, ago: Double, ram: Double, running: Bool = false, peak: Double? = nil, rank: Int = 1, by: String = "hog", alone: Bool = false) -> Ticket {
        Ticket(id: id, state: running ? .running : .waiting, rank: rank, at: 1e9 - ago * 1000, ram: ram, alone: alone, name: "c\(id)", since: running ? 1e9 - ago * 1000 : nil, used: peak, peak: peak, by: by)
    }
    private func ask(_ me: Ticket, _ all: [Ticket], free: Double = 80) -> WaitReason? {
        Admission.decide(me, among: all, machine: MachineState(totalGb: 16, freePct: free, pressure: 1), policy: QueuePolicy(), mode: .idle, limits: QueuePolicy().idle, now: 1e9)
    }

    @Test func aCommandThatAskedForTooMuchGivesBackWhatItDoesNotUse() {
        let greedy = t(1, ago: 600, ram: 8, running: true, peak: 1), me = t(2, ago: 1, ram: 4)
        #expect(ask(me, [greedy, me]) == nil, "8 asked for, 1 used for ten minutes")
        let fresh = t(1, ago: 30, ram: 8, running: true, peak: 1)
        #expect(ask(me, [fresh, me])?.kind == "budget", "it may still be starting")
        let other = t(1, ago: 600, ram: 8, running: true, peak: 1, by: "js")
        #expect(ask(me, [other, me])?.kind == "budget", "a tool that cannot pause keeps its whole share")
        #expect(abs(t(1, ago: 600, ram: 4, running: true, peak: 3.5).reservedGb(now: 1e9) - 4) < 1e-9, "never more than it asked for")
        #expect(abs(t(1, ago: 600, ram: 8, running: true, peak: 2).reservedGb(now: 1e9) - 2.6) < 1e-9)
    }

    @Test func smallOnesPassABigOneThatCannotStartButNotForEver() {
        let running = t(1, ago: 30, ram: 6, running: true, peak: 6), small = t(3, ago: 1, ram: 2)
        let big = t(2, ago: 60, ram: 5)
        #expect(ask(big, [running, big, small])?.kind == "budget")
        #expect(ask(small, [running, big, small]) == nil, "5 GB cannot start next to 6, 2 GB can")
        var starving = big
        starving.front = 1e9 - 200_000
        #expect(ask(small, [running, starving, small]) == .behind(1), "first for three minutes: nobody passes any more")
        #expect(ask(small, [running, t(2, ago: 200, ram: 5), small]) == .behind(1), "a tool that does not say since when it is first")
        var justFirst = t(2, ago: 900, ram: 5)
        justFirst.front = 1e9 - 1000
        #expect(ask(small, [running, justFirst, small]) == nil, "it waited long, but has only just become the first")
        let ready = t(2, ago: 60, ram: 3)
        #expect(ask(small, [running, ready, small]) == .behind(1), "one that can start goes first")
        let wanted = t(2, ago: 1, ram: 5, rank: -1)
        #expect(ask(small, [running, wanted, small]) == .behind(1), "a person put it first")
        let solo = t(2, ago: 60, ram: 1, alone: true)
        #expect(ask(small, [running, solo, small]) == nil)
        var held = t(4, ago: 30, ram: 1, running: true, peak: 1)
        held.firm = true
        #expect(Admission.givingWay([running, held]).map(\.id) == [1, 4], "it is changing something elsewhere, so it is the last one though it came in last")
        held.used = 0.2
        #expect(Admission.givingWay([running, held]).map(\.id) == [1], "nothing to gain")
        #expect(ask(small, [running, t(2, ago: 200, ram: 1, alone: true), small]) == .behind(1), "one that wants to run alone gets its turn too")
    }

    /// 45 % of 16 GB free, 20 % kept back: 4 GB to give out, and apps hold the rest.
    @Test func aCommandTheMachineHasNoRoomForDoesNotHoldTheLine() {
        let small = t(3, ago: 1, ram: 0.5), next = t(4, ago: 100, ram: 4.5)
        var huge = t(2, ago: 900, ram: 8)
        huge.front = 1e9 - 200_000
        #expect(ask(huge, [huge, small], free: 45)?.kind == "room")
        #expect(ask(small, [huge, small], free: 45) == nil, "nothing runs that could give memory back")
        #expect(ask(small, [t(1, ago: 60, ram: 5, running: true, peak: 4), huge, small], free: 45) == .behind(1), "4 to give out and 4 in use: once that ends it gets in")
        #expect(ask(small, [t(1, ago: 60, ram: 5, running: true, peak: 3), huge, small], free: 45) == nil)
        let server = t(1, ago: 3000, ram: 5, running: true, peak: 4, by: TicketStore.heir)
        #expect(ask(small, [server, huge, small], free: 45) == nil, "a server is not going to end")
        #expect(Admission.first([huge, next, small], machine: machine(45), limits: QueuePolicy().idle, now: 1e9)?.id == 3, "neither 8 nor 4.5 is ever going to be there")
        #expect(Admission.first([huge, next, small], machine: machine(80), limits: QueuePolicy().idle, now: 1e9)?.id == 2)
    }

    @Test func holdingTheLineIsForAWhileOnly() {
        let minutes = stride(from: 0.5, to: 60, by: 1).filter { Admission.holdsTheLine(afterMs: $0 * 60_000) }
        #expect(minutes == Array(stride(from: 3.5, to: 8, by: 1)) + Array(stride(from: 11.5, to: 21, by: 1)) + Array(stride(from: 24.5, to: 44, by: 1)) + Array(stride(from: 47.5, to: 60, by: 1)))
        for ms in [-1.0, 0, .nan, 1e12, 1e18] { _ = Admission.holdsTheLine(afterMs: ms) }
    }

    /// From the first night: one that asked for 4 GB was first in line for half an hour. Each time there was nearly room for it an urgent one came and took it, and twenty small ones
    /// stood behind it with 60 % of the machine free.
    @Test func whoNeverGetsInDoesNotKeepEverybodyOut() {
        struct Job { var ticket: Ticket; let uses: Double, lasts: Double }
        func job(_ id: Int32, at: Double, ram: Double, uses: Double, lasts: Double, rank: Int = 1) -> Job {
            Job(ticket: Ticket(id: id, rank: rank, at: at, ram: ram, name: "c\(id)", by: "hog"), uses: uses, lasts: lasts)
        }
        // An hour of urgent ones, each there before the last one is gone; something that stays open; the big one, and ten small ones that come when it has just begun to hold the line.
        var jobs = [job(1, at: 0, ram: 1.7, uses: 0.5, lasts: 1e9), job(2, at: 1000, ram: 5.5, uses: 2, lasts: 120_000)]
        jobs += (0..<10).map { job(10 + $0, at: 200_000 + Double($0) * 1000, ram: 1, uses: 0.7, lasts: 60_000) }
        jobs += (0..<72).map { job(100 + $0, at: Double($0) * 50_000, ram: 3, uses: 1, lasts: 70_000, rank: 0) }
        var now = 1.0, started: [Int32: Double] = [:]
        while now < 5_400_000 {
            jobs.removeAll { j in j.ticket.since.map { now - $0 >= j.lasts } ?? false }
            let held = jobs.filter { $0.ticket.state == .running }.reduce(0) { $0 + $1.uses }
            let machine = MachineState(totalGb: 16, freePct: 75 - held / 16 * 100, pressure: 1, cpuIdlePct: 100, diskFreeGb: 100)
            for n in jobs.indices where jobs[n].ticket.state == .waiting && jobs[n].ticket.at <= now {
                let all = jobs.map(\.ticket).filter { $0.at <= now }
                if Admission.decide(jobs[n].ticket, among: all, machine: machine, policy: QueuePolicy(), mode: .idle, limits: QueuePolicy().idle, now: now) == nil {
                    (jobs[n].ticket.state, jobs[n].ticket.since, jobs[n].ticket.used, jobs[n].ticket.peak) = (.running, now, jobs[n].uses, jobs[n].uses)
                    started[jobs[n].ticket.id] = now / 60_000
                } else if jobs[n].ticket.front == nil, Admission.waiting(all).first?.id == jobs[n].ticket.id || Admission.first(all, machine: machine, limits: QueuePolicy().idle, now: now)?.id == jobs[n].ticket.id {
                    jobs[n].ticket.front = now
                }
            }
            now += 2000
        }
        let small = (10..<20).compactMap { started[Int32($0)] }
        #expect(small.count == 10 && (small.min() ?? 0) > 7 && (small.max() ?? 99) < 25, "minutes until the small ones got in: \(small)")
        #expect(started.keys.filter { $0 >= 100 }.count == 72, "the urgent ones are not held up by it")
        #expect((started[2] ?? 99) < 75, "and when the last urgent one is through the big one gets in: \(started[2] ?? .nan)")
    }

    /// 5.5 GB asked for, 5.2 to give, and what keeps the rest may run for hours.
    @Test func aHairIsNoReasonToHoldTheLine() {
        var session = t(1, ago: 2640, ram: 2, running: true, peak: 1.1), big = t(2, ago: 90, ram: 5.5)
        session.used = 0.4
        #expect(ask(big, [session, big], free: 59)?.kind == "room")
        big.front = 1e9 - 59_000
        #expect(ask(big, [session, big], free: 59)?.kind == "room")
        big.front = 1e9 - 60_000
        #expect(ask(big, [session, big], free: 59) == nil, "half of what is kept back above the brake")
        #expect(ask(big, [session, big], free: 56)?.kind == "room", "a hair, not half a gigabyte")
        #expect(Admission.limits(QueueLimits(budgetPct: 60, keepFreePct: 10, brakePct: 15), for: big, now: 1e9).keepFreePct == 10, "never more than usual")

        // Another tool does not take what it is not offered: nobody waits for it to.
        var foreign = t(2, ago: 200, ram: 6.4, by: "js")
        foreign.front = 1e9 - 200_000
        let small = t(3, ago: 1, ram: 1)
        #expect(ask(small, [foreign, small], free: 59) == nil && ask(small, [{ var h = foreign; h.by = "hog"; return h }(), small], free: 59) == .behind(1))

        // An urgent one of the same size that has just come is not overtaken.
        var waits = t(4, ago: 90, ram: 5.9), urgent = t(5, ago: 1, ram: 5.9, rank: 0)
        (waits.front, urgent.front) = (1e9 - 90_000, 1e9 - 1000)
        #expect(ask(waits, [waits], free: 55) == nil)
        #expect(ask(waits, [waits, urgent], free: 55)?.kind == "room" && ask(urgent, [waits, urgent], free: 55)?.kind == "room")
        #expect(ask(urgent, [waits, urgent], free: 57) == nil && ask(waits, [waits, urgent], free: 57) == .behind(1))
    }

    /// It does nothing, and may go on doing nothing for hours. It holds memory, which is measured, and no place.
    @Test func nobodyWaitsForOneThatDoesNothing() {
        var quiet = t(1, ago: 660, ram: 8.5, running: true, peak: 7)
        quiet.quiet = true
        let solo = t(2, ago: 1, ram: 1, alone: true), next = t(3, ago: 1, ram: 3)
        #expect(ask(solo, [quiet, solo], free: 50) == nil && ask(next, [quiet, next], free: 50) == nil)
        quiet.quiet = nil
        #expect(ask(solo, [quiet, solo], free: 50)?.kind == "solo" && ask(next, [quiet, next], free: 50)?.kind == "budget", "at work again")
    }

    @Test func whoeverTakesMoreThanItSaidGivesWayBeforeItsLike() {
        func r(_ id: Int32, since: Double, rank: Int = 1, over: Bool = false, firm: Bool = false) -> Ticket {
            var r = Ticket(id: id, state: .running, rank: rank, at: 1, ram: 2, name: "c\(id)", since: since, used: 2)
            (r.over, r.firm) = (over ? true : nil, firm ? true : nil)
            return r
        }
        var all = [r(1, since: 10, over: true), r(2, since: 20), r(3, since: 30, rank: 0, over: true), r(4, since: 5, rank: 2), r(5, since: 40, over: true, firm: true), r(6, since: 15, over: true)]
        #expect(Admission.givingWay(all).map(\.id) == [4, 6, 1, 2, 3, 5])
        (all[0].used, all[1].used, all[5].used) = (0.3, 0.3, 0.2)
        #expect(Admission.givingWay(all).map(\.id) == [4, 1, 3, 5], "small ones are left alone, those that take more than they said only when they are really small")
    }

    @Test func aServerLeftOpenDoesNotKeepOthersOut() {
        func server(_ minutes: Double, soft: Bool = true) -> Ticket {
            var s = t(1, ago: minutes * 60, ram: 7, running: true, peak: 6)
            s.soft = soft
            return s
        }
        let me = t(2, ago: 1, ram: 4), solo = t(3, ago: 1, ram: 1, alone: true)
        #expect(ask(me, [server(10), me])?.kind == "budget" && ask(solo, [server(10), solo])?.kind == "solo")
        #expect(ask(me, [server(40), me]) == nil && ask(solo, [server(40), solo]) == nil, "after half an hour nobody waits for it to end")
        #expect(ask(me, [server(40, soft: false), me])?.kind == "budget", "a share somebody named stays")
        #expect(ask(me, [server(40), me], free: 40)?.kind == "room", "what it holds is measured all the same")
        #expect(abs((Admission.spareGb([server(10)], machine: machine(80), limits: QueuePolicy().idle, now: 1e9) ?? 0) - 2.6) < 1e-6)
        #expect(Admission.spareGb([], machine: MachineState(totalGb: 16, freePct: nil), limits: QueuePolicy().idle) == nil)
    }

    /// Ctrl-Z in a terminal, or a hog that hangs: its ticket stays, nobody looks after it.
    @Test func whoeverIsAsleepInTheLineDoesNotHoldIt() {
        let me = t(3, ago: 1, ram: 1)
        var asleep = t(2, ago: 600, ram: 1)
        asleep.beat = 1e9 - 30_000
        #expect(ask(me, [asleep, me]) == nil)
        asleep.beat = 1e9 - 3000
        #expect(ask(me, [asleep, me]) == .behind(1), "awake again: back in its place")
    }

    private func machine(_ free: Double) -> MachineState { MachineState(totalGb: 16, freePct: free, pressure: 1) }
}

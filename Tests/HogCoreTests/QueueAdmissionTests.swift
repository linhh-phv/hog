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

    @Test func pressureDiskAndCPU() {
        let me = ticket(10)
        let other = ticket(2) { $0.state = .running; $0.ram = 1; $0.used = 1 }
        #expect(verdict(me, [me], machine(pressure: 2)) == "pressure")
        #expect(verdict(me, [me], machine(disk: 3)) == "disk")
        #expect(verdict(me, [me], machine(cpuIdle: 5)) == "go", "the only command does not wait for the CPU")
        #expect(verdict(me, [me, other], machine(cpuIdle: 5)) == "cpu")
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
        #expect(Admission.yielder([a, b, ticket(4)])?.id == 2)
        #expect(Admission.yielder([a, b, c])?.id == 3)
        #expect(Admission.yielder([ticket(4)]) == nil)
    }

    @Test func policyFileOverridesOnlyWhatItNames() throws {
        let given = QueuePolicy.load(environment: ["HOG_QUEUE_POLICY": #"{"defaultRamGb": 2, "busyHours": {"days": [1], "ranges": [["08:00", "09:00"]]}}"#], home: "/nonexistent")
        #expect(given.warning == nil && given.policy.defaultRamGb == 2 && given.policy.busyHours.days == [1] && given.policy.minDiskGb == 8)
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
        #expect(ask(small, [running, t(2, ago: 200, ram: 1, alone: true), small]) == .behind(1), "one that wants to run alone gets its turn too")
    }
}

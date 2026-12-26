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
        // One that ends before it begins goes on after midnight.
        p.busyHours.ranges = [["20:00", "02:00"]]
        #expect(try mode("2026-10-22T19:59") == .idle && mode("2026-10-22T20:00") == .busy && mode("2026-10-23T01:59") == .busy && mode("2026-10-23T02:00") == .idle)
        #expect(try mode("2026-10-24T01:00") == .idle, "that is a Saturday already")
        // What a file does not say is no limit.
        func hours(_ s: String) -> QueuePolicy.BusyHours { QueuePolicy.load(environment: ["HOG_QUEUE_POLICY": #"{"busyHours": \#(s)}"#], home: "/nonexistent").policy.busyHours }
        #expect(hours(#"{"ranges": [["08:00", "18:00"]]}"#) == .init(days: Array(0...6), ranges: [["08:00", "18:00"]]) && hours(#"{"days": [1]}"#) == .init(days: [1], ranges: [["00:00", "24:00"]]))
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
        #expect(verdict(me, [me], machine(pressure: 4)) == "pressure")
        #expect(verdict(me, [me], machine(disk: 3)) == "disk")
        #expect(verdict(me, [me], machine(cpuIdle: 5)) == "go", "the only command does not wait for the CPU")
        #expect(verdict(me, [me, other], machine(cpuIdle: 5)) == "cpu")
    }

    /// macOS warned with 45 % of the memory free, for as long as a simulator was open, and all that time nobody got in.
    @Test func aWarningKeepsMoreBackAndNobodyOut() {
        let session = ticket(2) { $0.state = .running; $0.ram = 1.8; $0.used = 1.8 }, small = ticket(10) { $0.ram = 1 }, big = ticket(11) { $0.ram = 2 }
        // 30 % are kept back while somebody is there, 40 with a warning.
        #expect(verdict(small, [small, session], machine(free: 47, pressure: 2), busy: true) == "go")
        #expect(verdict(big, [big, session], machine(free: 47, pressure: 2), busy: true) == "room" && verdict(big, [big, session], machine(free: 47), busy: true) == "go")
        #expect(verdict(small, [small, session], machine(free: 45, pressure: 2), busy: true) == "room", "not much less than that, all the same")
        #expect(verdict(big, [big, session], machine(free: 44, pressure: 2)) == "go" && verdict(big, [big, session], machine(free: 42, pressure: 2)) == "room", "20 and 30 while the machine is free")
        let first = ticket(11) { $0.ram = 2; $0.by = "hog"; $0.front = TicketStore.nowMs() - 70_000 }
        #expect(verdict(first, [first, session], machine(free: 48, pressure: 2), busy: true) == "go" && verdict(big, [big, session], machine(free: 48, pressure: 2), busy: true) == "room", "first in line for a minute it may come closer, like always")
        #expect(verdict(first, [first, session], machine(free: 47, pressure: 2), busy: true) == "room", "and like always with 10 more: 35, not 25")
        // Whoever has a place only once a warning is over is not the one that all others make room for.
        let far = ticket(5) { $0.ram = 3; $0.by = "hog" }
        #expect(Admission.first([far, small], machine: machine(free: 50, pressure: 2), limits: QueuePolicy().busy, now: TicketStore.nowMs())?.id == 10)
        #expect(Admission.first([far, small], machine: machine(free: 50), limits: QueuePolicy().busy, now: TicketStore.nowMs())?.id == 5)
        #expect(verdict(small, [small], machine(free: 80, pressure: 4), busy: true) == "pressure", "critical is something else")
        #expect(verdict(small, [small], machine(free: nil, pressure: 2), busy: true) == "pressure", "and without a level the warning is all there is to go by")
        let p = QueuePolicy(), all = [small, session]
        func spare(_ pressure: Int) -> Double { ((Admission.spareGb(all, machine: machine(free: 47, pressure: pressure), limits: p.busy) ?? -1) * 100).rounded() / 100 }
        #expect(spare(1) == 2.2 && spare(2) == 1.12, "\(spare(1)), \(spare(2))")
        let reason = Admission.decide(big, among: [big, session], machine: machine(free: 47, pressure: 2), policy: p, mode: .busy, limits: p.busy)
        #expect(reason?.text(.en).contains("6.4 GB kept back") == true, "\(reason?.text(.en) ?? "")")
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

    /// A test that taps on a screen: with the CPU taken by others the tap comes too late. One other command always has a place next to it, more only while much of the CPU is idle.
    @Test func oneThatNeedsCalmHasOneOtherNextToIt() {
        let test = ticket(2) { $0.state = .running; $0.ram = 1; $0.used = 1; $0.calm = true }, other = ticket(3) { $0.state = .running; $0.ram = 1; $0.used = 1 }
        let me = ticket(10) { $0.ram = 1 }, urgent = ticket(11) { $0.rank = 0; $0.ram = 1 }
        for busy in [false, true] {
            #expect(verdict(me, [me, test], machine(cpuIdle: 5), busy: busy) == "cpu", "what holds for everybody holds here too")
            #expect(verdict(me, [me, test, other], machine(cpuIdle: 5), busy: busy) == "cpu")
            #expect(verdict(me, [me, test, other], machine(cpuIdle: 25), busy: busy) == "go")
            #expect(verdict(urgent, [urgent, test, other], machine(cpuIdle: 5), busy: busy) == "go")
        }
        #expect(verdict(me, [me, test], machine(cpuIdle: 12)) == "go", "the first other one: a session of tests can be open for hours")
        #expect(verdict(me, [me, test, other], machine(cpuIdle: 20)) == "calm" && verdict(me, [me, other], machine(cpuIdle: 20)) == "go")
        #expect(verdict(me, [me, test, other], machine(free: 25, cpuIdle: 20)) == "room", "memory comes first")
        #expect(verdict(me, [me, test, other], machine(cpuIdle: nil)) == "go", "not measured")
        #expect(verdict(me, [me, ticket(2) { $0 = test; $0.quiet = true }, other], machine(cpuIdle: 20)) == "go", "nothing is being tested any more")
        #expect(verdict(me, [me, ticket(2) { $0 = test; $0.calm = nil; $0.asksCalm = true }, other], machine(cpuIdle: 20)) == "calm", "its caller said so")
        #expect(verdict(me, [me, ticket(4) { $0.rank = 2; $0.asksCalm = true }, other], machine(cpuIdle: 20)) == "go", "it is still waiting itself")
        // hog guessed what they need, and they have been running for an hour: nobody waits for them to end. One is a test all the same, the other is a server and no company.
        let hour = TicketStore.nowMs() - 3_600_000, long = ticket(2) { $0 = test; $0.soft = true; $0.since = hour }, server = ticket(5) { $0 = other; $0.id = 5; $0.soft = true; $0.since = hour }
        #expect(verdict(me, [me, long, other], machine(cpuIdle: 20)) == "calm" && verdict(me, [me, long, server], machine(cpuIdle: 20)) == "go")
        #expect(verdict(me, [me, long, ticket(6) { $0 = other; $0.id = 6; $0.since = hour }], machine(cpuIdle: 20)) == "go", "nor does one that has been there for an hour, whoever said what it needs, take that place for good")
        // Whoever has just got in has not begun to work yet, so the CPU says nothing.
        let just = ticket(3) { $0 = other; $0.since = TicketStore.nowMs() - 3000 }
        #expect(verdict(me, [me, test, just], machine(cpuIdle: 90)) == "calm" && verdict(me, [me, just], machine(cpuIdle: 90)) == "go")
        // That holds before anybody has measured the CPU, and next to a test that has been open for so long that it no longer counts for the queue's share.
        #expect(verdict(me, [me, long, just], machine(cpuIdle: nil)) == "calm" && verdict(me, [me, long], machine(cpuIdle: 5)) == "cpu")
        #expect([(1, true, false), (1, false, true), (1, true, true), (0, false, true)].map { QueuePolicy.niceness(.idle, rank: $0, calm: $1, besideCalm: $2) } == [5, 15, 5, 10])
        #expect(QueuePolicy.niceness(.busy, rank: 2, besideCalm: true) == 20, "no further than there is")
    }

    @Test func howLongTheCPUIsWatchedFirst() {
        let now = TicketStore.nowMs(), other = ticket(2) { $0.state = .running; $0.since = now }, test = ticket(4) { $0.state = .running; $0.calm = true; $0.since = now }
        let server = ticket(3) { $0.state = .running; $0.by = TicketStore.heir }
        func ms(_ all: [Ticket], quick: Bool? = nil) -> Double? { Admission.cpuLookMs(for: ticket(9) { $0.quick = quick }, QueuePolicy().idle, among: all, now: now) }
        #expect(ms([]) == nil && ms([ticket(1)]) == nil && ms([server]) == nil, "nobody it could take anything from")
        #expect(ms([other]) == 500 && ms([test]) == 500 && ms([test, server]) == 500 && ms([test, other]) == 3000)
        #expect(ms([ticket(4) { $0 = test; $0.soft = true; $0.since = now - 3_600_000 }]) == 500, "a test that has been open for an hour is one all the same")
        #expect(ms([other], quick: true) == nil && ms([test], quick: true) == 500 && ms([other, ticket(5) { $0.state = .running; $0.quick = true; $0.since = now }], quick: true) == 500, "somebody stands and waits for it: what is not asked for takes no time")
    }

    /// An older hog, another tool, a command that read the settings before they were changed: from here it could go, and it does not.
    @Test func nobodyStandsForLongBehindOneThatGoesByOtherRules() {
        let stuck = ticket(1), me = ticket(2), p = QueuePolicy()
        func look(_ overdue: Set<Int32>, _ m: MachineState) -> (reason: WaitReason?, ready: [Int32]) {
            Admission.look(me, among: [stuck, me], machine: m, policy: p, mode: .idle, limits: p.idle, overdue: overdue, now: TicketStore.nowMs())
        }
        #expect(look([], machine()).reason == .behind(1) && look([], machine()).ready == [1], "it goes in a second or two")
        #expect(look([1], machine()).reason == nil && look([1], machine()).ready == [1])
        #expect(look([1], machine(free: 35)).reason?.kind == "room" && look([1], machine(free: 35)).ready.isEmpty)
        // It may have been first in line for long, or somebody may have put it there: as long as it could go, that is no reason to wait for it either.
        for stuck in [ticket(1) { $0.front = TicketStore.nowMs() - 240_000; $0.ram = 5 }, ticket(1) { $0.rank = -1; $0.ram = 5 }] {
            let running = ticket(3) { $0.state = .running; $0.used = 3; $0.since = TicketStore.nowMs() - 2_400_000 }, all = [stuck, me, running]
            func reason(_ overdue: Set<Int32>) -> WaitReason? { Admission.look(me, among: all, machine: machine(free: 62), policy: p, mode: .idle, limits: p.idle, overdue: overdue, now: TicketStore.nowMs()).reason }
            #expect(reason([]) == .behind(1) && reason([1]) == nil)
        }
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
        let neither = QueuePolicy.load(environment: ["HOG_QUEUE_POLICY": #"{"idle": {"budgetPct": 50, "keepFreePct": 20, "brakePct": 15}}"#], home: "/nonexistent").policy
        #expect(neither.idle.budgetPct == 50 && neither.idle.cpuIdlePct == 10 && neither.cpuIdlePct == 25, "a number nobody wrote down is the usual one")
        // One number is enough, and costs none of the others.
        let one = QueuePolicy.load(environment: ["HOG_QUEUE_POLICY": #"{"busy": {"budgetPct": 35}, "idle": {"keepFreePct": 25}, "unattended": ["/work/box"], "awayHours": {}}"#], home: "/nonexistent")
        #expect(one.warning == nil && one.policy.busy == QueueLimits(budgetPct: 35, keepFreePct: 30, brakePct: 20) && one.policy.idle == QueueLimits(budgetPct: 60, keepFreePct: 25, brakePct: 15, cpuIdlePct: 10))
        #expect(one.policy.unattended == ["/work/box"] && one.policy.awayHours != nil)
        #expect(QueuePolicy.load(environment: ["HOG_QUEUE_POLICY": "{oops"], home: "/nonexistent").warning != nil)
        for wrong in ["null", "\"x\"", "5", "[]", "true"] {
            let p = QueuePolicy.load(environment: ["HOG_QUEUE_POLICY": "{\"queue\": \(wrong)}"], home: "/nonexistent")
            #expect(p.warning != nil && p.policy == QueuePolicy(), "\(wrong)")
        }
        #expect(QueuePolicy.load(environment: ["HOG_QUEUE_POLICY": "/nonexistent/x.json"], home: "/nonexistent").warning != nil)
        #expect(QueuePolicy.load(environment: [:], home: "/nonexistent") == (QueuePolicy(), nil))
    }

    @Test func textsInBothLanguages() {
        #expect(WaitReason.behind(2).text(.en) == "behind 2 other commands")
        #expect(WaitReason.calm("e2e", idle: 17.6, needed: 25).text(.vi) == "\"e2e\" cần máy êm (thử màn hình hoặc đo giờ), cạnh nó đã có lệnh khác: CPU rảnh 18 %, từ 25 % mới vào thêm")
        #expect(WaitReason.calm("e2e", idle: nil, needed: 25).text(.en).hasSuffix("one has just got in, a few seconds will show what it leaves of the CPU"))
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
        #expect(ask(small, [t(1, ago: 30, ram: 3, running: true, peak: 3), t(2, ago: 1, ram: 9, rank: -1), small], free: 45) == nil, "there is not going to be room for that one, whoever wants it")
        // Next to 5 GB there is room for 2 more once what was there before has ended, as long as nobody else has come in since.
        var before = t(1, ago: 300, ram: 6, running: true, peak: 6)
        #expect(ask(small, [before, starving, small]) == nil)
        let since = t(4, ago: 30, ram: 3, running: true, peak: 1)
        before.ram = 4
        #expect(ask(small, [before, since, starving, small]) == .behind(1))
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

    @Test func holdingTheLineIsForAWhileOnlyWhereItDoesNotHelp() {
        func minutes(_ isOvertaken: Bool) -> [Double] { stride(from: 0.5, to: 90, by: 1).filter { Admission.holdsTheLine(afterMs: $0 * 60_000, isOvertaken: isOvertaken) } }
        #expect(minutes(false) == Array(stride(from: 3.5, to: 90, by: 1)), "three minutes, then nobody passes any more")
        var held = Array(stride(from: 3.5, to: 8.0, by: 1))
        for from in stride(from: 11.5, to: 90.0, by: 13) { held += stride(from: from, to: from + 9.5, by: 1) }
        #expect(minutes(true) == held.filter { $0 < 90 }, "five minutes, then ten at a time, and three open in between")
        for ms in [-1.0, 0, .nan, .infinity, 1e12, 1e18] { _ = (Admission.holdsTheLine(afterMs: ms), Admission.holdsTheLine(afterMs: ms, isOvertaken: true)) }
    }

    struct Job {
        var ticket: Ticket
        let uses: Double, lasts: Double
        init(_ id: Int32, at: Double, ram: Double, uses: Double, lasts: Double, rank: Int = 1) {
            ticket = Ticket(id: id, rank: rank, at: at, ram: ram, name: "c\(id)", by: "hog")
            (self.uses, self.lasts) = (uses, lasts)
        }
    }

    /// Minutes until each of them got in, on a machine that has `free` percent free without them. All of them look every other second, as they do.
    private func run(_ given: [Job], free: Double, cpuIdle: ([Ticket]) -> Double = { _ in 100 }, minutes: Double) -> [Int32: Double] {
        var jobs = given, now = 1.0, started: [Int32: Double] = [:], policy = QueuePolicy()
        policy.busyHours = .init()
        while now < minutes * 60_000 {
            jobs.removeAll { j in j.ticket.since.map { now - $0 >= j.lasts } ?? false }
            let held = jobs.filter { $0.ticket.state == .running }.reduce(0) { $0 + $1.uses }
            var machine = MachineState(totalGb: 16, freePct: free - held / 16 * 100, pressure: 1, diskFreeGb: 100)
            for n in jobs.indices where jobs[n].ticket.state == .waiting && jobs[n].ticket.at <= now {
                let all = jobs.map(\.ticket).filter { $0.at <= now }, me = jobs[n].ticket
                machine.cpuIdlePct = cpuIdle(Admission.running(all))
                if Admission.decide(me, among: all, machine: machine, policy: policy, mode: .idle, limits: policy.idle, now: now) == nil {
                    (jobs[n].ticket.state, jobs[n].ticket.since, jobs[n].ticket.used, jobs[n].ticket.peak) = (.running, now, jobs[n].uses, jobs[n].uses)
                    started[me.id] = (now - me.at) / 60_000
                } else if me.front == nil, Admission.waiting(all).first?.id == me.id || Admission.first(all, machine: machine, limits: policy.idle, now: now)?.id == me.id {
                    jobs[n].ticket.front = now
                }
            }
            now += 2000
        }
        return started
    }

    /// From the first night: one that asked for 4 GB was first in line for half an hour. Each time there was nearly room for it an urgent one came and took it, and twenty small ones
    /// stood behind it with 60 % of the machine free.
    @Test func whoNeverGetsInDoesNotKeepEverybodyOut() {
        // An hour of urgent ones, each there before the last one is gone; something that stays open; the big one, and ten small ones that come when it has just begun to hold the line.
        var jobs = [Job(1, at: 0, ram: 1.7, uses: 0.5, lasts: 1e9), Job(2, at: 1000, ram: 5.5, uses: 2, lasts: 120_000)]
        jobs += (0..<10).map { Job(10 + $0, at: 200_000 + Double($0) * 1000, ram: 1, uses: 0.7, lasts: 60_000) }
        jobs += (0..<72).map { Job(100 + $0, at: Double($0) * 50_000, ram: 3, uses: 1, lasts: 70_000, rank: 0) }
        let waited = run(jobs, free: 75, minutes: 90), small = (10..<20).compactMap { waited[Int32($0)] }
        #expect(small.count == 10 && (small.max() ?? 99) < 22, "minutes the small ones waited: \(small)")
        #expect(waited.keys.filter { $0 >= 100 }.count == 72, "the urgent ones are not held up by it")
        #expect((waited[2] ?? 99) < 75, "and when the last urgent one is through the big one gets in: \(waited[2] ?? .nan)")
    }

    /// One long command after the other, and one that has no room next to any of them. It would wait for ever.
    @Test(arguments: [(25.0, 30.0), (40, 45), (55, 60)]) func whereLongOnesFollowEachOtherABigOneGetsInAllTheSame(minutes: Double, atMost: Double) {
        var jobs = [Job(1, at: 0, ram: 2.5, uses: 2, lasts: minutes * 60_000), Job(2, at: 10_000, ram: 7.5, uses: 6, lasts: 300_000)]
        jobs += (0..<30).map { Job(10 + $0, at: 60_000 + Double($0) * 240_000, ram: 2.5, uses: 2, lasts: minutes * 60_000) }
        let waited = run(jobs, free: 72.5, minutes: 200)
        #expect((waited[2] ?? 999) < atMost, "\(waited[2] ?? .nan) minutes")
    }

    /// The same, and a small urgent one now and then. It is not what the big one waits for, so that is no reason to let the next long one past.
    @Test func aSmallUrgentOneOpensNoGapForLongOnes() {
        var jobs = [Job(1, at: 0, ram: 2.5, uses: 2, lasts: 1_500_000), Job(2, at: 10_000, ram: 7.5, uses: 6, lasts: 300_000)]
        jobs += (0..<30).map { Job(10 + $0, at: 60_000 + Double($0) * 240_000, ram: 2.5, uses: 2, lasts: 1_500_000) }
        jobs += (0..<30).map { Job(100 + $0, at: 30_000 + Double($0) * 240_000, ram: 1, uses: 0.7, lasts: 90_000, rank: 0) }
        let waited = run(jobs, free: 82.5, minutes: 120)
        #expect((waited[2] ?? 999) < 30, "\(waited[2] ?? .nan) minutes")
    }

    /// Programs outside the queue hold more than half of the memory. After a minute it may go nearer to the brake (`limits(_:for:now:)`), and with that it fits once the small ones are gone.
    @Test func whatTheFirstInLineMayTakeIsWhatIsKeptForIt() {
        let jobs = [Job(1, at: 0, ram: 1, uses: 0.7, lasts: 180_000), Job(2, at: 10_000, ram: 4, uses: 3, lasts: 300_000)] + (0..<60).map { Job(10 + $0, at: 60_000 + Double($0) * 60_000, ram: 1, uses: 0.7, lasts: 180_000) }
        let waited = run(jobs, free: 44, minutes: 60)
        #expect((waited[2] ?? 999) < 8, "\(waited[2] ?? .nan) minutes")
    }

    /// One that wants to run alone has just got to the front when a session of tests gets past it, and that one is open for hours. For half an hour everybody waits for it to end, not longer.
    @Test func aSessionThatGotPastTheFirstInLineIsNotWaitedForLongerThanOthers() {
        var jobs = [Job(1, at: 0, ram: 5, uses: 4, lasts: 300_000), Job(2, at: 30_000, ram: 1, uses: 1, lasts: 60_000), Job(3, at: 60_000, ram: 1.7, uses: 1.5, lasts: 1e9)]
        (jobs[1].ticket.alone, jobs[2].ticket.asksCalm) = (true, true)
        jobs += (0..<20).map { Job(10 + $0, at: 600_000 + Double($0) * 120_000, ram: 1, uses: 0.7, lasts: 60_000) }
        let waited = run(jobs, free: 85, minutes: 80), small = (10..<30).compactMap { waited[Int32($0)] }
        #expect(small.count == 20 && (small.max() ?? 99) < 23, "\(small)")
    }

    /// Two that were there before it, and it fits when either of them has ended. One that would take the place of the first to go does not pass it, though there is room for all once both have.
    @Test func whoPassesDoesNotMakeTheFirstInLineWaitForTheNextOne() {
        let before = [t(1, ago: 600, ram: 3, running: true, peak: 3), t(2, ago: 600, ram: 3, running: true, peak: 3)].map { var b = $0; b.by = "js"; return b }, me = t(9, ago: 1, ram: 2)
        func first(_ ram: Double) -> Ticket { var f = t(5, ago: 300, ram: ram); f.front = 1e9 - 240_000; return f }
        #expect(ask(me, before + [first(5), me], free: 33) == .behind(1), "5 fit next to 3, not next to 3 and 2")
        #expect(ask(me, before + [first(7), me], free: 45) == nil, "7 have to wait for both anyway, and there is room for 2 more then")
        // What it waits for went past it itself. That is no reason to let the next one past: it would never get in.
        let passed = t(3, ago: 120, ram: 3, running: true, peak: 3)
        #expect(ask(me, [passed, first(8), me], free: 60) == .behind(1), "8 do not fit next to the 3 that passed it")
    }

    // MARK: somebody stands and waits for it

    /// A session that does nothing else until it has the result (`Ticket.quick`).
    private func q(_ id: Int32, ago: Double, ram: Double = 1, running: Bool = false, rank: Int = 1) -> Ticket {
        var q = t(id, ago: ago, ram: ram, running: running, peak: running ? 0.1 : nil, rank: rank)
        (q.quick, q.soft) = (true, true)
        return q
    }

    @Test func whoeverIsStoodForGoesBeforeWhatCameAMomentEarlier() {
        func line(_ all: Ticket...) -> [Int32] { Admission.waiting(all).map(\.id) }
        #expect(line(t(1, ago: 170, ram: 2), t(2, ago: 100, ram: 2), q(3, ago: 1)) == [3, 1, 2])
        #expect(line(t(1, ago: 180, ram: 2), q(3, ago: 1)) == [3, 1] && line(t(1, ago: 182, ram: 2), q(3, ago: 1)) == [1, 3], "three minutes, and it is not passed any more")
        #expect(Admission.passes(q(3, ago: 1), in: [t(1, ago: 100, ram: 2)]) && !Admission.passes(q(3, ago: 1), in: [t(1, ago: 200, ram: 2), q(4, ago: 9), t(5, ago: 0, ram: 1)]) && !Admission.passes(t(3, ago: 1, ram: 1), in: [t(1, ago: 9, ram: 2)]))
        #expect(line(q(3, ago: 1), q(4, ago: 30)) == [4, 3], "among themselves: first come, first served")
        #expect(line(t(1, ago: 1, ram: 2, rank: 0), q(3, ago: 100)) == [1, 3] && line(q(3, ago: 1, rank: 2), t(1, ago: 5, ram: 2)) == [1, 3], "only among those of its rank")
        #expect(line(t(1, ago: 1, ram: 2, rank: -5), q(3, ago: 100)) == [1, 3], "what a person has put first stays there")
        // An older hog that does not know the word reads the same file.
        let read = try? JSONDecoder().decode(Ticket.self, from: JSONEncoder().encode(q(3, ago: 1)))
        #expect(read?.quick == true && Ticket(id: 1, at: 0, ram: 1, name: "").quick == nil)
    }

    /// Six seconds of work do not wait for a quarter of an hour because the CPU has nothing to spare.
    @Test func whoeverIsStoodForDoesNotWaitForTheCPUOneAtATime() {
        func ask(_ me: Ticket, _ running: [Ticket], idle: Double = 0) -> String? {
            Admission.decide(me, among: running + [me], machine: MachineState(totalGb: 16, freePct: 80, pressure: 1, cpuIdlePct: idle), policy: QueuePolicy(), mode: .idle, limits: QueuePolicy().idle, now: 1e9)?.kind
        }
        let build = t(1, ago: 100, ram: 2, running: true, peak: 2)
        #expect(ask(t(9, ago: 1, ram: 1), [build]) == "cpu" && ask(q(9, ago: 1), [build]) == nil)
        #expect(ask(q(9, ago: 1), [build, q(2, ago: 5, running: true)]) == "cpu", "the second one waits like everybody else")
        #expect(ask(q(9, ago: 1), [build, q(2, ago: 900, running: true)]) == "cpu", "also when the first one turns out to take long: they do not pile up")
        #expect(ask(q(9, ago: 1), [build, q(2, ago: 900, running: true)], idle: 30) == nil)
        #expect(ask(q(9, ago: 1), [build, q(2, ago: 1900, running: true)]) == nil, "a server that somebody left open is none of them")
        // One that came four minutes ago stands before it, and waits for the CPU itself. If they went past it one after the other there would never be any for it.
        #expect(Admission.decide(q(9, ago: 1), among: [build, t(5, ago: 240, ram: 1), q(9, ago: 1)], machine: MachineState(totalGb: 16, freePct: 80, pressure: 1, cpuIdlePct: 0), policy: QueuePolicy(), mode: .idle, limits: QueuePolicy().idle, now: 1e9)?.kind == "cpu")
        #expect(Admission.decide(q(9, ago: 1), among: [build, t(5, ago: 100, ram: 1), q(8, ago: 240), q(9, ago: 1)], machine: MachineState(totalGb: 16, freePct: 80, pressure: 1, cpuIdlePct: 0), policy: QueuePolicy(), mode: .idle, limits: QueuePolicy().idle, now: 1e9)?.kind == "behind1", "one like it came first, and can start")
        var test = t(3, ago: 100, ram: 2, running: true, peak: 1)
        test.calm = true
        #expect(ask(q(9, ago: 1), [test, build]) != nil && ask(q(9, ago: 1), [test]) == "cpu", "a test of a screen fails when it is short of the CPU")
    }

    /// Hog's guess was three gigabytes, and nine out of ten take less than one.
    @Test func whoeverIsStoodForGoesInWithWhatThereIsAtOnce() {
        func less(_ me: Ticket, free: Double) -> Double? { Admission.instead(of: me, among: [], machine: machine(free), limits: QueuePolicy().idle, afterMinutes: 0, now: 1e9) }
        var guessed = t(9, ago: 1, ram: 3)
        guessed.soft = true
        // 32 % of 16 GB less the 20 kept back: 1.9 GB.
        #expect(less(guessed, free: 32) == nil && less(q(9, ago: 1, ram: 3), free: 32) == 1.5)
        #expect(less(q(9, ago: 1, ram: 3), free: 30) == nil, "if it did take five sixths of the guess, the machine would be at the brake")
        #expect(less(q(9, ago: 1, ram: 3), free: 50) == nil, "there is room for all of it")
        #expect(Admission.instead(of: q(9, ago: 1, ram: 3), among: [q(2, ago: 5, ram: 0.1, running: true)], machine: machine(33), limits: QueuePolicy().idle, afterMinutes: 0, now: 1e9) == nil, "it has to wait for the CPU: why ask for less already")
    }

    /// The machine is as good as full of work, a big one waits for its turn, and sessions keep asking for something small. Neither may wait for the other for ever, and the machine does not stand still.
    @Test func smallOnesThatAreStoodForDoNotStarveABigOne() {
        func jobs(quick: Bool) -> [Job] {
            var jobs = [Job(1, at: 0, ram: 4, uses: 4, lasts: 240_000), Job(2, at: 30_000, ram: 7, uses: 5, lasts: 300_000)]
            // Each of them takes ten seconds, and there is another one every fifteen, for a quarter of an hour.
            jobs += (0..<60).map { n in
                var j = Job(100 + Int32(n), at: 40_000 + Double(n) * 15_000, ram: 1.5, uses: 0.3, lasts: 10_000)
                if quick { (j.ticket.quick, j.ticket.soft) = (true, true) }
                return j
            }
            return jobs
        }
        let before = run(jobs(quick: false), free: 85, cpuIdle: { $0.isEmpty ? 100 : 4 }, minutes: 25), now = run(jobs(quick: true), free: 85, cpuIdle: { $0.isEmpty ? 100 : 4 }, minutes: 25)
        func small(_ waited: [Int32: Double]) -> [Double] { waited.filter { $0.key >= 100 }.map(\.value) }
        #expect((now[2] ?? 99) < 12, "the big one got in after \(now[2] ?? .nan) minutes, before after \(before[2] ?? .nan)")
        #expect(small(now).count == 60 && small(now).reduce(0, +) < small(before).reduce(0, +) / 2, "minutes they waited, all together: \(small(now).reduce(0, +)), before \(small(before).reduce(0, +))")
        #expect((small(now).max() ?? 99) < 9.5, "none of them gave up: \(small(now).max() ?? .nan)")
    }

    /// Up to three times as many of them as the machine can do, one after the other without a gap. For three minutes they go before the big one; then those that come stand behind it, and once the ones that are left have run
    /// it is its turn. That has to be before a sub-agent gives up, after nine and a half: it would ask again as the youngest of all, and never get in.
    @Test(arguments: [15_000.0, 10_000, 7000]) func aStormOfThemHoldsABigOneUpForAWhileOnly(everyMs: Double) {
        var jobs = [Job(1, at: 0, ram: 4, uses: 4, lasts: 60_000), Job(2, at: 30_000, ram: 7, uses: 5, lasts: 300_000)]
        jobs += (0..<Int(600_000 / everyMs)).map { n in
            var j = Job(100 + Int32(n), at: 20_000 + Double(n) * everyMs, ram: 1.5, uses: 0.3, lasts: 20_000)
            (j.ticket.quick, j.ticket.soft) = (true, true)
            return j
        }
        let waited = run(jobs, free: 85, cpuIdle: { $0.isEmpty ? 100 : 4 }, minutes: 10)
        #expect((waited[2] ?? 99) < 9.4, "\(waited[2] ?? .nan) minutes")
    }

    /// The same big one, and small ones that fit next to it: they go past it all the time, and it gets in the moment what was there before it has ended.
    @Test func whoLeavesRoomForTheFirstInLineGoesPastIt() {
        var jobs = [Job(1, at: 0, ram: 5, uses: 5, lasts: 1_200_000), Job(2, at: 10_000, ram: 6, uses: 5, lasts: 300_000)]
        jobs += (0..<60).map { Job(10 + $0, at: 60_000 + Double($0) * 20_000, ram: 1, uses: 0.6, lasts: 40_000) }
        let waited = run(jobs, free: 90, minutes: 40), small = (10..<70).compactMap { waited[Int32($0)] }
        #expect(small.count == 60 && (small.max() ?? 99) < 1.5, "\(small.max() ?? .nan)")
        #expect((waited[2] ?? 99) < 20.2, "\(waited[2] ?? .nan)")
    }

    /// A session with a simulator that is open for hours, and one that has no place next to it: no room, no share left in the queue, or it wants to run alone. Nobody waits for the
    /// session to end, and once it has, that one gets its turn.
    @Test(arguments: [(9.0, false), (8, false), (1, true)]) func aSessionThatIsOpenForHoursIsNotWaitedFor(ram: Double, alone: Bool) {
        var jobs = [Job(1, at: 0, ram: 1.7, uses: 1.5, lasts: 7_200_000), Job(2, at: 2_400_000, ram: ram, uses: 1, lasts: 300_000)]
        jobs[1].ticket.alone = alone
        jobs += (0..<90).map { Job(10 + $0, at: 2_460_000 + Double($0) * 60_000, ram: 2.4, uses: 1.5, lasts: 120_000) }
        let waited = run(jobs, free: 85, minutes: 200), others = (10..<80).compactMap { waited[Int32($0)] }
        #expect(others.count == 70 && (others.max() ?? 99) < 5, "\(others.max() ?? .nan) minutes")
        #expect((waited[2] ?? 0) > 79 && (waited[2] ?? 999) < 90, "\(waited[2] ?? .nan) minutes, of which the session was open for eighty")
    }

    /// Eight at the same moment, next to such a session. They go one after the other, and each waits three minutes in all, not three more than the one before it.
    @Test func nextToASessionThatStaysTheyGoOneByOne() {
        var jobs = [Job(1, at: 0, ram: 1.7, uses: 1.5, lasts: 1e9)] + (0..<8).map { Job(10 + $0, at: 2_100_000, ram: 1, uses: 0.7, lasts: 20_000) } + (0..<3).map { Job(30 + $0, at: 3_600_000, ram: 1, uses: 0.7, lasts: 6_000_000) }
        jobs[0].ticket.asksCalm = true
        var most = [0, 0]
        let waited = run(jobs, free: 75, cpuIdle: { running in
            let kind = running.contains { $0.id >= 30 } ? 1 : 0
            most[kind] = max(most[kind], running.count)
            return 4
        }, minutes: 200)
        let short = (10..<18).compactMap { waited[Int32($0)] }
        #expect(short.count == 8 && (short.max() ?? 99) < 6 && most[0] <= 2, "\(short), at most \(most[0]) at once")
        #expect(most[1] <= 3, "long ones: when the first has been there for half an hour one more gets in, not a third")
    }

    /// Five sessions that work a screen, one after the other, on a machine without CPU to spare: the first one is there already. A second and a third, no more. Servers left open do not count.
    @Test(arguments: [false, true]) func nextToASessionThatStaysNoThirdOneGetsIn(servers: Bool) {
        var jobs = [Job(1, at: 0, ram: 1, uses: 0.5, lasts: 1e9)] + (0..<4).map { Job(10 + $0, at: 2_100_000, ram: 1, uses: 0.5, lasts: 1e9) }
        for n in jobs.indices { jobs[n].ticket.asksCalm = true }
        for id: Int32 in servers ? [2, 3] : [] {
            var server = Job(id, at: 0, ram: 1, uses: 0.5, lasts: 1e9)
            (server.ticket.by, server.ticket.state, server.ticket.since) = (TicketStore.heir, .running, 0)
            jobs.append(server)
        }
        let waited = run(jobs, free: 90, cpuIdle: { _ in 4 }, minutes: 200)
        #expect((10..<14).filter { waited[Int32($0)] != nil }.count == 2, "\(waited)")
    }

    /// Something that has only been running for a few minutes ends soon: whoever wants the CPU waits for that, however long it has been first in line.
    @Test func aCommandThatEndsSoonIsWaitedForWhenTheCPUIsGone() {
        func reason(_ minutes: Double) -> String? {
            var me = t(2, ago: 240, ram: 1)
            me.front = 1e9 - 200_000
            let running = t(1, ago: minutes * 60, ram: 2, running: true, peak: 2)
            return Admission.decide(me, among: [running, me], machine: MachineState(totalGb: 16, freePct: 80, pressure: 1, cpuIdlePct: 5), policy: QueuePolicy(), mode: .idle, limits: QueuePolicy().idle, now: 1e9)?.kind
        }
        #expect(reason(5) == "cpu" && reason(29) == "cpu" && reason(31) == nil)
    }

    /// The CPU is as good as gone, whatever takes it, and the session next to them stays open for hours. They get in one at a time all the same.
    @Test(arguments: [true, false]) func nextToASessionThatStaysNobodyWaitsForTheCPUForEver(soft: Bool) {
        var jobs = [Job(1, at: 0, ram: 1.7, uses: 1.5, lasts: 1e9)] + (0..<20).map { Job(10 + $0, at: 2_100_000 + Double($0) * 300_000, ram: 1, uses: 0.7, lasts: 60_000) }
        (jobs[0].ticket.asksCalm, jobs[0].ticket.soft) = (true, soft)
        let waited = run(jobs, free: 75, cpuIdle: { _ in 4 }, minutes: 150), small = (10..<30).compactMap { waited[Int32($0)] }
        #expect(small.count == 20 && (small.max() ?? 99) < 3.2, "\(small)")
    }

    /// Four at the same moment, and the CPU looks idle: they do not all get in before it shows what the first one takes.
    @Test func nextToATestNobodyRushesIn() {
        var jobs = [Job(1, at: 0, ram: 2, uses: 1.5, lasts: 1e9)] + (0..<4).map { Job(10 + $0, at: 60_000, ram: 1, uses: 0.8, lasts: 300_000) }
        jobs[0].ticket.asksCalm = true
        let waited = run(jobs, free: 80, cpuIdle: { _ in 60 }, minutes: 10), seconds = (10..<14).compactMap { waited[Int32($0)] }.map { $0 * 60 }.sorted()
        #expect(seconds.count == 4 && zip(seconds, seconds.dropFirst()).allSatisfy { $1 - $0 > 5.9 && $1 - $0 < 10 }, "\(seconds)")
    }

    /// Hours of tests on a screen, on a machine that has little of its CPU to spare, and every four minutes two sessions that want to run something. They go one after the other.
    @Test func nextToATestTheLineGoesOnOneByOne() {
        var jobs = [Job(1, at: 0, ram: 2, uses: 1.5, lasts: 1e9)]
        jobs[0].ticket.asksCalm = true
        jobs += (0..<60).map { Job(10 + $0, at: 60_000 + Double($0 / 2) * 240_000, ram: 1, uses: 0.8, lasts: 80_000) }
        var most = 0
        let waited = run(jobs, free: 80, cpuIdle: { running in most = max(most, running.count); return running.count > 1 ? 14 : 22 }, minutes: 130), others = (10..<70).compactMap { waited[Int32($0)] }
        #expect(others.count == 60 && (others.max() ?? 99) < 2 && (others.max() ?? 0) > 1 && most == 2, "\(others.max() ?? .nan) minutes, at most \(most) at once")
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

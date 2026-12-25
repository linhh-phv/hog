import Darwin
import Foundation
import Testing
@testable import HogCore

/// While somebody is at the machine, what sessions run that work on their own stands behind everybody else's commands: it goes first neither in the line nor past it, takes nothing from them that it has only
/// asked for, and never waits for ever.
@Suite struct CourtesyTests {
    static let now = 1e9, minute = 60_000.0
    private let policy = QueuePolicy()
    /// 25 % of 16 GB for the queue, 30 % kept back: 4 and 4.8 GB.
    private var limits: QueueLimits { var l = policy.busy; l.othersFirst = true; return l }

    /// `ago` seconds in the line or running. Rank 1 is anybody's, 4 the same command of a session that works on its own.
    private func t(_ id: Int32, ago: Double, ram: Double, rank: Int = 1, uses: Double? = nil, _ change: (inout Ticket) -> Void = { _ in }) -> Ticket {
        let at = Self.now - ago * 1000
        var t = Ticket(id: id, state: uses == nil ? .waiting : .running, rank: rank, at: at, ram: ram, name: "c\(id)", beat: Self.now, since: uses == nil ? nil : at, used: uses, peak: uses, by: "hog")
        change(&t)
        return t
    }
    private func reason(_ me: Ticket, _ others: [Ticket], free: Double? = 80, cpuIdle: Double? = 100, pressure: Int = 1, limits: QueueLimits? = nil) -> WaitReason? {
        let machine = MachineState(totalGb: 16, freePct: free, pressure: pressure, cpuIdlePct: cpuIdle)
        return Admission.decide(me, among: others + [me], machine: machine, policy: policy, mode: .busy, limits: limits ?? self.limits, now: Self.now)
    }
    private func ask(_ me: Ticket, _ others: Ticket..., free: Double? = 80, cpuIdle: Double? = 100, pressure: Int = 1) -> String {
        reason(me, others, free: free, cpuIdle: cpuIdle, pressure: pressure)?.kind ?? "go"
    }

    @Test func everybodyElseGoesFirst() {
        let own = t(1, ago: 300, ram: 1, rank: 4), other = t(2, ago: 1, ram: 1)
        #expect(ask(other, own) == "go" && ask(own, other) == "behind1", "whoever came first")
        #expect(ask(own) == "go", "with nobody else there it just goes")
        let line = [own, other, t(3, ago: 200, ram: 1, rank: 3), t(4, ago: 100, ram: 1, rank: 5), t(5, ago: 1, ram: 1, rank: 2), t(6, ago: 1, ram: 1, rank: 0), t(7, ago: 400, ram: 1, rank: -1)]
        #expect(Admission.waiting(line).map(\.id) == [7, 6, 2, 5, 3, 1, 4], "among themselves as before: urgent, normal, yielding")
    }

    /// 41 % of 16 GB are free, 30 % kept back: 1.76 GB. One of them runs and has 2.5 GB more to take, and there is a line of them.
    @Test func theOthersNeedOnlyTheMemoryThatIsThere() {
        let running = t(1, ago: 30, ram: 3, rank: 4, uses: 0.5), line = t(2, ago: 900, ram: 1, rank: 4) { $0.front = 1 }
        #expect(ask(t(9, ago: 1, ram: 1), running, line, free: 41) == "go" && ask(t(9, ago: 1, ram: 1, rank: 4), running, free: 41) == "room")
        #expect(ask(t(9, ago: 1, ram: 2), running, line, free: 41) == "room", "that much is not there")
        #expect(ask(t(9, ago: 1, ram: 6), t(1, ago: 30, ram: 3, rank: 4, uses: 3)) == "go", "nor is it a matter of the queue's share")
        let theirs = t(3, ago: 30, ram: 1.5, uses: 0.2)
        #expect(ask(t(9, ago: 1, ram: 1), running, theirs, free: 41) == "room", "what the others have asked for counts among them")
        // One of them wants to run alone, or stands still until there is room for it to go on.
        #expect(ask(t(9, ago: 1, ram: 1), t(1, ago: 30, ram: 1, rank: 4, uses: 1) { $0.alone = true }) == "go" && ask(t(9, ago: 1, ram: 1), t(1, ago: 30, ram: 1, rank: 4, uses: 1) { $0.frozen = true }) == "go")
        #expect(ask(t(9, ago: 1, ram: 1), t(1, ago: 30, ram: 1, uses: 1) { $0.alone = true }) == "solo" && ask(t(9, ago: 1, ram: 1), t(1, ago: 30, ram: 1, uses: 1) { $0.frozen = true }) == "paused")
        #expect(ask(t(9, ago: 1, ram: 1) { $0.alone = true }, running) == "solo", "whoever wants to run alone waits for all that run")
        // macOS warns: 10 % more are kept back from those that stand behind, nothing from the others.
        #expect(ask(t(9, ago: 1, ram: 1), running, free: 41, pressure: 2) == "go" && ask(t(9, ago: 1, ram: 1), running, pressure: 4) == "pressure")
        #expect(ask(t(9, ago: 1, ram: 1, rank: 4), t(1, ago: 300, ram: 0.5, rank: 4, uses: 0.5), free: 41, pressure: 2) == "room" && ask(t(9, ago: 1, ram: 1, rank: 4), t(1, ago: 300, ram: 0.5, rank: 4, uses: 0.5), free: 41) == "go")
        #expect(ask(t(9, ago: 1, ram: 1), running, free: nil) == "unmeasured" && ask(t(9, ago: 1, ram: 1), running, free: nil, pressure: 2) == "pressure", "without a level nobody is let in for being a person's")
        let machine = MachineState(totalGb: 16, freePct: 41, pressure: 1)
        func spare(_ rank: Int, _ limits: QueueLimits) -> Double { ((Admission.spareGb([running, theirs], for: t(0, ago: 0, ram: 0, rank: rank), machine: machine, limits: limits, now: Self.now) ?? -1) * 100).rounded() / 100 }
        #expect([1, 4, -1].map { spare($0, limits) } == [0.46, 0, 1.76] && [1, 4, -1].map { spare($0, policy.busy) } == [0, 0, 1.76], "\([1, 4, -1].map { spare($0, limits) })")
    }

    /// The simulator it works is not its own (`Simulators`), and has taken from the machine what was kept for it.
    @Test func whatItsSimulatorHoldsIsNotKeptForItAgain() {
        func room(_ elsewhere: Double?) -> Double { (Admission.roomGb([t(1, ago: 30, ram: 1.8, uses: 0.3) { $0.elsewhere = elsewhere }], totalGb: 16, freePct: 45, limits: policy.busy, now: Self.now) * 10).rounded() / 10 }
        #expect(room(nil) == 0.9 && room(1) == 1.9 && room(2.4) == 2.4, "\(room(nil)), \(room(1)), \(room(2.4))")
        func row(_ pid: Int32, _ ppid: Int32, _ sec: Int64) -> ProcessTree.Row { .init(id: .init(pid: pid, sec: sec, usec: 5), ppid: ppid) }
        let rows = [row(10, 1, 1000), row(11, 10, 1001), row(12, 11, 1002), row(20, 1, 500), row(21, 20, 1003), row(30, 1, 1000), row(40, 30, 1004), row(41, 40, 1005)]
        let names: [Int32: String] = [10: "launchd_sim", 20: "launchd_sim", 40: "launchd_sim"]
        func held(_ since: Double) -> Double { Simulators.heldGb(since: since, rows: rows, name: { names[$0] ?? "app" }, footprint: { Double($0) }) }
        #expect(held(999_000) == 33, "that one and what is under it, not the one that was there before, nor what only has the name")
        #expect(held(400_000) == 74 && held(1_002_000) == 0 && held(1_000_900) == 33, "started in the same second")
        #expect(Simulators.heldGb(since: .infinity) == 0)
    }

    /// At any hour, and whoever's it is.
    @Test func whatAPersonWantsNowNeedsNothingElseEither() {
        let running = [t(1, ago: 30, ram: 3, uses: 0.5), t(2, ago: 40, ram: 1, uses: 1) { $0.asksCalm = true }, t(3, ago: 50, ram: 1, uses: 1)]
        for limits in [policy.busy, limits] {
            #expect(reason(t(9, ago: 1, ram: 1.5, rank: -1), running, free: 41, cpuIdle: 0, limits: limits) == nil)
            #expect(reason(t(9, ago: 1, ram: 1.5), running, free: 41, cpuIdle: 0, limits: limits)?.kind == "budget" || limits.othersFirst)
            #expect(reason(t(9, ago: 1, ram: 1.5, rank: -1), running + [t(4, ago: 1, ram: 1, rank: -1, uses: 0.1)], free: 41, limits: limits)?.kind == "room", "nor do two of them get the same gigabyte")
        }
    }

    /// hog only guesses what it needs, and there is not that much. 16 GB, 30 % kept back and the brake at 20: 1.6 GB lie between them.
    @Test func aGuessGoesInWithWhatThereIs() {
        func goes(_ guess: Double, _ free: Double, rank: Int = 1, minutes: Double = 0, _ others: [Ticket] = []) -> Double? {
            Admission.instead(of: t(9, ago: 1, ram: guess, rank: rank), among: others, machine: MachineState(totalGb: 16, freePct: free, pressure: 1), limits: limits, afterMinutes: minutes, now: Self.now)
        }
        // 1.28 GB: enough for one that takes two and a half at most, not for one that may take three and a third. That needs 1.73 GB, and one of five 3.4.
        #expect(goes(3, 38) == 1 && goes(4, 38) == nil && goes(4, 40) == nil && goes(4, 41) == 1.4 && goes(6, 51) == nil && goes(6, 52) == 2.8, "\([goes(3, 38), goes(4, 38), goes(4, 40), goes(4, 41), goes(6, 51), goes(6, 52)])")
        #expect(goes(3, 36) == nil && goes(3, 36, minutes: 99) == nil, "never with less than one")
        #expect(goes(9, 38, rank: -1) == 1, "a person wants it now")
        #expect(goes(4, 38, minutes: 0.9) == nil && goes(4, 38, minutes: 1) == 1, "nothing is going to give more back: after a minute it is no use to wait")
        let ends = t(1, ago: 30, ram: 3, rank: 4, uses: 3)
        #expect(goes(4, 38, minutes: 3, [ends]) == nil, "that one is going to: it is worth waiting for")
        // Those that stand behind wait as they always have.
        #expect(goes(3, 45, rank: 4) == nil && goes(3, 45, rank: 4, minutes: 1) == 1.9)
        #expect(goes(1.5, 46, rank: 4, minutes: 2.9, [ends]) == nil && goes(1.5, 46, rank: 4, minutes: 3, [ends]) == 1)
        #expect(goes(3, 60) == nil, "there is room for all of it")
    }

    /// The numbers in the sentence add up to what is missing, as they are shown.
    @Test func theReasonAddsUp() {
        func text(_ rank: Int, _ lang: Lang) -> String? { reason(t(9, ago: 1, ram: 1, rank: rank), [t(1, ago: 30, ram: 3, uses: 0.4), t(2, ago: 30, ram: 2.1, uses: 0.36)], free: 56.3, limits: { var l = policy.idle; l.keepFreePct = 30; return l }())?.text(lang) }
        #expect(text(1, .vi) == "cần 1,0 GB, còn thiếu 1,1 GB: máy trống 9,0 GB, chừa 4,8 GB cho máy và 4,3 GB cho các lệnh đang chạy", "\(text(1, .vi) ?? "")")
        #expect(text(1, .en) == "needs 1.0 GB, 1.1 GB short: 9.0 GB free, 4.8 GB kept back and 4.3 GB set aside for what runs", "\(text(1, .en) ?? "")")
        #expect(WaitReason.room(asked: 3, free: 7.21, kept: 4.8, claimed: 0).text(.vi) == "cần 3,0 GB, còn thiếu 0,6 GB: máy trống 7,2 GB, chừa 4,8 GB cho máy")
        #expect(WaitReason.room(asked: 1.15, free: 5.8, kept: 4.8, claimed: 0).text(.en) == "needs 1.1 GB, 0.1 GB short: 5.8 GB free, 4.8 GB kept back", "counted with what is shown, not with 1.2")
        #expect(WaitReason.room(asked: 1, free: 5.84, kept: 4.8, claimed: 0.02).text(.en) == "needs 1.0 GB, 0.1 GB short: 5.7 GB free, 4.8 GB kept back", "never short by nothing, and still they add up")
    }

    /// One waits for 3.5 GB, there are 1.4 above what is kept back, and what runs has 3.
    @Test func whoStandsBehindDoesNotSlipPast() {
        let running = t(1, ago: 30, ram: 3, rank: 4, uses: 3), other = t(2, ago: 1, ram: 3.5)
        #expect(ask(other, running, free: 39) == "room" && ask(t(3, ago: 1, ram: 1), other, running, free: 39) == "go", "anybody else may, for three minutes")
        #expect(ask(t(3, ago: 600, ram: 1, rank: 4), other, running, free: 39) == "behind1", "what it takes is a part of what the other one waits for")
        #expect(ask(t(3, ago: 600, ram: 0.9, rank: 4), other, running, free: 39) == "go", "this one has a place next to it in the end")
        #expect(ask(t(3, ago: 50, ram: 1, rank: 4), t(2, ago: 100, ram: 3.5, rank: 4), running, free: 39) == "go", "among themselves nothing has changed")
        #expect(ask(t(3, ago: 600, ram: 1, rank: 4), t(2, ago: 1, ram: 9), running, free: 62) == "go", "whoever cannot get in keeps nobody out")
        #expect(ask(t(3, ago: 600, ram: 1, rank: 4), t(2, ago: 1, ram: 1) { $0.alone = true }, running) == "behind1", "one that wants to run alone waits for everything that runs")
        #expect(ask(t(3, ago: 600, ram: 1, rank: 4), t(2, ago: 1, ram: 3.5) { $0.beat = Self.now - 30_000 }, running, free: 39) == "go", "nobody waits for one that is asleep")
    }

    /// Nor does it count when somebody asks whether waiting helps: one of theirs that wants to run alone, or has a lot more to take, is nothing that has to end first. 39 and 45 % free are 1.4 and 2.4 GB above
    /// what is kept back, 2.2 and 3.2 for one that has been first for a minute (`limits(for:)`), and three more come back.
    @Test func whatTheirsWantIsNoReasonToThinkThatWaitingIsInVain() {
        let ends = t(1, ago: 300, ram: 3, uses: 3), alone = t(3, ago: 7200, ram: 0.5, rank: 4, uses: 0.5) { $0.alone = true }, wantsMore = t(3, ago: 7200, ram: 3, rank: 4, uses: 0.5) { $0.by = nil }
        func first(_ ram: Double, lineOnly: Bool? = nil) -> Ticket { t(2, ago: 400, ram: ram) { ($0.front, $0.lineOnly) = (Self.now - 240_000, lineOnly) } }
        #expect(ask(t(9, ago: 1, ram: 1.4), first(4), ends, alone, free: 39) == "behind1" && ask(t(9, ago: 1, ram: 1.4), first(4, lineOnly: true), ends, alone, free: 39) == "go")
        #expect(ask(t(9, ago: 1, ram: 2.3), first(4), ends, wantsMore, free: 45) == "behind1" && ask(t(9, ago: 1, ram: 2.3), first(4, lineOnly: true), ends, wantsMore, free: 45) == "go")
    }

    /// A screen is being tested, or the CPU is gone.
    @Test func theOthersDoNotWaitForTheCPU() {
        let test = t(1, ago: 300, ram: 1, rank: 4, uses: 1) { $0.asksCalm = true }, beside = t(2, ago: 200, ram: 1, rank: 4, uses: 1), just = t(2, ago: 2, ram: 1, rank: 4, uses: 1), theirs = t(3, ago: 200, ram: 1, uses: 1)
        for running in [[test, beside], [test, just], [theirs], [theirs, test, beside]] { #expect(reason(t(9, ago: 1, ram: 1), running, cpuIdle: 0) == nil) }
        #expect(ask(t(9, ago: 1, ram: 1, rank: 4), test, beside, cpuIdle: 0) == "cpu" && ask(t(9, ago: 1, ram: 1, rank: 4), test, just, cpuIdle: 90) == "calm", "whoever stands behind waits as before")
        #expect(ask(t(9, ago: 1, ram: 1, rank: 3), test, just, cpuIdle: 0) == "go", "an urgent one never did")
        #expect([-1, 0, 1, 2, 3, 4, 5].map { Admission.needsCPU(t(9, ago: 1, ram: 1, rank: $0), limits) } == [false, false, false, false, false, true, true])
        #expect([-1, 0, 1, 2].map { Admission.needsCPU(t(9, ago: 1, ram: 1, rank: $0), policy.idle) } == [false, false, true, true])
        #expect([4, 3, 5].map { QueuePolicy.niceness(.busy, rank: $0) } == [20, 15, 20] && QueuePolicy.niceness(.busy, rank: 4, calm: true) == 15 && QueuePolicy.niceness(.busy, rank: 4, besideCalm: true) == 20)
        #expect(QueuePolicy.niceness(.busy, rank: 1) == 15 && QueuePolicy.niceness(.busy, rank: 0) == 10)
    }

    @Test func whenMemoryRunsShortItGivesWayBeforeTheOthers() {
        let own = t(1, ago: 900, ram: 2, rank: 4, uses: 2), other = t(2, ago: 10, ram: 2, uses: 2), stray = t(3, ago: 5, ram: 2, rank: 2, uses: 2) { $0.by = TicketStore.heir }
        #expect(Admission.givingWay([own, other, stray]).map(\.id) == [1, 3, 2])
        #expect(Admission.givingWay([t(1, ago: 900, ram: 2, rank: 4, uses: 2) { $0.firm = true }, other]).map(\.id) == [2, 1], "one that works outside is the last all the same")
    }

    /// The brake is at 20 while somebody is there and at 15 otherwise. One of theirs was let in at noon, with the lower one, and goes on at 17 %.
    @Test func thePersonsCommandDoesNotStandStillForOneOfTheirs() {
        func brake(_ rank: Int, since: Double, _ limits: QueueLimits) -> Double { policy.limits(limits, for: t(1, ago: 9, ram: 1, rank: rank, uses: 1), since: since).brakePct }
        #expect(brake(1, since: 20, limits) == 15 && brake(4, since: 20, limits) == 20 && brake(4, since: 15, limits) == 15 && brake(-1, since: 20, policy.busy) == 15)
        #expect(brake(1, since: 20, policy.busy) == 20 && brake(1, since: 15, policy.idle) == 15, "nobody works on its own: as before")
        #expect([4, 1, 0, 5, -1].map { Courtesy.rank(ofRunning: $0, isOwn: true, .busy) } == [4, 4, 3, 5, -1])
        #expect([4, 1, 3, 5, -1].map { Courtesy.rank(ofRunning: $0, isOwn: true, .idle) } == [1, 1, 0, 2, -1] && [1, 0, 2].map { Courtesy.rank(ofRunning: $0, isOwn: false, .busy) } == [1, 0, 2])
    }

    // MARK: not for ever

    /// It was told to let others go first. On a machine that always has more to do than it can there would be no end to it.
    @Test func whoLetsOthersGoFirstDoesSoForAQuarterOfAnHour() {
        #expect([0, 899_999, 900_000].map { Admission.rank(2, afterMs: $0) } == [2, 2, 1])
        #expect([0, 1].map { Admission.rank($0, afterMs: 5_000_000) } == [0, 1])
    }

    /// Looks of one command after the other, with the clock that all of them share.
    private struct Line {
        var head: Courtesy.Head? = nil
        var tickets: [Ticket]
        var each: [Int32: Courtesy] = [:]
        mutating func look(_ id: Int32, _ minutes: Double, isBehind: Bool = true, asked: Int = 1) -> Int {
            let at = CourtesyTests.now + minutes * CourtesyTests.minute, n = tickets.firstIndex { $0.id == id } ?? 0
            tickets[n].rank = each[id, default: Courtesy()].rank(asked, me: id, isBehind: isBehind, among: tickets, head: &head, now: at)
            (tickets[n].lineOnly, tickets[n].dueAt, tickets[n].beat) = (each[id]?.isDue == true ? true : nil, each[id]?.dueMs ?? tickets[n].dueAt, at)
            return tickets[n].rank
        }
        mutating func enters(_ id: Int32, _ minutes: Double) {
            each[id]?.entered(&head, now: CourtesyTests.now + minutes * CourtesyTests.minute)
            tickets.removeAll { $0.id == id }
        }
    }

    @Test func afterTenMinutesOneOfThemHasATurnThenAnother() {
        var line = Line(tickets: [t(1, ago: 20, ram: 1, rank: 4), t(2, ago: 10, ram: 1, rank: 5), t(9, ago: 1, ram: 1)])
        func both(_ from: Double, _ to: Double) -> Set<[Int]> { Set(stride(from: from, to: to, by: 0.25).map { [line.look(1, $0), line.look(2, $0, asked: 2)] }) }
        #expect(both(0, 10) == [[4, 5]])
        #expect(both(10, 13) == [[1, 5]], "its rank and its place as if nobody had sent it back, for three minutes")
        #expect(both(13, 20) == [[4, 5]], "nobody at the machine waits for it any longer, nor do they all come at once")
        #expect(both(20, 23) == [[4, 2]] && both(23, 30) == [[4, 5]] && both(30, 33) == [[1, 5]], "one that is too big to get in does not have every turn")
    }

    /// An urgent one of theirs goes first among them, and gets in at once. Every other minute there is one: that is not the turn the big one has been waiting for.
    @Test func whoComesAndGoesDoesNotTakeTheTurn() {
        var line = Line(tickets: [t(1, ago: 20, ram: 6, rank: 4)]), ranks: [Int] = []
        for m in stride(from: 0, to: 11, by: 0.25) {
            if m.truncatingRemainder(dividingBy: 2) == 1.5 {
                line.tickets.append(t(100, ago: -m * 60, ram: 1, rank: 3))
                #expect(line.look(100, m, asked: 0) == 3)
                line.enters(100, m)
                line.each[100] = nil
            }
            ranks.append(line.look(1, m))
        }
        #expect(ranks.firstIndex(of: 1) == 40, "\(ranks)")
    }

    /// 41 % of 16 GB are free, 30 % kept back: 1.76 GB, and one of theirs that runs has 2.5 GB more to take.
    @Test func itsTurnIsAPlaceInTheLineAndNothingElse() {
        func due(_ id: Int32, ram: Double) -> Ticket { t(id, ago: 700, ram: ram) { ($0.lineOnly, $0.front) = (true, Self.now) } }
        let running = t(1, ago: 30, ram: 3, rank: 4, uses: 0.5)
        #expect(ask(due(2, ram: 1), running, free: 41) == "room" && ask(t(2, ago: 700, ram: 1), running, free: 41) == "go", "two of them whose turn has come do not get the same gigabyte")
        #expect(ask(due(2, ram: 3), running, free: 80) == "budget", "it needs what those need that stand behind")
        #expect(ask(due(2, ram: 1), running, free: 80, cpuIdle: 0) == "go" && ask(t(2, ago: 700, ram: 1, rank: 4), running, free: 80, cpuIdle: 0) == "cpu", "but for the CPU: where others come all the time that is never idle")
        #expect(ask(t(9, ago: 1, ram: 1.5), due(2, ram: 1), running, free: 41) == "behind1", "what is freed is kept for it")
        #expect(ask(t(9, ago: 1, ram: 1), due(2, ram: 1), running, free: 41) == "go", "there is a place for both as soon as that one ends")
        #expect(ask(t(9, ago: 1, ram: 1), due(2, ram: 1), running, free: 60) == "behind1", "it can start right now, and it was there first")
        #expect(ask(t(9, ago: 1, ram: 1), due(2, ram: 9), running, free: 41) == "go", "whoever cannot get in keeps nobody out")
        #expect(ask(t(9, ago: 1, ram: 1, rank: -1), due(2, ram: 1), running, free: 41) == "go", "nor somebody who does not want to wait for it")
    }

    /// A session says "this one first": it goes first, and that is all. A person at the machine can let it in on the memory that is there.
    @Test func whatASessionPutsFirstOnlyGoesFirst() {
        let running = t(1, ago: 30, ram: 3, uses: 0.5), mine = t(9, ago: 1, ram: 1, rank: -1)
        func ahead(_ minutes: Double) -> Ticket { t(9, ago: 1, ram: 1, rank: Admission.rank(firstAt: Self.now - minutes * Self.minute, bySession: true)) { $0.lineOnly = true } }
        for limits in [policy.busy, limits] {
            #expect(reason(mine, [running], free: 41, limits: limits) == nil)
            #expect(reason(ahead(1), [running], free: 41, limits: limits)?.kind == "room")
            #expect(reason(t(8, ago: 100, ram: 1), [ahead(1), running], free: 41, limits: limits)?.kind == "behind1")
            #expect(reason(t(8, ago: 100, ram: 1), [ahead(4), running], free: 41, limits: limits)?.kind == "room", "for three minutes, like any turn: whoever comes after it does not wait for it for ever")
        }
        // Whatever a session puts first, and however late: a person has said what they want now.
        let pressed = t(8, ago: 100, ram: 1, rank: Admission.rank(firstAt: Self.now - 600_000))
        #expect(Admission.waiting([ahead(0), pressed]).map(\.id) == [8, 9] && Admission.waiting([t(7, ago: 900, ram: 1, rank: 0), ahead(4)]).map(\.id) == [9, 7])
    }

    /// One that never gets in has its turn again and again. A sub-agent's command gives up after nine and a half minutes and asks again, so it is always the younger one: it has the turns in between.
    @Test func whoAsksAgainAndAgainHasEveryOtherTurn() {
        var line = Line(tickets: [t(1, ago: 20, ram: 9, rank: 4), t(100, ago: 0, ram: 1, rank: 4)]), turns: [Int32] = [], agent: Int32 = 100, since = 0.0
        for m in stride(from: 0, to: 180, by: 0.25) {
            if m - since >= 9.5 {
                line.tickets.removeAll { $0.id == agent }
                (agent, since) = (agent + 1, m)
                line.tickets.append(t(agent, ago: -m * 60, ram: 1, rank: 4))
            }
            for id in [1, agent] where line.look(id, m) == 1 && turns.last != min(id, 100) { turns.append(min(id, 100)) }
        }
        #expect(turns.count > 10 && zip(turns, turns.dropFirst()).allSatisfy { $0 != $1 }, "\(turns)")
    }

    /// Whoever gets in by itself starts the next one's ten minutes, too. One that was let in from further back does not: the first of them has not had its turn.
    @Test func theClockGoesByTheFirstOfThem() {
        var line = Line(tickets: [t(1, ago: 20, ram: 6, rank: 4), t(2, ago: 10, ram: 1, rank: 4), t(3, ago: 5, ram: 1, rank: 4)])
        for m in stride(from: 0, to: 6, by: 0.25) { for id: Int32 in [1, 2, 3] { #expect(line.look(id, m) == 4) } }
        line.enters(2, 6)
        for m in stride(from: 6, to: 10, by: 0.25) { for id: Int32 in [1, 3] { #expect(line.look(id, m) == 4) } }
        line.enters(1, 9.9)
        #expect([9.9, 14, 18, 19.8].allSatisfy { line.look(3, $0) == 4 } && line.look(3, 19.91) == 1)
    }

    /// A sub-agent gives up after nine and a half minutes, does something else, and asks again: a new ticket at the end of the line.
    @Test func whoGivesUpAndAsksAgainDoesNotStartFromNothing() {
        var line = Line(tickets: [t(1, ago: 1, ram: 1, rank: 4)])
        for m in stride(from: 0, to: 9.5, by: 0.25) { #expect(line.look(1, m) == 4) }
        line.tickets = [t(2, ago: 0, ram: 1, rank: 4)]
        #expect(line.look(2, 9.9) == 4 && line.look(2, 10) == 1)
        line.tickets = [t(3, ago: 0, ram: 1, rank: 4)]
        #expect(line.look(3, 16) == 4 && line.look(3, 17) == 4, "for six minutes nobody of them wanted anything: that is a new line")
        for m in stride(from: 17.25, to: 26, by: 0.25) { #expect(line.look(3, m) == 4) }
        #expect(line.look(3, 26) == 1)
    }

    @Test func onlyWhileSomebodyIsThereAndWhateverTheClockDoes() {
        var lunch = Line(tickets: [t(1, ago: 1, ram: 1, rank: 4)])
        #expect(lunch.look(1, 0) == 4 && lunch.look(1, 4) == 4 && lunch.look(1, 5, isBehind: false) == 1 && lunch.look(1, 60, isBehind: false) == 1)
        // For one look its ticket still says that it stands in its own place, so it is not the first of them yet.
        #expect(lunch.look(1, 60.95) == 4 && lunch.look(1, 61) == 4 && lunch.look(1, 65) == 4 && lunch.look(1, 69) == 4 && lunch.look(1, 71) == 1, "ten minutes from there on")
        #expect(lunch.look(1, 72, isBehind: false) == 1 && lunch.look(1, 73) == 4, "nor is it done with it for the whole day")
        var clock = Line(tickets: [t(1, ago: 1, ram: 1, rank: 4)])
        #expect(clock.look(1, 60) == 4 && clock.look(1, 0) == 4 && clock.look(1, 4) == 4 && clock.look(1, 8) == 4 && clock.look(1, 10) == 1, "somebody set the clock back by an hour")
        // The machine slept: its own ticket on the disk looks as if nobody watched over it any more.
        var asleep = Line(tickets: [t(1, ago: 1, ram: 1, rank: 4), t(2, ago: 0, ram: 1, rank: 4)])
        #expect(asleep.look(1, 0) == 4 && asleep.look(1, 4) == 4 && asleep.look(1, 8) == 4 && asleep.look(1, 10) == 1)
        // A clock that says the line began tomorrow.
        var tomorrow = Line(head: .init(since: Self.now + 60 * Self.minute, beat: Self.now), tickets: [t(1, ago: 1, ram: 1, rank: 4)])
        #expect(tomorrow.look(1, 0) == 4 && tomorrow.look(1, 4) == 4 && tomorrow.look(1, 8) == 4 && tomorrow.look(1, 10) == 1)
        // Whoever stands in front of it hangs: it is the first of those that can go.
        var hangs = Line(tickets: [t(7, ago: 900, ram: 1, rank: 4) { $0.beat = 1 }, t(1, ago: 1, ram: 1, rank: 4)])
        #expect(hangs.look(1, 0) == 4 && hangs.look(1, 4) == 4 && hangs.look(1, 8) == 4 && hangs.look(1, 10) == 1)
    }

    @Test func theClockIsAFileThatMayBeAnything() throws {
        let store = TicketStore(directory: NSTemporaryDirectory() + "hog-courtesy-\(UUID().uuidString)")
        #expect(store.courtesy() == nil && store.prepare())
        defer { try? FileManager.default.removeItem(atPath: store.directory) }
        let head = Courtesy.Head(since: 1_800_000_000_123, beat: 1_800_000_456_789)
        store.save(head)
        #expect(store.courtesy() == head && store.all().isEmpty)
        #expect(try FileManager.default.contentsOfDirectory(atPath: store.directory) == ["behind"], "nothing is left lying about")
        for junk in ["", "1", "x y", "1 2 3", "nan 1", "inf inf", String(repeating: "1 ", count: 80)] {
            try Data(junk.utf8).write(to: URL(fileURLWithPath: store.directory + "/behind"))
            #expect(store.courtesy() == nil, "\(junk)")
        }
        // The other tool that shares the queue writes it the same way.
        try Data("1800000000123 1800000456789\n".utf8).write(to: URL(fileURLWithPath: store.directory + "/behind"))
        #expect(store.courtesy() == head)
    }

    // MARK: the settings

    @Test func whichSessionsWorkOnTheirOwn() throws {
        let dir = NSTemporaryDirectory() + "hog-courtesy-\(UUID().uuidString)", box = dir + "/box"
        for d in ["/box/work", "/box2"] { try FileManager.default.createDirectory(atPath: dir + d, withIntermediateDirectories: true) }
        defer { try? FileManager.default.removeItem(atPath: dir) }
        try FileManager.default.createSymbolicLink(atPath: dir + "/link", withDestinationPath: box)
        var p = QueuePolicy()
        #expect(p.unattended.isEmpty && !p.isUnattended([box]), "nobody, as long as nobody says so")
        for named in [box, box + "/", dir + "/link", box + "/work/.."] {
            p.unattended = ["", "no/path", named]
            #expect(p.isUnattended([box]) && p.isUnattended([box + "/work"]) && p.isUnattended(["/usr", dir + "/link/work"]), "\(named)")
            #expect(!p.isUnattended([dir + "/box2"]) && !p.isUnattended([dir]) && !p.isUnattended([]) && !p.isUnattended([""]))
        }
        p.unattended = ["/not/there/"]
        #expect(p.isUnattended(["/not/there"]) && p.isUnattended(["/not/there/x"]) && !p.isUnattended(["/not"]))
        p.unattended = ["~"]
        #expect(p.isUnattended([NSHomeDirectory()]) && !p.isUnattended(["/usr"]))
        p.unattended = ["/"]
        #expect(p.isUnattended(["/usr"]))
        let read = QueuePolicy.load(environment: ["HOG_QUEUE_POLICY": #"{"unattended": ["/a", "~/b"], "busyHours": {"days": [0, 1, 2, 3, 4, 5, 6], "ranges": [["09:00", "17:00"]]}}"#])
        #expect(read.warning == nil && read.policy.unattended == ["/a", "~/b"])
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = .gmt
        func others(_ p: QueuePolicy, _ hour: Double) -> Bool { p.mode(at: Date(timeIntervalSince1970: 1_800_000_000 - 1_800_000_000.truncatingRemainder(dividingBy: 86_400) + hour * 3600), calendar: utc).limits.othersFirst }
        #expect(others(read.policy, 10) && !others(read.policy, 20), "only while somebody is there")
        p.busyHours = read.policy.busyHours
        p.unattended = []
        #expect(!others(p, 10))
        #expect(String(decoding: try JSONEncoder().encode(read.policy.mode(at: Date()).limits), as: UTF8.self).contains("othersFirst") == false, "it is no setting")
        #expect(QueuePolicy.load(environment: ["HOG_QUEUE_POLICY": #"{"unattended": "/a"}"#]).warning != nil)
    }

    /// Whoever runs this may sit in a session or not: only what is below the test counts.
    @Test func whatAPersonStartedBelongsToNoSession() throws {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sleep"); p.arguments = ["30"]
        p.currentDirectoryURL = URL(fileURLWithPath: "/usr")
        try p.run()
        defer { p.terminate() }
        let above = Courtesy.folders(of: getpid(), [:])
        #expect(Courtesy.folders(of: p.processIdentifier, [:]) == above)
        guard above.isEmpty else { return }
        #expect(Courtesy.folders(of: p.processIdentifier, ["CLAUDECODE": "1"]) == ["/usr"], "its session is gone: where it runs is all there is to go by")
        #expect(Courtesy.folders(of: p.processIdentifier, ["CLAUDE_PID": "\(getpid())"]).isEmpty && Courtesy.folders(of: p.processIdentifier, ["CLAUDE_PID": "x"]).isEmpty, "that is no session")
    }

    // MARK: hours of it

    struct Job {
        var ticket: Ticket, courtesy = Courtesy(), isIn = false, asked: Double
        let uses: Double, lasts: Double, isOwn: Bool, givesUp: Bool
    }
    struct Waits { var others: [Double] = [], own: [Double] = [], lowest = 100.0, notYet = 0 }

    /// Everybody looks every other second, as they do. Minutes from when each was first asked for until it got in. `givesUp`: a sub-agent's, it waits for nine and a half minutes, and is asked for again
    /// half a minute later. A line that only gets longer ends it: what is in it then never got in.
    private func hours(_ given: [Job], courtesy: Bool = true, free: Double = 62, minutes: Double = 900) -> Waits {
        var jobs = given, now = 1000.0, out = Waits(), limits = policy.busy, head: Courtesy.Head?, next: Int32 = 1000
        (limits.budgetPct, limits.othersFirst) = (35, courtesy)
        for n in jobs.indices where !courtesy { jobs[n].ticket.rank = 1 }
        while now < minutes * Self.minute, jobs.contains(where: { !$0.isIn }), jobs.count(where: { !$0.isIn && $0.ticket.at <= now }) < 80 {
            jobs.removeAll { j in j.ticket.since.map { now - $0 >= j.lasts } ?? false }
            // It takes what it needs in the first three quarters of a minute, not at once: what is promised twice until then shows afterwards.
            for n in jobs.indices { if let since = jobs[n].ticket.since { jobs[n].ticket.used = jobs[n].uses * min(1, (now - since) / 45_000); jobs[n].ticket.peak = jobs[n].ticket.used } }
            let held = jobs.reduce(0) { $0 + ($1.ticket.used ?? 0) }, machine = MachineState(totalGb: 16, freePct: free - held / 16 * 100, pressure: 1, cpuIdlePct: 50)
            out.lowest = min(out.lowest, free - held / 16 * 100)
            for n in jobs.indices where !jobs[n].isIn && jobs[n].ticket.at <= now {
                let all = jobs.map(\.ticket).filter { $0.at <= now }, isBehind = courtesy && jobs[n].isOwn
                jobs[n].ticket.beat = now
                jobs[n].ticket.rank = jobs[n].courtesy.rank(1, me: jobs[n].ticket.id, isBehind: isBehind, among: all, head: &head, now: now)
                (jobs[n].ticket.lineOnly, jobs[n].ticket.dueAt) = (jobs[n].courtesy.isDue ? true : nil, jobs[n].courtesy.dueMs ?? jobs[n].ticket.dueAt)
                let me = jobs[n].ticket
                if Admission.decide(me, among: all, machine: machine, policy: policy, mode: .busy, limits: limits, now: now) == nil {
                    (jobs[n].ticket.state, jobs[n].ticket.since, jobs[n].ticket.front, jobs[n].ticket.used, jobs[n].isIn) = (.running, now, nil, 0, true)
                    if isBehind { jobs[n].courtesy.entered(&head, now: now); (jobs[n].ticket.rank, jobs[n].ticket.lineOnly) = (1 + Courtesy.behind, nil) }
                    let waited = (now - jobs[n].asked) / Self.minute
                    if jobs[n].isOwn { out.own.append(waited) } else { out.others.append(waited) }
                } else if jobs[n].givesUp, now - me.at >= 9.5 * Self.minute {
                    next += 1
                    jobs[n].ticket = Ticket(id: next, rank: isBehind ? 1 + Courtesy.behind : 1, at: now + 30_000, ram: me.ram, name: me.name, by: "hog")
                    jobs[n].courtesy = Courtesy()
                } else if me.front == nil, Admission.waiting(all).first?.id == me.id || Admission.first(all, machine: machine, limits: limits, now: now)?.id == me.id {
                    jobs[n].ticket.front = now
                }
            }
            now += 2000
        }
        out.notYet = jobs.filter { !$0.isIn }.count
        return out
    }

    private func job(_ id: Int32, at: Double, ram: Double, minutes: Double, isOwn: Bool, givesUp: Bool = false) -> Job {
        let at = 1000 + at * Self.minute
        return Job(ticket: Ticket(id: id, rank: isOwn ? 4 : 1, at: at, ram: ram, name: "c\(id)", by: "hog"), asked: at, uses: ram * 0.7, lasts: minutes * Self.minute, isOwn: isOwn, givesUp: givesUp)
    }

    /// A morning with more to do than the machine can: the others' commands are short, the sessions' own ones longer, and half of those are asked for by sub-agents.
    private func morning(_ seed: UInt64) -> [Job] {
        var random = QueueSimulationTests.Random(state: seed), jobs: [Job] = []
        for id in 1...90 as ClosedRange<Int32> {
            let isOwn = Double.random(in: 0...1, using: &random) < 0.5
            jobs.append(job(id, at: Double.random(in: 0...60, using: &random), ram: Double.random(in: 0.5...(isOwn ? 3 : 2.5), using: &random).rounded(.up),
                            minutes: Double.random(in: 0.2...(isOwn ? 4 : 1.5), using: &random), isOwn: isOwn, givesUp: isOwn && id % 2 == 0))
        }
        return jobs
    }

    @Test func theOthersHardlyWaitAndEverybodyGetsIn() {
        var with = Waits(), without = Waits()
        for seed in 1...12 as ClosedRange<UInt64> {
            for on in [true, false] {
                let w = hours(morning(seed), courtesy: on)
                #expect(w.notYet == 0, "seed \(seed): \(w.notYet) never got in")
                if on { with.others += w.others; with.own += w.own; with.lowest = min(with.lowest, w.lowest) } else { without.others += w.others; without.own += w.own }
            }
        }
        func mean(_ v: [Double]) -> Double { v.reduce(0, +) / Double(max(v.count, 1)) }
        let text = String(format: "minutes in line: others %.1f instead of %.1f, at most %.0f instead of %.0f; own %.1f instead of %.1f, at most %.0f instead of %.0f; lowest %.0f %%",
                          mean(with.others), mean(without.others), with.others.max() ?? 0, without.others.max() ?? 0, mean(with.own), mean(without.own), with.own.max() ?? 0, without.own.max() ?? 0, with.lowest)
        print(text)
        #expect(mean(with.others) < mean(without.others) * 0.25, "\(text)")
        #expect((with.own.max() ?? 0) < (without.own.max() ?? 0) * 1.5, "\(text)")
        #expect(with.lowest > 20, "\(text)")
    }

    /// Others without a pause, two at a time and the next one there before one of them has ended: every place that is freed is wanted by one of them. For hours nothing else would ever get in.
    @Test(arguments: [(1.0, false), (3, false), (1, true), (3, true)]) func amongOthersWithoutEndEachOfThemGetsInAllTheSame(ram: Double, givesUp: Bool) {
        let others = (0..<300).map { job(100 + $0, at: Double($0) * 0.75, ram: 2.5, minutes: 1.4, isOwn: false) }, own = (0..<4).map { job(1 + $0, at: 5, ram: ram, minutes: 3, isOwn: true, givesUp: givesUp) }
        let w = hours(others + own, minutes: 300), waited = w.own.sorted()
        #expect(waited.count == 4 && (waited.last ?? 999) < 50, "\(waited)")
        #expect((w.others.max() ?? 999) < 5, "and nobody at the machine waits for long: \(w.others.max() ?? .nan)")
    }
}

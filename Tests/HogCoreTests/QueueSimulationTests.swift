import Foundation
import Testing
@testable import HogCore

/// Hundreds of made-up machines with several commands on them, each let in by the queue and watched by its own guard, as in real life: they see each other only through
/// their tickets, and those are up to a second old. The free level is a whole number that flickers and lags behind what commands give back, as macOS tells it; some
/// commands never asked the queue; some watchers stand still for a while; some commands take seconds to end. What must hold whatever happens is checked; nothing real is
/// run or stopped.
@Suite struct QueueSimulationTests {
    struct Random: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
    }

    struct Command {
        var ticket: Ticket, guardian: JobGuard
        let worksOutside: Bool, isStray: Bool, wants: Double, target: Double, perSecond: Double, lasts: Double, endsWithin: Double
        /// What its caller said it needs; `nil` = hog guesses. Often too little.
        let promised: Double?
        /// When it was let in.
        var begins = Double.infinity
        /// Ctrl-Z in its terminal: in this time the command stands still, and so does whoever watches it.
        let asleep: ClosedRange<Double>?
        var used = 0.05, ran = 0.0
        var isPaused = false, pausedAt = 0.0, longestPause = 0.0, goneAt: Double?, stopped = false, written = -Double.infinity
        var isAlive: Bool { goneAt == nil }
    }

    struct Outcome {
        var lowest = 100.0, below3 = 0.0, stoppedOutsideTooEarly = 0, atOnce = 0, forNothing = 0, longestOutsidePause = 0.0, left: [String] = [], stopped = 0, stoppedOutside = 0, paused = 0, tooLong = 0
        /// Took more than their callers said, and ended by themselves all the same.
        var overAndFine = 0
        /// Took everything there was, faster than anybody could wait for its turn.
        var ranAway = 0
        /// Stopped although they took no more than was said for them, or guessed.
        var honest = 0
        var stops: [Double] = []
    }

    static let step = 50.0, totalGb = 16.0
    let limits = QueueLimits(budgetPct: 60, keepFreePct: 20, brakePct: 15)

    /// `dips`: the level drops by a few points for a moment, again and again, and nothing is behind it. `courtesy`: somebody is at the machine, and half of the commands are those of sessions that work on
    /// their own (`Courtesy`). The other half gets in on the memory that is there, whatever those have asked for and are still going to take.
    func run(_ seed: UInt64, dips: Bool = false, courtesy: Bool = false) -> Outcome {
        var random = Random(state: seed), out = Outcome(), limits = limits
        limits.othersFirst = courtesy
        // Apps of the person: they hold a part, and may take more while the commands run.
        let apps = Double.random(in: 5...10, using: &random), appsGrow = Double.random(in: 0...1.5, using: &random), appsAt = Double.random(in: 5000...60_000, using: &random)
        var commands = (1...Int32.random(in: 2...6, using: &random)).map { id in
            let wants = Double.random(in: 0...60_000, using: &random).rounded(), outside = Double.random(in: 0...1, using: &random) < 0.3
            let sleepsAt = Double.random(in: 0...60_000, using: &random), sleeps = Double.random(in: 0...1, using: &random) < 0.1
            let isStray = Double.random(in: 0...1, using: &random) < 0.15, explodes = Double.random(in: 0...1, using: &random) < 0.04
            let target = explodes ? 14 : Double.random(in: 0.1...4, using: &random), perSecond = explodes ? Double.random(in: 3...13, using: &random) : Double.random(in: 0.05...2.5, using: &random)
            let promised = isStray || Double.random(in: 0...1, using: &random) < 0.4 ? nil : explodes ? 2 : max(0.2, target * Double.random(in: 0.5...1.6, using: &random))
            // Drawn in any case: with and without it these are the same commands on the same machines.
            let isOwn = Bool.random(using: &random) && courtesy
            return Command(ticket: Ticket(id: id, rank: (isStray ? 2 : 1) + (isOwn ? Courtesy.behind : 0), at: wants, ram: promised ?? 3, name: "c\(id)", soft: promised == nil ? true : nil, by: isStray ? TicketStore.heir : "hog"),
                           guardian: JobGuard(me: id, askedGb: promised ?? 3, soft: promised == nil, fromNothing: true, startedMs: wants), worksOutside: outside, isStray: isStray, wants: wants,
                           target: target, perSecond: perSecond, lasts: Double.random(in: 10_000...90_000, using: &random),
                           endsWithin: Double.random(in: 0...1, using: &random) < 0.8 ? 400 : 4000, promised: promised,
                           asleep: sleeps ? sleepsAt...(sleepsAt + Double.random(in: 5000...60_000, using: &random)) : nil)
        }
        var ms = 0.0, lagging = 100.0, dipUntil = 0.0, dip = 0.0, lastSeconds: [Double] = [], urgentFor = 0.0
        // Where the person's apps leave no room nobody ever gets in: after a while no new ones.
        while ms < 4_000_000, commands.contains(where: { $0.isAlive && ($0.begins <= ms || ms < 1_500_000) }) {
            // What a stopped command held is gone a moment later.
            let held = commands.filter { $0.begins <= ms && ($0.goneAt ?? .infinity) > ms }.reduce(0) { $0 + $1.used }
            let takes = apps + (ms > appsAt ? min(appsGrow, (ms - appsAt) / 4000) : 0)
            let free = max(0, 100 - (takes + held) / Self.totalGb * 100)
            out.lowest = min(out.lowest, free)
            if free < 3 { out.below3 += Self.step }
            // The level macOS tells falls at once, and takes a second or so to rise.
            lagging = free < lagging ? free : lagging + (free - lagging) * Self.step / 800
            if dips, ms >= dipUntil + 3000, Double.random(in: 0...1, using: &random) < 0.02 { (dipUntil, dip) = (ms + 300, Double.random(in: 1...6, using: &random)) }
            let told = max(0, (lagging - (ms < dipUntil ? dip : 0) + Double.random(in: -0.6...0.6, using: &random)).rounded())
            lastSeconds = lastSeconds.suffix(Int(3000 / Self.step) - 1) + [told]
            urgentFor = told < limits.floorPct ? urgentFor + Self.step : 0
            let machine = MachineState(totalGb: Self.totalGb, freePct: told, pressure: told < limits.brakePct ? 2 : 1)
            // Who waits looks every two seconds, and after a while takes what there is (`QueueRunner.takeWhatThereIs`).
            for n in commands.indices where commands[n].begins == .infinity && commands[n].wants <= ms && ms < 1_500_000 && (commands[n].isStray || Int(ms) % 2000 == Int(commands[n].ticket.id) * 100) {
                let tickets = commands.filter { $0.isAlive && $0.wants <= ms }.map(\.ticket), others = tickets.filter { $0.id != commands[n].ticket.id }
                if commands[n].promised == nil, let less = Admission.instead(of: commands[n].ticket, among: others, machine: machine, limits: limits, afterMinutes: (ms - commands[n].wants) / 60_000, now: ms) { commands[n].ticket.ram = less }
                if commands[n].isStray || Admission.decide(commands[n].ticket, among: tickets, machine: machine, policy: QueuePolicy(), mode: .idle, limits: limits, now: ms) == nil {
                    (commands[n].begins, commands[n].ticket.state, commands[n].ticket.since) = (ms, .running, ms)
                    commands[n].guardian = JobGuard(me: commands[n].ticket.id, askedGb: commands[n].promised ?? commands[n].ticket.ram, soft: commands[n].promised == nil, guessedGb: 3, fromNothing: true, startedMs: ms)
                } else if commands[n].ticket.front == nil, Admission.waiting(tickets).first?.id == commands[n].ticket.id { commands[n].ticket.front = ms }
            }
            for n in commands.indices where commands[n].isAlive && commands[n].begins <= ms {
                if commands[n].asleep?.contains(ms) == true { continue }
                if !commands[n].isPaused {
                    commands[n].used = min(commands[n].target, commands[n].used + commands[n].perSecond * Self.step / 1000)
                    commands[n].ran += Self.step
                    if commands[n].ran >= commands[n].lasts {
                        commands[n].goneAt = ms
                        if let promised = commands[n].promised, commands[n].used > promised * 1.1 { out.overAndFine += 1 }
                        continue
                    }
                }
                if ms - commands[n].written >= 1000 { (commands[n].ticket.used, commands[n].ticket.beat, commands[n].written) = (commands[n].used, max(ms, 1), ms) }
                commands[n].ticket.firm = commands[n].worksOutside ? true : nil
                let tickets = commands.filter { $0.begins <= ms && ($0.isAlive || $0.stopped && ($0.goneAt ?? 0) > ms) }.map(\.ticket)
                var i = JobGuard.Input(ms: ms, usedGb: commands[n].used, cpuS: ms / 1000, machine: machine, limits: limits)
                i.worksOutside = commands[n].worksOutside
                let action = commands[n].guardian.step(i, tickets: { tickets })
                commands[n].ticket.over = commands[n].guardian.isOver ? true : nil
                switch action {
                case .pause:
                    out.paused += 1
                    (commands[n].isPaused, commands[n].pausedAt, commands[n].ticket.frozen, commands[n].written) = (true, ms, true, -.infinity)
                case .resume:
                    (commands[n].isPaused, commands[n].ticket.frozen, commands[n].written) = (false, nil, -.infinity)
                    commands[n].longestPause = max(commands[n].longestPause, ms - commands[n].pausedAt)
                case .stop(let reason):
                    if case .ranAway = reason {
                        out.ranAway += 1
                        // Not while it only takes what was said for it and the machine has plenty, nor before what another one gave back can be seen in the level.
                        if commands[n].used <= commands[n].promised ?? 3, told >= 20 || free - lagging > 0.5 { out.forNothing += 1 }
                    } else if commands[n].worksOutside {
                        out.stoppedOutside += 1
                        if commands.contains(where: { $0.isAlive && $0.begins <= ms && !$0.worksOutside && $0.used >= 0.6 && ms - $0.begins > 2000 && $0.asleep == nil }) { out.stoppedOutsideTooEarly += 1 }
                    }
                    // With the machine about to go down the next one waits two seconds for the one before, not until it has cleaned up.
                    if commands.contains(where: { $0.ticket.id != commands[n].ticket.id && $0.stopped && ($0.goneAt ?? 0) > ms && !(urgentFor > 0 && ms - ($0.ticket.leaving ?? ms) >= 2000) }) { out.atOnce += 1 }
                    // One bad number is no reason, nor is one that comes before the last stop can be seen in it.
                    if case .machineLow = reason {
                        let isShort = lastSeconds.reduce(0, +) / Double(lastSeconds.count) < limits.brakePct + 0.5 || urgentFor >= 900
                        if !isShort || commands[n].isPaused && ms - commands[n].pausedAt < 1900 { out.forNothing += 1 }
                        out.stops.append(ms)
                    }
                    if case .pausedTooLong = reason { out.tooLong += 1 }
                    if case .overAsked = reason { Issue.record("nobody is stopped for taking more than was said") }
                    out.stopped += 1
                    if commands[n].used <= (commands[n].promised ?? 3) * 1.1 { out.honest += 1 }
                    commands[n].longestPause = commands[n].isPaused ? max(commands[n].longestPause, ms - commands[n].pausedAt) : commands[n].longestPause
                    // It takes a while to end; its ticket says so.
                    (commands[n].goneAt, commands[n].stopped, commands[n].ticket.frozen, commands[n].ticket.leaving) = (ms + commands[n].endsWithin, true, true, ms)
                case .share(let gb): commands[n].ticket.ram = gb
                case .idle, .none: break
                }
            }
            ms += Self.step
        }
        out.longestOutsidePause = commands.filter { $0.worksOutside && $0.asleep == nil }.map(\.longestPause).max() ?? 0
        out.left = commands.filter { $0.isAlive && $0.begins <= ms }.map { "\($0.ticket.id) paused: \($0.isPaused) since \($0.pausedAt), used \($0.used)" }
        return out
    }

    @Test(arguments: [(false, false), (true, false), (false, true)]) func whateverHappensTheMachineStaysUpAndNothingIsForgotten(dips: Bool, courtesy: Bool) {
        var all: [(seed: UInt64, out: Outcome)] = []
        for seed in 1...200 as ClosedRange<UInt64> { all.append((seed, run(seed, dips: dips, courtesy: courtesy))) }
        func seeds(_ bad: (Outcome) -> Bool) -> [UInt64] { all.filter { bad($0.out) }.map(\.seed) }
        #expect(seeds { !$0.left.isEmpty }.isEmpty, "every command ends or is stopped; nothing stays paused: \(all.filter { !$0.out.left.isEmpty }.map { "\($0.seed) \($0.out.left)" }.prefix(5))")
        #expect(seeds { $0.stoppedOutsideTooEarly > 0 }.isEmpty, "what works outside goes last: \(seeds { $0.stoppedOutsideTooEarly > 0 })")
        #expect(seeds { $0.atOnce > 0 }.isEmpty, "one at a time: \(seeds { $0.atOnce > 0 })")
        #expect(seeds { $0.forNothing > 0 }.isEmpty, "never for a number that only flickered: \(seeds { $0.forNothing > 0 })")
        #expect(seeds { zip($0.stops, $0.stops.dropFirst()).contains { $1 - $0 < 1000 } }.isEmpty, "each stop is seen before the next one")
        #expect(all.reduce(0) { $0 + $1.out.tooLong } == 0, "nobody stands still for 15 minutes only to be stopped then")
        #expect(all.reduce(0) { $0 + $1.out.overAndFine } > 40, "\(all.reduce(0) { $0 + $1.out.overAndFine })")
        // Three seconds, or up to six while another one gives memory back.
        #expect(seeds { $0.longestOutsidePause > 6100 }.isEmpty && seeds { $0.longestOutsidePause > 3100 }.count < 10, "never paused for long: \(all.map(\.out.longestOutsidePause).sorted().suffix(5))")
        // Apps alone can fill the machine; hog does not close those.
        #expect(seeds { $0.below3 > 3000 }.isEmpty, "\(seeds { $0.below3 > 3000 })")
        let touched = all.filter { $0.out.paused > 0 }.count, stopped = all.reduce(0) { $0 + $1.out.stopped }
        #expect(touched > 50 && stopped > 20, "the scenarios are hard enough to mean something: \(touched) machines short of memory, \(stopped) commands stopped")
        print("simulated\(dips ? " with dips" : courtesy ? " with others first" : ""): \(touched) of \(all.count) machines ran short, \(all.reduce(0) { $0 + $1.out.paused }) pauses, \(stopped) stopped, \(all.reduce(0) { $0 + $1.out.stoppedOutside }) of them working outside, \(all.reduce(0) { $0 + $1.out.ranAway }) that ran away, \(all.reduce(0) { $0 + $1.out.overAndFine }) took more than they said and ended by themselves, lowest \(all.map(\.out.lowest).min() ?? 0) %, below 3 % for \(all.map(\.out.below3).max() ?? 0) ms at most")
    }
}

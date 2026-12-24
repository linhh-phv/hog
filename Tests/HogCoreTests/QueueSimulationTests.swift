import Foundation
import Testing
@testable import HogCore

/// Hundreds of made-up machines with several commands on them, each watched by its own guard, as in real life: they see each other only through their
/// tickets, and those are up to a second old. What must hold whatever happens is checked; nothing real is run or stopped.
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
        let worksOutside: Bool, begins: Double, target: Double, perSecond: Double, lasts: Double
        var used = 0.05, ran = 0.0
        var isPaused = false, pausedAt = 0.0, longestPause = 0.0, goneAt: Double?, stopped = false, written = -Double.infinity
        var isAlive: Bool { goneAt == nil }
    }

    struct Outcome {
        var lowest = 100.0, below3 = 0.0, stoppedOutsideTooEarly = 0, atOnce = 0, longestOutsidePause = 0.0, left: [String] = [], stopped = 0, stoppedOutside = 0, paused = 0
    }

    static let step = 50.0, totalGb = 16.0
    let limits = QueueLimits(budgetPct: 60, keepFreePct: 20, brakePct: 15)

    func run(_ seed: UInt64) -> Outcome {
        var random = Random(state: seed), out = Outcome()
        // Apps of the person: they hold a part, and may take more while the commands run.
        let apps = Double.random(in: 5...10, using: &random), appsGrow = Double.random(in: 0...1.5, using: &random), appsAt = Double.random(in: 5000...60_000, using: &random)
        var commands = (1...Int32.random(in: 2...6, using: &random)).map { id in
            let begins = Double.random(in: 0...30_000, using: &random), outside = Double.random(in: 0...1, using: &random) < 0.3
            return Command(ticket: Ticket(id: id, state: .running, at: begins, ram: 3, name: "c\(id)", since: begins, soft: true, by: "hog"),
                           guardian: JobGuard(me: id, askedGb: 3, soft: true, startedMs: begins), worksOutside: outside, begins: begins,
                           target: Double.random(in: 0.1...4, using: &random), perSecond: Double.random(in: 0.05...2.5, using: &random), lasts: Double.random(in: 10_000...90_000, using: &random))
        }
        var ms = 0.0
        while ms < 2_000_000, commands.contains(where: \.isAlive) || ms < 30_000 {
            // What a stopped command held is gone a moment later.
            let held = commands.filter { $0.begins <= ms && ($0.goneAt ?? .infinity) > ms }.reduce(0) { $0 + $1.used }
            let takes = apps + (ms > appsAt ? min(appsGrow, (ms - appsAt) / 4000) : 0)
            let free = max(0, 100 - (takes + held) / Self.totalGb * 100)
            out.lowest = min(out.lowest, free)
            if free < 3 { out.below3 += Self.step }
            for n in commands.indices where commands[n].isAlive && commands[n].begins <= ms {
                if !commands[n].isPaused {
                    commands[n].used = min(commands[n].target, commands[n].used + commands[n].perSecond * Self.step / 1000)
                    commands[n].ran += Self.step
                    if commands[n].ran >= commands[n].lasts { commands[n].goneAt = ms; continue }
                }
                if ms - commands[n].written >= 1000 { (commands[n].ticket.used, commands[n].written) = (commands[n].used, ms) }
                commands[n].ticket.firm = commands[n].worksOutside ? true : nil
                let tickets = commands.filter { $0.begins <= ms && ($0.isAlive || $0.ticket.leaving.map { ms - $0 < 500 } ?? false) }.map(\.ticket)
                var i = JobGuard.Input(ms: ms, usedGb: commands[n].used, cpuS: ms / 1000, machine: MachineState(totalGb: Self.totalGb, freePct: free), limits: limits)
                i.worksOutside = commands[n].worksOutside
                switch commands[n].guardian.step(i, tickets: { tickets }) {
                case .pause:
                    out.paused += 1
                    (commands[n].isPaused, commands[n].pausedAt, commands[n].ticket.frozen) = (true, ms, true)
                case .resume:
                    (commands[n].isPaused, commands[n].ticket.frozen) = (false, nil)
                    commands[n].longestPause = max(commands[n].longestPause, ms - commands[n].pausedAt)
                case .stop(let reason):
                    if commands[n].worksOutside {
                        out.stoppedOutside += 1
                        if commands.contains(where: { $0.isAlive && $0.begins <= ms && !$0.worksOutside && $0.used >= 0.6 && ms - $0.begins > 2000 }) { out.stoppedOutsideTooEarly += 1 }
                    }
                    // Two that were paused together may both have been paused for too long.
                    if case .machineLow = reason, commands.contains(where: { $0.ticket.id != commands[n].ticket.id && $0.ticket.leaving.map { ms - $0 < 400 } ?? false }) { out.atOnce += 1 }
                    out.stopped += 1
                    commands[n].longestPause = commands[n].isPaused ? max(commands[n].longestPause, ms - commands[n].pausedAt) : commands[n].longestPause
                    // It takes a while to end; its ticket says so.
                    (commands[n].goneAt, commands[n].stopped, commands[n].ticket.frozen, commands[n].ticket.leaving) = (ms + 400, true, true, ms)
                case .share(let gb): commands[n].ticket.ram = gb
                case .idle, .none: break
                }
            }
            ms += Self.step
        }
        out.longestOutsidePause = commands.filter(\.worksOutside).map(\.longestPause).max() ?? 0
        out.left = commands.filter(\.isAlive).map { "\($0.ticket.id) paused: \($0.isPaused)" }
        return out
    }

    @Test func whateverHappensTheMachineStaysUpAndNothingIsForgotten() {
        var all: [(seed: UInt64, out: Outcome)] = []
        for seed in 1...200 as ClosedRange<UInt64> { all.append((seed, run(seed))) }
        func seeds(_ bad: (Outcome) -> Bool) -> [UInt64] { all.filter { bad($0.out) }.map(\.seed) }
        #expect(seeds { !$0.left.isEmpty }.isEmpty, "every command ends or is stopped; nothing stays paused: \(all.filter { !$0.out.left.isEmpty }.map { "\($0.seed) \($0.out.left)" }.prefix(5))")
        #expect(seeds { $0.stoppedOutsideTooEarly > 0 }.isEmpty, "what works outside goes last")
        #expect(seeds { $0.atOnce > 0 }.isEmpty, "one at a time: \(seeds { $0.atOnce > 0 })")
        #expect(seeds { $0.longestOutsidePause > 3100 }.isEmpty, "never paused for long")
        // Apps alone can fill the machine; hog does not close those.
        #expect(seeds { $0.below3 > 3000 }.isEmpty, "\(seeds { $0.below3 > 3000 })")
        let touched = all.filter { $0.out.paused > 0 }.count, stopped = all.reduce(0) { $0 + $1.out.stopped }
        #expect(touched > 50 && stopped > 20, "the scenarios are hard enough to mean something: \(touched) machines short of memory, \(stopped) commands stopped")
        print("simulated: \(touched) of \(all.count) machines ran short, \(stopped) stopped, \(all.reduce(0) { $0 + $1.out.stoppedOutside }) of them working outside, lowest \(all.map(\.out.lowest).min() ?? 0) %, below 3 % for \(all.map(\.out.below3).max() ?? 0) ms at most")
    }
}

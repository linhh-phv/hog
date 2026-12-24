import Foundation

/// How hard the machine works, from 0 (idle) to 1 (at its limit): the worse of the CPU and memory. Pure.
public enum MachineLoad {
    /// With this share of RAM free, memory is no concern at all.
    public static let comfortableFreePct = 60.0

    /// Memory counts from comfortable down to the queue's brake, the level where running commands are paused. What could not be
    /// measured is left out; `nil` when nothing could.
    public static func level(cpuBusyPct: Double?, freePct: Double?, brakePct: Double) -> Double? {
        let cpu = cpuBusyPct.map { $0 / 100 }
        let memory = freePct.map { (comfortableFreePct - $0) / max(1, comfortableFreePct - brakePct) }
        guard let worst = [cpu, memory].compactMap({ $0 }).filter(\.isFinite).max() else { return nil }
        return min(max(worst, 0), 1)
    }
}

/// Follows readings that jump about: moves towards each one instead of jumping to it.
public struct SmoothedLoad: Sendable, Equatable {
    public private(set) var value: Double
    /// Two thirds of a change are made up in this many seconds.
    let settleS: Double
    private var last: Date?

    public init(_ value: Double = 0, settleS: Double = 3) { self.value = value; self.settleS = settleS }

    @discardableResult
    public mutating func add(_ reading: Double, at now: Date) -> Double {
        guard reading.isFinite else { return value }
        // The first reading, a clock that moved back, or a machine that slept: nothing to be smooth with.
        guard let before = last, now >= before, now.timeIntervalSince(before) < 60 else { (value, last) = (reading, now); return value }
        value += (reading - value) * (1 - exp(-now.timeIntervalSince(before) / max(settleS, 0.1)))
        last = now
        return value
    }
}

/// A yes or no that only changes once the new answer has lasted, so a colour does not flicker at the edge.
public struct SteadyFlag: Sendable, Equatable {
    public private(set) var value: Bool
    let holdS: Double
    private var since: Date?

    public init(_ value: Bool = false, holdS: Double = 3) { self.value = value; self.holdS = holdS }

    @discardableResult
    public mutating func add(_ answer: Bool, at now: Date) -> Bool {
        guard answer != value else { since = nil; return value }
        guard let from = since, now >= from else { since = now; return value }
        if now.timeIntervalSince(from) >= holdS { (value, since) = (answer, nil) }
        return value
    }
}

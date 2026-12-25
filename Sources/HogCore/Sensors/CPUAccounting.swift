import Foundation

/// Who used the CPU between two looks at all processes. Adding up those that are there both times is not enough: a build or a run of tests is hundreds of programs that live for less than a second,
/// and half of what the machine did would count as macOS's own. What a program used is known in the end all the same: when it is over, macOS adds its time to its parent's (`ri_child_…`).
enum CPUAccounting {
    struct Used: Equatable {
        /// By itself, as long as anybody looked, and since it started if that was in between.
        var own: UInt64
        /// By the programs it started that ended in between, and by theirs.
        var finished: UInt64
    }

    /// Nanoseconds for every process that is still there. `since`: when `before` was read.
    static func used(before: [Int32: RawProcess], after: [Int32: RawProcess], since: Date) -> [Int32: Used] {
        func isSame(_ a: RawProcess?, _ b: RawProcess?) -> Bool {
            guard let a, let b else { return false }
            return a.startSec == b.startSec && a.startUsec == b.startUsec
        }
        // Of those that are over, what they had used by the first look is in their parent's time now as well, and is not from in between.
        var owed: [Int32: UInt64] = [:]
        for (pid, p) in before where !isSame(p, after[pid]) {
            guard let own = p.cpuTimeNs else { continue }
            var above = p.ppid ?? 0, hops = 0
            while let a = before[above], !isSame(a, after[above]), hops < 64 { above = a.ppid ?? 0; hops += 1 }
            owed[above, default: 0] += own + (p.childCpuNs ?? 0)
        }
        var out: [Int32: Used] = [:]
        for (pid, p) in after {
            guard let own = p.cpuTimeNs else { continue }
            let children = p.childCpuNs ?? 0
            if let b = before[pid], isSame(b, p) {
                guard let was = b.cpuTimeNs else { continue }
                let ended = children - min(children, b.childCpuNs ?? children)
                out[pid] = Used(own: own - min(own, was), finished: ended - min(ended, owed[pid] ?? 0))
            } else if let start = p.startDate, start >= since {
                out[pid] = Used(own: own, finished: children)
            }
        }
        return out
    }
}

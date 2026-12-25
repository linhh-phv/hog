import Foundation
import Testing
@testable import HogCore

@Suite struct PatientTests {
    /// Counts the questions; each one waits as long as `delay` says at that moment.
    private final class Source: @unchecked Sendable {
        let lock = NSLock()
        var count = 0, delay = 0.0
        func next() -> Int {
            let (n, wait) = lock.withLock { count += 1; return (count, delay) }
            if wait > 0 { Thread.sleep(forTimeInterval: wait) }
            return n
        }
        func set(_ d: Double) { lock.withLock { delay = d } }
    }

    @Test func freshWhenItCanTheLastOneWhenItCannot() {
        let source = Source(), p = Patient(0) { source.next() }
        #expect(p.answer(withinMs: 5000) == (1, true))
        #expect(p.answer(withinMs: 5000) == (2, true))

        source.set(0.6)
        let from = Date()
        #expect(p.answer(withinMs: 30) == (2, false), "the last one there was")
        #expect(p.answer(withinMs: 30) == (2, false), "no second question while the first one hangs")
        #expect(Date().timeIntervalSince(from) < 0.5)
        source.set(0)
        #expect(p.answer(withinMs: 5000) == (3, true), "the late answer is used, not thrown away")
        #expect(p.answer(withinMs: 5000) == (4, true))
    }

    @Test func aLateAnswerDoesNotLeaveEveryoneOneBehind() {
        let source = Source(), p = Patient(0) { source.next() }
        source.set(0.1)
        #expect(p.answer(withinMs: 1).fresh == false)
        Thread.sleep(forTimeInterval: 0.4)  // it comes while nobody waits
        source.set(0)
        #expect(p.answer(withinMs: 5000) == (2, true))
        #expect(p.answer(withinMs: 5000) == (3, true))
    }

    /// Whoever watches a command has to run when nothing else does. That is for its own threads: those of whoever asks stay as they were.
    @Test func whoWatchesGoesBeforeEverythingElse() {
        func needs(_ onTime: Bool) -> Double? { Patient<Double?>(-1, onTime: onTime) { OnTime.needsMs }.answer(withinMs: 5000).value }
        #expect(needs(true).map { abs($0 - 5) < 0.01 } == true && needs(false) == nil && OnTime.needsMs == nil, "\(String(describing: needs(true)))")
    }

    @Test func endsItsThread() {
        weak var gone: Source?
        do {
            let source = Source()
            gone = source
            let p = Patient(0) { source.next() }
            #expect(p.answer(withinMs: 5000).fresh)
        }
        for _ in 0..<200 where gone != nil { Thread.sleep(forTimeInterval: 0.01) }
        #expect(gone == nil)
    }
}

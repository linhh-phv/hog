import Foundation

/// Asks a question on a thread of its own, and never waits longer for the answer than the caller said.
///
/// On an overloaded machine macOS can hold a question about processes for most of a minute (measured: 40 s, twice within ten minutes,
/// for the list of all processes). A watcher that waits with it is blind exactly when it must not be. Here it gets the fresh answer, or
/// the last one there was, and goes on looking at the machine. One question at a time: a late answer is used by whoever asks next.
public final class Patient<Answer: Sendable>: Sendable {
    private final class State: @unchecked Sendable {
        let lock = NSLock()
        let ask = DispatchSemaphore(value: 0), answered = DispatchSemaphore(value: 0)
        var answer: Answer
        var asking = false, closed = false
        init(_ first: Answer) { answer = first }
    }

    private let state: State

    /// `first` is what a caller gets while there has never been an answer. `onTime`: somebody watches a command with it, and it takes no more than a few milliseconds (`OnTime`).
    public init(_ first: Answer, onTime: Bool = false, ask: @escaping @Sendable () -> Answer) {
        let state = State(first)
        self.state = state
        let thread = Thread {
            if onTime { OnTime.now() }
            while true {
                state.ask.wait()
                if state.lock.withLock({ state.closed }) { return }
                let answer = autoreleasepool(invoking: ask)
                state.lock.withLock {
                    (state.answer, state.asking) = (answer, false)
                    state.answered.signal()
                }
            }
        }
        thread.name = "hog.patient"
        thread.qualityOfService = .userInteractive
        thread.start()
    }

    deinit {
        state.lock.withLock { state.closed = true }
        state.ask.signal()
    }

    public func answer(withinMs ms: Double) -> (value: Answer, fresh: Bool) {
        state.lock.withLock {
            guard !state.asking else { return }  // still waiting for an earlier one: that answer will do
            while state.answered.wait(timeout: .now()) == .success {}  // one that came after its caller had gone
            state.asking = true
            state.ask.signal()
        }
        let fresh = state.answered.wait(timeout: .now() + .microseconds(QueueText.whole(ms * 1000))) == .success
        return (state.lock.withLock { state.answer }, fresh)
    }
}

/// The latest of something that one thread writes and another reads.
public final class Latest<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var held: Value
    public init(_ value: Value) { held = value }
    public var value: Value {
        get { lock.withLock { held } }
        set { lock.withLock { held = newValue } }
    }
}

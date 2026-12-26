import Foundation

/// A shell line may hold others, and those others again: the same functions work out each of them, and every time they stand a little deeper on the stack. The first thread of a program has eight megabytes for that, any other
/// half of one, and whoever runs out of it takes all of the program down. So where there is little, that work gets a thread of its own.
enum OwnStack {
    private final class Work<T>: @unchecked Sendable {
        private var body: (() -> T)?
        private(set) var value: T?
        init(_ body: @escaping () -> T) { self.body = body }
        /// Nothing holds on to `body` once this is over: it is only lent.
        func run() { value = body?(); body = nil }
    }

    static let enough = 4 << 20

    static func run<T>(_ body: () -> T) -> T {
        guard pthread_get_stacksize_np(pthread_self()) < enough else { return body() }
        let value = withoutActuallyEscaping(body) { body -> T? in
            let work = Work(body), done = DispatchSemaphore(value: 0)
            let thread = Thread { work.run(); done.signal() }
            (thread.stackSize, thread.qualityOfService) = (2 * enough, .userInteractive)
            thread.start()
            done.wait()
            return work.value
        }
        return value ?? body()
    }
}

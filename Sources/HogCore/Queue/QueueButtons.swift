import Foundation

/// What a person can press on a command's line. Pure. The list changes by itself every second, also in the moment of a click, so
/// where a button stands and when it works is a rule and not a matter of layout.
public struct QueueButton: Sendable, Equatable, Codable {
    public enum Side: Sendable, Equatable { case leading, trailing }
    public var ask: QueueControl.Ask
    /// It ends work that is half done, so one more question comes first.
    public var losesWork: Bool

    /// What ends a command always stands on the left, what lets it go on or go first on the right: a button never appears where the
    /// opposite one was a second ago.
    public var side: Side { ask == .cancel ? .leading : .trailing }

    /// The buttons that work right now. `keeperDown`: the always-on part is gone, and with it whoever would carry out a request for
    /// a command it looks after; only waking one that is paused works without it.
    /// A button is there only when pressing it changes something. One that is first in line and needs nothing but the memory that is really there (`Command.onlyRoom`: the person's
    /// own, while sessions that work alone stand behind) gets in as soon as that is there, pressed or not; one that the queue's share or the CPU keeps out does get in sooner.
    public static func all(for c: QueueOverview.Command, keeperDown: Bool = false) -> [QueueButton] {
        guard !c.isLeaving else { return [] }
        let orphaned = c.rescued && keeperDown
        return switch c.state {
        case .running: orphaned ? [] : [.init(ask: .cancel, losesWork: true)]
        case .paused: (orphaned ? [] : [.init(ask: .cancel, losesWork: true)]) + [.init(ask: .resume, losesWork: false)]
        case .waiting(let position): [.init(ask: .cancel, losesWork: false)] + (c.isWanted || position == 1 && c.onlyRoom ? [] : [.init(ask: .first, losesWork: false)])
        }
    }
}

/// Keeps the buttons of a line still for a moment after its command changed: a click on its way was meant for what stood there before.
public struct QueueLocks: Sendable, Equatable {
    public static let holdS = 1.0
    private var states: [Int32: QueueOverview.Command.State] = [:]
    private var changed: [Int32: Date] = [:]

    public init() {}

    /// The list as it is now.
    public mutating func add(_ commands: [QueueOverview.Command], at now: Date) {
        let new = Dictionary(commands.map { ($0.id, $0.state) }, uniquingKeysWith: { a, _ in a })
        for (id, state) in new { if let old = states[id], old != state { changed[id] = now } }
        states = new
        changed = changed.filter { new[$0.key] != nil && Self.holds($0.value, now) }
    }

    public func locked(at now: Date) -> Set<Int32> { Set(changed.filter { Self.holds($0.value, now) }.keys) }

    /// A clock that was set back locks nothing for long.
    private static func holds(_ since: Date, _ now: Date) -> Bool { (0..<holdS).contains(now.timeIntervalSince(since)) }
}

import Darwin
import Foundation

/// The processes of one command, for whoever watches it: read on a thread of their own (see `Patient`), so the loop that also watches
/// the machine never waits for them, and paused, let go or stopped by number and start time, never by name.
public final class CommandTree {
    private final class Box: @unchecked Sendable {
        var tree: ProcessTree
        init(_ tree: ProcessTree) { self.tree = tree }
    }

    private let reader: Patient<[TreeMember]>
    /// Whether the last list was read just now. An old one may name processes that are gone and miss new ones.
    public private(set) var isFresh = false
    /// What is paused at the moment.
    public private(set) var held: Set<ProcessMark> = []
    /// The last resort: also what works outside the machine is paused.
    public private(set) var holdsEverything = false

    public init(_ tree: ProcessTree) {
        let box = Box(tree)  // only the reader's thread touches it
        reader = Patient([]) { box.tree.members() }
    }

    /// Everything alive that belongs to the command, or what did a moment ago when macOS does not answer in time.
    public func members(withinMs ms: Double = 500) -> [TreeMember] {
        let answer = reader.answer(withinMs: ms)
        isFresh = answer.fresh
        return answer.value
    }

    /// What a pause stops: not what works outside the machine.
    public func pausable(_ members: [TreeMember]) -> [TreeMember] { holdsEverything ? members : members.filter { !$0.isSpared } }

    /// While paused: is something of it running all the same? It was started in between, or the signal was lost — a program that is just
    /// replacing itself with another one does not notice it — or somebody else let it go on.
    public func leaks(_ members: [TreeMember]) -> Bool { pausable(members).contains { !$0.isStopped || !held.contains($0.mark) } }

    /// What began to work outside at the very moment of the pause goes on.
    public func release(_ members: [TreeMember]) {
        guard !holdsEverything else { return }
        for m in members where m.isSpared && held.contains(m.mark) {
            ProcessTree.send(SIGCONT, to: m.mark)
            held.remove(m.mark)
        }
    }

    /// Stops members that are not stopped, the biggest first; true when there were any.
    @discardableResult
    public func hold(_ members: [TreeMember]) -> Bool {
        var some = false
        for m in pausable(members).sorted(by: { $0.footprintBytes > $1.footprintBytes }) where !m.isStopped || !held.contains(m.mark) {
            if ProcessTree.send(SIGSTOP, to: m.mark) { some = true }
            held.insert(m.mark)
        }
        return some
    }

    /// Pauses all of it. What is known already goes first, at once; then whatever it started in the meantime.
    public func pause(_ known: [TreeMember], everything: Bool = false) {
        holdsEverything = everything
        hold(known)
        for _ in 0..<3 { if !hold(members()) { break } }
    }

    /// Lets everything go on that was ever stopped here, whatever the latest list says.
    public func letGo() {
        for m in held.union(members().map(\.mark)) { ProcessTree.send(SIGCONT, to: m) }
        (held, holdsEverything) = ([], false)
    }

    /// Stops all but what works outside the machine; `hard` when they have been asked before. Shells that wait for it stand still, or they
    /// would go on with their next line.
    public func stopRest(_ members: [TreeMember], hard: Bool) {
        for m in members where m.isWaiting && !m.isStopped {
            ProcessTree.send(SIGSTOP, to: m.mark)
            held.insert(m.mark)
        }
        for m in members where !m.isWaiting {
            guard !m.isSpared else { if held.contains(m.mark) { ProcessTree.send(SIGCONT, to: m.mark); held.remove(m.mark) }; continue }
            ProcessTree.send(hard ? SIGKILL : SIGTERM, to: m.mark)
            if !hard { ProcessTree.send(SIGCONT, to: m.mark) }  // a stopped process does not see SIGTERM
        }
    }

    /// Stops exactly these processes. The biggest one is killed at once when memory is running out; the others get 2.5 s to clean up.
    public func stop(urgent: Bool) {
        for (i, m) in members().sorted(by: { $0.footprintBytes > $1.footprintBytes }).enumerated() {
            ProcessTree.send(urgent && i == 0 ? SIGKILL : SIGTERM, to: m.mark)
        }
        if !held.isEmpty { letGo() }  // a stopped process does not see SIGTERM
        let until = Date().addingTimeInterval(2.5)
        while Date() < until, !members().isEmpty { usleep(50_000) }
        for _ in 0..<3 {
            let left = members()
            if left.isEmpty { break }
            for m in left { ProcessTree.send(SIGKILL, to: m.mark) }
            usleep(50_000)
        }
    }
}

extension TreeMember {
    public var mark: ProcessMark { ProcessMark(pid: pid, sec: startSec, usec: startUsec) }
}

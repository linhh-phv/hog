import Darwin
import Foundation

/// The processes of one command, for whoever watches it: read on a thread of their own (see `Patient`), so the loop that also watches
/// the machine never waits for them, and paused, let go or stopped by number and start time, never by name.
///
/// Always the whole command. Pausing or stopping only the heavy part of it was tried and does not work: whatever is spared depends on the rest, through
/// pipes, through the shell that waits for both, and breaks when that is gone.
public final class CommandTree {
    private final class Box: @unchecked Sendable {
        private let lock = NSLock()
        private var closely = false
        private var tree: ProcessTree  // only the reader's thread touches it
        init(_ tree: ProcessTree) { self.tree = tree }
        func ask() { lock.withLock { closely = true } }
        func look() -> TreeLook {
            let c = lock.withLock { defer { closely = false }; return closely }
            return tree.look(closely: c)
        }
    }

    private let box: Box
    private let reader: Patient<TreeLook>
    /// Whether the last list was read just now. An old one may name processes that are gone and miss new ones.
    public private(set) var isFresh = false
    /// What is paused at the moment.
    public private(set) var held: Set<ProcessMark> = []
    /// See `TreeLook`, at the last look.
    public private(set) var beside: [ProcessMark] = []
    /// When something in it last needed the machine to be calm.
    private var calmAt = -Double.infinity

    public init(_ tree: ProcessTree) {
        let box = Box(tree)
        self.box = box
        reader = Patient(TreeLook(), onTime: true) { box.look() }
    }

    /// Everything alive that belongs to the command, or what did a moment ago when macOS does not answer in time. Parents before their children.
    public func members(withinMs ms: Double = 500) -> [TreeMember] {
        let answer = reader.answer(withinMs: ms)
        (isFresh, beside) = (answer.fresh, answer.value.beside)
        return answer.value.members
    }

    /// Does something in it, or something that reads what it writes, hold something open outside this machine?
    public func worksOutside(_ members: [TreeMember]) -> Bool { !beside.isEmpty || members.contains(where: \.isOutside) }

    /// Does it need the machine to be calm (`Ticket.calm`)? A little longer than such a program runs: between two tests of one run nobody should slip in.
    public func needsCalm(_ members: [TreeMember], at now: Double) -> Bool {
        if members.contains(where: \.needsCalm) { calmAt = now }
        return abs(now - calmAt) < Self.calmMs
    }
    static let calmMs = 120_000.0

    // MARK: pausing

    /// While paused: is something of it running all the same? It was started in between, or the signal was lost — a program that is just
    /// replacing itself with another one does not notice it — or somebody else let it go on.
    public func leaks(_ members: [TreeMember]) -> Bool { members.contains { !$0.isStopped || !held.contains($0.mark) } }

    /// While paused: something that was stopped does not belong to the command any more. An app or a service it had opened belongs to the person once its parent is gone, and
    /// goes on at once: nobody would think of looking for it here.
    public func letGoOfOthers(_ members: [TreeMember]) {
        guard isFresh else { return }
        for m in held.subtracting(members.map(\.mark)) {
            ProcessTree.send(SIGCONT, to: m)
            held.remove(m)
        }
    }

    /// Stops members that are not stopped, parents first; true when there were any.
    @discardableResult
    public func hold(_ members: [TreeMember]) -> Bool {
        var some = false
        for m in members where !m.isStopped || !held.contains(m.mark) {
            if ProcessTree.send(SIGSTOP, to: m.mark) { some = true }
            held.insert(m.mark)
        }
        return some
    }

    /// Until nothing of it moves any more, but not for ever: whoever watches it sees at the next look what still does.
    private func holdStill(_ known: [TreeMember]) {
        hold(known)
        let until = Date().addingTimeInterval(1)
        for _ in 0..<10 where Date() < until {
            if !hold(members()) { return }
            usleep(2000)  // a process that waits for the disk stands a few milliseconds later
        }
    }

    /// Pauses all of it. What is known already goes first, at once; then whatever it started in the meantime.
    public func pause(_ known: [TreeMember]) { holdStill(known) }

    /// Lets everything go on that was ever stopped here, whatever the latest list says. Children first: a shell with job control that finds its child standing
    /// takes the step for suspended and goes on with the next one.
    public func letGo() {
        let now = members().map(\.mark)
        for m in held.subtracting(now) { ProcessTree.send(SIGCONT, to: m) }
        for m in now.reversed() { ProcessTree.send(SIGCONT, to: m) }
        held = []
    }

    // MARK: stopping

    /// Ends the command, in an order that begins nothing new and leaves as little half done elsewhere as can be (measured, run-queue design, section 6):
    ///
    /// 1. All of it stands still: no shell goes on with its next line, no pipe is closed, nothing grows.
    /// 2. The programs that work outside are told to end while they, and what feeds them, still stand; then they go on, with what they started. The other side sees
    ///    a connection that broke, and takes back what was not finished. If the feeding side ended first it would see the end of the data, and keep half of it.
    /// 3. Everything else is told to end before any of it moves again. When memory is running out the biggest is killed at once. Shells are told in a way that lets
    ///    them clean up, but not go on with their next line (`farewell`).
    /// 4. What is left after a few seconds is killed; all of it at once when something new begins to work outside, or to take memory: a shell has gone on after all.
    ///
    /// `root` is what the command began with: it is stopped even if macOS never said what belongs to the command.
    public func stop(_ known: [TreeMember] = [], urgent: Bool, root: ProcessMark? = nil) {
        if let root, !known.contains(where: { $0.mark == root }), ProcessTree.send(SIGSTOP, to: root) { held.insert(root) }
        box.ask()
        holdStill(known)
        var told = endWhatWorksOutside(withinS: urgent ? 1.5 : 5)
        let rest = members(), shells = Self.signals(rest.filter(\.isShell).map(\.pid))
        let big = urgent ? rest.filter { !$0.isShell }.max { $0.footprintBytes < $1.footprintBytes }?.mark : nil
        for m in rest { ProcessTree.send(m.mark == big ? SIGKILL : m.isShell ? Self.farewell(m.name, shells[m.pid]) : SIGTERM, to: m.mark) }
        if let root, !rest.contains(where: { $0.mark == root }) { ProcessTree.send(SIGTERM, to: root) }
        letGo()  // a stopped process does not see any of that
        told.formUnion(rest.map(\.mark))
        // A shell that puts things back (`trap … EXIT`) gets longer than a program that does not listen.
        let programs = Set(rest.lazy.filter { !$0.isShell }.map(\.mark)), began = Date()
        while Date().timeIntervalSince(began) < 5 {
            let left = members()
            if left.isEmpty || left.contains(where: { !told.contains($0.mark) && ($0.isOutside || $0.gb >= Self.nextStepGb) }) { break }
            if Date().timeIntervalSince(began) > 2.5 { for m in left where programs.contains(m.mark) { ProcessTree.send(SIGKILL, to: m.mark) } }
            usleep(50_000)
        }
        for _ in 0..<3 {
            let left = members()
            if left.isEmpty { break }
            for m in left { ProcessTree.send(SIGKILL, to: m.mark) }
            usleep(50_000)
        }
    }

    /// Returns what was told to end. SIGTERM, not an interrupt: a client that is interrupted may go on with its next statement, or keep what is half done.
    /// A statement the server is in the middle of may still be finished over there.
    private func endWhatWorksOutside(withinS seconds: Double) -> Set<ProcessMark> {
        var told: Set<ProcessMark> = []
        let until = Date().addingTimeInterval(seconds), others = beside
        for m in others { ProcessTree.send(SIGSTOP, to: m) }
        while true {
            let now = members(), mine = now.filter(\.isOutside).map(\.mark), left = (mine + others).filter(\.isAlive)
            if left.isEmpty { return told }
            let late = Date() >= until
            for m in left where late || !told.contains(m) { ProcessTree.send(late ? SIGKILL : SIGTERM, to: m) }
            told.formUnion(left)
            // Some need what they started to end well: they ask it to stop and wait for its answer.
            var free = Set(mine.map(\.pid))
            for m in now where free.contains(m.ppid) { free.insert(m.pid) }
            hold(now.filter { !free.contains($0.pid) })
            for m in others + now.reversed().filter({ free.contains($0.pid) }).map(\.mark) where late || held.contains(m) || others.contains(m) { ProcessTree.send(SIGCONT, to: m); held.remove(m) }
            if late { return told }
            usleep(20_000)
        }
    }

    /// What cleans up takes no more than this. More is the next step of a script.
    static let nextStepGb = 0.3

    /// The signal a shell is told to end with. Its `trap … EXIT` has to run, it puts back what a script had changed for a while, and the next line must not. Tried out with
    /// every shell of macOS, standing still when the signal comes:
    ///
    /// - bash (which `sh` is) and ksh do both with SIGXCPU. Hardly any script has a trap for that one. Many have one for SIGTERM or SIGHUP besides and forget to exit in it, and
    ///   those go on with the next line when they get it. Without a trap for EXIT they clean up only in the one for SIGTERM or SIGHUP, so it has to be that. macOS tells
    ///   which it is, for bash: that one handles SIGXCPU itself only when it has something to do at the end.
    /// - zsh does not clean up then, but it does with SIGHUP. In the shell of a session the gate has set a trap for SIGXCPU that cleans up and ends it (`Gate.entering`).
    /// - dash gets stuck when SIGXCPU comes while it stands still, so SIGHUP as well, like all others. Started with `nohup` they ignore that one: then SIGTERM.
    static func farewell(_ shell: String, _ signals: ProcessReader.Signals?) -> Int32 {
        func catches(_ signal: Int32) -> Bool { signals?.catches(signal) == true }
        if ["bash", "sh", "ksh"].contains(shell), signals?.ignores(SIGXCPU) != true {
            return catches(SIGXCPU) || shell == "ksh" ? SIGXCPU : catches(SIGTERM) ? SIGTERM : catches(SIGHUP) ? SIGHUP : SIGXCPU
        }
        if shell == "zsh", catches(SIGXCPU) { return SIGXCPU }
        return signals?.ignores(SIGHUP) == true ? SIGTERM : SIGHUP
    }

    /// Asked on a thread of its own: macOS can take long to answer this one.
    private static func signals(_ pids: [Int32]) -> [Int32: ProcessReader.Signals] {
        guard !pids.isEmpty else { return [:] }
        return Patient<[Int32: ProcessReader.Signals]>([:], onTime: true) { Dictionary(pids.compactMap { pid in ProcessReader.signals(pid).map { (pid, $0) } }) { a, _ in a } }.answer(withinMs: 300).value
    }
}

extension TreeMember {
    public var mark: ProcessMark { ProcessMark(pid: pid, sec: startSec, usec: startUsec) }
}

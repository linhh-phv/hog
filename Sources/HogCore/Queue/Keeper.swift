import Darwin
import Foundation
import os

/// The part of hog that is always there: no window, started at login, started again by launchd the moment it dies. Nothing needs it
/// to queue or to be watched — every `hog run` does that for itself — so its death costs nothing. It picks up what falls through:
///
/// - a command whose own watcher was killed is watched from here on;
/// - a command of a Claude session that did not come through the gate and grew big, and big things such commands left running, are put
///   in the books, so that whatever waits knows about them, and give way first when memory runs short.
///
/// Programs a person opened are never touched.
public struct Keeper {
    /// A command being watched for somebody else.
    struct Ward {
        var ticket: Ticket
        let tree: CommandTree
        let writer: TicketWriter
        var judge: JobGuard
        /// The brake when the watch began.
        let brakePct: Double
        /// Of a session that works on its own (`Courtesy`).
        let isOwn: Bool
        var peak = 0.0
        /// It is on its way out.
        var ending: Ending?
    }

    /// Stopping a command on a thread of its own: that takes seconds when something cleans up after itself, and the others have to be watched in the meantime.
    final class Ending: Sendable {
        private let over = OSAllocatedUnfairLock(initialState: false)
        private let done = DispatchSemaphore(value: 0)

        init(_ work: @escaping () -> Void) {
            nonisolated(unsafe) let work = work  // nobody else touches the command from here on
            let thread = Thread { [over, done] in
                OnTime.now()
                work()
                over.withLock { $0 = true }
                done.signal()
            }
            thread.name = "hog.ending"
            thread.qualityOfService = .userInteractive
            thread.start()
        }

        var isOver: Bool { over.withLock { $0 } }
        func wait(until: DispatchTime) { if !isOver { _ = done.wait(timeout: until) } }
    }

    public var store: TicketStore
    public var policy: QueuePolicy
    public var probe: MachineProbe
    public var log: QueueLog
    /// PIDs of the Claude sessions running now.
    public var sessions: () -> [Int32]
    /// An unregistered command is left alone below this.
    public var bigGb = 1.0
    /// What the commands of sessions have in their environment. It tells what a command left running, whose parents are gone, from
    /// everybody else's programs. `nil` = do not look for those.
    public var commandMark: String?
    /// Claude Code sets it for every command it runs.
    public static let claudeMark = "CLAUDECODE=1"
    /// Where the sessions were opened that a command is for (`Courtesy.folders`).
    var folders: (Int32) -> [String] = { Courtesy.folders(of: $0, ["CLAUDECODE": "1"]) }
    var wards: [Int32: Ward] = [:]
    private let table = Patient<[ProcessTree.Row]>([], onTime: true) { ProcessTree.table() }
    private var knownShells: [ProcessMark: Bool] = [:]
    /// Big, without a parent, and not a session's: until when that need not be asked again.
    private var strangers: [ProcessMark: Double] = [:]
    /// Looking through all processes costs a millisecond, so it is done every other second, however often the wards need a look.
    private var searched = -Double.infinity
    static let searchMs = 2000.0
    /// It looks at all its wards in turn, and has other things to do: never more often than this.
    public static let leastMs = 100.0

    public init(store: TicketStore, policy: QueuePolicy, probe: MachineProbe, log: QueueLog, sessions: @escaping () -> [Int32]) {
        self.store = store; self.policy = policy; self.probe = probe; self.log = log; self.sessions = sessions
    }

    public var watching: Int { wards.count }
    /// All there were at the last look.
    public private(set) var tickets: [Ticket] = []

    public static func sleep(ms: Double) { QueueRunner.sleep(ms: ms) }

    /// One look at everything. Returns how long to sleep, in milliseconds.
    public mutating func look(at now: Double = TicketStore.nowMs()) -> Double {
        // Without its folder there is no queue, but what is being watched still is.
        if store.prepare() {
            tickets = store.all()
            for t in tickets where t.by == TicketStore.heir && wards[t.id] == nil { take(over: t, now: now) }
            if abs(now - searched) >= Self.searchMs { search(tickets, now: now) }
        } else {
            tickets = []
            if wards.isEmpty { return 5000 }
        }
        var next = 1000.0
        for id in wards.keys.sorted() {
            guard var w = wards[id] else { continue }
            if let ending = w.ending {
                // Its ticket stays fresh until it is gone, or whoever reads it takes the command for abandoned.
                if ending.isOver { wards[id] = nil } else { w.writer.save(w.ticket); next = min(next, 250) }
                continue
            }
            wards[id] = watch(&w, now: now) ? w : nil
            if wards[id] != nil { next = min(next, w.judge.nextDelayMs(at: now)) }
        }
        return next
    }

    /// Into the books, once each time it begins: whoever finds tests failing at that hour finds out why.
    public func write(_ ports: PortUse, _ lang: Lang) {
        let who = tickets.first { $0.id == ports.ticket } ?? Ticket(id: ports.ticket ?? 0, at: TicketStore.nowMs(), ram: 0, name: ports.by ?? "?", by: "hog")
        log.later(.init(event: "ports", ticket: who, note: WaitReason.ports(taken: ports.taken, of: ports.of, by: ports.by).text(lang), why: "ports"))
    }

    // MARK: commands that came past the gate

    /// Every process once: who started it, and on demand what it holds.
    struct Census {
        let rows: [ProcessTree.Row]
        let atTerminals: Set<Int32>
        private let children: [Int32: [Int32]]
        private var sizes: [Int32: Double] = [:]

        init(_ rows: [ProcessTree.Row]) {
            self.rows = rows
            atTerminals = Set(rows.lazy.filter(\.hasTerminal).map(\.id.pid))
            children = Dictionary(grouping: rows, by: \.ppid).mapValues { $0.map(\.id.pid) }
        }

        func isOrphan(_ pid: Int32) -> Bool { children[1]?.contains(pid) == true }

        /// `root` and everything below it, the biggest first.
        mutating func tree(_ root: Int32) -> [(pid: Int32, gb: Double)] {
            var found = [root], at = 0
            while at < found.count {
                found += (children[found[at]] ?? []).filter { $0 != found[at] }
                at += 1
            }
            return found.map { pid in
                if let gb = sizes[pid] { return (pid, gb) }
                let gb = Double(ProcessReader.rusage(pid)?.ri_phys_footprint ?? 0) / MachineProbe.gib
                sizes[pid] = gb
                return (pid, gb)
            }.sorted { $0.gb > $1.gb }
        }
    }

    /// Puts big commands of sessions in the books that no ticket speaks for.
    mutating func search(_ tickets: [Ticket], now: Double) {
        let rows = table.answer(withinMs: 1000)
        guard rows.fresh else { return }
        searched = now
        var census = Census(rows.value)
        let known = tickets + wards.values.map(\.ticket)
        let spoken = Set(known.map(\.id) + known.compactMap { $0.root?.pid } + known.flatMap { $0.orphans ?? [] })
        let sessions = Set(sessions())
        for t in strays(&census, sessions: sessions, spoken: spoken, now: now) + leftovers(&census, sessions: sessions, spoken: spoken, now: now) {
            store.clearFlags(t.id)
            // What a command left behind is judged on its own, not with everything else that command left.
            take(t, now: now, alone: census.isOrphan(t.id))
        }
    }

    /// Commands the sessions are running.
    private mutating func strays(_ census: inout Census, sessions: Set<Int32>, spoken: Set<Int32>, now: Double) -> [Ticket] {
        var shells: [ProcessMark: Bool] = [:], found: [Ticket] = []
        for row in census.rows where sessions.contains(row.ppid) {
            let isCommand = knownShells[row.mark] ?? Self.isSessionCommand(ProcessReader.procArgs2(row.id.pid)?.argv)
            // Seen while it is only just starting it still looks like the session that started it: a "no" is kept only once it has settled.
            if isCommand || TicketStore.nowMs() - Double(row.id.sec) * 1000 > 5000 { shells[row.mark] = isCommand }
            if isCommand, let t = book(row.mark, census.tree(row.id.pid), spoken: spoken, now: now) { found.append(t) }
        }
        knownShells = shells
        return found
    }

    /// What their commands left running (`nohup … &`, `(… &)`). The parents are gone, so only the environment says where it came from.
    private mutating func leftovers(_ census: inout Census, sessions: Set<Int32>, spoken: Set<Int32>, now: Double) -> [Ticket] {
        guard let commandMark else { return [] }
        strangers = strangers.filter { $0.value > now }
        // A command that has a watcher takes care of what it leaves behind, as long as it runs.
        let groups = Set(census.rows.lazy.filter { spoken.contains($0.id.pid) }.map(\.pgid))
        var found: [Ticket] = []
        for row in census.rows where row.ppid == 1 && strangers[row.mark] == nil && !groups.contains(row.pgid) {
            let tree = census.tree(row.id.pid)
            guard let t = book(row.mark, tree, spoken: spoken.union(sessions), now: now) else { continue }
            // macOS hides the environment of its own programs, a shell for example: then what runs under it says it.
            let marks = tree.prefix(8).compactMap { ProcessReader.startedWith(commandMark, $0.pid) }, marked = !marks.isEmpty && !marks.contains(false)
            // What is attached to a terminal is the person's, also when a command opened it.
            let isOthers = ProcessTree.belongsToOthers(row.id.pid) || tree.contains { census.atTerminals.contains($0.pid) }
            // One that has only just started may still be the shell or the `env` that turns into it in a moment: that says nothing, so it is asked again soon.
            if marked, !isOthers { found.append(labelled(t)) } else { strangers[row.mark] = now + (now - Double(row.id.sec) * 1000 > 5000 ? 60_000 : 1000) }
        }
        return found
    }

    /// `nil` when it is small, or something in it is spoken for: a `hog run` inside does the watching, or it holds a session.
    private func book(_ root: ProcessMark, _ tree: [(pid: Int32, gb: Double)], spoken: Set<Int32>, now: Double) -> Ticket? {
        let used = tree.reduce(0) { $0 + $1.gb }
        guard used >= bigGb, !tree.contains(where: { spoken.contains($0.pid) }) else { return nil }
        // Rank 2: it did not wait its turn, so it gives way first. It has been running since it was started, not since it was found.
        let isBehind = policy.mode(at: Date()).mode == .busy && policy.isUnattended(folders(root.pid))
        return Ticket(id: root.pid, state: .running, rank: isBehind ? 2 + Courtesy.behind : 2, at: now, ram: used * 1.2, name: tree.first.map { ProcessTree.name($0.pid) } ?? "?",
                      place: ProcessReader.cwd(root.pid).map { ($0 as NSString).lastPathComponent } ?? "", since: Double(root.sec) * 1000, used: used, soft: true, by: TicketStore.heir, root: root)
    }

    /// What the menu calls it. Only for one that is going to be looked after: it takes a look at the disk.
    private func labelled(_ ticket: Ticket) -> Ticket {
        var t = ticket
        let cwd = ProcessReader.cwd(t.id)
        let label = JobLabel.make(command: ProcessReader.procArgs2(t.id)?.argv ?? [], name: nil, kind: nil, cwd: cwd ?? "/", place: cwd == nil ? nil : t.place)
        (t.tool, t.project) = (label.tool, label.project)
        if !policy.unattended.isEmpty { t.unattended = policy.isUnattended(folders(t.id)) }
        return t
    }

    /// Claude Code starts every shell command with the session's saved environment (`…/shell-snapshots/…`). Its other children — helpers,
    /// tool servers — are part of the session itself and are left alone.
    static func isSessionCommand(_ argv: [String]?) -> Bool { argv?.contains { $0.contains("/shell-snapshots/") } == true }

    // MARK: watching

    /// From a watcher that is gone, perhaps with the command paused. Only it knew whom it had stopped, so all of it goes on, and the
    /// watch starts afresh: when memory is still short it is paused again in a few seconds.
    mutating func take(over old: Ticket, now: Double) {
        var t = old
        store.wake(&t)
        // Its shell is gone: from here on this process and what is under it, not whatever else that shell left.
        take(t, now: now, alone: t.root.flatMap { ProcessReader.bsdInfo($0.pid) }?.ppid == 1)
        wards[t.id]?.tree.letGo()
    }

    mutating func take(_ t: Ticket, now: Double, alone: Bool = false) {
        guard let root = t.root else { return }
        store.save(t)
        // Nobody promised how much it needs, or whoever did is gone: its share follows what it uses, and only the machine running
        // short pauses it.
        wards[t.id] = Ward(ticket: t, tree: CommandTree(ProcessTree(root, alone: alone)), writer: TicketWriter(store),
                           judge: JobGuard(me: t.id, askedGb: max(t.ram, 0.1), soft: true, startedMs: now, stuckMinutes: policy.stuckMinutes,
                                           brakeMs: probe.fake?.brakeMs ?? 3000, graceMs: probe.fake?.graceMs ?? 10_000, leastMs: Self.leastMs, worthGb: probe.fake?.worthGb ?? JobGuard.worthStoppingGb),
                           brakePct: policy.mode(at: Date()).limits.brakePct, isOwn: policy.isUnattended(folders(root.pid)))
        log.later(.init(event: "adopt", ticket: t))
    }

    /// False once the command is gone.
    mutating func watch(_ w: inout Ward, now: Double) -> Bool {
        let members = w.tree.members()
        if members.isEmpty {
            guard w.tree.isFresh else { return true }  // no answer in time
            leave(w, now: now)
            return false
        }
        let used = members.reduce(0) { $0 + $1.gb }, big = members.max { $0.footprintBytes < $1.footprintBytes }
        w.peak = max(w.peak, used)
        let worksOutside = w.tree.worksOutside(members), mode = policy.mode(at: Date())
        (w.ticket.firm, w.ticket.calm, w.ticket.rank) = (worksOutside ? true : nil, w.tree.needsCalm(members, at: now) ? true : nil, Courtesy.rank(ofRunning: w.ticket.rank, isOwn: w.isOwn, mode.mode))
        // The ticket has to name a process that lives, or whoever reads it takes the command for ended.
        if let big, w.ticket.root?.isAlive != true { w.ticket.root = big.mark; w.writer.save(w.ticket, waitMs: 30) }
        w.ticket.orphans = QueueRunner.orphans(members, of: w.ticket.root)
        if w.judge.isPaused {
            w.tree.letGoOfOthers(members)
            if w.tree.leaks(members) {
                w.ticket.held = Array(w.tree.held.union(members.map(\.mark)))
                w.writer.save(w.ticket, waitMs: 30)
                w.tree.hold(members)
            }
        }
        var input = JobGuard.Input(ms: now, usedGb: used, cpuS: members.reduce(0) { $0 + Double($1.cpuNs) / 1e9 }, biggest: big?.name ?? "", biggestGb: big?.gb ?? 0,
                                   machine: probe.memory(), limits: policy.limits(mode.limits, for: w.ticket, since: w.brakePct), cancelAsked: store.cancelAskedOfRunning(w.ticket.id).stop)
        input.resumeAsked = w.judge.isPaused && store.takeFlag(QueueControl.Ask.resume.rawValue, w.ticket.id) != nil
        input.switchedOff = QueueControl(store: store).offUntil() != nil
        (input.worksOutside, input.isFresh) = (worksOutside, w.tree.isFresh)
        (w.ticket.used, w.ticket.peak) = (used, w.peak)
        let action = w.judge.step(input, tickets: store.all)
        (w.ticket.over, w.ticket.quiet) = (w.judge.isOver ? true : nil, w.judge.isQuiet ? true : nil)
        switch action {
        case .none, .share, .idle:
            w.ticket.ram = w.judge.askedGb
        case .pause:
            _ = store.takeFlag(QueueControl.Ask.resume.rawValue, w.ticket.id)
            // Written down before anything is stopped: if this process dies in between, the next one knows whom to wake.
            (w.ticket.frozen, w.ticket.held) = (true, members.map(\.mark))
            w.writer.save(w.ticket, waitMs: 30)
            w.tree.pause(members)
            w.ticket.held = Array(w.tree.held)
            log.later(.init(event: "pause", ticket: w.ticket, peak: QueueRunner.short(w.peak), note: input.machine.freePct.map { "\(QueueText.whole($0)) %" }, why: w.judge.pauseKey))
        case .resume:
            w.tree.letGo()
            (w.ticket.frozen, w.ticket.held) = (nil, nil)
            log.later(.init(event: "resume", ticket: w.ticket))
        case .stop(let reason):
            (w.ticket.frozen, w.ticket.held, w.ticket.beside, w.ticket.leaving) = (true, members.map(\.mark), w.tree.beside, TicketStore.nowMs())
            w.writer.save(w.ticket, waitMs: 30)
            let ward = w, leave = self.leave
            w.ending = Ending {
                ward.tree.stop(members, urgent: reason.urgent)
                leave(ward, now, reason.code, reason.text(.en), reason.key)
            }
            return true
        }
        w.writer.save(w.ticket)
        return true
    }

    /// hog is updated, removed or the person logs out. What is being stopped is stopped, what is paused goes on, and the tickets stay for whoever watches next.
    public mutating func letGo() {
        defer { log.flush() }
        let until = DispatchTime.now() + 9
        for w in wards.values { w.ending?.wait(until: until) }
        // launchd does not wait much longer. A command that is stopped halfway would go on with its next line when whoever watches next wakes it, so what is left of it ends here.
        let unfinished = wards.values.filter { $0.ending?.isOver == false }
        for w in unfinished { for m in w.tree.members() { ProcessTree.send(SIGKILL, to: m.mark) } }
        for w in unfinished { w.ending?.wait(until: .now() + 1) }
        for id in wards.keys.sorted() {
            guard var w = wards[id], w.ending == nil else { continue }
            if w.judge.isPaused || !w.tree.held.isEmpty { w.tree.letGo() }
            (w.ticket.frozen, w.ticket.held) = (nil, nil)
            w.writer.save(w.ticket, waitMs: 500)
            w.writer.close()
        }
        wards = [:]
    }

    /// `code`, `note` and `why`: what hog stopped it for.
    func leave(_ w: Ward, now: Double, code: Int32? = nil, note: String? = nil, why: String? = nil) {
        // What was paused with it, but is not its own any more, is not forgotten: nobody would ever wake it.
        if !w.tree.held.isEmpty { w.tree.letGo() }
        w.writer.close()
        store.drop(w.ticket.id)
        log.later(.init(event: "end", ticket: w.ticket, peak: QueueRunner.short(w.peak), seconds: ((now - (w.ticket.since ?? now)) / 1000).rounded(), code: code, note: note, why: why))
    }

    // MARK: who is a session

    /// Claude Code keeps `<pid>.json` for every session it runs. The process must still be Claude: the file of a crashed session stays.
    /// Installed on its own it runs as `…/claude/versions/<version>`, inside an editor as `…/claude`.
    public static func claudeSessions(home: String = NSHomeDirectory()) -> [Int32] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: home + "/.claude/sessions")) ?? []
        return names.compactMap { $0.hasSuffix(".json") ? Int32($0.dropLast(5)) : nil }
            .filter { pid in ProcessReader.pidPath(pid).map { isClaude($0) } == true }
    }
}

extension Keeper {
    /// Sessions run commands with this program too, under the name of a tool (`ugrep`): that is not a session.
    static func isClaude(_ path: String, argv: [String]? = nil) -> Bool {
        let file = (path as NSString).lastPathComponent
        guard file == "claude" || path.contains("/claude/versions/") else { return false }
        return argv?.first.map { ["claude", file].contains(($0 as NSString).lastPathComponent) } ?? true
    }
}

/// Says that the keeper is alive, in a file anyone can read without asking it anything.
public struct KeeperPulse: Codable, Sendable, Equatable {
    public var pid: Int32
    public var version: String
    public var since: Double
    public var beat: Double
    /// Commands it watches because nobody else does.
    public var watching: Int
    /// It keeps the machine awake for what runs or waits (`StayAwake`).
    public var isAwake: Bool?
    /// Only while somebody takes the network's ports of the whole machine.
    public var ports: PortUse?

    public init(pid: Int32, version: String, since: Double, beat: Double, watching: Int, isAwake: Bool? = nil, ports: PortUse? = nil) {
        self.pid = pid; self.version = version; self.since = since; self.beat = beat; self.watching = watching; self.isAwake = isAwake; self.ports = ports
    }

    public static func file(home: String = NSHomeDirectory()) -> String { home + "/.local/state/hog/keeper.json" }

    /// What `scripts/install.sh` gives launchd: without it nobody promised that there is a keeper.
    public static func isInstalled(home: String = NSHomeDirectory()) -> Bool { access(home + "/Library/LaunchAgents/io.github.linhh-phv.hog.keeper.plist", F_OK) == 0 }

    public func write(to file: String = file()) {
        try? FileManager.default.createDirectory(atPath: (file as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        try? JSONEncoder().encode(self).write(to: URL(fileURLWithPath: file), options: .atomic)
    }

    /// `nil` = not running: no file, an old beat, or a PID that is gone.
    public static func living(_ file: String = file(), now: Double = TicketStore.nowMs()) -> KeeperPulse? {
        guard let d = FileManager.default.contents(atPath: file), let p = try? JSONDecoder().decode(KeeperPulse.self, from: d),
              now - p.beat < 20_000, TicketStore.alive(p.pid) else { return nil }
        return p
    }
}

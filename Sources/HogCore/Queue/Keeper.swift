import Darwin
import Foundation

/// The part of hog that is always there: no window, started at login, started again by launchd the moment it dies. Nothing needs it
/// to queue or to be watched — every `hog run` does that for itself — so its death costs nothing. It picks up what falls through:
///
/// - a command whose own watcher was killed is watched from here on;
/// - a command of a Claude session that did not come through the gate and grew big is put in the books, so that whatever waits knows
///   about it, and gives way first when memory runs short.
///
/// Programs a person opened are never touched.
public struct Keeper {
    /// A command being watched for somebody else.
    struct Ward {
        var ticket: Ticket
        let tree: CommandTree
        let writer: TicketWriter
        var judge: JobGuard
        var peak = 0.0
    }

    public var store: TicketStore
    public var policy: QueuePolicy
    public var probe: MachineProbe
    public var log: QueueLog
    /// PIDs of the Claude sessions running now.
    public var sessions: () -> [Int32]
    /// An unregistered command is left alone below this.
    public var bigGb = 1.0
    var wards: [Int32: Ward] = [:]
    private let table = Patient<[ProcessTree.Row]>([]) { ProcessTree.table() }
    private var knownShells: [ProcessMark: Bool] = [:]

    public init(store: TicketStore, policy: QueuePolicy, probe: MachineProbe, log: QueueLog, sessions: @escaping () -> [Int32]) {
        self.store = store; self.policy = policy; self.probe = probe; self.log = log; self.sessions = sessions
    }

    public var watching: Int { wards.count }

    public static func sleep(ms: Double) { QueueRunner.sleep(ms: ms) }

    /// One look at everything. Returns how long to sleep, in milliseconds.
    public mutating func look(at now: Double = TicketStore.nowMs()) -> Double {
        guard store.prepare() else { return 5000 }
        let tickets = store.all()
        for t in tickets where t.by == TicketStore.heir && wards[t.id] == nil { take(t, now: now) }
        let rows = table.answer(withinMs: 1000)
        if rows.fresh { for t in strays(rows: rows.value, tickets: tickets, now: now) { take(t, now: now) } }
        var next = 1000.0
        for id in wards.keys.sorted() {
            guard var w = wards[id] else { continue }
            wards[id] = watch(&w, now: now) ? w : nil
            if wards[id] != nil { next = min(next, max(w.judge.nextDelayMs(at: now), 100)) }
        }
        return next
    }

    // MARK: commands that came past the gate

    /// Commands of Claude sessions that hold a lot of memory and that no ticket covers.
    mutating func strays(rows: [ProcessTree.Row], tickets: [Ticket], now: Double) -> [Ticket] {
        let sessions = Set(sessions())
        guard !sessions.isEmpty else { knownShells = [:]; return [] }
        let covered = Set(tickets.map(\.id) + tickets.compactMap { $0.root?.pid } + wards.keys)
        var shells: [ProcessMark: Bool] = [:], found: [Ticket] = []
        for row in rows where sessions.contains(row.ppid) {
            let mark = ProcessMark(pid: row.id.pid, sec: row.id.sec, usec: row.id.usec)
            let isCommand = knownShells[mark] ?? Self.isSessionCommand(ProcessReader.procArgs2(row.id.pid)?.argv)
            shells[mark] = isCommand
            guard isCommand, !covered.contains(mark.pid) else { continue }
            var seen = Set<ProcessTree.Identity>()
            let tree = ProcessTree.select(root: mark.pid, rows: rows, seen: &seen)
            guard !tree.contains(where: { covered.contains($0.id.pid) }) else { continue }  // a `hog run` inside it does the watching
            let sizes = tree.map { ($0.id.pid, Double(ProcessReader.rusage($0.id.pid)?.ri_phys_footprint ?? 0) / MachineProbe.gib) }
            let used = sizes.reduce(0) { $0 + $1.1 }
            guard used >= bigGb else { continue }
            let place = ProcessReader.cwd(mark.pid).map { ($0 as NSString).lastPathComponent } ?? ""
            // Rank 2: it did not wait its turn, so it gives way first.
            found.append(Ticket(id: mark.pid, state: .running, rank: 2, at: now, ram: used * 1.2, name: sizes.max { $0.1 < $1.1 }.map { ProcessTree.name($0.0) } ?? "?", place: place,
                                since: now, used: used, soft: true, by: TicketStore.heir, root: mark))
        }
        knownShells = shells
        return found
    }

    /// Claude Code starts every shell command with the session's saved environment (`…/shell-snapshots/…`). Its other children — helpers,
    /// tool servers — are part of the session itself and are left alone.
    static func isSessionCommand(_ argv: [String]?) -> Bool { argv?.contains { $0.contains("/shell-snapshots/") } == true }

    // MARK: watching

    mutating func take(_ t: Ticket, now: Double) {
        guard let root = t.root else { return }
        store.save(t)
        // Nobody promised how much it needs, or whoever did is gone: its share follows what it uses, and only the machine running
        // short pauses it.
        wards[t.id] = Ward(ticket: t, tree: CommandTree(ProcessTree(root)), writer: TicketWriter(store),
                           judge: JobGuard(me: t.id, askedGb: max(t.ram, 0.1), soft: true, startedMs: now, stuckMinutes: policy.stuckMinutes,
                                           brakeMs: probe.fake?.brakeMs ?? 3000, graceMs: probe.fake?.graceMs ?? 10_000))
        log.append(.init(event: "adopt", ticket: t))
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
        if w.judge.isPaused, members.contains(where: { !w.tree.held.contains($0.mark) }) {
            w.ticket.held = members.map(\.mark)
            w.writer.save(w.ticket, waitMs: 30)
            w.tree.hold(members)
        }
        var input = JobGuard.Input(ms: now, usedGb: used, cpuS: members.reduce(0) { $0 + Double($1.cpuNs) / 1e9 }, biggest: big?.name ?? "", biggestGb: big?.gb ?? 0,
                                   machine: probe.memory(), limits: policy.mode(at: Date()).limits, cancelAsked: store.cancelAsked(w.ticket.id))
        input.resumeAsked = w.judge.isPaused && store.takeFlag(QueueControl.Ask.resume.rawValue, w.ticket.id)
        input.switchedOff = QueueControl(store: store).offUntil() != nil
        (w.ticket.used, w.ticket.peak) = (used, w.peak)
        switch w.judge.step(input, tickets: store.all) {
        case .none:
            break
        case .share, .idle:
            w.ticket.ram = w.judge.askedGb
        case .pause:
            // Written down before anything is stopped: if this process dies in between, the next one knows whom to wake.
            w.ticket.frozen = true
            w.ticket.held = members.map(\.mark)
            w.writer.save(w.ticket, waitMs: 30)
            w.tree.pause(members)
            w.ticket.held = Array(w.tree.held)
            log.append(.init(event: "pause", ticket: w.ticket, peak: QueueRunner.short(w.peak), note: input.machine.freePct.map { "\(QueueText.whole($0)) %" }))
        case .resume:
            w.tree.letGo()
            (w.ticket.frozen, w.ticket.held) = (nil, nil)
            log.append(.init(event: "resume", ticket: w.ticket))
        case .stop(let reason):
            w.tree.stop(urgent: reason.urgent)
            leave(w, now: now, code: reason.code, note: reason.text(.en))
            return false
        }
        w.writer.save(w.ticket)
        return true
    }

    func leave(_ w: Ward, now: Double, code: Int32? = nil, note: String? = nil) {
        w.writer.close()
        store.drop(w.ticket.id)
        log.append(.init(event: "end", ticket: w.ticket, peak: QueueRunner.short(w.peak), seconds: ((now - (w.ticket.since ?? now)) / 1000).rounded(), code: code, note: note))
    }

    // MARK: who is a session

    /// Claude Code keeps `<pid>.json` for every session it runs. The process must still be Claude: the file of a crashed session stays.
    public static func claudeSessions(home: String = NSHomeDirectory()) -> [Int32] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: home + "/.claude/sessions")) ?? []
        return names.compactMap { $0.hasSuffix(".json") ? Int32($0.dropLast(5)) : nil }
            .filter { pid in ProcessReader.pidPath(pid).map { ($0 as NSString).lastPathComponent == "claude" } == true }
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

    public init(pid: Int32, version: String, since: Double, beat: Double, watching: Int) {
        self.pid = pid; self.version = version; self.since = since; self.beat = beat; self.watching = watching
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

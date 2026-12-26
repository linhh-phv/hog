import Darwin
import Foundation

/// What `hog run` was asked to do.
public struct RunRequest: Sendable, Equatable {
    /// One word containing spaces is a shell line.
    public var command: [String]
    /// Peak memory of the command and everything it starts, in GB.
    public var ramGb: Double?
    public var name: String?
    public var place: String?
    public var rank = 1
    public var alone = false
    /// It works a screen or measures time all along, not only while hog sees a program do that (`Ticket.asksCalm`).
    public var calm = false
    public var waitMinutes = 60.0
    /// Let the kernel refuse memory beyond this, on top of what every process maps anyway (see `MemoryCap`).
    public var capGb: Double?
    /// `ramGb` is a guess (`hog gate`), not what the caller knows: passing it is nobody's fault.
    public var soft = false
    /// Whoever called stands and waits for the result (`Ticket.quick`). Only the gate knows that.
    public var quick = false
    /// The family of tools, for the log.
    public var kind: String?
    /// What it works for, when the caller says so; otherwise hog looks (`JobLabel`).
    public var project: String?
    /// Whoever sits at the machine would feel it for minutes (`HeavyHit.disturbs`): a session that works on its own leaves it for when nobody is there.
    public var disturbs = false
    /// The command itself names what they would feel, not a script that may or may not come to it: that nothing is built this time (`Leave.noBuild`) cannot be said of that.
    public var isNamed = false
    /// The caller leaves it for then itself, whatever it is.
    public var whenAway = false
    /// Why it may run now all the same. It goes into the log. `HOG_ASKED` and `HOG_NO_BUILD` say the same.
    public var leave: Leave?

    public init(command: [String]) { self.command = command }
}

/// A signal received by the process that watches, handled at the next look (at most a quarter of a second later).
nonisolated(unsafe) private var receivedSignal: sig_atomic_t = 0

/// Runs one command through the queue: waits for its turn, watches it, and stops exactly its own processes when it must.
/// Nothing here may crash or give up: a command whose watcher died would run unwatched.
public struct QueueRunner {
    public var store: TicketStore
    public var policy: QueuePolicy
    public var probe: MachineProbe
    public var log: QueueLog
    public var lang: Lang
    public var environment: [String: String]
    /// This program, to start itself again for `--cap`.
    public var selfPath: String?
    public var say: (String) -> Void
    /// For tests: runs between starting the command and the first look at it.
    var afterSpawn: () -> Void = {}
    /// The same: right after its ticket says that it runs, while it still decides.
    var afterEntering: () -> Void = {}
    /// Where the sessions were opened that a process works for (`Courtesy.folders`). Tests say so themselves: whoever runs them may sit in such a session.
    var folders: (Int32) -> [String]
    /// What the simulators hold that were started since then, and how often they are asked for. Tests have none.
    var simulatorsGb: @Sendable (Double) -> Double = { Simulators.heldGb(since: $0) }, simulatorsEveryMs = 3000.0

    public init(store: TicketStore, policy: QueuePolicy, probe: MachineProbe, log: QueueLog, lang: Lang, environment: [String: String],
                selfPath: String? = nil, say: @escaping (String) -> Void) {
        self.store = store; self.policy = policy; self.probe = probe; self.log = log; self.lang = lang
        self.environment = environment; self.selfPath = selfPath; self.say = say
        folders = { Courtesy.folders(of: $0, environment) }
    }

    func t(_ vi: String, _ en: String) -> String { lang == .vi ? vi : en }

    /// The variable that tells a nested `hog run` it is already inside a turn. `HOG_RUN_ALIAS` names a second one, for another
    /// tool that shares the queue.
    var turnVariables: [String] { ["HOG_RUN"] + (environment["HOG_RUN_ALIAS"].map { $0.isEmpty ? [] : [$0] } ?? []) }

    public func run(_ request: RunRequest) -> Int32 {
        let command = request.command.count == 1 && request.command[0].contains(where: \.isWhitespace)
            ? ["/bin/bash", "-c", request.command[0]] : request.command
        guard !command.isEmpty else { return QueueCode.usage }
        Self.readData()
        let folderOk = store.prepare()
        if !folderOk { say(t("không dùng được thư mục hàng \(store.directory): chạy mà không xếp hàng, vẫn canh RAM", "cannot use the queue folder \(store.directory): running without a queue, still watching memory")) }

        // Inside a turn already: the outer command's share covers its whole tree, and waiting here would wait for itself. Nothing is left to do for hog, so it becomes
        // the command: whoever stops this process stops the command, and the exit code is the command's.
        if folderOk, let outer = turn(around: getpid()) {
            if let refused = surprise(request, in: outer, for: getpid()) { return refused }
            _ = spawn(command, nice: nil, capGb: request.capGb, turn: nil, inPlace: true)
            say(cannotRun(command))
            return QueueCode.cannotRun
        }

        defer { log.flush() }
        var waiting = Waiting(request, folders(getpid()), self)
        guard var me = ticket(request, waiting) else { return QueueCode.usage }
        catchSignals()
        store.clearFlags(me.id)
        store.save(me)
        defer { store.drop(me.id) }

        if let refused = waitTurn(&me, request, folderOk: folderOk, &waiting) { return refused }
        return watch(&me, command: command, request, waiting)
    }

    /// Read now: the command may wait for hours, and hog be replaced in the meantime.
    public static func readData() { (_, _, _) = (KnownPrograms.outside, KnownPrograms.calm, ProcessTree.services) }

    /// The watcher of a shell that was running already (`hog enter`): waits for a turn on its behalf, tells `answer` whether it may go
    /// on, and then watches the shell and everything it starts, as `run` does for a command of its own. `wanted` turns false when
    /// nobody waits for the answer any more.
    public func enter(_ request: RunRequest, shell: ProcessMark, wanted: @escaping () -> Bool, answer: (Int32) -> Void) -> Int32 {
        defer { log.flush() }
        guard shell.isAlive else { answer(QueueCode.usage); return QueueCode.usage }
        Self.readData()
        let folderOk = store.prepare()
        if folderOk, let outer = turn(around: shell.pid) {
            let code = surprise(request, in: outer, for: shell.pid) ?? 0
            answer(code)
            return code
        }
        // The shell's: this process was started apart from it.
        var letGo = false, waiting = Waiting(request, folders(shell.pid), self)
        guard var me = ticket(request, waiting) else { answer(QueueCode.usage); return QueueCode.usage }
        catchSignals()
        store.clearFlags(me.id)
        store.save(me)
        defer { if !letGo { store.drop(me.id) } }

        if var refused = waitTurn(&me, request, folderOk: folderOk, &waiting, wanted: { wanted() && shell.isAlive }) {
            // Told to go away while it waited: "no turn", or all that wait would start at the same moment.
            if refused > 128 { refused = QueueCode.cancelled }
            answer(refused)
            return refused
        }
        let start = TicketStore.nowMs()
        begin(me, request, start: start, waiting)
        // Everything the shell starts from here on inherits it.
        let nice = niceness(me)
        if getpriority(PRIO_PROCESS, id_t(shell.pid)) < nice { setpriority(PRIO_PROCESS, id_t(shell.pid), nice) }
        me.root = shell
        store.save(me)
        // Before the shell goes on: it may start its work and be gone in a millisecond, and then nothing tells whose work that is.
        let tree = CommandTree(ProcessTree(shell))
        answer(0)
        let code = loop(&me, root: .shell(shell), tree, request, isOwn: policy.isUnattended(waiting.folders), start: start)
        letGo = receivedSignal != 0
        return code
    }

    /// The ticket for a request; `nil` (after saying so) when the machine could never give that much.
    func ticket(_ request: RunRequest, _ waiting: Waiting) -> Ticket? {
        let memory = probe.memory()
        var ram = request.ramGb ?? policy.defaultRamGb
        let most = (100 - policy.idle.keepFreePct) / 100 * memory.totalGb
        if ram > most, memory.totalGb > 0 {
            guard request.soft else {
                say(t("xin \(gb(ram)) thì không bao giờ tới lượt: máy có \(gb(memory.totalGb)), lúc rảnh cũng phải chừa \(gb(memory.totalGb - most)). Chia nhỏ dữ liệu / bớt luồng.",
                      "\(gb(ram)) would never get a turn: the machine has \(gb(memory.totalGb)) and always keeps \(gb(memory.totalGb - most)). Use smaller batches or fewer workers."))
                return nil
            }
            ram = most
        }
        var ticket = card(request, rank: request.rank + (standsBehind(waiting, policy.mode(at: Date()).mode) ? Courtesy.behind : 0), ram: ram)
        ticket.alone = request.alone
        if request.soft { ticket.soft = true }
        if request.quick { ticket.quick = true }
        if request.calm { ticket.asksCalm = true }
        // For whoever shows the queue: now, because it takes a look at the disk and at the session above.
        let label = JobLabel.make(command: request.command, name: request.name, kind: request.kind, cwd: FileManager.default.currentDirectoryPath, place: ticket.place)
        (ticket.tool, ticket.project) = (label.tool, request.project ?? label.project)
        if !policy.unattended.isEmpty { ticket.unattended = policy.isUnattended(waiting.folders) }
        return ticket
    }

    /// Who it is and where, for the queue and for the log.
    private func card(_ request: RunRequest, rank: Int = 1, ram: Double = 0) -> Ticket {
        // What somebody calls it may say as much as the command itself, and others read it too: whoever waits for this one.
        let name = String(Privacy.scrubArgs(request.name.map { $0.split(whereSeparator: \.isWhitespace).map(String.init) } ?? request.command).split(whereSeparator: \.isWhitespace).joined(separator: " ").prefix(140))
        return Ticket(id: getpid(), rank: rank, at: TicketStore.nowMs(), ram: ram, name: name, place: request.place ?? (FileManager.default.currentDirectoryPath as NSString).lastPathComponent, by: "hog")
    }

    /// Why it may run now, although whoever sits at the machine would feel it.
    func leave(_ request: RunRequest) -> Leave? {
        let said = Leave.first([request.leave, .from(environment)].compactMap { $0 })
        if case .noBuild? = said, request.isNamed { return nil }
        return said
    }

    /// They said to run it: that goes for all of it, also for what hog does not see in it.
    func isAsked(_ request: RunRequest) -> Bool { leave(request)?.isAsked == true }

    /// What was said about it, if that lets it run now. What its caller leaves for later waits all the same when nothing is built this time.
    private func spares(_ request: RunRequest) -> Leave? { leave(request).flatMap { $0.isAsked || !request.whenAway ? $0 : nil } }

    /// Would whoever sits at the machine feel it, and is that theirs to say? Not for what their own sessions run, unless those leave it for later themselves. A session that says they asked for it says that they
    /// will feel it, whatever hog sees in it: then they hear of it (`QueueNews`).
    func isTheirsToSay(_ request: RunRequest, _ folders: [String]) -> Bool { request.whenAway || policy.isUnattended(folders) && (request.disturbs || isAsked(request)) }

    /// The command around it has its turn, and hog did not see that this one is in there: then nobody has asked yet whether somebody is at the machine. It cannot wait in the middle of that, so nothing is run.
    /// Something was said about it: then it runs, and that is written down here, because it gets no ticket.
    private func surprise(_ request: RunRequest, in outer: Ticket, for pid: Int32) -> Int32? {
        guard outer.mayBeFelt != true, isTheirsToSay(request, folders(pid)), QueueControl(store: store).offUntil() == nil, let present = policy.presence(at: Date(), untouchedS: probe.untouchedS()) else { return nil }
        if let said = spares(request) {
            log.append(.init(event: QueueLog.Entry.leave, ticket: card(request), note: said.note, kind: request.kind, why: QueueLog.Entry.leave))
            return nil
        }
        say(t("CHƯA chạy gì: lệnh này làm máy ì, nên \(present.text(lang)). Nó nằm trong một lệnh đang chạy (số \(outer.id)) mà lệnh đó không nói trước. Gọi lại cả lệnh ngoài ở chế độ nền, bọc trong: hog run --when-away -- <lệnh>. Người ngồi máy đã bảo chạy ngay thì thêm dòng đầu: export HOG_ASKED=\"<lời họ nói>\".",
              "NOTHING was run: this one makes the machine hard to use, so it is \(present.text(lang)). It is part of a command that runs already (number \(outer.id)) and did not say so. Call that one again in the background, wrapped in: hog run --when-away -- <command>. If the person at the machine said to run it now, add a first line: export HOG_ASKED=\"<what they said>\"."))
        return QueueCode.notYet
    }

    /// Somebody is at the machine, and a session asked for this that works on its own.
    func standsBehind(_ waiting: Waiting, _ mode: QueuePolicy.Mode) -> Bool { mode == .busy && policy.isUnattended(waiting.folders) }

    func niceness(_ me: Ticket) -> Int32 {
        QueuePolicy.niceness(policy.mode(at: Date()).mode, rank: me.rank, calm: me.asksCalm == true, besideCalm: store.all().contains { $0.id != me.id && $0.needsCalm })
    }

    /// A signal the caller chose to ignore (`nohup`) stays ignored, for hog and for the command.
    func catchSignals() {
        SignalSender.ready()
        for s in [SIGINT, SIGTERM, SIGHUP] where !Self.isIgnored(s) {
            var action = sigaction()
            action.__sigaction_u.__sa_sigaction = { s, info, _ in
                SignalSender.note(info)
                receivedSignal = s
            }
            action.sa_flags = SA_SIGINFO | SA_RESTART
            sigaction(s, &action, nil)
        }
    }

    /// The command that has its turn and that `pid` is part of. Told by the variable `hog run` leaves in the environment, or by the top of a
    /// running command's tree being among its ancestors.
    func turn(around pid: Int32) -> Ticket? {
        let running = Admission.running(store.all())
        guard !running.isEmpty else { return nil }
        let outer = turnVariables.compactMap { environment[$0].flatMap(Int32.init) }
        if let named = running.first(where: { outer.contains($0.id) }) { return named }
        var at = pid
        for _ in 0..<64 where at > 1 {
            guard let b = ProcessReader.bsdInfo(at) ?? ProcessReader.kinfoProc(at) else { return nil }
            let mark = ProcessMark(pid: at, sec: b.startSec, usec: b.startUsec)
            if let around = running.first(where: { $0.root == mark }) { return around }
            at = b.ppid
        }
        return nil
    }

    func isInsideTurn(_ pid: Int32) -> Bool { turn(around: pid) != nil }

    func gb(_ v: Double) -> String { QueueText.gb(v, lang) }
    func cannotRun(_ command: [String]) -> String { t("không chạy được \(command[0])", "cannot run \(command[0])") }

    static func isIgnored(_ s: Int32) -> Bool {
        var now = sigaction()
        guard sigaction(s, nil, &now) == 0 else { return false }
        return unsafeBitCast(now.__sigaction_u.__sa_handler, to: Int.self) == unsafeBitCast(SIG_IGN, to: Int.self)
    }

    // MARK: - Waiting

    enum Turn { case go, again(ms: Double), refused(Int32) }

    /// What a waiting command remembers from look to look.
    struct Waiting {
        /// Where the sessions were opened that it is for. Asked once: while it waits they may end.
        var folders: [String]
        /// It is for when nobody is at the machine. `isSpared`: it would be, but for what was said (`Leave`).
        var isForLater: Bool, isSpared: Bool
        /// Nothing in it has to ask again: by the time it runs nobody is there, or they said to run it. Not when it was said that nothing is built: if something is, that was wrong.
        var mayBeFelt: Bool
        var courtesy = Courtesy()
        var told = "", toldAt = 0.0
        /// Since when only its own size keeps it out.
        var tooBigSince: Double?
        /// The machine slept, or this process was stopped: that long it has not really waited.
        var lookedAt = 0.0, away = 0.0
        var cpu = CPUWindow()
        /// What of the CPU was idle when it was let in; `nil` when that did not matter. For the log.
        var idlePct: Double?
        /// Since when one ahead of it could have gone, as far as it can see (`Admission.look`).
        var readySince: [Int32: Double] = [:]
        /// How long it waited for what, in seconds (`WaitReason.kind`). It goes into the log: only there one can see where the queue is more careful than it has to be.
        var spent: [String: Double] = [:]
        /// What the last look found.
        var kind: String?

        init(_ request: RunRequest, _ folders: [String], _ runner: QueueRunner) {
            self.folders = folders
            let isTheirs = runner.isTheirsToSay(request, folders), isLeft = runner.spares(request) != nil
            (isForLater, isSpared) = (isTheirs && !isLeft, isTheirs && isLeft)
            mayBeFelt = isForLater || runner.isAsked(request)
        }

        /// For the log.
        var waits: [String: Double]? {
            let whole = spent.mapValues { ($0 * 10).rounded() / 10 }.filter { $0.value > 0 }
            return whole.isEmpty ? nil : whole
        }
    }

    /// `nil` = go; otherwise the exit code.
    func waitTurn(_ me: inout Ticket, _ request: RunRequest, folderOk: Bool, _ waiting: inout Waiting, wanted: () -> Bool = { true }) -> Int32? {
        var runner = self, readAt = TicketStore.nowMs()
        while true {
            if !wanted() { return QueueCode.cancelled }
            // Somebody may change the settings while it waits: then all that wait go by the new ones.
            if abs(TicketStore.nowMs() - readAt) > 30_000 {
                let new = QueuePolicy.load(environment: environment)
                if new.warning == nil { runner.policy = new.policy }
                readAt = TicketStore.nowMs()
            }
            // A command may wait for hours: whatever a look allocates is given back before the next one.
            switch autoreleasepool(invoking: { runner.look(&me, request, folderOk: folderOk, &waiting) }) {
            case .go: return nil
            case .refused(let code):
                if receivedSignal != 0 { wasTold(me) }
                return code
            case .again(let ms): Self.sleep(ms: ms)
            }
        }
    }

    /// It goes without having run, or watched to the end, what it was there for: that somebody told it to, and who, is written down.
    private func wasTold(_ me: Ticket) { log.append(.init(event: "told", ticket: me, note: t("nhận tín hiệu dừng", "it was told to stop") + (SignalSender.last()?.text(lang) ?? ""), why: "signal")) }

    func look(_ me: inout Ticket, _ request: RunRequest, folderOk: Bool, _ waiting: inout Waiting) -> Turn {
        if receivedSignal != 0 { return .refused(128 + receivedSignal) }
        if store.cancelAsked(me.id) {
            say(t("đã huỷ khi còn đang chờ.", "cancelled while waiting."))
            return .refused(QueueCode.cancelled)
        }
        let at = TicketStore.nowMs(), since = waiting.lookedAt > 0 ? at - waiting.lookedAt : 0
        if since > Ticket.asleepMs { (waiting.away, waiting.readySince, me.front) = (waiting.away + since, [:], me.front.map { $0 + since }) } else if let kind = waiting.kind { waiting.spent[kind, default: 0] += max(0, since) / 1000 }
        waiting.lookedAt = at
        // Asked for from the menu or the command line: in front of everything else that waits.
        let first = store.takeFlag(QueueControl.Ask.first.rawValue, me.id), ahead = store.takeFlag(QueueControl.Ask.ahead.rawValue, me.id)
        let mode = policy.mode(at: Date()), isBehind = standsBehind(waiting, mode.mode)
        if let first {
            (me.rank, me.lineOnly) = (Admission.rank(firstAt: first), nil)
        } else if let ahead, me.rank >= 0 || me.lineOnly == true, isBehind || !mode.limits.othersFirst {
            // Asked for by a session. What a person put first stays that, and while somebody is at the machine everybody else's go before the sessions' anyway, on nothing but the memory that is there.
            (me.rank, me.lineOnly) = (Admission.rank(firstAt: ahead, bySession: true), true)
        }
        // That it stands elsewhere in the line than those like it is for the waiting. Once it runs it gives way with them when memory runs short.
        let mayBeFelt: Bool? = waiting.mayBeFelt ? true : nil
        func letIn(_ t: inout Ticket) {
            (t.state, t.since, t.front, t.why, t.dueAt, t.untilAway) = (.running, TicketStore.nowMs(), nil, nil, nil, nil)
            t.mayBeFelt = mayBeFelt
            if t.rank >= 0 || t.lineOnly == true { (t.rank, t.lineOnly) = (request.rank + (isBehind ? Courtesy.behind : 0), nil) }
        }
        me.untilAway = nil
        if QueueControl(store: store).offUntil() != nil { return goUncoordinated(&me, folderOk: folderOk, at: at, letIn) }
        // Unless the person has put it first: then they want it now.
        if waiting.isForLater, me.rank >= 0 || me.lineOnly == true, let present = policy.presence(at: Date(), untouchedS: probe.untouchedS()) {
            if waiting.kind == present.kind, since <= Ticket.asleepMs { waiting.away += since }
            me.rank = request.rank + (isBehind ? Courtesy.behind : 0)
            return standAside(&me, present, now: at, &waiting)
        }
        // A session put it first, and that is over: it goes back to where it was.
        if me.lineOnly == true, me.rank < 0, !Admission.isTurn(me, now: at) { (me.rank, me.lineOnly, me.front) = (request.rank + (isBehind ? Courtesy.behind : 0), nil, nil) }
        let peers = store.all()
        if me.rank >= 0 {
            let asked = Admission.rank(request.rank, afterMs: at - me.at - waiting.away)
            me.rank = store.courtesy(isBehind) { waiting.courtesy.rank(asked, me: me.id, isBehind: isBehind, among: peers, head: &$0, now: at) }
            (me.lineOnly, me.dueAt) = (waiting.courtesy.isDue ? true : nil, waiting.courtesy.dueMs ?? me.dueAt)
        }
        var machine = probe.full()
        // Whoever has waited knows the CPU of the last seconds. For others it takes time to find out, so they do that only when nothing else keeps them out.
        probe.note(&waiting.cpu)
        let lookMs = Admission.cpuLookMs(for: me, mode.limits, among: peers, now: at)
        if machine.cpuIdlePct == nil, let lookMs { machine.cpuIdlePct = waiting.cpu.idlePct(overMs: lookMs) }
        var isKnown = lookMs == nil || machine.cpuIdlePct != nil, isAsked = false
        let overdue = Set(waiting.readySince.filter { at - $0.value >= Admission.overdueMs }.keys)
        if !isKnown, let lookMs, Admission.look(me, among: peers, machine: machine, policy: policy, mode: mode.mode, limits: mode.limits, overdue: overdue, now: at).reason == nil {
            (machine.cpuIdlePct, isKnown, isAsked) = (probe.cpuIdlePct(&waiting.cpu, overMs: lookMs), true, true)
            if receivedSignal != 0 { return .refused(128 + receivedSignal) }
        }
        waiting.idlePct = machine.cpuIdlePct
        let asItWas = me
        var ticket = me, again = false, ready: [Int32] = []
        let decide = { (lock: DecisionLock?) -> (go: Bool, reason: WaitReason?) in
            // Read again: finding out about the CPU may have taken seconds, and what others have taken in the meantime is in their tickets already.
            let memory = probe.memory()
            (machine.freePct, machine.unusedGb, machine.pressure) = (memory.freePct, memory.unusedGb, memory.pressure)
            let all = store.all()
            // Somebody has got in while this one was looking, and now it has to wait for the CPU after all: of several that come in the same moment each saw that nobody runs.
            // When macOS was asked and does not say, asking again leads nowhere, and nobody is kept waiting for that.
            if machine.cpuIdlePct == nil, !isAsked, Admission.cpuLookMs(for: ticket, mode.limits, among: all, now: TicketStore.nowMs()) != nil { isKnown = false }
            let verdict = Admission.look(ticket, among: all, machine: machine, policy: policy, mode: mode.mode, limits: mode.limits, overdue: overdue, now: TicketStore.nowMs()), reason = verdict.reason
            ready = verdict.ready
            // Or somebody left: there is room now, but the CPU has not been measured.
            if reason == nil, !isKnown { again = true; return (false, nil) }
            if reason == nil {
                letIn(&ticket)
            } else if ticket.front == nil {
                // First of all that wait, or of those that running commands can make room for.
                let first = Admission.waiting(all).first { !$0.isAsleep(now: at) }, next = Admission.first(all, machine: machine, limits: mode.limits, now: at)
                if ticket.id == first?.id || ticket.id == next?.id { ticket.front = TicketStore.nowMs() }
            }
            ticket.why = reason.map { words($0, ticket, among: all) }
            // It stood still for seconds in the middle of this, and others have decided in the meantime: once more, on new numbers.
            if lock?.isOurs == false { (ticket, again) = (asItWas, true); return (false, nil) }
            store.save(ticket)
            if reason == nil { afterEntering() }
            // Or while it wrote: whoever decided then did not see that it runs. It takes that back.
            if lock?.isOurs == false {
                (ticket, again) = (asItWas, true)
                store.save(ticket)
                return (false, nil)
            }
            return (reason == nil, reason)
        }
        let answer = folderOk ? store.exclusively(decide) : decide(nil)
        me = ticket
        waiting.readySince = Dictionary(ready.map { ($0, waiting.readySince[$0] ?? at) }) { a, _ in a }
        if let answer, answer.go {
            store.courtesy(isBehind) { waiting.courtesy.entered(&$0, now: TicketStore.nowMs()) }
            return .go
        }
        if again { return .again(ms: 20) }

        let now = TicketStore.nowMs(), waited = now - me.at - waiting.away, kind = answer?.reason?.kind ?? "busy"
        waiting.kind = kind.hasPrefix("behind") ? "behind" : kind
        let why = answer?.reason.map { words($0, me, among: peers) } ?? t("hàng đang bận", "the queue is busy")
        if waited >= request.waitMinutes * 60_000 {
            say(t("chưa tới lượt sau \(span(waited)) (\(why)) — CHƯA chạy gì. Làm việc khác rồi gọi lại, đừng chạy thẳng ngoài hàng.",
                  "no turn after \(span(waited)) (\(why)) — NOTHING was run. Do something else and call again; do not run it outside the queue."))
            log.append(.init(event: "timeout", ticket: me, waited: (waited / 1000).rounded(), waits: waiting.waits, note: why))
            return .refused(QueueCode.notYet)
        }
        if takeWhatThereIs(&me, request, answer?.reason, among: peers, machine: machine, limits: mode.limits, now: now, &waiting) { return .again(ms: 20) }
        // With many in line the reason changes every few seconds. Whoever called wants to know that it waits, and what for, once in a while.
        let silent = now - waiting.toldAt
        if waiting.told.isEmpty || silent > 5 * 60_000 || waiting.told != waiting.kind && silent > 60_000 {
            say(t("chờ (số \(me.id)): \(why)", "waiting (number \(me.id)): \(why)"))
            (waiting.told, waiting.toldAt) = (waiting.kind ?? kind, now)
        }
        return .again(ms: (probe.fake?.tickMs ?? 1000) * Double.random(in: 1.5...2.5))
    }

    /// Somebody is at the machine, and this is for when nobody is. Until then it is in nobody's way, and none of that is waiting: it does not count for its turn, nor for how long the caller wants to wait.
    private func standAside(_ me: inout Ticket, _ present: WaitReason, now: Double, _ waiting: inout Waiting) -> Turn {
        let why = present.text(lang)
        (me.untilAway, me.lineOnly, me.dueAt, me.front, me.why) = (true, nil, nil, nil, why)
        store.save(me)
        (waiting.courtesy, waiting.tooBigSince, waiting.readySince, waiting.kind) = (Courtesy(), nil, [:], present.kind)
        if waiting.told != present.kind {
            say(t("CHƯA chạy (số \(me.id)), \(why). Làm việc khác, đừng ngồi chờ. Người ngồi máy muốn chạy ngay thì huỷ (hog queue cancel \(me.id)) rồi gọi lại với dòng đầu: export HOG_ASKED=\"<lời họ nói>\"",
                  "NOT running yet (number \(me.id)), \(why). Do something else, do not sit and wait. If the person at the machine wants it now: hog queue cancel \(me.id), then call again with a first line: export HOG_ASKED=\"<what they said>\""))
            (waiting.told, waiting.toldAt) = (present.kind, now)
        }
        return .again(ms: (probe.fake?.tickMs ?? 1000) * Double.random(in: 1.5...2.5))
    }

    /// Why it waits. Whoever came first and sees others go in before it wants to know what for, and so does a person whose command waits for one that a session runs on its own.
    func words(_ reason: WaitReason, _ me: Ticket, among tickets: [Ticket]) -> String {
        guard case .behind = reason else { return reason.text(lang) }
        if me.rank >= 0, me.rank % Courtesy.behind == 2 {
            let minutes = QueueText.whole(Admission.yieldMs / 60_000)
            return reason.text(lang) + t(" (lệnh này xin nhường: \(minutes) phút rồi thì xếp như lệnh thường)", " (it was told to let others go first: after \(minutes) minutes it stands in line like any other)")
        }
        if me.rank >= Courtesy.behind { return reason.text(lang) + t(" (giờ có người ngồi máy: lệnh của phiên khác đi trước)", " (somebody is at the machine: other sessions' commands go first)") }
        guard tickets.contains(where: { $0.state == .waiting && $0.rank >= 0 && $0.lineOnly == true && Admission.before($0, me) }) else { return reason.text(lang) }
        let (behind, held) = (QueueText.whole(Courtesy.turnMs / 60_000), QueueText.whole(Courtesy.heldMs / 60_000))
        return reason.text(lang) + t(" (có lệnh đã nhường \(behind) phút nên được giữ chỗ, nhiều nhất \(held) phút)", " (one has let others go first for \(behind) minutes: what is freed is kept for it, \(held) minutes at most)")
    }

    /// Coordination is off: nobody waits for room. But all that stood in line do not start in the same second either — that is how a
    /// machine goes down — they go one after the other, a few seconds apart.
    private func goUncoordinated(_ me: inout Ticket, folderOk: Bool, at: Double, _ letIn: (inout Ticket) -> Void) -> Turn {
        let asItWas = me, gap = (probe.fake?.tickMs).map { $0 * 5 } ?? 5000
        var ticket = me
        let decide = { (lock: DecisionLock) -> Bool in
            let all = store.all(), last = Admission.running(all).filter { !$0.isStray }.compactMap(\.since).max() ?? 0
            let next = Admission.waiting(all).first { !$0.isAsleep(now: at) }
            guard (next == nil || next?.id == ticket.id) && abs(TicketStore.nowMs() - last) >= gap && lock.isOurs else { store.save(ticket); return false }
            letIn(&ticket)
            store.save(ticket)
            afterEntering()
            // As in `look`: it may have stood still while it wrote.
            guard !lock.isOurs else { return true }
            ticket = asItWas
            store.save(ticket)
            return false
        }
        let go = folderOk ? store.exclusively(decide) ?? false : true
        me = ticket
        return go ? .go : .again(ms: min(gap / 5, 1000))
    }

    /// The machine may never have as much free as hog guessed, and the caller never asked for that much. So a guess does not keep a
    /// command out for ever: it takes what there is (`Admission.instead`). If it does need more, the brake is still there. True when it asks for less from now on.
    func takeWhatThereIs(_ me: inout Ticket, _ request: RunRequest, _ reason: WaitReason?, among peers: [Ticket], machine: MachineState, limits: QueueLimits, now: Double,
                         _ waiting: inout Waiting) -> Bool {
        guard request.soft else { return false }
        switch reason {
        case .room?, .budget?: break
        case .cpu?, .calm?, .pressure?: return false  // passes; its size is still what matters afterwards
        default: waiting.tooBigSince = nil; return false
        }
        let since = waiting.tooBigSince ?? now
        waiting.tooBigSince = since
        let minutes = (now - since) / ((probe.fake?.tickMs).map { $0 * 10 } ?? 60_000)
        guard let less = Admission.instead(of: me, among: peers.filter { $0.id != me.id }, machine: machine, limits: limits, afterMinutes: minutes, now: now) else { return false }
        me.ram = less
        say(t("máy không trống tới mức hog đoán: vào với \(gb(me.ram)) đang có, hog canh sát.",
              "there is less free than hog guessed: it goes in with the \(gb(me.ram)) there is, closely watched."))
        return true
    }

    func span(_ ms: Double) -> String { QueueText.span(ms: ms, lang) }

    // MARK: - Running

    /// What is watched: a command hog started, which it can collect, or a shell that was running already.
    enum Root {
        case child(Int32)
        case shell(ProcessMark)
        var pid: Int32 { switch self { case .child(let p): p; case .shell(let m): m.pid } }
    }

    func begin(_ me: Ticket, _ request: RunRequest, start: Double, _ waiting: Waiting) {
        let waited = start - me.at
        if request.soft {
            say(waited > 5000 ? t("tới lượt sau \(span(waited)) (số \(me.id), dự trù \(gb(me.ram)))", "its turn after \(span(waited)) (number \(me.id), \(gb(me.ram)) set aside)")
                : t("còn chỗ, chạy ngay (số \(me.id), dự trù \(gb(me.ram)))", "there is room, running now (number \(me.id), \(gb(me.ram)) set aside)"))
        } else {
            say(waited > 5000 ? t("tới lượt sau \(span(waited)), giữ \(gb(me.ram)) cho cả cây tiến trình", "its turn after \(span(waited)), with \(gb(me.ram)) kept for it and everything it starts")
                : t("chạy, giữ \(gb(me.ram)) cho cả cây tiến trình", "running, with \(gb(me.ram)) kept for it and everything it starts"))
        }
        log.later(.init(event: "start", ticket: me, waited: (waited / 1000).rounded(), waits: waiting.waits, idle: waiting.idlePct?.rounded(), note: leave(request)?.note, kind: request.kind,
                        why: waiting.isSpared && policy.presence(at: Date(), untouchedS: probe.untouchedS()) != nil ? QueueLog.Entry.leave : nil))
    }

    func watch(_ me: inout Ticket, command: [String], _ request: RunRequest, _ waiting: Waiting) -> Int32 {
        let start = TicketStore.nowMs()
        begin(me, request, start: start, waiting)
        guard let child = spawn(command, nice: niceness(me), capGb: request.capGb, turn: me.id) else {
            say(cannotRun(command))
            return QueueCode.cannotRun
        }
        me.root = ProcessMark(living: child)
        store.save(me)
        return loop(&me, root: .child(child), CommandTree(ProcessTree(root: child)), request, isOwn: policy.isUnattended(waiting.folders), start: start)
    }

    /// A shell can end and leave heavy work behind (`nohup … &`). Less than this is not worth a watcher.
    static let leftoverGb = 0.3
    /// So long a command that was told to end has for it, together with everything it does on its way out.
    static let farewellMs = 3000.0
    /// A look that comes this much later than planned is worth a line in the log.
    static let lateMs = 150.0

    static func orphans(_ members: [TreeMember], of root: ProcessMark?) -> [Int32]? {
        let pids = members.filter { $0.ppid == 1 && $0.mark != root }.map(\.pid)
        return pids.isEmpty ? nil : pids
    }

    /// `isOwn`: a session asked for it that works on its own.
    func loop(_ me: inout Ticket, root: Root, _ tree: CommandTree, _ request: RunRequest, isOwn: Bool, start: Double) -> Int32 {
        // The one thread that must run when the machine is at its worst.
        OnTime.now()
        let fake = probe.fake
        var judge = JobGuard(me: me.id, askedGb: me.ram, soft: request.soft, guessedGb: request.ramGb ?? policy.defaultRamGb, fromNothing: true, startedMs: start, stuckMinutes: policy.stuckMinutes, brakeMs: fake?.brakeMs ?? 3000,
                             graceMs: fake?.graceMs ?? 10_000, tickMs: fake?.tickMs ?? 250, worthGb: fake?.worthGb ?? JobGuard.worthStoppingGb)
        let brakePct = policy.mode(at: Date()).limits.brakePct
        var peak = 0.0, savedAt = 0.0
        /// When the next look was due, and how much later than that the latest one came: how fast something may grow unseen depends on it. `wokeMs`: how much of that this thread had only slept too long;
        /// the rest went by until macOS had said what runs.
        var dueMs = Double.infinity, latestMs = 0.0, wokeMs = 0.0
        defer { if latestMs >= Self.lateMs { log.later(.init(event: "late", ticket: me, seconds: Self.short(latestMs / 1000), note: "woke \(QueueText.whole(wokeMs)) ms late", kind: request.kind)) } }
        /// The shell has ended, what it left running is still watched. Since when that is too little to bother.
        var orphaned = false, settled = false, smallSince: Double?
        /// The caller has been told that it does nothing.
        var toldIdle = false
        /// What its simulator holds, and when that was asked last. Only where something works a screen.
        var simulators: Patient<Double>?, simulatorsAt = -Double.infinity
        /// hog was told to end, and with it the command. What the command itself ended with, once it has.
        var told: (signal: Int32, ms: Double, by: String)?, result: Int32?
        var portAdvice = PortAdvice()
        let writer = TicketWriter(store)
        // However this ends, nothing stays paused: once hog is gone nobody knows whom to wake.
        defer { writer.close(); if !tree.held.isEmpty { tree.letGo() } }
        afterSpawn()
        let ended = ExitWaiter(root.pid)

        while true {
            let code: Int32? = autoreleasepool {
                let wait = judge.nextDelayMs(at: TicketStore.nowMs())
                dueMs = TicketStore.nowMs() + wait
                ended.wait(ms: wait)
                let woke = TicketStore.nowMs() - dueMs
                switch root {
                case .child(let child):
                    // Always asked, whatever woke us: a command that ended before the kernel could be told to report it sends nothing.
                    if result == nil, let code = Self.reap(child) {
                        result = code
                        // Killed by somebody while all of it was paused: what is left goes on.
                        if !tree.held.isEmpty { tree.letGo() }
                        // Told to end in the same moment: then what it leaves behind is not meant to go on (below).
                        if told == nil, receivedSignal == 0 { return finish(me, request, code: code, stop: nil, peak: peak, start: start, left: tree.members()) }
                    }
                case .shell(let shell):
                    if !orphaned, !shell.isAlive {
                        // Whoever reads the shell's output is waiting for the last writer to go: that must not be hog.
                        QuietOutput.silence()
                        orphaned = true
                    }
                }
                let members = tree.members()
                let used = members.reduce(0) { $0 + $1.gb }, big = members.max { $0.footprintBytes < $1.footprintBytes }
                let now = TicketStore.nowMs()
                // Longer than that nobody was looking at all: the machine slept, or hog was stopped. The command has not run any longer for it.
                if now - dueMs < JobGuard.gapMs { if now - dueMs > latestMs { (latestMs, wokeMs) = (now - dueMs, max(0, woke)) } } else { me.since = me.since.map { $0 + now - dueMs } }
                let worksOutside = tree.worksOutside(members), needsCalm = tree.needsCalm(members, at: now)
                // Somebody sits down at the machine while it runs, or gets up.
                let mode = policy.mode(at: Date()), rank = Courtesy.rank(ofRunning: me.rank, isOwn: isOwn, mode.mode)
                me.orphans = Self.orphans(members, of: me.root)
                if (me.firm == true) != worksOutside || (me.calm == true) != needsCalm || me.rank != rank {
                    (me.firm, me.calm, me.rank) = (worksOutside ? true : nil, needsCalm ? true : nil, rank)
                    writer.save(me)
                }
                // For as long as its simulator is open, whether it works it right now or not.
                if needsCalm || me.asksCalm == true || me.elsewhere != nil, abs(now - simulatorsAt) >= simulatorsEveryMs {
                    let ask = simulators ?? Patient(0) { [simulatorsGb] in simulatorsGb(start) }, held = ask.answer(withinMs: 1).value  // nobody waits here: a late answer is there at the next look
                    (simulators, simulatorsAt, me.elsewhere) = (ask, now, held >= 0.1 ? Self.short(held) : nil)
                }
                let isPaused = judge.isPaused, justTold = receivedSignal != 0 && told == nil
                if receivedSignal != 0 {
                    if case .shell = root {
                        // Somebody wants hog to go, not the command. Nothing stays paused, and the ticket stays for whoever watches next.
                        if isPaused { tree.letGo() }
                        (me.frozen, me.held, me.used, me.peak) = (nil, nil, used, max(peak, used))
                        writer.save(me, waitMs: 500)
                        wasTold(me)
                        return 128 + receivedSignal
                    }
                    // The command has probably heard it too: a terminal tells the whole group, and so does a program that has waited long enough. Then it is just cleaning up
                    // after itself, and whoever stops it now leaves that half done. So it gets a moment, watched as before. Told twice means now; twice in the same moment is
                    // somebody who tells the group and hog as well.
                    if justTold { (told, receivedSignal) = ((receivedSignal, now, SignalSender.last()?.text(lang) ?? ""), 0) } else if let told, now - told.ms < 500 { receivedSignal = 0 }
                }
                if let told {
                    let text = t("nhận tín hiệu dừng", "it was told to stop") + told.by, code = result.flatMap { $0 == 0 ? nil : $0 } ?? 128 + told.signal
                    if result != nil, members.isEmpty, tree.isFresh { return finish(me, request, code: result, stop: result == 0 ? nil : text, why: "signal", peak: peak, start: start, left: []) }
                    if receivedSignal != 0 || now - told.ms >= Self.farewellMs {
                        return end(&me, request, root, tree, members, writer, code: code, text, why: "signal", urgent: false, peak: peak, start: start)
                    }
                }
                if orphaned {
                    if members.isEmpty, tree.isFresh { return finish(me, request, code: nil, stop: nil, peak: peak, start: start, left: []) }
                    // The ticket has to name a process that lives, or nobody could take over from here.
                    if let big, me.root?.isAlive != true { me.root = big.mark; writer.save(me) }
                    if !settled {
                        settled = true
                        judge.settle(used)
                        (me.ram, me.used) = (judge.askedGb, used)
                        writer.save(me)
                    }
                    if used >= Self.leftoverGb || !tree.isFresh { smallSince = nil }
                    let since = smallSince ?? now
                    smallSince = used < Self.leftoverGb ? since : nil
                    if used < Self.leftoverGb, tree.isFresh, !judge.isPaused, now - since >= min(5000, judge.tickMs * 20) {
                        return finish(me, request, code: nil, stop: nil, peak: peak, start: start, left: [])
                    }
                }
                peak = max(peak, used)
                // What it started while being paused is paused too.
                if isPaused {
                    tree.letGoOfOthers(members)
                    if tree.leaks(members) {
                        me.held = Array(tree.held.union(members.map(\.mark)))
                        writer.save(me, waitMs: 30)
                        tree.hold(members)
                    }
                }

                let cancel = store.cancelAskedOfRunning(me.id)
                // Said once: whoever asked is waiting for an answer.
                if cancel.inLine, me.stays == nil { me.stays = now; writer.save(me) }
                var input = JobGuard.Input(ms: now, usedGb: used, cpuS: members.reduce(0) { $0 + Double($1.cpuNs) / 1e9 }, biggest: big?.name ?? "", biggestGb: big?.gb ?? 0,
                                           machine: probe.memory(), limits: policy.limits(mode.limits, for: me, since: brakePct), cancelAsked: cancel.stop)
                // Standing still it could not even clean up.
                input.resumeAsked = isPaused && (justTold || store.takeFlag(QueueControl.Ask.resume.rawValue, me.id) != nil)
                input.switchedOff = QueueControl(store: store).offUntil() != nil
                (input.worksOutside, input.isFresh) = (worksOutside, tree.isFresh)
                let action = judge.step(input, tickets: store.all)
                if (me.over == true) != judge.isOver || (me.quiet == true) != judge.isQuiet {
                    (me.over, me.quiet) = (judge.isOver ? true : nil, judge.isQuiet ? true : nil)
                    writer.save(me)
                }
                switch action {
                case .none:
                    if abs(now - savedAt) >= 1000 {
                        (me.ram, me.used, me.peak, savedAt) = (judge.askedGb, used, peak, now)
                        writer.save(me)
                        if let ports = portAdvice.due(me.id, probe) { say(ports.advice(lang)) }
                    }
                case .share(let ram):
                    (me.ram, me.used, me.peak, savedAt) = (ram, used, peak, now)
                    writer.save(me)
                case .idle:
                    // Left running by the shell on purpose, a server perhaps: it no longer holds a place at all.
                    if orphaned { return finish(me, request, code: nil, stop: nil, peak: peak, start: start, left: []) }
                    // Nobody waits for it either, though it asked to be the only one.
                    (me.ram, me.used, me.peak, me.alone, savedAt) = (judge.askedGb, used, peak, false, now)
                    writer.save(me)
                    if !toldIdle, !request.soft {
                        toldIdle = true
                        let minutes = QueueText.whole(policy.stuckMinutes)
                        say(t("\(minutes) phút rồi không dùng CPU: nó vẫn chạy, hog chỉ thôi giữ chỗ cho nó. Nếu nó treo: hog queue cancel \(me.id)",
                              "no CPU used for \(minutes) minutes: it goes on, hog only stops keeping memory for it. If it hangs: hog queue cancel \(me.id)"))
                        log.later(.init(event: "idle", ticket: me, peak: Self.short(peak), kind: request.kind))
                    }
                case .pause:
                    _ = store.takeFlag(QueueControl.Ask.resume.rawValue, me.id)  // one that came too late for the last pause is not meant for this one
                    // On disk first, so whoever takes over knows what to let go again; but not for long, memory is running out.
                    (me.frozen, me.held) = (true, members.map(\.mark))
                    writer.save(me, waitMs: 30)
                    tree.pause(members)
                    me.held = Array(tree.held)
                    writer.save(me)
                    let left = input.machine.freePct.map { "\(QueueText.whole($0)) %" } ?? "?"
                    say(judge.isHeldForSpeed
                        ? t("tạm dừng: nó vừa phình rất nhanh, máy còn trống \(left) RAM. Đủ chỗ thì vài giây nữa tự chạy tiếp, không mất gì.",
                            "paused: it has just grown very fast, with \(left) of the memory free. It goes on by itself in a few seconds if there is room; nothing is lost.")
                        : t("tạm dừng: máy chỉ còn trống \(left) RAM. Đủ chỗ thì tự chạy tiếp, không mất gì.", "paused: only \(left) of the memory is free. It goes on by itself when there is room; nothing is lost."))
                    log.later(.init(event: "pause", ticket: me, peak: Self.short(peak), note: left, kind: request.kind, why: judge.pauseKey))
                case .resume:
                    tree.letGo()
                    (me.frozen, me.held) = (nil, nil)
                    writer.save(me)
                    let enough = (input.machine.freePct ?? 0) >= input.limits.brakePct
                    if !justTold { say(enough ? t("chạy tiếp: máy đã đủ RAM.", "going on: there is enough memory again.") : t("chạy tiếp.", "going on.")) }
                    log.later(.init(event: "resume", ticket: me, kind: request.kind))
                case .stop(let reason):
                    return end(&me, request, root, tree, members, writer, code: reason.code, reason.text(lang), why: reason.key, urgent: reason.urgent, peak: peak, start: start)
                }
                return nil
            }
            if let code { return code }
        }
    }

    /// Stops the command, says why, and gives the exit code.
    func end(_ me: inout Ticket, _ request: RunRequest, _ root: Root, _ tree: CommandTree, _ members: [TreeMember], _ writer: TicketWriter, code: Int32, _ text: String, why: String, urgent: Bool,
             peak: Double, start: Double) -> Int32 {
        // Everything stands still for a moment on its way out. If hog dies right then, whoever finds the ticket knows whom to wake.
        (me.frozen, me.held, me.beside, me.leaving) = (true, members.map(\.mark), tree.beside, TicketStore.nowMs())
        writer.save(me, waitMs: 30)
        let text = !tree.worksOutside(members) ? text
            : text + " " + t("Phần đang chạy ở máy chủ có thể vẫn làm xong: kiểm lại bên đó trước khi gọi lại.", "What the server was in the middle of may still be finished over there: look before you run it again.")
        guard case .shell(let shell) = root else {
            tree.stop(members, urgent: urgent, root: me.root)
            if case .child(let child) = root { _ = Self.reap(child) }
            return finish(me, request, code: code, stop: text, why: why, peak: peak, start: start, left: tree.members())
        }
        // Said before it is stopped: once the shell is gone nobody reads its output. And while it stands still already: it must not grow while somebody writes.
        tree.pause(members)
        let end = finish(me, request, code: code, stop: text, why: why, peak: peak, start: start, left: [])
        tree.stop(members, urgent: urgent, root: shell)
        return end
    }

    /// `code` is `nil` for a shell that ended by itself: its exit code belongs to whoever started it, and so does the last word.
    func finish(_ me: Ticket, _ request: RunRequest, code: Int32?, stop: String?, why: String? = nil, peak: Double, start: Double, left: [TreeMember]) -> Int32 {
        let took = TicketStore.nowMs() - start
        log.later(.init(event: "end", ticket: me, peak: Self.short(peak), seconds: (took / 1000).rounded(), code: code, note: stop, kind: request.kind, why: why))
        guard let code else { return 0 }
        // `me.ram` has followed what it used. Nobody asked for what hog guessed, so there is nothing to say about that either.
        let asked = request.soft ? me.ram : request.ramGb ?? policy.defaultRamGb
        func advice() -> String { request.soft ? "" : hint(peak: peak, asked: asked, took: took) }
        if let stop {
            // Next time it is let in when there is that much, and gives way like all others.
            say(t("ĐÃ DỪNG (mã \(code)) sau \(span(took)): \(stop)", "STOPPED (exit \(code)) after \(span(took)): \(stop)") + (why == StopReason.machineLow(freePct: nil).key && peak > asked ? advice() : ""))
        } else {
            say(t("xong \(span(took)), mã \(code) · đỉnh \(gb(peak)) / xin \(gb(asked))", "done in \(span(took)), exit \(code) · peak \(gb(peak)) of \(gb(asked))") + advice())
        }
        if !left.isEmpty {
            let names = left.prefix(6).map { "\($0.name) (\($0.pid))" }.joined(separator: ", ")
            say(t("còn \(left.count) tiến trình con chưa tắt: \(names) — tự bật thì tự tắt.", "\(left.count) of its processes still run: \(names)."))
        }
        return code
    }

    /// Asking close to the real peak lets more commands run together, and one that uses more than it said gives way first. A very short run that took little says little.
    func hint(peak: Double, asked: Double, took: Double) -> String {
        let fit = max(0.5, (peak * 1.1 * 2).rounded(.up) / 2), isMore = peak > asked * 1.1
        guard isMore ? fit > asked : took > 5000 && fit <= asked - 0.5 else { return "" }
        let n = fit == fit.rounded() ? String(QueueText.whole(fit)) : String(format: "%.1f", fit)
        return isMore ? t(" — quá phần đã xin, lần sau `--ram \(n)`", " — more than it asked for, next time `--ram \(n)`") : t(" — lần sau `--ram \(n)` là đủ", " — next time `--ram \(n)` is enough")
    }

    static func short(_ v: Double) -> Double { v.isFinite ? (v * 100).rounded() / 100 : 0 }

    // MARK: - Processes

    /// Starts the command with this terminal and environment, at a lower priority than what the person is doing. `inPlace`: this process becomes the command, and the call
    /// comes back only when that did not work.
    func spawn(_ command: [String], nice: Int32?, capGb: Double?, turn: Int32?, inPlace: Bool = false) -> Int32? {
        var argv = command
        if let capGb, let selfPath {
            argv = [selfPath, "__exec", "--cap", "\(capGb)"] + (nice.map { ["--nice", "\($0)"] } ?? []) + ["--"] + command
        } else if let nice {
            argv = ["/usr/bin/nice", "-n", "\(nice)"] + command
        }
        var env = environment
        if let turn { for v in turnVariables { env[v] = String(turn) } }
        var cArgs: [UnsafeMutablePointer<CChar>?] = argv.map { strdup($0) } + [nil]
        var cEnv: [UnsafeMutablePointer<CChar>?] = env.map { strdup("\($0)=\($1)") } + [nil]
        defer { cArgs.forEach { free($0) }; cEnv.forEach { free($0) } }
        // hog ignores SIGPIPE for itself; the command gets the usual behaviour back, or `yes | head` inside it would never end.
        var attributes: posix_spawnattr_t?
        var usual = sigset_t()
        sigemptyset(&usual)
        sigaddset(&usual, SIGPIPE)
        guard posix_spawnattr_init(&attributes) == 0 else { return nil }
        defer { posix_spawnattr_destroy(&attributes) }
        posix_spawnattr_setsigdefault(&attributes, &usual)
        posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETSIGDEF | (inPlace ? POSIX_SPAWN_SETEXEC : 0)))
        var pid: pid_t = 0
        guard posix_spawnp(&pid, argv[0], nil, &attributes, &cArgs, &cEnv) == 0 else { return nil }
        return pid
    }

    /// The exit code once the child has ended, in the shell's form (128 + signal). `nil` while it runs.
    static func reap(_ child: Int32) -> Int32? {
        var status: Int32 = 0
        let r = waitpid(child, &status, WNOHANG)
        if r == 0 || (r < 0 && errno == EINTR) { return nil }
        if r < 0 { return 1 }  // someone else collected it
        return status & 0x7f == 0 ? (status >> 8) & 0xff : 128 + (status & 0x7f)
    }

    /// Returns early when a signal arrives.
    static func sleep(ms: Double) {
        var ts = delay(ms: ms)
        nanosleep(&ts, nil)
    }

    /// 1 ms … 1 minute, whatever comes in.
    static func delay(ms: Double) -> timespec {
        let ns = ms.isFinite ? Int(min(max(ms, 1), 60_000) * 1_000_000) : 250_000_000
        return timespec(tv_sec: ns / 1_000_000_000, tv_nsec: ns % 1_000_000_000)
    }
}

/// Sleeps, but wakes at once when the child ends.
struct ExitWaiter {
    private let queue: Int32

    init(_ child: Int32) {
        queue = kqueue()
        var e = kevent(ident: UInt(max(child, 0)), filter: Int16(EVFILT_PROC), flags: UInt16(EV_ADD), fflags: NOTE_EXIT, data: 0, udata: nil)
        if queue >= 0 { _ = kevent(queue, &e, 1, nil, 0, nil) }
    }

    func wait(ms: Double) {
        var ts = QueueRunner.delay(ms: ms)
        var out = kevent()
        if queue < 0 { nanosleep(&ts, nil) } else { _ = kevent(queue, nil, 0, &out, 1, &ts) }
    }
}

/// Writes one ticket off the watching thread: with the disk choked by swapping a write can take seconds, and the watcher must not
/// wait for it. The latest ticket wins.
final class TicketWriter: @unchecked Sendable {
    private let store: TicketStore
    private let queue = DispatchQueue(label: "hog.ticket", qos: .userInitiated)
    private let lock = NSLock()
    private var next: Ticket?
    private var closed = false

    init(_ store: TicketStore) { self.store = store }

    /// Waits at most `waitMs` for it to be on disk.
    func save(_ ticket: Ticket, waitMs: Int = 0) {
        lock.lock()
        let idle = next == nil
        if !closed { next = ticket }
        lock.unlock()
        let done = DispatchSemaphore(value: 0)
        if idle { queue.async { self.write(); done.signal() } } else if waitMs > 0 { queue.async { done.signal() } }
        if waitMs > 0 { _ = done.wait(timeout: .now() + .milliseconds(waitMs)) }
    }

    private func write() {
        autoreleasepool {
            lock.lock()
            let ticket = closed ? nil : next
            next = nil
            lock.unlock()
            if let ticket { store.save(ticket) }
        }
    }

    /// Nothing is written after this: the ticket is about to be removed.
    func close() {
        lock.lock()
        closed = true
        lock.unlock()
        let done = DispatchSemaphore(value: 0)
        queue.async { done.signal() }
        _ = done.wait(timeout: .now() + 2)
    }
}

/// A hard limit set by the kernel, for tools that ask for one huge block at once: no watcher is fast enough for that, and this is
/// also the only thing that refuses wired graphics buffers. Every process maps hundreds of GB of address space before it does
/// anything, so the limit is what is mapped now plus `gb`. Children inherit it. Tools that reserve address space ahead of time
/// (JavaScript engines, WebAssembly) need a lot of room or fail to start: this is opt-in, per command.
public enum MemoryCap {
    public static func apply(gb: Double) -> Bool {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
        let kr = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
        }
        guard kr == KERN_SUCCESS, gb.isFinite, gb > 0, gb < 1_000_000 else { return false }
        let limit = UInt64(info.virtual_size) + UInt64(gb * 1_073_741_824)
        var r = rlimit(rlim_cur: limit, rlim_max: limit)
        return setrlimit(RLIMIT_AS, &r) == 0
    }

    /// `hog __exec --cap <GB> [--nice <n>] -- <command…>`: sets the limit on itself, then becomes the command.
    public static func exec(gb: Double, nice: Int32?, command: [String]) -> Int32 {
        guard let program = command.first else { return QueueCode.usage }
        if let nice { setpriority(PRIO_PROCESS, 0, nice) }
        guard apply(gb: gb) else {
            QuietOutput.error("hog: could not set the memory limit")
            return QueueCode.cannotRun
        }
        var argv: [UnsafeMutablePointer<CChar>?] = command.map { strdup($0) } + [nil]
        execvp(program, &argv)
        QuietOutput.error("hog: \(program): \(String(cString: strerror(errno)))")
        return QueueCode.cannotRun
    }
}

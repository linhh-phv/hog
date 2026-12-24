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
    public var waitMinutes = 60.0
    /// Let the kernel refuse memory beyond this, on top of what every process maps anyway (see `MemoryCap`).
    public var capGb: Double?

    public init(command: [String]) { self.command = command }
}

/// A signal received by `hog run`, handled at the next look (at most a quarter of a second later).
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

    public init(store: TicketStore, policy: QueuePolicy, probe: MachineProbe, log: QueueLog, lang: Lang, environment: [String: String],
                selfPath: String? = nil, say: @escaping (String) -> Void) {
        self.store = store; self.policy = policy; self.probe = probe; self.log = log; self.lang = lang
        self.environment = environment; self.selfPath = selfPath; self.say = say
    }

    func t(_ vi: String, _ en: String) -> String { lang == .vi ? vi : en }

    /// The variable that tells a nested `hog run` it is already inside a turn. `HOG_RUN_ALIAS` names a second one, for another
    /// tool that shares the queue.
    var turnVariables: [String] { ["HOG_RUN"] + (environment["HOG_RUN_ALIAS"].map { $0.isEmpty ? [] : [$0] } ?? []) }

    public func run(_ request: RunRequest) -> Int32 {
        let command = request.command.count == 1 && request.command[0].contains(where: \.isWhitespace)
            ? ["/bin/bash", "-c", request.command[0]] : request.command
        guard !command.isEmpty else { return QueueCode.usage }
        let folderOk = store.prepare()
        if !folderOk { say(t("không dùng được thư mục hàng \(store.directory): chạy mà không xếp hàng, vẫn canh RAM", "cannot use the queue folder \(store.directory): running without a queue, still watching memory")) }

        // Inside a turn already: the outer command's share covers its whole tree, and waiting here would wait for itself.
        let outer = turnVariables.compactMap { environment[$0].flatMap(Int32.init) }
        if !outer.isEmpty, folderOk, store.all().contains(where: { outer.contains($0.id) && $0.state == .running }) {
            guard let child = spawn(command, nice: nil, capGb: request.capGb, turn: nil) else { return QueueCode.cannotRun }
            return Self.wait(child)
        }

        let memory = probe.memory()
        let ram = request.ramGb ?? policy.defaultRamGb
        let most = (100 - policy.idle.keepFreePct) / 100 * memory.totalGb
        if ram > most, memory.totalGb > 0 {
            say(t("xin \(gb(ram)) thì không bao giờ tới lượt: máy có \(gb(memory.totalGb)), lúc rảnh cũng phải chừa \(gb(memory.totalGb - most)). Chia nhỏ dữ liệu / bớt luồng.",
                  "\(gb(ram)) would never get a turn: the machine has \(gb(memory.totalGb)) and always keeps \(gb(memory.totalGb - most)). Use smaller batches or fewer workers."))
            return QueueCode.usage
        }

        let name = String((request.name ?? Privacy.scrubArgs(request.command)).split(whereSeparator: \.isWhitespace).joined(separator: " ").prefix(140))
        var me = Ticket(id: getpid(), rank: request.rank, at: TicketStore.nowMs(), ram: ram, alone: request.alone, name: name,
                        place: request.place ?? (FileManager.default.currentDirectoryPath as NSString).lastPathComponent, by: "hog")
        // A signal the caller chose to ignore (`nohup`) stays ignored, for hog and for the command.
        for s in [SIGINT, SIGTERM, SIGHUP] where !Self.isIgnored(s) { signal(s) { receivedSignal = $0 } }
        store.save(me)
        defer { store.drop(me.id) }

        if let refused = waitTurn(&me, patienceMs: request.waitMinutes * 60_000, folderOk: folderOk) { return refused }
        return watch(&me, command: command, capGb: request.capGb)
    }

    func gb(_ v: Double) -> String { QueueText.gb(v, lang) }

    static func isIgnored(_ s: Int32) -> Bool {
        var now = sigaction()
        guard sigaction(s, nil, &now) == 0 else { return false }
        return unsafeBitCast(now.__sigaction_u.__sa_handler, to: Int.self) == unsafeBitCast(SIG_IGN, to: Int.self)
    }

    // MARK: - Waiting

    enum Turn { case go, again(ms: Double), refused(Int32) }

    /// `nil` = go; otherwise the exit code.
    func waitTurn(_ me: inout Ticket, patienceMs: Double, folderOk: Bool) -> Int32? {
        var told = "", toldAt = 0.0
        while true {
            // A command may wait for hours: whatever a look allocates is given back before the next one.
            switch autoreleasepool(invoking: { look(&me, patienceMs: patienceMs, folderOk: folderOk, told: &told, toldAt: &toldAt) }) {
            case .go: return nil
            case .refused(let code): return code
            case .again(let ms): Self.sleep(ms: ms)
            }
        }
    }

    func look(_ me: inout Ticket, patienceMs: Double, folderOk: Bool, told: inout String, toldAt: inout Double) -> Turn {
        if receivedSignal != 0 { return .refused(128 + receivedSignal) }
        if store.cancelAsked(me.id) {
            say(t("đã huỷ khi còn đang chờ.", "cancelled while waiting."))
            return .refused(QueueCode.cancelled)
        }
        // Asked for from the menu or the command line: in front of everything else that waits.
        if store.takeFlag(QueueControl.Ask.first.rawValue, me.id) { me.rank = -1 }
        if QueueControl(store: store).offUntil() != nil {
            (me.state, me.since, me.why) = (.running, TicketStore.nowMs(), nil)
            store.save(me)
            return .go
        }
        let peers = store.all()
        // The CPU takes half a second to measure: only the first in line needs it, and only when something runs.
        let first = Admission.waiting(peers).first?.id == me.id
        let machine = probe.full(cpu: first && !Admission.running(peers).isEmpty)
        let mode = policy.mode(at: Date())
        var ticket = me
        let decide = { () -> (go: Bool, reason: WaitReason?) in
            let reason = Admission.decide(ticket, among: store.all(), machine: machine, policy: policy, mode: mode.mode, limits: mode.limits)
            if reason == nil { ticket.state = .running; ticket.since = TicketStore.nowMs() }
            ticket.why = reason?.text(lang)
            store.save(ticket)
            return (reason == nil, reason)
        }
        let answer = folderOk ? store.exclusively(decide) : decide()
        me = ticket
        if let answer, answer.go { return .go }

        let now = TicketStore.nowMs(), waited = now - me.at
        let why = answer?.reason?.text(lang) ?? t("hàng đang bận", "the queue is busy")
        if waited >= patienceMs {
            say(t("chưa tới lượt sau \(span(waited)) (\(why)) — CHƯA chạy gì. Làm việc khác rồi gọi lại, đừng chạy thẳng ngoài hàng.",
                  "no turn after \(span(waited)) (\(why)) — NOTHING was run. Do something else and call again; do not run it outside the queue."))
            log.append(.init(event: "timeout", ticket: me, waited: (waited / 1000).rounded(), note: why))
            return .refused(QueueCode.notYet)
        }
        let kind = answer?.reason?.kind ?? "busy"
        if kind != told || now - toldAt > 5 * 60_000 {
            say(t("chờ (số \(me.id)): \(why)", "waiting (number \(me.id)): \(why)"))
            (told, toldAt) = (kind, now)
        }
        return .again(ms: (probe.fake?.tickMs ?? 1000) * Double.random(in: 1.5...2.5))
    }

    func span(_ ms: Double) -> String { QueueText.span(ms: ms, lang) }

    // MARK: - Running

    func watch(_ me: inout Ticket, command: [String], capGb: Double?) -> Int32 {
        let start = TicketStore.nowMs(), waited = start - me.at
        let mode = policy.mode(at: Date())
        say(waited > 5000 ? t("tới lượt sau \(span(waited)) — tối đa \(gb(me.ram)) cho cả cây tiến trình (quá là bị dừng)", "its turn after \(span(waited)) — at most \(gb(me.ram)) for it and everything it starts")
            : t("chạy — tối đa \(gb(me.ram)) cho cả cây tiến trình (quá là bị dừng)", "running — at most \(gb(me.ram)) for it and everything it starts"))
        log.append(.init(event: "start", ticket: me, waited: (waited / 1000).rounded()))
        guard let child = spawn(command, nice: mode.mode == .busy ? 15 : 10, capGb: capGb, turn: me.id) else {
            say(t("không chạy được \(command[0])", "cannot run \(command[0])"))
            return QueueCode.cannotRun
        }

        let fake = probe.fake
        var tree = ProcessTree(root: child)
        var judge = JobGuard(me: me.id, askedGb: me.ram, startedMs: start, stuckMinutes: policy.stuckMinutes, brakeMs: fake?.brakeMs ?? 3000,
                             graceMs: fake?.graceMs ?? 10_000, tickMs: fake?.tickMs ?? 250)
        var paused = Set<TreeMember.Key>()
        var peak = 0.0, savedAt = 0.0
        afterSpawn()
        let ended = ExitWaiter(child)

        while true {
            let code: Int32? = autoreleasepool {
                ended.wait(ms: judge.nextDelayMs(at: TicketStore.nowMs()))
                // Always asked, whatever woke us: a command that ended before the kernel could be told to report it sends nothing.
                if let code = Self.reap(child) {
                    return finish(me, code: code, stop: nil, peak: peak, start: start, left: tree.members())
                }
                let members = tree.members()
                if receivedSignal != 0 {
                    stop(&tree, urgent: false, wasPaused: judge.isPaused, child: child)
                    return finish(me, code: 128 + receivedSignal, stop: t("nhận tín hiệu dừng", "it was told to stop"), peak: peak, start: start, left: tree.members())
                }
                let used = members.reduce(0) { $0 + $1.gb }
                peak = max(peak, used)
                let big = members.max { $0.footprintBytes < $1.footprintBytes }
                let now = TicketStore.nowMs()
                // What it started while being paused is paused too.
                if judge.isPaused { hold(members, &paused) }

                var input = JobGuard.Input(ms: now, usedGb: used, cpuS: members.reduce(0) { $0 + Double($1.cpuNs) / 1e9 }, biggest: big?.name ?? "", biggestGb: big?.gb ?? 0,
                                           machine: probe.memory(), limits: policy.mode(at: Date()).limits, cancelAsked: store.cancelAsked(me.id))
                input.resumeAsked = judge.isPaused && store.takeFlag(QueueControl.Ask.resume.rawValue, me.id)
                input.switchedOff = QueueControl(store: store).offUntil() != nil
                switch judge.step(input, tickets: store.all) {
                case .none:
                    // After the decision, never before it: when the disk is choked by swapping, writing may take seconds.
                    if now - savedAt >= 1000 { (me.used, me.peak, savedAt) = (used, peak, now); store.save(me) }
                case .pause:
                    for _ in 0..<4 { if !hold(tree.members(), &paused) { break } }
                    me.frozen = true
                    store.save(me)
                    let left = input.machine.freePct.map { "\(QueueText.whole($0)) %" } ?? "?"
                    say(t("tạm dừng: máy chỉ còn trống \(left) RAM. Đủ chỗ thì tự chạy tiếp, không mất gì.", "paused: only \(left) of the memory is free. It goes on by itself when there is room; nothing is lost."))
                    log.append(.init(event: "pause", ticket: me, peak: Self.short(peak), note: left))
                case .resume:
                    for m in tree.members() { ProcessTree.send(SIGCONT, to: m) }
                    paused.removeAll()
                    me.frozen = nil
                    store.save(me)
                    say(t("chạy tiếp: máy đã đủ RAM.", "going on: there is enough memory again."))
                    log.append(.init(event: "resume", ticket: me))
                case .stop(let reason):
                    stop(&tree, urgent: reason.urgent, wasPaused: judge.isPaused, child: child)
                    return finish(me, code: reason.code, stop: reason.text(lang), peak: max(peak, used), start: start, left: tree.members())
                }
                return nil
            }
            if let code { return code }
        }
    }

    /// Stops members that are not stopped yet; true when there were any.
    @discardableResult
    func hold(_ members: [TreeMember], _ paused: inout Set<TreeMember.Key>) -> Bool {
        var fresh = false
        for m in members where !paused.contains(m.key) {
            if ProcessTree.send(SIGSTOP, to: m) { fresh = true }
            paused.insert(m.key)
        }
        return fresh
    }

    /// Stops exactly this command's processes, by number and start time, never by name. The biggest one is killed at once when
    /// memory is running out; the others get 2.5 s to clean up.
    func stop(_ tree: inout ProcessTree, urgent: Bool, wasPaused: Bool, child: Int32) {
        for (i, m) in tree.members().sorted(by: { $0.footprintBytes > $1.footprintBytes }).enumerated() {
            ProcessTree.send(urgent && i == 0 ? SIGKILL : SIGTERM, to: m)
            if wasPaused { ProcessTree.send(SIGCONT, to: m) }  // a stopped process does not see SIGTERM
        }
        let until = Date().addingTimeInterval(2.5)
        while Date() < until, !tree.members().isEmpty { usleep(50_000) }
        for _ in 0..<3 {
            let left = tree.members()
            if left.isEmpty { break }
            for m in left { ProcessTree.send(SIGKILL, to: m) }
            usleep(50_000)
        }
        _ = Self.reap(child)
    }

    func finish(_ me: Ticket, code: Int32, stop: String?, peak: Double, start: Double, left: [TreeMember]) -> Int32 {
        let took = TicketStore.nowMs() - start
        log.append(.init(event: "end", ticket: me, peak: Self.short(peak), seconds: (took / 1000).rounded(), code: code, note: stop))
        if let stop {
            say(t("ĐÃ DỪNG (mã \(code)) sau \(span(took)): \(stop)", "STOPPED (exit \(code)) after \(span(took)): \(stop)"))
        } else {
            say(t("xong \(span(took)), mã \(code) · đỉnh \(gb(peak)) / xin \(gb(me.ram))", "done in \(span(took)), exit \(code) · peak \(gb(peak)) of \(gb(me.ram))") + hint(peak: peak, ram: me.ram, took: took))
        }
        if !left.isEmpty {
            let names = left.prefix(6).map { "\($0.name) (\($0.pid))" }.joined(separator: ", ")
            say(t("còn \(left.count) tiến trình con chưa tắt: \(names) — tự bật thì tự tắt.", "\(left.count) of its processes still run: \(names)."))
        }
        return code
    }

    /// Asking close to the real peak lets more commands run together. A very short run says little.
    func hint(peak: Double, ram: Double, took: Double) -> String {
        let fit = max(0.5, (peak * 1.3 * 2).rounded(.up) / 2)
        guard took > 5000, fit <= ram - 0.5 else { return "" }
        let n = fit == fit.rounded() ? String(QueueText.whole(fit)) : String(format: "%.1f", fit)
        return t(" — lần sau `--ram \(n)` là đủ", " — next time `--ram \(n)` is enough")
    }

    static func short(_ v: Double) -> Double { v.isFinite ? (v * 100).rounded() / 100 : 0 }

    // MARK: - Processes

    /// Starts the command with this terminal and environment, at a lower priority than what the person is doing.
    func spawn(_ command: [String], nice: Int32?, capGb: Double?, turn: Int32?) -> Int32? {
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
        posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETSIGDEF))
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

    static func wait(_ child: Int32) -> Int32 {
        var status: Int32 = 0
        while waitpid(child, &status, 0) < 0 { if errno != EINTR { return 1 } }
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

extension TreeMember {
    struct Key: Hashable, Sendable { var pid: Int32; var sec: Int64; var usec: Int64 }
    var key: Key { Key(pid: pid, sec: startSec, usec: startUsec) }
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

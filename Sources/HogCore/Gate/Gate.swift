import Darwin
import Foundation

/// One tool call of a Claude Code session, as its `PreToolUse` hook receives it.
public struct GateCall: @unchecked Sendable {
    public var tool: String
    public var command: String
    public var cwd: String
    /// Set for a sub-agent. What it leaves in the background may be gone when it ends, so it has to wait where it is.
    public var agent: String?
    /// Everything the tool was called with: an answer that changes the command has to give all of it back.
    public var input: [String: Any]

    public init(tool: String = "Bash", command: String, cwd: String, agent: String? = nil, input: [String: Any]? = nil) {
        self.tool = tool; self.command = command; self.cwd = cwd; self.agent = agent; self.input = input ?? ["command": command]
    }

    /// `nil` when this is not a call with a command.
    public init?(json: Data) {
        guard let o = try? JSONSerialization.jsonObject(with: json) as? [String: Any], let input = o["tool_input"] as? [String: Any],
              let command = input["command"] as? String else { return nil }
        self.init(tool: o["tool_name"] as? String ?? "Bash", command: command, cwd: o["cwd"] as? String ?? "/",
                  agent: (o["agent_id"] as? String).flatMap { $0.isEmpty ? nil : $0 }, input: input)
    }
}

/// What the gate tells the session.
public enum GateAnswer: Sendable, Equatable {
    /// Nothing: the command runs as it was typed.
    case silent
    /// Refused, with the reason the session reads.
    case deny(String)
    /// Runs, but asks for a turn first.
    case enter(Entry)

    public struct Entry: Sendable, Equatable {
        public var command: String
        /// No room now: it waits in the background and the session goes on with something else.
        public var background = false
        public var timeoutMs: Int?
        /// Read by the session next to the result.
        public var context: String?
    }

    /// The hook's output; `nil` = print nothing.
    public func json(for call: GateCall) -> Data? {
        var out: [String: Any] = ["hookEventName": "PreToolUse"]
        switch self {
        case .silent: return nil
        case .deny(let why):
            out["permissionDecision"] = "deny"
            out["permissionDecisionReason"] = why
        case .enter(let e):
            var input = call.input
            input["command"] = e.command
            if e.background { input["run_in_background"] = true }
            if let ms = e.timeoutMs { input["timeout"] = ms }
            out["updatedInput"] = input
            if let c = e.context { out["additionalContext"] = c }
        }
        return try? JSONSerialization.data(withJSONObject: ["hookSpecificOutput": out], options: [.sortedKeys, .withoutEscapingSlashes])
    }
}

/// The gate every command of every Claude Code session passes (run-queue design, section 11). Light commands pass untouched. A
/// heavy one gets a line in front that asks for a turn, in the shell it was going to run in: `cd`, functions and quoting stay what
/// they were. One that would stop everybody's processes is refused.
public struct Gate: Sendable {
    public var scan: HeavyScan
    public var store: TicketStore
    public var policy: QueuePolicy
    public var probe: MachineProbe
    public var log: QueueLog
    public var lang: Lang
    /// This program, as the session's shell can call it.
    public var hogPath: String
    /// The session goes on after its answer, so it can be told later that a command in the background is done.
    public var sessionGoesOn = true
    /// Where the session that asks was opened (`Courtesy.folders`).
    var folders: @Sendable () -> [String] = { Courtesy.folders(of: getpid(), ProcessInfo.processInfo.environment) }
    var simulatorIsOn: @Sendable () -> Bool = Simulators.isOn

    /// A sub-agent waits in the foreground: as long as the tool allows, and a little less for hog, so the answer comes from hog.
    static let agentTimeoutMs = 600_000
    static let agentWaitMinutes = 9.5
    static let sessionWaitMinutes = 240.0
    /// How long the tool lets a command run that says nothing else.
    static let toolTimeoutMs = 120_000.0
    /// Commands that take longer than this as a rule get no head start for being waited for.
    static let quickS = 60.0
    /// No longer than this: the session waits for the answer.
    static let cpuLookMs = 1500.0

    public init(scan: HeavyScan, store: TicketStore, policy: QueuePolicy, probe: MachineProbe, log: QueueLog, lang: Lang, hogPath: String) {
        self.scan = scan; self.store = store; self.policy = policy; self.probe = probe; self.log = log; self.lang = lang; self.hogPath = hogPath
    }

    /// `claude -p` ends with its answer, and what it left in the background ends with it. With background tasks switched off there
    /// are none to begin with.
    public static func sessionGoesOn(_ environment: [String: String]) -> Bool {
        environment["CLAUDE_CODE_ENTRYPOINT"] != "sdk-cli" && !["1", "true"].contains((environment["CLAUDE_CODE_DISABLE_BACKGROUND_TASKS"] ?? "").lowercased())
    }

    func t(_ vi: String, _ en: String) -> String { lang == .vi ? vi : en }
    func gb(_ v: Double) -> String { QueueText.gb(v, lang) }

    public func answer(_ call: GateCall, now: Date = Date()) -> GateAnswer {
        let found = scan.look(at: call.command, cwd: call.cwd)
        // `kill 123` is fine, unless 123 is what keeps the machine alive, or a session: a list of numbers that some pattern found has that in it too.
        let kills = found.kills + found.stopped.filter(Self.keepsWatch).map { .hogItself("kill \($0)") } + sessions(found.stopped)
        if !kills.isEmpty {
            // The menu tells the person at the machine about it.
            let typed = Privacy.scrubArgs(ShellText.words(call.command)), why = kills.map { $0.text(lang) }.joined(separator: "; ")
            log.append(.init(event: "blocked", ticket: ticket(ram: 0, name: typed, place: Self.place(call.cwd), now: now), note: Privacy.scrubArgs(why.split(separator: " ").map(String.init))))
            return .deny(t("hog: chặn lệnh dừng tiến trình quá rộng.", "hog: refused, this stops too much.") + "\n- " + kills.map { $0.text(lang) }.joined(separator: "\n- ") + "\n" + KillRules.hint(lang))
        }
        // It is the queue that is switched off, not what keeps a session from stopping everybody's programs.
        if QueueControl(store: store).offUntil(now: now) != nil { return .silent }
        if let hold = hold(found, call, now: now) { return hold }
        let hits = found.hits
        // It never gets a ticket, so this is the only place where it can be written down.
        for h in hits where h.stays {
            guard let leave = h.leave, policy.presence(at: now, untouchedS: probe.untouchedS()) != nil, policy.isUnattended(folders()) else { continue }
            log.append(.init(event: QueueLog.Entry.leave, ticket: ticket(ram: 0, name: h.text(lang), place: Self.place(h.folder ?? call.cwd), now: now), note: leave.note, kind: h.family, why: QueueLog.Entry.leave))
        }
        // As it was typed. What was said counts for the whole line, though, and what asks for its turn itself may not have heard of it: `HOG_ASKED="…" cd ios && hog run -- xcodebuild`.
        var asIs = GateAnswer.silent
        if let leave = found.unheard, found.disturbing.contains(where: { $0.isQueued && $0.leave == leave }) { asIs = .enter(.init(command: "export \(leave.variable)=\(ShellText.quote(leave.words))\n" + call.command)) }
        guard !hits.isEmpty else { return asIs }

        var machine = probe.full()
        let mode = policy.mode(at: now)
        let free = machine.freePct.map { $0 / 100 * machine.totalGb }, keep = mode.limits.keepFreePct / 100 * machine.totalGb
        for h in hits where h.stays && !(h.family == "ios-simulator" && simulatorIsOn()) {
            guard let family = scan.tools.families[h.family], let free, free - family.ramGb < keep else { continue }
            let what = family.what?.text(lang) ?? h.what
            return .deny(t("hog: máy không còn đủ RAM để \(what) (cần khoảng \(gb(family.ramGb)), đang trống \(gb(free)), phải chừa \(gb(keep))). Chờ lệnh nặng đang chạy xong (`hog queue`), hoặc tắt thứ chính phiên này đã bật mà không còn dùng, rồi gọi lại.",
                           "hog: not enough memory to \(what) (about \(gb(family.ramGb)) needed, \(gb(free)) free, \(gb(keep)) kept back). Wait for the heavy commands to end (`hog queue`), or stop what this session started and no longer needs, then call again."))
        }
        // "It is light" is believed only while there is plenty, and written down to be checked.
        let heavy = hits.filter { h in !h.stays && !(h.light != nil && (free.map { $0 > keep } ?? false)) }
        guard !heavy.isEmpty else {
            for h in hits { if let why = h.light { log.append(.init(event: "light", ticket: ticket(ram: 0, name: h.text(lang), place: Self.place(h.folder ?? call.cwd), now: now), note: why, kind: h.family)) } }
            return asIs
        }

        let kind = Self.kind(heavy), place = Self.place(heavy[0].folder ?? call.cwd), past = log.usual(kind: kind, place: place)
        let ram = guess(heavy, past.peak)
        let named = title(call, heavy)
        guard call.tool != "Monitor" else {
            return .deny(t("hog: lệnh nặng (\(heavy[0].text(lang))) phải vào hàng của máy, mà lệnh của Monitor thì hog không tự thêm được. Gọi lại với lệnh nặng bọc bằng: \(hogPath) run --ram \(Self.number(ram)) -- <lệnh>",
                           "hog: a heavy command (\(heavy[0].text(lang))) needs a turn, and hog cannot add that to a Monitor command by itself. Call again with the heavy part wrapped in: \(hogPath) run --ram \(Self.number(ram)) -- <command>"))
        }

        let tickets = store.all(), isBehind = mode.mode == .busy && !policy.unattended.isEmpty && policy.isUnattended(folders())
        let inBackground = (call.input["run_in_background"] as? Bool) == true
        var me = ticket(ram: ram, name: named, place: place, rank: isBehind ? 1 + Courtesy.behind : 1, now: now)
        // The session stands there until it has the result, and as a rule that takes seconds. Not when such runs are known to take long, or it builds an app: then it is like any other that somebody waits for.
        if !inBackground, (past.seconds ?? 0) <= Self.quickS, !heavy.contains(where: \.disturbs) { me.quick = true }
        func decide() -> WaitReason? { Admission.decide(me, among: tickets, machine: machine, policy: policy, mode: mode.mode, limits: mode.limits) }
        var wait = decide()
        // Only when nothing else keeps it waiting, and something runs already: then a busy CPU does, and the session should know that now.
        if wait == nil, machine.cpuIdlePct == nil, let ms = Admission.cpuLookMs(for: me, mode.limits, among: tickets, now: now.timeIntervalSince1970 * 1000) {
            var window = CPUWindow()
            machine.cpuIdlePct = probe.cpuIdlePct(&window, overMs: min(ms, Self.cpuLookMs))
            wait = decide()
        }
        // It goes in with what there is (`QueueRunner.takeWhatThereIs`), so nobody has to be told that it waits.
        if ["room", "budget"].contains(wait?.kind), Admission.instead(of: me, among: tickets, machine: machine, limits: mode.limits, afterMinutes: 0, now: now.timeIntervalSince1970 * 1000) != nil { wait = nil }
        // Somebody else may be quicker. In the foreground it does not wait for longer than half of what the tool gives it: the session hears that it got no turn, and not only that time is up.
        let given = (call.input["timeout"] as? NSNumber)?.doubleValue ?? Self.toolTimeoutMs
        var minutes = wait != nil || inBackground ? Self.sessionWaitMinutes : min(max(given / 120_000, 0.5), Self.sessionWaitMinutes)
        var entry = GateAnswer.Entry(command: "")
        if let asked = wait {
            let inPlace = (call.agent != nil || !sessionGoesOn) && !inBackground
            // The session goes on with something else: then nobody stands there any more, and it is like any other in the line.
            if !inPlace { me.quick = nil }
            let reason = inPlace ? asked : decide() ?? asked
            let line = Admission.waiting(tickets).filter { Admission.before($0, me) }.count + 1, why = reason.text(lang), last = heavy.count > 1 ? " +\(heavy.count - 1)" : ""
            if inPlace {
                minutes = Self.agentWaitMinutes
                entry.timeoutMs = max(Self.agentTimeoutMs, (call.input["timeout"] as? NSNumber)?.intValue ?? 0)
                // Read together with the result, when the waiting is over.
                entry.context = t("hog: lúc gọi, máy hết chỗ cho lệnh nặng (\(heavy[0].text(lang))\(last)): \(why). Lệnh đã đứng hàng thứ \(line) và chờ ngay tại đây, tối đa 10 phút. Kết quả nhận được là của chính lệnh; riêng mã 75 là chưa tới lượt, CHƯA chạy gì: làm việc khác rồi gọi lại.",
                                  "hog: there was no room for a heavy command (\(heavy[0].text(lang))\(last)): \(why). It stood number \(line) in line and waited right here, 10 minutes at most. The result is the command's own; only exit code 75 means it got no turn and NOTHING was run: do something else, then call again.")
            } else {
                entry.background = true
                entry.context = t("hog: máy đang hết chỗ cho lệnh nặng (\(heavy[0].text(lang))\(last)): \(why). Lệnh đã vào hàng, đứng thứ \(line), và chạy nền: tới lượt thì tự chạy, xong sẽ có thông báo. Làm việc khác hoặc dừng ở đây, đừng ngồi chờ bằng sleep, đừng gọi lại lệnh này. Xem hàng: hog queue.",
                                  "hog: no room for a heavy command now (\(heavy[0].text(lang))\(last)): \(why). It is number \(line) in line, in the background: it starts by itself and you are told when it is done. Do something else or stop here; do not sleep to wait for it, and do not call it again. See: hog queue.")
            }
        }
        entry.command = entering(call.command, ram: ram, kind: kind, name: named, place: place, minutes: minutes, flags: (me.quick == true ? ["--quick"] : []) + (found.leave?.flag ?? []))
        return .enter(entry)
    }

    /// An app that is built, a simulator that starts, while somebody sits at the machine, and the session works on its own: that is for when nobody is there. So is what its caller leaves for then
    /// (`--when-away`), whoever that is. In the background the command waits for it by itself, and the session hears it now, not hours later. Where it would wait in the foreground, or cannot be put in the
    /// queue, it is refused. `nil` = nothing of that kind.
    private func hold(_ found: HeavyScan.Findings, _ call: GateCall, now: Date) -> GateAnswer? {
        guard policy.awayHours != nil else { return nil }
        let felt = found.felt(simulatorIsOn)
        guard found.later != nil || !felt.isEmpty, let present = policy.presence(at: now, untouchedS: probe.untouchedS()), found.later != nil || policy.isUnattended(folders()) else { return nil }
        let heavy = found.hits.filter { !$0.stays }, isApart = (call.input["run_in_background"] as? Bool) == true
        let name = felt.first.map { scan.tools.families[$0.family]?.what?.text(lang) ?? $0.text(lang) } ?? found.later ?? ""
        let why = t("(\(name)) làm máy ì, nên \(present.text(lang))", "(\(name)) makes the machine hard to use, so it is \(present.text(lang))")
        let anyway = t("Người ngồi máy đã bảo chạy ngay thì thêm dòng đầu: export HOG_ASKED=\"<lời họ nói>\". Script này có đoạn dựng app mà lượt này không chạy tới thì: export HOG_NO_BUILD=\"<vì sao>\". Cả hai đều vào sổ cho họ xem.",
                       "If the person at the machine said to run it now, add a first line: export HOG_ASKED=\"<what they said>\". If this script can build but does not this time: export HOG_NO_BUILD=\"<why>\". Both are written down for them to see.")
            // Called again in the same words it would only hear the same again.
            + (found.mumbled.map { t(" \($0) của lệnh này chưa nói gì: ghi nguyên câu, ít nhất hai từ.", " \($0) says nothing yet in this command: write the whole sentence, two words at least.") } ?? "")
            + (found.contradictsItself ? t(" HOG_NO_BUILD không tính cho lệnh này: chính câu lệnh gọi \(name), không phải một đoạn trong script.", " HOG_NO_BUILD does not count for this command: the line itself calls it (\(name)), not some part of a script.") : "")
        // Everything in the line that would be felt waits by itself, or the line as a whole does. A simulator that starts cannot be put in the queue.
        let waits = !heavy.isEmpty || felt.allSatisfy(\.isQueued)
        guard waits, isApart || call.agent == nil && sessionGoesOn, call.tool != "Monitor" else {
            let wrapped = "\(hogPath) run --when-away -- <\(t("lệnh", "command"))>"
            // What a sub-agent leaves in the background may be gone when it ends, or keeps whoever waits for the sub-agent waiting until the evening.
            let then = call.agent != nil ? t("Bạn là agent phụ: báo phiên chính để phiên đó xếp lệnh này ở nền, bọc trong: \(wrapped).", "You are a sub-agent: tell the main session, so that it leaves this command in its background, wrapped in: \(wrapped).")
                : t("Muốn nó tự chạy lúc đó thì gọi lại ở chế độ nền, bọc cả lệnh trong: \(wrapped).", "To have it start by itself then, call again in the background, with all of it wrapped in: \(wrapped).")
            return .deny(t("hog: CHƯA chạy gì. Lệnh này \(why). Làm việc khác trước. \(then) \(anyway)", "hog: NOTHING was run. This one \(why). Do something else first. \(then) \(anyway)"))
        }
        let context = t("hog: CHƯA chạy, lệnh này \(why). Nó đang chờ ở nền, xong sẽ có thông báo. Làm việc khác, đừng ngồi chờ, đừng gọi lại: gọi lại là chạy hai lần. Đổi ý thì dừng tác vụ nền này trước. \(anyway)",
                        "hog: NOT running yet, this one \(why). It waits in the background and you are told when it is done. Do something else; do not sit and wait, and do not call it again, or it runs twice. If that changes, stop this background task first. \(anyway)")
        // The part that asks for its turn itself waits there. Next to another heavy one it would not: the whole line gets one turn, and nothing in it asks again.
        guard !heavy.isEmpty else { return .enter(.init(command: call.command, background: true, context: context)) }
        let kind = Self.kind(heavy), place = Self.place(heavy[0].folder ?? call.cwd), named = title(call, heavy)
        let line = entering(call.command, ram: guess(heavy, log.usual(kind: kind, place: place).peak), kind: kind, name: named, place: place, minutes: Self.sessionWaitMinutes, flags: ["--when-away"])
        return .enter(.init(command: line, background: true, context: context))
    }

    /// What the session says it is for, or else what it is.
    private func title(_ call: GateCall, _ heavy: [HeavyHit]) -> String {
        let said = Privacy.scrubArgs((call.input["description"] as? String ?? "").split(whereSeparator: \.isWhitespace).map(String.init))
        return said.isEmpty ? heavy[0].text(lang) : said
    }

    /// What the last ones like it took, or else what is usual for its family.
    private func guess(_ heavy: [HeavyHit], _ peak: QueueLog.Peak?) -> Double {
        let usual = heavy.map { scan.tools.ramGb($0.family, or: policy.defaultRamGb) }.max() ?? policy.defaultRamGb
        return peak.map { peak in
            let like = min(max((peak.gb * 1.2 * 10).rounded(.up) / 10, 0.5), max(usual * 2, 8))
            return peak.ofSuchRuns ? like : max(like, usual)
        } ?? usual
    }

    /// The line that asks for a turn, then the command exactly as it was typed. It does not run without a turn (75), when it was
    /// cancelled (130), or when somebody killed the hog that was waiting (137, 143): then all that wait would start at once. If hog
    /// is not there or does not work, the command runs, unwatched. When hog has to stop it, it uses a signal the command has no trap for itself: the shell still cleans up,
    /// says 137 like everything hog stops, and does not go on with the next line (`CommandTree.farewell`).
    func entering(_ command: String, ram: Double, kind: String, name: String, place: String, minutes: Double, flags: [String] = []) -> String {
        let name = String(name.split(whereSeparator: \.isWhitespace).joined(separator: " ").prefix(100))
        let words = [hogPath, "enter", "--for", "$$", "--soft", "--ram", Self.number(ram), "--wait", Self.number(minutes), "--kind", kind, "--where", place] + flags + ["--name", name]
        return words.map { $0 == "$$" ? $0 : ShellText.quote($0) }.joined(separator: " ") + "; case $? in 75|130|137|143) exit;; esac; trap 'exit 137' XCPU\n" + command
    }

    static func number(_ v: Double) -> String { v == v.rounded() ? String(QueueText.whole(v)) : String(format: "%.1f", v) }

    func ticket(ram: Double, name: String, place: String, rank: Int = 1, now: Date) -> Ticket {
        Ticket(id: getpid(), rank: rank, at: (now.timeIntervalSince1970 * 1000).rounded(), ram: ram, name: name, place: place, by: "hog")
    }

    static func keepsWatch(_ pid: Int32) -> Bool {
        guard let path = ProcessReader.pidPath(pid) else { return false }
        switch ShellText.base(path) {
        case "HogBar": return true
        case "hog": return ProcessReader.procArgs2(pid)?.argv.dropFirst().first == "keeper"
        default: return false
        }
    }

    /// Those of these numbers that are Claude sessions, and not started by the one that asks.
    private func sessions(_ pids: [Int32]) -> [KillRules.Reason] {
        guard pids.contains(where: { ProcessReader.pidPath($0).map { Keeper.isClaude($0) } ?? false }) else { return [] }
        let now = RunningPrograms.now()
        return pids.filter { now.isSession($0) && now.isOthers($0) }.map { .holds("kill \($0)", ["claude"]) }
    }

    /// What a line is, for the log: its families and how much of the project it looks at (`jest:files`, `eslint+typescript:all`).
    /// Commands of the same kind in the same place need about the same memory.
    static func kind(_ hits: [HeavyHit]) -> String {
        let extents = hits.compactMap(\.extent), families = Set(hits.map(\.family)).sorted().joined(separator: "+")
        guard extents.count == hits.count, let most = extents.max() else { return families }
        return families + ":" + most.rawValue
    }

    /// What a command given to `hog run` is.
    public struct About: Sendable, Equatable {
        /// `nil` = hog does not know it.
        public var kind: String?
        /// Whoever sits at the machine would feel it, and nothing in the command says why it may run now. What asks for a turn of its own in there counts too: it gets none, the whole command has one.
        public var disturbs = false
        /// See `RunRequest.isNamed`.
        public var isNamed = false
        /// Something in it is for when nobody is there: then all of it is.
        public var isForLater = false
        public var leave: Leave?
    }

    public static func about(_ command: [String], cwd: String = FileManager.default.currentDirectoryPath, scan: HeavyScan? = nil, simulatorIsOn: (() -> Bool)? = nil) -> About {
        let line = command.count == 1 ? command[0] : command.map(ShellText.quote).joined(separator: " ")
        let found = (scan ?? HeavyScan(tools: .load())).look(at: line, cwd: cwd), work = found.hits.filter { !$0.stays }
        let felt = found.felt(simulatorIsOn ?? Simulators.isOn)
        return About(kind: work.isEmpty ? nil : kind(work), disturbs: !felt.isEmpty, isNamed: felt.contains(where: \.isNamed), isForLater: found.later != nil, leave: found.leave)
    }

    /// What to call the place a command runs in: the project folder; for a checkout kept as `worktrees/<project>/<work>/…`, both.
    public static func place(_ cwd: String) -> String {
        // `cd "$SOMEWHERE"`: as far as it is known.
        let parts = cwd.split(separator: "/").prefix { !$0.contains("$") }.map(String.init), cwd = "/" + parts.joined(separator: "/")
        if let w = parts.lastIndex(of: "worktrees"), parts.count > w + 2 { return "\(parts[w + 1])/\(parts[w + 2])" }
        return repository(cwd).map(ShellText.base) ?? parts.last ?? "/"
    }

    /// Where the project of this folder begins.
    static func repository(_ cwd: String) -> String? {
        guard !cwd.contains("$") else { return nil }
        var folder = cwd
        while folder.count > 1 {
            if access(folder + "/.git", F_OK) == 0 { return folder }
            folder = (folder as NSString).deletingLastPathComponent
        }
        return nil
    }
}

extension QueueLog {
    /// What commands like this one took before.
    public struct Peak: Equatable, Sendable {
        public var gb: Double
        /// False = only related runs are known: of fewer files, or written down before hog told them apart. They can show that more is
        /// needed than usual, never that less is enough.
        public var ofSuchRuns: Bool
    }

    /// The highest peak of the last few commands of this kind in this place, or else in the same project (`shop/search` and
    /// `shop/cart` are two checkouts of one); `nil` when there were none worth learning from. Five quick runs of one test file say nothing
    /// about the whole suite, so runs of files, of a part and of everything are kept apart (`Gate.kind`). Nor does one that took more than the machine has (`StopReason.tooBig`): something was wrong with it.
    /// One that was over at once says little, it may have failed. When nothing else is known of such runs in this project and three of them were, that is how they are: a guess of five gigabytes had stood for days, for
    /// scripts that took a tenth of one and were gone before anybody could learn from it.
    /// `seconds`: how long they take as a rule, those that were over at once too: the one in the middle of the last few in this place, or else in the same project. One that failed has not shown how long it takes, unless it took long
    /// even so: tests that never pass are waited for just as long every time.
    public func usual(kind: String, place: String, last: Int = 5, below totalGb: Double = MachineProbe.totalGb) -> (peak: Peak?, seconds: Double?) {
        guard let data = FileManager.default.contents(atPath: file), data.count <= Self.maxBytes * 2 else { return (nil, nil) }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let project = place.split(separator: "/").first, (family, extent) = Self.parts(kind)
        var peaks: [Double] = [], near: [Double] = [], related: [Double] = [], took: [Double] = [], tookNear: [Double] = [], brief = 0
        // Until both are known: five that failed tell what they took, and nothing about how long such runs take.
        for line in data.split(separator: 0x0A).reversed() where peaks.count < last || took.count < last {
            // Cheap first: most lines are about something else.
            guard line.range(of: Data(#""event":"end""#.utf8)) != nil, let e = try? decoder.decode(Entry.self, from: line),
                  let other = e.kind.map(Self.parts), other.family == family, e.code != QueueCode.cancelled else { continue }
            let isSuch = extent != nil && other.extent == extent, isHere = isSuch && e.place == place, isNear = isSuch && project != nil && e.place.split(separator: "/").first == project
            if let s = e.seconds, (e.code ?? 0) == 0 || s > Gate.quickS { if isHere { if took.count < last { took.append(s) } } else if isNear, tookNear.count < last { tookNear.append(s) } }
            guard let p = e.peak, p > 0, totalGb <= 0 || p <= totalGb else { continue }
            guard (e.seconds ?? 0) >= 5 || p >= 0.5 else { brief += (isHere || isNear) && (e.code ?? 0) == 0 ? 1 : 0; continue }
            if isHere { if peaks.count < last { peaks.append(p) } } else if isNear { if near.count < last { near.append(p) } } else if e.place == place, related.count < last, Self.isNarrower(other.extent, than: extent) { related.append(p) }
        }
        let known = peaks.max() ?? near.max() ?? (brief >= 3 ? Self.briefGb : nil)
        let long = took.isEmpty ? tookNear : took
        return (known.map { Peak(gb: $0, ofSuchRuns: true) } ?? related.max().map { Peak(gb: $0, ofSuchRuns: false) }, long.isEmpty ? nil : long.sorted()[long.count / 2])
    }

    /// What is set aside for those then, with the margin of `Gate.guess`: a gigabyte, the least that hog lets anything in with that it only guesses at.
    private static let briefGb = 0.8

    private static func isNarrower(_ a: HeavyHit.Extent?, than b: HeavyHit.Extent?) -> Bool {
        guard let a, let b else { return true }
        return a < b
    }

    /// `jest:files` → `jest`, `files`; without an end hog knows: no extent.
    private static func parts(_ kind: String) -> (family: String, extent: HeavyHit.Extent?) {
        guard let at = kind.lastIndex(of: ":"), let extent = HeavyHit.Extent(rawValue: String(kind[kind.index(after: at)...])) else { return (kind, nil) }
        return (String(kind[..<at]), extent)
    }
}

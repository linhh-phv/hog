import Darwin
import Foundation
import HogCore

/// `hog run`, `hog enter`, `hog gate` and `hog queue`. Parsed apart from the other commands: everything after hog's own flags belongs to the command
/// that is run and must reach it untouched.
enum QueueCommands {
    static func handles(_ argv: [String]) -> Bool { ["run", "enter", "gate", "queue", "__exec", "guard"].contains(argv.first ?? "") }

    static func main(_ argv: [String], environment given: [String: String] = ProcessInfo.processInfo.environment) -> Int32 {
        var environment = given
        // Made-up numbers belong to a queue of their own: in the real one they would pause real commands for a shortage that is not there.
        if environment["HOG_QUEUE_DIR"]?.isEmpty != false { environment["HOG_QUEUE_TEST"] = nil }
        // `hog run … 2>&1 | head -1`: the reader leaves, hog stays. Dying here would leave a command unwatched — or paused for ever.
        // Not for `__exec`, which becomes the command itself.
        // Not for `enter` either: it only waits for an answer, and the shell it belongs to must be able to end it.
        if argv.first != "__exec" { signal(SIGPIPE, SIG_IGN) }
        var lang = Args.defaultLang(environment)
        if argv.count > 1, ["-h", "--help"].contains(argv[1]), let args = try? Args(["help"], environment: environment) {
            print(CLI(args).help())
            return 0
        }
        do {
            switch argv.first {
            case "run":
                var request = try parseRun(Array(argv.dropFirst()), lang: &lang)
                // What it is and where: the gate learns from it how much the next one like it will need.
                let about = Gate.about(request.command)
                if request.kind == nil { request.kind = about.kind }
                (request.disturbs, request.isNamed, request.whenAway) = (about.disturbs, about.isNamed, request.whenAway || about.isForLater)
                // Said in the command itself, about all of it that would be felt. Or about a part of it, and the rest builds nothing, as was said too: then the person still has to hear of it.
                let isLetGo = !about.isNamed && about.leave?.isAsked == true && (request.leave ?? .from(environment)) != nil
                if !about.disturbs || isLetGo { request.leave = .first([request.leave, about.leave].compactMap { $0 }) }
                request.disturbs = request.disturbs || saysNothingIsBuilt(request)
                if request.place == nil { request.place = Gate.place(FileManager.default.currentDirectoryPath) }
                return runner(environment, lang).run(request)
            case "enter": return try enter(Array(argv.dropFirst()), environment, &lang)
            case "guard": return try guardShell(Array(argv.dropFirst()), environment, &lang)
            case "gate": return gate(environment, lang)
            case "queue":
                return try queue(Array(argv.dropFirst()), environment, &lang)
            default:
                return try exec(Array(argv.dropFirst()))
            }
        } catch {
            note("hog: \(error)")
            return Exit.usage.rawValue
        }
    }

    static func note(_ s: String) { QuietOutput.error(s) }

    static func runner(_ env: [String: String], _ lang: Lang) -> QueueRunner {
        let (policy, warning) = QueuePolicy.load(environment: env)
        let clock = DateFormatter()
        clock.locale = Locale(identifier: "en_US_POSIX")
        clock.dateFormat = "HH:mm:ss"
        let say: (String) -> Void = { note("[hog \(clock.string(from: Date()))] \($0)") }
        if let warning { say(warning) }
        return QueueRunner(store: .standard(env), policy: policy, probe: MachineProbe(env), log: .standard(env), lang: lang, environment: env,
                           selfPath: ownPath(), say: say)
    }

    /// The real path of this program, not `argv[0]`.
    static func ownPath() -> String? {
        var buf = [CChar](repeating: 0, count: Int(MAXPATHLEN) * 4)
        let n = proc_pidpath(getpid(), &buf, UInt32(buf.count))
        return n > 0 ? String(decoding: buf.prefix(Int(n)).map { UInt8(bitPattern: $0) }, as: UTF8.self) : nil
    }

    /// hog's flags come first; `--` or the first word that is not a flag starts the command.
    static func parseRun(_ argv: [String], lang: inout Lang) throws -> RunRequest {
        let r = try parse(argv, lang: &lang).request
        if r.command.isEmpty { throw UsageError(description: "hog run [--ram GB] [--name text] [--project text] [--urgent | --yield] [--alone] [--calm] [--when-away] [--asked text | --no-build text] [--wait minutes] [--cap GB] -- command…") }
        return r
    }

    /// `shell` is what `--for` says: a PID, or `pid.sec.usec` for the watcher.
    static func parse(_ argv: [String], lang: inout Lang) throws -> (request: RunRequest, shell: String?) {
        var r = RunRequest(command: []), shell: String?
        var rest = argv[...]
        func value(_ flag: String, _ inline: String?) throws -> String {
            if let inline { return inline }
            guard let v = rest.popFirst() else { throw UsageError(description: "\(flag) needs a value") }
            return v
        }
        func number(_ flag: String, _ inline: String?, _ range: ClosedRange<Double>) throws -> Double {
            var s = try value(flag, inline).replacingOccurrences(of: ",", with: ".").lowercased()
            for unit in ["gb", "g"] where s.hasSuffix(unit) { s = String(s.dropLast(unit.count)); break }
            guard let v = Double(s.trimmingCharacters(in: .whitespaces)), range.contains(v) else {
                throw UsageError(description: "\(flag) takes a number from \(range.lowerBound) to \(range.upperBound)")
            }
            return v
        }
        while let word = rest.first, word.hasPrefix("--") {
            rest.removeFirst()
            if word == "--" { break }
            let parts = word.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
            let flag = parts[0], inline = parts.count > 1 ? parts[1] : nil
            switch flag {
            case "--ram": r.ramGb = try number(flag, inline, 0.1...1024)
            case "--cap": r.capGb = try number(flag, inline, 0.1...1024)
            case "--wait": r.waitMinutes = try number(flag, inline, 0...1440)
            case "--name": r.name = try value(flag, inline)
            case "--where": r.place = try value(flag, inline)
            case "--for": shell = try value(flag, inline)
            case "--kind": r.kind = try value(flag, inline)
            case "--project": r.project = try value(flag, inline)
            case "--soft": r.soft = true
            case "--quick": r.quick = true
            case "--urgent": r.rank = 0
            case "--yield": r.rank = 2
            case "--alone": r.alone = true
            case "--calm": r.calm = true
            case "--when-away": r.whenAway = true
            case "--asked", "--no-build":
                let said = try value(flag, inline)
                guard Leave.says(said) else { throw UsageError(description: flag == "--asked" ? "--asked takes what the person at the machine said, in their words" : "--no-build takes why nothing is built this time, in a few words") }
                r.leave = .first([r.leave, flag == "--asked" ? .asked(said) : .noBuild(said)].compactMap { $0 })
            case "--lang":
                guard let l = Lang(rawValue: try value(flag, inline)) else { throw UsageError(description: "--lang takes vi or en") }
                lang = l
            default: throw UsageError(description: "unknown flag \(word): flags of the command itself go after `--`")
            }
        }
        // Whoever could say it of any command would.
        guard !r.quick || shell != nil else { throw UsageError(description: "--quick is what `hog gate` says of a command that a session stands and waits for") }
        r.command = Array(rest)
        return (r, shell)
    }

    /// That is said about something that could be: else there was nothing to say. So it goes into the log, like what they asked for.
    private static func saysNothingIsBuilt(_ request: RunRequest) -> Bool { request.leave.map { !$0.isAsked } ?? false }

    // MARK: hog enter

    /// `hog enter --for $$ …`, called by a shell: waits until that shell has its turn, leaves a watcher behind and returns 0. The
    /// watcher does the waiting too: the ticket then has one owner from beginning to end.
    static func enter(_ argv: [String], _ env: [String: String], _ lang: inout Lang) throws -> Int32 {
        let (request, target) = try parse(argv, lang: &lang)
        guard request.command.isEmpty, let pid = target.flatMap(Int32.init), let shell = ProcessMark(living: pid) else {
            throw UsageError(description: "hog enter --for $$ [--ram GB] [--soft] [--name text] [--urgent | --yield] [--alone] [--calm] [--when-away] [--asked text | --no-build text] [--wait minutes]")
        }
        // Only a shell that called hog: a wrong number (`$PPID` for `$$`) must not make hog watch, and perhaps stop, something else.
        guard Ancestry.contains(pid, above: getppid()), Ancestry.isShellWithWork(pid) else { throw UsageError(description: "--for \(pid): not a shell that runs a script and called this") }
        guard let own = ownPath() else { return Exit.error.rawValue }
        let cwd = FileManager.default.currentDirectoryPath
        var args = [own, "guard", "--for", "\(shell.pid).\(shell.sec).\(shell.usec)", "--lang", lang.rawValue, "--wait", "\(request.waitMinutes)",
                    "--where", request.place ?? Gate.place(cwd), "--name", request.name ?? "shell \(pid)"]
        if let ram = request.ramGb { args += ["--ram", "\(ram)"] }
        if let kind = request.kind { args += ["--kind", kind] }
        if let project = request.project { args += ["--project", project] }
        if request.soft { args.append("--soft") }
        if request.quick { args.append("--quick") }
        if request.alone { args.append("--alone") }
        if request.calm { args.append("--calm") }
        if request.whenAway { args.append("--when-away") }
        if let leave = request.leave { args += leave.flag }
        if request.rank != 1 { args.append(request.rank == 0 ? "--urgent" : "--yield") }
        for attempt in 1...3 {
            if let code = Watcher.start(args, environment: env) { return code }
            // Ended without a word: killed, or hog's own fault. Never everybody again at the same moment.
            usleep(UInt32.random(in: 100_000...1_000_000) * UInt32(attempt))
        }
        // hog cannot watch it. With plenty of memory the command runs all the same; without, this is how a machine goes down.
        let policy = QueuePolicy.load(environment: env).policy, machine = MachineProbe(env).memory(), vi = lang == .vi
        let need = policy.mode(at: Date()).limits.keepFreePct + (request.ramGb ?? policy.defaultRamGb) / max(machine.totalGb, 1) * 100
        guard let free = machine.freePct, free >= need else {
            note(vi ? "hog: không mở được người canh mà máy đang chật — CHƯA chạy gì. Gọi lại sau." : "hog: could not start its watcher and memory is short — NOTHING was run. Try again later.")
            return QueueCode.notYet
        }
        note(vi ? "hog: không mở được người canh, lệnh vẫn chạy vì máy còn dư." : "hog: could not start its watcher; there is plenty of memory, so the command runs unwatched.")
        return Exit.error.rawValue
    }

    /// The process `hog enter` leaves behind.
    static func guardShell(_ argv: [String], _ env: [String: String], _ lang: inout Lang) throws -> Int32 {
        var (request, target) = try parse(argv, lang: &lang)
        request.disturbs = saysNothingIsBuilt(request)
        let parts = (target ?? "").split(separator: ".").compactMap { Int64($0) }
        guard parts.count == 3, let pid = Int32(exactly: parts[0]) else { throw UsageError(description: "guard is started by hog enter") }
        let parent = getppid()
        // Called by hand it would watch whatever the number says.
        guard Ancestry.contains(pid, above: parent) else { throw UsageError(description: "guard is started by hog enter") }
        return runner(env, lang).enter(request, shell: ProcessMark(pid: pid, sec: parts[1], usec: parts[2]), wanted: { getppid() == parent && parent > 1 }, answer: Watcher.answer)
    }

    // MARK: hog gate

    /// A `PreToolUse` hook of Claude Code. Prints an answer or nothing. Anything wrong with hog itself is exit code 1 and no output:
    /// the command then runs as if hog were not there, or whatever stands behind hog is asked.
    static func gate(_ env: [String: String], _ lang: Lang) -> Int32 {
        // Every command of every session waits for this: never longer than a few seconds.
        signal(SIGALRM) { _ in _exit(1) }
        alarm(5)
        guard let data = try? FileHandle.standardInput.readToEnd(), (try? JSONSerialization.jsonObject(with: data)) is [String: Any] else { return 1 }
        guard let call = GateCall(json: data) else { return 0 }
        let tools = HeavyTools.load()
        guard !tools.families.isEmpty, let own = ownPath() else { return 1 }
        var gate = Gate(scan: HeavyScan(tools: tools), store: .standard(env), policy: QueuePolicy.load(environment: env).policy, probe: MachineProbe(env), log: .standard(env), lang: lang,
                        hogPath: env["HOG_GATE_PATH"] ?? own)
        gate.sessionGoesOn = Gate.sessionGoesOn(env)
        let answer = gate.answer(call)
        guard answer != .silent else { return 0 }
        guard let out = answer.json(for: call), (try? FileHandle.standardOutput.write(contentsOf: out + Data("\n".utf8))) != nil else { return 1 }
        return 0
    }

    static func exec(_ argv: [String]) throws -> Int32 {
        var rest = argv[...], cap: Double?, nice: Int32?
        while let word = rest.popFirst(), word != "--" {
            switch word {
            case "--cap": cap = rest.popFirst().flatMap(Double.init)
            case "--nice": nice = rest.popFirst().flatMap(Int32.init)
            default: throw UsageError(description: "unknown flag \(word)")
            }
        }
        guard let cap else { throw UsageError(description: "--cap is missing") }
        return MemoryCap.exec(gb: cap, nice: nice, command: Array(rest))
    }

    // MARK: hog queue

    struct Report: Codable {
        var totalGb: Double
        var freePct: Double?
        var pressure: Int?
        var mode: QueuePolicy.Mode
        var limits: QueueLimits
        var roomGb: Double?
        /// Coordination is switched off until then (seconds since 1970).
        var offUntil: Double?
        var running: [Ticket]
        var waiting: [Ticket]
    }

    static func queue(_ argv: [String], _ env: [String: String], _ lang: inout Lang) throws -> Int32 {
        var rest = argv[...], json = false, ask: (QueueControl.Ask, Int32)?, minutes = 60.0, power: Bool?
        while let word = rest.popFirst() {
            switch word {
            case "--json": json = true
            case "--lang":
                guard let l = rest.popFirst().flatMap(Lang.init(rawValue:)) else { throw UsageError(description: "--lang takes vi or en") }
                lang = l
            case "cancel", "first", "resume":
                guard var what = QueueControl.Ask(rawValue: word), let id = rest.popFirst().flatMap(Int32.init) else { throw UsageError(description: "hog queue \(word) <number>") }
                // To let one in on nothing but the memory that is there is for whoever sits at the machine to say.
                if what == .first, QueuePolicy.load(environment: env).policy.isUnattended(Courtesy.folders(of: getpid(), env)) { what = .ahead }
                ask = (what, id)
            case "off": power = false
            case "on": power = true
            case "--minutes":
                guard let m = rest.popFirst().flatMap(Double.init), (1...1440).contains(m) else { throw UsageError(description: "--minutes takes a number from 1 to 1440") }
                minutes = m
            default: throw UsageError(description: "hog queue [--json] | hog queue cancel|first|resume <number> | hog queue off [--minutes 60] | hog queue on")
            }
        }
        let store = TicketStore.standard(env), vi = lang == .vi
        let tickets = store.all()
        let control = QueueControl(store: store)
        if let power {
            guard power || control.turnOff(minutes: minutes) else { note(vi ? "Không tắt được hàng chờ." : "Could not switch the queue off."); return Exit.error.rawValue }
            if power { control.turnOn() }
            print(power ? (vi ? "Hàng chờ đang điều phối." : "The queue is coordinating.")
                : (vi ? "Đã tạm ngưng điều phối \(QueueText.whole(minutes)) phút: mọi lệnh chạy thẳng, không ai canh." : "Coordination is off for \(QueueText.whole(minutes)) minutes: commands run at once, unwatched."))
            return 0
        }
        if let (what, id) = ask {
            guard let t = tickets.first(where: { $0.id == id }) else {
                note(vi ? "Không có việc nào số \(id). Xem: hog queue" : "Nothing in the queue has number \(id). See: hog queue")
                return Exit.error.rawValue
            }
            let fits = switch what { case .cancel: true; case .first, .ahead: t.state == .waiting; case .resume: t.isPaused }
            guard fits else {
                note(what != .resume ? (vi ? "Việc \(id) đang chạy rồi." : "\(id) is running already.") : (vi ? "Việc \(id) không bị tạm dừng." : "\(id) is not paused."))
                return Exit.error.rawValue
            }
            guard control.ask(what, id) else { note(vi ? "Không ghi được yêu cầu." : "Could not write the request."); return Exit.error.rawValue }
            let who = "\(id) (\(t.place): \(t.name))"
            if what == .ahead, t.rank < Courtesy.behind, t.lineOnly != true, QueuePolicy.load(environment: env).policy.mode(at: Date()).limits.othersFirst {
                print(vi ? "\(who) không phải lệnh của phiên tự chạy: giờ có người ngồi máy nó đã đứng trước các lệnh đó rồi." : "\(who) is not a command of a session that works on its own: while somebody is at the machine it goes before all of those anyway.")
                return 0
            }
            if what == .ahead, t.untilAway == true {
                print(vi ? "\(who) để lúc không ai ngồi máy nên vẫn chờ. Người ngồi máy đã bảo chạy ngay thì huỷ nó rồi gọi lại với dòng đầu: export HOG_ASKED=\"<lời họ nói>\"" : "\(who) is for when nobody is at the machine, and still waits for that. If the person there said to run it now, cancel it and call again with a first line: export HOG_ASKED=\"<what they said>\"")
                return 0
            }
            let done = switch what {
            case .cancel: vi ? "Đã xin dừng \(who): vài giây nữa nó mới thoát xong." : "Asked \(who) to stop; it takes a few seconds to end."
            case .first: vi ? "\(who) đứng đầu hàng, chạy ngay khi có đủ RAM trống." : "\(who) is next, as soon as enough memory is free."
            case .ahead: vi ? "\(who) đứng đầu hàng. Vào lúc nào vẫn theo luật chung: chỉ người ngồi máy mới cho vào chỉ bằng RAM trống được (nút trong menu)." : "\(who) is next in line, by the usual rules: only whoever sits at the machine can let it in on nothing but free memory (the button in the menu)."
            case .resume: vi ? "\(who) chạy tiếp." : "\(who) goes on."
            }
            print(done)
            return 0
        }
        let machine = MachineProbe(env).full()
        let policy = QueuePolicy.load(environment: env).policy, mode = policy.mode(at: Date())
        let running = Admission.running(tickets), waiting = Admission.waiting(tickets), later = Admission.untilAway(tickets)
        // For whoever asks: a session that works on its own stands behind the others here too.
        let room = Admission.spareGb(tickets, for: Ticket(id: 0, rank: Courtesy.rank(1, policy, at: Date(), env), at: 0, ram: 0, name: ""), machine: machine, limits: mode.limits)
        if json {
            let report = Report(totalGb: machine.totalGb, freePct: machine.freePct, pressure: machine.pressure, mode: mode.mode, limits: mode.limits, roomGb: room, offUntil: control.offUntil()?.timeIntervalSince1970, running: running, waiting: waiting + later)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
            print(String(decoding: try encoder.encode(report), as: UTF8.self))
            return 0
        }
        func gb(_ v: Double) -> String { QueueText.gb(v, lang) }
        let now = TicketStore.nowMs()
        let free = machine.freePct.map { "\(gb($0 / 100 * machine.totalGb)) (\(QueueText.whole($0)) %)" } ?? "?"
        // Memory alone does not say why nobody gets in: with the CPU gone they wait as well, next to half a machine of free memory.
        let needed = mode.limits.cpuIdlePct ?? policy.cpuIdlePct
        let cpu = MachineProbe(env).cpuIdlePct(overMs: 700).map { idle in
            let isShort = !running.isEmpty && idle < needed
            return vi ? " · CPU rảnh \(QueueText.whole(idle)) %" + (isShort ? ", từ \(QueueText.whole(needed)) % mới cho thêm lệnh" : "")
                : " · \(QueueText.whole(idle)) % of the CPU idle" + (isShort ? ", \(QueueText.whole(needed)) % needed for one more" : "")
        } ?? ""
        print((vi ? "Máy: trống \(free) / \(gb(machine.totalGb)) RAM · thêm được ngay \(room.map(gb) ?? "?")" : "Machine: \(free) of \(gb(machine.totalGb)) free · room for \(room.map(gb) ?? "?") now") + cpu)
        if let p = machine.ports, p.isShort { print((vi ? "CHÚ Ý: " : "MIND: ") + WaitReason.ports(taken: p.taken, of: p.of, by: p.by).text(lang) + ".") }
        if let off = control.offUntil() {
            let left = QueueText.span(ms: off.timeIntervalSinceNow * 1000, lang)
            print(vi ? "ĐANG TẠM NGƯNG ĐIỀU PHỐI, còn \(left) (bật lại: hog queue on)" : "COORDINATION IS OFF for another \(left) (hog queue on)")
        }
        print(vi ? "Đang chạy: \(running.count)" : "Running: \(running.count)")
        for t in running {
            let state = t.leaving != nil ? (vi ? "  [đang dừng hẳn]" : "  [being stopped]") : t.isFrozen ? (vi ? "  [tạm dừng]" : "  [paused]") : t.firm == true ? (vi ? "  [đang ghi ra ngoài máy, nhường sau cùng]" : "  [changing something elsewhere, gives way last]")
                : t.over == true ? (vi ? "  [dùng nhiều hơn dự tính, nhường trước]" : "  [uses more than planned, gives way first]")
                : t.quiet == true ? (vi ? "  [đứng yên, không giữ chỗ]" : "  [doing nothing, nothing is kept for it]")
                : t.needsCalm ? (vi ? "  [cần máy êm: lệnh khác chỉ vào khi CPU còn rảnh nhiều]" : "  [needs a calm machine: others get in only while much of the CPU is idle]") : ""
            print("  \(t.id)  \(t.place)  \(QueueText.span(ms: now - (t.since ?? t.at), lang))  \(gb((t.used ?? 0) + (t.elsewhere ?? 0))) / \(gb(t.ram))\(state)  \(t.name)")
        }
        print(vi ? "Đang chờ: \(waiting.count)" : "Waiting: \(waiting.count)")
        for (i, t) in waiting.enumerated() {
            let first = Admission.passes(t, in: waiting) ? (vi ? "  [có phiên đang đứng chờ: đi trước]" : "  [a session stands and waits for it: goes first]") : ""
            print("  \(i + 1). \(t.id)  \(t.place)  \(QueueText.span(ms: now - t.at, lang))  \(gb(t.ram))\(first)  \(t.name)" + (t.why.map { "\n     \($0)" } ?? ""))
        }
        if !later.isEmpty { print(vi ? "Để lúc không ai ngồi máy: \(later.count)" : "For when nobody is at the machine: \(later.count)") }
        for t in later { print("  \(t.id)  \(t.place)  \(gb(t.ram))  \(t.name)" + (t.why.map { "\n     \($0)" } ?? "")) }
        return 0
    }
}

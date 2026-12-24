import Darwin
import Foundation
import HogCore

/// `hog run` and `hog queue`. Parsed apart from the other commands: everything after hog's own flags belongs to the command
/// that is run and must reach it untouched.
enum QueueCommands {
    static func handles(_ argv: [String]) -> Bool { ["run", "queue", "__exec"].contains(argv.first ?? "") }

    static func main(_ argv: [String], environment: [String: String] = ProcessInfo.processInfo.environment) -> Int32 {
        // `hog run … 2>&1 | head -1`: the reader leaves, hog stays. Dying here would leave a command unwatched — or paused for ever.
        // Not for `__exec`, which becomes the command itself.
        if argv.first != "__exec" { signal(SIGPIPE, SIG_IGN) }
        var lang = Args.defaultLang(environment)
        if argv.count > 1, ["-h", "--help"].contains(argv[1]), let args = try? Args(["help"], environment: environment) {
            print(CLI(args).help())
            return 0
        }
        do {
            switch argv.first {
            case "run":
                let request = try parseRun(Array(argv.dropFirst()), lang: &lang)
                return runner(environment, lang).run(request)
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
        var r = RunRequest(command: [])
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
            case "--urgent": r.rank = 0
            case "--yield": r.rank = 2
            case "--alone": r.alone = true
            case "--lang":
                guard let l = Lang(rawValue: try value(flag, inline)) else { throw UsageError(description: "--lang takes vi or en") }
                lang = l
            default: throw UsageError(description: "unknown flag \(word): flags of the command itself go after `--`")
            }
        }
        r.command = Array(rest)
        if r.command.isEmpty { throw UsageError(description: "hog run [--ram GB] [--name text] [--urgent | --yield] [--alone] [--wait minutes] [--cap GB] -- command…") }
        return r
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
                guard let what = QueueControl.Ask(rawValue: word), let id = rest.popFirst().flatMap(Int32.init) else { throw UsageError(description: "hog queue \(word) <number>") }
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
            let fits = switch what { case .cancel: true; case .first: t.state == .waiting; case .resume: t.isFrozen }
            guard fits else {
                note(what == .first ? (vi ? "Việc \(id) đang chạy rồi." : "\(id) is running already.") : (vi ? "Việc \(id) không bị tạm dừng." : "\(id) is not paused."))
                return Exit.error.rawValue
            }
            guard control.ask(what, id) else { note(vi ? "Không ghi được yêu cầu." : "Could not write the request."); return Exit.error.rawValue }
            let who = "\(id) (\(t.place): \(t.name))"
            let done = switch what {
            case .cancel: vi ? "Đã xin dừng \(who) — nó tự dọn trong vài giây." : "Asked \(who) to stop; it cleans up by itself in a few seconds."
            case .first: vi ? "\(who) đứng đầu hàng, vào ngay khi máy đủ chỗ." : "\(who) is next, as soon as there is room."
            case .resume: vi ? "\(who) chạy tiếp." : "\(who) goes on."
            }
            print(done)
            return 0
        }
        let machine = MachineProbe(env).full(cpu: false)
        let mode = QueuePolicy.load(environment: env).policy.mode(at: Date())
        let running = Admission.running(tickets), waiting = Admission.waiting(tickets)
        let room = machine.freePct.map { free in
            let byMemory = Admission.roomGb(tickets, totalGb: machine.totalGb, freePct: free, limits: mode.limits)
            let byBudget = running.isEmpty ? .infinity : mode.limits.budgetPct / 100 * machine.totalGb - running.reduce(0) { $0 + $1.ram }
            return max(0, min(byMemory, byBudget))
        }
        if json {
            let report = Report(totalGb: machine.totalGb, freePct: machine.freePct, pressure: machine.pressure, mode: mode.mode, limits: mode.limits, roomGb: room, offUntil: control.offUntil()?.timeIntervalSince1970, running: running, waiting: waiting)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
            print(String(decoding: try encoder.encode(report), as: UTF8.self))
            return 0
        }
        func gb(_ v: Double) -> String { QueueText.gb(v, lang) }
        let now = TicketStore.nowMs()
        let free = machine.freePct.map { "\(gb($0 / 100 * machine.totalGb)) (\(QueueText.whole($0)) %)" } ?? "?"
        print(vi ? "Máy: trống \(free) / \(gb(machine.totalGb)) RAM · thêm được ngay \(room.map(gb) ?? "?")" : "Machine: \(free) of \(gb(machine.totalGb)) free · room for \(room.map(gb) ?? "?") now")
        if let off = control.offUntil() {
            let left = QueueText.span(ms: off.timeIntervalSinceNow * 1000, lang)
            print(vi ? "ĐANG TẠM NGƯNG ĐIỀU PHỐI, còn \(left) (bật lại: hog queue on)" : "COORDINATION IS OFF for another \(left) (hog queue on)")
        }
        print(vi ? "Đang chạy: \(running.count)" : "Running: \(running.count)")
        for t in running {
            let state = t.isFrozen ? (vi ? "  [tạm dừng]" : "  [paused]") : ""
            print("  \(t.id)  \(t.place)  \(QueueText.span(ms: now - (t.since ?? t.at), lang))  \(gb(t.used ?? 0)) / \(gb(t.ram))\(state)  \(t.name)")
        }
        print(vi ? "Đang chờ: \(waiting.count)" : "Waiting: \(waiting.count)")
        for (i, t) in waiting.enumerated() {
            print("  \(i + 1). \(t.id)  \(t.place)  \(QueueText.span(ms: now - t.at, lang))  \(gb(t.ram))  \(t.name)" + (t.why.map { "\n     \($0)" } ?? ""))
        }
        return 0
    }
}

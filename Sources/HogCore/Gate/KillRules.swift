import Foundation

/// Commands that stop far more than the caller means to. `pkill -f '<pattern>' -u $(id -u)` once closed an editor and every session
/// in it: on macOS everything after the pattern is another **pattern**, so `-u` matched each program started with
/// `--user-data-dir`.
public enum KillRules {
    public enum Reason: Sendable, Equatable {
        case broad(String, String)
        case lateFlag(String, String, String)
        case everything(String)
        case shutdown(String)
        case quitsApp(String)
        case hogItself(String)

        public func text(_ lang: Lang) -> String {
            let vi = lang == .vi
            switch self {
            case .broad(let prog, let pattern):
                return vi ? "`\(prog) \(pattern)`: mẫu quá rộng, tắt cả tiến trình của phiên khác và của người dùng" : "`\(prog) \(pattern)`: matches processes of other sessions and of the person at the machine"
            case .lateFlag(let prog, let pattern, let flag):
                return vi ? "`\(prog) … \(pattern) \(flag)`: trên macOS cờ đứng sau mẫu là thêm một mẫu tìm (\"\(flag)\" khớp cả \"--user-data-dir\" ⇒ tắt trình soạn thảo, trình duyệt)"
                    : "`\(prog) … \(pattern) \(flag)`: on macOS a flag after the pattern is one more pattern (\"\(flag)\" matches \"--user-data-dir\": editors and browsers)"
            case .everything(let c): return vi ? "`\(c)`: dừng mọi tiến trình của người dùng" : "`\(c)`: stops every process of this user"
            case .shutdown(let c): return vi ? "`\(c)`: tắt / khởi động lại máy, mọi phiên đang chạy đều mất" : "`\(c)`: shuts the machine down, and every session with it"
            case .quitsApp(let app): return vi ? "đóng app \(app) đang mở của người dùng" : "quits \(app), which the person at the machine has open"
            case .hogItself(let c): return vi ? "`\(c)`: tắt hog thì không còn ai canh máy" : "`\(c)`: without hog nobody watches the machine"
            }
        }
    }

    /// What to do instead.
    public static func hint(_ lang: Lang) -> String {
        lang == .vi
            ? "Dừng theo số tiến trình đã ghi lại lúc bật (`kill \"$pid\"`). Buộc phải tìm theo mẫu thì đặt cờ TRƯỚC mẫu, mẫu đủ riêng (đường dẫn thư mục việc của mình), và chạy `pgrep` cùng đối số xem danh sách trước: `pgrep -u \"$(id -u)\" -fl '<mẫu>'`. Lệnh đang ở trong hàng của hog: `hog queue cancel <số>`."
            : "Stop by the number noted when it was started (`kill \"$pid\"`). If it has to be a pattern: flags BEFORE it, specific enough (the folder of your own work), and look first with `pgrep` and the same arguments: `pgrep -u \"$(id -u)\" -fl '<pattern>'`. For a command in hog's queue: `hog queue cancel <number>`."
    }

    static let valueFlags: Set<String> = ["-F", "-G", "-P", "-U", "-d", "-g", "-t", "-u"]
    static let lead: Set<String> = ["do", "then", "else", "{", "(", "!", "time", "exec", "command", "nohup", "sudo", "env"]
    /// Names that belong to everyone: other sessions, the editor, the person at the machine.
    static let broad: Set<String> = [".*", ".", "node", "npm", "npx", "yarn", "code", "electron", "claude", "zsh", "bash", "sh", "python", "python3", "deno", "git", "java",
                                     "chrome", "google chrome", "xcodebuild", "simulator", "adb", "swift", "finder", "dock", "terminal", "visual studio code"]
    static let hogNames: Set<String> = ["hog", "hogbar", "hog.app"]

    /// Empty = nothing to refuse. `pgrep` alone only lists; it counts when the same line also kills.
    public static func check(_ command: String) -> [Reason] {
        var out: [Reason] = []
        let kills = killWord.test(command)
        for segment in ShellText.segments(ShellText.stripHeredocs(command)) {
            let t = ShellText.words(segment)
            if let inner = HeavyScan.queued(t) {
                out += check(inner)
                continue
            }
            if let text = shellString(t) {
                out += check(text)
                continue
            }
            for (i, token) in t.enumerated() {
                let prog = ShellText.base(String(token.drop { "$`({".contains($0) }))
                // `echo "pkill …"`, `grep pkill` only name it: the program has to come first, after a keyword, or open a `$(`.
                let first = token == prog || token.hasPrefix("/")
                let before = t[..<i]
                let leads = before.allSatisfy { lead.contains($0) || assignment.test($0) }
                if first && !leads && !(prog == "kill" && before.contains("xargs")) { continue }
                out += reasons(prog, Array(t.dropFirst(i + 1)), kills: kills)
            }
        }
        return out.reduce(into: []) { if !$0.contains($1) { $0.append($1) } }
    }

    private static let killWord = Rx(#"\bkill\b"#)
    private static let assignment = Rx(#"^[A-Za-z_][A-Za-z0-9_]*="#)
    private static let redirect = Rx(#"^\d*[<>&]"#)
    private static let signal = Rx(#"^-(\d+|[A-Z][A-Z0-9]*|s|SIG[A-Z0-9]+)$"#)
    private static let shell = Rx(#"(^|/)(ba|z|da)?sh$"#)
    private static let flagC = Rx(#"^-[a-z]*c$"#)
    private static let quit = Rx(#"(?i)\b(quit|restart|shut\s*down|log\s*out)\b"#)
    private static let quitApp = Rx(#"(?i)(?:quit\s+(?:app(?:lication)?\s+)?|tell\s+app(?:lication)?\s+)"([^"]+)""#)

    /// The line in `bash -c '…'`.
    private static func shellString(_ t: [String]) -> String? {
        guard let head = t.first, shell.test(head), let c = t.firstIndex(where: { flagC.test($0) }), c > 0, c + 1 < t.count else { return nil }
        return t[c + 1]
    }

    private static func reasons(_ prog: String, _ args: [String], kills: Bool) -> [Reason] {
        switch prog {
        case "pkill", "killall": return byPattern(prog, args)
        case "pgrep": return kills ? byPattern(prog, args) : []
        case "kill":
            // `kill -9 -1`, `kill -- -1`: every process of the user. `kill -1 123` is SIGHUP to one.
            let rest = Array(args.prefix(while: { !redirect.test($0) }))
            var targets = rest[...]
            if let f = targets.first, signal.test(f) { targets = targets.dropFirst(f == "-s" ? 2 : 1) }
            if targets.first == "--" { targets = targets.dropFirst() }
            return targets.contains("-1") ? [.everything((["kill"] + rest).joined(separator: " "))] : []
        case "shutdown", "reboot", "halt":
            return args.contains { ["--help", "-c"].contains($0) } ? [] : [.shutdown(([prog] + args.prefix(3)).joined(separator: " "))]
        case "osascript":
            let script = args.joined(separator: " ")
            guard quit.test(script) else { return [] }
            let app = quitApp.groups(script)?[1] ?? "?"
            return app.lowercased() == "system events" || app == "?" ? [.shutdown("osascript … \(quit.groups(script)?[0] ?? "quit")")] : [.quitsApp(app)]
        case "launchctl":
            guard ["bootout", "kill", "remove", "stop", "unload", "disable", "kickstart"].contains(args.first ?? ""), args.contains(where: { hogLabel.test($0) }) else { return [] }
            return [.hogItself(([prog] + args.prefix(3)).joined(separator: " "))]
        default: return []
        }
    }

    private static let hogLabel = Rx(#"(?i)\bhog\b"#)

    private static func byPattern(_ prog: String, _ args: [String]) -> [Reason] {
        var patterns: [String] = [], late: String?, k = 0
        while k < args.count {
            let a = args[k]
            if redirect.test(a) || a == ")" || a == "}" { break }
            if !a.hasPrefix("-") {
                patterns.append(String(a.reversed().drop { ")`".contains($0) }.reversed()))
            } else if !patterns.isEmpty {
                late = late ?? a
            } else if prog != "killall", valueFlags.contains(a) { k += 1 }
            k += 1
        }
        var out: [Reason] = patterns.filter { broad.contains($0.trimmingCharacters(in: .whitespaces).lowercased()) }.map { .broad(prog, $0) }
        if prog != "pgrep" { out += patterns.filter { hogNames.contains($0.lowercased()) }.map { .hogItself("\(prog) \($0)") } }
        if prog != "killall", let late { out.append(.lateFlag(prog, patterns[0], late)) }
        return out
    }
}

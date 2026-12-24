import Foundation

/// Commands that stop far more than the caller means to. `pkill -f '<pattern>' -u $(id -u)` once closed an editor and every session
/// in it: on macOS everything after the pattern is another **pattern**, so `-u` matched each program started with
/// `--user-data-dir`.
public enum KillRules {
    public indirect enum Reason: Sendable, Equatable {
        case broad(String, String)
        case lateFlag(String, String, String)
        case everything(String)
        case shutdown(String)
        case quitsApp(String)
        case hogItself(String)
        /// In a script the line runs.
        case inside(String, Reason)

        var bare: Reason { if case .inside(_, let r) = self { r } else { self } }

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
            case .inside(let script, let r): return r.text(lang) + (vi ? " (trong \(script))" : " (in \(script))")
            }
        }
    }

    /// What to do instead.
    public static func hint(_ lang: Lang) -> String {
        lang == .vi
            ? "Dừng theo số tiến trình đã ghi lại lúc bật (`kill \"$pid\"`). Buộc phải tìm theo mẫu thì đặt cờ TRƯỚC mẫu, mẫu đủ riêng (đường dẫn thư mục việc của mình), và chạy `pgrep` cùng đối số xem danh sách trước: `pgrep -u \"$(id -u)\" -fl '<mẫu>'`. Lệnh đang ở trong hàng của hog: `hog queue cancel <số>`."
            : "Stop by the number noted when it was started (`kill \"$pid\"`). If it has to be a pattern: flags BEFORE it, specific enough (the folder of your own work), and look first with `pgrep` and the same arguments: `pgrep -u \"$(id -u)\" -fl '<pattern>'`. For a command in hog's queue: `hog queue cancel <number>`."
    }

    /// Names that belong to everyone: other sessions, the editor, the person at the machine.
    static let broad: Set<String> = ["node", "npm", "npx", "yarn", "code", "electron", "claude", "zsh", "bash", "sh", "python", "python3", "deno", "git", "java",
                                     "chrome", "google chrome", "xcodebuild", "simulator", "adb", "swift", "finder", "dock", "terminal", "visual studio code"]
    static let hogNames: Set<String> = ["hog", "hogbar", "hog.app"]

    /// Empty = nothing to refuse. For a line on its own; the gate asks `HeavyScan.look`, which reads the scripts a line calls too.
    public static func check(_ command: String) -> [Reason] {
        HeavyScan(tools: HeavyTools(), home: NSHomeDirectory()) { _ in nil }.look(at: command, cwd: "/").kills
    }

    // MARK: - Commands that stop something

    /// `prog` with these arguments. `stdin` is only looked at by programs that read a script from it.
    static func reasons(_ prog: String, _ args: [ShellArg], _ stdin: ShellStream) -> [Reason] {
        let t = args.map(\.text)
        switch prog {
        case "pkill", "killall": return byPattern(prog, args)
        case "kill":
            var targets = args[...]
            if let f = t.first, signal.test(f) {
                let number = f == "-s" ? t.dropFirst().first ?? "" : String(f.dropFirst())
                if number == "0" { return [] }  // only asks whether it is alive
                targets = targets.dropFirst(f == "-s" ? 2 : 1)
            }
            if targets.first?.text == "--" { targets = targets.dropFirst() }
            // `kill -9 -1`, `kill -- -1`: every process of the user. `kill -1 123` is SIGHUP to one.
            if targets.contains(where: { $0.text == "-1" }) { return [.everything((["kill"] + t).joined(separator: " "))] }
            return reasons(targets.reduce(PidList()) { $0 + $1.pids })
        case "shutdown", "reboot", "halt":
            return t.contains { ["--help", "-c"].contains($0) } ? [] : [.shutdown(([prog] + t.prefix(3)).joined(separator: " "))]
        case "osascript": return appleScript(t.contains("-e") ? t.filter { $0 != "-e" }.joined(separator: "\n") : stdin.text ?? "")
        case "launchctl":
            guard ["bootout", "kill", "remove", "stop", "unload", "disable", "kickstart"].contains(t.first ?? ""), t.contains(where: { hogLabel.test($0) }) else { return [] }
            return [.hogItself(([prog] + t.prefix(3)).joined(separator: " "))]
        default: return []
        }
    }

    /// Processes named by the output of something else, given to `kill`.
    static func reasons(_ pids: PidList) -> [Reason] { pids.reasons + (pids.everything ? [.everything("ps … | kill")] : []) }

    private static let signal = Rx(#"^-(\d+|[A-Z][A-Z0-9]*|s|SIG[A-Z0-9]+)$"#)
    /// `gui/501/io.example.hog.keeper`, also as the name of its file: `hog` after a dot, and little behind it.
    private static let hogLabel = Rx(#"(?i)(\.|^)hog(\.[a-z-]+){0,2}$"#)

    // MARK: - osascript

    /// Text that is only shown, `display notification "restart done"`, tells no app to do anything.
    private static let appleText = Rx(#"(?i)(\b(?:app|application)\s*\(?\s*)?"((?:[^"\\]|\\.)*)""#)
    private static let quit = Rx(#"(?i)\b(quit|restart|shut\s*down|log\s*out)\b"#)
    private static let quitApp = Rx(#"(?i)\b(?:app|application)\s*\(?\s*"([^"]+)""#)

    private static func appleScript(_ script: String) -> [Reason] {
        let code = appleText.replace(script) { g in g[1] == nil ? "\"\"" : (g[1] ?? "") + "\"" + (g[2] ?? "").replacingOccurrences(of: "\"", with: "") + "\"" }
        // The name of an app may hold one of the words too.
        guard let word = quit.groups(quitApp.replace(code) { _ in "app" })?[0] else { return [] }
        let app = quitApp.groups(code)?[1] ?? "?"
        return app.lowercased() == "system events" || app == "?" ? [.shutdown("osascript … \(word)")] : [.quitsApp(app)]
    }

    // MARK: - pkill, killall, pgrep

    private static let valueFlags: Set<Character> = ["F", "G", "P", "U", "d", "g", "t", "u"]

    /// `pgrep` gives the same answers: what it finds may be on its way to `kill`.
    private static func byPattern(_ prog: String, _ args: [ShellArg]) -> [Reason] {
        let byName = prog == "killall", line = ([prog] + args.map(\.text)).joined(separator: " ")
        // Whose processes, which terminal: that is a selection, but a wide one. A parent, a group, a file of numbers is narrow.
        var patterns: [ShellArg] = [], late: String?, wide = false, narrow = false, k = 0
        while k < args.count {
            let a = args[k].text
            defer { k += 1 }
            guard a.hasPrefix("-"), a.count > 1 else { patterns.append(args[k]); continue }
            if !patterns.isEmpty { late = late ?? a; continue }
            let flag = a.dropFirst().first ?? "-"
            if byName {
                if ["-s", "-d", "-l", "-help"].contains(a) { return [] }  // only shows
                if a == "-u" || a == "-t" { wide = true; k += 1 } else if a == "-c" { patterns += args[(k + 1)...].prefix(1); k += 1 }
            } else if valueFlags.contains(flag), a.count == 2 || !a.dropFirst(2).allSatisfy({ $0.isUppercase }) {
                if a.count == 2 { k += 1 }
                if "GUtu".contains(flag) { wide = true } else if "FPg".contains(flag) { narrow = true }
            } else if a.dropFirst().allSatisfy(\.isLowercase), a.contains("v") { return [.everything(line)] }
        }
        if wide, !narrow, patterns.allSatisfy(\.maybeNothing) { return [.everything(line)] }
        var out: [Reason] = []
        for p in patterns {
            let found = reach(p.text, exact: byName)
            if found == .hog { out.append(.hogItself("\(prog) \(p.text)")) } else if found != .narrow { out.append(.broad(prog, p.text)) }
        }
        if !byName, let late { out.append(.lateFlag(prog, patterns[0].text, late)) }
        return out
    }

    enum Reach { case narrow, everybody, anything, hog }

    /// How much a pattern matches. Each side of a `|` counts on its own, and `[n]ode`, `^node$`, `/node` are still `node`.
    static func reach(_ pattern: String, exact: Bool = false) -> Reach {
        var worst = Reach.narrow
        for side in (exact ? [pattern] : alternatives.all(pattern).compactMap { $0[0] }) {
            if unknown.test(side) { continue }
            let name = (exact ? side : dressing.replace(side) { g in g[1] ?? g[2] ?? "" }).trimmingCharacters(in: edges).lowercased()
            if hogNames.contains(name) || hogNames.contains(name.split(separator: " ").first.map(String.init) ?? "") { return .hog }
            if broad.contains(name) { worst = .everybody } else if worst == .narrow, !exact, name.count(where: { $0.isLetter || $0.isNumber }) <= 2 { worst = .anything }
        }
        return worst
    }

    private static let edges = CharacterSet(charactersIn: " /.*+?")
    private static let alternatives = Rx(#"(?:[^|\\\[]|\\[^|]|\[\]?[^\]]*\]|\[)+"#)
    private static let dressing = Rx(#"\[([^\]^])\]|\\([.\-/ ])|\\[A-Za-z<>()|]|[\^$()]"#)
    private static let unknown = Rx(#"\$[A-Za-z0-9_{@*]"#)

    // MARK: - Lists of processes on their way to `kill`

    private static let passOn: Set<String> = ["head", "tail", "sort", "uniq", "cut", "tr", "cat", "tee", "column", "paste", "rev", "tac", "nl", "fmt"]

    /// Which processes the output names.
    static func output(_ prog: String, _ args: [ShellArg], _ stdin: PidList) -> PidList {
        let t = args.map(\.text)
        switch prog {
        case "pgrep": return PidList(reasons: byPattern(prog, args))
        case "ps": return PidList(everything: listsAll(t))
        case "grep", "egrep", "fgrep", "rg", "ugrep":
            guard !stdin.isEmpty else { return PidList() }
            var patterns: [String] = [], first: String?, k = 0
            while k < t.count {
                let a = t[k]
                k += 1
                if a == "--invert-match" || (a.hasPrefix("-") && !a.hasPrefix("--") && a.contains("v")) { return stdin }
                if ["-e", "--regexp"].contains(a), k < t.count { patterns.append(t[k]); k += 1 } else if ["-A", "-B", "-C", "-m"].contains(a) { k += 1 } else if !a.hasPrefix("-") { first = first ?? a }
            }
            return only(patterns.isEmpty ? [first ?? ""] : patterns, prog, stdin)
        case "awk", "gawk", "sed":
            guard !stdin.isEmpty else { return PidList() }
            var k = 0
            while k < t.count, t[k].hasPrefix("-") { k += ["-F", "-v", "-f"].contains(t[k]) ? 2 : 1 }
            let program = k < t.count ? t[k] : ""
            if prog == "sed", !t.contains("-n") { return stdin }
            if program.contains("==") { return PidList() }
            let patterns = lines.all(program).filter { $0[1] == nil }.compactMap { $0[2] ?? $0[3] }
            return patterns.isEmpty ? stdin : only(patterns, prog, stdin)
        case _ where passOn.contains(prog): return args.reduce(stdin) { $0 + $1.pids }
        default: return PidList()
        }
    }

    /// `/node/`, `$11 ~ /node/`, `~ "node"`; not `!/grep/`, `!~ /grep/`.
    private static let lines = Rx(#"(!~?\s*)?(?:/((?:[^/\\]|\\.)+)/|~\s*"([^"]+)")"#)

    /// A list after only the lines with one of these patterns are kept.
    private static func only(_ patterns: [String], _ prog: String, _ list: PidList) -> PidList {
        let found = patterns.map { ($0, reach($0.replacingOccurrences(of: "\\|", with: "|"))) }
        if let (pattern, _) = found.first(where: { $0.1 == .everybody || $0.1 == .hog }) {
            guard list.everything else { return list }
            return PidList(reasons: [reach(pattern.replacingOccurrences(of: "\\|", with: "|")) == .hog ? .hogItself("\(prog) \(pattern)") : .broad(prog, pattern)])
        }
        return found.contains { $0.1 == .anything } ? list : PidList()
    }

    /// `ps aux`, `ps -ef`, `ps -Ao pid,comm`, `ps -u me`; not `ps -p 123` or `ps` alone.
    private static func listsAll(_ args: [String]) -> Bool {
        var all = false, k = 0
        while k < args.count {
            let a = args[k]
            k += 1
            if a.hasPrefix("--") { continue }
            for (n, c) in (a.hasPrefix("-") ? a.dropFirst() : a[...]).enumerated() {
                if "pgt".contains(c), a.hasPrefix("-") || n > 0 { return false }
                if "Aaex".contains(c) { all = true }
                if "uU".contains(c), a.hasPrefix("-") { all = true }
                if "oOuUGN".contains(c), a.hasPrefix("-") || c == "o" || c == "O" {
                    // The rest, or the next word, is its value.
                    if n + 1 == (a.hasPrefix("-") ? a.count - 1 : a.count) { k += 1 }
                    break
                }
            }
        }
        return all
    }
}

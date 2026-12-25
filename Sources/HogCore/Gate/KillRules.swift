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
        /// Containers, virtual devices, terminals: all there are, whoever started them.
        case allOfThem(String)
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
            case .allOfThem(let c): return vi ? "`\(c)`: tắt hoặc xoá cả thứ của phiên khác và của người dùng, không riêng thứ mình đã bật" : "`\(c)`: stops or deletes what other sessions and the person at the machine started, not only your own"
            case .inside(let script, let r): return r.text(lang) + (vi ? " (trong \(script))" : " (in \(script))")
            }
        }
    }

    /// What to do instead.
    public static func hint(_ lang: Lang) -> String {
        lang == .vi
            ? "Dừng theo số tiến trình đã ghi lại lúc bật (`kill \"$pid\"`). Buộc phải tìm theo mẫu thì đặt cờ TRƯỚC mẫu, mẫu đủ riêng (đường dẫn thư mục việc của mình), và chạy `pgrep` cùng đối số xem danh sách trước: `pgrep -u \"$(id -u)\" -fl '<mẫu>'`. Container, máy ảo, terminal thì nêu đúng tên hay số của thứ mình đã bật (`docker stop <tên>`, `xcrun simctl shutdown <udid>`). Lệnh đang ở trong hàng của hog: `hog queue cancel <số>`."
            : "Stop by the number noted when it was started (`kill \"$pid\"`). If it has to be a pattern: flags BEFORE it, specific enough (the folder of your own work), and look first with `pgrep` and the same arguments: `pgrep -u \"$(id -u)\" -fl '<pattern>'`. Containers, simulators, terminals: by the name or number of the one you started (`docker stop <name>`, `xcrun simctl shutdown <udid>`). For a command in hog's queue: `hog queue cancel <number>`."
    }

    /// Names that belong to everyone: other sessions, the editor, the person at the machine. Whatever case they are written in; for all else see `Everybody`.
    static let broad: Set<String> = ["node", "npm", "npx", "yarn", "code", "electron", "claude", "zsh", "bash", "sh", "python", "python3", "deno", "git", "java",
                                     "chrome", "google chrome", "xcodebuild", "simulator", "adb", "swift", "finder", "terminal", "visual studio code"]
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
        case "fkill": return t.filter { !$0.hasPrefix("-") && !$0.hasPrefix(":") }.compactMap { reach($0, exact: true) == .everybody ? .broad(prog, $0) : nil }
        case "osascript": return ForeignCode(prog, t, stdin: stdin.text).map(appleScript) ?? []
        case "launchctl":
            // All of the person's session: `gui/501` with nothing behind it.
            if t.first == "reboot" || t.first == "bootout" && t.dropFirst().contains(where: { session.test($0) }) { return [.shutdown(([prog] + t.prefix(3)).joined(separator: " "))] }
            guard ["bootout", "kill", "remove", "stop", "unload", "disable", "kickstart"].contains(t.first ?? ""), t.contains(where: { hogLabel.test($0) }) else { return [] }
            return [.hogItself(([prog] + t.prefix(3)).joined(separator: " "))]
        default: return allOfThem(prog, t, given: args.contains { $0.pids.everything }) ? [.allOfThem(([prog] + t.prefix(4)).joined(separator: " "))] : []
        }
    }

    /// Tools that look after many things, of whoever.
    static let manyTools: Set<String> = ["docker", "podman", "orbctl", "orb", "supabase", "simctl", "adb", "tmux"]
    /// What their flags in front of the verb take: `docker --context x system prune`.
    private static let inFront: [String: Set<String>] = ["docker": ["--context", "-c", "-H", "--host", "--config", "-l", "--log-level"], "podman": ["-c", "--connection", "--url", "--log-level"], "supabase": ["--workdir", "--profile", "--network-id", "-o", "--output"], "adb": ["-s", "-t", "-H", "-P", "-L"]]
    private static let session = Rx(#"^(gui|user|login)/[^/]+/?$"#)

    /// `docker stop $(docker ps -q)`, `simctl shutdown all`, `adb kill-server`: not what the caller started, but all there is. `given`: a list of all of them.
    private static func allOfThem(_ prog: String, _ t: [String], given: Bool) -> Bool {
        guard manyTools.contains(prog) else { return false }
        let words = verbs(prog, t), first = words.first ?? "", second = words.dropFirst().first ?? ""
        switch prog {
        case "docker", "podman":
            let verb = ["container", "volume", "system"].contains(first) ? second : first
            if verb == "prune" { return !isNarrowed(t) }
            // To `rm` an `f` takes nothing, `-fa`; to the others it is a filter.
            let takesAll = prog == "podman" && t.contains { $0 == "--all" || letters($0, upTo: verb == "rm" ? "st" : "fst").contains("a") }
            return first == "system" && verb == "reset" || (given || takesAll) && ["stop", "kill", "rm", "remove", "restart", "pause"].contains(verb)
        case "orbctl", "orb": return first == "reset" || first == "stop" && second.isEmpty
        case "supabase":
            func says(_ flag: String) -> Bool { t.contains { $0 == flag || $0.hasPrefix(flag + "=") && !$0.hasSuffix("=false") } }
            let project = [value(of: "--project-id", in: t), value(of: "--workdir", in: t)].first { !$0.isEmpty } ?? ""
            return first == "stop" && (says("--all") || says("--no-backup") && (project.isEmpty || project.hasPrefix("-")))
        case "simctl": return ["shutdown", "erase", "delete"].contains(first) && second == "all" || first == "erase" && second == "booted"
        case "adb": return first == "kill-server" || first == "disconnect" && second.isEmpty
        case "tmux": return first == "kill-server" || first == "kill-session" && t.contains("-a")
        default: return false
        }
    }

    /// The words without the flags, and without what those in front of the verb take.
    private static func verbs(_ prog: String, _ t: [String]) -> [String] {
        var out: [String] = [], k = 0
        while k < t.count {
            defer { k += 1 }
            if !t[k].hasPrefix("-") { out.append(t[k]) } else if out.isEmpty, inFront[prog]?.contains(t[k]) ?? false { k += 1 }
        }
        return out
    }

    /// The flags in `-aqf`, one letter for each; behind an `f` or an `n`, or whichever take something, stands what they take: `-qfname=x`.
    private static func letters(_ a: String, upTo valued: String = "fn") -> Substring {
        guard a.hasPrefix("-"), !a.hasPrefix("--") else { return "" }
        let all = a.dropFirst()
        return all.firstIndex(where: valued.contains).map { all[...$0] } ?? all
    }

    /// Empty = the flag is not there, or has none.
    private static func value(of flag: String, in t: [String]) -> String {
        if let n = t.firstIndex(of: flag) { return n + 1 < t.count ? t[n + 1] : "" }
        return t.first { $0.hasPrefix(flag + "=") }.map { String($0.dropFirst(flag.count + 1)) } ?? ""
    }

    /// Some filter of these leaves only what is somebody's own: a name, a label. Not those that everybody's things come through: how old they are, whether they run, a label that a tool puts on all it starts
    /// (`com.docker.compose.project`, without saying which project).
    private static func isNarrowed(_ t: [String]) -> Bool {
        t.indices.contains { n in
            let short = letters(t[n]), joined = t[n].hasPrefix("--filter=") ? t[n].dropFirst(9) : short.hasSuffix("f") ? t[n].dropFirst(short.count + 1).drop { $0 == "=" } : ""
            guard t[n] == "--filter" || !joined.isEmpty || short.hasSuffix("f") else { return false }
            let parts = (joined.isEmpty ? n + 1 < t.count ? t[n + 1] : "" : String(joined)).split(separator: "=", omittingEmptySubsequences: false).map(String.init)
            guard parts.count > 1, !parts[1].isEmpty else { return false }
            if parts[0] == "label" { return parts.count > 2 ? !parts[2].isEmpty : !parts[1].contains(".") && parts[1] != "*" }
            // A name is a pattern: `.` is everybody's, and so is what a tool puts in front of all its own.
            if parts[0] == "name", !parts[1].contains("$") { return parts[1].count(where: { $0.isLetter || $0.isNumber }) > 1 && parts[1].lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "^_-./")) != "supabase" }
            return ["name", "id", "ancestor", "volume", "network"].contains(parts[0])
        }
    }

    // MARK: - In the code of another language

    static let stops = ["kill", "shutdown", "reboot", "prune"]

    /// What a program given on the line (`-c`, `-e`, a here-document) starts by itself. Files are not read for it.
    static func inCode(_ prog: String, _ args: [ShellArg], _ stdin: ShellStream) -> [Reason] {
        guard depth < 4, let code = ForeignCode(prog, args.map(\.text), stdin: stdin.text), stops.contains(where: code.text.contains) else { return [] }
        let found = code.starts(), lines = found.lines.filter { line in stops.contains { line.contains($0) } }.prefix(200)
        let room = room ?? Room()
        return (found.killsAll ? [.everything("\(prog) … kill -1")] : []) + $room.withValue(room) {
            $depth.withValue(depth + 1) {
                lines.flatMap { line in
                    room.bytes -= line.utf8.count
                    return room.bytes > 0 ? check(line) : []
                }
            }
        }
    }

    /// Code in code: how far in, and how much of it is still read. Every call in a row of calls may have all the others behind it.
    @TaskLocal private static var depth = 0
    @TaskLocal private static var room: Room?
    private final class Room: @unchecked Sendable { var bytes = 500_000 }

    /// Processes named by the output of something else, given to `kill`.
    static func reasons(_ pids: PidList) -> [Reason] { pids.reasons + (pids.everything ? [.everything("ps … | kill")] : []) }

    private static let signal = Rx(#"^-(\d+|[A-Z][A-Z0-9]*|s|SIG[A-Z0-9]+)$"#)
    /// `gui/501/io.example.hog.keeper`, also as the name of its file: `hog` after a dot, and little behind it.
    private static let hogLabel = Rx(#"(?i)(\.|^)hog(\.[a-z-]+){0,2}$"#)

    // MARK: - osascript

    private static let quit = Rx(#"(?i)\b(quit|restart|shut\s*down|log\s*out)\b"#)
    /// Whatever is in front.
    private static let quitKey = Rx(#"(?i)\bkeystroke\s*\(?\s*"q"\s*\)?\s*using\b[^\n]*\bcommand down"#)
    private static let quitApp = Rx(#"(?i)\b(?:app|application)\s*\(?\s*"([^"]+)""#)

    private static func appleScript(_ script: ForeignCode) -> [Reason] {
        // Text that is only shown, `display notification "restart done"`, tells no app to do anything.
        let code = script.bare(keeping: ["app", "application", "keystroke"])
        if quitKey.test(code) { return [.quitsApp("?")] }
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
        var patterns: [ShellArg] = [], late: String?, wide = false, narrow = false, inLines = false, whole = false, ignoresCase = false, isPattern = !byName, k = 0
        while k < args.count {
            let a = args[k].text
            defer { k += 1 }
            guard a.hasPrefix("-"), a.count > 1 else { patterns.append(args[k]); continue }
            if !patterns.isEmpty { late = late ?? a; continue }
            let flag = a.dropFirst().first ?? "-"
            if byName {
                if ["-s", "-d", "-l", "-help"].contains(a) { return [] }  // only shows
                if a == "-u" || a == "-t" { wide = true; k += 1 } else if a == "-c" { patterns += args[(k + 1)...].prefix(1); k += 1 } else if a == "-m" { isPattern = true }
            } else if valueFlags.contains(flag), a.count == 2 || !a.dropFirst(2).allSatisfy({ $0.isUppercase }) {
                if a.count == 2 { k += 1 }
                let value = a.count == 2 ? (k < args.count ? args[k].text : "") : String(a.dropFirst(2))
                // Whatever has lost its parent belongs to number 1, and so does every app.
                if flag == "P", value.split(separator: ",").contains("1") { return [.everything(line)] }
                if "GUtu".contains(flag) { wide = true } else if "FPg".contains(flag) { narrow = true }
            } else if a.dropFirst().allSatisfy(\.isLowercase) {
                if a.contains("v") { return [.everything(line)] }
                (inLines, whole, ignoresCase) = (inLines || a.contains("f"), whole || a.contains("x"), ignoresCase || a.contains("i"))
            }
        }
        // Of the children of one process, or a list in a file, nobody else's are found.
        if narrow { return [] }
        if wide, patterns.allSatisfy(\.maybeNothing) { return [.everything(line)] }
        var out: [Reason] = []
        for p in patterns {
            let found = reach(p.text, exact: !isPattern, inLines: inLines, whole: whole || byName, ignoresCase: ignoresCase)
            if found == .hog { out.append(.hogItself("\(prog) \(p.text)")) } else if found != .narrow { out.append(.broad(prog, p.text)) }
        }
        if !byName, let late { out.append(.lateFlag(prog, patterns[0].text, late)) }
        return out
    }

    enum Reach { case narrow, everybody, anything, hog }

    /// How much a pattern matches. Each side of a `|` counts on its own, and `[n]ode`, `^node$`, `/node` are still `node`. `exact`: it is a name and no pattern. `inLines`: it is looked for in all of the line.
    static func reach(_ pattern: String, exact: Bool = false, inLines: Bool = true, whole: Bool = false, ignoresCase: Bool = false) -> Reach {
        // Nobody types that much, and nobody can say what it finds.
        guard pattern.utf8.count <= 2000 else { return .anything }
        var worst = Reach.narrow
        for side in (exact ? [pattern] : alternatives.all(pattern).compactMap { $0[0] }) {
            if unknown.test(side) { continue }
            let name = (exact ? side : dressing.replace(side) { g in g[1] ?? g[2] ?? "" }).trimmingCharacters(in: edges).lowercased()
            if hogNames.contains(name) || hogNames.contains(name.split(separator: " ").first.map(String.init) ?? "") { return .hog }
            if broad.contains(name) || people.test(side) { worst = .everybody; continue }
            if !exact, name.count(where: { $0.isLetter || $0.isNumber }) <= 2 { if worst == .narrow { worst = .anything }; continue }
            switch exact ? Everybody.named(name) : Everybody.finds(side, inLines: inLines, whole: whole, ignoresCase: ignoresCase) {
            case .hog?: return .hog
            case .others?: worst = .everybody
            case nil: break
            }
        }
        return worst
    }

    /// `/Users/me`: whatever this person runs has that in its line.
    private static let people = Rx(#"^\^?/?Users(/[^/ ]*)?/?$"#)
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
        // By port or file it finds one; by name everybody's.
        case "lsof":
            guard let c = t.firstIndex(of: "-c"), c + 1 < t.count, reach(t[c + 1], exact: true) == .everybody else { return PidList() }
            return PidList(reasons: [.broad("lsof -c", t[c + 1])])
        case "docker", "podman":
            let words = verbs(prog, t), isList = words.first == "ps" || ["container", "volume"].contains(words.first) && ["ls", "ps", "list"].contains(words.dropFirst().first ?? "")
            // The last one, or the last few.
            return PidList(everything: isList && !isNarrowed(t) && !t.contains { $0 == "--latest" || $0.hasPrefix("--last") || letters($0).contains("l") || letters($0).contains("n") })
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

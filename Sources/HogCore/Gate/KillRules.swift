import Foundation

/// Commands that stop far more than the caller means to. `pkill -f '<pattern>' -u $(id -u)` once closed an editor and every session
/// in it: on macOS everything after the pattern is another **pattern**, so `-u` matched each program started with
/// `--user-data-dir`.
public enum KillRules {
    public indirect enum Reason: Sendable, Equatable {
        case broad(String, String)
        /// It finds these, by name: they run right now and are not the caller's.
        case running(String, String, [String])
        /// Named by number, or as all that belong to one: these are among them.
        case holds(String, [String])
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

        /// `claude × 5, hog, node × 2`: what would be missed most comes first.
        private static func counted(_ names: [String]) -> String {
            var kinds: [(name: String, count: Int)] = []
            for n in names { if let k = kinds.firstIndex(where: { $0.name == n }) { kinds[k].count += 1 } else { kinds.append((n, 1)) } }
            let worst = ["claude", "HogBar", "hog"]
            kinds = worst.flatMap { w in kinds.filter { $0.name == w } } + kinds.filter { !worst.contains($0.name) }
            return kinds.prefix(4).map { $0.count > 1 ? "\($0.name) × \($0.count)" : $0.name }.joined(separator: ", ") + (kinds.count > 4 ? ", …" : "")
        }

        public func text(_ lang: Lang) -> String {
            let vi = lang == .vi
            switch self {
            case .broad(let prog, let pattern):
                return vi ? "`\(prog) \(pattern)`: mẫu quá rộng, tắt cả tiến trình của phiên khác và của người dùng" : "`\(prog) \(pattern)`: matches processes of other sessions and of the person at the machine"
            case .running(let prog, let pattern, let names):
                let found = Self.counted(names)
                return vi ? "`\(prog) \(pattern)`: trúng cả thứ đang chạy không phải của phiên này (\(found)), vì dòng lệnh của chúng có chữ khớp mẫu đó" : "`\(prog) \(pattern)`: finds what runs right now and is not this session's as well (\(found)): something in their command lines fits"
            case .holds(let line, let names):
                let found = Self.counted(names)
                return vi ? "`\(line)`: trong đó có thứ đang chạy không phải của phiên này (\(found))" : "`\(line)`: among those is what runs right now and is not this session's (\(found))"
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
            ? "Dừng theo số tiến trình đã ghi lại lúc bật (`kill \"$pid\"`). Buộc phải tìm theo mẫu thì đặt cờ TRƯỚC mẫu, mẫu nêu đúng tên file của việc mình (đường dẫn thư mục thôi thì trúng cả các phiên Claude: dòng lệnh của chúng kèm mọi thư mục đang mở), và chạy `pgrep` cùng đối số xem danh sách trước: `pgrep -u \"$(id -u)\" -fl '<mẫu>'`. Container, máy ảo, terminal thì nêu đúng tên hay số của thứ mình đã bật (`docker stop <tên>`, `xcrun simctl shutdown <udid>`). Lệnh đang ở trong hàng của hog: `hog queue cancel <số>`."
            : "Stop by the number noted when it was started (`kill \"$pid\"`). If it has to be a pattern: flags BEFORE it, with the name of a file of your own work in it (the folder alone finds every Claude session: their command lines hold all folders that are open), and look first with `pgrep` and the same arguments: `pgrep -u \"$(id -u)\" -fl '<pattern>'`. Containers, simulators, terminals: by the name or number of the one you started (`docker stop <name>`, `xcrun simctl shutdown <udid>`). For a command in hog's queue: `hog queue cancel <number>`."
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
            let line = (["kill"] + t).joined(separator: " ")
            if targets.contains(where: { $0.text == "-1" }) { return [.everything(line)] }
            // `kill -- -123`: all of a group. The sessions of one editor are in the same.
            let groups = Set(targets.map(\.text).filter { $0.hasPrefix("-") }.compactMap { Int32($0.dropFirst()) }), names = groups.isEmpty ? [] : Everybody.running { groups.contains($0.group) }
            return (names.isEmpty ? [] : [.holds(line, names)]) + reasons(targets.reduce(PidList()) { $0 + $1.pids })
        case "shutdown", "reboot", "halt":
            return t.contains { ["--help", "-c"].contains($0) } ? [] : [.shutdown(([prog] + t.prefix(3)).joined(separator: " "))]
        case "fkill": return t.filter { !$0.hasPrefix("-") && !$0.hasPrefix(":") }.compactMap { reason(reach($0, exact: true), prog, $0) }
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
    private static let signals: Set<String> = ["HUP", "INT", "QUIT", "ILL", "TRAP", "ABRT", "EMT", "FPE", "KILL", "BUS", "SEGV", "SYS", "PIPE", "ALRM", "TERM", "URG", "STOP", "TSTP", "CONT", "CHLD", "TTIN", "TTOU", "IO", "XCPU", "XFSZ",
                                               "VTALRM", "PROF", "WINCH", "INFO", "USR1", "USR2"]

    /// `-9`, `-KILL`, `-SIGTERM`, `-int`; `pkill` takes it only as its first word. `-U501` is none.
    private static func isSignal(_ a: String) -> Bool {
        let name = a.dropFirst().uppercased()
        return HeavyScan.isDigits(name) || signals.contains(name.hasPrefix("SIG") ? String(name.dropFirst(3)) : name)
    }

    /// `pgrep` gives the same answers: what it finds may be on its way to `kill`.
    private static func byPattern(_ prog: String, _ args: [ShellArg]) -> [Reason] {
        let byName = prog == "killall", line = ([prog] + args.map(\.text)).joined(separator: " ")
        // Whose processes, which terminal: that is a selection, but a wide one. A parent, a group, a file of numbers is narrow.
        var patterns: [ShellArg] = [], late: String?, wide = false, narrow = false, inLines = false, whole = false, ignoresCase = false, isPattern = !byName, isOver = false, k = 0
        var parents: Set<Int32> = [], groups: Set<Int32> = []
        while k < args.count {
            let a = args[k].text
            defer { k += 1 }
            // Behind `--` everything is a pattern, whatever it begins with.
            if a == "--", !isOver, patterns.isEmpty { isOver = true; continue }
            guard !isOver, a.hasPrefix("-"), a.count > 1 else { patterns.append(args[k]); continue }
            if !patterns.isEmpty { late = late ?? a; continue }
            if byName {
                if ["-s", "-d", "-l", "-help"].contains(a) { return [] }  // only shows
                if a == "-u" || a == "-t" { wide = true; k += 1 } else if a == "-c" { patterns += args[(k + 1)...].prefix(1); k += 1 } else if a == "-m" { isPattern = true }
                continue
            }
            if k == 0, isSignal(a) { continue }
            // Several in one, `-fu 501`: the first that takes something takes the rest, or the next word.
            var letters = a.dropFirst()
            while let c = letters.popFirst() {
                guard valueFlags.contains(c) else {
                    if c == "v" { return [.everything(line)] }
                    (inLines, whole, ignoresCase) = (inLines || c == "f", whole || c == "x", ignoresCase || c == "i")
                    continue
                }
                if letters.isEmpty { k += 1 }
                let value = letters.isEmpty ? (k < args.count ? args[k].text : "") : String(letters), numbers = Set(value.split(separator: ",").compactMap { Int32($0) })
                // Whatever has lost its parent belongs to number 1, and so does every app.
                if c == "P", numbers.contains(1) { return [.everything(line)] }
                if "GUtu".contains(c) { wide = true } else if "FPg".contains(c) { narrow = true }
                if c == "P" { parents.formUnion(numbers) } else if c == "g" { groups.formUnion(numbers) }
                break
            }
        }
        // Of the children of one process, or a list in a file, nobody else's are found: unless that one is somebody else's.
        if narrow {
            let names = parents.isEmpty && groups.isEmpty ? [] : Everybody.running { parents.contains($0.parent) || groups.contains($0.group) }
            return names.isEmpty ? [] : [.holds(line, names)]
        }
        if wide, patterns.allSatisfy(\.maybeNothing) { return [.everything(line)] }
        var out: [Reason] = []
        for p in patterns {
            let found = reach(p.text, exact: !isPattern, inLines: inLines, whole: whole, ignoresCase: ignoresCase)
            if found == .anything { out.append(.broad(prog, p.text)) } else if let why = reason(found, prog, p.text) { out.append(why) }
        }
        if !byName, let late { out.append(.lateFlag(prog, patterns[0].text, late)) }
        return out
    }

    /// `running`: nothing that everybody has, but these by name, which run right now and are not the caller's.
    enum Reach: Equatable { case narrow, everybody, anything, hog, running([String]) }

    /// What to say of one that finds somebody else's; `nil` when it does not, or nobody can tell.
    private static func reason(_ reach: Reach, _ prog: String, _ pattern: String) -> Reason? {
        switch reach {
        case .hog: .hogItself("\(prog) \(pattern)")
        case .everybody: .broad(prog, pattern)
        case .running(let names): .running(prog, pattern, names)
        case .narrow, .anything: nil
        }
    }

    /// How much a pattern matches. Each side of a `|` counts on its own (`sides`), and `[n]ode`, `^node$`, `/node` are still `node`. `exact`: it is a name and no pattern. `inLines`: it is looked for in all of the line.
    static func reach(_ pattern: String, exact: Bool = false, inLines: Bool = true, whole: Bool = false, ignoresCase: Bool = false) -> Reach {
        // Nobody types that much, and nobody can say what it finds.
        guard pattern.utf8.count <= 2000 else { return .anything }
        var worst = Reach.narrow
        for side in exact ? [pattern] : sides(pattern) {
            let isKnown = !unknown.test(side)
            // What hog does not know finds nothing here. What stands next to it may: `(a|$x)-server`.
            guard isKnown || !exact && side.contains("|") else { continue }
            let said = isKnown ? side : unknown.replace(side) { _ in "\u{1}" }
            let name = (exact ? said : dressing.replace(said) { g in g[1] ?? g[2] ?? "" }).trimmingCharacters(in: edges).lowercased()
            if hogNames.contains(name) || hogNames.contains(name.split(separator: " ").first.map(String.init) ?? "") { return .hog }
            if broad.contains(name) || people.test(side) { worst = .everybody; continue }
            if !exact, isKnown, name.count(where: { $0.isLetter || $0.isNumber }) <= 2 { if worst == .narrow { worst = .anything }; continue }
            switch exact ? Everybody.named(name) : Everybody.finds(said, inLines: inLines, whole: whole, ignoresCase: ignoresCase) {
            case .hog?: return .hog
            case .others?: worst = .everybody
            case .running(let names)?:
                if case .running(let before) = worst { worst = .running(before + names) } else if worst != .everybody { worst = .running(names) }
            case nil: break
            }
        }
        return worst
    }

    /// The patterns in this one that find something on their own: what stands at either side of a `|`, also when brackets stand around all of it. A `|` further in is only part of one, `worktrees/(a|b)/x`: cut there, both halves
    /// would be no pattern any more, and find nothing.
    static func sides(_ pattern: String) -> [String] {
        var out: [String] = [], open = [Array(pattern.utf8)]
        while let all = open.popLast() {
            let parts = cut(all[...]).parts
            if parts.count > 1 { open += parts.reversed().map(Array.init); continue }
            // `^(a|b)$` is `^a$` and `^b$`.
            let start = all.prefix { $0 == UInt8(ascii: "^") }, end = all.suffix(2).elementsEqual(")$".utf8) ? all.suffix(1) : [], inner = all.dropFirst(start.count).dropLast(end.count)
            if cut(inner).isGroup { open += cut(inner.dropFirst().dropLast()).parts.reversed().map { start + $0 + end } } else if !all.isEmpty { out.append(String(decoding: all, as: UTF8.self)) }
        }
        return out
    }

    /// Cut at every `|` that is in no bracket. `isGroup`: the bracket that it begins with closes at its end.
    private static func cut(_ c: ArraySlice<UInt8>) -> (parts: [ArraySlice<UInt8>], isGroup: Bool) {
        let square = UInt8(ascii: "]")
        var parts: [ArraySlice<UInt8>] = [], from = c.startIndex, i = c.startIndex, depth = 0, closes: Int?
        while i < c.endIndex {
            switch c[i] {
            case UInt8(ascii: "\\"): i += 1
            case UInt8(ascii: "["):
                // `[]a]`, `[^]a]`, `[[:alpha:]_]`. One that is never closed goes on to the end.
                i += 1
                if i < c.endIndex, c[i] == UInt8(ascii: "^") { i += 1 }
                if i < c.endIndex, c[i] == square { i += 1 }
                while i < c.endIndex, c[i] != square {
                    if c[i] == UInt8(ascii: "["), i + 1 < c.endIndex, c[i + 1] == UInt8(ascii: ":") { while i < c.endIndex, c[i] != square { i += 1 } }
                    i += 1
                }
            case UInt8(ascii: "("): depth += 1
            case UInt8(ascii: ")") where depth > 0:
                depth -= 1
                if depth == 0, closes == nil { closes = i }
            case UInt8(ascii: "|") where depth == 0:
                parts.append(c[from..<i])
                from = i + 1
            default: break
            }
            i += 1
        }
        return (parts + [c[from...]], c.first == UInt8(ascii: "(") && closes == c.endIndex - 1)
    }

    /// `/Users/me`: whatever this person runs has that in its line.
    private static let people = Rx(#"^\^?/?Users(/[^/ ]*)?/?$"#)
    private static let edges = CharacterSet(charactersIn: " /.*+?")
    private static let dressing = Rx(#"\[([^\]^])\]|\\([.\-/ ])|\\[A-Za-z<>()|]|[\^$()]"#)
    private static let unknown = Rx(#"\$(?:\{[^}]*\}?|[A-Za-z_]\w*|[0-9@*])"#)

    // MARK: - Lists of processes on their way to `kill`

    private static let passOn: Set<String> = ["head", "tail", "sort", "uniq", "cut", "tr", "cat", "tee", "column", "paste", "rev", "tac", "nl", "fmt"]

    /// Which processes the output names.
    static func output(_ prog: String, _ args: [ShellArg], _ stdin: PidList) -> PidList {
        let t = args.map(\.text)
        switch prog {
        case "pgrep": return PidList(reasons: byPattern(prog, args))
        // By port or file it finds one; by name everybody's.
        case "lsof":
            guard let c = t.firstIndex(of: "-c"), c + 1 < t.count, let why = reason(reach(t[c + 1], exact: true), "lsof -c", t[c + 1]) else { return PidList() }
            return PidList(reasons: [why])
        case "docker", "podman":
            let words = verbs(prog, t), isList = words.first == "ps" || ["container", "volume"].contains(words.first) && ["ls", "ps", "list"].contains(words.dropFirst().first ?? "")
            // The last one, or the last few.
            return PidList(everything: isList && !isNarrowed(t) && !t.contains { $0 == "--latest" || $0.hasPrefix("--last") || letters($0).contains("l") || letters($0).contains("n") })
        case "ps": return PidList(everything: listsAll(t))
        case "grep", "egrep", "fgrep", "rg", "ugrep":
            guard !stdin.isEmpty else { return PidList() }
            guard let kept = Kept(prog, t) else { return stdin }
            return only(kept.patterns, prog, stdin, ignoresCase: kept.ignoresCase)
        case "awk", "gawk", "sed", "perl", "ruby":
            guard !stdin.isEmpty else { return PidList() }
            var k = 0
            while k < t.count, t[k].hasPrefix("-") { k += ["-F", "-v", "-f"].contains(t[k]) ? 2 : 1 }
            let program = k < t.count ? t[k] : "", flags = t.prefix(k)
            if prog == "sed", !flags.contains(where: { letters($0, upTo: "ei").contains("n") }) { return stdin }
            if program.contains("==") { return PidList() }
            let found = lines.all(program).filter { $0[1] == nil }, isBasic = prog == "sed" && !flags.contains { letters($0, upTo: "ei").contains { $0 == "E" || $0 == "r" } }
            let patterns = found.compactMap { $0[2] ?? $0[4] }.map { isBasic ? Kept.extended($0) : $0 }
            return patterns.isEmpty ? stdin : only(patterns, prog, stdin, ignoresCase: found.contains { $0[3] != nil } || ["tolower", "toupper", "IGNORECASE"].contains(where: program.contains))
        case _ where passOn.contains(prog): return args.reduce(stdin) { $0 + $1.pids }
        default: return PidList()
        }
    }

    /// `/node/`, `/node/i`, `$11 ~ /node/`, `~ "node"`; not `!/grep/`, `!~ /grep/`.
    private static let lines = Rx(#"(!~?\s*)?(?:/((?:[^/\\]|\\.)+)/(I|i\b)?|~\s*"([^"]+)")"#)

    /// Which lines a `grep` lets through. `nil` = hog cannot say, so all of them: those without the pattern (`-v`), or the patterns are in a file.
    private struct Kept {
        var patterns: [String] = [], ignoresCase = false

        init?(_ prog: String, _ t: [String]) {
            var given: [String] = [], first: String?, isPlain = prog == "fgrep", isBasic = prog == "grep", isOver = false, k = 0
            func next() -> String { defer { k += 1 }; return k < t.count ? t[k] : "" }
            while k < t.count {
                let a = next()
                if a == "--", !isOver { isOver = true; continue }
                guard !isOver, a.hasPrefix("-"), a.count > 1 else { first = first ?? a; continue }
                if a.hasPrefix("--") {
                    let at = a.firstIndex(of: "="), name = at.map { a[..<$0] } ?? a[...], value = at.map { String(a[a.index(after: $0)...]) }
                    switch name {
                    case "--invert-match", "--file": return nil
                    case "--regexp": given.append(value ?? next())
                    case "--ignore-case", "--smart-case": ignoresCase = true
                    case "--extended-regexp", "--perl-regexp": isBasic = false
                    case "--fixed-strings": isPlain = true
                    case "--max-count", "--context", "--after-context", "--before-context": if value == nil { k += 1 }
                    default: break
                    }
                    continue
                }
                // Several in one, `-iE`: the first that takes something takes the rest, or the next word.
                var letters = a.dropFirst()
                while let c = letters.popFirst() {
                    switch c {
                    case "v", "f": return nil
                    case "i", "y", "S": ignoresCase = true
                    case "E", "P": isBasic = false
                    case "F": isPlain = true
                    case "e", "A", "B", "C", "m":
                        let value = letters.isEmpty ? next() : String(letters)
                        if c == "e" { given.append(value) }
                        letters = ""
                    default: break
                    }
                }
            }
            patterns = (given.isEmpty ? [first ?? ""] : given).flatMap { $0.split(separator: "\n").map(String.init) }
                .map { isPlain ? NSRegularExpression.escapedPattern(for: $0) : isBasic ? Self.extended($0) : $0 }
        }

        /// As `grep` and `sed` read a pattern without `-E`: there `(`, `)`, `{`, `}`, `|`, `+` and `?` stand for themselves, and only with a `\` in front for what they are elsewhere.
        static func extended(_ s: String) -> String { other.replace(s) { g in g[1] ?? g[2].map { "\\" + $0 } ?? g[0] ?? "" } }
        private static let other = Rx(#"\[\^?\]?(?:\[:\w+:\]|[^\]])*\]|\\([(){}|+?])|\\.|([(){}|+?])"#)
    }

    /// A list after only the lines with one of these patterns are kept.
    private static func only(_ patterns: [String], _ prog: String, _ list: PidList, ignoresCase: Bool) -> PidList {
        let found = patterns.map { ($0, reach($0, ignoresCase: ignoresCase)) }
        if let why = found.lazy.compactMap({ reason($0.1, prog, $0.0) }).first { return list.everything ? PidList(reasons: [why]) : list }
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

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
            ? "Dừng theo số tiến trình đã ghi lại lúc bật (`kill \"$pid\"`). Buộc phải tìm theo mẫu thì đặt cờ TRƯỚC mẫu, mẫu nêu đúng tên file của việc mình (đường dẫn thư mục thôi thì trúng cả các phiên Claude: dòng lệnh của chúng kèm mọi thư mục đang mở), và chạy `pgrep` cùng đối số xem danh sách trước: `pgrep -u \"$(id -u)\" -fl '<mẫu>'`. Theo cổng thì chỉ lấy thứ đang nghe (`lsof -ti tcp:<cổng> -sTCP:LISTEN`), không thì trình duyệt đang mở trang đó cũng trúng. Container, máy ảo, terminal thì nêu đúng tên hay số của thứ mình đã bật (`docker stop <tên>`, `xcrun simctl shutdown <udid>`). Lệnh đang ở trong hàng của hog: `hog queue cancel <số>`."
            : "Stop by the number noted when it was started (`kill \"$pid\"`). If it has to be a pattern: flags BEFORE it, with the name of a file of your own work in it (the folder alone finds every Claude session: their command lines hold all folders that are open), and look first with `pgrep` and the same arguments: `pgrep -u \"$(id -u)\" -fl '<pattern>'`. By port: only what listens there (`lsof -ti tcp:<port> -sTCP:LISTEN`), or a browser that looks at the page goes too. Containers, simulators, terminals: by the name or number of the one you started (`docker stop <name>`, `xcrun simctl shutdown <udid>`). For a command in hog's queue: `hog queue cancel <number>`."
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
    static func reasons(_ prog: String, _ args: [ShellArg], _ stdin: ShellStream, in cwd: String = "/") -> [Reason] {
        let t = args.map(\.text)
        switch prog {
        case "fuser":
            // Whoever has it open, or with `-c` anything on the same disk.
            let flags = t.filter { $0.hasPrefix("-") }.joined()
            return !flags.contains("k") ? [] : flags.contains("c") ? [.everything((["fuser"] + t).joined(separator: " "))] : opened(t.filter { !$0.hasPrefix("-") }, in: cwd).reasons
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
    static func inCode(_ prog: String, _ args: [ShellArg], _ stdin: ShellStream) -> (reasons: [Reason], stopped: [Int32]) {
        guard depth < 4, let code = ForeignCode(prog, args.map(\.text), stdin: stdin.text), stops.contains(where: code.text.contains) else { return ([], []) }
        // `for p in check_output(["pgrep", …]).split(): os.kill(int(p), 9)`: what a list of its own names, it stops.
        let found = code.starts(), asked = found.killsFound || found.killsRead ? found.lines.filter { line in lists.contains { line.contains($0) } } : []
        // A number out of a file is the code's own, unless it has written a list in there.
        let listed = (found.killsFound ? asked : asked.filter { $0.contains(">") }.map { intoFile.replace($0) { _ in " " } }).map { $0 + " | xargs kill" }
        // `ps aux | perl -lane 'kill 9, $F[1] if /x/'`: what it lets through.
        let read = !stdin.pids.isEmpty && (found.killsFound || found.lines.contains(where: names.test)) ? Self.reasons(output(prog, args, stdin.pids)) : []
        let lines = (found.lines.filter { line in stops.contains { line.contains($0) } } + listed).prefix(200)
        let room = room ?? Room()
        let reasons: [Reason] = $room.withValue(room) {
            $depth.withValue(depth + 1) {
                lines.flatMap { line -> [Reason] in
                    room.bytes -= line.utf8.count
                    return room.bytes > 0 ? check(line) : []
                }
            }
        }
        let groups = Set(found.groups + found.groupsOf.map(getpgid).filter { $0 > 1 }), others = groups.isEmpty ? [] : Everybody.running { groups.contains($0.group) }
        let held: [Reason] = others.isEmpty ? [] : [.holds("\(prog) … kill " + groups.sorted().map { "-\($0)" }.joined(separator: " "), others)]
        return ((found.killsAll ? [.everything("\(prog) … kill -1")] : []) + held + read + reasons, found.killed)
    }
    private static let lists = ["pgrep", "ps ", "lsof"], intoFile = Rx(#"\d*>>?\s*&?\S+"#)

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
            if prog != "pgrep", a == "-0" { return [] }  // only asks whether it is alive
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
    static func reach(_ pattern: String, exact: Bool = false, inLines: Bool = true, whole: Bool = false, ignoresCase: Bool = false, isListed: Bool = false) -> Reach {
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
            switch exact ? Everybody.named(name) : Everybody.finds(said, inLines: inLines, whole: whole, ignoresCase: ignoresCase, isListed: isListed) {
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
    static func output(_ prog: String, _ args: [ShellArg], _ stdin: PidList, in cwd: String = "/") -> PidList {
        var out = listed(prog, args, stdin, in: cwd)
        if ["awk", "gawk", "sed", "perl", "ruby"].contains(prog) { out = said(args.map(\.text), out) }
        out.areKills = !out.isEmpty && (out.areKills || stdin.areKills)
        return out
    }

    /// What is written about these is `kill …`: a line that stops them, for whoever runs it.
    static func said(_ words: [String], _ list: PidList) -> PidList {
        var list = list
        list.areKills = !list.isEmpty && (list.areKills || words.contains(where: names.test))
        return list
    }
    private static let names = Rx(#"\b(?:kill|pkill|killall)\b"#)

    /// awk that stops what it reads by itself: `{system("kill " $2)}`, `{print "kill " $2 | "sh"}`.
    static func stopsItself(_ prog: String, _ args: [ShellArg]) -> Bool { prog.hasSuffix("awk") && args.contains { names.test($0.text) && starts.test($0.text) } }
    private static let starts = Rx(#"\bsystem\s*\(|\|\s*"[^"]*\b(?:ba|z|da)?sh\b"#)

    private static func listed(_ prog: String, _ args: [ShellArg], _ stdin: PidList, in cwd: String) -> PidList {
        let t = args.map(\.text)
        switch prog {
        case "pgrep": return PidList(reasons: byPattern(prog, args))
        case "lsof": return opened(t, in: cwd)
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
            if prog.hasSuffix("awk") { return printed(filled(program, Array(flags)), prog, stdin) }
            if prog == "sed", !flags.contains(where: { letters($0, upTo: "ei").contains("n") }) { return stdin }
            // `s/^ +//` changes a line and keeps none back.
            let bare = prog == "sed" ? program : quoted.replace(changes.replace(program) { _ in " " }) { $0[1] == nil ? "\"\"" : $0[0] ?? "" }
            let found = lines.all(bare).filter { $0[1] == nil }, isBasic = prog == "sed" && !flags.contains { letters($0, upTo: "ei").contains { $0 == "E" || $0 == "r" } }
            let patterns = found.compactMap { $0[2] ?? $0[4] }.map { isBasic ? Kept.extended($0) : $0 }
            if patterns.isEmpty { return one.test(program) ? PidList() : stdin }
            return only(patterns, prog, stdin, ignoresCase: found.contains { $0[3] != nil })
        case _ where passOn.contains(prog): return args.reduce(stdin) { $0 + $1.pids }
        default:
            // `ps … | python3 -c '… if "x" in line …'`: what it looks for is one of its texts.
            guard !stdin.isEmpty, let code = ForeignCode(prog, t, stdin: nil) else { return PidList() }
            let texts = code.texts().filter { s in s.count(where: \.isLetter) > 2 }.prefix(20).map { NSRegularExpression.escapedPattern(for: $0) }
            return texts.isEmpty ? PidList() : only(texts, prog, stdin, ignoresCase: false)
        }
    }

    private static let quoted = Rx(#"(~\s*)?"(?:[^"\\]|\\.)*""#)
    private static let changes = Rx(#"\bs/(?:[^/\\]|\\.)*/(?:[^/\\]|\\.)*/[a-z]*|\b(?:g?sub!?|split)\s*\(?\s*/(?:[^/\\]|\\.)*/"#)
    /// A column that is a certain one: `$2 == pid`, not `NR == 2` or `index($0, "x") == 0`. With `!(…)` around it, it is any but that.
    private static let one = Rx(#"\$\w+(?:\[[^\]]*\])?\s*==(?!\s*"(?!\d+"))|\w\s*==\s*\$\w"#), butThese = Rx(#"!\s*\([^()]*\)"#)

    // MARK: - awk between a list and `kill`

    /// What comes out of it: of each rule that prints, the lines that rule is for. When only the end prints, it is something that the others have kept.
    private static func printed(_ awk: String, _ prog: String, _ list: PidList) -> PidList {
        let rules = rules(of: awk).filter { r in !["BEGIN", "function", "func"].contains(first(r.when)) && !(r.what.map { leaves.test($0) && !prints.test($0) } ?? false) }
        let isAtEnd = rules.contains { $0.when == "END" && prints.test($0.what ?? "") }, counted = rules.filter { $0.when != "END" && (isAtEnd || $0.what.map(prints.test) ?? true) }
        // Nothing in it that hog can take apart.
        guard !counted.isEmpty else { return rules.isEmpty || isAtEnd ? list : PidList() }
        return counted.reduce(PidList()) { $0 + through($1, prog, list) }
    }
    private static func first(_ s: String) -> String { String(s.prefix { $0.isLetter }) }

    /// `-v u="$USER" '$1 == u'`: with what is in the name, where that is known.
    private static func filled(_ awk: String, _ flags: [String]) -> String {
        var out = awk
        for (n, f) in flags.enumerated() where f.hasPrefix("-v") {
            guard let v = ShellText.assignment(f.count > 2 ? String(f.dropFirst(2)) : n + 1 < flags.count ? flags[n + 1] : ""), !v.value.contains("$") else { continue }
            out = Rx(#"(==\s*|~\s*)\#(v.name)\b|\b\#(v.name)(\s*==)"#).replace(out) { ($0[1] ?? "") + "\"" + v.value.replacingOccurrences(of: "\"", with: "") + "\"" + ($0[2] ?? "") }
        }
        return out
    }
    /// A rule that passes a line over keeps none: `/x/ {next}`.
    private static let leaves = Rx(#"\bnext\b"#), prints = Rx(#"\b(?:print|printf|system)\b"#)

    /// Which lines get through one rule.
    private static func through(_ rule: (when: String, what: String?), _ prog: String, _ list: PidList) -> PidList {
        // `{ if (/grep/) next; print $2 }`: that one says which are passed over.
        let text = rule.when + " { " + (rule.what.map { leaves.test($0) ? "" : $0 } ?? "") + " }", said = tests(text), ignoresCase = said.ignoresCase
        // `$3 > 50 && /x/`: a line has to fit all of it, so it is enough when one of them leaves only the caller's own. What is done with the line later says nothing about that.
        let isAll = rule.when.contains("&&") && !rule.when.contains("||")
        if list.listsPorts {
            // The port says whose it is, the name in the first column says less.
            let all = said.patterns + same.all(text).filter { $0[1] == nil && $0[4] == nil }.compactMap { ($0[3] ?? $0[5]).map { NSRegularExpression.escapedPattern(for: unquoted($0)) } }
            if all.contains(where: { port.test($0) }) { return only(all, prog, list, ignoresCase: ignoresCase, isAll: isAll) }
        } else if isAll {
            let must = tests(rule.when)
            // `$3 == 4711 && $2 == 1`
            let isOne = rule.when.components(separatedBy: "&&").contains { !$0.contains("\"") && !$0.contains("!") && one.test($0) && !everyones.test($0) && !isAboutUser.test($0) }
            if isOne || must.columns.contains(where: { $0.reach == .narrow }) || must.patterns.contains(where: { !unknown.test($0) && reach($0, ignoresCase: ignoresCase, isListed: true) == .narrow }) { return PidList() }
        }
        for c in said.columns { if let why = reason(c.reach, prog, c.text) { return list.everything ? PidList(reasons: [why]) : list } }
        guard said.patterns.isEmpty else { return only(said.patterns, prog, list, ignoresCase: ignoresCase) }
        // `$2 == 123`; whose they are, `$1 == "me"`, says nothing.
        return !said.columns.isEmpty || one.test(butThese.replace(text) { _ in " " }) && !isAboutUser.test(text) && !everyones.test(text) ? PidList() : list
    }

    /// The patterns that a piece of awk tries on a line, and the columns that have to be just one text. `sub(/^ /, "")` changes a line and keeps none back; in `$2 == "/Users/me/x"` a path is no pattern.
    private static func tests(_ awk: String) -> (patterns: [String], columns: [(text: String, reach: Reach)], ignoresCase: Bool) {
        let found = lines.all(quoted.replace(cuts.replace(awk) { _ in " " }) { $0[1] == nil ? "\"\"" : $0[0] ?? "" }).filter { $0[1] == nil }
        return (found.compactMap { $0[2] ?? $0[4] } + holding(awk), being(awk), found.contains { $0[3] != nil } || ["tolower", "toupper", "IGNORECASE"].contains(where: awk.contains))
    }
    /// The pattern of a change, or of a cut: `gsub(/x/, "y")`, `split($0, a, / +/)`.
    private static let cuts = Rx(#"\b(?:g?sub|gensub)\s*\(\s*/(?:[^/\\]|\\.)*/|\bsplit\s*\([^()/"]*(?:"[^"]*"[^()/"]*)*/(?:[^/\\]|\\.)*/"#)

    /// `/x/ && $3 > 5 {print $2}`: what has to be true of a line, and what is done with it then; `nil`: it is printed.
    static func rules(of awk: String) -> [(when: String, what: String?)] {
        let c = Array(awk.utf8), space: Set<UInt8> = [0x20, 0x09, 0x0A, 0x0D]
        var out: [(when: String, what: String?)] = [], when = "", from = 0, depth = 0, i = 0, before: UInt8?
        func text(_ r: Range<Int>) -> String { String(decoding: c[r], as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines) }
        /// Goes on behind the next one of these that has no `\` in front.
        func skip(to end: UInt8) { while i < c.count, c[i] != end { i += c[i] == UInt8(ascii: "\\") ? 2 : 1 } }
        while i < c.count {
            let b = c[i]
            switch b {
            case UInt8(ascii: "\""): i += 1; skip(to: b)
            case UInt8(ascii: "#"): while i < c.count, c[i] != 0x0A { i += 1 }; i -= 1
            // Behind a value it divides.
            case UInt8(ascii: "/") where !(before.map { $0 == UInt8(ascii: ")") || $0 == UInt8(ascii: "]") || $0 == UInt8(ascii: "\"") || $0 == UInt8(ascii: "_") || Character(UnicodeScalar($0)).isLetter || Character(UnicodeScalar($0)).isNumber } ?? false): i += 1; skip(to: b)
            case UInt8(ascii: "{"):
                if depth == 0 { (when, from) = (text(from..<i), i + 1) }
                depth += 1
            case UInt8(ascii: "}") where depth > 0:
                depth -= 1
                if depth == 0 { out.append((when, text(from..<i))); from = i + 1 }
            case UInt8(ascii: ";"), 0x0A:
                // `/x/ &&` goes on in the next line.
                guard depth == 0, before != UInt8(ascii: "&"), before != UInt8(ascii: "|") else { break }
                if !text(from..<i).isEmpty { out.append((text(from..<i), nil)) }
                from = i + 1
            default: break
            }
            if i < c.count, !space.contains(c[i]) { before = c[i] }
            i += 1
        }
        let rest = min(from, c.count)..<c.count
        if depth > 0 { out.append((when, text(rest))) } else if !text(rest).isEmpty { out.append((text(rest), nil)) }
        return out
    }

    /// `index($0, "x.js")`, not `!index(…)`: lines with that text in them.
    private static func holding(_ awk: String) -> [String] { holds.all(awk).filter { $0[1] == nil && $0[3] == nil }.compactMap { $0[2].map { NSRegularExpression.escapedPattern(for: unquoted($0)) } } }
    private static let holds = Rx(#"(!\s*)?\bindex\s*\(\s*\$\w+\s*,\s*"((?:[^"\\]|\\.)+)"\s*\)(\s*(?:==\s*0|<\s*1)(?!\d))?"#)

    /// `$2 == "node"`: whose lines have a column that is just that. A column of numbers says nothing about names, and neither does which user it is, unless there is a program of that name.
    private static func being(_ awk: String) -> [(text: String, reach: Reach)] {
        same.all(awk).prefix(100).compactMap { g in
            // `!($11 == "x")` keeps all the others.
            guard g[1] == nil, g[4] == nil, let text = (g[3] ?? g[5]).map(unquoted), text.contains(where: \.isLetter), text != NSUserName(), !state.test(text), !unknown.test(text) else { return nil }
            var found = reach(text, exact: true)
            if found == .narrow, let whose = Everybody.finds(#"(?:^|\s)"# + NSRegularExpression.escapedPattern(for: text) + #"(?:\s|$)"#, inLines: true, isListed: true) {
                found = switch whose {
                case .others: .everybody
                case .hog: .hog
                case .running(let names): .running(names)
                }
            }
            return (g[2] ?? g[6]) == "$1" && found == .narrow ? nil : (text, found)
        }
    }
    private static let same = Rx(#"(!\s*\(\s*)?(\$\w+)?\s*==\s*"((?:[^"\\]|\\.)*)"|(!\s*\(\s*)?"((?:[^"\\]|\\.)*)"\s*==\s*(\$\w+)?"#)
    private static func unquoted(_ s: String) -> String { s.replacingOccurrences(of: #"\""#, with: "\"").replacingOccurrences(of: #"\\"#, with: #"\"#) }
    /// `$8 == "S"`, all that sleep; `$1 == 501`, all of this user's; `$2 == 1`, all apps and whatever has lost its parent; `$3 == 0`, whatever does nothing.
    private static let everyones = Rx(#"==\s*"[RSIU][s+<>NLEVX]*"|\$\w+\s*==\s*"?(?:0|1|\d*\.\d+|\#(getuid()))"?(?![\w.])"#), state = Rx(#"^[RSIU][s+<>NLEVX]*$"#)
    /// Also with a name whose value is not known, `-v u="$X" '$1 == u'`: what it is called says that it is no number.
    private static let isAboutUser = Rx(#"\$1\s*==\s*(?:"[^"\d]|(?i:u|usr|user|username|me|who|owner)\b)|"[^"\d][^"]*"\s*==\s*\$1\b"#)

    /// `lsof -t …` by what is open: a port, a folder, a name, a user. It finds whoever holds it, at either end of a connection too: a browser that looks at a page of the server, and a session in its folder.
    private static func opened(_ t: [String], in cwd: String) -> PidList {
        var ports: Set<UInt16> = [], folders: [String] = [], above: [String] = [], begins: [String] = [], listensOnly = false, isWide = false, isNarrow = false, isAll = false, connects = false, k = 0
        func next() -> String { defer { k += 1 }; return k < t.count ? t[k] : "" }
        /// What some of them take may be missing. Then the next word is a flag, or something else.
        func maybe(_ isValue: (String) -> Bool) -> String { k < t.count && !t[k].hasPrefix("-") && !t[k].hasPrefix("+") && isValue(t[k]) ? next() : "" }
        while k < t.count {
            let a = next()
            if a.hasPrefix("+") {
                if a.hasPrefix("+D") || a.hasPrefix("+d") { above.append(a.count > 2 ? String(a.dropFirst(2)) : next()) }
                continue
            }
            guard a.hasPrefix("-"), a.count > 1 else { folders.append(a); continue }
            var letters = a.dropFirst()
            while let c = letters.popFirst() {
                if c == "a" { isAll = true }
                guard "cpuidgsFSTr".contains(c) else { continue }
                let value: String = if !letters.isEmpty { String(letters) } else {
                    switch c {
                    case "i": maybe(address.test)
                    case "s": maybe { $0.contains(":") }
                    case "S", "r": maybe { HeavyScan.isDigits($0) }
                    case "F", "T": ""
                    default: next()
                    }
                }
                letters = ""
                switch c {
                case "c": begins.append(value)
                case "p", "g": isNarrow = isNarrow || !value.hasPrefix("^")
                case "u": isWide = isWide || !value.hasPrefix("^")
                case "s": listensOnly = listensOnly || value.uppercased().contains("LISTEN")
                case "i":
                    let numbers = value.split(separator: ":").last.map { $0.split(whereSeparator: { $0 == "," || $0 == "-" }).compactMap { UInt16($0) } } ?? []
                    connects = true
                    if numbers.isEmpty { isWide = true } else { ports.formUnion(numbers) }
                default: break
                }
            }
        }
        let line = (["lsof"] + t).joined(separator: " ")
        // `-a -p 123 -d cwd`: of that one.
        if isNarrow { return PidList() }
        // Everything there is, or everybody's connections. A `grep` behind it may still say which. Without `-a` whoever fits one of these is in it: `-u me -i :3000` is all that this user has.
        if isWide && !isAll || ports.isEmpty && folders.isEmpty && above.isEmpty && begins.isEmpty { return PidList(reasons: [.everything(line)], listsPorts: true, listensOnly: listensOnly) }
        // `/x/` is a pattern, everything else the beginning of a name.
        let names = begins.filter { !$0.hasPrefix("^") }.map { b in
            (said: b, pattern: b.count > 2 && b.hasPrefix("/") ? b.split(separator: "/").first.map(String.init) ?? "" : "^" + NSRegularExpression.escapedPattern(for: b))
        }
        func path(_ p: String) -> String { p.hasPrefix("~") ? p : ShellText.resolve(cwd, p, home: "") }
        let these = folders.map(path), under = above.map(path)
        func isIn(_ folder: String?) -> Bool { folder.map { f in these.contains(f) || under.contains { f == $0 || f.hasPrefix($0 + "/") } } ?? false }
        func isAt(_ its: ProcessReader.Opened) -> Bool { !ports.isDisjoint(with: listensOnly ? its.listens : its.talks.union(its.listens)) }
        // With `-a` it is only who fits all of it.
        if isAll {
            let tries = names.map { Rx($0.pattern) }
            let found = Everybody.running { p in
                guard names.isEmpty || tries.contains(where: { $0.test(p.name) }) else { return false }
                let its = p.opened()
                return (ports.isEmpty ? !connects || !its.talks.isEmpty || !its.listens.isEmpty : isAt(its)) && (these.isEmpty && under.isEmpty || isIn(its.cwd))
            }
            return PidList(reasons: found.isEmpty ? [] : [.holds(line, found)])
        }
        for n in names { if let why = reason(reach(n.pattern, inLines: false), "lsof -c", n.said) { return PidList(reasons: [why]) } }
        // `-c ^node`: all but these.
        if names.isEmpty, ports.isEmpty, these.isEmpty, under.isEmpty { return PidList(reasons: [.everything(line)]) }
        guard !ports.isEmpty || !these.isEmpty || !under.isEmpty else { return PidList() }
        let found = Everybody.running { p in
            let its = p.opened()
            return isAt(its) || isIn(its.cwd)
        }
        return PidList(reasons: found.isEmpty ? [] : [.holds(line, found)])
    }
    private static let port = Rx(#"(?:^|[^\w])(\d{2,5})(?![\w.])"#)
    /// `:3000`, `tcp:3000`, `TCP@localhost:3000`, `4tcp`.
    private static let address = Rx(#"^(4|6)?(?i:tcp|udp)?(@[^:]*)?(:[\w,-]+)?$"#)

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
    private static func only(_ patterns: [String], _ prog: String, _ list: PidList, ignoresCase: Bool, isAll: Bool = false) -> PidList {
        // `lsof -i | grep LISTEN | grep :3000`: the port is in what that lists, not in anybody's line.
        if list.listsPorts {
            func listens(_ p: String) -> Bool { p.uppercased().contains("LISTEN") }
            let named = patterns.map { p in (ports: Set(port.all(p).compactMap { g in g[1].flatMap { UInt16($0) } }), listensOnly: list.listensOnly || listens(p) || isAll && patterns.contains(where: listens)) }
            if named.contains(where: { !$0.ports.isEmpty }) {
                let names = Everybody.running { p in
                    let its = p.opened()
                    return named.contains { !$0.ports.isDisjoint(with: $0.listensOnly ? its.listens : its.talks.union(its.listens)) }
                }
                return PidList(reasons: names.isEmpty ? [] : [.holds("lsof … | \(prog) \(patterns.joined(separator: "|"))", names)])
            }
            if patterns.allSatisfy(listens) {
                var listening = list
                listening.listensOnly = true
                return listening
            }
        }
        let found = patterns.map { ($0, reach($0, ignoresCase: ignoresCase, isListed: true)) }
        for f in found { if let why = reason(f.1, prog, f.0) { return list.everything ? PidList(reasons: [why]) : list } }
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

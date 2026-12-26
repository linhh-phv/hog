import Foundation

/// A heavy command found in a shell line.
public struct HeavyHit: Sendable, Equatable {
    public enum Note: Sendable, Equatable { case loadsLibrary, builtBinary, bigHeap }
    /// How much of a project it looks at. A run of two files says nothing about the memory of a run of all.
    public enum Extent: String, Sendable, CaseIterable, Comparable {
        case files, part, all
        public static func < (a: Extent, b: Extent) -> Bool { a.rank < b.rank }
        private var rank: Int { Self.allCases.firstIndex(of: self) ?? 0 }
    }

    public var family: String
    /// It leaves something running after it ends (see `HeavyFamily.stays`).
    public var stays = false
    /// How a person would name it: `jest src/ui`, `yarn test`, `deno run a.ts`.
    public var what: String
    public var note: Note?
    /// `nil` = its memory is not its own, so nothing can be learned from it (a command in a container).
    public var extent: Extent? = .all
    /// The script it is in, when it is not in the line itself.
    public var script: String?
    /// Why the caller says it is light (`HOG_LIGHT="…"`).
    public var light: String?
    /// Whoever sits at the machine feels it (`HeavyFamily.Program.disturbs`), and why it may run now all the same.
    public var disturbs = false
    public var leave: Leave?
    /// The line itself names it, not a script.
    public var isNamed = false
    /// It has its turn already, or asks for one itself.
    public var isQueued = false
    /// Where it runs, after every `cd` before it.
    public var folder: String?

    public func text(_ lang: Lang) -> String {
        let vi = lang == .vi
        var s = what
        switch note {
        case .loadsLibrary: s += vi ? " (nạp thư viện nặng)" : " (loads a heavy library)"
        case .builtBinary: s += vi ? " (bản dựng Swift)" : " (a Swift build product)"
        case .bigHeap: s += vi ? " (xin heap ≥ 3 GB)" : " (asks for a heap of 3 GB or more)"
        case nil: break
        }
        if let script { s += vi ? " (trong \(script))" : " (in \(script))" }
        return s
    }
}

/// Why something may run now that whoever sits at the machine would feel. Taken at its word, and written down.
public enum Leave: Sendable, Equatable {
    /// They said so: `HOG_ASKED="build it now, please"`, `--asked`.
    case asked(String)
    /// Nothing is built and no simulator starts this time, although hog sees that in the script: `HOG_NO_BUILD="only clears the films"`, `--no-build`. Not for a build that the line itself names.
    case noBuild(String)

    /// From a variable. `nil` = that is none of them, or says nothing.
    init?(variable name: String, _ value: String) {
        // The name first: every variable of every script comes by here, and some hold megabytes.
        guard let isAsked = Self.variables[name], Self.says(value) else { return nil }
        self = isAsked ? .asked(value) : .noBuild(value)
    }

    /// hog's own, and those of a wrapper around it, `./hub heavy`. `LAST_ASKED="2026-01-01 10:00"` is a script's own business.
    private static let variables = ["HOG_ASKED": true, "HUB_ASKED": true, "HOG_NO_BUILD": false, "HUB_NO_BUILD": false]

    public static func from(_ environment: [String: String]) -> Leave? { first(environment.sorted { $0.key < $1.key }.compactMap { Leave(variable: $0.key, $0.value) }) }

    /// More than a word: `yes` says nothing. Nor do the gap in hog's own example (`"<what they said>"`) and a variable that hog does not know.
    public static func says(_ s: String) -> Bool { unsaid.replace(s) { _ in " " }.split(whereSeparator: \.isWhitespace).count > 1 }
    private static let unsaid = Rx(#"<[^<>\n]{1,200}>|\$\{?\w+\}?"#)
    /// The variable is one of those, and says nothing: whoever set it wants to hear that, not the same refusal once more.
    static func mumbles(_ name: String, _ value: String) -> Bool { variables[name] != nil && !says(value) }

    public var isAsked: Bool { if case .asked = self { true } else { false } }

    /// Of all that was said: that they asked goes before anything else, because they hear of it; else what was said first.
    public static func first(_ said: [Leave]) -> Leave? { said.first(where: \.isAsked) ?? said.first }

    static let askedNote = "asked: "
    var words: String { switch self { case .asked(let s), .noBuild(let s): s } }
    public var flag: [String] { switch self { case .asked(let s): ["--asked", s]; case .noBuild(let s): ["--no-build", s] } }
    var variable: String { switch self { case .asked: "HOG_ASKED"; case .noBuild: "HOG_NO_BUILD" } }
    /// For the log. What was said may name anything.
    var note: String {
        let what = switch self { case .asked: Self.askedNote; case .noBuild: "no build: " }
        return what + Privacy.scrubArgs(words.split(whereSeparator: \.isWhitespace).map(String.init))
    }
}

/// Finds the heavy commands in a shell line that do **not** go through the queue yet.
///
/// It leans towards finding too much: a false hit costs a turn, a miss can cost the machine. People and assistants rarely type
/// `deno run x.ts`: the folder is in a variable, the work is in a script that takes file names as arguments, and the script is often
/// written by the very line that runs it. So scripts are read, variables and arguments followed, and files that are about to be
/// written are seen (`ShellWalk`).
public struct HeavyScan: Sendable {
    public var tools: HeavyTools
    public var home: String
    /// The text of a file, `nil` when it cannot or should not be read.
    var readFile: @Sendable (String) -> String?
    /// What runs right now and is not the caller's (`RunningPrograms`). Asked only for a line that stops something by a pattern.
    var running: @Sendable () -> [Everybody.Program] = { [] }
    /// The session that asks: `$PPID` in its shell.
    var session: @Sendable () -> Int32? = { nil }

    static let maxFileBytes = 400_000

    public init(tools: HeavyTools, home: String = NSHomeDirectory()) {
        self.init(tools: tools, home: home, readFile: Self.fromDisk)
        running = { RunningPrograms.now().others }
        session = { RunningPrograms.session(above: getpid()) }
    }

    init(tools: HeavyTools, home: String, readFile: @escaping @Sendable (String) -> String?) {
        self.tools = tools; self.home = home; self.readFile = readFile
    }

    @Sendable static func fromDisk(_ path: String) -> String? {
        var st = stat()
        guard stat(path, &st) == 0, st.st_mode & S_IFMT == S_IFREG, st.st_size <= maxFileBytes,
              let data = try? DataSource.read(URL(fileURLWithPath: path)), !data.prefix(512).contains(0) else { return nil }
        return String(decoding: data, as: UTF8.self)
    }

    /// Everything the gate wants to know about a line, from one walk through it.
    struct Findings {
        var hits: [HeavyHit] = []
        /// Why it has to be refused.
        var kills: [KillRules.Reason] = []
        /// Numbers given to `kill`.
        var stopped: [Int32] = []
        /// What would be felt at the machine and is not among `hits`: it is in the queue already, or in a package script that counts by its name.
        var disturbing: [HeavyHit] = []
        /// What its caller leaves for when nobody is there (`--when-away`), whatever it is.
        var later: String?
        /// Said in front of another command of the line: one that asks for its turn itself would not hear of it.
        var unheard: Leave?
        /// The variable that was to say why it may run now, and does not (`HOG_ASKED=yes`).
        var mumbled: String?
        /// It says that nothing is built this time (`HOG_NO_BUILD`), and the line itself names what builds.
        var contradictsItself = false
        /// What the person at the machine said, in the line itself: that goes for all of it, also for what hog does not see in there.
        var asked: Leave?

        /// What whoever sits at the machine would feel, and nobody has said why it may run now. A simulator that is on already does not start.
        func felt(_ simulatorIsOn: () -> Bool) -> [HeavyHit] {
            let all = (hits + disturbing).filter { $0.disturbs && $0.leave == nil }
            return all.contains { $0.family == "ios-simulator" } && simulatorIsOn() ? all.filter { $0.family != "ios-simulator" } : all
        }

        var leave: Leave? { asked ?? .first((hits + disturbing).filter(\.disturbs).compactMap(\.leave)) }
    }

    func look(at command: String, cwd: String) -> Findings { OwnStack.run { walked(command, cwd) } }

    private func walked(_ command: String, _ cwd: String) -> Findings {
        let walk = ShellWalk(self)
        var sh = ShellWalk.Shell(cwd: cwd, vars: ["HOME": .init(words: [home]), "USER": .init(words: [ShellText.base(home)]), "LOGNAME": .init(words: [ShellText.base(home)])], args: [])
        if command.contains("PPID"), let session = session() { sh.set("PPID", .init(words: [String(session)])) }
        Everybody.within(ms: 400, running: running) { _ = walk.text(command, &sh) }
        return Findings(hits: walk.hits.reduce(into: []) { if !$0.contains($1) { $0.append($1) } }, kills: walk.kills.reduce(into: []) { if !$0.contains($1) { $0.append($1) } }, stopped: walk.stopped, disturbing: walk.disturbing, later: walk.later, unheard: walk.unheard, mumbled: walk.mumbled, contradictsItself: walk.contradictsItself, asked: walk.asked)
    }

    public func hits(in command: String, cwd: String) -> [HeavyHit] { look(at: command, cwd: cwd).hits }

    // MARK: - What the words in front of a program mean

    static let keywords: Set<String> = ["if", "then", "else", "elif", "do", "while", "until", "{", "(", "!", "exec", "command", "builtin", "noglob", "nocorrect", "coproc"]

    /// Programs that run the command after them: their flags that take a value, how many words of their own follow, and the word that
    /// has to come first (`poetry run`, not `poetry add`).
    struct Wrapper: Sendable {
        var flags: Set<String> = []
        var skip = 0
        var word: String?
        /// With one of these nothing runs: it only says where the program is.
        var asks: Set<String> = []
    }

    static let wrappers: [String: Wrapper] = [
        "env": Wrapper(flags: ["-u", "-C", "-P"]), "nice": Wrapper(flags: ["-n"]), "nohup": Wrapper(), "sudo": Wrapper(flags: ["-u", "-g", "-h", "-p", "-C", "-D", "-R", "-T", "-U"]),
        "caffeinate": Wrapper(flags: ["-t", "-w"]), "timeout": Wrapper(flags: ["-s", "-k"], skip: 1), "gtimeout": Wrapper(flags: ["-s", "-k"], skip: 1),
        "lockf": Wrapper(flags: ["-t"], skip: 1), "taskpolicy": Wrapper(flags: ["-c", "-d", "-g", "-m", "-t", "-l"]), "xargs": Wrapper(flags: ["-n", "-P", "-I", "-J", "-L", "-R", "-S", "-E", "-s", "-d"]),
        "corepack": Wrapper(), "xcrun": Wrapper(flags: ["--sdk", "--toolchain", "-sdk"], asks: ["--find", "-find", "-f"]), "arch": Wrapper(), "time": Wrapper(flags: ["-o", "-f"]), "gtime": Wrapper(flags: ["-o", "-f"]),
        "stdbuf": Wrapper(flags: ["-i", "-o", "-e"]), "setsid": Wrapper(),
        "poetry": Wrapper(flags: ["-C", "-P", "--directory", "--project"], word: "run"), "pipenv": Wrapper(word: "run"), "bundle": Wrapper(word: "exec"),
        "uv": Wrapper(flags: ["-p", "--python", "--with", "--extra", "--group", "--project", "--directory", "--env-file"], word: "run"),
        "conda": Wrapper(flags: ["-n", "--name", "-p", "--prefix"], word: "run"),
    ]
    static let shells: Set<String> = ["bash", "sh", "zsh", "dash"]
    static let runners: Set<String> = ["yarn", "npm", "pnpm", "bun", "npx", "bunx", "pnpx"]
    static let info: Set<String> = ["--version", "-v", "-V", "--help", "-h", "--init", "--showConfig", "--listTests", "--clearCache", "--print-config", "--stdin", "--status", "--stop"]

    static func isDigits(_ s: String) -> Bool { !s.isEmpty && s.unicodeScalars.allSatisfy { ("0"..."9").contains($0) } }

    /// Where the real program is: after assignments, keywords and programs that only wrap another.
    static func program(_ t: [String]) -> Int {
        var i = 0
        while true {
            while i < t.count, keywords.contains(t[i]) || ShellText.assignment(t[i]) != nil { i += 1 }
            guard i < t.count, let w = wrappers[ShellText.base(t[i])] else { return i }
            let start = i
            func flags() { while i < t.count, t[i].hasPrefix("-") { i += w.flags.contains(t[i]) ? 2 : 1 } }
            i += 1
            flags()
            if !w.asks.isEmpty, t[start..<min(i, t.count)].contains(where: w.asks.contains) { return t.count }
            if let word = w.word {
                guard i < t.count, t[i] == word else { return start }
                i += 1
                flags()
            }
            i += w.skip
        }
    }

    // MARK: - Already in the queue

    /// The command inside `hog run …`, so every other check looks at what will run and not at the wrapper. Another tool that shares
    /// the queue is recognised by its shape: `<tool> heavy [the same flags] <command>`.
    /// `nil` = not a call to the queue; empty = one that runs nothing (`hog queue`, a flag it does not know).
    public static func queued(_ words: [String]) -> String? { queued(words) { _, _ in } }

    /// `flag` hears every flag of the wrapper, and its value when it takes one.
    static func queued(_ words: [String], flag: (String, String?) -> Void) -> String? {
        var i = program(words)
        guard i < words.count else { return nil }
        if ShellText.base(words[i]) == "node" || shells.contains(ShellText.base(words[i])) { i += 1 }
        guard i + 1 < words.count else { return nil }
        let isHog = ShellText.base(words[i]) == "hog"
        if isHog, ["queue", "gate", "enter"].contains(words[i + 1]) { return "" }
        guard words[i + 1] == "heavy" || (isHog && words[i + 1] == "run") else { return nil }
        guard let command = RunFlags.command(after: Array(words[(i + 2)...]), each: flag) else { return "" }
        return command.count == 1 ? command[0] : command.map(ShellText.quote).joined(separator: " ")
    }

    /// What its caller leaves for when nobody is at the machine.
    static let laterFlag = "--when-away"
    static func saysLater(_ s: String) -> Bool { s.utf8.count >= laterFlag.utf8.count && s.contains(laterFlag) }
    static func saysLater(_ words: [String]?) -> Bool { words?.contains(where: saysLater) ?? false }

    /// `hog enter --for $$ …`
    static func entersQueue(_ words: [String]) -> Bool {
        let i = program(words)
        return i + 1 < words.count && ShellText.base(words[i]) == "hog" && words[i + 1] == "enter" && words.contains("--for")
    }

    // MARK: - Small questions

    private static let heap = Rx(#"max[-_]old[-_]space[-_]size=(\d+)"#)

    static func isBigHeap(_ options: String) -> Bool { heap.groups(options)?[1].flatMap { Int($0) }.map { $0 >= 3000 } ?? false }

    /// `NODE_OPTIONS=--max-old-space-size=8192 x`: said for this very command, whatever it is; said before (`export`), for node and the
    /// runners of packages.
    static func asksForBigHeap(_ prog: String, _ words: [String], _ env: [String: String], exported: String?) -> Bool {
        guard !words.contains(where: { info.contains($0) }) else { return false }
        if let own = env["NODE_OPTIONS"] { return isBigHeap(own) }
        return (prog == "node" || runners.contains(prog)) && exported.map(isBigHeap) ?? false
    }
}

// MARK: - Is this command heavy?

extension ShellWalk {
    private static let runnerWords: Set<String> = ["run", "run-script", "exec", "dlx", "x", "workspaces", "foreach"]
    private static let runnerValueFlags: Set<String> = ["-C", "--dir", "--cwd", "--prefix", "--filter", "-F", "--workspace", "-p", "--package"]
    /// Said without `run`, these are commands of the runner itself and not scripts of the project; so is `ci`, but not to `yarn`. `npm`
    /// takes no script without `run`, but for a few.
    private static let runnerOwn: Set<String> = ["install", "i", "add", "remove", "up", "update", "upgrade", "link", "pack", "publish", "why", "audit", "config", "init", "create", "outdated", "list",
                                                 "info", "cache", "version", "import", "rebuild", "dedupe", "node", "set", "plugin", "constraints", "patch", "store", "prune", "fetch", "root", "bin"]
    private static let npmShort: Set<String> = ["test", "start", "stop", "restart"]

    private static let scriptEndings = [".sh", ".bash", ".zsh"]
    private static let shebang = Rx(#"^#![^\n]*\b(ba|z|da|k)?sh\b"#)
    private static let swiftProduct = Rx(#"/\.build/.*(debug|release)/"#)
    private static let codeFile = Rx(#"\.(m|c)?[jt]sx?$|\.py$|(^|/)\.?bin/[A-Za-z0-9_.-]+$"#)
    private static let jsFile = Rx(#"\.[mc]?[jt]sx?$"#)
    private static let python = Rx(#"^python[\d.]*$"#)
    private static let imports = Rx(#"(?:from|import)\s*\(?\s*['"](?:file://)?(\.{0,2}/[^'"]+)['"]"#)
    private static let installed = Rx(#"/(node_modules|\.?bin)/"#)
    /// The script puts its own work in the queue: it starts itself again, or runs what it was given, through it.
    private static let queuesItself = Rx(#"(?:\bheavy\b|\bhog\b["'}]?\s+run\b|\bHOG\}?["']?\s+run\b)[^\n]*(\$0|\$\{?BASH_SOURCE|\$@)"#)
    private static let fileExtension = Rx(#"\.[A-Za-z0-9_]+$"#)
    /// Named like a source file, but it only says how to run.
    private static let settings = Rx(#"(?i)\.(json|xml|toml|ini|cfg|ya?ml|lock)$|\.config\.|setup\."#)
    /// Programs that come with the machine are not scripts of a project.
    private static let systemFolders = ["/bin/", "/sbin/", "/usr/", "/opt/homebrew/", "/System/", "/Library/", "/Applications/"]

    private static func withoutEnding(_ name: String) -> String {
        for end in [".cjs", ".mjs", ".js"] where name.hasSuffix(end) { return String(name.dropLast(end.count)) }
        return name
    }

    private func heavy(_ family: String, _ what: String, _ sh: Shell, _ extent: HeavyHit.Extent? = .all, _ note: HeavyHit.Note? = nil) {
        add(HeavyHit(family: family, what: what, note: note, extent: extent), sh)
    }

    private static let lightName = Rx(#"^[A-Z]+_LIGHT$"#)

    /// One program with its arguments, everything around it taken off.
    func inspect(_ all: [ShellArg], _ env: [String: String], _ stdin: ShellStream, _ sh: inout Shell) {
        // `HOG_LIGHT="why"`, or the same for another tool: `<NAME>_LIGHT`. The reason has to be a sentence.
        let light = env.first { Self.lightName.test($0.key) && $0.value.count >= 8 }?.value
        believing(light) { judge(all, stdin, &sh) }
    }

    private func judge(_ all: [ShellArg], _ stdin: ShellStream, _ sh: inout Shell) {
        guard let head = all.first?.text, sh.nest <= Self.maxNest else { return }
        sh.nest += 1
        defer { sh.nest -= 1 }
        let prog = Self.withoutEnding(ShellText.base(head)), rest = Array(all.dropFirst()), args = rest.map(\.text)

        if prog == "." || prog == "source" {
            sh.depth += 1
            defer { sh.depth -= 1 }
            return script(args.first, &sh, isLibrary: true)
        }
        if HeavyScan.shells.contains(prog) { return apart { shell(prog, rest, stdin, sh) } }
        if Self.scriptEndings.contains(where: { head.hasSuffix($0) }) {
            var inner = sh.inside(args: rest, name: head)
            return script(head, &inner)
        }
        if head.contains("/.build/"), Self.swiftProduct.test(head) { return heavy("swift", prog, sh, .all, .builtBinary) }

        if let known = scan.tools.programs[prog] {
            for m in known { if let inner = m.program.inside(rest) { return container(m, prog, inner, sh) } }
            let counted = known.filter { $0.counts(args) }
            for m in counted {
                let what = Self.label(prog, m.program.withoutValues(args)), stays = scan.tools.families[m.family]?.stays == true
                add(HeavyHit(family: m.family, stays: stays, what: what, extent: stays ? .all : Self.extent(m.program, args), disturbs: m.disturbs(args)), sh)
            }
            // `node --test` belongs to a family, every other `node` is looked at below.
            guard prog == "node", counted.isEmpty else { return }
        }
        if HeavyScan.runners.contains(prog) { return runner(prog, rest, &sh) }
        if ["make", "just", "task"].contains(prog) {
            for (i, a) in args.enumerated() where !a.hasPrefix("-") && !a.contains("=") && !(i > 0 && ["-C", "-f"].contains(args[i - 1])) {
                if let f = scan.tools.family(ofScript: a) { return heavy(f, "\(prog) \(a)", sh) }
            }
            return
        }
        if prog == "node" || prog == "deno" || prog.hasPrefix("python") && Self.python.test(prog) { return interpreter(prog, rest, stdin, &sh) }
        // `./run-all`: a script may have no ending.
        if head.contains("/"), !Self.systemFolders.contains(where: head.hasPrefix), let text = read(ShellText.resolve(sh.cwd, head, home: scan.home), sh), Self.shebang.test(text) {
            var inner = sh.inside(args: rest, name: head)
            script(head, &inner)
        }
    }

    private static let shellWords: Set<String> = ["-debug", "-debugger", "-dump-po-strings", "-dump-strings", "-help", "-init-file", "-login", "-noediting", "-noprofile", "-norc", "-posix", "-pretty-print", "-protected", "-rcfile",
                                                  "-restricted", "-verbose", "-version", "-wordexp"]

    /// `bash x.sh a b`, `bash -c '…'`, `bash <<E`.
    private func shell(_ prog: String, _ args: [ShellArg], _ stdin: ShellStream, _ sh: Shell) {
        // On macOS `sh` is bash.
        var k = 0, isLine = false, readsInput = false, takesWords = prog == "bash" || prog == "sh"
        while k < args.count, args[k].text.hasPrefix("-") || args[k].text.hasPrefix("+") {
            let flag = args[k].text
            k += 1
            if flag == "-n" { return }  // only checks the syntax
            if flag == "-" || flag == "--" { break }
            // In front of the first letter bash takes `-norc` for `--norc`; behind it these are letters too.
            if flag.hasPrefix("--") || takesWords && Self.shellWords.contains(flag) {
                if flag.hasSuffix("-rcfile") || flag.hasSuffix("-init-file") { k += 1 }
                continue
            }
            takesWords = false
            // Letters stand together, `-ce '…'`, `-oeu pipefail`. For each `o` the name of an option is the next word; the line is what stands behind all the flags. Of `-$opts` nobody knows what it says. Only in zsh
            // the name sticks to its letter, `-oshwordsplit`, and `O` is an option like any other.
            var letters = flag.dropFirst().allSatisfy { $0.isASCII && $0.isLetter } ? flag.dropFirst() : ""
            if prog == "zsh", let o = letters.firstIndex(of: "o"), o != letters.indices.last { letters = letters[..<o] }
            if flag.hasPrefix("-") { (isLine, readsInput) = (isLine || letters.contains("c"), readsInput || letters.contains("s")) }
            k += letters.count { $0 == "o" || $0 == "O" && prog != "zsh" }
        }
        if isLine {
            var inner = sh.inside(args: Array(args.dropFirst(k + 2)), name: args.dropFirst(k + 1).first?.text)
            if k < args.count { runs(args[k].pids); text(args[k].text, &inner) }
            return
        }
        // `bash -s -- a`, `bash /dev/stdin a`: the rest is given to what it reads.
        guard !readsInput, k < args.count, args[k].text != "/dev/stdin" else {
            var inner = sh.inside(args: Array(args.dropFirst(readsInput ? k : k + 1)), name: nil)
            runs(stdin.pids)
            text(stdin.text ?? "", &inner)
            return
        }
        var inner = sh.inside(args: Array(args.dropFirst(k + 1)), name: args[k].text)
        script(args[k].text, &inner)
    }

    /// `docker exec app yarn build`: the container runs already, so nothing is refused, but the work is as heavy as anywhere. The memory
    /// is the virtual machine's: hog sees none of it, and learns nothing from it.
    private func container(_ m: HeavyTools.Match, _ prog: String, _ inner: [ShellArg], _ sh: Shell) {
        let walk = ShellWalk(scan)
        var there = sh.inside(args: [], name: nil)
        (there.elsewhere, there.queued) = (true, false)
        walk.call(inner, in: &there)
        if let first = walk.hits.first(where: { !$0.stays }) { heavy(m.family, "\(prog) … \(first.what)", sh, nil) }
    }

    private static func label(_ prog: String, _ args: [String]) -> String {
        let word = args.first { a in !HeavyScan.isDigits(a) && (a.unicodeScalars.first.map { $0.isASCII && ($0.properties.isAlphabetic || $0.properties.numericType != nil || "_@./".unicodeScalars.contains($0)) } ?? false) }
        guard let word, word.count < 60 else { return prog }
        return "\(prog) \(word)"
    }

    /// `files` only for a handful of files named one by one; anything hog is not sure about counts as more.
    private static func extent(_ p: HeavyFamily.Program?, _ args: [String]) -> HeavyHit.Extent {
        guard let p, p.namesFiles == true || p.wholeTree == true else { return .all }
        var files = 0, others = 0
        for raw in p.targets(args) {
            // `tests/test_a.py::test_one`
            let a = raw.range(of: "::").map { String(raw[..<$0.lowerBound]) } ?? raw
            if a.contains("*") || a.allSatisfy({ "./".contains($0) }) { return .all }
            if settings.test(a) || HeavyScan.isDigits(a) || p.first?.contains(a) == true { continue }
            if !a.hasPrefix("$"), fileExtension.test(a) { files += 1 } else { others += 1 }
        }
        return others > 0 || files > 10 ? .part : files > 0 ? .files : .all
    }

    // MARK: Package scripts

    private func runner(_ prog: String, _ args: [ShellArg], _ sh: inout Shell) {
        var k = 0, folder = sh.cwd, workspace: String?, said: Set<String> = []
        while k < args.count {
            let a = args[k].text, parts = a.hasPrefix("--") ? a.split(separator: "=", maxSplits: 1).map(String.init) : [a]
            if Self.runnerValueFlags.contains(parts[0]) || a == "workspace" || (prog == "npm" && a == "-w") {
                if parts.count == 1 { k += 1 }
                let value = parts.count > 1 ? parts[1] : k < args.count ? args[k].text : ""
                switch parts[0] {
                case "-C", "--dir", "--cwd", "--prefix": folder = ShellText.resolve(folder, value, home: scan.home)
                case "-p", "--package": break
                default: workspace = value
                }
            } else if !a.hasPrefix("-") {
                guard Self.runnerWords.contains(a) else { break }
                said.insert(a)
            }
            k += 1
        }
        guard k < args.count, !args[k].text.isEmpty else { return }
        let sub = args[k].text, rest = Array(args.dropFirst(k + 1))
        if !prog.hasSuffix("x"), said.isDisjoint(with: ["exec", "dlx", "x"]) {
            let named = said.contains("run") || said.contains("run-script") || (prog == "npm" ? Self.npmShort.contains(sub) : !Self.runnerOwn.contains(sub) && (sub != "ci" || prog == "yarn"))
            let short = prog == "npm" && ["t", "tst"].contains(sub)
            if packageScript("\(prog) \(sub)", short ? "test" : sub, rest, folder, workspace, sh, exists: named || short) { return }
        }
        if prog == "bun", Self.jsFile.test(sub) { return interpreter("node", Array(args.dropFirst(k)), .unknown, &sh) }
        // `jest@29` → `jest`, `@scope/tool@1` → `@scope/tool`.
        var tool = args[k]
        if let at = sub.lastIndex(of: "@"), at != sub.startIndex, !sub[at...].contains("/") { tool.text = String(sub[..<at]) }
        // `yarn supabase stop --all` starts the program; `yarn shutdown` is a script that hog did not find.
        if prog.hasSuffix("x") || !said.isDisjoint(with: ["exec", "dlx", "x"]) || KillRules.manyTools.contains(tool.text) { refuse(KillRules.reasons(tool.text, rest, .unknown)) }
        judge([tool] + rest, .unknown, &sh)
    }

    /// A script of the project by its name, or else by what `package.json` says it does. False = neither.
    private func packageScript(_ what: String, _ name: String, _ args: [ShellArg], _ folder: String, _ workspace: String?, _ sh: Shell, exists: Bool) -> Bool {
        // Its name says that it is heavy; what it does is still read, for what whoever sits at the machine would feel (`build:ios`).
        let family = scan.tools.family(ofScript: name), extra = args.map(\.text).filter { $0 != "--" }
        if let family {
            let program = scan.tools.families[family]?.programs?.first { $0.namesFiles == true || $0.wholeTree == true }
            heavy(family, what, sh, program == nil ? .all : Self.extent(program, extra))
        }
        guard exists, let package = package(folder, workspace, sh), let line = package.scripts[name] else { return family != nil }
        var inner = sh.inside(args: [], name: nil)
        (inner.cwd, inner.counted) = (package.folder, inner.counted || family != nil)
        naming("package.json") {
            for before in [package.scripts["pre" + name], ([line] + extra.map(ShellText.quote)).joined(separator: " "), package.scripts["post" + name]].compactMap({ $0 }) { apart { text(before, &inner) } }
        }
        return true
    }

    /// The nearest `package.json` above a folder; for a workspace, its own when it is where most projects keep them.
    private func package(_ folder: String, _ workspace: String?, _ sh: Shell) -> (folder: String, scripts: [String: String])? {
        guard !sh.elsewhere, !folder.contains("$") else { return nil }
        if let workspace, !workspace.contains("$") {
            for place in [workspace, "packages/" + ShellText.base(workspace), "apps/" + ShellText.base(workspace)] {
                let own = ShellText.resolve(folder, place, home: scan.home)
                if let scripts = scripts(in: own, sh) { return (own, scripts) }
            }
        }
        var at = folder
        while true {
            if let scripts = scripts(in: at, sh) { return (at, scripts) }
            guard at.count > 1 else { return nil }
            at = (at as NSString).deletingLastPathComponent
        }
    }

    private func scripts(in folder: String, _ sh: Shell) -> [String: String]? {
        let path = (folder == "/" ? "" : folder) + "/package.json"
        if let known = packages[path] { return known }
        guard let text = read(path, sh), let object = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any] else { return nil }
        let scripts = (object["scripts"] as? [String: Any] ?? [:]).compactMapValues { $0 as? String }
        packages[path] = scripts
        return scripts
    }

    // MARK: node, deno, python

    /// Heavy when they run a heavy tool, ask for a big heap, or the file they run loads a heavy library.
    private func interpreter(_ prog: String, _ all: [ShellArg], _ stdin: ShellStream, _ sh: inout Shell) {
        let args = all.map(\.text), isPython = prog.hasPrefix("python"), signatures = isPython ? scan.tools.python : scan.tools.js
        func loads(_ text: String) -> String? { signatures.first { $0.pattern.test(text) }?.family }
        if HeavyScan.isBigHeap(args.joined(separator: " ")) { return heavy("js-in-memory", prog, sh, .all, .bigHeap) }
        if isPython, args.first == "-m" {
            let module = args.count > 1 ? args[1] : "", top = module.split(separator: ".").first.map(String.init) ?? ""
            if let f = scan.tools.pythonModules[top] { heavy(f, "python -m \(module)", sh, Self.extent(scan.tools.programs[top]?.first?.program, Array(args.dropFirst(2)))) }
            return
        }
        let at = args.firstIndex { !$0.hasPrefix("-") && Self.codeFile.test($0) }
        if prog == "node", let r = args[..<(at ?? args.count)].firstIndex(where: { $0 == "--run" || $0.hasPrefix("--run=") }) {
            let own = args[r].split(separator: "=", maxSplits: 1).dropFirst().first.map(String.init), rest = all.dropFirst(own == nil ? r + 2 : r + 1)
            if let name = own ?? args.dropFirst(r + 1).first { _ = packageScript("node --run \(name)", name, Array(rest), sh.cwd, nil, sh, exists: true) }
            return
        }
        // Flags after the file belong to the file (`node …/tsc -p .`), not to node.
        if prog != "deno", let code = args[..<(at ?? args.count)].firstIndex(where: { ["-e", "-c", "-p", "--eval"].contains($0) }) {
            if let f = loads(code + 1 < args.count ? args[code + 1] : "") { heavy(f, prog, sh, .files, .loadsLibrary) }
            return
        }
        if prog == "deno" {
            switch args.first {
            case "test", "bench":
                let files = args.dropFirst().filter { !$0.hasPrefix("-") && Self.jsFile.test($0) }
                guard Self.namesOnlyFiles(args.dropFirst()) else { return heavy("deno", "deno \(args[0])", sh, files.isEmpty ? .all : .files) }
                // Named one by one they are read, like a script for `deno run`: most of them need a tenth of a gigabyte, and those with a database in memory four.
                for path in files.map({ ShellText.resolve(sh.cwd, $0, home: scan.home) }) {
                    if let f = loadsHeavy(path, signatures, sh, hops: 3) { return heavy(f, "deno \(args[0]) \(ShellText.base(path))", sh, .files, .loadsLibrary) }
                    if read(path, sh) == nil { return heavy("deno", "deno \(args[0])", sh, .files) }
                }
                return
            case "task":
                if args.count > 1, scan.tools.family(ofScript: args[1]) != nil { heavy("deno", "deno task \(args[1])", sh) }
                return
            case "run": break
            default: if !Self.jsFile.test(args.first { !$0.hasPrefix("-") } ?? "") { return }  // check, fmt, lint, eval…
            }
        }
        guard let at else {
            if let text = stdin.text, let f = loads(text) { return heavy(f, prog, sh, .files, .loadsLibrary) }
            if prog == "deno", stdin.text == nil, args.count > 1 { heavy("deno", "deno run", sh, .files) }
            return
        }
        let file = args[at]
        if prog == "node", Self.installed.test("/" + file), let tool = tool(in: file) { return judge([ShellArg(text: tool)] + all.dropFirst(at + 1), .unknown, &sh) }
        let path = ShellText.resolve(sh.cwd, file, home: scan.home)
        if let f = loadsHeavy(path, signatures, sh, hops: isPython ? 0 : 3) { return heavy(f, "\(prog) \(ShellText.base(file))", sh, .files, .loadsLibrary) }
        // A deno script nobody can read is taken for heavy: it is mostly used to run a database in memory.
        if prog == "deno", read(path, sh) == nil { heavy("deno", "deno run \(ShellText.base(file))", sh, .files) }
    }

    /// `deno test --config deno.json a_test.ts b_test.ts`: files and nothing else, no folder and no pattern. A word after a flag that hog does not know may be its value or a folder: then it is not sure.
    private static func namesOnlyFiles(_ args: ArraySlice<String>) -> Bool {
        var files = 0, before = ""
        for a in args {
            defer { before = a }
            if a == "--" { break }  // what follows is for the tests
            if a.hasPrefix("--watch") { return false }  // stays open
            if a.hasPrefix("-") || denoValueFlags.contains(before) { continue }
            guard jsFile.test(a), !a.contains(where: { "*?{[$".contains($0) }) else { return false }
            files += 1
        }
        return files > 0
    }
    private static let denoValueFlags: Set<String> = ["-c", "--config", "--import-map", "--lock", "--cert", "--filter", "--reporter", "--junit-path", "--ext", "--location", "--seed"]

    /// `node_modules/typescript/bin/tsc` → `tsc`; a file with a name like `run` or `cli.js` goes by its package: `…/eas-cli/bin/run`, `…/@expo/cli/build/bin/cli`.
    private func tool(in file: String) -> String? {
        let parts = file.split(separator: "/").map(String.init), own = Self.withoutEnding(parts.last ?? "")
        if scan.tools.programs[own] != nil { return own }
        guard let n = parts.lastIndex(of: "node_modules"), n + 2 < parts.count else { return nil }
        let package = parts[n + 1] == "@expo" ? "expo" : parts[n + 1]
        return scan.tools.programs[package] != nil ? package : nil
    }

    /// What is about to be written by this very line comes before what is on disk.
    private func read(_ path: String, _ sh: Shell) -> String? { files[path] ?? (sh.elsewhere ? nil : onDisk(path)?.text) }

    /// Does the file, or one it imports from this machine up to `hops` steps away, load a heavy library?
    private func loadsHeavy(_ path: String, _ signatures: [(family: String, pattern: Rx)], _ sh: Shell, hops: Int) -> String? {
        // Files import each other in circles: once is enough, unless it is reached with more steps left.
        guard searched[path, default: -1] < hops, searched.count < Self.maxSearched else { return nil }
        searched[path] = hops
        guard let text = read(path, sh) else { return nil }
        if let s = signatures.first(where: { $0.pattern.test(text) }) { searched[path] = nil; return s.family }
        guard hops > 0 else { return nil }
        let folder = (path as NSString).deletingLastPathComponent
        for m in Self.imports.all(text).prefix(30) {
            if let next = m[1], let f = loadsHeavy(ShellText.resolve(folder, next, home: scan.home), signatures, sh, hops: hops - 1) { searched[path] = nil; return f }
        }
        return nil
    }

    // MARK: Scripts

    /// Goes through a script. `source` hands in the running shell itself (what the script sets is used later), `bash x.sh` one of its own.
    private func script(_ path: String?, _ sh: inout Shell, isLibrary: Bool = false) {
        guard let path, !path.contains("$") else { return }
        let file = ShellText.resolve(sh.cwd, path, home: scan.home), outer = sh.queued
        runs(file: file)
        guard let line = read(file, sh) else { return }
        let own = queueing[file] ?? Self.queuesItself.test(line)
        queueing[file] = own
        sh.queued = outer || own
        naming(ShellText.base(path), isInstaller: isInstaller(file, line)) {
            if isLibrary { text(line, &sh, path: file, isLibrary: true) } else { apart { text(line, &sh, path: file) } }
        }
        sh.queued = outer
    }
}

/// The flags `hog run` and its relatives take, only to find where the command begins.
enum RunFlags {
    static let valued: Set<String> = ["--ram", "--name", "--wait", "--cancel", "--where", "--cap", "--for", "--lang", "--kind", "--asked", "--no-build", "--project"]
    static let plain: Set<String> = ["--urgent", "--yield", "--alone", "--calm", "--list", "--soft", "--quick", "--when-away"]

    /// `nil` = a flag nobody knows, or one that runs nothing. `each` is told every flag on the way, with its value when it takes one.
    static func command(after words: [String], each: (String, String?) -> Void = { _, _ in }) -> [String]? {
        var i = 0
        while i < words.count, words[i].hasPrefix("--") {
            if words[i] == "--" { return Array(words[(i + 1)...]) }
            let parts = words[i].split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false).map(String.init), flag = parts[0]
            each(flag, !valued.contains(flag) ? nil : parts.count > 1 ? parts[1] : i + 1 < words.count ? words[i + 1] : nil)
            if flag == "--list" || flag == "--cancel" { return nil }
            if valued.contains(flag) { i += words[i].contains("=") ? 1 : 2 } else if plain.contains(flag) { i += 1 } else { return nil }
        }
        return i < words.count ? Array(words[i...]) : nil
    }
}

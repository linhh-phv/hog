import Foundation

/// A heavy command found in a shell line.
public struct HeavyHit: Sendable, Equatable {
    public enum Note: Sendable, Equatable { case loadsLibrary, builtBinary, bigHeap }
    public var family: String
    /// It leaves something running after it ends (see `HeavyFamily.stays`).
    public var stays = false
    /// How a person would name it: `jest src/ui`, `yarn test`, `deno run a.ts`.
    public var what: String
    public var note: Note?
    /// The script it is in, when it is not in the line itself.
    public var script: String?
    /// Why the caller says it is light (`HOG_LIGHT="…"`).
    public var light: String?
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

/// Finds the heavy commands in a shell line that do **not** go through the queue yet.
///
/// It leans towards finding too much: a false hit costs a turn, a miss can cost the machine. People and assistants rarely type
/// `deno run x.ts`: the folder is in a variable, the work is in a script that takes file names as arguments, and the script is often
/// written by the very line that runs it. So scripts are read, variables and arguments followed, and files that are about to be
/// written are seen.
public struct HeavyScan: Sendable {
    public var tools: HeavyTools
    public var home: String
    /// The text of a file, `nil` when it cannot or should not be read.
    var readFile: @Sendable (String) -> String?

    static let maxFileBytes = 400_000

    public init(tools: HeavyTools, home: String = NSHomeDirectory()) { self.init(tools: tools, home: home, readFile: Self.fromDisk) }

    init(tools: HeavyTools, home: String, readFile: @escaping @Sendable (String) -> String?) {
        self.tools = tools; self.home = home; self.readFile = readFile
    }

    @Sendable static func fromDisk(_ path: String) -> String? {
        var st = stat()
        guard stat(path, &st) == 0, st.st_mode & S_IFMT == S_IFREG, st.st_size <= maxFileBytes,
              let data = try? DataSource.read(URL(fileURLWithPath: path)) else { return nil }
        return String(decoding: data, as: UTF8.self)
    }

    public func hits(in command: String, cwd: String) -> [HeavyHit] {
        var sh = Shell(cwd: cwd, vars: ["HOME": home], args: [], files: Files(), depth: 0)
        var out: [HeavyHit] = []
        for h in scan(command, &sh) where !out.contains(h) { out.append(h) }
        return out
    }

    // MARK: - What the shell knows at this point

    final class Files { var text: [String: String] = [:] }

    struct Shell {
        var cwd: String
        var vars: [String: String]
        var args: [String]
        /// Written by here-documents earlier in the same line.
        let files: Files
        var depth: Int

        /// A sub-shell (`$(…)`, `bash x.sh`) sees everything; what it changes stays inside.
        func inner(_ args: [String]? = nil) -> Shell { Shell(cwd: cwd, vars: vars, args: args ?? self.args, files: files, depth: depth + 1) }
    }

    static let keywords: Set<String> = ["if", "then", "else", "elif", "do", "while", "until", "{", "(", "!", "exec", "command", "builtin", "time"]
    /// Programs that run the command after them: their flags that take a value, and how many words of their own follow.
    static let wrappers: [String: (flags: Set<String>, skip: Int)] = [
        "env": (["-u", "-C", "-P"], 0), "nice": (["-n"], 0), "nohup": ([], 0), "sudo": (["-u", "-g"], 0), "caffeinate": (["-t", "-w"], 0),
        "timeout": (["-s", "-k"], 1), "gtimeout": (["-s", "-k"], 1), "lockf": (["-t"], 1), "taskpolicy": (["-c", "-d", "-g", "-m", "-t", "-l"], 0),
        "xargs": (["-n", "-P", "-I", "-L", "-s"], 0), "corepack": ([], 0), "xcrun": (["--sdk", "--toolchain", "-sdk"], 0), "arch": ([], 0),
    ]
    static let shells: Set<String> = ["bash", "sh", "zsh", "dash"]
    static let runners: Set<String> = ["yarn", "npm", "pnpm", "bun", "npx", "bunx", "pnpx"]
    static let runnerWords: Set<String> = ["run", "run-script", "exec", "dlx", "x", "workspaces", "foreach"]
    static let runnerValueFlags: Set<String> = ["-C", "--dir", "--cwd", "--prefix", "--filter", "-F", "--workspace", "-p", "--package"]
    static let info: Set<String> = ["--version", "-v", "-V", "--help", "-h", "--init", "--showConfig", "--listTests", "--clearCache", "--print-config", "--stdin", "--status", "--stop"]

    private static let assignment = Rx(#"^([A-Za-z_][A-Za-z0-9_]*)=([\s\S]*)$"#)
    private static let endsInBracket = Rx(#"[)({]$"#)
    private static let variable = Rx(#"\$\{([A-Za-z0-9_]+)\}|\$([A-Za-z0-9_]+)"#)
    private static let substitution = Rx(#"\$\(([^()]*)\)|`([^`]*)`"#)
    private static let closing = Rx(#"\)+(?=\s*(?:(?:\d*|&)(?:>>?|<)\s*\S+\s*)*$)"#)
    private static let redirect = Rx(#"^(\d*|&)(>>?|<)([\s\S]*)$"#)
    private static let mark = Rx(#"^<<HEREDOC(\d+)$"#)
    private static let shellFlagC = Rx(#"^-[a-z]*c$"#)
    private static let scriptFile = Rx(#"\.(ba|z)?sh$"#)
    private static let swiftProduct = Rx(#"/\.build/.*(debug|release)/"#)
    private static let codeFile = Rx(#"\.(m|c)?[jt]sx?$|\.py$|/bin/[A-Za-z0-9_]+$"#)
    private static let jsFile = Rx(#"\.[jt]sx?$"#)
    private static let heap = Rx(#"max[-_]old[-_]space[-_]size=(\d+)"#)
    private static let python = Rx(#"^python[\d.]*$"#)
    private static let imports = Rx(#"(?:from|import)\s*\(?\s*['"](?:file://)?(\.{0,2}/[^'"]+)['"]"#)
    /// The script puts its own work in the queue: it starts itself again, or runs what it was given, through it.
    private static let queuesItself = Rx(#"(?:\bheavy\b|\bhog\b["'}]?\s+run\b|\bHOG\}?["']?\s+run\b)[^\n]*(\$0|\$\{?BASH_SOURCE|\$@)"#)
    /// `HOG_LIGHT="why"`, or the same for another tool: `<NAME>_LIGHT`. The reason has to be a sentence.
    private static let light = Rx(#"^[A-Z]+_LIGHT=([\s\S]{8,})$"#)

    static func isDigits(_ s: String) -> Bool { !s.isEmpty && s.unicodeScalars.allSatisfy { ("0"..."9").contains($0) } }

    /// Where the real program is: after assignments, keywords, `case` labels, function names and programs that only wrap another.
    static func program(_ t: [String]) -> Int {
        var i = 0
        while true {
            while i < t.count, keywords.contains(t[i]) || assignment.test(t[i]) || endsInBracket.test(t[i]) { i += 1 }
            guard i < t.count, let w = wrappers[ShellText.base(t[i])] else { return i }
            i += 1
            while i < t.count, t[i].hasPrefix("-") { i += w.flags.contains(t[i]) ? 2 : 1 }
            i += w.skip
        }
    }

    // MARK: - Already in the queue

    /// The command inside `hog run …`, so every other check looks at what will run and not at the wrapper. Another tool that shares
    /// the queue is recognised by its shape: `<tool> heavy [the same flags] <command>`.
    /// `nil` = not a call to the queue; empty = one that runs nothing (`hog queue`, a flag it does not know).
    public static func queued(_ words: [String]) -> String? {
        var i = program(words)
        guard i < words.count else { return nil }
        if ShellText.base(words[i]) == "node" || shells.contains(ShellText.base(words[i])) { i += 1 }
        guard i + 1 < words.count else { return nil }
        let isHog = ShellText.base(words[i]) == "hog"
        if isHog, ["queue", "gate", "enter"].contains(words[i + 1]) { return "" }
        guard words[i + 1] == "heavy" || (isHog && words[i + 1] == "run") else { return nil }
        guard let command = RunFlags.command(after: Array(words[(i + 2)...])) else { return "" }
        return command.count == 1 ? command[0] : command.map(ShellText.quote).joined(separator: " ")
    }

    /// `hog enter --for $$ …`
    static func entersQueue(_ words: [String]) -> Bool {
        let i = program(words)
        return i + 1 < words.count && ShellText.base(words[i]) == "hog" && words[i + 1] == "enter" && words.contains("--for")
    }

    // MARK: - Reading a line

    private func expand(_ word: String, _ sh: Shell) -> [String] {
        if word == "$@" || word == "$*", !sh.args.isEmpty { return sh.args }
        guard word.contains("$") else { return [word] }
        return [Self.variable.replace(word) { g in
            let name = g[1] ?? g[2] ?? "", all = g[0] ?? ""
            if Self.isDigits(name) { return Int(name).flatMap { $0 >= 1 && $0 <= sh.args.count ? sh.args[$0 - 1] : nil } ?? all }
            return sh.vars[name] ?? all
        }]
    }

    /// `> file` and `<<HEREDOC<n>` are not arguments, but they say which file is about to be written, and with what.
    private func redirects(_ words: [String]) -> (args: [String], body: Int?, target: String?) {
        var args: [String] = [], body: Int?, target: String?, i = 0
        while i < words.count {
            if let m = Self.mark.groups(words[i]) {
                body = m[1].flatMap { Int($0) }
            } else if let m = Self.redirect.groups(words[i]) {
                var to = m[3] ?? ""
                if to.isEmpty { i += 1; to = i < words.count ? words[i] : "" }
                if m[2] != "<", (m[1] ?? "").isEmpty || m[1] == "1" { target = to }
            } else { args.append(words[i]) }
            i += 1
        }
        return (args, body, target)
    }

    private func scan(_ command: String, _ sh: inout Shell) -> [HeavyHit] {
        guard sh.depth <= 4 else { return [] }
        let (text, bodies) = ShellText.liftHeredocs(command)
        var hits: [HeavyHit] = [], inside: [HeavyHit] = []
        // `$(…)` runs too; it is looked at on its own, then a mark takes its place so its words are not taken for arguments.
        let here = sh
        let flat = !text.contains("$(") && !text.contains("`") ? text : Self.substitution.replace(text) { g in
            var inner = here.inner()
            inside += scan(g[1] ?? g[2] ?? "", &inner)
            return "$_"
        }
        for segment in ShellText.segments(flat) {
            var bare = segment.drop { $0.isWhitespace || $0 == "(" || $0 == "{" }
            if bare.first == "#" && segment.drop(while: \.isWhitespace).first == "#" { continue }
            // The brackets of a sub-shell: `(cd x && yarn lint) 2>&1`.
            if bare.contains(")") {
                var first = true
                bare = Self.closing.replace(String(bare)) { g in defer { first = false }; return first ? "" : g[0] ?? "" }[...]
            }
            for words in ShellText.words(String(bare)).split(separator: "&", omittingEmptySubsequences: true) {
                // From here on this shell has its turn, and so does all it starts.
                if Self.entersQueue(Array(words)) { return hits }
                hits += one(Array(words), bodies, &sh)
            }
        }
        return inside + hits
    }

    /// One command: first what it does to the shell (`cd`, assignments, files), then whether it is heavy.
    private func one(_ raw: [String], _ bodies: [String], _ sh: inout Shell) -> [HeavyHit] {
        let (t, body, target) = redirects(raw)
        let start = ["export", "local", "readonly", "declare"].contains(t.first ?? "") ? 1 : 0
        let i = start + Self.program(Array(t.dropFirst(start)))
        guard i < t.count else {
            for x in t {
                guard let m = Self.assignment.groups(x), let name = m[1], let value = m[2] else { continue }
                if value.hasPrefix("(") { sh.vars[name] = nil } else { sh.vars[name] = expand(value, sh).joined(separator: " ") }
            }
            return []
        }
        let words = t[i...].flatMap { expand($0, sh) }
        if Self.queued(words) != nil { return [] }
        let text = body.flatMap { $0 < bodies.count ? bodies[$0] : nil }
        if words.first == "cd" {
            if words.count > 1, words[1] != "-" { sh.cwd = ShellText.resolve(sh.cwd, words[1], home: home) }
            return []
        }
        if let target, let text { sh.files.text[ShellText.resolve(sh.cwd, expand(target, sh).joined(separator: " "), home: home)] = text }
        let light = t[..<i].lazy.compactMap { Self.light.groups($0)?[1] }.first
        return inspect(words, &sh, stdin: text).map { h in
            var h = h
            if let light { h.light = light }
            h.folder = h.folder ?? sh.cwd
            return h
        }
    }

    private func heavy(_ family: String, _ what: String, _ note: HeavyHit.Note? = nil) -> [HeavyHit] { [HeavyHit(family: family, what: what, note: note)] }

    private func inspect(_ t: [String], _ sh: inout Shell, stdin: String?) -> [HeavyHit] {
        guard let head = t.first else { return [] }
        var prog = ShellText.base(head)
        for end in [".cjs", ".mjs", ".js"] where prog.hasSuffix(end) { prog = String(prog.dropLast(end.count)); break }
        let args = Array(t.dropFirst())

        if prog == "." || prog == "source" { return script(args.first, &sh) }
        if Self.shells.contains(prog) {
            if args.first == "-n" { return [] }  // only checks the syntax
            if let c = args.firstIndex(where: { Self.shellFlagC.test($0) }) {
                var inner = sh.inner(Array(args.dropFirst(c + 3)))
                return scan(c + 1 < args.count ? args[c + 1] : "", &inner)
            }
            guard let k = args.firstIndex(where: { !$0.hasPrefix("-") }) else {
                var inner = sh.inner()
                return scan(stdin ?? "", &inner)
            }
            var inner = sh.inner(Array(args.dropFirst(k + 1)))
            return script(args[k], &inner)
        }
        if prog == "eval" {
            var inner = sh.inner()
            return scan(args.joined(separator: " "), &inner)
        }
        if Self.scriptFile.test(head) {
            var inner = sh.inner(args)
            return script(head, &inner)
        }
        if Self.swiftProduct.test(head) { return heavy("swift", prog, .builtBinary) }

        if let m = tools.programs[prog] {
            guard counts(m, args) else { return [] }
            if tools.families[m.family]?.stays == true { return [HeavyHit(family: m.family, stays: true, what: Self.label(prog, args))] }
            return heavy(m.family, Self.label(prog, args))
        }
        if Self.runners.contains(prog) { return runner(prog, args, &sh) }
        if ["make", "just", "task"].contains(prog) {
            for (i, a) in args.enumerated() where !a.hasPrefix("-") && !a.contains("=") && !(i > 0 && ["-C", "-f"].contains(args[i - 1])) {
                if let f = tools.family(ofScript: a) { return heavy(f, "\(prog) \(a)") }
            }
            return []
        }
        if prog == "uv", args.first == "run" { return inspect(args.dropFirst().filter { !$0.hasPrefix("-") }, &sh, stdin: stdin) }
        // `perl -e 'alarm shift; exec @ARGV' 600 yarn jest`, `perl limit.pl 600 …`: macOS has no `timeout`, so this is how it is done.
        if prog == "perl" {
            guard let n = args.firstIndex(where: Self.isDigits) else { return [] }
            return inspect(Array(args.dropFirst(n + 1)), &sh, stdin: stdin)
        }
        if prog == "node" || prog == "deno" || Self.python.test(prog) { return interpreter(prog, args, &sh, stdin: stdin) }
        return []
    }

    /// Does this call count, by the family's rules?
    private func counts(_ m: HeavyTools.Match, _ args: [String]) -> Bool {
        let p = m.program
        if let words = p.first { return words.contains(args.first { !$0.hasPrefix("-") } ?? "") }
        if let with = p.with { return args.contains { with.contains($0) } }
        if let pattern = m.args { return pattern.test(args.joined(separator: " ")) }
        if let unless = p.unless { return !args.contains { unless.contains($0) } }
        if args.contains(where: { Self.info.contains($0) }) { return false }
        guard p.wholeTree == true else { return true }
        let valued = Set(p.valueFlags ?? [])
        let targets = args.enumerated().filter { i, a in !a.hasPrefix("-") && !(i > 0 && valued.contains(args[i - 1])) }.map(\.element)
        return targets.isEmpty || targets.contains { $0.contains("*") || !($0.hasPrefix("$") || Self.hasExtension($0)) }
    }

    private static let fileExtension = Rx(#"\.[A-Za-z0-9_]+$"#)
    private static func hasExtension(_ s: String) -> Bool { fileExtension.test(s) }

    private func runner(_ prog: String, _ args: [String], _ sh: inout Shell) -> [HeavyHit] {
        var k = 0
        while k < args.count {
            if Self.runnerValueFlags.contains(args[k]) || args[k] == "workspace" { k += 1 } else if !args[k].hasPrefix("-"), !Self.runnerWords.contains(args[k]) { break }
            k += 1
        }
        guard k < args.count, !args[k].isEmpty else { return [] }
        let sub = args[k]
        if !prog.hasSuffix("x") {
            if let f = tools.family(ofScript: sub) { return heavy(f, "\(prog) \(sub)") }
            if prog == "npm", ["t", "tst"].contains(sub) { return heavy(tools.family(ofScript: "test") ?? "script", "npm \(sub)") }
        }
        // `jest@29` → `jest`, `@scope/tool@1` → `@scope/tool`.
        var name = sub
        if let at = sub.lastIndex(of: "@"), at != sub.startIndex, !sub[at...].contains("/") { name = String(sub[..<at]) }
        return inspect([name] + args.dropFirst(k + 1), &sh, stdin: nil)
    }

    private static func label(_ prog: String, _ args: [String]) -> String {
        let word = args.first { a in !isDigits(a) && (a.unicodeScalars.first.map { $0.isASCII && ($0.properties.isAlphabetic || $0.properties.numericType != nil || "_@./".unicodeScalars.contains($0)) } ?? false) }
        guard let word, word.count < 60 else { return prog }
        return "\(prog) \(word)"
    }

    /// node, deno, python: heavy when they run a heavy tool, ask for a big heap, or the file they run loads a heavy library.
    private func interpreter(_ prog: String, _ args: [String], _ sh: inout Shell, stdin: String?) -> [HeavyHit] {
        let isPython = prog.hasPrefix("python"), signatures = isPython ? tools.python : tools.js
        func loads(_ text: String) -> String? { signatures.first { $0.pattern.test(text) }?.family }
        if let mb = Self.heap.groups(args.joined(separator: " "))?[1].flatMap({ Int($0) }), mb >= 3000 { return heavy("js-in-memory", prog, .bigHeap) }
        if isPython, args.first == "-m" {
            let module = args.count > 1 ? args[1] : "", top = module.split(separator: ".").first.map(String.init) ?? ""
            return tools.pythonModules[top].map { heavy($0, "python -m \(module)") } ?? []
        }
        let at = args.firstIndex { !$0.hasPrefix("-") && Self.codeFile.test($0) }
        // Flags after the file belong to the file (`node …/tsc -p .`), not to node.
        if prog != "deno", let code = args[..<(at ?? args.count)].firstIndex(where: { ["-e", "-c", "-p", "--eval"].contains($0) }) {
            return loads(code + 1 < args.count ? args[code + 1] : "").map { heavy($0, prog, .loadsLibrary) } ?? []
        }
        if prog == "deno" {
            switch args.first {
            case "test", "bench": return heavy("deno", "deno \(args[0])")
            case "task": return args.count > 1 && tools.family(ofScript: args[1]) != nil ? heavy("deno", "deno task \(args[1])") : []
            case "run": break
            default: if !Self.jsFile.test(args.first { !$0.hasPrefix("-") } ?? "") { return [] }  // check, fmt, lint, eval…
            }
        }
        guard let at else {
            if let stdin, let f = loads(stdin) { return heavy(f, prog, .loadsLibrary) }
            return prog == "deno" && stdin == nil && args.count > 1 ? heavy("deno", "deno run") : []
        }
        let file = args[at]
        var tool = ShellText.base(file)
        for end in [".cjs", ".mjs", ".js"] where tool.hasSuffix(end) { tool = String(tool.dropLast(end.count)); break }
        if file.contains("/expo/bin/cli") { tool = "expo" }
        if prog == "node", Self.installed.test("/" + file), tools.programs[tool] != nil { return inspect([tool] + args.dropFirst(at + 1), &sh, stdin: nil) }
        let path = ShellText.resolve(sh.cwd, file, home: home)
        if let f = loadsHeavy(path, signatures, sh, hops: isPython ? 0 : 3) { return heavy(f, "\(prog) \(ShellText.base(file))", .loadsLibrary) }
        // A deno script nobody can read is taken for heavy: it is mostly used to run a database in memory.
        return prog == "deno" && read(path, sh) == nil ? heavy("deno", "deno run \(ShellText.base(file))") : []
    }

    private static let installed = Rx(#"/(node_modules|\.?bin)/"#)

    /// What is about to be written by this very line comes before what is on disk.
    private func read(_ path: String, _ sh: Shell) -> String? { sh.files.text[path] ?? readFile(path) }

    /// Does the file, or one it imports from this machine up to `hops` steps away, load a heavy library?
    private func loadsHeavy(_ path: String, _ signatures: [(family: String, pattern: Rx)], _ sh: Shell, hops: Int) -> String? {
        guard let text = read(path, sh) else { return nil }
        if let s = signatures.first(where: { $0.pattern.test(text) }) { return s.family }
        guard hops > 0 else { return nil }
        let folder = (path as NSString).deletingLastPathComponent
        for m in Self.imports.all(text).prefix(30) {
            if let next = m[1], let f = loadsHeavy(ShellText.resolve(folder, next, home: home), signatures, sh, hops: hops - 1) { return f }
        }
        return nil
    }

    /// The heavy commands inside a script. `source` hands in the running shell itself (what the script sets is used later),
    /// `bash x.sh` a sub-shell.
    private func script(_ path: String?, _ sh: inout Shell) -> [HeavyHit] {
        guard let path, !path.contains("$"), let text = read(ShellText.resolve(sh.cwd, path, home: home), sh), !Self.queuesItself.test(text) else { return [] }
        let name = ShellText.base(path)
        return scan(text, &sh).map { h in
            var h = h
            h.script = name
            return h
        }
    }
}

/// The flags `hog run` and its relatives take, only to find where the command begins.
enum RunFlags {
    static let valued: Set<String> = ["--ram", "--name", "--wait", "--cancel", "--where", "--cap", "--for", "--lang", "--kind"]
    static let plain: Set<String> = ["--urgent", "--yield", "--alone", "--list", "--soft"]

    /// `nil` = a flag nobody knows, or one that runs nothing.
    static func command(after words: [String]) -> [String]? {
        var i = 0
        while i < words.count, words[i].hasPrefix("--") {
            if words[i] == "--" { return Array(words[(i + 1)...]) }
            let flag = words[i].split(separator: "=", maxSplits: 1).first.map(String.init) ?? words[i]
            if flag == "--list" || flag == "--cancel" { return nil }
            if valued.contains(flag) { i += words[i].contains("=") ? 1 : 2 } else if plain.contains(flag) { i += 1 } else { return nil }
        }
        return i < words.count ? Array(words[i...]) : nil
    }
}

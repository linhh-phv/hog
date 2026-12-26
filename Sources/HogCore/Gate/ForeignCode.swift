import Foundation

/// Code in another language that a command hands to its program: `python3 -c`, `node -e`, `osascript -e`, a here-document. Read only as far as it takes to tell what it starts from text that speaks of it, such as
/// a script that writes another one. It is read from end to end, texts and comments told from code. Where that does not come out even — a quote is left over, as after a pattern of Perl with a quote in it — every
/// place that looks like a call counts.
struct ForeignCode {
    enum Language { case python, js, perl, ruby, apple }

    struct Starts: Equatable {
        /// Lines for a shell; a program and its arguments are one too.
        var lines: [String] = []
        /// `os.kill(-1, 9)`: every process of the user.
        var killsAll = false
        /// `process.kill(123)`: these numbers. `os.killpg(123, 9)`, `process.kill(-123)`: all of these groups.
        var killed: [Int32] = [], groups: [Int32] = []
        /// `os.killpg(os.getpgid(123), 9)`: the group that this one is in.
        var groupsOf: [Int32] = []
        /// `os.kill(int(p), 15)`: one that only the code knows, may be from a list it has asked for.
        var killsFound = false
        /// `os.kill(int(open("x.pid").read()), 9)`.
        var killsRead = false
    }

    let text: String
    let language: Language

    /// `nil`: the program is none of these, or its code is in a file.
    init?(_ prog: String, _ args: [String], stdin: String?) {
        switch prog {
        case "node", "bun", "deno": language = .js
        case "perl": language = .perl
        case "ruby": language = .ruby
        case "osascript": language = args.contains { $0.lowercased() == "javascript" } ? .js : .apple
        default:
            guard prog.hasPrefix("python") else { return nil }
            language = .python
        }
        let known = Self.letters[prog.hasPrefix("python") ? "python" : prog], (code, file) = known.map { Self.given(args, $0) } ?? Self.given(toJavaScript: args, prog)
        guard let all = code.isEmpty ? (file == nil || file == "-" ? stdin : nil) : code.joined(separator: "\n") else { return nil }
        text = all
    }

    /// The flags of a program whose letters stand together, `-lne '…'`.
    private struct Letters: Sendable {
        /// Behind it comes the code: stuck to it, or as the next word.
        var code: Set<Character>
        /// The same, with something else.
        var valued: Set<Character> = []
        /// Only what is stuck to it belongs to it, `-i.bak`, `-Mstrict`. So does what stands behind a colon, `-d:X`.
        var holds: Set<Character> = []
        /// A long one that takes the next word.
        var long: Set<String> = []
    }
    private static let letters: [String: Letters] = [
        "python": Letters(code: ["c"], valued: ["W", "X"], long: ["--check-hash-based-pycs"]), "osascript": Letters(code: ["e"], valued: ["l", "s"]),
        "perl": Letters(code: ["e", "E"], valued: ["I"], holds: ["C", "D", "F", "M", "V", "i", "m", "x"]),
        "ruby": Letters(code: ["e"], valued: ["C", "E", "I", "X", "r"], holds: ["F", "K", "i", "x"], long: ["--backtrace-limit", "--disable", "--enable", "--encoding", "--external-encoding", "--internal-encoding"]),
    ]

    /// The code among the arguments, and the file: the first word that is no flag, or `-`. Whatever stands behind that one is given to it, `tool -c …`.
    private static func given(_ args: [String], _ known: Letters) -> (code: [String], file: String?) {
        let isPython = known.code.contains("c")
        var code: [String] = [], k = 0
        while k < args.count {
            let a = args[k]
            k += 1
            if a == "--" { return (code, k < args.count ? args[k] : nil) }
            guard a.hasPrefix("-"), a != "-" else { return (code, a) }
            if a.hasPrefix("--") {
                if known.long.contains(a) { k += 1 }
                continue
            }
            var rest = a.dropFirst()
            while let c = rest.popFirst(), c != ":", !known.holds.contains(c) {
                // `-m json.tool`: the rest is for that.
                if isPython, c == "m" { return (code, "-m") }
                guard known.code.contains(c) || known.valued.contains(c) else { continue }
                if rest.isEmpty { k += 1 }
                if known.code.contains(c), !rest.isEmpty || k <= args.count { code.append(rest.isEmpty ? args[k - 1] : String(rest)) }
                if isPython, c == "c" { return (code, nil) }
                break
            }
        }
        return (code, nil)
    }

    /// The same for `node`, `bun` and `deno`. Their flags are long ones, and hundreds: hog does not know of each whether it takes a word.
    private static func given(toJavaScript args: [String], _ prog: String) -> (code: [String], file: String?) {
        var code: [String] = [], first: String?, isAfterFlag = false, runs = false, k = 0
        while k < args.count {
            let a = args[k]
            k += 1
            if prog != "deno", let flag = ["--eval=", "--print="].first(where: a.hasPrefix) {
                code.append(String(a.dropFirst(flag.count)))
            } else if prog == "deno" ? a == "eval" && !runs : announceCode.contains(a) {
                // `-p -e …`: the first one only says to print it. `deno eval --ext=ts …`.
                if prog == "deno" { while k < args.count, args[k].hasPrefix("-") { k += args[k] == "--ext" ? 2 : 1 } }
                guard k < args.count, !announceCode.contains(args[k]) else { continue }
                code.append(args[k])
                k += 1
            } else if takeWord.contains(a) {
                k += 1
                isAfterFlag = false
                continue
            } else if prog != "node", a == "run", first == nil {
                runs = true
                continue
            } else if a == "-" || !a.hasPrefix("-") {
                first = first ?? a
                // Behind a flag it may be what that one takes, `--title x -e …`. Then it is no file with code, and code may still come.
                guard isAfterFlag, a != "-", code.isEmpty, !script.test(a) else { break }
                isAfterFlag = false
                continue
            }
            isAfterFlag = a.hasPrefix("-") && !a.contains("=") && !takeNothing.contains(a)
        }
        return (code, first)
    }

    private static let announceCode: Set<String> = ["-e", "-p", "-pe", "--eval", "--print"]
    private static let takeWord: Set<String> = ["-r", "--require", "--import", "--loader", "-l", "-C", "--conditions", "--env-file", "--input-type"]
    private static let takeNothing: Set<String> = [
        "--inspect", "--inspect-brk", "--inspect-wait", "--trace-warnings", "--trace-deprecation", "--trace-uncaught", "--no-warnings", "--no-deprecation", "--throw-deprecation", "--watch", "--test", "--check", "-c", "-i", "--interactive",
        "--expose-gc", "--enable-source-maps", "--preserve-symlinks", "--experimental-strip-types", "--experimental-transform-types", "--experimental-vm-modules", "--hot", "--smol", "--bun", "-b", "-A", "--allow-all", "-q", "--quiet",
        "--allow-read", "--allow-write", "--allow-net", "--allow-env", "--allow-run", "--allow-ffi", "--allow-sys", "--cached-only", "--no-check", "--no-lock", "--unstable",
    ]
    /// A file with code: what follows are its own flags.
    private static let script = Rx(#"\.(js|mjs|cjs|ts|mts)$"#)

    // MARK: - What it starts

    private static let python: Set<String> = ["system", "popen", "run", "call", "Popen", "check_output", "check_call", "getoutput", "getstatusoutput", "create_subprocess_shell", "create_subprocess_exec", "spawn", "spawnl", "spawnlp", "spawnv", "spawnvp",
                                              "posix_spawn", "posix_spawnp", "execl", "execlp", "execv", "execve", "execvp", "execvpe", "sh", "shell", "bash"]
    private static let js: Set<String> = ["exec", "execSync", "execFile", "execFileSync", "spawn", "spawnSync", "run", "Command", "execa", "execaSync", "execaCommand", "execaCommandSync", "doShellScript", "$", "sh", "shell", "bash"]
    private static let perl: Set<String> = ["system", "exec", "qx", "open"]
    private static let ruby: Set<String> = ["system", "exec", "spawn", "popen", "popen2", "popen2e", "popen3", "capture2", "capture2e", "capture3"]
    /// `do shell script "…"`, `do script "…"`.
    private static let apple: Set<String> = ["script"]

    private var names: Set<String> {
        switch language {
        case .python: Self.python
        case .js: Self.js
        case .perl: Self.perl
        case .ruby: Self.ruby
        case .apple: Self.apple
        }
    }

    /// A call needs no parentheses there, a text may go on over several lines, and a backtick is a command.
    private var isLikePerl: Bool { language == .perl || language == .ruby }

    func starts() -> Starts {
        let s = Array(text.utf8), names = names
        var found = Starts(), read = Tokens(reader: Reader(s, language))
        let constants = read.constants(language), own = read.declared(among: names, language)
        var room = 300_000
        go(through: &read, names, own, constants, &room, &found)
        guard read.reader.isSure, !read.reader.isDoubtful else { return guess(s, names) }
        // What a text puts together: `${execSync("…")}`.
        for gap in read.reader.gaps {
            var inside = Tokens(gap, language)
            go(through: &inside, names, own, constants, &room, &found)
        }
        return found
    }

    /// `own`: functions of the code itself. What such a one does with a text it is given nobody knows from its name, so only a text that stands right there counts.
    private func go(through read: inout Tokens, _ names: Set<String>, _ own: Set<String>, _ constants: [String: [Constant]], _ room: inout Int, _ found: inout Starts) {
        var k = 0
        while let t = read[k] {
            if case .word(let name) = t, Self.kills.contains(name) || names.contains(name) {
                // `subprocess.run(c)` is still that one, whatever else is called `run`.
                let isOwn = own.contains(name) && (k == 0 || read[k - 1] != .mark(Mark.dot) || k > 1 && [.word("self"), .word("this")].contains(read[k - 2]))
                look(name, &read, k, isOwn ? [:] : constants, &room, &found)
            }
            k += 1
        }
    }

    /// What stands in quotes, and the patterns of `/…/`.
    func texts() -> [String] {
        var reader = Reader(Array(text.utf8), language), out: [String] = []
        while let t = reader.next(), out.count < 200 { if case .text(let s) = t { out.append(s) } }
        return out
    }

    /// The code without its texts, but for those that stand behind one of these words: `application "Safari"`. From where a text has no end, all of it as it stands.
    func bare(keeping: Set<String>) -> String {
        let s = Array(text.utf8)
        var reader = Reader(s, language), out = "", last = ""
        while let t = reader.next() {
            switch t {
            case .word(let w): (out, last) = (out + w + " ", w.lowercased())
            case .text(let s): out += keeping.contains(last) ? "\"" + s.replacingOccurrences(of: "\"", with: "") + "\" " : "\"\" "
            case .mark(let c):
                out += String(UnicodeScalar(c)) + (c == Mark.line ? "" : " ")
                if c != Mark.parenthesis { last = "" }
            case .pattern: last = ""
            }
        }
        return reader.isSure ? out : out + String(decoding: s[reader.i...], as: UTF8.self)
    }

    /// Every place with one of the names, read from there on. No place reads far, and all of them together only so much: the session waits.
    private func guess(_ s: [UInt8], _ names: Set<String>) -> Starts {
        var found = Starts(), k = 0, left = 4_000_000, room = 0
        func look(from at: Int) -> Int {
            let far = min(s.count, at + 20_000)
            var read = Tokens(reader: Reader(s, language, from: at, to: far))
            if case .word(let name)? = read[0] { self.look(name, &read, 0, [:], &room, &found) }
            // A text without an end was looked for up to there.
            left -= (read.reader.isSure ? read.reader.i : far) - at
            return read.reader.i
        }
        while k < s.count, left > 0 {
            let c = s[k]
            if Reader.isLetter(c, language) {
                let start = k
                while k < s.count, Reader.isLetter(s[k], language) { k += 1 }
                // `$system` is a variable.
                guard k - start < 30, start == 0 || !Mark.sigils.contains(s[start - 1]) else { continue }
                let name = String(decoding: s[start..<k], as: UTF8.self)
                if Self.kills.contains(name) || names.contains(name) { _ = look(from: start) }
            } else if isLikePerl, c == Mark.tick || c == Mark.percent && k + 1 < s.count && s[k + 1] == UInt8(ascii: "x") {
                k = max(k + 1, look(from: k))
            } else {
                k += 1
            }
        }
        return found
    }

    private static let kills: Set<String> = ["kill", "killpg"]

    /// Not from a list that the code asks for, which is only to look at then: what it has started itself, `os.kill(p.pid, 9)`, when it starts something that has a number like that; and a number that a file, the caller or a setting has
    /// given it. Also by way of a name, `pid = p.pid`, `for q in mine:`.
    private func isKnownToIt(_ who: [Token], _ read: inout Tokens, _ steps: Int = 4) -> Bool {
        if zip(who, who.dropFirst()).contains(where: { $0 == .mark(Mark.dot) && $1 == .word("pid") }), startsOne { return true }
        for case .word(let w) in who {
            if Self.files.contains(w) { facts.readsFile = true; return true }
            if Self.gives.contains(w) { return true }
        }
        // `int(q)`, `-q`, `+q`: the names in it that are neither called nor part of something.
        let names = who.indices.compactMap { k -> String? in
            guard case .word(let w) = who[k], Int32(w) == nil, !Self.apart.contains(w), k == 0 || who[k - 1] != .mark(Mark.dot), k + 1 == who.count || who[k + 1] != .mark(Mark.parenthesis) else { return nil }
            return w
        }
        return steps > 0 && !names.isEmpty && names.allSatisfy { isKnown($0, &read, steps) }
    }

    private func isKnown(_ name: String, _ read: inout Tokens, _ steps: Int) -> Bool {
        if let said = facts.known[name] { return said }
        // Nobody names that many, and one that stands for itself is not known.
        guard facts.known.count < 60 else { return false }
        facts.known[name] = false
        let from = read.origins(of: name).filter { !Self.isNothing($0) }, said = !from.isEmpty && from.allSatisfy { isKnownToIt($0, &read, steps - 1) }
        facts.known[name] = said
        return said
    }
    /// `pids = []`, `pid = None`: it gets its value later.
    private static func isNothing(_ t: [Token]) -> Bool { t.isEmpty || t.allSatisfy { if case .mark(let c) = $0 { Mark.opening.contains(c) || Mark.closing.contains(c) } else { false } } || t.count == 1 && [.word("None"), .word("null"), .word("undefined"), .word("0")].contains(t[0]) }
    private static let files: Set<String> = ["open", "read_text", "readFileSync"], gives: Set<String> = ["argv", "ARGV", "environ", "getenv", "env", "ENV"]
    private static let apart: Set<String> = ["os", "process", "Process", "signal", "for", "in", "of", "if", "else", "not", "and", "or", "lambda", "new", "await", "const", "let", "var"]

    /// What has been found out about the code as a whole, once.
    private final class Facts: @unchecked Sendable { var startsOne: Bool?, readsFile = false, known: [String: Bool] = [:] }
    private let facts = Facts()
    private var startsOne: Bool {
        if let said = facts.startsOne { return said }
        let said = Self.startsSomething.test(text)
        facts.startsOne = said
        return said
    }
    private static let startsSomething = Rx(#"\b(?:Popen|Process|create_subprocess_(?:exec|shell)|spawn|fork|exec|execFile|Command)\s*\("#)

    private func look(_ name: String, _ read: inout Tokens, _ k: Int, _ constants: [String: [Constant]], _ room: inout Int, _ found: inout Starts) {
        if Self.kills.contains(name) {
            guard let given = read.given(from: k + 1, language, isLoose: isLikePerl) else { return }
            // Perl and Ruby name the signal first: `kill 9, -1`. A signal below 0 is Perl's way to say that these are groups.
            let who = isLikePerl ? Array(given.dropFirst()) : Array(given.prefix(1)), signal = isLikePerl ? given.first : given.dropFirst().first, dash = Token.mark(Mark.dash)
            if who.contains([dash, .word("1")]) { found.killsAll = true }
            // `child.kill()` is a child of its own, and signal 0 only asks whether somebody is there.
            let isOf: String? = if k > 1, read[k - 1] == .mark(Mark.dot), case .word(let w)? = read[k - 2] { w } else { nil }, isGroup: Bool = if case .text(let s)? = signal?.first { s.hasPrefix("-") } else { signal?.first == dash }
            guard isOf == nil ? isLikePerl || language == .python : ["os", "process", "Process"].contains(isOf), signal != [.word("0")] else { return }
            for one in who {
                let isBelow = one.count == 2 && one[0] == dash
                if case .word(let w)? = one.last, let n = Int32(w), one.count == 1 || isBelow {
                    guard n > 1 else { continue }
                    if isBelow || name == "killpg" || language == .perl && isGroup { found.groups.append(n) } else { found.killed.append(n) }
                } else if one.count == 1, case .text = one[0] { continue } else if let at = one.firstIndex(of: .word("getpgid")), at + 2 < one.count, case .word(let w) = one[at + 2], let n = Int32(w) {
                    found.groupsOf.append(n)
                } else if !found.killsFound {
                    if isKnownToIt(one, &read) { found.killsRead = facts.readsFile } else { found.killsFound = true }
                }
            }
            return
        }
        let before = k > 0 ? read[k - 1] : nil
        var constants = constants
        switch language {
        case .python where before == .word("def"), .js where before == .word("function"), .perl where before == .word("sub"): return
        // A pattern that is tried on a text.
        case .js where name == "exec" && before == .mark(Mark.dot) && k > 1 && read[k - 2] == .pattern: return
        // `child_process.exec(c)` starts something, `pattern.exec(s)` and `statement.run(s)` do not, and which of them it is only the name in front can say.
        case .js where (name == "exec" || name == "run") && before == .mark(Mark.dot):
            let isOther: Bool = switch k > 1 ? read[k - 2] : nil {
            case .word(let w)?: !["cp", "child_process", "childProcess", "child"].contains(w)
            case .mark(Mark.closing[0])?: k < 3 || ![.text("child_process"), .text("node:child_process")].contains(read[k - 3])
            default: true
            }
            if isOther { constants = [:] }
        case .js where name == "$":
            if case .text(let line)? = read[k + 1] { found.lines.append(line) }
            return
        case .apple where before != nil && before != .word("shell") && before != .word("do"): return
        default: break
        }
        guard let given = read.given(from: k + 1, language, isLoose: language == .apple || name == "open", constants) else { return }
        for one in filled(given, constants, &room) { if let line = name == "open" ? pipe(one) : line(one) { found.lines.append(line) } }
    }

    /// Perl: `open(P, "ps aux |")`, `open(P, "| sort")`.
    private func pipe(_ given: [[Token]]) -> String? {
        guard given.count == 2, !given[0].isEmpty, let what = text(of: given[1][...])?.trimmingCharacters(in: .whitespacesAndNewlines), what.count > 2 else { return nil }
        return (what.hasPrefix("|") ? String(what.dropFirst()) : what.hasSuffix("|") ? String(what.dropLast()) : nil)?.trimmingCharacters(in: .whitespaces)
    }

    /// A text or a list of texts that a name stands for.
    private struct Constant {
        var tokens: [Token]
        var size: Int
    }

    /// The arguments with what stands behind their names: once for every text that a name is given somewhere, whichever of them it has by then. Only a name that is all of the argument counts.
    private func filled(_ given: [[Token]], _ constants: [String: [Constant]], _ room: inout Int) -> [[[Token]]] {
        guard !constants.isEmpty else { return [given] }
        var values: [(at: Int, front: ArraySlice<Token>, all: [Constant])] = []
        for (n, a) in given.enumerated() {
            var k = keyword(a[...]) != nil ? 2 : 0
            if k < a.count, a[k] == .mark(Mark.star) { k += 1 }
            let start = k
            if language == .perl || language == .ruby, k < a.count, case .mark(let c) = a[k], Mark.sigils.contains(c) { k += 1 }
            guard k < a.count, case .word = a[k], let key = Self.key(a[k], k > start ? a[k - 1] : nil), let all = constants[key] else { continue }
            // `system $c or die`
            if k + 1 < a.count { guard language == .perl || language == .ruby, case .word(let w) = a[k + 1], Self.joins.contains(w) else { continue } }
            values.append((n, a[..<start], all))
        }
        guard room > 0, let most = values.map(\.all.count).max() else { return [given] }
        return (0..<min(most, 50)).map { i in
            var out = given
            for v in values {
                let one = v.all[min(i, v.all.count - 1)]
                room -= one.size + 16
                out[v.at] = v.front + one.tokens
            }
            return out
        }
    }

    /// `$c` and `@c` are two names in Perl.
    private static func key(_ word: Token, _ before: Token?) -> String? {
        guard case .word(let name) = word else { return nil }
        if case .mark(let c)? = before, Mark.sigils.contains(c), name.hasPrefix("$") { return String(UnicodeScalar(c)) + name }
        return name
    }
    /// What may follow a statement of Perl or Ruby.
    private static let joins: Set<String> = ["or", "and", "if", "unless", "while", "until", "for", "foreach", "rescue"]

    /// What only the running program knows.
    private static let unknown = "$value"

    /// The line a call comes to: the one it is given, or the program and its arguments one by one.
    private func line(_ given: [[Token]]) -> String? {
        var words: [String] = [], listed: [String] = [], program: String?
        for argument in given {
            var a = argument[...]
            if let name = keyword(a) {
                // Where it runs, with which environment: no part of the line.
                guard words.isEmpty, ["args", "cmd", "command"].contains(name) else { continue }
                a = a.dropFirst(2)
            }
            if language == .perl, words.isEmpty, a.first == .mark(Mark.brace), let end = a.firstIndex(of: .mark(Mark.closing[2])) {
                // `exec {"pkill"} "x", "-f"`: that is the program, whatever it is told that its name is.
                program = text(of: a[(a.startIndex + 1)..<end])
                a = a[(end + 1)...]
            }
            if a.first == .mark(Mark.brace) {
                // In Ruby that is the environment.
                if language == .js { words += list(inside: a) }
            } else if let list = list(a) {
                words += list
                // Alone it is all of the line, and the rest says how to run it.
                if words.count == list.count { break }
                listed += list
            } else {
                words.append(text(of: a) ?? Self.unknown)
            }
        }
        if let program { words = [program] + words.dropFirst() }
        words = Array(words.drop { $0 == Self.unknown })
        guard let first = words.first else { return nil }
        // `execvp("x", ["x", "-f"])`: the name once more.
        if words.count > 1, words[1] == first { words.remove(at: 1) }
        return program == nil && first.contains(where: \.isWhitespace) ? ([first] + listed).joined(separator: " ") : words.map { $0 == Self.unknown ? $0 : ShellText.quote($0) }.joined(separator: " ")
    }

    /// `cwd="/"`, `chdir: "/"`.
    private func keyword(_ a: ArraySlice<Token>) -> String? {
        let mark = language == .python ? Mark.equals : Mark.colon
        guard language == .python || language == .ruby, a.count > 2, case .word(let name) = a[a.startIndex], a[a.startIndex + 1] == .mark(mark), a[a.startIndex + 2] != .mark(mark) else { return nil }
        return name
    }

    /// `{ args: ["-f", "x"], cwd: "/" }`.
    private func list(inside object: ArraySlice<Token>) -> [String] {
        for k in object.indices.dropLast(2) where (object[k] == .word("args") || object[k] == .word("cmd")) && object[k + 1] == .mark(Mark.colon) {
            if let found = list(object[(k + 2)...]) { return found }
        }
        return []
    }

    /// `["pkill", "-f", name]`, also two of them with a `+` between.
    private func list(_ a: ArraySlice<Token>) -> [String]? {
        var k = a.startIndex + (a.first == .mark(Mark.star) ? 1 : 0), depth = 0, item = a[k..<k], out: [String] = []
        guard k < a.endIndex, a[k] == .mark(Mark.bracket) || language == .python && a[k] == .mark(Mark.parenthesis) else { return nil }
        func end() {
            if !item.isEmpty { out.append(text(of: item) ?? Self.unknown) }
            item = a[(k + 1)..<(k + 1)]
        }
        while k < a.endIndex {
            defer { k += 1 }
            if case .mark(let c) = a[k] {
                if Mark.opening.contains(c) {
                    depth += 1
                    if depth == 1 { item = a[(k + 1)..<(k + 1)]; continue }
                } else if Mark.closing.contains(c) {
                    depth -= 1
                    if depth == 0 { end(); continue }
                } else if depth == 1, c == Mark.comma {
                    end()
                    continue
                } else if depth == 0, c != Mark.plus { break }
            } else if depth == 0 { break }
            if depth > 0 { item = a[item.startIndex...k] }
        }
        return out
    }

    private static let gap = Rx(#"%(\(\w+\))?[sdr]\b"#), brace = Rx(#"\{[^{}]*\}"#)

    /// The text an argument comes to, with `$value` for what is put in between. Of several that are not put together, `"a" if x else "b"`, the first. `nil` = there is none in it.
    private func text(of a: ArraySlice<Token>) -> String? {
        let joint = language == .perl ? Mark.dot : language == .apple ? Mark.and : Mark.plus
        var out = "", hasText = false, joins = false, depth = 0
        loop: for k in a.indices {
            switch a[k] {
            case .text(let s):
                if hasText, !joins, k > a.startIndex, case .text = a[k - 1] {} else if hasText, !joins { break loop }
                (hasText, joins) = (true, false)
                let filled = s.contains("%") ? Self.gap.replace(s) { _ in Self.unknown } : s
                out += k + 2 < a.endIndex && a[k + 1] == .mark(Mark.dot) && a[k + 2] == .word("format") ? Self.brace.replace(filled) { _ in Self.unknown } : filled
            case .mark(let c):
                // The body of a function.
                if language == .js, c == Mark.brace || c == Mark.equals { break loop }
                if Mark.closing.contains(c) { depth -= 1 } else if Mark.opening.contains(c) {
                    if joins, depth == 0 { (out, joins) = (out + Self.unknown, false) }
                    depth += 1
                } else if c == joint, depth == 0 {
                    if out.isEmpty, !hasText { out = Self.unknown }
                    joins = true
                }
            case .word(let w):
                if ["lambda", "function", "async"].contains(w) { break loop }
                if joins, depth == 0 { (out, joins) = (out + Self.unknown, false) }
            case .pattern: break
            }
        }
        return hasText ? out : nil
    }

    // MARK: - Reading

    private enum Mark {
        static let quote = UInt8(ascii: "\""), single = UInt8(ascii: "'"), tick = UInt8(ascii: "`"), slash = UInt8(ascii: "/"), back = UInt8(ascii: "\\"), hash = UInt8(ascii: "#"), star = UInt8(ascii: "*"), line = UInt8(ascii: "\n")
        static let parenthesis = UInt8(ascii: "("), bracket = UInt8(ascii: "["), brace = UInt8(ascii: "{"), comma = UInt8(ascii: ","), semicolon = UInt8(ascii: ";"), equals = UInt8(ascii: "="), colon = UInt8(ascii: ":")
        static let plus = UInt8(ascii: "+"), dot = UInt8(ascii: "."), and = UInt8(ascii: "&"), dash = UInt8(ascii: "-"), percent = UInt8(ascii: "%"), dollar = UInt8(ascii: "$"), greater = UInt8(ascii: ">"), space = UInt8(ascii: " ")
        static let opening = Array("([{".utf8), closing = Array(")]}".utf8), sigils = Array("$@%".utf8)
    }

    private enum Token: Equatable {
        case word(String), text(String), mark(UInt8)
        /// `/…/`.
        case pattern
    }

    /// Read as far as somebody has asked, and no further than where it stops coming out even.
    private struct Tokens {
        var reader: Reader
        /// How much may still be looked at again as an argument: calls stand in calls.
        private var read: [Token] = [], left = 200_000

        init(reader: Reader) { self.reader = reader }
        /// Of what is read already.
        init(_ read: [Token], _ language: Language) { (reader, self.read) = (Reader([], language), read) }

        subscript(k: Int) -> Token? {
            mutating get {
                while read.count <= k {
                    guard let t = reader.next() else { return nil }
                    read.append(t)
                }
                return read[k]
            }
        }

        /// `c = "pkill -f node"`, `cmd = ["pkill", "-f", "node"]`: every text and every list of texts that a name is given, and nothing that has to be worked out. A name that anything adds to or takes from is none of
        /// them, wherever that stands: `cmd += ["--filter", x]` may be what makes it harmless.
        mutating func constants(_ language: Language) -> [String: [Constant]] {
            guard language != .apple else { return [:] }
            var out: [String: [Constant]] = [:], changed: Set<String> = [], open: [(mark: UInt8, of: String?)] = [], k = 0
            // The name in front of a mark, and the one that is given something that has to be worked out.
            var last: String?, worked: (name: String, depth: Int)?
            while let t = self[k] {
                k += 1
                switch t {
                case .mark(let c):
                    if Mark.opening.contains(c) { open.append((c, c == Mark.bracket ? last : nil)) } else if Mark.closing.contains(c) {
                        // `c[0] = "x"`, `$c[2] =~ s/…/…/`
                        if let name = open.popLast()?.of, isSet(k) || language == .perl && isMatched(k) { changed.insert(name) }
                    }
                    if let w = worked, open.count < w.depth || open.count == w.depth && (c == Mark.line || c == Mark.semicolon) { worked = nil }
                    last = nil
                case .text(let s):
                    // `c = f"{c} --filter x"`: what stands between the braces is not at hand here.
                    if let w = worked, s.contains(ForeignCode.unknown) { changed.insert(w.name) }
                    last = nil
                case .pattern: last = nil
                case .word(let word):
                    let before = k > 1 ? self[k - 2] : nil
                    last = nil
                    // Behind a dot it belongs to something; behind three of them it is all that is in a list, `c = [...c, x]`.
                    let isSpread = k > 3 && self[k - 3] == .mark(Mark.dot) && self[k - 4] == .mark(Mark.dot)
                    guard before != .mark(Mark.dot) || isSpread, let key = ForeignCode.key(t, before) else { continue }
                    // `$c[0]` is one of `@c`.
                    last = language == .perl && word.hasPrefix("$") ? "@" + word : key
                    if key == worked?.name || isChanged(k, language) { changed.insert(key) }
                    // Between parentheses it is the name of an argument, `f(c="…")`.
                    guard self[k] == .mark(Mark.equals), isSet(k), open.last == nil || open.last?.mark == Mark.brace else { continue }
                    guard let value = constant(from: k + 1, language, isList: language == .perl ? before == .mark(UInt8(ascii: "@")) : nil) else {
                        worked = (key, open.count)
                        continue
                    }
                    // `"$c --filter x"`, `"${c} --filter x"`
                    if language == .perl, value.tokens.contains(where: { if case .text(let s) = $0 { s.contains(word) || s.contains("${\(word.dropFirst())}") } else { false } }) { changed.insert(key) }
                    out[key, default: []].append(value)
                }
            }
            for name in changed { out[name] = nil }
            return out
        }

        /// Where a name gets its value, as it stands there. Not when it is what a function is given.
        mutating func origins(of name: String) -> [[Token]] {
            var out: [[Token]] = [], k = 0
            while let t = self[k], out.count < 20 {
                defer { k += 1 }
                guard t == .word(name), k == 0 || self[k - 1] != .mark(Mark.dot) else { continue }
                switch self[k + 1] {
                // `list.forEach(q => …)`: one of the list.
                case .mark(Mark.equals)? where self[k + 2] == .mark(Mark.greater):
                    if k > 3, self[k - 1] == .mark(Mark.parenthesis), self[k - 3] == .mark(Mark.dot), let list = self[k - 4], case .word = list { out.append([list]) }
                case .mark(Mark.equals)? where isSet(k + 1): out.append(statement(from: k + 2))
                case .mark(UInt8(ascii: "+"))? where self[k + 2] == .mark(Mark.equals): out.append(statement(from: k + 3))
                case .mark(Mark.dot)? where self[k + 3] == .mark(Mark.parenthesis):
                    if case .word(let adds)? = self[k + 2], ["append", "push", "add", "extend"].contains(adds) { out.append(statement(from: k + 4)) }
                default:
                    if let from = loop(k) { out.append(statement(from: from)) }
                }
            }
            return out
        }

        /// `for q in …`, `for n, q in …`, `for (const q of …)`: where it says of what.
        private mutating func loop(_ k: Int) -> Int? {
            guard (1...6).contains(where: { k >= $0 && self[k - $0] == .word("for") }) else { return nil }
            return (1...6).first { self[k + $0] == .word("in") || self[k + $0] == .word("of") }.map { k + $0 + 1 }
        }

        /// From there to where the statement, or the bracket it stands in, ends.
        private mutating func statement(from start: Int) -> [Token] {
            var out: [Token] = [], depth = 0, k = start
            while let t = self[k], out.count < 200 {
                if case .mark(let c) = t {
                    if Mark.opening.contains(c) { depth += 1 } else if Mark.closing.contains(c) { depth -= 1 }
                    if depth < 0 || depth == 0 && (c == Mark.line || c == Mark.semicolon || c == Mark.colon) { break }
                }
                out.append(t)
                k += 1
            }
            return out
        }

        /// Which of the names the code gives to a function of its own: `def run(c):`, `function run(c) {`, `const run = async (c) => …`. Not in Perl: `system(…)` stays what it is there, `sub system` or not.
        mutating func declared(among names: Set<String>, _ language: Language) -> Set<String> {
            guard language != .apple, language != .perl else { return [] }
            // For every parenthesis that is open: the name that a function with these arguments would have.
            var out: Set<String> = [], open: [String?] = [], start: (at: Int, name: String)?, k = 0
            while let t = self[k] {
                k += 1
                switch t {
                case .mark(Mark.parenthesis):
                    open.append(start?.at == k - 1 ? start?.name : nil)
                case .mark(Mark.closing[0]):
                    // `(c): void => …`
                    if let name = open.popLast() ?? nil, isArrow(k) || self[k] == .mark(Mark.colon) { out.insert(name) }
                case .word(let name) where names.contains(name):
                    let before = k > 1 ? self[k - 2] : nil
                    guard language == .js else {
                        if before == .word("def") { out.insert(name) }
                        continue
                    }
                    if before == .word("function") { out.insert(name) }
                    guard before != .mark(Mark.dot), self[k] == .mark(Mark.equals) else { continue }
                    let at = self[k + 1] == .word("async") ? k + 2 : k + 1
                    switch self[at] {
                    case .word(let w)?: if w == "function" || isArrow(at + 1) { out.insert(name) }
                    case .mark(Mark.parenthesis)?: start = (at, name)
                    default: break
                    }
                default: break
                }
            }
            return out
        }

        private mutating func isArrow(_ k: Int) -> Bool { self[k] == .mark(Mark.equals) && self[k + 1] == .mark(Mark.greater) }

        private static let sums = Array("+-*/.|&^%?".utf8)
        private static let changes: Set<String> = ["append", "extend", "insert", "push", "unshift", "prepend", "concat", "splice", "pop", "shift", "remove", "clear"]

        /// `= x`, `+= x`, `||= x`, but not `== x`, `=> x`, `=~ x`.
        private mutating func isSet(_ start: Int) -> Bool {
            var k = start
            while k < start + 3, case .mark(let c)? = self[k], Self.sums.contains(c) { k += 1 }
            guard self[k] == .mark(Mark.equals) else { return false }
            return ![.mark(Mark.equals), .mark(Mark.greater), .mark(UInt8(ascii: "~"))].contains(self[k + 1])
        }

        /// `=~ s/…/…/`
        private mutating func isMatched(_ k: Int) -> Bool { self[k] == .mark(Mark.equals) && self[k + 1] == .mark(UInt8(ascii: "~")) }

        /// Whether the name in front of `k` is given more there, or less: `c += …`, `c.push(…)`, `c << …`, `push @c, …`, `$c =~ s/…/…/`.
        private mutating func isChanged(_ k: Int, _ language: Language) -> Bool {
            switch self[k] {
            case .mark(Mark.equals)?: if isMatched(k) { return true }
            case .mark(Mark.dot)?:
                if case .word(let w)? = self[k + 1], Self.changes.contains(w) || language == .ruby && self[k + 2] == .mark(UInt8(ascii: "!")) && self[k + 3] != .mark(Mark.equals) { return true }
                if isSet(k) { return true }
            case .mark(UInt8(ascii: "<"))?: if self[k + 1] == self[k] { return true }
            case .mark?: if isSet(k) { return true }
            // `c <<~E`
            case .text? where language == .ruby: return true
            default: break
            }
            guard language == .perl, k > 2, self[k - 2] == .mark(UInt8(ascii: "@")) else { return false }
            if case .word(let w)? = self[k - 3] == .mark(Mark.parenthesis) && k > 3 ? self[k - 4] : self[k - 3] { return Self.changes.contains(w) }
            return false
        }

        /// A text or a list of texts, and then the statement is over. `isList`: it has to be one, or must not.
        private mutating func constant(from start: Int, _ language: Language, isList: Bool?) -> Constant? {
            var k = start, out: [Token] = [], size = 0, commas = 0, close: UInt8?
            if case .mark(let c)? = self[k], c == Mark.bracket || c == Mark.parenthesis && language != .js, let n = Mark.opening.firstIndex(of: c) { (close, k) = (Mark.closing[n], k + 1) }
            read: while let t = self[k] {
                switch t {
                case .text(let s) where !s.contains(ForeignCode.unknown):
                    out.append(t)
                    size += s.utf8.count + 1
                case .mark(Mark.comma) where close != nil:
                    out.append(t)
                    commas += 1
                case .mark(Mark.line) where close != nil: break
                case .mark(let c) where c == close:
                    k += 1
                    break read
                default:
                    guard close == nil else { return nil }
                    break read
                }
                k += 1
            }
            guard size > 0 else { return nil }
            switch self[k] {
            case nil, .mark(Mark.line)?, .mark(Mark.semicolon)?: break
            case .mark(Mark.closing[2])? where language != .python: break
            case .mark(Mark.comma)? where language == .js: break
            case .word(let w)? where language == .perl || language == .ruby: guard ForeignCode.joins.contains(w) else { return nil }
            default: return nil
            }
            // `("a")` is a text in Python, `("a", "b")` a list.
            let isOne = close == nil || close == Mark.closing[0] && language == .python && commas == 0
            guard isList == nil || isList != isOne else { return nil }
            return Constant(tokens: isOne ? out : [.mark(Mark.bracket)] + out + [.mark(Mark.closing[1])], size: size)
        }

        /// What stands behind a name as the arguments of a call. `nil` = it is not called. `isLoose`: it may be given anything without parentheses, `kill 9, -1`; else only Perl and Ruby may leave them out, before a text.
        mutating func given(from start: Int, _ language: Language, isLoose: Bool, _ constants: [String: [Constant]] = [:]) -> [[Token]]? {
            let isOpen = self[start] == .mark(Mark.parenthesis), isLikePerl = language == .perl || language == .ruby
            if !isOpen, !isLoose {
                guard isLikePerl else { return nil }
                switch self[start] {
                case .text?, .mark(Mark.bracket)?, .mark(Mark.star)?: break
                case .mark(Mark.brace)? where language == .perl: break
                // `system $c`, `system cmd`
                case .word(let w)? where language == .ruby && constants[w] != nil: break
                case .mark(let c)? where Mark.sigils.contains(c):
                    guard let word = self[start + 1], let key = ForeignCode.key(word, self[start]), constants[key] != nil else { return nil }
                default: return nil
                }
            }
            var k = start + (isOpen ? 1 : 0), depth = 0, out: [[Token]] = [[]]
            for _ in 0..<1000 {
                guard left > 0, let t = self[k] else { break }
                (left, k) = (left - 1, k + 1)
                if case .mark(let c) = t {
                    if c == Mark.line {
                        if !isOpen, depth == 0, out[out.count - 1] != [] { break }
                        continue
                    }
                    if c == Mark.semicolon, !isOpen, depth == 0 { break }
                    if Mark.opening.contains(c) { depth += 1 } else if Mark.closing.contains(c) {
                        if depth == 0 { break }
                        depth -= 1
                    } else if depth == 0, c == Mark.comma || isLikePerl && c == Mark.equals && self[k] == .mark(Mark.greater) {
                        if c == Mark.equals { k += 1 }
                        out.append([])
                        continue
                    }
                }
                out[out.count - 1].append(t)
            }
            return out
        }
    }

    private struct Reader {
        let s: [UInt8], language: Language, end: Int
        var i: Int
        /// A text or a brace had no end: from there on it is a guess what is text.
        var isSure = true
        /// What it took for a comment behind code, in Perl or Ruby, speaks of stopping something: it may as well have been the middle of a pattern, `s/ #.*//; system(…)`.
        var isDoubtful = false
        /// Something that can be divided came before: a `/` begins no pattern.
        private var isOperand = false
        private var nest = 0, ahead: ArraySlice<Token> = []
        /// The text of a here-document that this line announced: where the line ends, and what comes after that text. And how far the other end of anything may still be looked for in vain.
        private var below: (line: Int, next: Int)?, room = 2_000_000
        /// What stood between the braces in texts, `${…}`.
        private(set) var gaps: [[Token]] = []
        /// For every parenthesis that is open: does it belong to an `if` or the like? Behind that one a value begins.
        private var conditions: [Bool] = [], last = ""

        init(_ s: [UInt8], _ language: Language, from start: Int = 0, to end: Int? = nil) { (self.s, self.language, self.end, i) = (s, language, end ?? s.count, start) }

        static func isLetter(_ c: UInt8, _ language: Language) -> Bool {
            switch c {
            case UInt8(ascii: "a")...UInt8(ascii: "z"), UInt8(ascii: "A")...UInt8(ascii: "Z"), UInt8(ascii: "0")...UInt8(ascii: "9"), UInt8(ascii: "_"), 0x80...: true
            default: c == Mark.dollar && language == .js
            }
        }

        private func at(_ k: Int) -> UInt8 { k >= 0 && k < end ? s[k] : 0 }

        /// Words of JavaScript that a value may stand behind.
        private static let before: Set<String> = ["return", "typeof", "case", "in", "of", "delete", "void", "throw", "new", "else", "do", "instanceof", "await", "yield"]
        /// The same of Perl and Ruby.
        private static let beforePerl: Set<String> = ["return", "if", "unless", "elsif", "while", "until", "when", "and", "or", "not", "split", "grep", "map", "join", "push", "print", "puts", "in", "then", "do", "else"]

        /// `nil` = the end, or it is no longer sure: whatever is inside of what did not come out even stops at once, and so does all that is around it.
        mutating func next() -> Token? {
            guard isSure else { return nil }
            if let t = ahead.popFirst() { return t }
            skip()
            guard i < end else { return nil }
            let c = s[i], isLikePerl = language == .perl || language == .ruby
            if Self.isLetter(c, language) {
                let start = i
                while i < end, Self.isLetter(s[i], language) { i += 1 }
                let word = String(decoding: s[start..<i], as: UTF8.self)
                // What follows is no code.
                if isLikePerl, word == "__END__" || word == "__DATA__", start == 0 || at(start - 1) == Mark.line { i = end; return nil }
                if let t = opened(by: word) { return t }
                let isNamed = isLikePerl && Mark.sigils.contains(at(start - 1)) || language != .perl && at(start - 1) == Mark.dot
                // `"-" x 9` repeats in Perl; in Ruby it is a name like any other.
                isOperand = isNamed || !(language == .js ? Self.before : isLikePerl ? Self.beforePerl : []).contains(word) && !(language == .perl && word == "x")
                last = at(start - 1) == Mark.dot ? "" : word
                // `$system` is a variable, `$ok && system(…)` is not.
                return .word(isLikePerl && isNamed && at(start - 1) != Mark.dot ? "$" + word : word)
            }
            if isLikePerl, let t = special(c) { return t }
            if c == Mark.quote || c == Mark.single && language != .apple || c == Mark.tick && language != .apple && language != .python {
                let t = text(c, hasGaps: c == Mark.tick || c == Mark.quote && language == .ruby)
                guard c == Mark.tick, language != .js, case .text = t else { return t }
                return run(t)
            }
            if c == Mark.percent, language == .ruby, let t = percent() { return t }
            if c == Mark.slash, language != .python, language != .apple, !isOperand || isArgument, pattern() {
                isOperand = true
                return .pattern
            }
            // `$x // 5`
            if c == Mark.slash, language == .perl, at(i + 1) == Mark.slash { i += 1 }
            // `$n++ / 2`
            if isOperand, c == Mark.plus || c == Mark.dash, at(i + 1) == c { i += 2; return .mark(c) }
            if c == Mark.line, let b = below, i >= b.line {
                (i, below) = (max(i, b.next - 1), nil)
            }
            i += 1
            if c != Mark.line { isOperand = Mark.closing.contains(c) }
            if language == .js {
                if c == Mark.parenthesis { conditions.append(["if", "while", "for", "with"].contains(last)) } else if c == Mark.closing[0], conditions.popLast() == true { isOperand = false }
                if c != Mark.line { last = "" }
            }
            return .mark(c)
        }

        /// What only Perl and Ruby have: `$/` and `$'` are variables, `<<EOT` a text, `?"` a letter.
        private mutating func special(_ c: UInt8) -> Token? {
            let n = at(i + 1)
            switch c {
            case Mark.dollar where Array("/'\"`;,.&!<>\\|?+~:@*-".utf8).contains(n) || n == Mark.dollar && !Self.isLetter(at(i + 2), language) && at(i + 2) != Mark.brace && at(i + 2) != Mark.dollar:
                i += 2
                isOperand = true
                return .word("$")
            case UInt8(ascii: "?") where language == .ruby && !isOperand && n > Mark.space && !Self.isLetter(at(i + 2), language):
                i = min(end, i + (n == Mark.back ? 3 : 2))
                isOperand = true
                return .text("")
            // `inject(:/)`, not `{re:/x/}`.
            case Mark.colon where language == .ruby && n == Mark.slash && !Self.isLetter(at(i - 1), language) && at(i - 1) != Mark.quote && at(i - 1) != Mark.single:
                i += 2
                isOperand = true
                return .word("$")
            case UInt8(ascii: "<") where n == c: return hereDocument()
            default: return nil
            }
        }

        /// `<<EOT`, `<<~'EOT'`: the text stands below this line, and the rest of the line is read first. `nil`: a shift, or nobody ends it.
        private mutating func hereDocument() -> Token? {
            var k = i + 2
            let isIndented = at(k) == UInt8(ascii: "~") || at(k) == Mark.dash
            if isIndented { k += 1 }
            let mark = [Mark.quote, Mark.single, Mark.tick].contains(at(k)) ? at(k) : 0
            if mark > 0 { k += 1 }
            let from = k
            while k < end, mark > 0 ? s[k] != mark && s[k] != Mark.line : Self.isLetter(s[k], language) { k += 1 }
            guard k > from, mark > 0 ? at(k) == mark : !(48...57).contains(s[from]) else { return nil }
            let name = s[from..<k], rest = mark > 0 ? k + 1 : k
            var line = below?.line ?? rest
            while below == nil, line < end, s[line] != Mark.line { line += 1 }
            let start = below?.next ?? line + 1
            var at = start
            while at < end, room > 0 {
                var stop = at
                while stop < end, s[stop] != Mark.line { stop += 1 }
                room -= stop - at + 1
                var first = at, last = stop
                while isIndented, first < stop, s[first] <= Mark.space { first += 1 }
                if last > first, s[last - 1] == 13 { last -= 1 }
                if s[first..<last].elementsEqual(name) {
                    below = (line, min(end, stop + 1))
                    i = rest
                    isOperand = true
                    // What it puts together may start something too, `#{…}`: not worth reading it for that.
                    if mark != Mark.single, s[start..<at].contains(Mark.tick) || s[start..<at].contains(Mark.parenthesis), Self.puts.test(String(decoding: s[start..<at], as: UTF8.self)) { isDoubtful = true }
                    let text = Token.text(String(decoding: s[start..<at], as: UTF8.self))
                    return mark == Mark.tick ? run(text) : text
                }
                at = stop + 1
            }
            spend(line - rest)
            return nil
        }

        /// `scan /x/`: with a space before it and none behind it a pattern begins, whatever the name before it.
        private var isArgument: Bool {
            guard language == .perl || language == .ruby, at(i - 1) <= Mark.space, at(i + 1) > Mark.space, at(i + 1) != Mark.equals else { return false }
            var k = i - 1
            while k >= 0, s[k] == Mark.space || s[k] == 9 { k -= 1 }
            let last = k
            while k >= 0, Self.isLetter(s[k], language) { k -= 1 }
            return k < last && !(48...57).contains(s[k + 1]) && !Mark.sigils.contains(at(k))
        }

        private static let puts = Rx(#"(?:#\{|@\{\[)[^}\n]{0,80}(?:`|\b(?:system|exec|spawn|popen(?:2e?|3)?|capture(?:2e?|3)|qx)\b)"#)
        /// A statement that starts something, or its beginning.
        private static let statement = Rx(#"[;\n{}]\s{0,20}(?:[$@\w.:]{1,40}\s{0,9}=\s{0,9})?(?:\w{1,9}\.)?(?:`|(?:system|exec|spawn|popen\w?|capture\w{1,3}|qx)\b\s{0,9}(?:[("'\[%q`]|$)|kill\s{0,9}\(|kill\s{1,9}['\w]{1,9}\s{0,9}(?:,|=>))"#)

        /// Marks mean many things in Perl and Ruby. When what lies between two of them reads like statements, it may be them that are the code.
        private mutating func doubt(_ part: ArraySlice<UInt8>) {
            guard language == .perl || language == .ruby, !isDoubtful, part.count > 5 else { return }
            let text = String(decoding: part, as: UTF8.self)
            isDoubtful = Self.statement.test(text) || language == .perl && text.contains("@{[") && Self.puts.test(text)
        }

        /// A command between marks of its own comes to the same as a call.
        private mutating func run(_ t: Token) -> Token {
            ahead = [.mark(Mark.parenthesis), t, .mark(Mark.closing[0])][...]
            return .word("system")
        }

        private mutating func list(_ words: String) -> Token {
            ahead = (words.split(whereSeparator: \.isWhitespace).flatMap { [.text(String($0)), .mark(Mark.comma)] } + [.mark(Mark.closing[1])])[...]
            return .mark(Mark.bracket)
        }

        /// Spaces and comments.
        private mutating func skip() {
            while i < end {
                let c = s[i], n = at(i + 1)
                if c == Mark.space || c == 9 || c == 13 { i += 1; continue }
                if c == Mark.back, n == Mark.line { i += 2; continue }
                // `=pod … =cut`, `=begin … =end`: a comment over several lines.
                if c == Mark.equals, i == 0 || at(i - 1) == Mark.line, language == .perl && Self.isLetter(n, language) && beginsStatement || language == .ruby && s[i..<end].starts(with: Array("=begin".utf8)) {
                    let last = Array((language == .perl ? "=cut" : "=end").utf8)
                    var isOver = false
                    while i < end, !isOver {
                        isOver = s[i...].starts(with: last)
                        while i < end, s[i] != Mark.line { i += 1 }
                        if i < end { i += 1 }
                    }
                    continue
                }
                switch language {
                case .js where c == Mark.slash && n == Mark.slash, .js where c == Mark.hash && i == 0, .python where c == Mark.hash && nest == 0, .apple where c == Mark.hash || c == Mark.dash && n == Mark.dash, .perl where c == Mark.hash && at(i - 1) <= Mark.space,
                     .ruby where c == Mark.hash && at(i - 1) <= Mark.space:
                    let start = i
                    while i < end, s[i] != Mark.line { i += 1 }
                    if language == .perl || language == .ruby, !isDoubtful, !isFirst(start) { isDoubtful = KillRules.stops.contains { String(decoding: s[start..<i], as: UTF8.self).contains($0) } }
                case .js where c == Mark.slash && n == Mark.star, .apple where c == Mark.parenthesis && n == Mark.star:
                    let close = language == .js ? Mark.slash : Mark.closing[0]
                    i += 2
                    while i < end, !(s[i] == Mark.star && at(i + 1) == close) { i += 1 }
                    if i >= end { isSure = false }
                    i = min(end, i + 2)
                // `¬`: the line goes on.
                case .apple where c == 0xC2 && n == 0xAC:
                    i += 2
                    while i < end, s[i] <= Mark.space { i += 1 }
                default: return
                }
            }
        }

        /// `my $x⏎=shift;` goes on; behind a `;`, a `}` or nothing at all something new begins.
        private var beginsStatement: Bool {
            var k = i - 1
            while k >= 0, s[k] <= Mark.space { k -= 1 }
            return k < 0 || s[k] == Mark.semicolon || s[k] == Mark.closing[2]
        }

        /// Nothing but spaces stands before it on its line.
        private func isFirst(_ k: Int) -> Bool {
            var n = k - 1
            while n >= 0, s[n] != Mark.line { guard s[n] <= Mark.space else { return false }; n -= 1 }
            return true
        }

        /// A text with letters in front of it, `f"…"`, or between marks of its own choice, `qq{…}`.
        private mutating func opened(by word: String) -> Token? {
            let c = at(i)
            if language == .python, c == Mark.quote || c == Mark.single, word.utf8.count <= 2 {
                let kind = word.lowercased()
                guard kind.allSatisfy({ "rbuft".contains($0) }) else { return nil }
                return text(c, isRaw: kind.contains("r"), hasGaps: kind.contains("f") || kind.contains("t"))
            }
            // `$s`, `->{s}`, `s => 1` are names.
            guard language == .perl, !Mark.sigils.contains(at(i - word.utf8.count - 1)), c != Mark.closing[2] else { return nil }
            if ["s", "tr", "y", "m", "qr"].contains(word) { return c > Mark.space ? replacement(ofTwo: !["m", "qr"].contains(word)) : nil }
            guard ["q", "qq", "qw", "qx"].contains(word), let inside = between() else { return nil }
            isOperand = true
            return word == "qx" ? run(.text(inside)) : word == "qw" ? list(inside) : .text(inside)
        }

        /// `s/a/b/g`, `m{…}`: nothing of it is started, but for `s/…/…/e`, where the second part is code.
        private mutating func replacement(ofTwo: Bool) -> Token? {
            let start = i
            guard between() != nil else { return nil }
            var second: String? = nil
            if ofTwo {
                // Between brackets the second part has some of its own, `s{a}{b}`; else the middle mark ends the one and begins the other.
                if !Mark.closing.contains(s[i - 1]), s[i - 1] != Mark.greater { i -= 1 }
                second = between()
                guard second != nil else { i = start; return nil }
            }
            let flags = i
            while i < end, Self.isLetter(s[i], language) { i += 1 }
            if let second, s[flags..<i].contains(UInt8(ascii: "e")), KillRules.stops.contains(where: second.contains) { isDoubtful = true }
            isOperand = true
            return .pattern
        }

        /// `%w[a b]`, `%x{…}`, `%q(…)`.
        private mutating func percent() -> Token? {
            let kind = at(i + 1), start = i
            // `%(…)`: only where no value stands before it.
            let isBare = Mark.opening.contains(kind) && !isOperand
            guard isBare || Array("wWiIqQxrs".utf8).contains(kind) && !Self.isLetter(at(i + 2), language) else { return nil }
            i += isBare ? 1 : 2
            guard let inside = between() else { i = start; return nil }
            isOperand = true
            if !Array("qwis".utf8).contains(kind), Self.puts.test(inside) { isDoubtful = true }
            switch isBare ? UInt8(ascii: "Q") : kind {
            case UInt8(ascii: "r"):
                while i < end, Self.isLetter(s[i], language) { i += 1 }
                return .pattern
            case UInt8(ascii: "x"): return run(.text(inside))
            case UInt8(ascii: "q"), UInt8(ascii: "Q"), UInt8(ascii: "s"): return .text(inside)
            default: return list(inside)
            }
        }

        private mutating func between() -> String? {
            var k = i
            while k < end, s[k] == Mark.space { k += 1 }
            let open = at(k), close: UInt8 = open == UInt8(ascii: "<") ? Mark.greater : Mark.opening.firstIndex(of: open).map { Mark.closing[$0] } ?? open
            guard k < end, open > Mark.space, !Self.isLetter(open, language), !Array(",;=)".utf8).contains(open) else { return nil }
            var depth = 1, out: [UInt8] = []
            k += 1
            while k < end {
                let c = s[k]
                if c == Mark.back, k + 1 < end {
                    if ![open, close, Mark.back].contains(s[k + 1]) { out.append(c) }
                    out.append(s[k + 1])
                    k += 2
                    continue
                }
                if c == close { depth -= 1 } else if c == open { depth += 1 }
                k += 1
                if depth == 0 {
                    i = k
                    return String(decoding: out, as: UTF8.self)
                }
                out.append(c)
            }
            spend(k - i)
            return nil
        }

        /// Looked through, and there was no end: it is not looked through again and again.
        private mutating func spend(_ n: Int) {
            room -= n
            if room <= 0 { isSure = false }
        }

        /// To the other end of a pattern of JavaScript, and over its flags.
        private mutating func pattern() -> Bool {
            var k = i + 1, inClass = false
            while k < end, s[k] != Mark.line {
                let c = s[k]
                if c == Mark.back { k += 1 } else if c == Mark.bracket { inClass = true } else if c == Mark.closing[1] { inClass = false } else if c == Mark.slash, !inClass {
                    doubt(s[i..<k])
                    i = k + 1
                    while i < end, Self.isLetter(s[i], language) { i += 1 }
                    return true
                }
                k += 1
            }
            spend(k - i)
            return false
        }

        /// The text that begins here. What the program puts into it comes out as `$value`. When it does not end: its mark, an apostrophe maybe.
        private mutating func text(_ mark: UInt8, isRaw: Bool = false, hasGaps: Bool) -> Token {
            let start = i, isTriple = language == .python && at(i + 1) == mark && at(i + 2) == mark, mayGoOn = isTriple || mark == Mark.tick || language != .python && language != .js
            // Between single quotes Perl and Ruby know only the quote and the backslash.
            let isPlain = mark == Mark.single && language != .python && language != .js
            var out: [UInt8] = []
            i += isTriple ? 3 : 1
            while i < end {
                let c = s[i], n = at(i + 1)
                if c == mark, !isTriple || n == mark && at(i + 2) == mark {
                    doubt(s[start..<i])
                    i += isTriple ? 3 : 1
                    isOperand = true
                    return .text(String(decoding: out, as: UTF8.self))
                }
                if c == Mark.line, !mayGoOn { break }
                if c == Mark.back, i + 1 < end {
                    i += 2
                    if isRaw || isPlain && n != mark && n != Mark.back { out += [c, n]; continue }
                    switch n {
                    case Mark.line: break
                    case UInt8(ascii: "n"), UInt8(ascii: "r"): out.append(Mark.line)
                    case UInt8(ascii: "t"): out.append(9)
                    case Mark.back, Mark.quote, Mark.single, Mark.tick, Mark.slash, Mark.dollar: out.append(n)
                    default: out += language == .js ? [n] : [c, n]
                    }
                    continue
                }
                if hasGaps, language == .python ? c == Mark.brace || c == Mark.closing[2] : c == (language == .js ? Mark.dollar : Mark.hash) && n == Mark.brace {
                    if language == .python, n == c {
                        out.append(c)
                        i += 2
                        continue
                    }
                    i += language == .python ? 1 : 2
                    if c != Mark.closing[2] { skipGap() }
                    out += Array(ForeignCode.unknown.utf8)
                    if isSure { continue }
                    break
                }
                out.append(c)
                i += 1
            }
            isSure = false
            isOperand = false
            i = start + 1
            return .mark(mark)
        }

        /// To the brace that ends it; there may be texts in there, and in them more of these.
        private mutating func skipGap() {
            var depth = 1, brackets = 0, inside: [Token] = []
            nest += 1
            defer { nest -= 1 }
            while depth > 0, nest < 50, let t = next() {
                if case .mark(let c) = t {
                    if c == Mark.brace { depth += 1 } else if c == Mark.closing[2] { depth -= 1 } else if Mark.opening.contains(c) { brackets += 1 } else if Mark.closing.contains(c) { brackets -= 1 }
                    // How it is to be written, `{n:'>10}`, is no code.
                    if language == .python, c == Mark.colon, depth == 1, brackets == 0 {
                        while i < end, s[i] != Mark.closing[2], s[i] != Mark.line { if s[i] == Mark.brace { i += 1; skipGap() } else { i += 1 } }
                    }
                }
                inside.append(t)
            }
            if depth > 0 { isSure = false }
            if inside.count > 1 { gaps.append(inside) }
        }
    }
}

import Foundation

/// A shell line as zsh and bash take it apart: commands, words, and what runs inside a word. Nothing here is ever executed.
enum ShellNode: Sendable {
    case command(ShellCommand)
    case group(ShellGroup)
    /// Where the branches of a `case` begin and end. Its commands stand in the same row as all others.
    case fork(ShellFork)

    /// Its input is the output of the one before it.
    var piped: Bool {
        switch self {
        case .command(let c): c.piped
        case .group(let g): g.piped
        case .fork: false
        }
    }

    /// Whether it runs at all is for a condition to say, and hog works none of them out: behind `then` and `else`, in a loop that asks first, in a branch of a `case`, behind `[ … ] &&` and `||`.
    var isMaybe: Bool {
        switch self {
        case .command(let c): c.isMaybe
        case .group(let g): g.isMaybe
        case .fork: false
        }
    }
}

enum ShellFork: Sendable { case begin, branch, end }

struct ShellCommand: Sendable {
    /// `then`, `do`, `done`… in front of it. After `done` or `fi` there are only redirects.
    var lead: [String] = []
    var words: [ShellWord] = []
    var redirects: [ShellRedirect] = []
    var piped = false
    /// See `ShellNode.isMaybe`.
    var isMaybe = false

    var isEmpty: Bool { lead.isEmpty && words.isEmpty && redirects.isEmpty }
}

struct ShellGroup: Sendable {
    enum Kind: Sendable, Equatable { case subshell, braces, function(String) }
    var kind: Kind
    var body: [ShellNode]
    var redirects: [ShellRedirect] = []
    var piped = false
    var isMaybe = false
}

struct ShellRedirect: Sendable {
    enum Kind: Sendable { case read, write, append, text, here(HereText) }
    var kind: Kind
    /// Only for the usual streams: `nil` for `2>`, `&>` and other numbers.
    var standard: Bool
    var target: ShellWord
}

/// The body of a here-document. It is read after the line it is named in, so the line holds on to it by reference.
final class HereText: @unchecked Sendable {
    var text = ""
    /// Commands in `$(…)` and backticks. They run when the document is written, unless its end word was quoted.
    var runs: [[ShellNode]] = []
}

struct ShellWord: Sendable {
    enum Part: Sendable {
        case text(String, quoted: Bool)
        case variable(ShellVariable)
        /// `$(…)`, backticks: what it writes takes its place.
        case run([ShellNode], quoted: Bool)
        /// `<(…)`, `>(…)`, zsh's `=(…)`: a file with what it writes.
        case file([ShellNode])
        /// `x=(a b c)`
        case array([ShellWord])
    }
    var parts: [Part] = []

    /// Everything that runs while this text is worked out.
    static func runs(in parts: [Part]) -> [[ShellNode]] {
        parts.flatMap { part -> [[ShellNode]] in
            switch part {
            case .run(let nodes, _), .file(let nodes): [nodes]
            case .variable(let v): runs(in: v.rest)
            case .array(let words): words.flatMap { runs(in: $0.parts) }
            case .text: []
            }
        }
    }

    /// The word when nothing in it is quoted or has to be worked out.
    var plain: String? {
        guard parts.count == 1, case .text(let s, quoted: false) = parts[0] else { return nil }
        return s
    }

    /// `name=…`, `name+=…`: the name, and the word without it.
    var assignment: (name: String, adds: Bool, value: ShellWord)? {
        guard case .text(let s, quoted: false)? = parts.first, let at = s.firstIndex(of: "=") else { return nil }
        var name = s[..<at]
        let adds = name.last == "+"
        if adds { name = name.dropLast() }
        guard ShellText.isName(name) else { return nil }
        let rest = String(s[s.index(after: at)...])
        return (String(name), adds, ShellWord(parts: (rest.isEmpty ? [] : [.text(rest, quoted: false)]) + parts.dropFirst()))
    }
}

struct ShellVariable: Sendable {
    /// `x`, `1`, `@`, `?`…
    var name: String
    /// `${x[@]}`, `$@`: every element is a word of its own, in quotes too.
    var all = false
    /// `:-`, `-`, `:=`, `=`, `:+`, `+`, `#`, `##`, `%`, `%%`, `/`, `//`, or empty. `other` = something hog does not work out (`${x:0:3}`).
    var op = ""
    var rest: [ShellWord.Part] = []
    /// As it was typed.
    var raw: String
    var quoted: Bool
}

/// The one reader behind everything the gate looks at. One pass over the bytes, so the cost grows with the length and nothing else; it
/// knows quotes, `\`, comments, here-documents, `$(…)`, backticks and `<(…)`, groups, functions and `case`. Input that is not a shell line
/// gives some answer, never a trap.
struct ShellReader {
    private let c: [UInt8]
    private var i = 0
    private var depth: Int
    /// Inside `$((…))`, `((…))`: `#` and `<<` mean something else there.
    private var arithmetic = 0
    /// Named in this line, their text begins after it.
    private var awaited: [(here: HereText, end: [UInt8], tabs: Bool, quoted: Bool)] = []

    /// Deeper than this, brackets are skipped: nobody writes that, and the stack has an end.
    private static let maxDepth = 20

    private init(_ bytes: [UInt8], depth: Int) { c = bytes; self.depth = depth }

    static func read(_ line: String) -> [ShellNode] {
        var r = ShellReader(Array(line.utf8), depth: 0)
        return r.list(until: 0)
    }

    // MARK: - Bytes

    private func at(_ k: Int) -> UInt8 { k < c.count ? c[k] : 0 }
    private func text(_ from: Int, _ to: Int) -> String { from < to ? String(decoding: c[from..<min(to, c.count)], as: UTF8.self) : "" }
    private static func isBlank(_ b: UInt8) -> Bool { b == 0x20 || b == 0x09 || b == 0x0D }
    private static func isDigit(_ b: UInt8) -> Bool { b >= 0x30 && b <= 0x39 }
    static func isNameByte(_ b: UInt8) -> Bool { isDigit(b) || b == 0x5F || (b | 0x20 >= 0x61 && b | 0x20 <= 0x7A) }

    /// Blanks, and `\` at the end of a line.
    private mutating func skipBlanks() {
        while i < c.count {
            if Self.isBlank(c[i]) { i += 1 } else if c[i] == UInt8(ascii: "\\"), at(i + 1) == 0x0A { i += 2 } else { return }
        }
    }

    private mutating func skipLine() { while i < c.count, c[i] != 0x0A { i += 1 } }

    // MARK: - Commands

    private static let openers: Set<String> = ["if", "then", "else", "elif", "do", "while", "until", "!"]
    private static let closers: Set<String> = ["done", "fi", "esac", "}"]
    private static let loops: Set<String> = ["for", "select", "repeat"]
    /// Commands that are there to answer yes or no: a no of theirs is no failure. `cd app && …` is no question, and what comes behind it is meant to run.
    private static let questions: Set<String> = ["[", "[[", "test", "grep", "egrep", "fgrep", "rg", "pgrep", "which", "type", "hash", "cmp", "diff"]

    private static func isQuestion(_ c: ShellCommand) -> Bool {
        // `[[ a || b ]]` is two for the reader.
        if c.words.last?.plain == "]]" { return true }
        let words = c.words.drop { $0.assignment != nil }.map(\.plain)
        guard let first = words.first??.split(separator: "/").last.map(String.init) else { return false }
        if questions.contains(first) { return true }
        return switch first {
        case "command": words.count > 1 && ["-v", "-V"].contains(words[1])
        // `git fetch --quiet` only says less.
        case "git": words.contains { ["diff", "diff-index", "diff-files", "show-ref"].contains($0) } && words.contains { ["--quiet", "--exit-code"].contains($0) }
        default: false
        }
    }

    /// How a command stands in its row: first, behind `&&` or behind `||`. `mayBeNo`: what is in front of it there can say no.
    private struct Place {
        enum Link { case first, and, or }
        var link = Link.first, mayBeNo = false
        var isBehindQuestion: Bool { link == .or || link == .and && mayBeNo }
    }
    /// An `if`, a loop or a `case` that is open, and where it stands itself. `ends`: the word behind what it asks, which always runs.
    private struct Block { var ends: String?, isMaybe: Bool, place: Place }
    /// What the list just read says at its end may be a no that is no failure: `{ [ … ]; } && …`.
    private var answers = false

    /// Commands up to `closer` (`)`, `}`; 0 = the end).
    private mutating func list(until closer: UInt8) -> [ShellNode] {
        var out: [ShellNode] = [], cmd = ShellCommand(), piped = false, cases = 0, label = false, goesOn = false, function: String?
        /// The group just read, to which redirects still belong. `asks`: it can say no, as `[ … ]` can.
        var group: ShellGroup?, asks = false
        /// For `ShellNode.isMaybe`. `maybes`: how many of the open blocks run only if something says so. `said`: what the row says so far may be a no. `loop`: where the `for` just read stands.
        /// `isTest`: a `[[` is open, and an `&&` in there is its own.
        var blocks: [Block] = [], maybes = 0, place = Place(), said = false, loop = Place(), isTest = false

        func add(_ node: ShellNode) {
            guard let name = function else { out.append(node); return }
            function = nil
            // `f() ( … )`, `f() { … }`; zsh also takes one command.
            if case .group(var g) = node { g.kind = .function(name); out.append(.group(g)) } else { out.append(.group(ShellGroup(kind: .function(name), body: [node]))) }
        }
        func flush() {
            /// `a && b` says no when one of them does, `a || b` when both do.
            func note(_ asks: Bool) { said = switch place.link { case .first: asks; case .and: place.mayBeNo || asks; case .or: place.mayBeNo && asks } }
            let isMaybe = maybes > 0 || place.isBehindQuestion
            if var g = group {
                g.isMaybe = isMaybe
                note(asks)
                add(.group(g)); group = nil
            }
            if !cmd.isEmpty {
                (cmd.piped, cmd.isMaybe) = (piped, isMaybe)
                if let first = cmd.words.first?.plain, Self.loops.contains(first) { loop = place }
                isTest = (isTest || cmd.words.first?.plain == "[[") && cmd.words.last?.plain != "]]"
                note(Self.isQuestion(cmd))
                add(.command(cmd))
            }
            cmd = ShellCommand(); piped = false
        }
        /// Behind `&&` or `||`; `.first`: a row of its own begins.
        func goOn(_ link: Place.Link) {
            if link == .first { isTest = false }
            if !isTest { place = Place(link: link, mayBeNo: link != .first && said) }
        }
        func open(_ ends: String?, isMaybe: Bool, _ at: Place) { blocks.append(Block(ends: ends, isMaybe: isMaybe, place: at)); maybes += isMaybe ? 1 : 0 }
        /// From here on it runs only if what it asked says so.
        func answered(_ ends: String? = nil) {
            guard let n = blocks.indices.last else { return }
            maybes += blocks[n].isMaybe ? 0 : 1
            (blocks[n].ends, blocks[n].isMaybe) = (ends, true)
        }
        /// `then`, `do`, `fi`…: what is open, and whether what comes now is sure to run.
        func turn(at word: String) {
            switch word {
            case "if": open("then", isMaybe: place.isBehindQuestion, place)
            case "while", "until": open("do", isMaybe: place.isBehindQuestion, place)
            case "then", "else": answered()
            case "elif": answered("then")
            // A `for` goes through what it is given: that runs.
            case "do":
                if blocks.last?.ends == "do" { answered() } else { open(nil, isMaybe: loop.isBehindQuestion, loop) }
                loop = Place()
            case "fi", "done", "esac":
                guard let b = blocks.popLast() else { return }
                (maybes, place) = (maybes - (b.isMaybe ? 1 : 0), b.place)
            default: break
            }
        }

        while true {
            skipBlanks()
            guard i < c.count else { flush(); answers = said; return out }
            if label, c[i] != 0x0A, c[i] != UInt8(ascii: "#") {
                label = false
                if readLabel() { if !goesOn { out.append(.fork(.branch)) } } else {
                    cases = max(0, cases - 1)
                    out.append(.fork(.end))
                    turn(at: "esac")
                    cmd.lead.append("esac")
                }
                continue
            }
            switch c[i] {
            case 0x0A:
                // Nothing yet behind `|` or `&&`: it goes on with the next line.
                if !cmd.isEmpty || group != nil { flush(); goOn(.first) }
                i += 1
                readHereTexts()
            case UInt8(ascii: ";"):
                flush()
                goOn(.first)
                i += 1
                if cases > 0, [UInt8(ascii: ";"), UInt8(ascii: "&"), UInt8(ascii: "|")].contains(at(i)) {
                    while [UInt8(ascii: ";"), UInt8(ascii: "&"), UInt8(ascii: "|")].contains(at(i)) { i += 1 }
                    // `;&`, `;;&` and zsh's `;|` go on with the next branch: for the walk they are one.
                    (label, goesOn) = (true, c[i - 1] != UInt8(ascii: ";"))
                }
            case UInt8(ascii: "&") where at(i + 1) == UInt8(ascii: ">"):
                i += 1
                redirect(&cmd, &group, standard: true)
            case UInt8(ascii: "&"):
                flush()
                i += 1
                goOn(at(i) == UInt8(ascii: "&") ? .and : .first)
                // `&&`, and zsh's `&!`, `&|`.
                if [UInt8(ascii: "&"), UInt8(ascii: "!"), UInt8(ascii: "|")].contains(at(i)) { i += 1 }
            case UInt8(ascii: "|"):
                flush()
                i += 1
                if at(i) == UInt8(ascii: "|") { i += 1; goOn(.or) } else {
                    piped = true
                    if at(i) == UInt8(ascii: "&") { i += 1 }
                }
            case UInt8(ascii: "#") where arithmetic == 0:
                skipLine()
            case UInt8(ascii: "("):
                i += 1
                if cmd.words.count == 1, let name = cmd.words[0].plain, let after = closingBracket() {
                    // `name ()`
                    i = after
                    (function, cmd) = (name, ShellCommand())
                    continue
                }
                if group != nil || !cmd.words.isEmpty { flush() }
                guard depth < Self.maxDepth else { continue }
                let isMath = at(i) == UInt8(ascii: "(")
                (depth, arithmetic) = (depth + 1, arithmetic + (isMath ? 1 : 0))
                group = ShellGroup(kind: .subshell, body: list(until: UInt8(ascii: ")")), piped: piped)
                (depth, arithmetic, asks) = (depth - 1, arithmetic - (isMath ? 1 : 0), isMath || answers)
                (cmd, piped) = (ShellCommand(), false)
            case UInt8(ascii: ")"):
                flush()
                i += 1
                if closer == UInt8(ascii: ")") { answers = said; return out }
            case UInt8(ascii: "<"), UInt8(ascii: ">"):
                if at(i + 1) == UInt8(ascii: "(") { fallthrough }
                redirect(&cmd, &group, standard: true)
            default:
                let start = i
                let w = word()
                // A lone byte nothing above took: never stand still.
                if i == start { i += 1; continue }
                if let n = w.plain, at(i) == UInt8(ascii: "<") || at(i) == UInt8(ascii: ">"), at(i + 1) != UInt8(ascii: "("), n.utf8.allSatisfy(Self.isDigit) {
                    redirect(&cmd, &group, standard: n == "0" || n == "1")
                    continue
                }
                if group != nil { flush() }
                if cmd.words.isEmpty, let s = w.plain {
                    if Self.openers.contains(s) { turn(at: s); cmd.lead.append(s); continue }
                    if s == "{" {
                        guard depth < Self.maxDepth else { continue }
                        depth += 1
                        group = ShellGroup(kind: .braces, body: list(until: UInt8(ascii: "}")), piped: piped)
                        (depth, asks) = (depth - 1, answers)
                        (cmd, piped) = (ShellCommand(), false)
                        continue
                    }
                    if s == "}", closer == UInt8(ascii: "}") { flush(); answers = said; return out }
                    if Self.closers.contains(s) {
                        if s != "esac" { turn(at: s) } else if cases > 0 { cases -= 1; out.append(.fork(.end)); turn(at: s) }
                        cmd.lead.append(s)
                        continue
                    }
                }
                // zsh lets `}` close a group without a `;` before it.
                if closer == UInt8(ascii: "}"), w.plain == "}" { flush(); answers = said; return out }
                // `name(`: a function when nothing is between the brackets.
                if cmd.words.isEmpty, at(i) == UInt8(ascii: "("), let name = w.plain {
                    let bracket = i
                    i += 1
                    if let after = closingBracket() { i = after; (function, cmd) = (name, ShellCommand()); continue }
                    i = bracket
                }
                cmd.words.append(w)
                if cmd.words.count == 2, cmd.words[0].plain == "function", let name = w.plain {
                    if at(i) == UInt8(ascii: "(") { i += 1; if let after = closingBracket() { i = after } }
                    (function, cmd) = (name, ShellCommand())
                } else if cmd.words.count == 3, cmd.words[0].plain == "case", w.plain == "in" {
                    flush()
                    out.append(.fork(.begin))
                    open(nil, isMaybe: true, place)
                    (cases, label, goesOn) = (cases + 1, true, false)
                }
            }
        }
    }

    /// Just after an opening bracket: where it goes on when only blanks are left before the closing one.
    private func closingBracket() -> Int? {
        var k = i
        while Self.isBlank(at(k)) { k += 1 }
        return at(k) == UInt8(ascii: ")") ? k + 1 : nil
    }

    /// `a|b)` in a `case`. False when it was `esac` instead.
    private mutating func readLabel() -> Bool {
        if c[i] == UInt8(ascii: "(") { i += 1 }
        while i < c.count, c[i] != 0x0A {
            skipBlanks()
            if at(i) == UInt8(ascii: ")") { i += 1; return true }
            let start = i
            if word().plain == "esac" { return false }
            if i == start { i += 1 }
        }
        return true
    }

    // MARK: - Redirects and here-documents

    private mutating func redirect(_ cmd: inout ShellCommand, _ group: inout ShellGroup?, standard: Bool) {
        let writes = c[i] == UInt8(ascii: ">")
        i += 1
        var kind = writes ? ShellRedirect.Kind.write : .read
        if writes {
            if at(i) == UInt8(ascii: ">") { i += 1; kind = .append }
            if at(i) == UInt8(ascii: "|") || at(i) == UInt8(ascii: "!") { i += 1 }
        } else if arithmetic == 0, at(i) == UInt8(ascii: "<") {
            i += 1
            if at(i) == UInt8(ascii: "<") { i += 1; kind = .text } else {
                let here = hereDocument()
                add(ShellRedirect(kind: .here(here), standard: standard, target: ShellWord()), &cmd, &group)
                return
            }
        } else if at(i) == UInt8(ascii: ">") { i += 1 }
        var copies = false
        if at(i) == UInt8(ascii: "&") { i += 1; copies = true }
        skipBlanks()
        let target = word()
        // `2>&1`, `>&-`: no file.
        if copies, let n = target.plain, n == "-" || n.utf8.allSatisfy(Self.isDigit) { return }
        add(ShellRedirect(kind: kind, standard: standard, target: target), &cmd, &group)
    }

    private func add(_ r: ShellRedirect, _ cmd: inout ShellCommand, _ group: inout ShellGroup?) {
        if group != nil { group?.redirects.append(r) } else { cmd.redirects.append(r) }
    }

    /// After `<<`: the word that ends it, which may be quoted in any way.
    private mutating func hereDocument() -> HereText {
        let here = HereText(), tabs = at(i) == UInt8(ascii: "-")
        if tabs { i += 1 }
        skipBlanks()
        var end: [UInt8] = [], quoted = false
        scan: while i < c.count {
            let b = c[i]
            switch b {
            case 0x20, 0x09, 0x0D, 0x0A, UInt8(ascii: ";"), UInt8(ascii: "&"), UInt8(ascii: "|"), UInt8(ascii: "<"), UInt8(ascii: ">"), UInt8(ascii: "("), UInt8(ascii: ")"): break scan
            case UInt8(ascii: "'"), UInt8(ascii: "\""):
                quoted = true
                i += 1
                while i < c.count, c[i] != b, c[i] != 0x0A { end.append(c[i]); i += 1 }
                if at(i) == b { i += 1 }
            case UInt8(ascii: "\\"):
                quoted = true
                if i + 1 < c.count { end.append(c[i + 1]) }
                i = min(i + 2, c.count)
            default:
                end.append(b)
                i += 1
            }
        }
        awaited.append((here, end, tabs, quoted))
        return here
    }

    /// At the start of a line: the text of every here-document the line before it named, one after the other.
    private mutating func readHereTexts() {
        guard !awaited.isEmpty else { return }
        for a in awaited {
            let start = i
            var line = i, stop: Int?, near: (stop: Int, next: Int)?
            while line < c.count {
                var from = line, to = line
                while to < c.count, c[to] != 0x0A { to += 1 }
                if a.tabs { while from < to, c[from] == 0x09 { from += 1 } }
                if to - from >= a.end.count, c[from..<(from + a.end.count)].elementsEqual(a.end) {
                    let after = from + a.end.count
                    if after == to || (after + 1 == to && c[after] == 0x0D) { stop = line; i = min(to + 1, c.count); break }
                    // `EOF)`: the shell forgives it, but only when no better line comes.
                    if near == nil, !a.end.isEmpty, [UInt8(ascii: ")"), UInt8(ascii: "`"), UInt8(ascii: "\"")].contains(c[after]) { near = (line, after) }
                }
                line = to + 1
            }
            if stop == nil { if let near { (stop, i) = (near.stop, near.next) } else { i = c.count } }
            // Without the line end before its last line.
            let body = Array(c[min(start, c.count)..<max(min(start, c.count), stop.map { $0 - 1 } ?? c.count)])
            a.here.text = String(decoding: a.quoted ? body : Self.unescaped(body), as: UTF8.self)
            if !a.quoted, depth < Self.maxDepth, body.contains(where: { $0 == UInt8(ascii: "`") || $0 == UInt8(ascii: "$") }) {
                var inner = ShellReader(body, depth: depth + 1)
                a.here.runs = ShellWord.runs(in: inner.quotedParts(until: 0))
            }
        }
        awaited = []
    }

    /// What is written when the end word was not quoted: `\$x` is `$x` in the file.
    private static func unescaped(_ body: [UInt8]) -> [UInt8] {
        guard body.contains(UInt8(ascii: "\\")) else { return body }
        var out: [UInt8] = [], k = 0
        out.reserveCapacity(body.count)
        while k < body.count {
            if body[k] == UInt8(ascii: "\\"), k + 1 < body.count, [UInt8(ascii: "$"), UInt8(ascii: "`"), UInt8(ascii: "\\")].contains(body[k + 1]) { k += 1 }
            out.append(body[k])
            k += 1
        }
        return out
    }

    // MARK: - Words

    private struct Builder {
        var parts: [ShellWord.Part] = []
        private var bytes: [UInt8] = [], quoted = false

        mutating func add(_ b: UInt8, quoted q: Bool) {
            if q != quoted, !bytes.isEmpty { close() }
            quoted = q
            bytes.append(b)
        }
        mutating func add(_ part: ShellWord.Part) { close(); parts.append(part) }
        private mutating func close() {
            if !bytes.isEmpty { parts.append(.text(String(decoding: bytes, as: UTF8.self), quoted: quoted)) }
            bytes = []
        }
        /// `''` is a word too.
        mutating func empty() { if bytes.isEmpty, parts.isEmpty { parts.append(.text("", quoted: true)) } }
        mutating func finish() -> [ShellWord.Part] { close(); return parts }
        var isEmpty: Bool { bytes.isEmpty && parts.isEmpty }
        /// What was typed so far, when it is only plain text.
        var typed: [UInt8]? { parts.isEmpty && !quoted ? bytes : nil }
    }

    private mutating func word() -> ShellWord {
        var w = Builder()
        while i < c.count {
            let b = c[i]
            switch b {
            case 0x20, 0x09, 0x0A, 0x0D, UInt8(ascii: ";"), UInt8(ascii: "&"), UInt8(ascii: "|"), UInt8(ascii: ")"): return ShellWord(parts: w.finish())
            case UInt8(ascii: "<"), UInt8(ascii: ">"):
                guard at(i + 1) == UInt8(ascii: "("), arithmetic == 0, depth < Self.maxDepth else { return ShellWord(parts: w.finish()) }
                i += 2
                w.add(.file(nested(math: false)))
            case UInt8(ascii: "("):
                if let typed = w.typed, typed.last == UInt8(ascii: "=") {
                    // `x=(a b)`; zsh's `=(command)`.
                    i += 1
                    if typed.count == 1, depth < Self.maxDepth { w.add(.file(nested(math: false))) } else { w.add(.array(elements())) }
                } else if w.isEmpty || closesAtOnce(i + 1) { return ShellWord(parts: w.finish()) } else { pattern(&w) }
            case UInt8(ascii: "'"):
                w.empty()
                i += 1
                while i < c.count, c[i] != b { w.add(c[i], quoted: true); i += 1 }
                i = min(i + 1, c.count)
            case UInt8(ascii: "\""):
                w.empty()
                i += 1
                for p in quotedParts(until: b) { w.add(p) }
            case UInt8(ascii: "\\"):
                if at(i + 1) == 0x0A { i += 2; continue }
                if i + 1 < c.count { w.add(c[i + 1], quoted: true) }
                i = min(i + 2, c.count)
            case UInt8(ascii: "`"): w.add(backticks(quoted: false))
            case UInt8(ascii: "$"):
                if at(i + 1) == UInt8(ascii: "'") { i += 2; w.empty(); escaped(&w) } else if at(i + 1) == UInt8(ascii: "\"") { i += 1 } else if let p = dollar(quoted: false) { w.add(p) } else { w.add(b, quoted: false); i += 1 }
            default:
                w.add(b, quoted: false)
                i += 1
            }
        }
        return ShellWord(parts: w.finish())
    }

    private func closesAtOnce(_ from: Int) -> Bool {
        var k = from
        while Self.isBlank(at(k)) { k += 1 }
        return at(k) == UInt8(ascii: ")")
    }

    /// The words of `(a b c)`, after the bracket.
    private mutating func elements() -> [ShellWord] {
        var out: [ShellWord] = []
        while i < c.count {
            skipBlanks()
            guard i < c.count else { break }
            if c[i] == UInt8(ascii: ")") { i += 1; break }
            if c[i] == UInt8(ascii: "#") { skipLine(); continue }
            let start = i, w = word()
            if i == start { i += 1 } else { out.append(w) }
        }
        return out
    }

    /// `*.(js|ts)`: a pattern of zsh, part of the word.
    private mutating func pattern(_ w: inout Builder) {
        var open = 0
        while i < c.count, c[i] != 0x0A {
            let b = c[i]
            w.add(b, quoted: false)
            i += 1
            if b == UInt8(ascii: "(") { open += 1 } else if b == UInt8(ascii: ")") { open -= 1; if open == 0 { return } }
        }
    }

    /// `$'…'`, after its first quote.
    private mutating func escaped(_ w: inout Builder) {
        while i < c.count, c[i] != UInt8(ascii: "'") {
            if c[i] == UInt8(ascii: "\\"), i + 1 < c.count {
                i += 1
                switch c[i] {
                case UInt8(ascii: "n"): w.add(0x0A, quoted: true)
                case UInt8(ascii: "t"): w.add(0x09, quoted: true)
                default: w.add(c[i], quoted: true)
                }
            } else { w.add(c[i], quoted: true) }
            i += 1
        }
        i = min(i + 1, c.count)
    }

    /// Text in which only `$`, backticks and `\` mean something, up to `end` (0 = all of it).
    private mutating func quotedParts(until end: UInt8) -> [ShellWord.Part] {
        var w = Builder()
        while i < c.count {
            let b = c[i]
            if b == end, end != 0 { i += 1; break }
            if b == UInt8(ascii: "\\"), i + 1 < c.count {
                let n = c[i + 1]
                if n == 0x0A { i += 2; continue }
                if ![UInt8(ascii: "$"), UInt8(ascii: "`"), UInt8(ascii: "\\")].contains(n), n != end { w.add(b, quoted: true) }
                w.add(n, quoted: true)
                i += 2
            } else if b == UInt8(ascii: "`") {
                w.add(backticks(quoted: true))
            } else if b == UInt8(ascii: "$"), let p = dollar(quoted: true) {
                w.add(p)
            } else {
                w.add(b, quoted: true)
                i += 1
            }
        }
        return w.finish()
    }

    /// Commands after an opening bracket, to its closing one.
    private mutating func nested(math: Bool) -> [ShellNode] {
        let outer = arithmetic
        (depth, arithmetic) = (depth + 1, math ? outer + 1 : 0)
        defer { (depth, arithmetic) = (depth - 1, outer) }
        return list(until: UInt8(ascii: ")"))
    }

    /// What is between backticks is unwrapped once, then read as a line of its own.
    private mutating func backticks(quoted: Bool) -> ShellWord.Part {
        i += 1
        var inner: [UInt8] = []
        while i < c.count, c[i] != UInt8(ascii: "`") {
            if c[i] == UInt8(ascii: "\\"), i + 1 < c.count {
                let n = c[i + 1]
                if ![UInt8(ascii: "`"), UInt8(ascii: "$"), UInt8(ascii: "\\")].contains(n), !(quoted && n == UInt8(ascii: "\"")) { inner.append(c[i]) }
                inner.append(n)
                i += 2
            } else { inner.append(c[i]); i += 1 }
        }
        i = min(i + 1, c.count)
        guard depth < Self.maxDepth else { return .text(String(decoding: inner, as: UTF8.self), quoted: true) }
        var r = ShellReader(inner, depth: depth + 1)
        return .run(r.list(until: 0), quoted: quoted)
    }

    /// At a `$`: what it stands for, or `nil` when it is only a dollar sign.
    private mutating func dollar(quoted: Bool) -> ShellWord.Part? {
        let start = i, n = at(i + 1)
        if n == UInt8(ascii: "(") {
            guard depth < Self.maxDepth else { return nil }
            i += 2
            return .run(nested(math: at(i) == UInt8(ascii: "(")), quoted: quoted)
        }
        if n == UInt8(ascii: "{") {
            guard depth < Self.maxDepth else { return nil }
            depth += 1
            defer { depth -= 1 }
            return braces(from: start, quoted: quoted)
        }
        if Self.isNameByte(n), !Self.isDigit(n) {
            i += 2
            while Self.isNameByte(at(i)) { i += 1 }
        } else if Self.isDigit(n) || [UInt8(ascii: "@"), UInt8(ascii: "*"), UInt8(ascii: "#"), UInt8(ascii: "?"), UInt8(ascii: "$"), UInt8(ascii: "!"), UInt8(ascii: "-")].contains(n) {
            i += 2
        } else { return nil }
        let name = text(start + 1, i)
        return .variable(ShellVariable(name: name, all: name == "@", raw: "$" + name, quoted: quoted))
    }

    /// `${x}`, `${x:-y}`, `${x[@]}`, `${x%.ts}`.
    private mutating func braces(from start: Int, quoted: Bool) -> ShellWord.Part {
        i += 2
        var v = ShellVariable(name: "", raw: "", quoted: quoted), known = true
        // Flags of zsh (`${(f)x}`), and `${=x}`, `${~x}`.
        if at(i) == UInt8(ascii: "(") { while i < c.count, c[i] != UInt8(ascii: ")") { i += 1 }; i = min(i + 1, c.count) }
        while [UInt8(ascii: "="), UInt8(ascii: "~"), UInt8(ascii: "^")].contains(at(i)) { i += 1 }
        if at(i) == UInt8(ascii: "#") || at(i) == UInt8(ascii: "!"), at(i + 1) != UInt8(ascii: "}") { known = false; i += 1 }
        let from = i
        while Self.isNameByte(at(i)) { i += 1 }
        if i == from, i < c.count, c[i] != UInt8(ascii: "}") { i += 1 }
        v.name = text(from, i)
        if v.name == "@" { v.all = true }
        if at(i) == UInt8(ascii: "[") {
            let index = i + 1
            while i < c.count, c[i] != UInt8(ascii: "]"), c[i] != UInt8(ascii: "}") { i += 1 }
            let what = text(index, i)
            if what == "@" || what == "*" { v.all = true } else { known = false }
            if at(i) == UInt8(ascii: "]") { i += 1 }
        }
        let op = i
        if at(i) == UInt8(ascii: ":") { i += 1 }
        if [UInt8(ascii: "-"), UInt8(ascii: "="), UInt8(ascii: "+")].contains(at(i)) {
            i += 1
            v.op = text(op, i)
        } else {
            i = op
            // `${x##*/}`, `${x%.ts}`, `${x/a/b}`
            if [UInt8(ascii: "#"), UInt8(ascii: "%"), UInt8(ascii: "/")].contains(at(i)) { i += at(i + 1) == at(i) ? 2 : 1; v.op = text(op, i) } else if at(i) != UInt8(ascii: "}") { known = false }
        }
        var rest = Builder()
        while i < c.count, c[i] != UInt8(ascii: "}") {
            switch c[i] {
            case UInt8(ascii: "'") where !quoted:
                i += 1
                while i < c.count, c[i] != UInt8(ascii: "'") { rest.add(c[i], quoted: true); i += 1 }
                i = min(i + 1, c.count)
            case UInt8(ascii: "\""):
                i += 1
                for p in quotedParts(until: UInt8(ascii: "\"")) { rest.add(p) }
            case UInt8(ascii: "\\") where i + 1 < c.count:
                rest.add(c[i + 1], quoted: true)
                i += 2
            case UInt8(ascii: "`"): rest.add(backticks(quoted: quoted))
            case UInt8(ascii: "$"):
                if let p = dollar(quoted: quoted) { rest.add(p) } else { rest.add(c[i], quoted: quoted); i += 1 }
            default:
                rest.add(c[i], quoted: quoted)
                i += 1
            }
        }
        i = min(i + 1, c.count)
        v.rest = rest.finish()
        v.raw = text(start, i)
        if !known { v.op = "other" }
        return .variable(v)
    }
}

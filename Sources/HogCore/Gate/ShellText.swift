import Foundation

/// Small helpers around words of a shell line; `ShellReader` takes the line itself apart.
enum ShellText {
    /// Every word of a line, for people to read: without the texts of here-documents, comments and operators.
    static func words(_ line: String) -> [String] { words(ShellReader.read(line)) }

    private static func words(_ nodes: [ShellNode]) -> [String] {
        nodes.flatMap { node -> [String] in
            switch node {
            case .command(let c): c.words.map { spelled($0.parts) }
            case .group(let g): words(g.body)
            case .fork: []
            }
        }
    }

    /// Those of its first command.
    static func firstCommand(_ line: String) -> [String] {
        for node in ShellReader.read(line) { if case .command(let c) = node, !c.words.isEmpty { return c.words.map { spelled($0.parts) } } }
        return []
    }

    /// `${x#…}`, `${x##…}`, `${x%…}`, `${x%%…}`: what is left of a word when the part at its beginning, or its end, that fits the pattern is gone. One sign takes the shortest, two the longest.
    static func without(_ op: String, _ pattern: String, _ word: String) -> String {
        let atStart = op.hasPrefix("#"), cuts = atStart ? Array(word.indices) + [word.endIndex] : (Array(word.indices) + [word.endIndex]).reversed()
        for at in op.count == 2 ? cuts.reversed() : cuts {
            let gone = atStart ? word[..<at] : word[at...]
            if fnmatch(pattern, String(gone), 0) == 0 { return String(atStart ? word[at...] : word[..<at]) }
        }
        return word
    }

    /// `${x/a/b}`, and with `all` `${x//a/b}`: the words with the one in place of the other. `nil` = that is no plain piece of text, `${x/%a*/b}`, or a word is not known.
    static func changed(_ words: [String]?, _ change: String?, all: Bool) -> [String]? {
        guard let words, words.count <= 64, let change, let at = change.firstIndex(of: "/"), case let old = change[..<at], !old.isEmpty, !old.contains(where: { "$*?[]#%\\".contains($0) }),
              !words.contains(where: { $0.contains("$") || $0.utf8.count > 1024 }) else { return nil }
        let new = change[change.index(after: at)...]
        return words.map { w in all ? w.replacingOccurrences(of: old, with: new) : w.range(of: old).map { w.replacingCharacters(in: $0, with: new) } ?? w }
    }

    /// What `printf` makes of it: every `%…` takes the next word, and the format goes round until none is left.
    static func printed(_ format: String, _ words: [String]) -> String {
        let format = format.replacingOccurrences(of: "\\n", with: "\n").replacingOccurrences(of: "\\t", with: "\t"), takes = places.all(format).contains { $0[0] != "%%" }
        var left = words[...], out = ""
        repeat {
            out += places.replace(format) { g in g[0] == "%%" ? "%" : left.popFirst() ?? "" }
        } while takes && !left.isEmpty && out.utf8.count < 100_000
        return out
    }
    private static let places = Rx(#"%%|%[-+ #0]*[\d*]*(?:\.\d+)?[a-zA-Z]"#)

    private static func spelled(_ parts: [ShellWord.Part]) -> String {
        parts.map { part in
            switch part {
            case .text(let s, _): s
            case .variable(let v): v.raw
            case .run(let nodes, _): "$(" + words(nodes).joined(separator: " ") + ")"
            case .file(let nodes): "<(" + words(nodes).joined(separator: " ") + ")"
            case .array(let items): "(" + items.map { spelled($0.parts) }.joined(separator: " ") + ")"
            }
        }.joined()
    }

    static func isName(_ s: some StringProtocol) -> Bool {
        guard let first = s.utf8.first, !(0x30...0x39).contains(first) else { return false }
        return s.utf8.allSatisfy(ShellReader.isNameByte)
    }

    /// `NAME=value`, once the shell has worked it out.
    static func assignment(_ word: String) -> (name: String, value: String)? {
        guard let at = word.firstIndex(of: "="), isName(word[..<at]) else { return nil }
        return (String(word[..<at]), String(word[word.index(after: at)...]))
    }

    /// One word as it has to be typed.
    static func quote(_ s: String) -> String {
        !s.isEmpty && s.unicodeScalars.allSatisfy { $0.isASCII && ($0.properties.isAlphabetic || $0.properties.numericType != nil || "_@%+=:,./-".unicodeScalars.contains($0)) }
            ? s : "'" + s.replacingOccurrences(of: "'", with: #"'\''"#) + "'"
    }

    /// `/a/b/x` → `x`.
    static func base(_ path: String) -> String {
        let slash = UInt8(ascii: "/")
        return path.utf8.contains(slash) ? path.utf8.split(separator: slash).last.map { String(Substring($0)) } ?? path : path
    }

    /// Where `path` leads from `cwd`, `.` and `..` taken out. Nothing on disk is asked.
    static func resolve(_ cwd: String, _ path: String, home: String) -> String {
        let p = path == "~" || path.hasPrefix("~/") ? home + path.dropFirst() : path
        var parts: [Substring] = []
        for part in (p.hasPrefix("/") ? p : cwd + "/" + p).utf8.split(separator: UInt8(ascii: "/")).map(Substring.init) where part != "." {
            if part == ".." { _ = parts.popLast() } else { parts.append(part) }
        }
        return "/" + parts.joined(separator: "/")
    }
}

/// A compiled pattern. The patterns are constants of hog, but for one that a command is given (`Everybody.finds`); one that does not compile matches nothing, and a test finds it.
struct Rx: @unchecked Sendable {
    let re: NSRegularExpression?
    let pattern: String

    init(_ pattern: String, _ options: NSRegularExpression.Options = []) {
        self.pattern = pattern
        re = try? NSRegularExpression(pattern: pattern, options: options)
    }

    func test(_ s: String) -> Bool { re?.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) != nil }

    /// How long this thread has worked so far.
    static func workedNs() -> UInt64 { clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) }

    /// For a pattern that somebody else wrote: `nil` when there is no answer by then (`workedNs`), or none at all.
    func test(_ s: String, before end: UInt64) -> Bool? {
        var found: Bool? = false, look = UInt64(0)
        re?.enumerateMatches(in: s, options: [.reportProgress, .reportCompletion], range: NSRange(s.startIndex..., in: s)) { match, flags, stop in
            if match != nil {
                (found, stop.pointee) = (true, true)
            } else if flags.contains(.completed) {
                // It gives up by itself on a pattern that needs too much memory, `((a?){0,1000}){0,1000}`, and says so only here.
                if flags.contains(.internalError) { found = nil }
            } else {
                // This comes along at every letter, and what the thread has worked is slow to ask for. It cannot have worked longer than time has gone by.
                let now = DispatchTime.now().uptimeNanoseconds
                guard now >= look else { return }
                let worked = Self.workedNs()
                if worked > end { (found, stop.pointee) = (nil, true) } else { look = now + (end - worked) }
            }
        }
        return found
    }

    /// Group 0 is the whole match.
    func groups(_ s: String) -> [String?]? {
        re?.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)).map { Self.parts($0, s) }
    }

    func all(_ s: String) -> [[String?]] {
        re?.matches(in: s, range: NSRange(s.startIndex..., in: s)).map { Self.parts($0, s) } ?? []
    }

    func replace(_ s: String, _ with: ([String?]) -> String) -> String {
        guard let re else { return s }
        var out = "", at = s.startIndex
        for m in re.matches(in: s, range: NSRange(s.startIndex..., in: s)) {
            guard let r = Range(m.range, in: s), r.lowerBound >= at else { continue }
            out += s[at..<r.lowerBound]
            out += with(Self.parts(m, s))
            at = r.upperBound
        }
        return out + s[at...]
    }

    private static func parts(_ m: NSTextCheckingResult, _ s: String) -> [String?] {
        (0..<m.numberOfRanges).map { Range(m.range(at: $0), in: s).map { String(s[$0]) } }
    }
}

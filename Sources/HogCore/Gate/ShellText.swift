import Foundation

/// Just enough shell to recognise what a line is going to run. Not a shell: nothing here is ever executed.
enum ShellText {
    /// Replaces the body of every here-document with a mark: text in it is data, not commands.
    static func stripHeredocs(_ s: String) -> String { heredoc.replace(s) { _ in "<<HEREDOC" } }

    /// Takes the bodies out but keeps them: a body may be the script that runs next. The mark is `<<HEREDOC<n>`.
    static func liftHeredocs(_ s: String) -> (text: String, bodies: [String]) {
        var bodies: [String] = []
        let text = heredoc.replace(s) { g in
            bodies.append(g[4] ?? "")
            return "<<HEREDOC\(bodies.count - 1)\(g[3] ?? "")"
        }
        return (text, bodies)
    }

    private static let heredoc = Rx(#"<<-?\s*(['"]?)([A-Za-z0-9_]+)\1([^\n]*)\n([\s\S]*?)\n[ \t]*\2[ \t]*(?=\n|$)"#)

    /// Splits at `&&`, `||`, `;`, `|` and line ends that are not inside quotes. `\` at the end of a line continues it.
    static func segments(_ s: String) -> [String] {
        let c = Array(s.unicodeScalars)
        var out: [String] = [], cur = String.UnicodeScalarView(), quote: Unicode.Scalar?, i = 0
        func next(_ i: Int) -> Unicode.Scalar? { i + 1 < c.count ? c[i + 1] : nil }
        while i < c.count {
            let ch = c[i]
            if let q = quote {
                cur.append(ch)
                if ch == "\\", q == "\"", let n = next(i) { cur.append(n); i += 1 } else if ch == q { quote = nil }
            } else if ch == "\\", let n = next(i) {
                cur.append(ch); cur.append(n); i += 1
            } else if ch == ";" || ch == "\n" || ch == "|" || (ch == "&" && next(i) == "&") {
                out.append(String(cur)); cur = .init()
                if (ch == "&" || ch == "|") && next(i) == ch { i += 1 }
            } else {
                if ch == "\"" || ch == "'" { quote = ch }
                cur.append(ch)
            }
            i += 1
        }
        out.append(String(cur))
        return out.filter { $0.contains { !$0.isWhitespace } }
    }

    /// Words, with quotes and backslashes taken off.
    static func words(_ s: String) -> [String] {
        let c = Array(s.unicodeScalars)
        var out: [String] = [], cur = String.UnicodeScalarView(), started = false, quote: Unicode.Scalar?, i = 0
        while i < c.count {
            let ch = c[i]
            if let q = quote {
                if ch == q { quote = nil } else if ch == "\\", q == "\"", i + 1 < c.count { i += 1; cur.append(c[i]) } else { cur.append(ch) }
            } else if ch == "\"" || ch == "'" {
                quote = ch
                started = true
            } else if ch == "\\", i + 1 < c.count {
                i += 1
                if c[i] != "\n" { cur.append(c[i]); started = true }
            } else if ch.properties.isWhitespace {
                if started { out.append(String(cur)) }
                (cur, started) = (.init(), false)
            } else {
                cur.append(ch)
                started = true
            }
            i += 1
        }
        if started { out.append(String(cur)) }
        return out
    }

    /// One word as it has to be typed.
    static func quote(_ s: String) -> String {
        !s.isEmpty && s.unicodeScalars.allSatisfy { $0.isASCII && ($0.properties.isAlphabetic || $0.properties.numericType != nil || "_@%+=:,./-".unicodeScalars.contains($0)) }
            ? s : "'" + s.replacingOccurrences(of: "'", with: #"'\''"#) + "'"
    }

    /// `/a/b/x` → `x`.
    static func base(_ path: String) -> String { path.split(separator: "/").last.map(String.init) ?? path }

    /// Where `path` leads from `cwd`, `.` and `..` taken out. Nothing on disk is asked.
    static func resolve(_ cwd: String, _ path: String, home: String) -> String {
        let p = path == "~" || path.hasPrefix("~/") ? home + path.dropFirst() : path
        var parts: [Substring] = []
        for part in (p.hasPrefix("/") ? p : cwd + "/" + p).split(separator: "/") where part != "." {
            if part == ".." { _ = parts.popLast() } else { parts.append(part) }
        }
        return "/" + parts.joined(separator: "/")
    }
}

/// A compiled pattern. The patterns are constants of hog; one that does not compile matches nothing, and a test finds it.
struct Rx: @unchecked Sendable {
    let re: NSRegularExpression?
    let pattern: String

    init(_ pattern: String, _ options: NSRegularExpression.Options = []) {
        self.pattern = pattern
        re = try? NSRegularExpression(pattern: pattern, options: options)
    }

    func test(_ s: String) -> Bool { re?.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) != nil }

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

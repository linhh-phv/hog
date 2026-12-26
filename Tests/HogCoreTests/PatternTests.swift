import Foundation
import Testing
@testable import HogCore

/// Every pattern in hog's code, on texts that are made to be hard. One pattern that can read the same quotes in two ways needs twice as long for every pair of them, and a session waits for the gate: with 18 texts in one line
/// of awk that was five seconds and no answer.
@Suite struct PatternTests {
    struct Pattern { var place: String, text: String }

    /// The texts in `Rx(…)`. What is put into one by the code is some number here.
    static func patterns() throws -> [Pattern] {
        let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Sources")
        let files = try #require(FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil)).compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" }
        return try files.flatMap { file -> [Pattern] in
            let code = try String(contentsOf: file, encoding: .utf8)
            return code.components(separatedBy: "Rx(").dropFirst().compactMap { rest in
                let marks = rest.prefix { $0 == "#" }
                guard rest.dropFirst(marks.count).first == "\"", let end = rest.dropFirst(marks.count + 1).range(of: "\"" + marks) else { return nil }
                var text = String(rest[rest.index(rest.startIndex, offsetBy: marks.count + 1)..<end.lowerBound])
                while let gap = text.range(of: "\\\(marks)(") {
                    var depth = 1, at = gap.upperBound
                    while at < text.endIndex, depth > 0 { depth += text[at] == "(" ? 1 : text[at] == ")" ? -1 : 0; at = text.index(after: at) }
                    text.replaceSubrange(gap.lowerBound..<at, with: "501")
                }
                return Pattern(place: file.lastPathComponent, text: text)
            }
        }
    }

    /// How long the worst of these texts takes, in milliseconds of work; no longer than `limit`, by far.
    static func worst(_ pattern: String, limit: Double) -> (ms: Double, text: String) {
        guard let rx = try? NSRegularExpression(pattern: pattern) else { return (0, "") }
        let marks = Set("a1 \"/(=$\\").union(pattern.filter { !$0.isLetter && !$0.isNumber && !"?*+^|".contains($0) }).sorted().map(String.init)
        let words = Set(pattern.replacingOccurrences(of: #"\\[bsSwWdD]"#, with: " ", options: .regularExpression).split { !($0.isLetter || $0 == "-") }.map(String.init).filter { $0.count > 1 }).sorted().prefix(8)
        let fronts = ["", "\"", "/", "$1"] + words.flatMap { [$0, $0 + "("] }, pieces = marks + marks.flatMap { a in marks.map { a + $0 } } + ["\"a\" ", "'a' ", "$1 ", "a=b ", "/a/ ", "a b ", "-a "]
        var worst = (ms: 0.0, text: "")
        for front in fronts {
            for piece in pieces {
                let text = front + String(repeating: piece, count: 26) + "\u{1}", start = Rx.workedNs()
                var calls = 0
                rx.enumerateMatches(in: text, options: .reportProgress, range: NSRange(text.startIndex..., in: text)) { _, _, stop in
                    calls += 1
                    if calls % 256 == 0, Double(Rx.workedNs() - start) / 1e6 > limit { stop.pointee = true }
                }
                let ms = Double(Rx.workedNs() - start) / 1e6
                if ms > worst.ms { worst = (ms, String(text.prefix(60))) }
                if ms > limit { return worst }
            }
        }
        return worst
    }

    @Test func noneOfThemNeedsForEver() async throws {
        let all = try Self.patterns()
        #expect(all.count > 50, "\(all.count)")
        let found = await withTaskGroup(of: String?.self) { group in
            for p in all {
                group.addTask {
                    let w = Self.worst(p.text, limit: 60)
                    return w.ms > 60 ? "\(p.place): \(p.text)\n  on «\(w.text)…»" : nil
                }
            }
            return await group.reduce(into: [String]()) { if let s = $1 { $0.append(s) } }
        }
        #expect(found.isEmpty, "\(found.joined(separator: "\n"))")
        // It does find one: this is what stood there.
        #expect(Self.worst(#"\bsplit\s*\([^()/]*(?:"[^"]*"[^()/]*)*/"#, limit: 60).ms > 60)
    }
}

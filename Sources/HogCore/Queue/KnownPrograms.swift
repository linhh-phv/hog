import Foundation

/// Programs that a command is treated differently for while it runs one, known by name and arguments. Data, like the catalog: one file per family in
/// `Resources/<list>/`, and a local one in `~/.config/hog/<list>.d/` replaces the bundled one with the same id. Each list is read once: whoever watches a command
/// asks about every program it starts.
public struct KnownPrograms: Sendable {
    /// They hold something open outside this machine: a transaction, a lock, a change in several steps. Paused for long they keep others
    /// out over there — a table that stays locked stops everyone who uses it — so a command that runs one is treated with care (`JobGuard`), and is stopped
    /// in an order that lets the other side take back what was half done (`CommandTree.stop`). An upload that arrives whole or not at all does not
    /// belong here. When hog's files are not there (it is being replaced, or was copied without them) the ones that hold locks still count.
    public static let outside = load(.standard("outside"), otherwise: ["psql", "supabase"])
    /// They work a screen as a person would, or measure how long something takes. On a machine that is busy with other things a tap comes too late and a time
    /// says nothing, so others get in more slowly next to them (`Ticket.calm`).
    public static let calm = load(.standard("calm"))

    struct Family: Decodable {
        struct Program: Decodable {
            var name: String
            /// Only when the arguments, joined by spaces, match this pattern.
            var argsMatch: String?
        }
        var id: String
        var programs: [Program]

        static func parse(_ data: Data) throws -> Family {
            let object = try StrictJSON.object(data)
            try StrictJSON.check(object, allowed: ["id", "programs"])
            for p in object["programs"] as? [[String: Any]] ?? [] { try StrictJSON.check(p, allowed: ["name", "args_match"], at: "programs") }
            let f = try StrictJSON.decoder().decode(Family.self, from: data)
            for p in f.programs { if let m = p.argsMatch, Rx(m).re == nil { throw DecodingError.dataCorrupted(.init(codingPath: [], debugDescription: "args_match does not compile: \(m)")) } }
            return f
        }
    }

    /// By program name; no pattern means always.
    private var programs: [String: [Rx?]] = [:]
    public private(set) var warnings: [DataWarning] = []

    /// `otherwise`: the programs that count when there is no data at all.
    public static func load(_ source: DataSource, otherwise: [String] = []) -> KnownPrograms {
        var out = KnownPrograms(), families: [String: Family] = [:]
        let (files, warnings) = source.files()
        out.warnings = warnings
        for f in files {
            do {
                let family = try Family.parse(f.data)
                families[family.id] = family
            } catch { out.warnings.append(DataWarning(file: f.name, message: "skipped: \(error)")) }
        }
        for f in families.values { for p in f.programs { out.programs[p.name, default: []].append(p.argsMatch.map { Rx($0) }) } }
        if families.isEmpty { for name in otherwise { out.programs[name] = [nil] } }
        return out
    }

    /// Many of these tools are scripts: the program is `node`, and the tool is the file it is given, or the package that file is in.
    private static let interpreters = ["node", "bun", "deno", "python", "ruby", "perl"]
    static func isInterpreter(_ name: String) -> Bool { interpreters.contains { name.lowercased().hasPrefix($0) } }

    /// `nil` = cannot tell yet: macOS does not show the arguments of a program that is only just starting.
    func matches(name: String, argv: () -> [String]?) -> Bool? {
        if let rules = programs[name] {
            if rules.contains(where: { $0 == nil }) { return true }
            return argv().map { words in Self.any(rules, Array(words.dropFirst())) }
        }
        guard Self.isInterpreter(name) else { return false }
        guard var words = argv() else { return nil }
        // npm and others write what they do over their own arguments: `npm publish` in one word.
        if let first = words.first, first.contains(" ") { words = first.split(separator: " ").map(String.init) + words.dropFirst() } else { words = Array(words.dropFirst()) }
        // `node --env-file .env node_modules/.bin/prisma migrate deploy`: the first word without a dash may belong to a flag. A tool further on is a path.
        var isFirst = true
        for (at, word) in words.prefix(10).enumerated() where !word.hasPrefix("-") {
            guard isFirst || word.contains("/") else { continue }
            isFirst = false
            let path = word.split(separator: "/").map(String.init)
            guard var file = path.last else { continue }
            if let dot = file.lastIndex(of: "."), dot > file.startIndex { file = String(file[..<dot]) }
            // Not every folder on the way: a project may be called like a tool.
            let package = path.lastIndex(of: "node_modules").flatMap { $0 + 1 < path.count ? path[$0 + 1] : nil }
            if [file, package].contains(where: { tool in tool.flatMap { programs[$0] }.map { Self.any($0, Array(words[(at + 1)...])) } ?? false }) { return true }
        }
        return false
    }

    private static func any(_ rules: [Rx?], _ args: [String]) -> Bool {
        let line = args.joined(separator: " ")
        return rules.contains { $0?.test(line) ?? true }
    }
}

import Foundation

/// One family of heavy tools, from `Resources/queue/<id>.json`: which commands belong to it and how much memory they usually
/// take. Data, like the catalog: a tool hog does not know is a new file, not new code.
public struct HeavyFamily: Decodable, Sendable, Equatable {
    /// When does calling this program count? With none of `first`, `with`, `args_match` set: always, unless it is only asked for
    /// information (`--version`, `--help`…).
    public struct Program: Decodable, Sendable, Equatable {
        public var name: String
        /// Only when its first word that is not a flag is one of these (`swift test`, not `swift package`).
        public var first: [String]?
        /// Only with one of these arguments.
        public var with: [String]?
        /// Not with one of these arguments (instead of the usual `--version`, `--help`…).
        public var unless: [String]?
        /// Only when the arguments, joined by spaces, match this pattern.
        public var argsMatch: String?
        /// A checker: heavy for a folder, a pattern or nothing named; light for a few files named one by one.
        public var wholeTree: Bool?
        /// Flags of a checker that are followed by a value, which is not a file to check.
        public var valueFlags: [String]?
    }

    public var id: String
    public var ramGb: Double
    /// It starts something that stays after the command has ended (a virtual device, containers): the queue cannot hold a place for
    /// it, only refuse to start it when there is no room.
    public var stays: Bool?
    public var what: LocalizedText?
    public var programs: [Program]?
    /// A package script or make target with one of these words in its name (`yarn test:unit`, `make lint`).
    public var scriptWords: [String]?
    /// A script that loads one of these holds a database, a model or a browser in memory.
    public var jsModules: [String]?
    public var pythonModules: [String]?

    static let keys: Set<String> = ["id", "ram_gb", "stays", "what", "programs", "script_words", "js_modules", "python_modules"]
    static let programKeys: Set<String> = ["name", "first", "with", "unless", "args_match", "whole_tree", "value_flags"]

    static func parse(_ data: Data) throws -> HeavyFamily {
        let object = try StrictJSON.object(data)
        try StrictJSON.check(object, allowed: keys)
        for p in object["programs"] as? [[String: Any]] ?? [] { try StrictJSON.check(p, allowed: programKeys, at: "programs") }
        let f = try StrictJSON.decoder().decode(HeavyFamily.self, from: data)
        guard (0.1...1024).contains(f.ramGb) else { throw DecodingError.dataCorrupted(.init(codingPath: [], debugDescription: "ram_gb must be between 0.1 and 1024")) }
        for p in f.programs ?? [] { if let m = p.argsMatch, Rx(m).re == nil { throw DecodingError.dataCorrupted(.init(codingPath: [], debugDescription: "args_match does not compile: \(m)")) } }
        return f
    }
}

/// Every family, ready to look things up in. A local file in `~/.config/hog/queue.d/` replaces the bundled one with the same id.
public struct HeavyTools: Sendable {
    public private(set) var families: [String: HeavyFamily] = [:]
    public private(set) var warnings: [DataWarning] = []

    struct Match: Sendable { var family: String; var program: HeavyFamily.Program; var args: Rx? }
    private(set) var programs: [String: Match] = [:]
    private(set) var scriptWords: [String: String] = [:]
    /// `import`, `require`… of a library that holds a lot in memory. `nil` when no family names one.
    private(set) var js: [(family: String, pattern: Rx)] = []
    private(set) var python: [(family: String, pattern: Rx)] = []
    private(set) var pythonModules: [String: String] = [:]

    public static func load(_ source: DataSource = .standard("queue")) -> HeavyTools {
        var tools = HeavyTools()
        let (files, warnings) = source.files()
        tools.warnings = warnings
        for f in files {
            do {
                let family = try HeavyFamily.parse(f.data)
                tools.families[family.id] = family
            } catch { tools.warnings.append(DataWarning(file: f.name, message: "skipped: \(error)")) }
        }
        tools.index()
        return tools
    }

    private mutating func index() {
        for (id, f) in families.sorted(by: { $0.key < $1.key }) {
            for p in f.programs ?? [] { programs[p.name] = Match(family: id, program: p, args: p.argsMatch.map { Rx($0) }) }
            for w in f.scriptWords ?? [] { scriptWords[w.lowercased()] = id }
            let escape = NSRegularExpression.escapedPattern(for:)
            if let m = f.jsModules, !m.isEmpty {
                js.append((id, Rx(#"(?:from|import|require)\s*\(?\s*['"](?:npm:|https?://[^'"]*/)?(?:"# + m.map(escape).joined(separator: "|") + ")")))
            }
            if let m = f.pythonModules, !m.isEmpty {
                python.append((id, Rx(#"^\s*(import|from)\s+("# + m.map(escape).joined(separator: "|") + #")\b"#, .anchorsMatchLines)))
                for name in m { pythonModules[name] = id }
            }
        }
    }

    public func ramGb(_ family: String, or fallback: Double) -> Double { families[family]?.ramGb ?? fallback }

    /// The family of a package script by the words in its name: `lint:fix`, `type-check`, `e2e_ios`.
    func family(ofScript name: String) -> String? {
        let words = name.lowercased().split(whereSeparator: { ":_.-".contains($0) }).map(String.init)
        return words.lazy.compactMap { scriptWords[$0] }.first
    }
}

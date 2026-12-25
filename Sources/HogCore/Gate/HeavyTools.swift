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
        /// Words that may come before that one, or before the files (`docker compose up`, `vitest run a.test.ts`).
        public var groups: [String]?
        /// After one of these words and the name of a container, what follows runs in there (`docker exec app yarn build`).
        public var inside: [String]?
        /// Only with one of these arguments.
        public var with: [String]?
        /// Not with one of these arguments (instead of the usual `--version`, `--help`…).
        public var unless: [String]?
        /// Only when the arguments, joined by spaces, match this pattern.
        public var argsMatch: String?
        /// A checker: heavy for a folder, a pattern or nothing named; light for a few files named one by one.
        public var wholeTree: Bool?
        /// It takes files to work on: a run of a few needs less than a run of all, and says nothing about it.
        public var namesFiles: Bool?
        /// Flags that are followed by a value, which is neither a word of the program nor a file.
        public var valueFlags: [String]?
        /// When the arguments, joined by spaces, match this pattern, whoever sits at the machine feels it for minutes: an app that is built, a simulator that starts and sets two hundred processes going
        /// at once. A session that works on its own leaves that for when nobody is there (`QueuePolicy.awayHours`).
        public var disturbs: String?

        /// Where its own first word is: after flags, their values, a toolchain (`cargo +nightly build`) and `groups`.
        func command(_ args: [String]) -> Int? {
            var k = 0
            while k < args.count {
                if valueFlags?.contains(args[k]) == true { k += 1 } else if !args[k].hasPrefix("-"), !args[k].hasPrefix("+"), groups?.contains(args[k]) != true { return k }
                k += 1
            }
            return nil
        }

        /// `--config x.js a.ts` → `--config a.ts`
        func withoutValues(_ args: [String]) -> [String] {
            guard let valueFlags else { return args }
            return args.enumerated().filter { i, _ in i == 0 || !valueFlags.contains(args[i - 1]) }.map(\.element)
        }

        /// Arguments that are neither flags nor their values.
        func targets(_ args: [String]) -> [String] { withoutValues(args).filter { !$0.hasPrefix("-") && groups?.contains($0) != true } }

        /// The command that runs in a container, `nil` when this is none of those.
        func inside(_ args: [ShellArg]) -> [ShellArg]? {
            let t = args.map(\.text)
            guard let inside, let k = command(t), inside.contains(t[k]) else { return nil }
            var i = k + 1
            while i < t.count, t[i].hasPrefix("-") { i += valueFlags?.contains(t[i]) == true ? 2 : 1 }
            return Array(args.dropFirst(i + 1))
        }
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
    static let programKeys: Set<String> = ["name", "first", "groups", "inside", "with", "unless", "args_match", "whole_tree", "names_files", "value_flags", "disturbs"]

    static func parse(_ data: Data) throws -> HeavyFamily {
        let object = try StrictJSON.object(data)
        try StrictJSON.check(object, allowed: keys)
        for p in object["programs"] as? [[String: Any]] ?? [] { try StrictJSON.check(p, allowed: programKeys, at: "programs") }
        let f = try StrictJSON.decoder().decode(HeavyFamily.self, from: data)
        guard (0.1...1024).contains(f.ramGb) else { throw DecodingError.dataCorrupted(.init(codingPath: [], debugDescription: "ram_gb must be between 0.1 and 1024")) }
        for p in f.programs ?? [] {
            for (key, m) in [("args_match", p.argsMatch), ("disturbs", p.disturbs)] { if let m, Rx(m).re == nil { throw DecodingError.dataCorrupted(.init(codingPath: [], debugDescription: "\(key) does not compile: \(m)")) } }
        }
        return f
    }
}

/// Every family, ready to look things up in. A local file in `~/.config/hog/queue.d/` replaces the bundled one with the same id.
public struct HeavyTools: Sendable {
    public private(set) var families: [String: HeavyFamily] = [:]
    public private(set) var warnings: [DataWarning] = []

    struct Match: Sendable {
        var family: String
        var program: HeavyFamily.Program
        var args: Rx?
        var disturbing: Rx?

        func disturbs(_ args: [String]) -> Bool { disturbing?.test(args.joined(separator: " ")) ?? false }

        /// Does this call count, by the rules of the family?
        func counts(_ args: [String]) -> Bool {
            let p = program, named = p.first != nil || p.with != nil || self.args != nil
            if let unless = p.unless { if args.contains(where: unless.contains) { return false } }
            // `-v`, `--init`… mean something else to a program with words of its own, `-h` also to `du` and `grep`.
            else if args.contains(where: { named ? $0 == "--help" || ($0 == "-h" && self.args == nil) : HeavyScan.info.contains($0) }) { return false }
            if let first = p.first { guard let k = p.command(args), first.contains(args[k]) else { return false } }
            if let with = p.with { guard args.contains(where: with.contains) else { return false } }
            if let pattern = self.args { guard pattern.test(args.joined(separator: " ")) else { return false } }
            guard p.wholeTree == true else { return true }
            let targets = p.targets(args)
            return targets.isEmpty || targets.contains { $0.contains("*") || !($0.hasPrefix("$") || Self.fileExtension.test($0)) }
        }

        private static let fileExtension = Rx(#"\.[A-Za-z0-9_]+$"#)
    }
    /// One program may belong to several families: `expo export` is a bundle, `expo start --ios` starts a simulator.
    private(set) var programs: [String: [Match]] = [:]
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
            for p in f.programs ?? [] { programs[p.name, default: []].append(Match(family: id, program: p, args: p.argsMatch.map { Rx($0) }, disturbing: p.disturbs.map { Rx($0) })) }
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

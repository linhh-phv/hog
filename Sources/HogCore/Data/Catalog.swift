import Foundation

/// One catalog entry: "what is this, what happens if it stops" (design section 7).
public struct CatalogEntry: Codable, Sendable, Equatable {
    public struct Match: Codable, Sendable, Equatable {
        public var exe: String?
        public var exePathContains: String?
        public var argsContains: String?
        /// The file that the program runs (`node`, a helper of VS Code), and not a word anywhere in its command line: with somebody's work, a path there is what the work is about.
        /// As with `args_contains`, a space at the end stands for the end of the name.
        public var scriptContains: String?
        public var parentCatalog: String?
        public var listensPort: Int?
        public var containerImage: String?
        /// Role from `code --status` (`file-watcher`, `pty-host`…): VS Code helpers with identical arguments.
        public var vscodeRole: String?

        static let keys: Set<String> = ["exe", "exe_path_contains", "args_contains", "script_contains", "parent_catalog", "listens_port", "container_image", "vscode_role"]

        /// Number of conditions: the more specific clause wins when several entries match.
        var specificity: Int {
            [exe != nil, exePathContains != nil, argsContains != nil, scriptContains != nil, parentCatalog != nil, listensPort != nil, containerImage != nil, vscodeRole != nil]
                .filter { $0 }.count
        }

        /// Total length of the text conditions: breaks a specificity tie, so `react-native/cli.js webpack-bundle` beats `metro`.
        var detail: Int {
            (exePathContains?.count ?? 0) + (argsContains?.count ?? 0) + (scriptContains?.count ?? 0) + (containerImage?.count ?? 0)
        }
    }

    public struct Stop: Codable, Sendable, Equatable { public var strategy: StopStrategy }

    public struct Provenance: Codable, Sendable, Equatable {
        public var added: String
        public var source: String
        public var verified: Bool
        static let sources: Set<String> = ["measured", "user", "claude", "docs"]
    }

    public var id: String
    public var name: LocalizedText
    public var family: String
    public var summary: LocalizedText
    public var stopEffect: LocalizedText
    public var respawns: Respawns
    public var stop: Stop
    public var match: [Match]
    public var detachedByDesign: Bool?
    /// Stopping it loses nothing at all, and whoever needs it starts it again: the menu stops it at one press, without asking first. The safety gates are asked all the same.
    /// Named entry by entry; everything else is asked about.
    public var losesNothing: Bool?
    /// For the question before it is stopped: what is lost, and what is not. Where an entry does not say, `stopEffect` is all there is.
    public var loses: LocalizedText?
    public var keeps: LocalizedText?
    public var provenance: Provenance

    static let keys: Set<String> = ["id", "name", "family", "summary", "stop_effect", "respawns", "stop", "match",
                                    "detached_by_design", "loses_nothing", "loses", "keeps", "provenance"]

    /// Started by an editor and of use to nobody else.
    var isEditorHelper: Bool { family == "language-server" || family == "editor" }

    /// How stopping one process of this entry works. For a program its parent starts again (`by-parent`) whose parent has exited the catalog's advice about the parent ("VS Code starts it again",
    /// "restart the TS server") no longer applies (user 2026-11-04): it is an ordinary program, and hog may signal it. That nothing is lost is said only where hog knows it; where somebody may still use
    /// it that is said, and the gates ask first (`Stopper.plan`). Claude sessions hog does not stop, and not by way of what they run in either. `orphan`: `nil` = its parent is there, as far as anybody knows.
    public func stopping(orphan: OrphanUse?, _ lang: Lang) -> (strategy: StopStrategy, respawns: Respawns, effect: String?) {
        guard respawns == .byParent, let orphan else { return (stop.strategy, respawns, stopEffect.text(lang)) }
        let vi = lang == .vi
        return switch orphan {
        case .forgotten: (.signal, .never, vi
            ? "Không mất gì: cửa sổ hay app đã mở nó đã đóng, tắt nó chỉ để lấy lại RAM.\nMở lại dự án thì app tự bật bản mới."
            : "Nothing is lost: the window or app that started it has closed, so stopping it only gives its memory back.\nOpen the project again and the app starts a new one.")
        case .nobody: (.signal, .never, vi
            ? "Cửa sổ hay app đã mở nó đã đóng, nên không có gì bật lại nó. Việc nó đang làm dở, nếu có, sẽ dừng.\nMở lại dự án thì app tự bật bản mới."
            : "The window or app that started it has closed, so nothing starts it again. Whatever it is in the middle of, if anything, stops.\nOpen the project again and the app starts a new one.")
        case .sessions: (.manual, .byParent, vi
            ? "Cửa sổ hay app đã mở nó đã đóng, nhưng còn Claude session chạy bên dưới: dừng nó là dừng luôn session đó.\nĐóng session đó trước, rồi hog dừng được."
            : "The window or app that started it has closed, but a Claude session still runs under it and would stop with it.\nClose that session first, and hog can stop it.")
        case .somebody: (.signal, .byParent, vi
            ? "Thứ đã mở nó đã tắt, nhưng vẫn có thứ khác nối với nó, hoặc nối vào được: ví dụ một cửa sổ editor.\nDừng nó thì thứ đó báo lỗi, hoặc phải bật lại nó."
            : "Whatever started it has closed, but something else is connected to it, or can connect: an editor window, for example.\nWithout it that one fails, or has to start it again.")
        case .unknown: (.signal, .byParent, vi
            ? "Thứ đã mở nó đã tắt, và hog không xem được còn ai dùng nó không.\nNếu còn thì thứ đó báo lỗi, hoặc phải bật lại nó."
            : "Whatever started it has closed, and hog could not see whether anybody still uses it.\nIf so, that one fails, or has to start it again.")
        }
    }
}

/// Who still needs a helper whose parent has exited, from what was measured. It works for whoever started it, and for nobody else as a rule; but one that was started through a script goes on answering
/// its editor, and Claude sessions may run under it.
public enum OrphanUse: Sendable, Equatable {
    /// Nobody, and it has done nothing for a while: a rule has come to that conclusion.
    case forgotten
    /// Nobody; hog has looked at everything it has open. It may still be at something.
    case nobody
    /// Claude sessions run under it.
    case sessions
    /// Somebody talks to it, or can begin to.
    case somebody
    /// Nobody could look everywhere.
    case unknown

    /// `rules`: those that have fired for it. `nil`: its parent is there, or nobody knows whether it is.
    public init?(_ facts: [String: FactValue], rules: [String]) {
        guard facts["orphan"] == .bool(true) else { return nil }
        let sessions = facts["tree.sessions"]?.number, connections = facts["tree.established"]?.number, partner = facts["tree.partner"]
        self = if rules.contains("orphan-quiet") { .forgotten }
            else if (sessions ?? 0) > 0 { .sessions }
            else if (connections ?? 0) > 0 || partner == .bool(true) { .somebody }
            else if sessions == 0, connections == 0, partner == .bool(false) { .nobody }
            else { .unknown }
    }
}

/// What a process looks like to the matcher.
public struct MatchSubject: Sendable {
    public var exeName: String?
    public var exePath: String?
    public var args: String?
    /// The file it runs (`script(of:)`).
    public var script: String?
    public var parentCatalog: String?
    public var listenPorts: [Int]
    public var containerImage: String?
    public var vscodeRole: String?

    public init(exeName: String? = nil, exePath: String? = nil, args: String? = nil, parentCatalog: String? = nil,
                listenPorts: [Int] = [], containerImage: String? = nil, vscodeRole: String? = nil) {
        self.exeName = exeName; self.exePath = exePath; self.args = args; self.parentCatalog = parentCatalog
        self.listenPorts = listenPorts; self.containerImage = containerImage; self.vscodeRole = vscodeRole
    }

    /// A process as macOS lists it: with its arguments one by one, so that it is known which of them it runs.
    public init(exeName: String? = nil, exePath: String? = nil, argv: [String]?, parentCatalog: String? = nil, listenPorts: [Int] = [], vscodeRole: String? = nil) {
        self.init(exeName: exeName, exePath: exePath, args: argv?.joined(separator: " "), parentCatalog: parentCatalog, listenPorts: listenPorts, vscodeRole: vscodeRole)
        script = argv.flatMap(Self.script)
    }

    /// Options of `node` that take the next word with them.
    static let takeAWord: Set<String> = ["-r", "--require", "--import", "--loader", "--experimental-loader", "-C", "--conditions"]
    /// With these it runs a line of code, or nothing.
    static let runNoFile: Set<String> = ["-e", "--eval", "-p", "--print", "-pe", "-c", "--check", "-"]

    /// The file an interpreter runs: its first argument that is no option. An option that nobody here knows and that takes a word makes that word the "file": then nothing is recognised, which costs nothing.
    static func script(_ argv: [String]) -> String? {
        var words = argv.dropFirst()
        while let word = words.popFirst() {
            if word == "--" { return words.first }
            if runNoFile.contains(word) || word.hasPrefix("--eval=") || word.hasPrefix("--print=") { return nil }
            if takeAWord.contains(word) { words = words.dropFirst() } else if !word.hasPrefix("-") { return word }
        }
        return nil
    }
}

public struct Catalog: Sendable {
    public private(set) var entries: [String: CatalogEntry]
    public private(set) var warnings: [DataWarning]

    public init(entries: [CatalogEntry], warnings: [DataWarning] = []) {
        self.entries = Dictionary(entries.map { ($0.id, $0) }, uniquingKeysWith: { _, b in b })
        self.warnings = warnings
    }

    /// Loads bundled entries then local overrides (same id: local wins). Bad files are skipped with a warning.
    public static func load(_ source: DataSource) -> Catalog {
        var entries: [String: CatalogEntry] = [:]
        var (files, warnings) = source.files()
        for file in files {
            do {
                let e = try parse(file.data)
                entries[e.id] = e
                for lang in e.summary.missingLanguages + e.stopEffect.missingLanguages + e.name.missingLanguages + (e.loses?.missingLanguages ?? []) + (e.keeps?.missingLanguages ?? []) {
                    warnings.append(DataWarning(file: file.name, message: "missing \(lang.rawValue) translation"))
                }
            } catch {
                warnings.append(DataWarning(file: file.name, message: "skipped: \(error)"))
            }
        }
        var c = Catalog(entries: Array(entries.values))
        c.warnings = warnings
        return c
    }

    static func parse(_ data: Data) throws -> CatalogEntry {
        let obj = try StrictJSON.object(data)
        try StrictJSON.check(obj, allowed: CatalogEntry.keys)
        for (i, m) in (obj["match"] as? [[String: Any]] ?? []).enumerated() {
            try StrictJSON.check(m, allowed: CatalogEntry.Match.keys, at: "match[\(i)]")
        }
        if let p = obj["provenance"] as? [String: Any] { try StrictJSON.check(p, allowed: ["added", "source", "verified"], at: "provenance") }
        if let s = obj["stop"] as? [String: Any] { try StrictJSON.check(s, allowed: ["strategy"], at: "stop") }
        let e = try StrictJSON.decoder().decode(CatalogEntry.self, from: data)
        guard !e.match.isEmpty, e.match.allSatisfy({ $0.specificity > 0 }) else {
            throw DecodingError.dataCorrupted(.init(codingPath: [], debugDescription: "match must have at least one non-empty clause"))
        }
        guard CatalogEntry.Provenance.sources.contains(e.provenance.source) else {
            throw DecodingError.dataCorrupted(.init(codingPath: [], debugDescription: "unknown provenance.source \(e.provenance.source)"))
        }
        return e
    }

    /// A service that starts when somebody needs it and then serves everybody (Watchman, `tmux`, the server of `adb`): it belongs to no command, not even to
    /// the one that happened to start it. A build daemon (stays by design, and the next build starts another one) is not: it does the work of whoever
    /// calls it, and that is where the memory goes.
    public func isShared(_ s: MatchSubject) -> Bool {
        guard let e = match(s).flatMap({ entries[$0] }) else { return false }
        return e.family != Self.buildDaemon && (e.detachedByDesign == true || e.respawns == .onDemand)
    }

    static let buildDaemon = "build-daemon"

    /// The best-matching entry id: any clause may match (OR); inside a clause all conditions must hold (AND);
    /// the most specific clause wins; ties break by id for determinism.
    public func match(_ s: MatchSubject) -> String? {
        var best: (spec: Int, detail: Int, id: String)?
        for (id, e) in entries {
            for m in e.match where Self.matches(m, s) {
                let key = (m.specificity, m.detail, id)
                if best == nil || key.0 > best!.spec || (key.0 == best!.spec && (key.1 > best!.detail || (key.1 == best!.detail && id < best!.id))) {
                    best = key
                }
            }
        }
        return best?.id
    }

    static func matches(_ m: CatalogEntry.Match, _ s: MatchSubject) -> Bool {
        if let exe = m.exe, s.exeName != exe { return false }
        if let p = m.exePathContains, !(s.exePath?.contains(p) ?? false) { return false }
        // Matched with a space after the command line, so a clause ending in a space ("bin/tsc ") marks the end of a word and
        // still matches the bare command (`node …/bin/tsc`) — but not `tsc-alias` (review + QA 2026-10-28).
        if let a = m.argsContains, !(s.args.map { $0 + " " }?.contains(a) ?? false) { return false }
        if let f = m.scriptContains, !(s.script.map { $0 + " " }?.contains(f) ?? false) { return false }
        if let pc = m.parentCatalog, s.parentCatalog != pc { return false }
        if let port = m.listensPort, !s.listenPorts.contains(port) { return false }
        if let img = m.containerImage {
            // "" means any container (Swift's `contains("")` is false, so it is handled explicitly).
            guard let image = s.containerImage else { return false }
            if !img.isEmpty && !image.contains(img) { return false }
        }
        if let role = m.vscodeRole, s.vscodeRole != role { return false }
        return true
    }
}

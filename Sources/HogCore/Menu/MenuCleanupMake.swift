import Foundation

/// Something that uses a lot and cannot be stopped, from `Resources/notices/<id>.json`: which programs it is, from how much CPU it is worth a line, and what does help. Data,
/// like the catalog.
public struct NoticeEntry: Codable, Sendable, Equatable {
    public var id: String
    public var name: LocalizedText
    /// Programs of macOS by name, as the scan lists them.
    public var processes: [String]
    /// Together they use at least this share of the whole machine.
    public var minCpuPct: Double
    public var detail: LocalizedText
    public var what: LocalizedText
    public var whyNot: LocalizedText
    public var tip: LocalizedText?
    public var settingsUrl: String?
    public var provenance: CatalogEntry.Provenance

    static let keys: Set<String> = ["id", "name", "processes", "min_cpu_pct", "detail", "what", "why_not", "tip", "settings_url", "provenance"]

    /// Bundled entries, then local ones (same id: local wins). A bad file is skipped with a warning.
    public static func load(_ source: DataSource = .standard("notices")) -> (entries: [NoticeEntry], warnings: [DataWarning]) {
        var entries: [String: NoticeEntry] = [:]
        var (files, warnings) = source.files()
        for file in files {
            do {
                let obj = try StrictJSON.object(file.data)
                try StrictJSON.check(obj, allowed: keys)
                let e = try StrictJSON.decoder().decode(NoticeEntry.self, from: file.data)
                // Only pages of System Settings: what a file says is opened when a person presses the button.
                guard e.settingsUrl?.hasPrefix("x-apple.systempreferences:") != false, !e.processes.isEmpty, e.minCpuPct > 0 else {
                    throw DecodingError.dataCorrupted(.init(codingPath: [], debugDescription: "needs processes, a share of the CPU above 0, and a settings_url of System Settings"))
                }
                entries[e.id] = e
                for lang in [e.name, e.detail, e.what, e.whyNot, e.tip].compactMap({ $0 }).flatMap(\.missingLanguages) { warnings.append(DataWarning(file: file.name, message: "missing \(lang.rawValue) translation")) }
            } catch {
                warnings.append(DataWarning(file: file.name, message: "skipped: \(error)"))
            }
        }
        return (entries.values.sorted { $0.id < $1.id }, warnings)
    }
}

extension MenuNotice {
    /// The notices a scan gives rise to: an entry whose programs, among macOS's own, use its share of the CPU or more right now.
    public static func make(overview o: Overview, entries: [NoticeEntry], cores: Int, lang: Lang) -> [MenuNotice] {
        guard let system = o.groups.first(where: { $0.kind == .system }) else { return [] }
        return entries.compactMap { e in
            let its = system.entries.filter { e.processes.contains($0.name) }.sorted { ($0.cpu ?? 0, $1.name) > ($1.cpu ?? 0, $0.name) }
            let cpu = its.compactMap(\.cpu).reduce(0, +)
            guard let top = its.first, cpu >= e.minCpuPct, let name = e.name.text(lang) else { return nil }
            return MenuNotice(id: e.id, name: name, tagText: MenuText.flag(.cpuHigh, lang), measure: MenuText.cores(cpu / 100 * Double(max(1, cores)), of: cores, lang), detail: e.detail.text(lang) ?? "",
                              what: MenuPoint(top.name, e.what.text(lang) ?? ""), whyNot: MenuPoint(MenuText.cannotLead(lang), e.whyNot.text(lang) ?? ""),
                              tip: e.tip?.text(lang).map { MenuPoint(MenuText.tipLead(lang), $0) }, settingsURL: e.settingsUrl, processes: e.processes)
        }
    }
}

extension MenuCleanup {
    /// What macOS would start again has to be taken away from it first; how a Claude session is closed its entry in the catalog says.
    static func closing(_ item: Item, _ catalog: Catalog, _ lang: Lang) -> [String] {
        guard case .string? = item.facts["launchd.label"], let pid = item.pids.first else { return [] }
        return Stopper(catalog: catalog, lang: lang).manualSteps(identity: .process(pid, startSec: 0, startUsec: 0), item: item)
    }

    /// An orphan below this is listed with the other small ones, as one line.
    public static let smallBytes: Int64 = 50 << 20

    /// How much more is available (`MachineState.freePct`) once these are gone, about: what they take in macOS's compressor, by how much smaller things are in there on the whole. What still lies in RAM
    /// changes nothing: macOS could compress it, so it counts as available as it is. Measured on 2026-12-25: 0,9 GB that lay in RAM was stopped, and the level stayed where it was; of 0,9 GB half
    /// compressed, it went up by about what the compressor gave back. `nil` = not measured.
    static func gain(_ pids: [Int32], in s: Snapshot) -> Int64? {
        guard let taken = s.memory.compressorBytes.value, let stored = s.memory.compressedStoredBytes.value, taken >= 0, stored > 0 else { return nil }
        let wanted = Set(pids), squeezed = s.processes.lazy.filter { wanted.contains($0.pid) }.compactMap { p in p.footprintBytes.value.flatMap { f in p.residentRatio.value.map { Double(f) * (1 - min(1, max(0, $0))) } } }
        return squeezed.isEmpty ? nil : Int64(squeezed.reduce(0, +) * min(1, Double(taken) / Double(stored)))
    }

    /// These with everything they have started.
    private static func trees(_ roots: [Int32], _ children: [Int32: [Int32]]) -> [Int32] {
        var found = roots, seen = Set(roots), at = 0
        while at < found.count, found.count < 4096 {
            for child in children[found[at]] ?? [] where seen.insert(child).inserted { found.append(child) }
            at += 1
        }
        return found
    }

    /// "Nên tắt", from what the analyzer concluded (`Overview.cleanups`) and what the catalog says about each thing. Made once for each scan.
    public static func make(_ s: Snapshot, overview o: Overview, catalog: Catalog, lang: Lang) -> [MenuCleanup] {
        let items = Dictionary(s.items.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a }), findings = Dictionary(s.findings.map { ($0.itemId, $0) }, uniquingKeysWith: { a, _ in a })
        let processes = Dictionary(s.processes.compactMap { p in p.itemId.value.map { ($0, p) } }, uniquingKeysWith: { a, _ in a })
        let children = Dictionary(grouping: s.processes.filter { $0.ppid.value != nil }, by: { $0.ppid.value ?? 0 }).mapValues { $0.map(\.pid) }
        var out: [MenuCleanup] = [], small: [(cleanup: MenuCleanup, why: String)] = []
        for c in o.cleanups {
            let item = items[c.itemId], finding = findings[c.itemId], process = processes[c.itemId]
            let entry = (process?.catalogId.value ?? item?.catalogId.value).flatMap { catalog.entries[$0] }
            let isOrphan = process?.orphan.value == true, rules = Set(finding?.rules ?? [])
            let tag: Tag = !rules.isDisjoint(with: ["watchman-no-subscribers", "container-no-clients"]) ? .noClients : isOrphan ? .orphan(count: 1) : c.whyKind == .heavy ? .heavy : c.whyKind == .broken ? .broken : .idle
            let effect = (entry?.stopping(orphan: item.flatMap { OrphanUse($0.facts, rules: finding?.rules ?? []) }, lang).effect ?? finding?.stop.effect ?? "").split(separator: "\n").map(String.init)
            // Only what the rules call "may stop" is offered. Everything else has an owner who may need it, or is something hog does not know: a wrong press costs somebody's work, a missing button nothing.
            let isUnsure = c.verdict != .mayStop
            // One press only for what the catalog names, and only while hog has measured that nobody uses it.
            let losesNothing = entry?.losesNothing == true && c.verdict == .mayStop && !c.manual
            let port = process?.net.listen.map(\.port).min().map { " :\($0)" } ?? "", name = c.name + (c.project.map { " · " + $0 } ?? "")
            // Where the line stands for everything the thing has started, what the rules say about its own size is another number, and is left out.
            let own = item?.footprintBytes.value, other = c.isWhole && c.bytes != own ? own.map { Format.bytes($0, lang) } : nil
            let points = finding.map { Format.points($0.reason).filter { p in other.map { !p.contains($0) } ?? true } }
            let summary = entry?.summary.text(lang)?.split(separator: "\n").first.map(String.init), reason = points.map { $0.joined(separator: " ") }
            // What speaks for it, in the words of the rules: they also say when it is not enough.
            let what = isOrphan && tag != .noClients ? MenuText.orphan(reason, lang) : MenuPoint(entry?.name.text(lang) ?? c.name, [isUnsure ? nil : summary, reason].compactMap { $0 }.joined(separator: " "))
            let loses = isUnsure ? MenuText.stopYourself(container: item?.kind == .container ? item?.label : nil, isManual: c.manual, lang) : losesNothing ? MenuPoint(MenuText.losesNothing(lang), effect.dropFirst().joined(separator: " "))
                : entry?.loses?.text(lang).map { MenuPoint(MenuText.losesLead(lang), $0) } ?? MenuPoint(nil, effect.first ?? "")
            let sheet = losesNothing || isUnsure ? nil : c.manual ? MenuText.closeYourself(name: name, steps: item.map { closing($0, catalog, lang) } ?? [], effect: effect, lang)
                : MenuText.stopCleanup(name: name, loses: entry?.loses?.text(lang), keeps: entry?.keeps?.text(lang), effect: effect, lang)
            // For how long nobody has used a session is why it is listed. Said once, and as its tag: at the end of the words beside a wide button it was cut off.
            let isIdleSession = rules.contains("claude-session-abandoned") && item?.facts["session.idle_s"]?.number != nil && tag == .idle
            let m = MenuCleanup(id: c.itemId, name: name, title: c.project == nil ? nil : c.name, tag: tag, tagText: isIdleSession ? c.why : MenuText.tag(tag, lang),
                                detail: [(c.project ?? MenuText.family(entry?.family)).map { $0 + port }, isIdleSession ? nil : c.why].compactMap { $0 }.joined(separator: " · "),
                                bytes: c.bytes, pids: item?.pids ?? [], what: what, loses: loses, losesNothing: losesNothing, sheet: sheet, manual: c.manual, unsure: isUnsure ? MenuText.label(.unsure, lang) : nil,
                                project: c.project, gainBytes: gain(c.isWhole ? trees(item?.pids ?? [], children) : item?.pids ?? [], in: s))
            if case .orphan = tag, !c.manual, !isUnsure, let bytes = c.bytes, bytes < smallBytes { small.append((m, c.why)) } else { out.append(m) }
        }
        guard small.count > 1 else { return out + small.map { var m = $0.cleanup; m.isSmall = true; return m } }
        // Each of them is next to nothing; together they are one line, and one press.
        let all = small.map(\.cleanup), names = all.map { $0.name.split(separator: " ").first.map(String.init) ?? $0.name }.reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }
        let tag = Tag.orphan(count: all.count), losesNothing = all.allSatisfy(\.losesNothing), whys = Set(small.map(\.why))
        let what = MenuText.smallOrphans(all.count, lang)
        return out + [MenuCleanup(id: "small-orphans", itemIds: all.flatMap(\.itemIds), name: names.prefix(2).joined(separator: " + ") + (names.count > 2 ? " +\(names.count - 2)" : ""), tag: tag,
                                  tagText: MenuText.tag(tag, lang), detail: (whys.count == 1 ? whys.map { $0 } : []).joined() + (whys.count == 1 ? " · " : "") + MenuText.veryLight(lang),
                                  bytes: all.reduce(0) { $0 + ($1.bytes ?? 0) }, pids: all.flatMap(\.pids), what: what,
                                  loses: losesNothing ? (all.first?.loses ?? MenuPoint(MenuText.losesNothing(lang), "")) : MenuText.smallLoss(lang),
                                  losesNothing: losesNothing, sheet: losesNothing ? nil : MenuText.stopCleanup(name: what.lead ?? "", loses: nil, keeps: nil, effect: [], lang), isSmall: true)]
    }
}

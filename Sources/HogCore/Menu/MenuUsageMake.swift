import Foundation

/// How many Claude sessions a scan saw. `unattended`: those that work on their own (`QueuePolicy.unattended`); `nil` = nobody tells them apart here.
public struct MenuSessions: Sendable, Equatable {
    public var all: Int
    public var unattended: Int?
    public init(all: Int, unattended: Int?) { self.all = all; self.unattended = unattended }
}

extension MenuUsage {
    /// From here on something is worth a line, whatever it is.
    static let bigBytes: Int64 = 500 << 20, bigCPUPct = 5.0
    /// `share`: of that. What has a line keeps it down to a little less, or it would come and go with every scan.
    static func isBig(_ line: Line, share: Double = 1) -> Bool { Double(line.bytes ?? 0) >= Double(bigBytes) * share || (line.cpuPct ?? 0) >= bigCPUPct * share }
    static let keepsShare = 0.6
    /// So many lines an opened row shows on the main page (`Row.brief`).
    public static let briefLines = 6

    /// What runs, as the menu lists it: `Overview`'s groups, with three things moved to where a person looks for them. A job of the queue goes to the project it works for, with
    /// everything it started, wherever it was called from; the Claude sessions become one line; and something worth cleaning up gets a line of its own. Whatever moves takes its
    /// numbers along, so all lines still add up to what the machine uses. Made once for each scan: it reads every process of it. `before`: what the last one gave.
    public static func make(_ s: Snapshot, overview o: Overview, queue q: QueueOverview, sessions: MenuSessions? = nil, cleanups: [MenuCleanup] = [], notices: [MenuNotice] = [], before: MenuUsage? = nil,
                            lang: Lang) -> MenuUsage {
        var b = Builder(s, o, lang)

        for c in cleanups.offered where (c.bytes ?? 0) >= MenuAdvice.leastBytes {
            let entry = c.pids.lazy.compactMap { b.entry(of: $0) }.first, taken = b.take(c.pids), kind = c.title ?? c.name, id = "cleanup:" + kind
            guard !taken.pids.isEmpty else { continue }
            b.add(MenuUsage.Line(id: c.id, name: c.name, bytes: taken.bytes, cpuPct: taken.cpuPct, pids: taken.pids, entry: entry),
                  to: id, Row(id: id, kind: .tool, name: kind, bytes: nil, cpuPct: nil, flag: .cleanable, summary: c.detail, advice: c.what, cleanupId: c.id, project: c.project))
            // Two of a kind are one row: there is no room for their projects, and two rows with the same words tell nobody which is which.
            guard var row = b.rows[id], row.lines.count > 1 else { continue }
            (row.name, row.summary, row.advice, row.cleanupId, row.project) = ("\(kind) ×\(row.lines.count)", "", MenuText.severalToCleanUp(lang), nil, nil)
            b.rows[id] = row
        }

        let isTight = o.pressure == .critical || (q.sum.map { $0.freeGb < $0.floorGb } ?? false)
        for c in q.running + q.paused {
            let words = MenuQueue.words(c)
            guard let root = c.rootPid, let project = words.project else { continue }
            let taken = b.take(b.tree(root))
            guard !taken.pids.isEmpty else { continue }
            let id = b.rows.values.first { $0.kind == .project && $0.name.lowercased() == project.lowercased() }?.id ?? "project:" + project
            let names = taken.names.prefix(2).joined(separator: " + ") + (taken.names.count > 2 ? " …" : "")
            b.add(MenuUsage.Line(id: "job:\(c.id)", name: (words.tool ?? c.kind ?? c.name.split(whereSeparator: \.isWhitespace).first.map(String.init) ?? "job") + " · " + names,
                                 bytes: taken.bytes, cpuPct: taken.cpuPct, pids: taken.pids),
                  to: id, Row(id: id, kind: .project, name: project, bytes: nil, cpuPct: nil))
            b.rows[id]?.advice = MenuText.jobsAdvice(lang)
            // Where the memory is while the machine is short of it: in what hog has paused.
            if isTight, c.state == .paused { b.rows[id]?.flag = .ramHigh }
        }

        let own = s.items.filter { $0.kind == .claudeSession }.flatMap(\.pids)
        var count = 0
        for pid in own {
            let project = b.project(of: pid), taken = b.take([pid])
            guard !taken.pids.isEmpty else { continue }
            count += 1
            b.add(MenuUsage.Line(id: "session:\(pid)", name: "Claude session" + (project.map { " · " + $0 } ?? ""), bytes: taken.bytes, cpuPct: taken.cpuPct, pids: taken.pids),
                  to: "sessions", Row(id: "sessions", kind: .sessions, name: "Claude Code", bytes: nil, cpuPct: nil, advice: MenuText.sessionsAdvice(lang)))
        }
        if count > 0 {
            b.rows["sessions"]?.name = "Claude Code ×\(count)"
            b.rows["sessions"]?.summary = MenuText.sessions(count, unattended: sessions?.unattended, lang)
        }

        // The small things together are one row, and it stands last. What is not small gets a row of its own: a simulator with its 236 processes used a fifth of the machine in there, and nobody saw it.
        let had = Set((before?.rows ?? []).map(\.id))
        for line in b.rows.values.filter({ $0.kind == .other }).flatMap(\.lines) {
            let id = "big:" + line.id
            guard isBig(line, share: had.contains(id) ? keepsShare : 1) else { continue }
            let taken = b.take(line.pids)
            guard !taken.pids.isEmpty else { continue }
            b.add(MenuUsage.Line(id: line.id, name: line.name, bytes: taken.bytes, cpuPct: taken.cpuPct, pids: taken.pids, entry: line.entry), to: id,
                  Row(id: id, kind: .app, name: line.entry?.name ?? line.name, bytes: nil, cpuPct: nil))
        }

        var usage = MenuUsage(rows: [])
        if let g = o.groups.first(where: { $0.kind == .system }) {
            var lines = g.entries.map { MenuUsage.Line(id: $0.id, name: $0.name, bytes: $0.bytes, cpuPct: $0.cpu, pids: $0.pids, entry: $0) }
            var system = Row(id: "system", kind: .system, name: MenuText.systemName(lang), bytes: g.bytes > 0 ? g.bytes : nil, cpuPct: g.cpu, hint: MenuText.systemHint(lang))
            // A program of macOS that there is something to say about is told apart from the rest of them.
            for n in notices {
                let its = lines.filter { n.processes.contains($0.name) }, cpu = its.compactMap(\.cpuPct).reduce(0, +)
                guard !its.isEmpty, cpu > 0 else { continue }
                lines.removeAll { n.processes.contains($0.name) }
                system.cpuPct = system.cpuPct.map { $0 - cpu }
                b.rows["notice:" + n.id] = Row(id: "notice:" + n.id, kind: .system, name: n.name, bytes: nil, cpuPct: cpu, flag: .cpuHigh, summary: n.detail, lines: its, advice: n.what)
            }
            // The group counts programs that are too small for a line of their own: together they are one.
            if let all = system.cpuPct, !lines.isEmpty {
                let rest = all - lines.compactMap(\.cpuPct).reduce(0, +)
                if rest >= 0.05 { lines.append(MenuUsage.Line(id: "system:other", name: MenuText.otherLine(lang), bytes: nil, cpuPct: rest)) }
            }
            system.lines = lines
            usage.system = system
        }
        if let rest = o.cpuUnassigned, rest >= 0.005 {
            usage.unassigned = Row(id: "unassigned", kind: .unassigned, name: MenuText.unassignedName(lang), bytes: nil, cpuPct: rest, hint: MenuText.unassignedHint(lang))
        }

        usage.rows = b.rows.values.map { row in
            var row = row
            row.lines.sort { ($0.bytes ?? 0, $0.cpuPct ?? 0, $1.id) > ($1.bytes ?? 0, $1.cpuPct ?? 0, $0.id) }
            if row.kind == .app || row.kind == .other { row.summary = MenuText.processes(row.lines.reduce(0) { $0 + max(1, $1.pids.count) }, lang) }
            if row.kind == .project { row.summary = row.lines.prefix(3).map(\.name).joined(separator: ", ") }
            // An app that takes half of the machine's CPU is worth a look; a project that does is at work.
            if row.flag == nil, row.kind == .app || row.kind == .other, (row.cpuPct ?? 0) >= Overview.heavyCPU { row.flag = .cpuHigh }
            return row
        }
        usage.rows = usage.sorted(by: .ram)
        return usage
    }

    /// The rows while things are moved between them.
    private struct Builder {
        struct Process { var parent: Int32?, bytes: Int64?, cpuPct: Double?, name: String, project: String? }
        struct Taken { var bytes: Int64?, cpuPct: Double?, pids: [Int32] = [], names: [String] = [] }

        var rows: [String: Row] = [:]
        /// The row and the line each process is counted in.
        var place: [Int32: (row: String, line: String)] = [:]
        let processes: [Int32: Process]
        let children: [Int32: [Int32]]

        init(_ s: Snapshot, _ o: Overview, _ lang: Lang) {
            let cores = Double(max(1, s.host.ncpu))
            processes = Dictionary(s.processes.map { ($0.pid, Process(parent: $0.ppid.value, bytes: $0.footprintBytes.value, cpuPct: $0.cpu.totalPct.map { $0 / cores }, name: $0.exe.value ?? "pid \($0.pid)", project: $0.project.value)) },
                                   uniquingKeysWith: { a, _ in a })
            children = Dictionary(grouping: s.processes.filter { $0.ppid.value != nil }, by: { $0.ppid.value ?? 0 }).mapValues { $0.map(\.pid) }
            for g in o.groups where g.kind != .system {
                let kind: Row.Kind = g.kind == .project ? .project : g.kind == .app ? .app : .other
                rows[g.id] = Row(id: g.id, kind: kind, name: g.name, bytes: g.bytes, cpuPct: g.cpu, summary: g.summary,
                                 lines: g.entries.map { e in MenuUsage.Line(id: e.id, name: e.name + (e.pids.count > 1 ? " ×\(e.pids.count)" : ""), bytes: e.bytes, cpuPct: e.cpu, pids: e.pids, entry: e) }, appPath: g.appPath)
                for e in g.entries { for pid in e.pids { place[pid] = (g.id, e.id) } }
            }
        }

        func entry(of pid: Int32) -> Overview.Entry? { place[pid].flatMap { at in rows[at.row]?.lines.first { $0.id == at.line }?.entry } }
        func project(of pid: Int32) -> String? { processes[pid]?.project }

        /// A process and everything under it, as the scan saw them.
        func tree(_ root: Int32) -> [Int32] {
            var found = [root], at = 0, seen: Set<Int32> = [root]
            while at < found.count, found.count < 4096 {
                for child in children[found[at]] ?? [] where seen.insert(child).inserted { found.append(child) }
                at += 1
            }
            return found
        }

        /// Takes these processes out of the lines they are counted in, and says what went with them. One that the scan did not read, or that was taken before, is left out.
        mutating func take(_ pids: [Int32]) -> Taken {
            var taken = Taken(), sizes: [String: Int64] = [:]
            for pid in pids {
                guard let at = place.removeValue(forKey: pid), let p = processes[pid], var row = rows[at.row], let i = row.lines.firstIndex(where: { $0.id == at.line }) else { continue }
                if let b = p.bytes {
                    (row.bytes, row.lines[i].bytes, taken.bytes) = (row.bytes.map { max(0, $0 - b) }, row.lines[i].bytes.map { max(0, $0 - b) }, (taken.bytes ?? 0) + b)
                }
                if let c = p.cpuPct { (row.cpuPct, row.lines[i].cpuPct, taken.cpuPct) = (row.cpuPct.map { $0 - c }, row.lines[i].cpuPct.map { $0 - c }, (taken.cpuPct ?? 0) + c) }
                row.lines[i].pids.removeAll { $0 == pid }
                let left = row.lines[i].pids.count, plain = row.lines[i].entry?.name
                if left == 0 { row.lines.remove(at: i) } else if let plain { row.lines[i].name = plain + (left > 1 ? " ×\(left)" : "") }
                rows[at.row] = row.lines.isEmpty ? nil : row
                taken.pids.append(pid)
                sizes[p.name, default: 0] += p.bytes ?? 0
            }
            taken.names = sizes.sorted { ($0.value, $1.key) > ($1.value, $0.key) }.map(\.key)
            return taken
        }

        /// Adds a line to a row, which is made when it is not there yet; the row's numbers grow by the line's.
        mutating func add(_ line: MenuUsage.Line, to id: String, _ new: @autoclosure () -> Row) {
            var row = rows[id] ?? new()
            if let b = line.bytes { row.bytes = (row.bytes ?? 0) + b }
            if let c = line.cpuPct { row.cpuPct = (row.cpuPct ?? 0) + c }
            row.lines.append(line)
            rows[id] = row
        }
    }
}

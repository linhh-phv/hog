import Darwin
import Foundation

/// A process told apart from any later one that gets the same PID.
public struct ProcessMark: Codable, Sendable, Hashable {
    public var pid: Int32
    public var sec: Int64
    public var usec: Int64
    public init(pid: Int32, sec: Int64, usec: Int64) { self.pid = pid; self.sec = sec; self.usec = usec }

    public init?(living pid: Int32) {
        guard let b = ProcessReader.bsdInfo(pid) else { return nil }
        self.init(pid: pid, sec: b.startSec, usec: b.startUsec)
    }

    public var isAlive: Bool { ProcessMark(living: pid) == self }
}

/// One process of a command's tree. PID + start time is its identity: a reused PID is another process.
public struct TreeMember: Sendable, Equatable {
    public var pid: Int32
    public var ppid: Int32 = 0
    public var startSec: Int64
    public var startUsec: Int64
    public var footprintBytes: Int64
    /// Its own and that of the children it has collected: a command made of many short steps does not look idle.
    public var cpuNs: UInt64
    public var name: String
    /// It holds something open outside this machine, a transaction for example (`KnownPrograms.outside`).
    public var isOutside = false
    /// It works a screen or measures time (`KnownPrograms.calm`).
    public var needsCalm = false
    /// Stopped by a signal at the moment.
    public var isStopped = false

    public var gb: Double { Double(footprintBytes) / 1_073_741_824 }
    /// It would go on with its next line when a step of it ends.
    public var isShell: Bool { ["sh", "bash", "zsh", "dash", "ksh", "tcsh", "csh", "fish"].contains(name) }
}

/// One look at a command.
public struct TreeLook: Sendable, Equatable {
    /// Parents before their children.
    public var members: [TreeMember] = []
    /// Programs that work outside the machine and read what the command writes, but are not part of it: `hog run export | psql`.
    public var beside: [ProcessMark] = []
}

/// Follows a command and everything it started. Children whose parent has exited (macOS hands them to PID 1) stay in the tree:
/// they were seen before, and they still have to be counted and cleaned up. What was never seen under its parent, because everything in
/// between ended at once (`(x &)`, or `nohup x &` as the last thing a shell does), is known by its process group.
public struct ProcessTree: Sendable {
    struct Identity: Hashable, Sendable { var pid: Int32; var sec: Int64; var usec: Int64 }
    struct Row: Sendable {
        var id: Identity
        var ppid: Int32
        var pgid: Int32 = 0
        var isStopped = false
        /// Somebody sits, or sat, at a terminal it is attached to. What Claude Code runs has none.
        var hasTerminal = false
        var mark: ProcessMark { ProcessMark(pid: id.pid, sec: id.sec, usec: id.usec) }
    }

    public let root: Int32
    /// For a root that is not hog's own child: once it has ended, its number can go to another process.
    private let start: Identity?
    /// The process group that is this command's alone. Claude Code gives every shell line one of its own.
    private let group: Int32?
    var seen: Set<Identity> = []
    private let outside: KnownPrograms
    private let calm: KnownPrograms
    /// What the programs seen last time are. Asked again when the name changes: the process has become another program.
    private var known: [Identity: (name: String, isOutside: Bool?)] = [:]
    /// The same for `calm`, of the command's own programs only.
    private var knownCalm: [Identity: (name: String, needsCalm: Bool?)] = [:]
    /// Without a parent: does it belong to somebody else?
    private var apart: [Identity: Bool] = [:]
    /// What works outside beside the command, and when that was looked for: it takes every process of the machine.
    private var beside: (marks: [ProcessMark], at: Double) = ([], -.infinity)
    static let besideMs = 1000.0

    public init(root: Int32, outside: KnownPrograms = .outside, calm: KnownPrograms = .calm) { self.root = root; (start, group, self.outside, self.calm) = (nil, nil, outside, calm) }

    /// `alone`: only what is under `root`, whatever else is in its group.
    public init(_ root: ProcessMark, alone: Bool = false, outside: KnownPrograms = .outside, calm: KnownPrograms = .calm) {
        self.root = 0
        start = Identity(pid: root.pid, sec: root.sec, usec: root.usec)
        group = alone ? nil : Self.ownGroup(of: root)
        (self.outside, self.calm) = (outside, calm)
    }

    /// The group it leads, or the one a leader that has ended left it in. `nil` when others share the group: a command in somebody's
    /// terminal, for example.
    static func ownGroup(of mark: ProcessMark) -> Int32? {
        guard mark.isAlive, let group = ProcessReader.bsdInfo(mark.pid)?.pgid, group > 1 else { return nil }
        return group == mark.pid || !TicketStore.alive(group) ? group : nil
    }

    public mutating func members() -> [TreeMember] { look().members }

    /// Everything still alive, with memory (`phys_footprint`: also what is compressed, swapped out or held by the GPU) and CPU. `closely`: also look for what
    /// works beside it, whenever that was done last.
    public mutating func look(closely: Bool = false) -> TreeLook {
        let rows = Self.table()
        if let start { seen.insert(start) }
        let asked = apart
        var answers: [Identity: Bool] = [:]
        let found = Self.parentsFirst(Self.select(root: root, group: group, leader: start, rows: rows, seen: &seen) { row in
            let own = asked[row.id] ?? Self.belongsToOthers(row.id.pid)
            answers[row.id] = own
            return own
        })
        apart = answers
        let now = Double(clock_gettime_nsec_np(CLOCK_UPTIME_RAW)) / 1e6, again = closely || now - beside.at >= Self.besideMs
        let before = known
        known = [:]
        func worksOutside(_ row: Row, _ name: String, again: Bool = false) -> Bool {
            var isOutside: Bool?
            // `poetry run alembic …` is one Python that becomes another: the same process, the same name, something else to do.
            if let k = before[row.id], k.name == name, !(again && k.isOutside == false && KnownPrograms.isInterpreter(name)) { isOutside = k.isOutside }
            if isOutside == nil { isOutside = outside.matches(name: name) { ProcessReader.procArgs2(row.id.pid)?.argv } }
            known[row.id] = (name, isOutside)
            return isOutside == true
        }
        let calmBefore = knownCalm
        knownCalm = [:]
        let members = found.map { row in
            let r = ProcessReader.rusage(row.id.pid), name = Self.name(row.id.pid)
            let needsCalm = calmBefore[row.id].flatMap { $0.name == name ? $0.needsCalm : nil } ?? calm.matches(name: name) { ProcessReader.procArgs2(row.id.pid)?.argv }
            knownCalm[row.id] = (name, needsCalm)
            return TreeMember(pid: row.id.pid, ppid: row.ppid, startSec: row.id.sec, startUsec: row.id.usec,
                              footprintBytes: r.map { Int64(clamping: $0.ri_phys_footprint) } ?? 0,
                              cpuNs: r.map { ProcessReader.machToNanos($0.ri_user_time &+ $0.ri_system_time &+ $0.ri_child_user_time &+ $0.ri_child_system_time) } ?? 0,
                              name: name, isOutside: worksOutside(row, name, again: again), needsCalm: needsCalm == true, isStopped: row.isStopped)
        }
        if again {
            let mine = Set(found.map(\.id))
            let others = rows.filter { !mine.contains($0.id) && worksOutside($0, Self.name($0.id.pid)) }
            beside = (others.isEmpty || members.isEmpty ? [] : Self.reading(others.map(\.mark), from: Set(members.map(\.pid)), all: rows.map(\.id.pid)), now)
        } else {
            for row in rows { if let k = before[row.id], known[row.id] == nil { known[row.id] = k } }
        }
        return TreeLook(members: members, beside: beside.marks)
    }

    /// Those of `programs` that read, directly or through others (`export | sed | psql`), what `command` writes into a pipe. Not by process group: a script has one group
    /// for everything it runs side by side, and `timeout` gives what it starts another one.
    static func reading(_ programs: [ProcessMark], from command: Set<Int32>, all: [Int32]) -> [ProcessMark] {
        var writers: [UInt64: Set<Int32>] = [:], reads: [Int32: Set<UInt64>] = [:]
        for pid in all {
            for end in ProcessReader.pipes(pid) {
                if end.writes { writers[end.own, default: []].insert(pid) }
                if end.reads { reads[pid, default: []].insert(end.other) }
            }
        }
        return programs.filter { program in
            var seen: Set<Int32> = [program.pid], next = [program.pid]
            while let pid = next.popLast() {
                for writer in (reads[pid] ?? []).flatMap({ writers[$0] ?? [] }) where seen.insert(writer).inserted {
                    if command.contains(writer) { return true }
                    next.append(writer)
                }
            }
            return false
        }
    }

    /// A shell that sees a child stand still may wake it (zsh does, for what it runs in `( )`), so it has to stand first.
    static func parentsFirst(_ rows: [Row]) -> [Row] {
        let pids = Set(rows.map(\.id.pid)), children = Dictionary(grouping: rows, by: \.ppid)
        var out = rows.filter { !pids.contains($0.ppid) }, at = 0
        while at < out.count {
            out += children[out[at].id.pid] ?? []
            at += 1
        }
        return out
    }

    /// What a command started stays the command's when its parent is gone. Unless it is somebody else's: the person's, or a service that everybody uses
    /// from then on (the servers of `adb`, Watchman, `tmux`). A build daemon is not: it does the work of the command that calls it.
    static func belongsToOthers(_ pid: Int32) -> Bool {
        if isPersons(pid) { return true }
        guard let path = ProcessReader.pidPath(pid) else { return false }
        return services.isShared(MatchSubject(exeName: (path as NSString).lastPathComponent, exePath: path, args: ProcessReader.procArgs2(pid)?.argv.joined(separator: " ")))
    }

    static let services = Catalog.load(.standard("catalog"))

    /// An app of the person, though a command may have opened it, or a Claude session. A browser without a window is nobody's app.
    static func isPersons(_ pid: Int32) -> Bool {
        guard let path = ProcessReader.pidPath(pid) else { return false }
        let argv = ProcessReader.procArgs2(pid)?.argv
        return Keeper.isClaude(path, argv: argv) || isInstalledApp(path) && argv?.contains { $0.hasPrefix("--headless") } != true
    }

    /// `/Applications/X.app/Contents/MacOS/X` and the app's helpers. Not everything that lies in such a folder: Xcode brings its own Python (which
    /// is a `Python.app`), an editor its own Java, a container app its command line, and commands run those. Nor apps from anywhere else: a test runner has its
    /// own browser, a project its own Electron.
    static func isInstalledApp(_ path: String) -> Bool {
        let parts = path.split(separator: "/")
        return parts.indices.contains { i in
            guard parts[i].hasSuffix(".app"), i + 3 < parts.count, parts[i + 1] == "Contents",
                  parts[i + 2] == "MacOS" ? i + 4 == parts.count : ["Frameworks", "Helpers", "PlugIns", "XPCServices"].contains(parts[i + 2]) else { return false }
            // `Applications/X.app`, or one or two folders further down: `Applications/Utilities/X.app`.
            return parts[max(0, i - 3)..<i].reversed().prefix { !$0.hasSuffix(".app") }.contains { ["Applications", "CoreServices"].contains($0) }
        }
    }

    /// Pure part: who belongs to the tree. hog itself and PID 1 never do, nor does what belongs to others, with all that is under it.
    static func select(root: Int32, group: Int32? = nil, leader: Identity? = nil, rows: [Row], seen: inout Set<Identity>, me: Int32 = getpid(),
                       belongsToOthers: (Row) -> Bool = { _ in false }) -> [Row] {
        var inside = Set<Int32>()
        // Once the group is gone its number can go to another process, and with it to that one's own group.
        let own = group.flatMap { g in rows.contains { $0.id.pid == g && $0.id != leader } ? nil : g }
        for r in rows where r.id.pid == root || seen.contains(r.id) || (own != nil && r.pgid == own) { inside.insert(r.id.pid) }
        inside.remove(me)
        inside.remove(1)
        func grow(_ set: inout Set<Int32>) {
            var grew = true
            while grew {
                grew = false
                for r in rows where r.id.pid > 1 && r.id.pid != me && !set.contains(r.id.pid) && r.ppid > 1 && set.contains(r.ppid) {
                    set.insert(r.id.pid)
                    grew = true
                }
            }
        }
        var apart = Set(rows.filter { $0.ppid == 1 && inside.contains($0.id.pid) && $0.id != leader && belongsToOthers($0) }.map(\.id.pid))
        if !apart.isEmpty { grow(&apart); inside.subtract(apart) }
        grow(&inside)
        let found = rows.filter { inside.contains($0.id.pid) }
        seen = Set(found.map(\.id))
        return found
    }

    /// Every process of this user: PID, parent, start time. System calls only, and nothing that is not needed for all of them:
    /// this runs up to twenty times a second over hundreds of processes.
    static func table() -> [Row] {
        ProcessReader.allPids().compactMap { pid in
            var info = proc_bsdinfo()
            let size = Int32(MemoryLayout<proc_bsdinfo>.size)
            guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return nil }
            return Row(id: Identity(pid: pid, sec: Int64(info.pbi_start_tvsec), usec: Int64(info.pbi_start_tvusec)),
                       ppid: Int32(bitPattern: info.pbi_ppid), pgid: Int32(bitPattern: info.pbi_pgid), isStopped: info.pbi_status == 4, hasTerminal: info.e_tdev != UInt32.max)  // SSTOP, NODEV
        }
    }

    static func name(_ pid: Int32) -> String {
        var buf = [UInt8](repeating: 0, count: 64)
        let n = proc_name(pid, &buf, UInt32(buf.count))
        return n > 0 ? String(decoding: buf.prefix(Int(n)), as: UTF8.self) : "?"
    }

    /// A process and everything under it, parents first; nothing when it has ended.
    static func below(_ root: ProcessMark, rows: [Row] = table()) -> [ProcessMark] {
        guard let top = rows.first(where: { $0.mark == root }) else { return [] }
        let children = Dictionary(grouping: rows, by: \.ppid)
        var found = [top], seen: Set<Int32> = [top.id.pid], at = 0
        while at < found.count {
            for r in children[found[at].id.pid] ?? [] where seen.insert(r.id.pid).inserted { found.append(r) }
            at += 1
        }
        return found.map(\.mark)
    }

    /// Sends a signal only if the PID is still the same process.
    @discardableResult
    static func send(_ signal: Int32, to m: ProcessMark) -> Bool { m.pid > 1 && m.isAlive && kill(m.pid, signal) == 0 }
}

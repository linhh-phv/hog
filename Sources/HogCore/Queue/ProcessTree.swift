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
    public var startSec: Int64
    public var startUsec: Int64
    public var footprintBytes: Int64
    /// Its own and that of the children it has collected: a command made of many short steps does not look idle.
    public var cpuNs: UInt64
    public var name: String
    /// It is changing something outside this machine right now (see `OutsideWork`).
    public var isOutside = false
    /// Stopped by a signal at the moment.
    public var isStopped = false

    public var gb: Double { Double(footprintBytes) / 1_073_741_824 }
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
    private let outside: OutsideWork
    /// What the programs seen last time are. Asked again when the name changes: the process has become another program.
    private var known: [Identity: (name: String, isOutside: Bool?)] = [:]

    public init(root: Int32, outside: OutsideWork = .shared) { self.root = root; (start, group, self.outside) = (nil, nil, outside) }

    public init(_ root: ProcessMark, outside: OutsideWork = .shared) {
        self.root = 0
        start = Identity(pid: root.pid, sec: root.sec, usec: root.usec)
        group = Self.ownGroup(of: root)
        self.outside = outside
    }

    /// The group it leads, or the one a leader that has ended left it in. `nil` when others share the group: a command in somebody's
    /// terminal, for example.
    static func ownGroup(of mark: ProcessMark) -> Int32? {
        guard mark.isAlive, let group = ProcessReader.bsdInfo(mark.pid)?.pgid, group > 1 else { return nil }
        return group == mark.pid || !TicketStore.alive(group) ? group : nil
    }

    /// Everything still alive, with memory (`phys_footprint`: also what is compressed, swapped out or held by the GPU) and CPU.
    public mutating func members() -> [TreeMember] {
        let rows = Self.table()
        if let start { seen.insert(start) }
        let found = Self.select(root: root, group: group, leader: start, rows: rows, seen: &seen), before = known
        known = [:]
        return found.map { row in
            let r = ProcessReader.rusage(row.id.pid), name = Self.name(row.id.pid)
            var isOutside: Bool?
            if let k = before[row.id], k.name == name { isOutside = k.isOutside }
            if isOutside == nil { isOutside = outside.matches(name: name) { ProcessReader.procArgs2(row.id.pid)?.argv } }
            known[row.id] = (name, isOutside)
            return TreeMember(pid: row.id.pid, startSec: row.id.sec, startUsec: row.id.usec,
                              footprintBytes: r.map { Int64(clamping: $0.ri_phys_footprint) } ?? 0,
                              cpuNs: r.map { ProcessReader.machToNanos($0.ri_user_time &+ $0.ri_system_time &+ $0.ri_child_user_time &+ $0.ri_child_system_time) } ?? 0,
                              name: name, isOutside: isOutside ?? false, isStopped: row.isStopped)
        }
    }

    /// Pure part: who belongs to the tree. hog itself and PID 1 never do.
    static func select(root: Int32, group: Int32? = nil, leader: Identity? = nil, rows: [Row], seen: inout Set<Identity>, me: Int32 = getpid()) -> [Row] {
        var inside = Set<Int32>()
        // Once the group is gone its number can go to another process, and with it to that one's own group.
        let own = group.flatMap { g in rows.contains { $0.id.pid == g && $0.id != leader } ? nil : g }
        for r in rows where r.id.pid == root || seen.contains(r.id) || (own != nil && r.pgid == own) { inside.insert(r.id.pid) }
        inside.remove(me)
        inside.remove(1)
        var grew = true
        while grew {
            grew = false
            for r in rows where r.id.pid > 1 && r.id.pid != me && !inside.contains(r.id.pid) && r.ppid > 1 && inside.contains(r.ppid) {
                inside.insert(r.id.pid)
                grew = true
            }
        }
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

    /// Sends a signal only if the PID is still the same process.
    @discardableResult
    static func send(_ signal: Int32, to m: ProcessMark) -> Bool { m.pid > 1 && m.isAlive && kill(m.pid, signal) == 0 }
}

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
    public var cpuNs: UInt64
    public var name: String

    public var gb: Double { Double(footprintBytes) / 1_073_741_824 }
}

/// Follows a command and everything it started. Children whose parent has exited (macOS hands them to PID 1) stay in the tree:
/// they were seen before, and they still have to be counted and cleaned up.
public struct ProcessTree: Sendable {
    struct Identity: Hashable, Sendable { var pid: Int32; var sec: Int64; var usec: Int64 }
    struct Row: Sendable { var id: Identity; var ppid: Int32 }

    public let root: Int32
    /// For a root that is not hog's own child: once it has ended, its number can go to another process.
    private let start: Identity?
    var seen: Set<Identity> = []

    public init(root: Int32) { self.root = root; start = nil }

    public init(_ root: ProcessMark) {
        self.root = 0
        start = Identity(pid: root.pid, sec: root.sec, usec: root.usec)
    }

    /// Everything still alive, with memory (`phys_footprint`: also what is compressed, swapped out or held by the GPU) and CPU.
    public mutating func members() -> [TreeMember] {
        let rows = Self.table()
        if let start { seen.insert(start) }
        let found = Self.select(root: root, rows: rows, seen: &seen)
        return found.map { row in
            let r = ProcessReader.rusage(row.id.pid)
            return TreeMember(pid: row.id.pid, startSec: row.id.sec, startUsec: row.id.usec,
                              footprintBytes: r.map { Int64(clamping: $0.ri_phys_footprint) } ?? 0,
                              cpuNs: r.map { ProcessReader.machToNanos($0.ri_user_time &+ $0.ri_system_time) } ?? 0, name: Self.name(row.id.pid))
        }
    }

    /// Pure part: who belongs to the tree. hog itself and PID 1 never do.
    static func select(root: Int32, rows: [Row], seen: inout Set<Identity>, me: Int32 = getpid()) -> [Row] {
        var inside = Set<Int32>()
        for r in rows where r.id.pid == root || seen.contains(r.id) { inside.insert(r.id.pid) }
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
                       ppid: Int32(bitPattern: info.pbi_ppid))
        }
    }

    static func name(_ pid: Int32) -> String {
        var buf = [UInt8](repeating: 0, count: 64)
        let n = proc_name(pid, &buf, UInt32(buf.count))
        return n > 0 ? String(decoding: buf.prefix(Int(n)), as: UTF8.self) : "?"
    }

    /// Sends a signal to a member only if the PID is still the same process.
    @discardableResult
    static func send(_ signal: Int32, to m: TreeMember) -> Bool {
        guard m.pid > 1, let now = ProcessReader.bsdInfo(m.pid), now.startSec == m.startSec, now.startUsec == m.startUsec else { return false }
        return kill(m.pid, signal) == 0
    }
}

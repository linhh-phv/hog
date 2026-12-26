import Darwin
import Foundation

/// Raw facts about one process, read with native macOS APIs (design section 3.1).
/// Every field is optional: macOS denies some reads (EPERM for other users' processes) and that is "not measured".
public struct RawProcess: Sendable, Equatable {
    public var pid: Int32
    public var ppid: Int32?
    /// Its process group: what a command started stays in it when the parent in between is gone.
    public var pgid: Int32?
    public var uid: UInt32?
    /// Start time, seconds + microseconds since 1970. Part of the process identity (gate G3).
    public var startSec: Int64?
    public var startUsec: Int64?
    public var exePath: String?
    public var args: [String]?
    public var cwd: String?
    public var footprintBytes: Int64?
    public var residentBytes: Int64?
    /// Total CPU time (user + system), nanoseconds.
    public var cpuTimeNs: UInt64?
    /// The same of all programs it has started that are over, and of theirs.
    public var childCpuNs: UInt64?

    public init(pid: Int32) { self.pid = pid }

    public var startDate: Date? {
        guard let s = startSec else { return nil }
        return Date(timeIntervalSince1970: Double(s) + Double(startUsec ?? 0) / 1_000_000)
    }
}

/// Native reads of per-process information. Pure wrappers: no caching, no interpretation.
public enum ProcessReader {
    /// All PIDs currently known to the kernel.
    public static func allPids() -> [Int32] {
        let estimate = proc_listallpids(nil, 0)
        guard estimate > 0 else { return [] }
        var pids = [Int32](repeating: 0, count: Int(estimate) + 64)
        let n = pids.withUnsafeMutableBytes { proc_listallpids($0.baseAddress, Int32($0.count)) }
        guard n > 0 else { return [] }
        return pids.prefix(Int(n)).filter { $0 > 0 }
    }

    /// Reads everything readable about a process. Missing parts stay `nil`.
    public static func read(_ pid: Int32, includeArgs: Bool = true) -> RawProcess {
        var p = RawProcess(pid: pid)
        if let b = bsdInfo(pid) ?? kinfoProc(pid) {
            p.ppid = b.ppid; p.pgid = b.pgid; p.uid = b.uid; p.startSec = b.startSec; p.startUsec = b.startUsec
        }
        let procArgs = includeArgs ? procArgs2(pid) : nil
        p.exePath = pidPath(pid) ?? procArgs.flatMap { $0.execPath.hasPrefix("/") ? $0.execPath : nil }
        p.args = procArgs?.argv
        p.cwd = cwd(pid)
        if let r = rusage(pid) {
            p.footprintBytes = Int64(clamping: r.ri_phys_footprint)
            p.residentBytes = Int64(clamping: r.ri_resident_size)
            p.cpuTimeNs = machToNanos(r.ri_user_time &+ r.ri_system_time)
            p.childCpuNs = machToNanos(r.ri_child_user_time &+ r.ri_child_system_time)
        }
        return p
    }

    // MARK: - Individual reads

    struct BSDInfo {
        var ppid: Int32, uid: UInt32, startSec: Int64, startUsec: Int64, pgid: Int32
        /// It has ended, and stays in the list until its parent asks how it went.
        var isZombie = false
    }

    /// `proc_pidinfo(PROC_PIDTBSDINFO)`: EPERM for processes of other users.
    static func bsdInfo(_ pid: Int32) -> BSDInfo? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return nil }
        return BSDInfo(ppid: Int32(info.pbi_ppid), uid: info.pbi_uid,
                       startSec: Int64(info.pbi_start_tvsec), startUsec: Int64(info.pbi_start_tvusec), pgid: Int32(bitPattern: info.pbi_pgid), isZombie: Int32(bitPattern: info.pbi_status) == SZOMB)
    }

    /// `sysctl KERN_PROC_PID` (`kinfo_proc`): readable for almost every PID, used when `bsdInfo` is denied.
    static func kinfoProc(_ pid: Int32) -> BSDInfo? {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.size
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        guard sysctl(&mib, UInt32(mib.count), &info, &size, nil, 0) == 0, size > 0 else { return nil }
        let start = info.kp_proc.p_un.__p_starttime
        return BSDInfo(ppid: info.kp_eproc.e_ppid, uid: info.kp_eproc.e_ucred.cr_uid,
                       startSec: Int64(start.tv_sec), startUsec: Int64(start.tv_usec), pgid: info.kp_eproc.e_pgid, isZombie: Int32(info.kp_proc.p_stat) == SZOMB)
    }

    /// The signals it ignores (one started with `nohup` ignores a hang-up) and those it handles itself. `nil` = not known. macOS may take its time to answer.
    static func signals(_ pid: Int32) -> Signals? {
        var info = kinfo_proc(), size = MemoryLayout<kinfo_proc>.size, mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        guard sysctl(&mib, UInt32(mib.count), &info, &size, nil, 0) == 0, size > 0 else { return nil }
        return Signals(ignored: info.kp_proc.p_sigignore, caught: info.kp_proc.p_sigcatch)
    }

    /// One bit for each signal.
    struct Signals: Sendable, Equatable {
        var ignored: UInt32 = 0, caught: UInt32 = 0
        func ignores(_ signal: Int32) -> Bool { ignored & (1 << UInt32(signal - 1)) != 0 }
        func catches(_ signal: Int32) -> Bool { caught & (1 << UInt32(signal - 1)) != 0 }
    }

    /// Resolved executable path. Empty when the binary was deleted or replaced while running.
    static func pidPath(_ pid: Int32) -> String? {
        var buf = [CChar](repeating: 0, count: Int(MAXPATHLEN) * 4)
        let n = proc_pidpath(pid, &buf, UInt32(buf.count))
        guard n > 0 else { return nil }
        return String(decoding: buf.prefix(Int(n)).map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }

    struct ProcArgs { var execPath: String; var argv: [String] }

    /// `sysctl KERN_PROCARGS2`: argc, exec path as passed to execve (not resolved), then argv.
    static func procArgs2(_ pid: Int32) -> ProcArgs? { procArgsBuffer(pid).flatMap(parseProcArgs2) }

    private static func procArgsBuffer(_ pid: Int32) -> [UInt8]? {
        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
        var size = 0
        guard sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > MemoryLayout<Int32>.size else { return nil }
        var buf = [UInt8](repeating: 0, count: size)
        guard sysctl(&mib, 3, &buf, &size, nil, 0) == 0 else { return nil }
        return Array(buf.prefix(size))
    }

    /// Was it started with this in its environment (`NAME=value`)? `nil` when macOS does not say: it hides the environment of its own
    /// programs. The rest of the environment holds secrets and never leaves `environment`.
    static func startedWith(_ setting: String, _ pid: Int32) -> Bool? {
        let wanted = Array(setting.utf8)
        var found = false
        guard environment(pid, { found = $0.elementsEqual(wanted); return !found }) else { return nil }
        return found
    }

    /// What it was started with for these names; only for what is no secret, a number or an id. `nil` when macOS does not say.
    static func settings(_ names: [String], _ pid: Int32) -> [String: String]? {
        var out: [String: String] = [:]
        let wanted = names.map { (name: $0, start: Array(($0 + "=").utf8)) }
        guard environment(pid, { entry in
            if let w = wanted.first(where: { entry.starts(with: $0.start) }), out[w.name] == nil { out[w.name] = String(decoding: entry.dropFirst(w.start.count), as: UTF8.self) }
            return out.count < names.count
        }) else { return nil }
        return out
    }

    /// Goes through its environment as long as `each` says so. False = there is none to see.
    private static func environment(_ pid: Int32, _ each: (ArraySlice<UInt8>) -> Bool) -> Bool {
        guard let buf = procArgsBuffer(pid), let args = parseProcArgs2(buf) else { return false }
        // Program, padding, arguments, then the environment, each one closed by a zero.
        var i = 4 + args.execPath.utf8.count
        while i < buf.count, buf[i] == 0 { i += 1 }
        for _ in args.argv { while i < buf.count, buf[i] != 0 { i += 1 }; i += 1 }
        var some = false
        while i < buf.count {
            guard buf[i] != 0 else { i += 1; continue }
            let start = i
            while i < buf.count, buf[i] != 0 { i += 1 }
            some = some || buf[start..<i].contains(0x3D)
            if !each(buf[start..<i]) { return true }
        }
        return some
    }

    /// Parses the KERN_PROCARGS2 buffer. Exposed for tests.
    static func parseProcArgs2(_ buf: [UInt8]) -> ProcArgs? {
        guard buf.count > 4 else { return nil }
        let argc = buf.withUnsafeBytes { $0.load(as: Int32.self) }
        var i = 4
        func readString() -> String? {
            guard i < buf.count else { return nil }
            let start = i
            while i < buf.count, buf[i] != 0 { i += 1 }
            let s = String(decoding: buf[start..<i], as: UTF8.self)
            return s
        }
        guard let execPath = readString() else { return nil }
        while i < buf.count, buf[i] == 0 { i += 1 }
        var argv: [String] = []
        while argv.count < Int(argc), i < buf.count, let s = readString() {
            argv.append(s)
            i += 1
        }
        return ProcArgs(execPath: execPath, argv: argv)
    }

    private static func descriptors(_ pid: Int32, _ type: Int32) -> [proc_fdinfo] { (descriptors(pid) ?? []).filter { $0.proc_fdtype == UInt32(type) } }

    /// Everything a process has open; `nil` when macOS does not say.
    private static func descriptors(_ pid: Int32) -> [proc_fdinfo]? {
        let each = Int32(MemoryLayout<proc_fdinfo>.stride), need = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, nil, 0)
        guard need > 0 else { return nil }
        var all = [proc_fdinfo](repeating: proc_fdinfo(), count: Int(need / each) + 8)
        let got = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, &all, Int32(all.count) * each)
        return got > 0 ? Array(all.prefix(Int(got / each))) : nil
    }

    /// When a file that one of these processes has open for writing last changed: a log, a journal, a database. `nil` = none of them has one open, or macOS does not say.
    public static func lastWrite(_ pids: [Int32]) -> Date? {
        pids.flatMap { pid in
            descriptors(pid, PROX_FDTYPE_VNODE).compactMap { fd -> Date? in
                var info = vnode_fdinfo()
                let size = Int32(MemoryLayout<vnode_fdinfo>.size)
                guard proc_pidfdinfo(pid, fd.proc_fd, PROC_PIDFDVNODEINFO, &info, size) == size, info.pfi.fi_openflags & UInt32(FWRITE) != 0,
                      mode_t(info.pvi.vi_stat.vst_mode) & S_IFMT == S_IFREG else { return nil }
                return Date(timeIntervalSince1970: Double(info.pvi.vi_stat.vst_mtime) + Double(info.pvi.vi_stat.vst_mtimensec) / 1e9)
            }
        }.max()
    }

    /// The pipes a process has open: its own end, the other one, and what it can do with its own.
    static func pipes(_ pid: Int32) -> [(own: UInt64, other: UInt64, reads: Bool, writes: Bool)] {
        descriptors(pid, PROX_FDTYPE_PIPE).compactMap { fd in
            var info = pipe_fdinfo()
            let size = Int32(MemoryLayout<pipe_fdinfo>.size)
            guard proc_pidfdinfo(pid, fd.proc_fd, PROC_PIDFDPIPEINFO, &info, size) == size else { return nil }
            return (info.pipeinfo.pipe_handle, info.pipeinfo.pipe_peerhandle, info.pfi.fi_openflags & UInt32(FREAD) != 0, info.pfi.fi_openflags & UInt32(FWRITE) != 0)
        }
    }

    /// What a process has open that somebody else may be at the other end of.
    struct Ends: Equatable {
        /// Its ends of pipes and local sockets, and the ends those belong to. One that nobody holds any more is not there.
        var own: Set<UInt64> = [], others: Set<UInt64> = []
        /// It takes connections, over the network or at a local socket.
        var isListening = false
        /// It has a named pipe or a terminal open: somebody may be there, or come, and macOS does not say.
        var isUncertain = false

        mutating func add(_ e: Ends) {
            own.formUnion(e.own); others.formUnion(e.others)
            (isListening, isUncertain) = (isListening || e.isListening, isUncertain || e.isUncertain)
        }
    }

    /// What `lsof` would find it by: its folder, and the ports of its connections, at either end.
    struct Opened: Sendable, Equatable { var cwd: String?, listens: Set<UInt16> = [], talks: Set<UInt16> = [] }

    static func opened(_ pid: Int32) -> Opened {
        var all = Opened(cwd: cwd(pid))
        for s in sockets(pid) {
            if s.isListening { all.listens.insert(s.own) }
            all.talks.formUnion([s.own, s.other].filter { $0 > 0 })
        }
        return all
    }

    /// The near ends of its connections.
    static func connections(_ pid: Int32) -> Set<UInt16> { Set(sockets(pid).filter { $0.other > 0 }.map(\.own)) }

    /// The ports at both ends of every socket of the network; 0 = none.
    private static func sockets(_ pid: Int32) -> [(own: UInt16, other: UInt16, isListening: Bool)] {
        descriptors(pid, PROX_FDTYPE_SOCKET).compactMap { fd in
            var info = socket_fdinfo()
            let size = Int32(MemoryLayout<socket_fdinfo>.size)
            guard proc_pidfdinfo(pid, fd.proc_fd, PROC_PIDFDSOCKETINFO, &info, size) == size, [AF_INET, AF_INET6].contains(info.psi.soi_family) else { return nil }
            // The numbers of both ends are first in either kind.
            let ends = Int32(info.psi.soi_kind) == SOCKINFO_TCP ? info.psi.soi_proto.pri_tcp.tcpsi_ini : info.psi.soi_proto.pri_in
            return (UInt16(truncatingIfNeeded: ends.insi_lport).byteSwapped, UInt16(truncatingIfNeeded: ends.insi_fport).byteSwapped, Int32(info.psi.soi_options) & SO_ACCEPTCONN != 0)
        }
    }

    /// `nil`: macOS does not let anybody look, or there is no such process. What talks to macOS itself does not count. `links`: only pipes and local sockets.
    static func ends(_ pid: Int32, links: Bool = false) -> Ends? {
        guard let open = descriptors(pid) else { return nil }
        var ends = Ends()
        for fd in open {
            switch Int32(bitPattern: fd.proc_fdtype) {
            case PROX_FDTYPE_PIPE:
                var info = pipe_fdinfo()
                let size = Int32(MemoryLayout<pipe_fdinfo>.size)
                guard proc_pidfdinfo(pid, fd.proc_fd, PROC_PIDFDPIPEINFO, &info, size) == size else { continue }
                ends.own.insert(info.pipeinfo.pipe_handle)
                ends.others.insert(info.pipeinfo.pipe_peerhandle)
            case PROX_FDTYPE_SOCKET:
                var info = socket_fdinfo()
                let size = Int32(MemoryLayout<socket_fdinfo>.size)
                guard proc_pidfdinfo(pid, fd.proc_fd, PROC_PIDFDSOCKETINFO, &info, size) == size else { continue }
                ends.isListening = ends.isListening || Int32(info.psi.soi_options) & SO_ACCEPTCONN != 0
                guard info.psi.soi_family == AF_UNIX else { continue }
                ends.own.insert(info.psi.soi_so)
                var un = info.psi.soi_proto.pri_un
                let path = withUnsafePointer(to: &un.unsi_caddr.ua_sun.sun_path) { $0.withMemoryRebound(to: CChar.self, capacity: 104) { String(cString: $0) } }
                if !path.hasPrefix("/var/run/"), !path.hasPrefix("/private/var/run/") { ends.others.insert(un.unsi_conn_so) }
            case PROX_FDTYPE_VNODE where !links:
                var info = vnode_fdinfowithpath()
                let size = Int32(MemoryLayout<vnode_fdinfowithpath>.size)
                guard proc_pidfdinfo(pid, fd.proc_fd, PROC_PIDFDVNODEPATHINFO, &info, size) == size else { continue }
                let kind = mode_t(info.pvip.vip_vi.vi_stat.vst_mode) & S_IFMT
                // The terminal of a tab that is closed has been taken away from it (`revoke`): then there is nothing to read here.
                let isTerminal = kind == S_IFCHR && withUnsafePointer(to: &info.pvip.vip_path) { $0.withMemoryRebound(to: CChar.self, capacity: Int(MAXPATHLEN)) { String(cString: $0) } }.hasPrefix("/dev/tty")
                ends.isUncertain = ends.isUncertain || kind == S_IFIFO || isTerminal
            default: continue
            }
        }
        ends.others.remove(0)
        return ends
    }

    /// Whether somebody outside of these processes talks to them, or can begin to: a language server whose parent has gone may still answer an editor. It is so when the other end of a pipe or a local
    /// socket is open elsewhere, and when they listen. `nil`: nobody could look, or they have something open that does not say.
    public static func hasPartner(_ pids: [Int32]) -> Bool? {
        var all = Ends(), seen = false
        for pid in pids { if let e = ends(pid) { all.add(e); seen = true } }
        guard seen else { return nil }
        if all.isListening || !all.others.isSubset(of: all.own) { return true }
        // Both ends are in here. Every `node` has a few of those for itself; but a server may also have got a copy of the end that its editor holds.
        let its = Set(pids), inside = all.others
        if !inside.isEmpty, allPids().contains(where: { !its.contains($0) && ends($0, links: true)?.own.isDisjoint(with: inside) == false }) { return true }
        return all.isUncertain ? nil : false
    }

    static func cwd(_ pid: Int32) -> String? {
        var info = proc_vnodepathinfo()
        let size = Int32(MemoryLayout<proc_vnodepathinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &info, size) == size else { return nil }
        let path = withUnsafePointer(to: &info.pvi_cdir.vip_path) {
            $0.withMemoryRebound(to: CChar.self, capacity: Int(MAXPATHLEN)) { String(cString: $0) }
        }
        return path.isEmpty ? nil : path
    }

    static func rusage(_ pid: Int32) -> rusage_info_v4? {
        var info = rusage_info_v4()
        let r = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V4, $0) }
        }
        return r == 0 ? info : nil
    }

    static let timebase: mach_timebase_info_data_t = {
        var tb = mach_timebase_info_data_t()
        mach_timebase_info(&tb)
        return tb
    }()

    static func machToNanos(_ t: UInt64) -> UInt64 {
        t.multipliedReportingOverflow(by: UInt64(timebase.numer)).partialValue / UInt64(max(timebase.denom, 1))
    }
}

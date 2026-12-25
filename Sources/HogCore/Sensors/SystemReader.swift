import Darwin
import Foundation

/// Machine-wide numbers read with native APIs (design section 3.1).
public struct RawSystem: Sendable, Equatable {
    public var memTotalBytes: Int64
    public var ncpu: Int
    public var pageSize: Int64
    public var freeBytes: Int64?
    public var wiredBytes: Int64?
    /// Anonymous pages that are not purgeable ("App Memory" in Activity Monitor).
    public var appMemoryBytes: Int64?
    public var compressorBytes: Int64?
    public var compressedStoredBytes: Int64?
    public var swapUsedBytes: Int64?
    public var swapTotalBytes: Int64?
    public var pressureLevel: Int32?
    public var uptimeS: Int64?
    public var load: [Double]?
    public var thermal: ThermalState?

    /// Activity Monitor's "Memory Used": app memory + wired + compressor; `nil` when any part is unknown.
    public var usedBytes: Int64? {
        guard let a = appMemoryBytes, let w = wiredBytes, let c = compressorBytes else { return nil }
        return max(0, a) + w + c
    }

    public init(memTotalBytes: Int64, ncpu: Int, pageSize: Int64) {
        self.memTotalBytes = memTotalBytes; self.ncpu = ncpu; self.pageSize = pageSize
    }
}

public enum SystemReader {
    public static func read() -> RawSystem {
        let pageSize = Int64(getpagesize())
        var s = RawSystem(memTotalBytes: sysctlInt64("hw.memsize") ?? 0,
                          ncpu: Int(sysctlInt32("hw.ncpu") ?? 0),
                          pageSize: pageSize)
        if let vm = vmStatistics() {
            s.freeBytes = Int64(vm.free_count) * pageSize
            s.wiredBytes = Int64(vm.wire_count) * pageSize
            s.appMemoryBytes = Int64(vm.internal_page_count) * pageSize - Int64(vm.purgeable_count) * pageSize
            s.compressorBytes = Int64(vm.compressor_page_count) * pageSize
            s.compressedStoredBytes = Int64(vm.total_uncompressed_pages_in_compressor) * pageSize
        }
        if let sw = swapUsage() {
            s.swapUsedBytes = Int64(sw.xsu_used)
            s.swapTotalBytes = Int64(sw.xsu_total)
        }
        s.pressureLevel = sysctlInt32("kern.memorystatus_vm_pressure_level")
        s.uptimeS = uptime()
        var loads = [Double](repeating: 0, count: 3)
        if getloadavg(&loads, 3) == 3 { s.load = loads }
        s.thermal = thermalNow()
        return s
    }

    /// macOS's thermal assessment: no command, no root, no cost (also read every 10 s for the menu bar icon).
    public static func thermalNow() -> ThermalState? { thermal(ProcessInfo.processInfo.thermalState) }

    public static func thermal(_ t: ProcessInfo.ThermalState) -> ThermalState? {
        switch t {
        case .nominal: .nominal
        case .fair: .fair
        case .serious: .serious
        case .critical: .critical
        @unknown default: nil
        }
    }

    /// Maps the kernel pressure level: 1 normal, 2 warn, 4 critical. Anything else is unknown.
    public static func pressure(_ level: Int32?) -> Pressure? {
        switch level {
        case 1: .normal
        case 2: .warn
        case 4: .critical
        default: nil
        }
    }

    static func vmStatistics() -> vm_statistics64? {
        var stats = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.size / MemoryLayout<integer_t>.size)
        let kr = withUnsafeMutablePointer(to: &stats) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &count)
            }
        }
        return kr == KERN_SUCCESS ? stats : nil
    }

    static func swapUsage() -> xsw_usage? {
        var usage = xsw_usage()
        var size = MemoryLayout<xsw_usage>.size
        return sysctlbyname("vm.swapusage", &usage, &size, nil, 0) == 0 ? usage : nil
    }

    /// Since the machine woke up last, for whatever reason; `nil` = it has not slept since it started.
    static func awakeS() -> Double? {
        var woke = timeval()
        var size = MemoryLayout<timeval>.size
        guard sysctlbyname("kern.waketime", &woke, &size, nil, 0) == 0, woke.tv_sec > 0 else { return nil }
        return max(0, Date().timeIntervalSince1970 - Double(woke.tv_sec) - Double(woke.tv_usec) / 1e6)
    }

    static func uptime() -> Int64? {
        var boot = timeval()
        var size = MemoryLayout<timeval>.size
        guard sysctlbyname("kern.boottime", &boot, &size, nil, 0) == 0 else { return nil }
        return Int64(Date().timeIntervalSince1970) - Int64(boot.tv_sec)
    }

    static func sysctlInt64(_ name: String) -> Int64? {
        var v: Int64 = 0
        var size = MemoryLayout<Int64>.size
        return sysctlbyname(name, &v, &size, nil, 0) == 0 ? v : nil
    }

    /// The chip, as `machdep.cpu.brand_string` names it ("Apple M1 Pro"): picks the SMC temperature keys.
    public static func chipName() -> String? { sysctlString("machdep.cpu.brand_string") }

    static func sysctlString(_ name: String) -> String? {
        var size = 0
        guard sysctlbyname(name, nil, &size, nil, 0) == 0, size > 0 else { return nil }
        var buf = [CChar](repeating: 0, count: size)
        guard sysctlbyname(name, &buf, &size, nil, 0) == 0 else { return nil }
        let s = String(decoding: buf.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
        return s.isEmpty ? nil : s
    }

    static func sysctlInt32(_ name: String) -> Int32? {
        var v: Int32 = 0
        var size = MemoryLayout<Int32>.size
        return sysctlbyname(name, &v, &size, nil, 0) == 0 ? v : nil
    }

    // MARK: - Whole-machine CPU

    public struct CPUTicks: Sendable, Equatable { var user, system, idle, nice: UInt64 }

    /// Asked for once: every call takes one more reference to the port.
    private static let host = mach_host_self()

    /// Of all cores together, core by core. macOS has the sum as well (`host_statistics`), but when it is asked for that a few times a second, by anybody on the machine, it gives the same answer again, and two
    /// equal answers say nothing about the time between them.
    public static func cpuTicks() -> CPUTicks? {
        var cores: natural_t = 0, info: processor_info_array_t?, count: mach_msg_type_number_t = 0
        guard host_processor_info(host, PROCESSOR_CPU_LOAD_INFO, &cores, &info, &count) == KERN_SUCCESS, let info else { return nil }
        defer { vm_deallocate(mach_task_self_, vm_address_t(bitPattern: info), vm_size_t(count) * vm_size_t(MemoryLayout<integer_t>.stride)) }
        let states = Int(CPU_STATE_MAX)
        guard cores > 0, Int(count) >= Int(cores) * states else { return nil }
        func all(_ state: Int32) -> UInt64 { (0..<Int(cores)).reduce(0) { $0 + UInt64(UInt32(bitPattern: info[$1 * states + Int(state)])) } }
        return CPUTicks(user: all(CPU_STATE_USER), system: all(CPU_STATE_SYSTEM), idle: all(CPU_STATE_IDLE), nice: all(CPU_STATE_NICE))
    }

    /// user/sys/idle percentages between two tick samples.
    public static func cpuPercent(from a: CPUTicks, to b: CPUTicks) -> (user: Double, sys: Double, idle: Double)? {
        let user = Double(b.user &- a.user) + Double(b.nice &- a.nice)
        let sys = Double(b.system &- a.system)
        let idle = Double(b.idle &- a.idle)
        let total = user + sys + idle
        guard total > 0 else { return nil }
        return (user / total * 100, sys / total * 100, idle / total * 100)
    }
}

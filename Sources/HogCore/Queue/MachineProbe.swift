import Darwin
import Foundation

/// Reads the numbers the queue decides on. No command is started, ever: when memory runs out, starting one is what hangs.
public struct MachineProbe: Sendable {
    /// Fake numbers for tests (`HOG_QUEUE_TEST`: JSON, or the path of a JSON file that is read again every time, so a test can
    /// change the machine while a command runs). No test depends on how busy the real machine is.
    public struct Fake: Codable, Sendable, Equatable {
        public var freePct: Double?
        public var unusedGb: Double?
        public var pressure: Int?
        public var cpuIdle: Double?
        public var diskGb: Double?
        public var tickMs: Double?
        public var brakeMs: Double?
        public var graceMs: Double?
        /// See `JobGuard.worthStoppingGb`: a test does not have to fill half a gigabyte.
        public var worthGb: Double?
    }

    let fakeSource: String?

    public init(_ environment: [String: String] = ProcessInfo.processInfo.environment) {
        fakeSource = environment["HOG_QUEUE_TEST"].flatMap { $0.isEmpty ? nil : $0 }
    }

    public var fake: Fake? {
        guard let s = fakeSource else { return nil }
        let data = s.hasPrefix("{") ? Data(s.utf8) : FileManager.default.contents(atPath: s) ?? Data()
        return (try? JSONDecoder().decode(Fake.self, from: data)) ?? Fake()
    }

    public static let totalGb: Double = Double(SystemReader.sysctlInt64("hw.memsize") ?? 0) / gib
    static let gib = 1_073_741_824.0

    /// Memory only: three microseconds, so the guard can ask twenty times a second.
    public func memory() -> MachineState {
        if fakeSource != nil {
            let f = fake
            return MachineState(totalGb: 16, freePct: f?.freePct ?? 80, unusedGb: f?.unusedGb, pressure: f?.pressure ?? 1)
        }
        let level = SystemReader.sysctlInt32("kern.memorystatus_level").flatMap { (0...100).contains($0) ? Double($0) : nil }
        let unused = SystemReader.sysctlInt32("vm.page_free_count").map { Double($0) * Double(getpagesize()) / Self.gib }
        return MachineState(totalGb: Self.totalGb, freePct: level, unusedGb: unused, pressure: SystemReader.sysctlInt32("kern.memorystatus_vm_pressure_level").map(Int.init))
    }

    /// Memory, disk and — when asked — the idle CPU over half a second. Load average is not used: macOS counts threads that wait
    /// for the disk, so it reads 38 on a machine that is half idle.
    public func full(cpu: Bool) -> MachineState {
        var m = memory()
        if fakeSource != nil {
            m.cpuIdlePct = fake?.cpuIdle ?? 100
            m.diskFreeGb = fake?.diskGb ?? 100
            return m
        }
        var fs = statfs()
        if statfs(NSHomeDirectory(), &fs) == 0 { m.diskFreeGb = Double(fs.f_bavail) * Double(fs.f_bsize) / Self.gib }
        if cpu, let a = SystemReader.cpuTicks() {
            usleep(500_000)
            if let b = SystemReader.cpuTicks() { m.cpuIdlePct = SystemReader.cpuPercent(from: a, to: b)?.idle }
        }
        return m
    }
}

/// How fast free memory is falling. A level alone reacts too late: 13 GB can go in one second.
public struct FreeTrend: Sendable {
    private var samples: [(ms: Double, free: Double)] = []
    /// Long enough to smooth one odd sample, short enough to see a fall that lasts a second.
    static let windowMs = 1000.0

    public init() {}

    public mutating func add(ms: Double, freePct: Double) {
        if let last = samples.last, ms <= last.ms || ms - last.ms > 5000 { samples.removeAll(keepingCapacity: true) }  // clock moved, or the machine slept
        samples.append((ms, freePct))
        while samples.count > 2, let first = samples.first, ms - first.ms > Self.windowMs { samples.removeFirst() }
    }

    /// Percent points lost per second; 0 when steady or rising, and until there is a quarter of a second to judge by.
    public var fallPerSecond: Double {
        guard let a = samples.first, let b = samples.last, b.ms - a.ms >= 250 else { return 0 }
        return max(0, (a.free - b.free) / (b.ms - a.ms) * 1000)
    }

    /// Seconds until `floor` at the current rate; `nil` when it is not falling.
    public func seconds(until floor: Double) -> Double? {
        guard let now = samples.last?.free, fallPerSecond > 0.5 else { return nil }
        return max(0, now - floor) / fallPerSecond
    }
}

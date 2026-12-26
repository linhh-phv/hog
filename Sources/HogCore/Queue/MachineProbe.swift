import Darwin
import Foundation
import IOKit
import IOKit.ps

/// Reads the numbers the queue decides on. No command is started, ever: when memory runs out, starting one is what hangs.
public struct MachineProbe: Sendable {
    /// Fake numbers for tests (`HOG_QUEUE_TEST`: JSON, or the path of a JSON file that is read again every time, so a test can
    /// change the machine while a command runs). No test depends on how busy the real machine is.
    public struct Fake: Codable, Sendable, Equatable {
        /// What the machine has. A test cannot fill a real one.
        public var totalGb: Double?
        public var freePct: Double?
        public var unusedGb: Double?
        public var pressure: Int?
        /// Below zero: macOS does not say.
        public var cpuIdle: Double?
        /// As on a real machine: what the CPU has left is not known until somebody measures it.
        public var cpuLate: Bool?
        public var diskGb: Double?
        public var tickMs: Double?
        public var brakeMs: Double?
        public var graceMs: Double?
        /// See `JobGuard.worthStoppingGb`: a test does not have to fill half a gigabyte.
        public var worthGb: Double?
        /// For how long nobody has touched the machine.
        public var untouchedS: Double?
        /// A made-up machine keeps the real one awake only when the test says that it is plugged in. `awakeS`: how long after the last command (`StayAwake`).
        public var pluggedIn: Bool?
        public var awakeS: Double?
        /// So many of the network's ports are taken, by this command.
        public var portsTaken: Int?, portsTicket: Int32?
    }

    let fakeSource: String?
    /// Where the keeper writes what it has found out.
    let keeperFile: String

    public init(_ environment: [String: String] = ProcessInfo.processInfo.environment) {
        fakeSource = environment["HOG_QUEUE_TEST"].flatMap { $0.isEmpty ? nil : $0 }
        keeperFile = environment["HOG_KEEPER_FILE"] ?? KeeperPulse.file()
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
            return MachineState(totalGb: f?.totalGb ?? 16, freePct: f?.freePct ?? 80, unusedGb: f?.unusedGb, pressure: f?.pressure ?? 1)
        }
        let level = SystemReader.sysctlInt32("kern.memorystatus_level").flatMap { (0...100).contains($0) ? Double($0) : nil }
        let unused = SystemReader.sysctlInt32("vm.page_free_count").map { Double($0) * Double(getpagesize()) / Self.gib }
        return MachineState(totalGb: Self.totalGb, freePct: level, unusedGb: unused, pressure: SystemReader.sysctlInt32("kern.memorystatus_vm_pressure_level").map(Int.init))
    }

    /// Memory and disk. What a test makes up for the CPU is here too.
    public func full() -> MachineState {
        var m = memory()
        if fakeSource != nil {
            m.cpuIdlePct = fake?.cpuLate == true ? nil : Self.said(fake?.cpuIdle)
            m.diskFreeGb = fake?.diskGb ?? 100
            m.ports = ports()
            return m
        }
        m.ports = ports()
        var fs = statfs()
        if statfs(NSHomeDirectory(), &fs) == 0 { m.diskFreeGb = Double(fs.f_bavail) * Double(fs.f_bsize) / Self.gib }
        return m
    }

    /// See `PortUse.known`.
    func ports() -> PortUse? { fakeSource == nil ? PortUse.known(keeperFile) : fake.flatMap { f in f.portsTaken.map { PortUse(taken: $0, by: "load test", ticket: f.portsTicket) } } }

    /// Does it run on a cable? Not when macOS does not say.
    public func isPluggedIn() -> Bool {
        guard fakeSource == nil else { return fake?.pluggedIn == true }
        guard let sources = IOPSCopyPowerSourcesInfo()?.takeRetainedValue() else { return false }
        return IOPSGetProvidingPowerSourceType(sources)?.takeUnretainedValue() as String? == kIOPMACPowerKey
    }

    /// For how many seconds nobody has touched the keyboard, the mouse or the trackpad; `nil` = not known. A number the kernel keeps: it needs no permission, and nobody learns what was typed. Never longer than
    /// the machine has been awake: with its lid closed it wakes up by itself for a few seconds every quarter of an hour, and what got in there would stand still until the person is back, and go on in front of them.
    public func untouchedS() -> Double? {
        guard fakeSource == nil else { return fake?.untouchedS }
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOHIDSystem"))
        guard service != 0 else { return nil }
        defer { IOObjectRelease(service) }
        let idle = (IORegistryEntryCreateCFProperty(service, "HIDIdleTime" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? NSNumber).map { $0.doubleValue / 1e9 }
        return idle.map { min($0, SystemReader.awakeS() ?? .infinity) }
    }

    /// The idle CPU over the last `ms` or a little more. What `window` does not know yet is waited for here. Load average is not used: macOS counts threads that wait for the disk, so
    /// it reads 38 on a machine that is half idle.
    func cpuIdlePct(_ window: inout CPUWindow, overMs ms: Double) -> Double? {
        fakeSource == nil ? window.measure(overMs: ms, read: Self.cpu) { QueueRunner.sleep(ms: $0) } : Self.said(fake?.cpuIdle)
    }

    private static func said(_ fake: Double?) -> Double? { fake.map { $0 < 0 ? nil : $0 } ?? 100 }

    /// The same for whoever asks only once: it takes that long.
    public func cpuIdlePct(overMs ms: Double) -> Double? {
        var window = CPUWindow()
        return cpuIdlePct(&window, overMs: ms)
    }

    /// One more reading, a few microseconds.
    func note(_ window: inout CPUWindow) { if fakeSource == nil, let now = Self.cpu() { window.add(now) } }

    private static func cpu() -> CPUWindow.Reading? { SystemReader.cpuTicks().map { (Double(clock_gettime_nsec_np(CLOCK_UPTIME_RAW)) / 1e6, $0) } }
}

/// Readings of the CPU over the last few seconds.
struct CPUWindow: Sendable {
    typealias Reading = (ms: Double, ticks: SystemReader.CPUTicks)
    private var readings: [Reading] = []
    /// Whoever waits looks every other second. What was before that is over.
    static let longestMs = 6000.0

    mutating func add(_ now: Reading) {
        readings.removeAll { now.ms - $0.ms > Self.longestMs || $0.ms >= now.ms }
        readings.append(now)
    }

    /// Since the latest reading that is that old; `nil` when there is none. Not since the first one there is: when something has just ended, whoever waits for the CPU should see that
    /// at the next look.
    func idlePct(overMs ms: Double) -> Double? {
        guard let now = readings.last, let then = readings.last(where: { now.ms - $0.ms >= max(ms, 1) }) else { return nil }
        return SystemReader.cpuPercent(from: then.ticks, to: now.ticks)?.idle
    }

    /// Waits until it can say. However long that takes on a choked machine, it is measured from where it began.
    mutating func measure(overMs ms: Double, read: () -> Reading?, sleep: (Double) -> Void) -> Double? {
        guard let now = read() else { return nil }
        add(now)
        if let known = idlePct(overMs: ms) { return known }
        let from = readings.first ?? now
        sleep(max(1, ms - (now.ms - from.ms)))
        guard let after = read() else { return nil }
        add(after)
        return SystemReader.cpuPercent(from: from.ticks, to: after.ticks)?.idle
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

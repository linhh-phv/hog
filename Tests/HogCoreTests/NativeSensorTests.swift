import Foundation
import Testing
@testable import HogCore

/// Spawns a child process owned by the test. Tests never touch processes they did not start.
final class Child {
    let process = Process()

    init(_ path: String, _ args: [String], cwd: URL? = nil) throws {
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = args
        if let cwd { process.currentDirectoryURL = cwd }
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
    }

    var pid: Int32 { process.processIdentifier }

    deinit {
        if process.isRunning { process.terminate(); process.waitUntilExit() }
    }
}

@Suite(.serialized) struct NativeSensorTests {
    @Test func listsOwnProcess() {
        #expect(ProcessReader.allPids().contains(getpid()))
    }

    @Test func readsParentStartCwdPathAndArgs() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("hog-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let before = Date()
        let child = try Child("/bin/sleep", ["30"], cwd: dir)
        Thread.sleep(forTimeInterval: 0.2)

        let p = ProcessReader.read(child.pid)
        #expect(p.ppid == getpid())
        #expect(p.uid == getuid())
        let start = try #require(p.startDate)
        #expect(abs(start.timeIntervalSince(before)) < 5)
        #expect(p.exePath == "/bin/sleep")
        #expect(p.args == ["/bin/sleep", "30"])
        // /var is a symlink to /private/var on macOS; compare resolved paths.
        #expect(p.cwd.map { URL(fileURLWithPath: $0).resolvingSymlinksInPath().path } == dir.resolvingSymlinksInPath().path)
        #expect((p.footprintBytes ?? 0) > 0)
        #expect(p.cpuTimeNs != nil)
    }

    @Test func kinfoFallbackMatchesBsdInfo() throws {
        let child = try Child("/bin/sleep", ["30"])
        Thread.sleep(forTimeInterval: 0.1)
        let a = try #require(ProcessReader.bsdInfo(child.pid))
        let b = try #require(ProcessReader.kinfoProc(child.pid))
        #expect(a.ppid == b.ppid)
        #expect(a.uid == b.uid)
        #expect(a.startSec == b.startSec)
    }

    @Test func kinfoReadsProcessesBsdInfoCannot() throws {
        // launchd (pid 1) belongs to root: PROC_PIDTBSDINFO is denied, kinfo_proc is not.
        #expect(ProcessReader.bsdInfo(1) == nil || getuid() == 0)
        let k = try #require(ProcessReader.kinfoProc(1))
        #expect(k.uid == 0)
        #expect(ProcessReader.read(1).footprintBytes == nil, "rusage of a root process must be unmeasured, not 0")
    }

    @Test func footprintGrowsWhenChildAllocates() throws {
        // perl allocates ~200 MB of real memory, then sleeps.
        let child = try Child("/usr/bin/perl", ["-e", "my $x = 'a' x 200_000_000; sleep 30;"])
        var footprint: Int64 = 0
        for _ in 0..<50 {
            Thread.sleep(forTimeInterval: 0.1)
            footprint = ProcessReader.read(child.pid).footprintBytes ?? 0
            if footprint > 150_000_000 { break }
        }
        #expect(footprint > 150_000_000)
    }

    @Test func parsesProcArgs2Buffer() throws {
        var buf: [UInt8] = []
        withUnsafeBytes(of: Int32(2)) { buf += $0 }
        buf += Array("./mysleep".utf8) + [0, 0, 0]
        buf += Array("./mysleep".utf8) + [0] + Array("5".utf8) + [0]
        buf += Array("HOME=/x".utf8) + [0]
        let parsed = try #require(ProcessReader.parseProcArgs2(buf))
        #expect(parsed.execPath == "./mysleep")
        #expect(parsed.argv == ["./mysleep", "5"])
    }
}

@Suite struct SystemReaderTests {
    @Test func readsMachineNumbers() throws {
        let s = SystemReader.read()
        #expect(s.memTotalBytes > 1_000_000_000)
        #expect(s.ncpu > 0)
        #expect(s.pageSize > 0)
        #expect(s.wiredBytes != nil)
        #expect(s.compressorBytes != nil)
        #expect(s.swapTotalBytes != nil)
        #expect(SystemReader.pressure(s.pressureLevel) != nil)
        #expect(s.load?.count == 3)
    }

    @Test func compressorMatchesVmStat() throws {
        let before = SystemReader.read(), out = try run("/usr/bin/vm_stat"), after = SystemReader.read()
        let pages = try #require(out.split(separator: "\n").first { $0.contains("Pages occupied by compressor") }
            .flatMap { Int64($0.split(separator: ":").last!.trimmingCharacters(in: .whitespaces).dropLast()) })
        let fromVmStat = pages * before.pageSize, native = try [#require(before.compressorBytes), #require(after.compressorBytes)].sorted()
        // It is read in between, and on a busy machine that may be a second and some hundred MB: in the range of the two, and 10 % more.
        let more = max(fromVmStat / 10, 64 * 1024 * 1024)
        #expect(fromVmStat >= native[0] - more && fromVmStat <= native[1] + more, "\(native) and \(fromVmStat)")
    }

    @Test func pressureMapping() {
        #expect(SystemReader.pressure(1) == .normal)
        #expect(SystemReader.pressure(2) == .warn)
        #expect(SystemReader.pressure(4) == .critical)
        #expect(SystemReader.pressure(nil) == nil)
        #expect(SystemReader.pressure(3) == nil)
    }

    /// What the queue goes by when somebody waits: the last few seconds, not one moment.
    @Test func theCPUOfTheLastSeconds() {
        var window = CPUWindow()
        func add(_ idle: UInt64, _ busy: UInt64, at ms: Double) { window.add((ms, .init(user: busy, system: 0, idle: idle, nice: 0))) }
        #expect(window.idlePct(overMs: 500) == nil)
        add(0, 0, at: 1000)
        #expect(window.idlePct(overMs: 500) == nil, "one reading says nothing")
        add(40, 60, at: 1500)
        #expect(window.idlePct(overMs: 500) == 40)
        add(60, 340, at: 4000)
        #expect(window.idlePct(overMs: 3000) == 15, "a calm moment is not a calm machine")
        add(60, 540, at: 5000)
        add(160, 540, at: 6000)
        #expect(window.idlePct(overMs: 500) == 100, "something has just ended: that shows at once")
        #expect(window.idlePct(overMs: 3000) == 20, "unless it has to be calm for a while")
        #expect(window.idlePct(overMs: 9000) == nil, "nobody has looked for so long")
        add(260, 540, at: 7100)
        #expect(window.idlePct(overMs: 5600) != nil && window.idlePct(overMs: 5601) == nil, "what was before that is over")
        add(900, 900, at: 60_000)
        #expect(window.idlePct(overMs: 500) == nil, "nor for a minute")
        add(950, 950, at: 60_000)
        #expect(window.idlePct(overMs: 0) == nil)
    }

    /// Whoever has just come has to wait until it can say, and on a choked machine that takes as long as it takes.
    @Test func theCPUIsWatchedForAsLongAsItTakes() {
        /// A fifth of the CPU is idle. `slow`: how much longer every sleep takes than asked for.
        func measure(_ window: inout CPUWindow, from start: Double, overMs: Double, slow: Double = 0, fails: Bool = false) -> (idle: Double?, slept: Double) {
            var ms = start, slept = 0.0
            let idle = window.measure(overMs: overMs, read: { fails && slept > 0 ? nil : (ms, .init(user: UInt64(ms * 4), system: 0, idle: UInt64(ms), nice: 0)) }, sleep: { slept += $0; ms += $0 + slow })
            return (idle, slept)
        }
        var window = CPUWindow()
        let first = measure(&window, from: 10_000, overMs: 3000)
        #expect(first.idle == 20 && first.slept == 3000)
        let again = measure(&window, from: 15_000, overMs: 3000)
        #expect(again.idle == 20 && again.slept == 0, "it has waited, so it knows")
        var fresh = CPUWindow()
        let choked = measure(&fresh, from: 10_000, overMs: 3000, slow: 20_000)
        #expect(choked.idle == 20 && choked.slept == 3000, "that long nobody remembers anything, and it is not taken for an idle machine")
        var broken = CPUWindow()
        #expect(measure(&broken, from: 10_000, overMs: 500, fails: true).idle == nil, "not measured")
    }

    /// Asked twenty times a second, macOS gives the same sum again and again, and hog would not know what the CPU does just when many commands wait for it.
    @Test func theTicksOfTheCPUMoveHoweverOftenOneAsks() throws {
        var last: UInt64 = 0
        for n in 0..<20 {
            let t = try #require(SystemReader.cpuTicks()), sum = t.user + t.system + t.idle + t.nice
            #expect(sum > last, "reading \(n)")
            last = sum
            usleep(50_000)
        }
    }

    @Test func aMachineIsNotAwakeForLongerThanItRuns() throws {
        let up = Double(try #require(SystemReader.uptime()))
        #expect(SystemReader.awakeS().map { $0 >= 0 && $0 <= up + 5 } != false)
        #expect(MachineProbe([:]).untouchedS().map { $0 >= 0 && $0 <= (SystemReader.awakeS() ?? .infinity) + 1 } != false)
    }

    @Test func cpuPercentFromTicks() throws {
        let a = SystemReader.CPUTicks(user: 100, system: 50, idle: 850, nice: 0)
        let b = SystemReader.CPUTicks(user: 200, system: 100, idle: 1700, nice: 0)
        let p = try #require(SystemReader.cpuPercent(from: a, to: b))
        #expect(abs(p.user - 10) < 0.001 && abs(p.sys - 5) < 0.001 && abs(p.idle - 85) < 0.001)
        #expect(SystemReader.cpuPercent(from: a, to: a) == nil)
    }

    func run(_ path: String, _ args: [String] = []) throws -> String {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = args
        let pipe = Pipe()
        p.standardOutput = pipe
        try p.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return String(decoding: data, as: UTF8.self)
    }
}

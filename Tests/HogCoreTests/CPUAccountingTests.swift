import Darwin
import Foundation
import Testing
@testable import HogCore

@Suite struct CPUAccountingTests {
    let since = Date(timeIntervalSince1970: 1000)

    func p(_ pid: Int32, parent: Int32, start: Int64 = 1, own: UInt64?, children: UInt64 = 0) -> RawProcess {
        var p = RawProcess(pid: pid)
        (p.ppid, p.startSec, p.startUsec, p.cpuTimeNs, p.childCpuNs) = (parent, start, 0, own, own == nil ? nil : children)
        return p
    }
    func used(_ before: [RawProcess], _ after: [RawProcess]) -> [Int32: [UInt64]] {
        func table(_ v: [RawProcess]) -> [Int32: RawProcess] { Dictionary(uniqueKeysWithValues: v.map { ($0.pid, $0) }) }
        return CPUAccounting.used(before: table(before), after: table(after), since: since).mapValues { [$0.own, $0.finished] }
    }

    @Test func whatIsThereBothTimesCountsByItself() {
        #expect(used([p(5, parent: 1, own: 100)], [p(5, parent: 1, own: 130)]) == [5: [30, 0]])
        #expect(used([p(5, parent: 1, own: 100)], [p(5, parent: 1, own: 90)]) == [5: [0, 0]], "a clock that goes back is nothing used")
        #expect(used([p(5, parent: 1, own: nil)], [p(5, parent: 1, own: nil)]).isEmpty, "not readable")
        #expect(used([p(5, parent: 1, own: nil)], [p(5, parent: 1, own: 400)]) == [:], "it is older than the first look, and nobody knows how much of that is new")
    }

    @Test func whatStartedInBetweenCountsWhole() {
        #expect(used([], [p(5, parent: 1, start: 1000, own: 70, children: 20)]) == [5: [70, 20]])
        #expect(used([p(5, parent: 1, own: 900)], [p(5, parent: 1, start: 1001, own: 70)]) == [5: [70, 0]], "somebody else with the same number")
    }

    /// A shell that runs one compiler after the other.
    @Test func whatEndedInBetweenIsInItsParentsTime() {
        #expect(used([p(5, parent: 1, own: 10, children: 1000)], [p(5, parent: 1, own: 12, children: 1300)]) == [5: [2, 300]], "nobody ever saw them")
        // One of them had run for a while already: that was counted when it was used.
        #expect(used([p(5, parent: 1, own: 10), p(6, parent: 5, own: 250)], [p(5, parent: 1, own: 10, children: 290)]) == [5: [0, 40]])
        // Its own programs have ended with it.
        #expect(used([p(5, parent: 1, own: 10), p(6, parent: 5, own: 100, children: 50), p(7, parent: 6, own: 30)], [p(5, parent: 1, own: 10, children: 200)]) == [5: [0, 20]])
        // It is over, but nobody has asked for its result yet: its time comes later, and is not taken from anybody.
        #expect(used([p(5, parent: 1, own: 10), p(6, parent: 5, own: 250)], [p(5, parent: 1, own: 15)]) == [5: [5, 0]])
        #expect(used([p(6, parent: 7, own: 5), p(7, parent: 6, own: 5)], []) == [:], "a circle ends")
    }

    /// For real: a shell that burns the CPU in programs that live for a few milliseconds each.
    @Test func aScanSeesThem() throws {
        let sh = Process()
        sh.executableURL = URL(fileURLWithPath: "/bin/sh")
        sh.arguments = ["-c", "while :; do /usr/bin/perl -e '$i = 0; $i++ while $i < 300000'; done"]
        try sh.run()
        defer { sh.terminate(); sh.waitUntilExit() }
        usleep(200_000)
        let before = Scanner.readAll(includeArgs: false), since = Date()
        usleep(1_500_000)
        let u = try #require(CPUAccounting.used(before: before, after: Scanner.readAll(includeArgs: false), since: since)[sh.processIdentifier])
        #expect(u.finished > 4 * u.own && u.finished > 50_000_000, "\(u)")
        #expect(Double(u.finished) < 1.6e9 * 1.5, "one after the other: no more than the time that has passed")
    }

    // MARK: macOS's own

    @Test func psNamesWhatHogMayNotRead() {
        let text = """
              1     0     0   2:05.10 /sbin/launchd
            137     1     0 125:01.20 /System/Library/Frameworks/CoreServices.framework/Support/mds stores
            400     1   501   0:01.00 /usr/bin/mine
            401     1    88   1:02:03.50 /usr/sbin/WindowServer
            402     1     0   0:00,07 /usr/libexec/comma
            nonsense
            403     1     0   -:-- /usr/libexec/odd
            404    77     0   0:00.03 /bin/ps
        """
        let p = PsParser.others(text, except: 501, parent: 77)
        #expect(p.count == 4 && p[1] == .init(name: "launchd", cpuNs: 125_100_000_000))
        #expect(p[137]?.name == "mds stores" && p[137]?.cpuNs == 7_501_200_000_000 && p[401]?.cpuNs == 3_723_500_000_000 && p[402]?.cpuNs == 70_000_000)
    }

    /// Eight cores, 400 of 800 % in use: 120 by a program of a project and 60 by what it had started, the rest by others.
    func machine(_ others: [Int32: (name: String, pct: Double)]?) -> Scan {
        var a = RawProcess(pid: 100)
        (a.ppid, a.uid, a.footprintBytes, a.exePath, a.cwd, a.startSec) = (1, getuid(), 300_000_000, "/usr/local/bin/builder", "/", 1)
        var scan = Scan(system: RawSystem(memTotalBytes: 16 << 30, ncpu: 8, pageSize: 16384), cpu: CPUSplit(user: 40, sys: 10, idle: 50), processes: [100: a], cpuNowPct: [100: 120], launchd: [:])
        (scan.cpuFinishedPct, scan.othersCpuPct) = ([100: 60], others)
        return scan
    }

    @Test func everyLineTogetherIsWhatTheMachineDid() throws {
        let analyzer = CPUThermalTests().analyzer
        func overview(_ scan: Scan) -> Overview { Overview.make(analyzer.analyze(scan), catalog: analyzer.catalog) }
        func sum(_ o: Overview) -> Double { o.groups.reduce(o.cpuUnassigned ?? 0) { $0 + ($1.cpu ?? 0) } }

        let known = overview(machine([1: ("mds_stores", 90), 2: ("mds_stores", 30), 3: ("WindowServer", 40), 4: ("tiny", 0.2)]))
        #expect(known.cpuUsed == 50 && abs(sum(known) - 50) < 0.01, "\(sum(known))")
        let system = try #require(known.groups.last)
        #expect(system.kind == .system && abs((system.cpu ?? 0) - 160.2 / 8) < 0.01 && system.entries.map(\.name) == ["mds_stores", "WindowServer"] && system.entries[0].cpu == 15)
        #expect(abs((known.cpuUnassigned ?? 0) - 59.8 / 8) < 0.01, "the kernel, and what nobody saw")
        #expect(known.groups.first { $0.kind == .other }?.cpu == 22.5, "a program with what it started")

        let tooMuch = overview(machine([1: ("mds_stores", 700)]))
        #expect(abs(sum(tooMuch) - 50) < 0.01 && tooMuch.cpuUnassigned == 0, "never more than there was")
        let unknown = overview(machine(nil))
        #expect(abs(sum(unknown) - 50) < 0.01 && unknown.cpuUnassigned == nil && unknown.groups.last?.entries.isEmpty == true, "no answer from ps: all of it is the system's")
    }
}

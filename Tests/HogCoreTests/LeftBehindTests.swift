import Darwin
import Foundation
import Testing
@testable import HogCore

/// "Nên dọn" is what nobody seems to need any more. Each of these stood on it, on a real machine, while somebody was using it.
@Suite struct LeftBehindTests {
    let now = Date(timeIntervalSince1970: 1_792_990_000)
    let analyzer: Analyzer = {
        let bundled = { (k: String) in DataSource(bundledDirectory: DataSource.standard(k).bundledDirectory, localDirectory: nil) }
        return Analyzer(catalog: .load(bundled("catalog")), rules: .load(bundled("rules")), explain: .load(bundled("explain")), lang: .en)
    }()

    func p(_ pid: Int32, _ ppid: Int32, _ exe: String, mb: Int64 = 100, residentMb: Int64? = nil, ageH: Double = 5, cpuSec: Double = 1, childCpuSec: Double = 0, group: Int32? = nil) -> RawProcess {
        var r = RawProcess(pid: pid)
        (r.ppid, r.pgid, r.uid, r.exePath, r.args, r.cwd) = (ppid, group ?? pid, 501, exe, [exe], "/Users/me/code/web-app")
        (r.startSec, r.startUsec) = (Int64(now.timeIntervalSince1970 - ageH * 3600), 0)
        (r.footprintBytes, r.residentBytes) = (mb << 20, (residentMb ?? mb) << 20)
        (r.cpuTimeNs, r.childCpuTimeNs) = (UInt64(cpuSec * 1e9), UInt64(childCpuSec * 1e9))
        return r
    }

    func scan(_ processes: [RawProcess], connectionsOf: [Int32]? = [], cpuNow: [Int32: Double] = [:], queue: [Ticket]? = []) -> Scan {
        let all = [p(1, 0, "/sbin/launchd"), p(20, 1, "/usr/local/bin/hog")] + processes
        var s = Scan(takenAt: now, home: "/Users/me", selfPid: 20, selfUid: 501, system: RawSystem(memTotalBytes: 17_179_869_184, ncpu: 8, pageSize: 16384),
                     processes: Dictionary(uniqueKeysWithValues: all.map { ($0.pid, $0) }), cpuNowPct: cpuNow, launchd: [:],
                     network: connectionsOf.map { .init(listening: [:], connections: $0.map { .init(pid: $0, localPort: 5432, remotePort: 50_000) }) })
        s.queue = queue
        return s
    }

    func look(_ s: Scan, _ pid: Int32) throws -> (finding: Finding?, item: Item, offered: Bool) {
        let shot = analyzer.analyze(s), item = try #require(shot.items.first { $0.pids == [pid] })
        return (shot.findings.first { $0.itemId == item.id }, item, Overview.make(shot, catalog: analyzer.catalog).cleanups.contains { $0.itemId == item.id })
    }

    /// A PostgreSQL that a test suite used all the time: one process for each visitor, gone when the visitor is, and nothing left in the server's own numbers.
    @Test func aServerIsJudgedTogetherWithWhatItStarts() throws {
        let server = "/opt/homebrew/bin/postgres"
        let forgotten = try look(scan([p(500, 1, server, cpuSec: 2), p(501, 500, server)]), 500)
        #expect(forgotten.finding?.rules == ["orphan-quiet"] && forgotten.finding?.verdict == .mayStop && forgotten.offered)

        let worked = try look(scan([p(500, 1, server, cpuSec: 2, childCpuSec: 900), p(501, 500, server)]), 500)
        #expect(worked.finding == nil && !worked.offered, "5 % of a core for five hours, all of it in processes that are over")
        let works = try look(scan([p(500, 1, server, cpuSec: 2), p(501, 500, server, cpuSec: 1), p(502, 501, server, cpuSec: 900)]), 500)
        #expect(works.finding == nil, "or in one two steps below")
        let used = try look(scan([p(500, 1, server, cpuSec: 2), p(501, 500, server)], connectionsOf: [501]), 500)
        #expect(used.finding == nil && used.item.facts["net.established"] == .int(0) && used.item.facts["tree.established"] == .int(1))
        let unknown = try look(scan([p(500, 1, server, cpuSec: 2)], connectionsOf: nil), 500)
        #expect(unknown.finding == nil && unknown.item.facts["tree.established"] == .null, "nobody could count the connections: no reason to say there are none")
    }

    /// 900 watches 901, which runs a test (902); 903 lost its parent on the way and stayed in the group, with a child of its own.
    func job(began: Double = 5) -> [RawProcess] {
        [p(900, 20, "/usr/local/bin/hog", mb: 8), p(901, 900, "/bin/bash", ageH: began), p(902, 901, "/opt/homebrew/bin/deno", mb: 2000, ageH: 1, cpuSec: 3500, group: 901),
         p(903, 1, "/opt/homebrew/bin/node", mb: 300, group: 901), p(904, 903, "/opt/homebrew/bin/node", mb: 300, residentMb: 5, group: 904)]
    }

    func ticket(_ state: Ticket.State = .running, began: Double = 5, beat: Double? = nil) -> Ticket {
        let nowMs = now.timeIntervalSince1970 * 1000
        return Ticket(id: 900, state: state, at: nowMs, ram: 2, name: "deno test", beat: beat ?? nowMs, root: ProcessMark(pid: 901, sec: Int64(now.timeIntervalSince1970 - began * 3600), usec: 0))
    }

    @Test func whatAJobRunsIsNeverLeftBehind() throws {
        let busy: [Int32: Double] = [902: 95]
        for (pid, why) in [(Int32(902), "the test itself"), (903, "its parent is gone, its group is not"), (904, "under that one")] {
            let l = try look(scan(job(), cpuNow: busy, queue: [ticket()]), pid)
            #expect(!l.offered && l.item.facts["queue.job"] == .bool(true) && l.finding?.verdict != .mayStop, "\(why)")
            #expect(l.item.protection.value?.rules.contains("protect-queue-job") == true && l.item.protection.value?.level == .soft, "\(why): stopping it asks first")
        }
        #expect(Analyzer.jobPids(scan(job(), queue: [ticket()]), [900: [901], 901: [902], 903: [904]]) == [900, 901, 902, 903, 904])
        // Nobody's job: it only waits, or the number belongs to somebody else by now.
        for (t, why) in [(ticket(.waiting), "waits"), (ticket(began: 9, beat: 0), "another process has its PID")] {
            #expect(try look(scan(job(), cpuNow: busy, queue: [t]), 903).offered, "\(why)")
        }
        #expect(try look(scan(job(began: 9), queue: [ticket(began: 9, beat: 0)]), 903).offered == false, "known by when it began, though its watcher has not written for long")
        let blind = try look(scan(job(), cpuNow: busy, queue: nil), 903)
        #expect(!blind.offered && blind.item.protection.value?.rules.contains("protect-queue-job") == true, "nobody could read the queue: as if it were one")
    }

    @Test func untouchedMeansOldAndStill() throws {
        func rules(_ q: RawProcess, cpuNow: Double?) throws -> [String] {
            try look(scan([q], cpuNow: cpuNow.map { [q.pid: $0] } ?? [:]), q.pid).finding?.rules ?? []
        }
        let tool = "/opt/homebrew/bin/tool"
        #expect(try rules(p(600, 20, tool, mb: 900, residentMb: 9), cpuNow: 0.2) == ["dormant-large"])
        #expect(try rules(p(600, 20, tool, mb: 900, residentMb: 9, ageH: 0.2), cpuNow: 0.2).isEmpty, "just started: most of what draws has little in RAM")
        #expect(try rules(p(600, 20, tool, mb: 900, residentMb: 9), cpuNow: 15).isEmpty, "at work")
        #expect(try rules(p(600, 20, tool, mb: 900, residentMb: 9), cpuNow: nil).isEmpty, "not measured")
    }

    @Test func bigOrBusyIsNoReasonByItself() {
        func offered(_ rules: [String], _ facts: [String: FactValue] = [:], _ level: ProtectionLevel? = nil, _ strategy: StopStrategy = .signal) -> Bool {
            let item = Item(id: "a", kind: .process, label: "tool", pids: [1], protection: level.map { Protection(level: $0, rules: ["protect"]) }, facts: facts)
            return Overview.isLeftBehind(Finding(itemId: "a", verdict: .watch, confidence: .low, rules: rules, reason: "r", evidence: [:], unmeasured: [],
                                                 stop: StopAdvice(strategy: strategy, respawns: nil, effect: "e")), item)
        }
        #expect(!offered(["memory-heavy"]) && !offered(["cpu-heavy"]) && !offered(["cpu-heavy", "memory-heavy"]))
        #expect(offered(["memory-heavy"], ["orphan": .bool(true)]) && offered(["dormant-large", "memory-heavy"]), "nobody left, or untouched for long")
        let stuck: [String: FactValue] = ["age_s": .int(7200), "cpu.avg_pct": .double(96)]
        #expect(offered(["cpu-heavy"], stuck) && !offered(["memory-heavy"], stuck))
        #expect(!offered(["cpu-heavy"], stuck.merging(["owner.busy": .bool(true)]) { $1 }), "the session it belongs to is at work")
        #expect(!offered(["cpu-heavy"], stuck.merging(["age_s": .int(600)]) { $1 }) && !offered(["cpu-heavy"], stuck.merging(["cpu.avg_pct": .double(20)]) { $1 }))
        #expect(!offered(["dormant-large"], [:], .hard), "macOS's own: hog would refuse")
        #expect(offered(["dormant-large"], [:], .hard, .manual) && offered(["dormant-large"], [:], .soft), "a person closes it, or is asked")
        #expect(!offered(["dormant-large"], ["queue.job": .bool(true)]))
    }

    @Test func aScanLeavesTheQueueAsItIs() throws {
        let dir = NSTemporaryDirectory() + "hog-peek-\(UUID().uuidString)", store = TicketStore(directory: dir)
        defer { chmod(dir, 0o700); try? FileManager.default.removeItem(atPath: dir) }
        #expect(store.peek() == [], "never used")
        #expect(store.prepare())
        // Nobody has this PID: `all()` clears such a ticket away.
        #expect(store.save(Ticket(id: 99_999_990, state: .running, at: 0, ram: 1, name: "gone")))
        try Data("{".utf8).write(to: URL(fileURLWithPath: dir + "/77.json"))
        #expect(store.peek()?.map(\.id) == [99_999_990] && store.peek()?.count == 1, "looked at twice, still there")
        #expect(store.all().isEmpty && store.peek() == [])
        chmod(dir, 0)
        #expect(store.peek() == nil, "there, and cannot be read")
    }

    @Test func readsTheGroupAndTheWorkOfFinishedChildren() throws {
        let before = ProcessReader.read(getpid(), includeArgs: false)
        #expect(before.pgid == getpgrp())
        #expect(Command.run("/bin/sh", ["-c", "i=0; while [ $i -lt 60000 ]; do i=$((i+1)); done"], timeout: 60)?.status == 0)
        let after = ProcessReader.read(getpid(), includeArgs: false)
        #expect(try #require(after.childCpuTimeNs) > (try #require(before.childCpuTimeNs)) + 5_000_000, "the loop took more than five milliseconds")
    }
}

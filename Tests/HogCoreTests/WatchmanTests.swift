import Darwin
import Foundation
import Testing
@testable import HogCore

/// "Tắt" stops Watchman at one press, because it loses nothing: so it has to be the right one, and nobody may be waiting for it.
@Suite(.serialized) final class WatchmanTests {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("hog-watchman-\(UUID().uuidString)")

    init() throws { try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true) }
    deinit { try? FileManager.default.removeItem(at: dir) }

    /// A `watchman` command whose server has this PID. It writes down when it is asked to shut down, and does.
    func locator(pid: Int32, subscriptions: String = "[]", subscribers: String = "[]") throws -> CommandLocator {
        let fake = dir.appendingPathComponent("watchman")
        let script = """
        #!/bin/sh
        [ "$1 $2" = "--no-spawn --no-local" ] || exit 9
        case "$3" in
        watch-list) echo '{"version":"1","roots":["/w/a","/w/b"]}' ;;
        get-pid) echo '{"version":"1","pid":\(pid)}' ;;
        debug-get-subscriptions) [ "$4" = /w/b ] && echo '{"subscriptions":\(subscriptions),"subscribers":\(subscribers)}' || echo '{"subscriptions":[],"subscribers":[]}' ;;
        shutdown-server) echo asked >> '\(dir.path)/asked'; kill \(pid); echo '{"shutdown-server":true}' ;;
        esac
        """
        try Data(script.utf8).write(to: fake)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fake.path)
        return CommandLocator(home: dir.path, overrides: ["watchman": [fake.path]])
    }

    /// A trigger runs a command for every change and has no client that is connected; both shapes as Watchman 2026.10 answers.
    @Test func aTriggerNeedsItAsMuchAsAClientDoes() throws {
        func measured(_ subscriptions: String, _ subscribers: String) throws -> ExternalSensors.Watchman? {
            ExternalSensors(locator: try locator(pid: 77, subscriptions: subscriptions, subscribers: subscribers), home: dir.path).watchman().value
        }
        let none = try measured("[]", "[]")
        #expect(none?.subscriptions == 0 && none?.pid == 77 && none?.roots.count == 2)
        #expect(try measured("[]", #"[{"serial":6}]"#)?.subscriptions == 1, "a trigger")
        #expect(try measured(#"[{"name":"a"},{"name":"b"}]"#, #"[{"serial":7},{"serial":7,"info":{"name":"a"}},{"serial":7,"info":{"name":"b"}}]"#)?.subscriptions == 3, "two clients and a trigger")
        #expect(WatchmanParser.subscriptionCount(#"{"subscriptions":[{"name":"a"}]}"#) == 1 && WatchmanParser.subscriptionCount(#"{"subscribers":[]}"#) == nil, "older ones say less")
    }

    /// Two of them may run, and the command talks to one: what that one says goes for no other.
    @Test func whatOneServerSaysGoesForThatOne() throws {
        let now = Date(), bundled = { (k: String) in DataSource(bundledDirectory: DataSource.standard(k).bundledDirectory, localDirectory: nil) }
        let analyzer = Analyzer(catalog: .load(bundled("catalog")), rules: .load(bundled("rules")), explain: .load(bundled("explain")), lang: .en)
        func watchman(_ pid: Int32) -> RawProcess {
            var r = RawProcess(pid: pid)
            (r.ppid, r.uid, r.exePath, r.args, r.cwd, r.startSec, r.startUsec) = (1, 501, "/opt/homebrew/bin/watchman", ["watchman"], "/", Int64(now.timeIntervalSince1970) - 90_000, 0)
            (r.footprintBytes, r.residentBytes, r.cpuTimeNs) = (900 << 20, 900 << 20, 1)
            return r
        }
        var s = Scan(takenAt: now, home: "/Users/me", selfPid: 20, selfUid: 501, system: RawSystem(memTotalBytes: 1 << 34, ncpu: 8, pageSize: 16384), processes: [500: watchman(500), 510: watchman(510)],
                     cpuNowPct: [500: 0, 510: 0], launchd: [:], network: .init(listening: [:], connections: []))
        s.watchman = .init(roots: ["/w/a"], subscriptions: 0, pid: 500)
        func offered() -> [String] { analyzer.analyze(s).findings.filter { $0.verdict == .mayStop }.map(\.itemId).map { String($0.split(separator: ":")[1]) } }
        #expect(offered() == ["500"], "whoever talks to the other one is not known")
        s.watchman?.pid = nil
        #expect(offered().isEmpty, "it did not say which one it is")
    }

    @Test func theOtherServerIsNotShutDownInItsPlace() throws {
        let (first, second) = (try Child("/bin/sleep", ["30"]), try Child("/bin/sleep", ["30"]))
        var stopper = Stopper(catalog: Catalog(entries: []), plans: PlanStore(directory: dir.appendingPathComponent("plans")), log: ActionLog(file: dir.appendingPathComponent("actions.jsonl")), lang: .en, dockerSocket: { nil })
        (stopper.sigtermWait, stopper.locator) = (2, try locator(pid: first.pid))
        func stop(_ pid: Int32) -> Stopper.Outcome {
            let p = ProcessReader.read(pid), scan = Scan(system: RawSystem(memTotalBytes: 0, ncpu: 1, pageSize: 16384), processes: [pid: p])
            let at = Date(), id = StopIdentity.process(pid, startSec: p.startSec, startUsec: p.startUsec)
            return stopper.execute(StopPlan(planId: StopPlan.makeId(id, .watchmanShutdown), createdAt: at, expiresAt: at.addingTimeInterval(60), identity: id, action: .watchmanShutdown, label: "watchman", rules: [],
                                            evidence: [:], unmeasured: [], effect: "", steps: [], gates: []), scan: scan)
        }
        guard case .blocked(let g) = stop(second.pid) else { Issue.record("not blocked"); return }
        #expect(g.gate == "G3" && g.reason.contains("PID \(first.pid)"), "\(g.reason)")
        #expect(!FileManager.default.fileExists(atPath: dir.path + "/asked") && first.process.isRunning && second.process.isRunning)
        #expect(stop(first.pid) == .done("Stopped watchman.") && second.process.isRunning)
    }
}

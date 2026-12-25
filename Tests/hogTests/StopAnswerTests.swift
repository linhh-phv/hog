import Darwin
import Foundation
import Testing
@testable import hog
@testable import HogCore

/// `hog stop` in a terminal: the question may stay there for minutes, and somebody may come back to the thing before it is answered.
@Suite(.serialized) final class StopAnswerTests {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("hog-answer-\(UUID().uuidString)"), child = Process()
    let analyzer: Analyzer, stopper: Stopper

    init() throws {
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let bundled = { (k: String) in DataSource(bundledDirectory: DataSource.standard(k).bundledDirectory, localDirectory: nil) }
        var a = Analyzer(catalog: .load(bundled("catalog")), rules: .load(bundled("rules")), explain: .load(bundled("explain")), lang: .en)
        a.partner = { _ in false }
        var s = Stopper(catalog: a.catalog, plans: PlanStore(directory: dir.appendingPathComponent("plans")), log: ActionLog(file: dir.appendingPathComponent("actions.jsonl")), lang: .en, dockerSocket: { nil })
        s.sigtermWait = 2
        (analyzer, stopper) = (a, s)
        (child.executableURL, child.arguments, child.standardOutput) = (URL(fileURLWithPath: "/bin/sleep"), ["30"], FileHandle.nullDevice)
        try child.run()
    }

    deinit {
        if child.isRunning { child.terminate(); child.waitUntilExit() }
        try? FileManager.default.removeItem(at: dir)
    }

    /// The child, dressed up as the language server of a window that closed two hours ago.
    func scan(connected: Bool = false) -> Scan {
        var p = ProcessReader.read(child.processIdentifier)
        (p.ppid, p.exePath, p.args, p.cwd) = (1, "/opt/homebrew/bin/node", ["node", "/x/typescript/lib/tsserver.js", "--stdio"], "/Users/me/web-app")
        var s = Scan(takenAt: Date().addingTimeInterval(7200), home: "/Users/me", system: RawSystem(memTotalBytes: 1 << 34, ncpu: 8, pageSize: 16384), processes: [p.pid: p, getpid(): ProcessReader.read(getpid()), getppid(): ProcessReader.read(getppid())],
                     cpuNowPct: [p.pid: 0], launchd: [:], network: .init(listening: [:], connections: connected ? [.init(pid: p.pid, localPort: 1, remotePort: 2)] : []), sessions: [:])
        for (pid, q) in s.processes where pid != p.pid { s.processes[pid]?.ppid = q.pid == getpid() ? getppid() : 1 }
        return s
    }

    func answer(_ plan: StopPlan, then: Scan) throws -> (exit: Exit, said: String) {
        var cli = CLI(try Args(["stop", "1", "--en", "--no-color"], environment: [:])), said: [String] = []
        (cli.out, cli.err) = ({ said.append($0) }, { said.append($0) })
        let exit = cli.carryOut(plan, stopper: stopper) { FreshLook(then, self.analyzer) }
        return (exit, said.joined(separator: "\n"))
    }

    @Test func whoeverCameBackToItWhileTheQuestionStoodThereKeepsIt() throws {
        let s = scan(), shot = analyzer.analyze(s), found = try stopper.resolve(pid: child.processIdentifier, in: shot, scan: s), plan = stopper.plan(found.identity, item: found.item, snapshot: shot, scan: s)
        #expect(plan.action == .sigterm && plan.rules == ["orphan-quiet"] && plan.blocked == nil, "\(plan)")
        let used = try answer(plan, then: scan(connected: true))
        #expect(used.exit == .blocked && used.said.contains("in use again") && child.isRunning, "\(used)")
        var late = plan
        late.expiresAt = Date().addingTimeInterval(-1)
        let expired = try answer(late, then: scan())
        #expect(expired.exit == .blocked && expired.said.contains("expired") && child.isRunning, "\(expired)")
        let done = try answer(plan, then: scan())
        #expect(done.exit == .ok && done.said.contains("Stopped TypeScript server"), "\(done)")
        child.waitUntilExit()
    }
}

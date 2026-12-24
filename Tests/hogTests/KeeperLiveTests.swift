import Darwin
import Foundation
import Testing
@testable import hog
@testable import HogCore

/// The built program twice: one that watches a command and is killed, and the keeper that picks the command up.
@Suite(.serialized) struct KeeperLiveTests {
    typealias Sandbox = RunTests.Sandbox

    func eventually(_ s: Double = 10, _ ready: () -> Bool) -> Bool {
        let until = Date().addingTimeInterval(s)
        while Date() < until { if ready() { return true }; usleep(10_000) }
        return ready()
    }

    func isStopped(_ pid: Int32) -> Bool {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        return proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size && info.pbi_status == 4
    }

    func keeper(_ box: Sandbox) throws -> Process {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: Sandbox.binary)
        p.arguments = ["keeper"]
        p.environment = ["PATH": "/usr/bin:/bin", "HOG_LANG": "en", "HOG_QUEUE_DIR": box.store.directory, "HOG_QUEUE_LOG": box.log, "HOG_QUEUE_POLICY": "{}", "HOG_QUEUE_TEST": box.machine,
                         "HOG_KEEPER_FILE": box.dir + "/keeper.json", "CFFIXED_USER_HOME": box.dir]
        p.standardError = FileHandle.nullDevice
        try p.run()
        return p
    }

    /// Entered through the gate: the watcher is a process apart, so when it is killed nothing tells the command.
    @Test func aCommandLeftPausedByADeadWatcherGoesOnAndIsWatchedAgain() throws {
        let calm = #","graceMs":60000"#, box = try Sandbox(freePct: 80, calm), mark = box.dir + "/went-on"
        let job = try box.start(shell: "'\(Sandbox.binary)' enter --for $$ --soft --ram 1 --name 'long one'; /bin/sleep 2; touch '\(mark)'; /bin/sleep 60")
        #expect(eventually { box.store.all().first?.root != nil })
        let ticket = try #require(box.store.all().first), shell = try #require(ticket.root?.pid)
        #expect(shell == job.process.processIdentifier && ticket.id != shell)
        try box.setMachine(freePct: 14, calm)
        #expect(eventually { isStopped(shell) && (box.store.all().first?.held?.count ?? 0) >= 2 }, "the shell and what it runs")
        kill(ticket.id, SIGKILL)
        #expect(eventually { kill(ticket.id, 0) != 0 } && isStopped(shell), "nobody has looked yet")

        try box.setMachine(freePct: 80)
        let first = try keeper(box)
        #expect(eventually { !isStopped(shell) }, "whoever looks first wakes it")
        #expect(eventually { access(mark, F_OK) == 0 }, "and it really goes on")
        #expect(eventually { box.store.all().first?.id == shell && box.log(contains: #""event":"adopt""#) })

        // The keeper dies too; the next one goes on where it was.
        kill(first.processIdentifier, SIGKILL)
        first.waitUntilExit()
        let second = try keeper(box)
        defer { second.terminate(); second.waitUntilExit() }
        #expect(eventually { KeeperPulse.living(box.dir + "/keeper.json")?.watching == 1 })
        #expect(try box.start(["queue", "cancel", "\(shell)"]).code() == 0)
        #expect(eventually { box.store.all().isEmpty && !job.process.isRunning })
    }

    @Test func onlyOneAtATime() throws {
        let box = try Sandbox(), one = try keeper(box)
        defer { one.terminate(); one.waitUntilExit() }
        #expect(eventually { KeeperPulse.living(box.dir + "/keeper.json")?.pid == one.processIdentifier })
        let two = try keeper(box)
        #expect(eventually { !two.isRunning } && two.terminationStatus == 1 && one.isRunning)
    }
}

extension RunTests.Sandbox {
    func log(contains text: String) -> Bool { ((try? String(contentsOfFile: log, encoding: .utf8)) ?? "").contains(text) }
}

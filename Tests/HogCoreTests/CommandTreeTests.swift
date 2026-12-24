import Darwin
import Foundation
import Testing
@testable import HogCore

/// Only processes started here are signalled.
@Suite(.serialized) struct CommandTreeTests {
    func start(_ line: String) throws -> Process {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", line]
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        try p.run()
        return p
    }

    func isStopped(_ pid: Int32) -> Bool {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        return proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size && info.pbi_status == 4
    }

    func eventually(_ s: Double = 8, _ ready: () -> Bool) -> Bool {
        let until = Date().addingTimeInterval(s)
        while Date() < until { if ready() { return true }; usleep(10_000) }
        return ready()
    }

    @Test func pausesEverythingAndLetsEverythingGoOn() throws {
        let p = try start("/bin/sleep 30 & /bin/sleep 31; :"), tree = CommandTree(ProcessTree(root: p.processIdentifier))
        defer { tree.stop(urgent: false) }
        #expect(eventually { tree.members().count == 3 && tree.isFresh })
        let pids = tree.members().map(\.pid)
        tree.pause([])  // nothing known yet: it looks for itself
        #expect(eventually { pids.allSatisfy(isStopped) } && tree.held.count == 3)
        tree.letGo()
        #expect(eventually { !pids.contains(where: isStopped) } && tree.held.isEmpty)
    }

    /// The parent is gone, the list no longer shows the child under it: what was stopped goes on all the same.
    @Test func whatWasStoppedIsLetGoEvenWhenTheListForgotIt() throws {
        let p = try start("exec /bin/sleep 30"), other = try start("exec /bin/sleep 30")
        defer { for x in [p, other] { kill(x.processIdentifier, SIGCONT); x.terminate() } }
        let tree = CommandTree(ProcessTree(root: p.processIdentifier)), stranger = CommandTree(ProcessTree(root: other.processIdentifier))
        #expect(eventually { stranger.members().map(\.name) == ["sleep"] && tree.members().map(\.name) == ["sleep"] })
        tree.pause(stranger.members())
        #expect(eventually { isStopped(other.processIdentifier) && isStopped(p.processIdentifier) })
        tree.letGo()
        #expect(eventually { !isStopped(other.processIdentifier) && !isStopped(p.processIdentifier) })
    }

    /// Somebody else sends it on, or the signal got lost.
    @Test func whatRunsAllTheSameIsStoppedAgain() throws {
        let p = try start("/bin/sleep 30 & /bin/sleep 31; :"), tree = CommandTree(ProcessTree(root: p.processIdentifier))
        defer { tree.stop(urgent: false) }
        #expect(eventually { tree.members().count == 3 })
        tree.pause([])
        #expect(eventually { let all = tree.members(); return tree.isFresh && all.count == 3 && !tree.leaks(all) })
        let child = try #require(tree.members().first { $0.name == "sleep" }?.pid)
        kill(child, SIGCONT)
        #expect(eventually { tree.leaks(tree.members()) })
        #expect(tree.hold(tree.members()) && eventually { isStopped(child) && !tree.leaks(tree.members()) })
        tree.letGo()
        #expect(eventually { !isStopped(child) })
    }

    @Test func stopsWhatIsPausedAndWhatIgnoresTheRequest() throws {
        let p = try start("trap '' TERM; while :; do /bin/sleep 0.1; done"), tree = CommandTree(ProcessTree(root: p.processIdentifier))
        #expect(eventually { !tree.members().isEmpty })
        tree.pause(tree.members())
        tree.stop(urgent: false)
        #expect(eventually { !p.isRunning } && tree.members().isEmpty)
    }
}

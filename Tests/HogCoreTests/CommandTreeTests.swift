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

    /// `export | tool`, where the tool changes something elsewhere, next to something unrelated. `cat` plays the tool.
    @Test func whatWorksOutsideAndWhatFeedsItGoesOn() throws {
        let work = OutsideWork.load(try source(#"{"id":"test","programs":[{"name":"cat"}]}"#))
        let p = try start("/bin/sleep 30 | /usr/bin/tr a b | /bin/cat & /usr/bin/perl -e 'sleep 31' & wait"), tree = CommandTree(ProcessTree(root: p.processIdentifier, outside: work))
        defer { tree.stop(urgent: false) }
        func spared() -> [String: Bool] { Dictionary(tree.members().map { ($0.name, $0.isSpared) }) { $0 || $1 } }
        #expect(eventually { spared().filter { ["sleep", "tr", "cat", "perl"].contains($0.key) } == ["sleep": true, "tr": true, "cat": true, "perl": false] }, "\(spared())")
        tree.pause(tree.members())
        let by = Dictionary(tree.members().map { ($0.name, $0.pid) }) { a, _ in a }, perl = try #require(by["perl"])
        #expect(eventually { isStopped(perl) } && tree.held.map(\.pid) == [perl])
        #expect(!isStopped(by["cat"] ?? 0) && !isStopped(by["sleep"] ?? 0) && !tree.leaks(tree.members()))
        tree.pause(tree.members(), everything: true)
        #expect(eventually { ["cat", "sleep", "tr"].allSatisfy { isStopped(by[$0] ?? 0) } }, "the last resort")
        tree.letGo()
        #expect(eventually { !isStopped(perl) && !isStopped(by["cat"] ?? 0) })
        #expect(tree.members().filter(\.isWaiting).map(\.pid) == [p.processIdentifier])
        tree.stopRest(tree.members(), hard: false)
        #expect(eventually { !tree.members().contains { $0.name == "perl" } } && tree.members().contains { $0.name == "cat" })
        #expect(eventually { isStopped(p.processIdentifier) } && !isStopped(by["cat"] ?? 0), "it does not begin its next line")
    }

    /// `hog run export | tool`: the tool is not under the command, but beside it.
    @Test func whatReadsItsOutputBesideItCountsToo() throws {
        let work = OutsideWork.load(try source(#"{"id":"test","programs":[{"name":"cat"}]}"#))
        let p = try start("/bin/sleep 30 | /bin/cat; :")
        defer { let t = CommandTree(ProcessTree(root: p.processIdentifier)); t.stop(urgent: false) }
        var sleep: Int32 = 0
        #expect(eventually { sleep = ProcessTree.table().first { $0.ppid == p.processIdentifier && ProcessTree.name($0.id.pid) == "sleep" }?.id.pid ?? 0; return sleep > 0 })
        var tree = ProcessTree(root: sleep, outside: work)
        #expect(eventually { tree.members().map(\.isSpared) == [true] })
    }

    /// An app in the same group whose parent has gone is the person's.
    @Test func anAppLeftBehindIsNotPartOfTheCommand() {
        func row(_ pid: Int32, _ ppid: Int32) -> ProcessTree.Row { .init(id: .init(pid: pid, sec: 1, usec: 0), ppid: ppid, pgid: 100) }
        var seen = Set<ProcessTree.Identity>()
        let rows = [row(101, 1), row(102, 101), row(103, 1), row(104, 103)]
        let found = ProcessTree.select(root: 0, group: 100, leader: .init(pid: 100, sec: 1, usec: 0), rows: rows, seen: &seen, me: 7) { $0.id.pid == 103 }
        #expect(found.map(\.id.pid) == [101, 102] && seen.count == 2)
    }

    func source(_ json: String) throws -> DataSource {
        let dir = URL(fileURLWithPath: NSTemporaryDirectory() + "hog-outside-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try Data(json.utf8).write(to: dir.appendingPathComponent("test.json"))
        return DataSource(bundledDirectory: dir, localDirectory: nil)
    }

    @Test func stopsWhatIsPausedAndWhatIgnoresTheRequest() throws {
        let p = try start("trap '' TERM; while :; do /bin/sleep 0.1; done"), tree = CommandTree(ProcessTree(root: p.processIdentifier))
        #expect(eventually { !tree.members().isEmpty })
        tree.pause(tree.members())
        tree.stop(urgent: false)
        #expect(eventually { !p.isRunning } && tree.members().isEmpty)
    }
}

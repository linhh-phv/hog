import Darwin
import Foundation
import Testing
@testable import hog
@testable import HogCore

/// Which threads of the built program macOS runs on time (`OnTime`), looked at from outside, as the kernel tells it. Inside a test nobody can say which thread belongs to whom; in a process that does
/// one thing they can be told by their names.
@Suite(.serialized) struct WiringLiveTests {
    typealias Sandbox = RunTests.Sandbox

    /// What the kernel calls the policy of a thread that does not share the CPU by turns (`POLICY_RR`): a thread that runs on time is one of those, an ordinary one of any class is not.
    static let notByTurns: Int32 = 2

    /// The threads of a process of this user, the oldest first: that one is its main thread.
    func threads(_ pid: Int32) -> [(name: String, isOnTime: Bool)] {
        var handles = [UInt64](repeating: 0, count: 256)
        let bytes = handles.withUnsafeMutableBytes { proc_pidinfo(pid, PROC_PIDLISTTHREADS, 0, $0.baseAddress, Int32($0.count)) }
        guard bytes > 0 else { return [] }
        return handles.prefix(Int(bytes) / MemoryLayout<UInt64>.size).compactMap { handle in
            var info = proc_threadinfo()
            let size = Int32(MemoryLayout<proc_threadinfo>.size)
            guard proc_pidinfo(pid, PROC_PIDTHREADINFO, handle, &info, size) == size else { return nil }
            let name = withUnsafeBytes(of: info.pth_name) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
            return (name, info.pth_policy == Self.notByTurns)
        }
    }

    /// Those that ask macOS something for whoever watches (`Patient`).
    func helpers(_ pid: Int32) -> [Bool] { threads(pid).filter { $0.name == "hog.patient" }.map(\.isOnTime).sorted { $0 && !$1 } }

    func eventually(_ s: Double = 8, _ ready: () -> Bool) -> Bool {
        let until = Date().addingTimeInterval(s)
        while Date() < until { if ready() { return true }; usleep(20_000) }
        return ready()
    }

    /// `hog run` asks on a thread of its own what belongs to the command (`CommandTree`). With that answer late, whoever watches is on time and sees nothing.
    @Test func whoeverAsksWhatBelongsToTheCommandIsOnTime() throws {
        let box = try Sandbox(), job = try box.start(["run", "--ram", "0.1", "--", "/bin/sleep", "20"])
        #expect(eventually { box.ticket(job)?.used != nil }, "looked at once")
        #expect(eventually { helpers(job.process.processIdentifier) == [true] }, "\(threads(job.process.processIdentifier))")
        job.process.terminate()
        #expect(job.code() != nil)
    }

    /// The keeper looks at all it watches on its main thread.
    @Test func theKeeperLooksOnTime() throws {
        let box = try Sandbox(), keeper = try KeeperLiveTests().keeper(box)
        defer { keeper.terminate(); keeper.waitUntilExit() }
        #expect(eventually { KeeperPulse.living(box.dir + "/keeper.json") != nil })
        #expect(eventually { threads(keeper.processIdentifier).first?.isOnTime == true }, "\(threads(keeper.processIdentifier))")
    }

    /// Of its helpers the one that reads the list of processes is on time. The two that read and write files are not, nor is the one that asks macOS to stay awake: with the disk choked a file takes seconds, and a
    /// thread that works for that long on end is put behind everybody else.
    @Test func ofTheKeepersHelpersOnlyTheOneThatReadsProcessesIsOnTime() throws {
        let box = try Sandbox(), keeper = try KeeperLiveTests().keeper(box)
        defer { keeper.terminate(); keeper.waitUntilExit() }
        #expect(eventually { KeeperPulse.living(box.dir + "/keeper.json") != nil })
        #expect(eventually { helpers(keeper.processIdentifier) == [true, false, false, false] }, "\(threads(keeper.processIdentifier))")
    }
}

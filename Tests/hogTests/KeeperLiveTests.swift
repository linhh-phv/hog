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

    func keeper(_ box: Sandbox, _ more: [String: String] = [:]) throws -> Process {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: Sandbox.binary)
        p.arguments = ["keeper"]
        p.environment = ["PATH": "/usr/bin:/bin", "HOG_LANG": "en", "HOG_QUEUE_DIR": box.store.directory, "HOG_QUEUE_LOG": box.log, "HOG_QUEUE_POLICY": "{}", "HOG_QUEUE_TEST": box.machine,
                         "HOG_KEEPER_FILE": box.dir + "/keeper.json", "CFFIXED_USER_HOME": box.dir].merging(more) { $1 }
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

    /// Far more connections than usual: it has them counted, and says so for whoever reads its file. A machine where nobody takes them all has no trouble to tell of.
    @Test func itCountsTheConnectionsWhenThereAreMany() throws {
        let box = try Sandbox(freePct: 80), file = box.dir + "/keeper.json", k = try keeper(box, ["HOG_KEEPER_PORTS": "0"])
        defer { k.terminate(); k.waitUntilExit() }
        #expect(eventually(15) { (KeeperPulse.living(file)?.ports).map { $0.of == 16_384 && $0.taken >= 0 && ($0.isShort || $0.since == nil) } == true }, "\(String(describing: KeeperPulse.living(file)))")
        let quiet = try Sandbox(freePct: 80), other = try keeper(quiet, ["HOG_KEEPER_PORTS": "2000000"])
        defer { other.terminate(); other.waitUntilExit() }
        #expect(eventually { KeeperPulse.living(quiet.dir + "/keeper.json") != nil } && KeeperPulse.living(quiet.dir + "/keeper.json")?.ports == nil)
    }

    /// Plugged in, with a command in the queue: the machine does not fall asleep, and may again a while after. `awakeS` is that while.
    @Test func itKeepsTheMachineAwakeForWhatRuns() throws {
        let plugged = #","pluggedIn":true,"awakeS":1"#, box = try Sandbox(freePct: 80, plugged), file = box.dir + "/keeper.json"
        let first = try keeper(box)
        defer { first.terminate(); first.waitUntilExit() }
        #expect(eventually { KeeperPulse.living(file)?.isAwake == false }, "nothing runs")
        let job = try box.start(["run", "--ram", "1", "--", "/bin/sleep", "60"])
        #expect(eventually(15) { KeeperPulse.living(file)?.isAwake == true })
        let status = Process(), out = Pipe()
        status.executableURL = URL(fileURLWithPath: Sandbox.binary)
        (status.arguments, status.environment, status.standardOutput) = (["keeper", "status"], ["HOG_LANG": "en", "HOG_KEEPER_FILE": file], out)
        try status.run()
        let said = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        #expect(said.contains("It keeps the machine awake"), "\(said)")
        #expect(try box.start(["queue", "cancel", "\(job.process.processIdentifier)"]).code() == 0)
        #expect(eventually(15) { KeeperPulse.living(file)?.isAwake == false })
    }

    /// What an update or a removal does to it.
    @Test func aKeeperThatIsToldToGoWakesEverythingFirst() throws {
        let calm = #","graceMs":60000"#, box = try Sandbox(freePct: 80, calm)
        let job = try box.start(shell: "'\(Sandbox.binary)' enter --for $$ --soft --ram 1 --name 'long one'; /bin/sleep 60")
        #expect(eventually { box.store.all().first?.root != nil })
        let watcher = try #require(box.store.all().first), shell = try #require(watcher.root?.pid)
        kill(watcher.id, SIGKILL)
        let first = try keeper(box)
        #expect(eventually { KeeperPulse.living(box.dir + "/keeper.json")?.watching == 1 })
        try box.setMachine(freePct: 14, calm)
        #expect(eventually { isStopped(shell) })
        first.terminate()
        first.waitUntilExit()
        #expect(first.terminationReason == .exit && first.terminationStatus == 0 && eventually { !isStopped(shell) })
        #expect(KeeperPulse.living(box.dir + "/keeper.json") == nil, "nobody takes it for alive")

        let second = try keeper(box)
        defer { second.terminate(); second.waitUntilExit() }
        #expect(eventually { isStopped(shell) }, "still short: the next one pauses it again")
        try box.setMachine(freePct: 80)
        #expect(eventually { !isStopped(shell) })
        #expect(try box.start(["queue", "cancel", "\(shell)"]).code() == 0)
        #expect(eventually { box.store.all().isEmpty && !job.process.isRunning })
    }

    /// `(x &)` in a line nobody thought heavy: its parents are gone before anybody looks, only its environment says where it came from.
    @Test func whatACommandLeftRunningIsFound() throws {
        let box = try Sandbox(), mark = "HOG_TEST_MARK=\(UUID().uuidString)", pids = box.dir + "/pids"
        // Any program that is not part of macOS will do: its environment can be read. hog itself is one, in a queue of its own.
        for given in [mark, "HOG_TEST_MARK=somebody-else"] {
            let other = try Sandbox(), p = Process(), parts = given.split(separator: "=").map(String.init)
            p.executableURL = URL(fileURLWithPath: "/bin/sh")
            // Without a terminal, as Claude Code runs its commands, also when somebody runs these tests in one. For a moment it is still a program of macOS, which says nothing: what was seen of it then does not stay with it.
            p.arguments = ["-c", "(/usr/bin/perl -MPOSIX -e 'POSIX::setsid(); select(undef, undef, undef, 1.5); exec @ARGV' '\(Sandbox.binary)' run --ram 1 -- /bin/sleep 60 & echo $! >> '\(pids)')"]
            p.environment = ["PATH": "/usr/bin:/bin", "HOG_QUEUE_DIR": other.store.directory, "HOG_QUEUE_LOG": other.log, "HOG_QUEUE_POLICY": "{}", "HOG_QUEUE_TEST": #"{"freePct":80}"#, parts[0]: parts[1]]
            p.standardError = FileHandle.nullDevice
            try p.run()
            p.waitUntilExit()
        }
        let left = try String(contentsOfFile: pids, encoding: .utf8).split(separator: "\n").compactMap { Int32($0) }
        try #require(left.count == 2)
        defer { for pid in left { kill(pid, SIGTERM) } }
        let k = try keeper(box, ["HOG_KEEPER_MARK": mark, "HOG_KEEPER_BIG_GB": "0.001"])
        defer { k.terminate(); k.waitUntilExit() }
        #expect(eventually { box.store.all().contains { $0.id == left[0] && $0.isStray } })
        usleep(300_000)
        #expect(box.store.all().map(\.id) == [left[0]], "the other one came from somewhere else")
        #expect(try box.start(["queue", "cancel", "\(left[0])"]).code() == 0)
        #expect(eventually { !TicketStore.alive(left[0]) } && TicketStore.alive(left[1]))
    }

    /// A build daemon: it has left the group of the command that started it, and the watcher of that command looks after it. Two watchers would stop one half of the command.
    @Test func whatHasAWatcherAlreadyIsNotTakenTwice() throws {
        let box = try Sandbox(), other = try Sandbox(), mark = "HOG_TEST_MARK=\(UUID().uuidString)", parts = mark.split(separator: "=").map(String.init), pids = box.dir + "/pids"
        let daemon = "/usr/bin/perl -MPOSIX -e 'if (fork) { select(undef,undef,undef,0.6); exit } POSIX::setsid(); exec @ARGV' '\(Sandbox.binary)' run --ram 1 -- /bin/sleep 60"
        let job = try box.start(shell: "'\(Sandbox.binary)' enter --for $$ --soft --ram 1; HOG_QUEUE_DIR='\(other.store.directory)' HOG_QUEUE_LOG=/dev/null HOG_QUEUE_TEST='{\"freePct\":80}' \(daemon); echo ready > '\(pids)'; exec /bin/sleep 60",
                                [parts[0]: parts[1]])
        #expect(eventually { access(pids, F_OK) == 0 && box.store.all().first?.orphans?.isEmpty == false }, "\(box.store.all())")
        let orphan = try #require(box.store.all().first?.orphans?.first)
        let k = try keeper(box, ["HOG_KEEPER_MARK": mark, "HOG_KEEPER_BIG_GB": "0.001"])
        defer { k.terminate(); k.waitUntilExit() }
        #expect(eventually { KeeperPulse.living(box.dir + "/keeper.json") != nil })
        usleep(2_500_000)
        #expect(box.store.all().count == 1 && box.store.all().first?.isStray == false, "\(box.store.all())")
        // Its command is gone: now it is nobody's.
        kill(job.process.processIdentifier, SIGKILL)
        kill(try #require(box.store.all().first?.id), SIGKILL)
        #expect(eventually { box.store.all().contains { $0.isStray } })
        for t in box.store.all() { _ = try box.start(["queue", "cancel", "\(t.id)"]).code() }
        #expect(eventually { box.store.all().isEmpty && !TicketStore.alive(orphan) })
    }

    /// A command had opened an app, and everything between the two was ended while all of it stood still. The app is the person's now, and nobody else would ever wake it.
    @Test(arguments: [true, false]) func anAppThatACommandLeftStandingGoesOn(restEndsToo: Bool) throws {
        let calm = #","graceMs":60000"#, box = try Sandbox(freePct: 80, calm), other = try Sandbox(), app = box.dir + "/Applications/Browser.app/Contents/MacOS", pids = box.dir + "/pids"
        try FileManager.default.createDirectory(atPath: app, withIntermediateDirectories: true)
        try FileManager.default.copyItem(atPath: Sandbox.binary, toPath: app + "/Browser")  // any program that stays
        let opens = "(HOG_QUEUE_DIR='\(other.store.directory)' HOG_QUEUE_LOG=/dev/null HOG_QUEUE_TEST='{\"freePct\":80}' '\(app)/Browser' run --ram 1 -- /bin/sleep 60 & echo $! >> '\(pids)'; exec /bin/sleep 50)"
        // In a session of its own, as Claude Code runs its commands: otherwise macOS itself wakes a group that has lost its parents.
        let line = "'\(Sandbox.binary)' enter --for $$ --soft --ram 1; \(opens) & echo $! >> '\(pids)'; /bin/sleep 60; :", file = box.dir + "/line.sh"
        try Data(line.utf8).write(to: URL(fileURLWithPath: file))
        _ = try box.start(shell: "/usr/bin/perl -MPOSIX -e 'exit if fork; POSIX::setsid(); exec @ARGV' /bin/zsh -f '\(file)'").code()
        func ids() -> [Int32] { ((try? String(contentsOfFile: pids, encoding: .utf8)) ?? "").split(separator: "\n").compactMap { Int32($0) } }
        #expect(eventually { ids().count == 2 && ids().contains { ProcessTree.name($0) == "sleep" } && box.store.all().first?.root != nil })
        let parent = try #require(ids().first { ProcessTree.name($0) == "sleep" }), browser = try #require(ids().first { $0 != parent }), shell = try #require(box.store.all().first?.root?.pid)
        defer { for p in [browser, parent, shell] { kill(p, SIGCONT); kill(p, SIGTERM) } }
        // The keeper watches it.
        kill(try #require(box.store.all().first?.id), SIGKILL)
        let k = try keeper(box)
        defer { k.terminate(); k.waitUntilExit() }
        #expect(eventually { KeeperPulse.living(box.dir + "/keeper.json")?.watching == 1 })
        try box.setMachine(freePct: 14, calm)
        #expect(eventually { isStopped(browser) && isStopped(parent) && isStopped(shell) })
        let rest = ProcessTree.table().filter { $0.ppid == shell && $0.id.pid != parent }.map(\.id.pid)
        if restEndsToo { for p in rest + [shell] { kill(p, SIGKILL) } }
        kill(parent, SIGKILL)
        #expect(eventually { !isStopped(browser) } && TicketStore.alive(browser))
        if restEndsToo { #expect(eventually { box.store.all().isEmpty }) } else { #expect(isStopped(shell) && box.store.all().first?.isFrozen == true) }
        for p in rest + [shell] { kill(p, SIGCONT); kill(p, SIGKILL) }
    }

    /// Made-up numbers must never decide about real commands.
    @Test func aRehearsalNeedsAQueueOfItsOwn() throws {
        let box = try Sandbox(), p = Process()
        p.executableURL = URL(fileURLWithPath: Sandbox.binary)
        p.arguments = ["keeper"]
        p.environment = ["PATH": "/usr/bin:/bin", "HOG_QUEUE_TEST": box.machine, "HOG_KEEPER_FILE": box.dir + "/keeper.json"]
        p.standardError = FileHandle.nullDevice
        try p.run()
        #expect(eventually { !p.isRunning } && p.terminationStatus == 2)
        if p.isRunning { p.terminate() }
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

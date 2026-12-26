import Darwin
import Foundation
import Testing
@testable import hog
@testable import HogCore

/// `hog run` for real: the built program, small processes started by the test, fake numbers for the machine.
/// Each test has its own queue folder and log, so nothing here can meet a real queue. One at a time: they measure time.
@Suite(.serialized) struct RunTests {
    final class Sandbox {
        let dir = NSTemporaryDirectory() + "hog-run-test-\(UUID().uuidString)"
        var store: TicketStore { TicketStore(directory: dir + "/queue") }
        var machine: String { dir + "/machine.json" }
        var log: String { dir + "/log.jsonl" }
        var policy = "{}"

        static let binary = ProcessInfo.processInfo.environment["HOG_TEST_BINARY"]
            ?? URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent(".build/debug/hog").path

        init(freePct: Double = 80, _ extra: String = "") throws {
            try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
            try setMachine(freePct: freePct, extra)
        }
        deinit { try? FileManager.default.removeItem(atPath: dir) }

        func setMachine(freePct: Double, _ extra: String = "") throws {
            // The commands of these tests are small, and are treated like big ones all the same.
            try Data(#"{"freePct":\#(freePct),"tickMs":40,"brakeMs":100\#(extra.contains("worthGb") ? "" : #","worthGb":0"#)\#(extra)}"#.utf8).write(to: URL(fileURLWithPath: machine), options: .atomic)
        }

        /// `reader: false`: whoever read hog's messages has already gone.
        func start(_ args: [String], reader: Bool = true) throws -> Job {
            let p = Process(), out = dir + "/out-\(UUID().uuidString)", err = dir + "/err-\(UUID().uuidString)"
            for f in [out, err] { FileManager.default.createFile(atPath: f, contents: nil) }
            p.executableURL = URL(fileURLWithPath: Self.binary)
            p.arguments = args
            p.currentDirectoryURL = URL(fileURLWithPath: dir)
            p.environment = ["PATH": "/usr/bin:/bin", "HOG_LANG": "en", "HOG_QUEUE_DIR": store.directory, "HOG_QUEUE_LOG": log, "HOG_QUEUE_POLICY": policy, "HOG_QUEUE_TEST": machine]
            p.standardInput = FileHandle.nullDevice
            p.standardOutput = try FileHandle(forWritingTo: URL(fileURLWithPath: out))
            p.standardError = try FileHandle(forWritingTo: URL(fileURLWithPath: err))
            let pipe = Pipe()
            if !reader {
                p.standardError = pipe.fileHandleForWriting
                try pipe.fileHandleForReading.close()
            }
            try p.run()
            return Job(process: p, outFile: out, errFile: err)
        }

        func ticket(_ job: Job) -> Ticket? { store.all().first { $0.id == job.process.processIdentifier } }

        /// The `end` line of the log.
        func end() throws -> [String: Any] {
            // Written when the ticket is gone already: on a busy machine whoever sees that comes here first.
            var lines: [Substring] = []
            let until = Date().addingTimeInterval(5)
            repeat {
                lines = ((try? String(contentsOfFile: log, encoding: .utf8)) ?? "").split(separator: "\n").filter { $0.contains(#""event":"end""#) }
                if lines.isEmpty { usleep(20_000) }
            } while lines.isEmpty && Date() < until
            let last = try #require(lines.last)
            return try #require(try JSONSerialization.jsonObject(with: Data(last.utf8)) as? [String: Any])
        }
    }

    struct Job {
        let process: Process
        let outFile: String
        let errFile: String
        var out: String { (try? String(contentsOfFile: outFile, encoding: .utf8)) ?? "" }
        var err: String { (try? String(contentsOfFile: errFile, encoding: .utf8)) ?? "" }
        /// Waits at most `s` seconds; a test never hangs on a command that does not end.
        func code(within s: Double = 15) -> Int32? {
            let until = Date().addingTimeInterval(s)
            while process.isRunning, Date() < until { usleep(10_000) }
            if process.isRunning { process.terminate(); return nil }
            return process.terminationStatus
        }
    }

    func eventually(_ s: Double = 8, _ ready: () -> Bool) -> Bool {
        let until = Date().addingTimeInterval(s)
        while Date() < until { if ready() { return true }; usleep(10_000) }
        return ready()
    }

    func exists(_ path: String) -> Bool { access(path, F_OK) == 0 }

    // MARK: the four required cases

    /// Somebody else's `pkill` took it along, while it ran or while it still waited. What is left behind says who that was.
    @Test(arguments: [1.0, 14]) func whoToldItToStopIsWrittenDown(ram: Double) throws {
        let box = try Sandbox(freePct: ram > 10 ? 50 : 80)
        let job = try box.start(["run", "--ram", ram > 10 ? "12" : "1", "--", "/bin/sleep", "30"]), id = job.process.processIdentifier
        #expect(eventually { box.ticket(job)?.state == (ram > 10 ? .waiting : .running) })
        let other = Process()
        (other.executableURL, other.arguments) = (URL(fileURLWithPath: "/bin/bash"), ["-c", "kill -TERM \(id); sleep 5; echo tidied up --token abc123"])
        other.standardOutput = FileHandle.nullDevice
        try other.run()
        defer { other.terminate() }
        #expect(job.code() == 143)
        // Whoever runs the tests may be a session itself: then that is said in between.
        let who = "it was told to stop by `bash` (\(other.processIdentifier))", what = ", part of: kill -TERM \(id) "
        let written = ((try? String(contentsOfFile: box.log, encoding: .utf8)) ?? "").split(separator: "\n").filter { $0.contains(#""why":"signal""#) }
        #expect(written.count == 1 && written[0].contains(who) && (written[0] + " ").contains(what.dropLast()) && written[0].contains(ram > 10 ? #""event":"told""# : #""event":"end""#), "\(written)")
        #expect(ram > 10 || job.err.contains(who) && job.err.contains(what.dropLast()), "\(job.err)")
    }

    /// One command opens a new connection for every call. It hears so itself, whoever wants to begin waits until there are ports again, and the list says why.
    @Test func whoTakesAllPortsIsTold() throws {
        let box = try Sandbox(freePct: 80), load = try box.start(["run", "--ram", "1", "--name", "load test", "--", "/bin/sleep", "30"])
        #expect(eventually { box.ticket(load)?.state == .running })
        try box.setMachine(freePct: 80, #","portsTaken":15786,"portsTicket":\#(load.process.processIdentifier)"#)
        let other = try box.start(["run", "--ram", "1", "--", "/usr/bin/true"])
        #expect(eventually { box.ticket(other)?.why?.contains("about 15,800 of 16,384") == true }, "\(box.store.all())")
        let listed = try box.start(["queue", "--lang", "en"])
        #expect(listed.code() == 0 && listed.out.contains("MIND: the machine's network ports are nearly all taken (about 15,800 of 16,384)") && listed.out.contains("\"load test\" opens too many connections"), "\(listed.out)")
        usleep(1_200_000)
        try box.setMachine(freePct: 80)
        #expect(other.code() == 0, "\(other.err)")
        load.process.terminate()
        #expect(load.code() != 0 && load.err.components(separatedBy: "opens new connections too fast").count == 2, "once: \(load.err)")
    }

    /// Half a machine of free memory and nobody gets in: then it is the CPU, and whoever reads the list does not have to guess.
    @Test func theListTellsWhatTheCPUHasLeft() throws {
        let box = try Sandbox(freePct: 80, #","cpuIdle":4"#)
        let job = try box.start(["run", "--ram", "1", "--", "/bin/sleep", "20"])
        #expect(eventually { box.ticket(job)?.state == .running })
        let listed = try box.start(["queue", "--lang", "en"])
        #expect(listed.code() == 0 && listed.out.contains(" now · 4 % of the CPU idle, 10 % needed for one more\n"), "\(listed.out)")
        job.process.terminate()
        #expect(job.code() != 0)
        let idle = try box.start(["queue", "--lang", "en"])
        #expect(idle.code() == 0 && idle.out.contains(" now · 4 % of the CPU idle\n"), "nothing runs: the next one gets in all the same: \(idle.out)")
    }

    @Test func theSecondCommandWaitsForTheFirstThenStartsByItself() throws {
        let box = try Sandbox(), mark = box.dir + "/ran"
        let first = try box.start(["run", "--ram", "8", "--", "/bin/sleep", "1.5"])
        #expect(eventually { box.ticket(first)?.state == .running })
        let second = try box.start(["run", "--ram", "8", "--", "/usr/bin/touch", mark])
        #expect(eventually { box.ticket(second)?.state == .waiting })
        usleep(400_000)
        #expect(first.process.isRunning && !exists(mark), "nothing of the second one has run yet")
        #expect(first.code() == 0 && second.code() == 0)
        #expect(exists(mark))
        #expect(second.err.contains("waiting (number \(second.process.processIdentifier))"), "\(second.err)")
        #expect(second.err.components(separatedBy: "waiting (number").count == 2, "said once, not at every look: \(second.err)")
        #expect(box.store.all().isEmpty)
    }

    /// "Bỏ khỏi queue" in the moment the command gets in: nobody said that its work may be lost, so it goes on. "Dừng" still stops it.
    @Test func outOfTheLineDoesNotStopWhatRuns() throws {
        let box = try Sandbox(), control = QueueControl(store: box.store)
        let job = try box.start(["run", "--ram", "1", "--", "/bin/sleep", "20"]), id = job.process.processIdentifier
        #expect(eventually { box.ticket(job)?.state == .running })
        #expect(control.ask(.cancel, id, inLineOnly: true))
        #expect(eventually { box.ticket(job)?.stays != nil } && job.process.isRunning && box.ticket(job)?.leaving == nil)
        #expect(control.ask(.cancel, id) && job.code() == QueueCode.cancelled)
    }

    @Test func outOfTheLineWhileItWaits() throws {
        let box = try Sandbox(freePct: 20)
        let job = try box.start(["run", "--ram", "3", "--", "/usr/bin/true"])
        #expect(eventually { box.ticket(job)?.state == .waiting })
        #expect(QueueControl(store: box.store).ask(.cancel, job.process.processIdentifier, inLineOnly: true) && job.code() == QueueCode.cancelled)
    }

    /// macOS warns with nearly half of the memory free: that keeps nobody out who has room enough.
    @Test func aWarningFromMacOSIsNoReasonToWait() throws {
        let box = try Sandbox(freePct: 45, #","pressure":2"#)
        #expect(try box.start(["run", "--ram", "1", "--wait", "0", "--", "/usr/bin/true"]).code() == 0)
        #expect(try box.start(["run", "--ram", "3", "--wait", "0", "--", "/usr/bin/true"]).code() == QueueCode.notYet)
    }

    /// Takes more than two gigabytes a second, up to 1.2, once the file is there.
    static func explosion(after file: String) -> String {
        "/usr/bin/perl -e '$| = 1; select(undef,undef,undef,0.01) until -e q(\(file)); my @a; for (1..60) { push @a, q(x) x (20*1024*1024); select(undef,undef,undef,0.004) } print q(survived); sleep 20'; echo after"
    }

    /// 160 MB are left above the brake. The level falls to that so fast that the command is paused for a moment already; paused there it goes on only after a while.
    static let tight = #","graceMs":300"#
    func squeeze(_ box: Sandbox) throws {
        #expect(eventually { box.store.all().first?.used != nil }, "looked at once: only then there is a fall to see")
        try box.setMachine(freePct: 16)
        #expect(eventually { box.store.all().first?.isFrozen == true })
        #expect(eventually { box.store.all().first.map { !$0.isFrozen } == true })
    }

    @Test func aProcessThatExplodesIsHeldBeforeItGetsFar() throws {
        let box = try Sandbox(freePct: 80, Self.tight), go = box.dir + "/go"
        let job = try box.start(["run", "--ram", "0.1", "--", "/bin/sh", "-c", Self.explosion(after: go)])
        try squeeze(box)
        FileManager.default.createFile(atPath: go, contents: nil)
        #expect(eventually { box.ticket(job)?.isFrozen == true })
        // It has taken what there was: now the machine is short.
        try box.setMachine(freePct: 12)
        #expect(job.code() == QueueCode.stopped)
        #expect(job.err.contains("STOPPED (exit 137)") && job.err.contains("only 12 %") && job.err.contains("more than it asked for"), "\(job.err)")
        #expect(job.err.contains("only 16 % of the memory is free") && job.err.contains("just grown very fast"), "paused twice, and each time it says what for: \(job.err)")
        #expect(try String(contentsOfFile: box.log, encoding: .utf8).split(separator: "\n").filter { $0.contains(#""event":"pause""#) }.map { $0.contains(#""why":"burst""#) } == [false, true])
        #expect(!job.out.contains("after") && !job.out.contains("survived"), "held before it had all it was going for, and the whole tree is stopped, not only the big one")
        #expect(try box.end()["why"] as? String == "memory")
    }

    /// The same with room for it: it took more than its caller said, and that is all.
    @Test func moreThanItAskedForIsNoReasonToStopIt() throws {
        let box = try Sandbox(), grow = "my @a; for (1..15) { push @a, q(x) x (20*1024*1024); select(undef,undef,undef,0.02) } select(undef,undef,undef,1); print q(whole)"
        let job = try box.start(["run", "--ram", "0.1", "--", "/bin/sh", "-c", "/usr/bin/perl -e '\(grow)'; echo; echo after"])
        #expect(eventually { box.ticket(job)?.over == true && (box.ticket(job)?.ram ?? 0) > 0.25 }, "those who wait know what it takes")
        #expect(job.code() == 0 && job.out == "whole\nafter\n", "\(job.err)")
        #expect(job.err.contains("of 0.1 GB — more than it asked for, next time `--ram 0.5`"), "\(job.err)")
    }

    /// Its caller knows better than hog what it is for.
    @Test func aCommandThatSaysItNeedsCalmDoesAllAlong() throws {
        let box = try Sandbox(freePct: 80, #","cpuIdle":20"#)
        let test = try box.start(["run", "--ram", "1", "--calm", "--", "/bin/sleep", "60"]), other = try box.start(["run", "--ram", "1", "--", "/bin/sleep", "60"])
        #expect(eventually { box.ticket(test)?.needsCalm == true && box.ticket(other)?.state == .running })
        let next = try box.start(["run", "--ram", "1", "--", "/bin/echo", "ran"])
        #expect(eventually { box.ticket(next)?.why?.contains("needs a calm machine") == true })
        #expect(eventually { box.ticket(test)?.used != nil } && box.ticket(test)?.needsCalm == true, "also at the looks after the first")
        #expect(try box.start(["queue", "cancel", "\(test.process.processIdentifier)"]).code() == 0 && test.code() == QueueCode.cancelled)
        #expect(next.code() == 0 && next.out == "ran\n", "it has ended: the others go on")
        let waited = try String(contentsOfFile: box.log, encoding: .utf8).split(separator: "\n").last { $0.contains(#""event":"start""#) }
        #expect(waited?.contains(#""calm":"#) == true && waited?.contains(#""idle":20"#) == true, "the log says what it waited for, and how busy the machine was: \(waited ?? "")")
        #expect(try box.start(["queue", "cancel", "\(other.process.processIdentifier)"]).code() == 0 && other.code() == QueueCode.cancelled)
    }

    /// It may hang, or wait for something elsewhere. Nobody has to wait for it, and it is not stopped for that.
    @Test func aCommandThatDoesNothingGoesOnWithoutHoldingItsPlace() throws {
        let box = try Sandbox(), mark = box.dir + "/ran"
        box.policy = #"{"stuckMinutes":0.05}"#
        let quiet = try box.start(["run", "--ram", "8", "--alone", "--", "/bin/sh", "-c", "/bin/sleep 9; echo done"])
        #expect(eventually { box.ticket(quiet)?.state == .running })
        let next = try box.start(["run", "--ram", "4", "--", "/usr/bin/touch", mark])
        #expect(next.code(within: 8) == 0 && exists(mark) && quiet.process.isRunning, "\(next.err)")
        #expect(box.ticket(quiet).map { $0.quiet == true && !$0.alone && $0.ram < 1 } == true)
        #expect(quiet.code() == 0 && quiet.out == "done\n" && quiet.err.contains("it goes on"), "\(quiet.err)")
        let start = try #require(try String(contentsOfFile: box.log, encoding: .utf8).split(separator: "\n").first { $0.contains(#""event":"start""#) && $0.contains("touch") })
        #expect(start.contains(#""waits":{"solo":"#), "and the log says what the other one waited for: \(start)")
    }

    /// Nothing else is in the queue: another program took the memory.
    @Test func memoryTakenByOtherProgramsMakesItWait() throws {
        let box = try Sandbox(freePct: 30), mark = box.dir + "/ran"
        let refused = try box.start(["run", "--ram", "3", "--wait", "0", "--", "/usr/bin/touch", mark])
        #expect(refused.code() == QueueCode.notYet && !exists(mark))
        #expect(refused.err.contains("NOTHING was run"), "\(refused.err)")
        let patient = try box.start(["run", "--ram", "3", "--", "/usr/bin/touch", mark])
        #expect(eventually { box.ticket(patient)?.why?.contains("needs 3.0 GB") == true })
        #expect(!exists(mark))
        try box.setMachine(freePct: 80)
        #expect(patient.code() == 0 && exists(mark), "it starts by itself once the other program gives the memory back")
    }

    /// With `reader: false` hog cannot say anything: it must still wake what it paused.
    @Test(arguments: [true, false]) func pausedAndResumedNothingIsLost(reader: Bool) throws {
        let box = try Sandbox(freePct: 80, #","graceMs":8000"#), file = box.dir + "/lines"
        let job = try box.start(["run", "--ram", "1", "--", "/bin/sh", "-c", "i=0; while [ $i -lt 40 ]; do echo $i >> '\(file)'; i=$((i+1)); sleep 0.03; done; echo finished"], reader: reader)
        func lines() -> [String] { ((try? String(contentsOfFile: file, encoding: .utf8)) ?? "").split(separator: "\n").map(String.init) }
        #expect(eventually { lines().count >= 3 })
        try box.setMachine(freePct: 14, #","graceMs":8000"#)
        #expect(eventually { box.ticket(job)?.isFrozen == true })
        usleep(100_000)
        let held = lines().count
        usleep(500_000)
        #expect(lines().count == held && held < 40, "nothing moves while paused")
        #expect(box.ticket(job)?.state == .running)
        try box.setMachine(freePct: 80)
        #expect(job.code() == 0)
        #expect(lines() == (0..<40).map(String.init) && job.out == "finished\n", "every line, once, in order")
        if reader { #expect(job.err.contains("paused:") && job.err.contains("going on"), "\(job.err)") }
        #expect(box.store.all().isEmpty)
    }

    @Test func aReaderThatLeavesDoesNotTakeHogAlong() throws {
        let box = try Sandbox()
        let job = try box.start(["run", "--ram", "1", "--", "/bin/sh", "-c", "sleep 0.3; exit 3"], reader: false)
        #expect(eventually { box.ticket(job)?.state == .running })
        #expect(job.code() == 3, "the command's own code, not 141")
        #expect(box.store.all().isEmpty && !exists(box.store.file(job.process.processIdentifier)))
    }

    @Test(arguments: [[], ["--cap", "1"]]) func theCommandKeepsTheUsualPipeSignal(cap: [String]) throws {
        let box = try Sandbox()
        let job = try box.start(["run", "--ram", "1"] + cap + ["--", "/usr/bin/perl", "-e", #"print $SIG{PIPE} // "usual""#])
        #expect(job.code() == 0 && job.out == "usual", "\(job.out) \(job.err)")
    }

    // MARK: the rest of the contract

    @Test func stoppedWhenPausingWasNotEnough() throws {
        let box = try Sandbox(freePct: 80, #","graceMs":300"#)
        let job = try box.start(["run", "--ram", "1", "--", "/bin/sleep", "20"])
        #expect(eventually { box.ticket(job)?.state == .running })
        try box.setMachine(freePct: 9, #","graceMs":300"#)
        #expect(job.code() == QueueCode.stopped)
        #expect(job.err.contains("Nothing is wrong with the command"), "\(job.err)")
    }

    /// Force Quit on the biggest process of a paused command, which is often the first one.
    @Test func whenItsFirstProcessIsKilledWhilePausedTheRestGoesOn() throws {
        let calm = #","graceMs":60000"#, box = try Sandbox(freePct: 80, calm), file = box.dir + "/child"
        let job = try box.start(["run", "--ram", "1", "--", "/bin/sh", "-c", "/bin/sleep 30 & echo $! > '\(file)'; wait"])
        #expect(eventually { ((try? String(contentsOfFile: file, encoding: .utf8)) ?? "").hasSuffix("\n") })
        let child = try #require(Int32(try String(contentsOfFile: file, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)))
        defer { kill(child, SIGCONT); kill(child, SIGKILL) }
        func isStopped() -> Bool {
            var info = proc_bsdinfo()
            let size = Int32(MemoryLayout<proc_bsdinfo>.size)
            return proc_pidinfo(child, PROC_PIDTBSDINFO, 0, &info, size) == size && info.pbi_status == 4
        }
        try box.setMachine(freePct: 14, calm)
        #expect(eventually { isStopped() && box.ticket(job)?.root != nil })
        kill(try #require(box.ticket(job)?.root?.pid), SIGKILL)
        #expect(job.code() == QueueCode.stopped)
        #expect(eventually { !isStopped() }, "nobody is left who knows that it is stopped")
    }

    @Test func aWaitingCommandThatIsStoppedDoesNotHoldTheLine() throws {
        let box = try Sandbox(freePct: 20), first = try box.start(["run", "--ram", "2", "--", "/usr/bin/true"])
        #expect(eventually { box.ticket(first)?.state == .waiting })
        kill(first.process.processIdentifier, SIGSTOP)
        defer { kill(first.process.processIdentifier, SIGCONT) }
        usleep(100_000)
        var t = try #require(box.ticket(first))
        t.beat -= 60_000
        try JSONEncoder().encode(t).write(to: URL(fileURLWithPath: box.store.file(t.id)), options: .atomic)
        try box.setMachine(freePct: 90)
        #expect(try box.start(["run", "--ram", "1", "--wait", "0.05", "--", "/usr/bin/true"]).code() == 0)
        kill(first.process.processIdentifier, SIGCONT)
        #expect(first.code() == 0, "and it still gets its turn")
    }

    @Test func exitCodeOutputAndNestedRuns() throws {
        let box = try Sandbox()
        let job = try box.start(["run", "--ram", "8", "--", "echo out; '\(Sandbox.binary)' run --ram 8 -- /bin/echo nested; exit 7"])
        #expect(job.code() == 7)
        #expect(job.out == "out\nnested\n")
        #expect(job.err.components(separatedBy: "done in").count == 2, "the nested one does not queue again: \(job.err)")
        #expect(try box.start(["run", "--", "/no/such/program"]).code() == QueueCode.cannotRun)
        #expect(try box.start(["run", "--ram", "15", "--", "/usr/bin/true"]).code() == QueueCode.usage, "it would never get a turn")
        #expect(try box.start(["run", "--ram", "lots", "--", "/usr/bin/true"]).code() == QueueCode.usage)
    }

    @Test func cancelWorksWhileWaitingAndWhileRunning() throws {
        let box = try Sandbox(), mark = box.dir + "/ran"
        let running = try box.start(["run", "--ram", "8", "--", "/bin/sleep", "20"])
        #expect(eventually { box.ticket(running)?.state == .running })
        let waiting = try box.start(["run", "--ram", "8", "--", "/usr/bin/touch", mark])
        #expect(eventually { box.ticket(waiting)?.state == .waiting })
        let list = try box.start(["queue"])
        #expect(list.code() == 0 && list.out.contains("Running: 1") && list.out.contains("Waiting: 1"), "\(list.out)")
        #expect(try box.start(["queue", "cancel", "\(waiting.process.processIdentifier)"]).code() == 0)
        #expect(waiting.code() == QueueCode.cancelled && !exists(mark))
        #expect(try box.start(["queue", "cancel", "\(running.process.processIdentifier)"]).code() == 0)
        #expect(running.code() == QueueCode.cancelled)
        #expect(try box.start(["queue", "cancel", "999999"]).code() == 1)
    }

    @Test func firstInLineAndSwitchedOff() throws {
        let box = try Sandbox(), order = box.dir + "/order"
        let running = try box.start(["run", "--ram", "8", "--", "/bin/sleep", "1.2"])
        #expect(eventually { box.ticket(running)?.state == .running })
        let a = try box.start(["run", "--ram", "8", "--", "echo a >> '\(order)'"])
        #expect(eventually { box.ticket(a)?.state == .waiting })
        let b = try box.start(["run", "--ram", "8", "--urgent", "--", "echo b >> '\(order)'"])
        #expect(eventually { box.ticket(b)?.state == .waiting })
        #expect(try box.start(["queue", "first", "\(running.process.processIdentifier)"]).code() == 1, "it runs already")
        #expect(try box.start(["queue", "first", "\(a.process.processIdentifier)"]).code() == 0)
        #expect(a.code() == 0 && b.code() == 0)
        #expect(try String(contentsOfFile: order, encoding: .utf8) == "a\nb\n", "ahead of the urgent one")

        try box.setMachine(freePct: 5)
        #expect(try box.start(["run", "--wait", "0", "--", "/usr/bin/true"]).code() == QueueCode.notYet)
        try box.setMachine(freePct: 10)
        #expect(try box.start(["queue", "off", "--minutes", "5"]).code() == 0)
        #expect(try box.start(["run", "--wait", "0", "--", "/bin/sleep", "0.6"]).code() == 0, "nothing waits and nothing is stopped while off")
        #expect(try box.start(["queue", "on"]).code() == 0)
        #expect(try box.start(["run", "--wait", "0", "--", "/usr/bin/true"]).code() == QueueCode.notYet)
    }

    /// Everything that waited, let go at once, is how a machine goes down.
    @Test func switchedOffTheLineGoesOneAfterTheOther() throws {
        let box = try Sandbox(freePct: 21), jobs = try (0..<3).map { _ in try box.start(["run", "--ram", "3", "--", "/bin/sleep", "1.5"]) }
        #expect(eventually { box.store.all().filter { $0.state == .waiting }.count == 3 })
        #expect(try box.start(["queue", "off"]).code() == 0)
        // When hog let each of them in, as their tickets say. How long a program takes to come up after that is up to the machine.
        var since: [Int32: Double] = [:]
        #expect(eventually { for t in box.store.all() where t.state == .running { since[t.id] = t.since }; return since.count == 3 }, "\(since)")
        for j in jobs { #expect(j.code() == 0) }
        let at = since.values.sorted()
        #expect(zip(at, at.dropFirst()).allSatisfy { $1 - $0 >= 200 }, "five ticks: \(at)")
    }

    @Test func twoPutFirstTheLaterOneWins() throws {
        let box = try Sandbox(freePct: 21), order = box.dir + "/order"
        let a = try box.start(["run", "--ram", "8", "--", "echo a >> '\(order)'; sleep 0.2"])
        #expect(eventually { box.ticket(a)?.state == .waiting })
        let b = try box.start(["run", "--ram", "8", "--", "echo b >> '\(order)'; sleep 0.2"])
        #expect(eventually { box.ticket(b)?.state == .waiting })
        // Pressed a second apart. Which of them sees it first depends on the machine: the time of the click decides.
        let now = Date()
        for (j, at) in [(b, now), (a, now.addingTimeInterval(-1))] {
            let file = box.store.flagFile("first", j.process.processIdentifier), side = file + ".tmp"
            #expect(FileManager.default.createFile(atPath: side, contents: Data()))
            try FileManager.default.setAttributes([.modificationDate: at], ofItemAtPath: side)
            #expect(rename(side, file) == 0)
        }
        #expect(eventually { [a, b].allSatisfy { (box.ticket($0)?.rank ?? 0) < 0 } } && (box.ticket(b)?.rank ?? 0) < (box.ticket(a)?.rank ?? 0), "\(box.store.all())")
        try box.setMachine(freePct: 90)
        #expect(a.code() == 0 && b.code() == 0)
        #expect(try String(contentsOfFile: order, encoding: .utf8) == "b\na\n")
    }

    @Test func aRequestForWhoeverHadTheNumberBeforeIsForgotten() throws {
        let box = try Sandbox()
        #expect(box.store.prepare())
        // The shell writes the flags under its own number and then becomes hog.
        let job = try box.start(shell: "touch '\(box.store.directory)/'$$.cancel '\(box.store.directory)/'$$.resume; exec '\(Sandbox.binary)' run --ram 1 -- /bin/echo ran")
        #expect(job.out(when: 0) == "ran\n")
    }

    @Test func aPersonCanResumeAPausedCommand() throws {
        let box = try Sandbox(freePct: 80, #","graceMs":8000"#)
        let job = try box.start(["run", "--ram", "1", "--", "/bin/sleep", "0.8"])
        #expect(eventually { box.ticket(job)?.state == .running })
        try box.setMachine(freePct: 14, #","graceMs":8000"#)
        #expect(eventually { box.ticket(job)?.isFrozen == true })
        #expect(try box.start(["queue", "resume", "\(job.process.processIdentifier)"]).code() == 0)
        #expect(job.code() == 0, "it goes on although the machine is still short: \(job.err)")
    }

    @Test func aStoppedHogTakesItsCommandAlong() throws {
        let box = try Sandbox(), file = box.dir + "/pid"
        let job = try box.start(["run", "--ram", "1", "--", "/bin/sh", "-c", "echo $$ > '\(file)'; exec /bin/sleep 20"])
        #expect(eventually { ((try? String(contentsOfFile: file, encoding: .utf8)) ?? "").hasSuffix("\n") })
        let pid = try #require(Int32(try String(contentsOfFile: file, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)))
        #expect(TicketStore.alive(pid))
        #expect(kill(job.process.processIdentifier, SIGTERM) == 0)
        #expect(job.code() == 128 + SIGTERM)
        #expect(eventually(3) { !TicketStore.alive(pid) }, "the command must not go on unwatched")
        #expect(box.store.all().isEmpty)
        #expect(try box.end()["why"] as? String == "signal")
    }

    /// `hog run` at the head of a group of its own, as a terminal or a session starts it.
    func startInAGroup(_ box: Sandbox, _ command: [String]) throws -> Job {
        try box.start(shell: "exec /usr/bin/perl -e 'setpgrp; exec @ARGV' '\(Sandbox.binary)' run --ram 1 -- " + command.map { "'\($0)'" }.joined(separator: " "))
    }

    func read(_ file: String) -> String { (try? String(contentsOfFile: file, encoding: .utf8)) ?? "" }

    /// Ctrl-C, or a tool whose time is up: the whole group hears it, the script puts back what it had changed, and hog is not in its way. Also when all of it stands still.
    @Test(arguments: [SIGINT, SIGTERM, SIGHUP], [false, true]) func aScriptToldToEndPutsThingsBack(signal: Int32, paused: Bool) throws {
        let calm = #","graceMs":60000"#, box = try Sandbox(freePct: 80, calm), file = box.dir + "/source", script = box.dir + "/try.sh"
        try Data("trap \"/bin/sleep 0.4; /usr/bin/true; echo original > '\(file)'\" EXIT\necho changed > '\(file)'\n/bin/sleep 20\necho next >> '\(file)'\n".utf8).write(to: URL(fileURLWithPath: script))
        let job = try startInAGroup(box, ["/bin/bash", script])
        #expect(eventually { read(file) == "changed\n" && box.ticket(job)?.root != nil })
        if paused {
            try box.setMachine(freePct: 14, calm)
            #expect(eventually { box.ticket(job)?.isFrozen == true })
        }
        usleep(100_000)
        #expect(kill(-job.process.processIdentifier, signal) == 0)
        #expect(job.code() == 128 + signal && read(file) == "original\n", "\(read(file)) \(job.err)")
        #expect(job.err.contains("STOPPED") && box.store.all().isEmpty)
    }

    /// The first process of the command ends at once, the rest does not listen. hog may notice the end before it notices the signal: it must not leave the rest alone.
    @Test func whatIsLeftAfterASignalIsStoppedToo() throws {
        let box = try Sandbox(), pid = box.dir + "/pid"
        let job = try startInAGroup(box, ["/bin/sh", "-c", "/usr/bin/perl -e \"\\$SIG{TERM} = q(IGNORE); print qq(ready\\n); sleep 30\" & echo $! > \"$0\"; wait", pid])
        #expect(eventually { read(pid).hasSuffix("\n") && box.ticket(job)?.root != nil })
        let left = try #require(Int32(read(pid).trimmingCharacters(in: .whitespacesAndNewlines)))
        usleep(300_000)
        // hog looks late: both have happened when it does.
        kill(job.process.processIdentifier, SIGSTOP)
        kill(-job.process.processIdentifier, SIGTERM)
        usleep(300_000)
        kill(job.process.processIdentifier, SIGCONT)
        #expect(job.code() == 128 + SIGTERM && eventually { !TicketStore.alive(left) }, "\(job.err)")
    }

    /// It does not listen. A second signal is meant.
    @Test func toldTwiceItEndsAtOnce() throws {
        let box = try Sandbox(), job = try startInAGroup(box, ["/bin/sh", "-c", "trap : INT; while :; do /bin/sleep 0.2; done"])
        #expect(eventually { box.ticket(job)?.root != nil })
        usleep(300_000)
        let began = Date()
        kill(-job.process.processIdentifier, SIGINT)
        usleep(100_000)
        kill(-job.process.processIdentifier, SIGINT)  // the same one, passed on by somebody
        usleep(700_000)
        #expect(job.process.isRunning, "it gets a moment")
        kill(-job.process.processIdentifier, SIGINT)
        #expect(job.code() == 128 + SIGINT && Date().timeIntervalSince(began) < 2.5)
        #expect(box.store.all().isEmpty)
    }

    /// Whoever stops the inner `hog run` means its command.
    @Test func aNestedRunIsTheCommandItself() throws {
        let box = try Sandbox(), file = box.dir + "/pid", hog = "'\(Sandbox.binary)'"
        let job = try box.start(["run", "--ram", "1", "--", "\(hog) run --ram 1 -- /bin/sleep 20 & echo $! > '\(file)'; wait $!; echo ended $?; \(hog) run -- /no/such/program; echo $?"])
        #expect(eventually { read(file).hasSuffix("\n") })
        let pid = try #require(Int32(read(file).trimmingCharacters(in: .whitespacesAndNewlines)))
        #expect(eventually { ProcessTree.name(pid) == "sleep" })
        kill(pid, SIGTERM)
        #expect(job.code() == 0 && job.out == "ended 143\n127\n", "\(job.out)")
        #expect(job.err.contains("cannot run /no/such/program"))
    }

    /// The level says there is plenty, and yet it holds more than the machine has. Here the machine is said to have a quarter of a gigabyte.
    @Test func moreThanTheMachineHasIsStoppedThoughMuchIsFree() throws {
        let box = try Sandbox(freePct: 80, #","totalGb":0.25"#)
        let job = try box.start(["run", "--ram", "0.1", "--", "/usr/bin/perl", "-e", #"$| = 1; my $x = "a" x (400*1024*1024); print "got it"; sleep 30; print "survived""#])
        #expect(job.code() == QueueCode.stopped && !job.out.contains("survived"), "\(job.out) \(job.err)")
        #expect(job.err.contains("perl holds") && job.err.contains("more than all the memory of this machine") && !job.err.contains("--ram"), "\(job.err)")
        #expect(read(box.log).contains(#""why":"size""#) && !read(box.log).contains(#""stray""#))
    }

    /// The case no watcher is fast enough for: one huge block. The kernel refuses it.
    @Test func theCapRefusesOneHugeBlock() throws {
        let box = try Sandbox()
        let block = ["/usr/bin/perl", "-e", #"my $x = "a" x (380*1024*1024); print "got it""#]
        let capped = try box.start(["run", "--ram", "2", "--cap", "0.25", "--"] + block)
        #expect(capped.code() != 0 && !capped.out.contains("got it"), "\(capped.out) \(capped.err)")
        let small = try box.start(["run", "--ram", "2", "--cap", "0.25", "--", "/bin/echo", "fine"])
        #expect(small.code() == 0 && small.out == "fine\n", "\(small.err)")
    }

    @Test func flagsOfTheCommandStayWithTheCommand() throws {
        var lang = Lang.en
        let r = try QueueCommands.parseRun(["--ram", "1,5", "--yield", "--", "yarn", "jest", "--ram", "9"], lang: &lang)
        #expect(r.command == ["yarn", "jest", "--ram", "9"] && r.ramGb == 1.5 && r.rank == 2 && r.waitMinutes == 60)
        #expect(try QueueCommands.parseRun(["yarn", "jest", "--maxWorkers=2"], lang: &lang).command == ["yarn", "jest", "--maxWorkers=2"])
        #expect(try QueueCommands.parseRun(["--ram=2gb", "--urgent", "x"], lang: &lang).ramGb == 2)
        #expect(throws: UsageError.self) { try QueueCommands.parseRun(["--maxWorkers=2", "yarn"], lang: &lang) }
        #expect(throws: UsageError.self) { try QueueCommands.parseRun(["--ram", "2"], lang: &lang) }
        // What the person asked for counts, whatever else is said and in which order.
        for said in [["--asked", "build it now", "--no-build", "only lists the films"], ["--no-build", "only lists the films", "--asked", "build it now"]] {
            #expect(try QueueCommands.parseRun(said + ["--", "x"], lang: &lang).leave == .asked("build it now"))
        }
    }
}

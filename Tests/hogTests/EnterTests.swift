import Darwin
import Foundation
import Testing
@testable import hog
@testable import HogCore

/// `hog enter`: a shell that is running already asks for a turn. Real processes started by the test, fake machine numbers.
@Suite(.serialized) struct EnterTests {
    typealias Sandbox = RunTests.Sandbox
    let hog = "'\(RunTests.Sandbox.binary)'"

    /// The line the gate puts in front, and then `rest`, the way Claude Code runs it.
    func start(_ box: Sandbox, _ flags: String, _ rest: String) throws -> RunTests.Job {
        try box.start(shell: "\(hog) enter --for $$ \(flags); case $? in 75|130|137|143) exit;; esac; trap 'exit 137' XCPU\n\(rest)")
    }

    func eventually(_ s: Double = 8, _ ready: () -> Bool) -> Bool {
        let until = Date().addingTimeInterval(s)
        while Date() < until { if ready() { return true }; usleep(10_000) }
        return ready()
    }

    func lines(_ path: String) -> [String] { ((try? String(contentsOfFile: path, encoding: .utf8)) ?? "").split(separator: "\n").map(String.init) }

    @Test func theCommandRunsInItsOwnShellAndKeepsItsExitCode() throws {
        let box = try Sandbox()
        let job = try start(box, "--soft --ram 1 --kind jest --where web-app --name tests", "cd /private/tmp && f() { echo \"f in $PWD\"; } && f\ncat <<'E'\nfrom a here-document\nE\n(exit 7)")
        #expect(job.code() == 7)
        #expect(job.out == "f in /private/tmp\nfrom a here-document\n")
        #expect(job.err.contains("running now"), "\(job.err)")
        #expect(eventually { box.store.all().isEmpty })
        let end = try box.end()
        #expect(end["kind"] as? String == "jest" && end["place"] as? String == "web-app" && end["code"] == nil, "\(end)")
    }

    @Test func itWaitsForItsTurnAndThenGoesOn() throws {
        let box = try Sandbox(), mark = box.dir + "/ran"
        let first = try box.start(["run", "--ram", "8", "--", "/bin/sleep", "1.2"])
        #expect(eventually { box.ticket(first)?.state == .running })
        let second = try start(box, "--ram 8", "touch '\(mark)'")
        #expect(eventually { box.store.all().contains { $0.state == .waiting } })
        usleep(300_000)
        #expect(access(mark, F_OK) != 0 && first.process.isRunning)
        #expect(second.code() == 0 && access(mark, F_OK) == 0)
        #expect(second.err.contains("waiting (number"), "\(second.err)")
    }

    /// What the gate says of a command that a session stands and waits for is on its ticket, from the shell to whoever watches it. For `hog run` nobody can say that.
    @Test func whoeverIsStoodForSaysSoOnItsTicket() throws {
        let box = try Sandbox(freePct: 20), mark = box.dir + "/ran"
        let waiting = try start(box, "--soft --ram 9 --quick", "touch '\(mark)'")
        #expect(eventually { box.store.all().first?.state == .waiting } && box.store.all().first?.quick == true)
        let id = try #require(box.store.all().first?.id)
        #expect(try box.start(["queue", "cancel", "\(id)"]).code() == 0)
        #expect(waiting.code() == QueueCode.cancelled)
        let run = try box.start(["run", "--quick", "--ram", "1", "--", "/usr/bin/touch", mark])
        #expect(run.code() == 2 && access(mark, F_OK) != 0 && run.err.contains("--quick"), "\(run.err)")
    }

    /// Six sessions call in the same moment, the CPU has nothing to spare, and each sees that no other such command runs. One at a time goes in without waiting for the CPU, not all six. They find out about the CPU as on
    /// a real machine: only when somebody measures it.
    @Test func ofSeveralInTheSameMomentOneGoesIn() throws {
        let box = try Sandbox(freePct: 90, #","cpuIdle":3,"cpuLate":true"#)
        let build = try box.start(["run", "--ram", "0.5", "--", "/bin/sleep", "30"])
        #expect(eventually { box.ticket(build)?.state == .running })
        let jobs = try (0..<6).map { _ in try start(box, "--soft --quick --ram 0.5", "sleep 0.4") }
        var most = 0, seen: Set<Int32> = []
        #expect(eventually(20) {
            let running = box.store.all().filter { $0.state == .running && $0.quick == true }
            most = max(most, running.count)
            seen.formUnion(running.map(\.id))
            return jobs.allSatisfy { !$0.process.isRunning }
        })
        #expect(most == 1 && seen.count == 6 && jobs.allSatisfy { $0.code() == 0 }, "\(most) at once, \(seen.count) of them seen")
        build.process.terminate()
    }

    /// macOS may not say what the CPU has left. Nobody is kept waiting for a number that does not come.
    @Test func aCPUThatCannotBeMeasuredKeepsNobodyOut() throws {
        let box = try Sandbox(freePct: 90, #","cpuIdle":-1"#)
        let build = try box.start(["run", "--ram", "0.5", "--", "/bin/sleep", "30"])
        #expect(eventually { box.ticket(build)?.state == .running })
        #expect(try start(box, "--soft --ram 0.5", "true").code() == 0)
        build.process.terminate()
    }

    @Test func refusedMeansNothingRuns() throws {
        let box = try Sandbox(freePct: 20), mark = box.dir + "/ran"
        let job = try start(box, "--ram 3 --wait 0", "touch '\(mark)'")
        #expect(job.code() == QueueCode.notYet && access(mark, F_OK) != 0 && job.err.contains("NOTHING was run"), "\(job.err)")
        let waiting = try start(box, "--ram 3", "touch '\(mark)'")
        #expect(eventually { box.store.all().first?.state == .waiting })
        let id = try #require(box.store.all().first?.id)
        #expect(try box.start(["queue", "cancel", "\(id)"]).code() == 0)
        #expect(waiting.code() == QueueCode.cancelled && access(mark, F_OK) != 0)
    }

    /// hog itself does not work: the command runs all the same.
    @Test func aBrokenHogDoesNotStopTheCommand() throws {
        let box = try Sandbox()
        #expect(try box.start(shell: "/no/such/hog enter --for $$; case $? in 75|130|137|143) exit;; esac\necho ran").out(when: 0) == "ran\n")
        #expect(try start(box, "--no-such-flag", "echo ran").out(when: 0) == "ran\n")
        #expect(try box.start(["enter", "--for", "1"]).code() == QueueCode.usage)
        #expect(try box.start(["enter", "--for", "\(getpid())"]).code() == QueueCode.usage, "what called it is no shell: `$PPID` for `$$` would have hog watch, and pause, the session itself")
        let me = try #require(ProcessMark(living: getpid()))
        #expect(try box.start(["guard", "--for", "\(me.pid).\(me.sec).\(me.usec)"]).code(within: 3) != 0, "nor does it watch what it is told by hand")
    }

    @Test func aGuessGrowsInsteadOfStoppingTheCommand() throws {
        let grow = #"/usr/bin/perl -e 'my @a; for (1..30) { push @a, "x" x 10485760; select(undef,undef,undef,0.01) } select(undef,undef,undef,0.5); print "whole\n"'"#
        let box = try Sandbox()
        #expect(try start(box, "--soft --ram 0.1", grow).out(when: 0) == "whole\n")
        #expect(eventually { box.store.all().isEmpty })
        let share = try #require(box.end()["ram"] as? Double)
        #expect(share > 0.25, "the share followed what it used")
    }

    @Test func theShellIsStoppedWithWhatExplodesInIt() throws {
        let box = try Sandbox(freePct: 80, RunTests.tight), go = box.dir + "/go"
        let job = try start(box, "--ram 0.1", RunTests.explosion(after: go))
        try RunTests().squeeze(box)
        FileManager.default.createFile(atPath: go, contents: nil)
        #expect(eventually { box.store.all().first?.isFrozen == true })
        try box.setMachine(freePct: 12)
        #expect(job.code() == QueueCode.stopped)
        #expect(!job.out.contains("after"), "\(job.out)")
        #expect(job.err.contains("STOPPED (exit 137)"), "said before the shell is gone: \(job.err)")
    }

    /// On a machine with a lot open, what hog guesses may never be free.
    @Test func aGuessDoesNotKeepACommandOutForEver() throws {
        let box = try Sandbox(freePct: 40)
        let job = try start(box, "--soft --ram 5", "echo ran")
        #expect(job.out(when: 0) == "ran\n")
        #expect(job.err.contains("with the 2.5 GB there is"), "\(job.err)")
        #expect(try start(box, "--ram 5 --wait 0.02", "echo ran").code() == QueueCode.notYet, "the caller's own number is kept")

        // A server the keeper looks after stays open all day.
        let server = Process()
        server.executableURL = URL(fileURLWithPath: "/bin/sleep")
        server.arguments = ["30"]
        try server.run()
        defer { server.terminate() }
        box.store.save(Ticket(id: server.processIdentifier, state: .running, rank: 2, at: 1, ram: 1.2, name: "server", since: TicketStore.nowMs(), used: 1, soft: true, by: TicketStore.heir,
                              root: ProcessMark(living: server.processIdentifier)))
        #expect(try start(box, "--soft --ram 5", "echo ran").out(when: 0) == "ran\n")
        // A person puts it in front of everybody: it goes in with what there is now, or the whole line would stand behind it.
        box.store.save(Ticket(id: getpid(), state: .running, at: 1, ram: 4, name: "build", since: TicketStore.nowMs(), used: 4, by: "hog"))
        let wanted = try start(box, "--soft --ram 6 --wait 9", "ps -o nice= -p $$")
        #expect(eventually { box.store.all().contains { $0.state == .waiting && $0.why != nil } })
        let number = try #require(box.store.all().first { $0.state == .waiting }?.id)
        #expect(try box.start(shell: "\(hog) queue first \(number)").code() == 0)
        #expect(wanted.code(within: 3) == 0 && Int32(wanted.out.trimmingCharacters(in: .whitespacesAndNewlines)) == max(getpriority(PRIO_PROCESS, 0), 5), "and before the others at the CPU: \(wanted.out) \(wanted.err)")
        box.store.drop(getpid())
        // One that came through the gate counts as something that ends, but not for ever.
        box.store.drop(server.processIdentifier)
        box.store.save(Ticket(id: getpid(), state: .running, at: 1, ram: 4, name: "build", since: TicketStore.nowMs(), used: 4, by: "hog"))
        #expect(try start(box, "--soft --ram 4", "echo ran").out(when: 0) == "ran\n")
        box.store.drop(getpid())
    }

    @Test func pausedAndResumedNothingIsLost() throws {
        let box = try Sandbox(freePct: 80, #","graceMs":8000"#), file = box.dir + "/lines"
        let job = try start(box, "--soft --ram 1", "i=0; while [ $i -lt 40 ]; do echo $i >> '\(file)'; i=$((i+1)); sleep 0.03; done")
        #expect(eventually { lines(file).count >= 3 })
        try box.setMachine(freePct: 14, #","graceMs":8000"#)
        #expect(eventually { box.store.all().first?.isFrozen == true })
        usleep(150_000)
        let ticket = try #require(box.store.all().first), held = lines(file).count
        #expect(ticket.root?.pid == job.process.processIdentifier && ticket.held?.contains { $0.pid == job.process.processIdentifier } == true, "another hog could let it go again")
        usleep(400_000)
        #expect(lines(file).count == held && held < 40)
        try box.setMachine(freePct: 80)
        #expect(job.code() == 0 && lines(file) == (0..<40).map(String.init))
    }

    /// `nohup … &`: the shell ends, the work does not.
    @Test func whatTheShellLeavesRunningIsStillWatched() throws {
        let box = try Sandbox()
        let big = #"/usr/bin/perl -e 'my $x = "x" x (350*1024*1024); sleep 20'"#
        let job = try start(box, "--soft --ram 1", "nohup \(big) > /dev/null 2>&1 &\nsleep 0.7; echo gone")
        #expect(job.out(when: 0) == "gone\n", "nobody waits for hog")
        #expect(eventually { (box.store.all().first?.used ?? 0) > 0.3 }, "\(box.store.all())")
        let id = try #require(box.store.all().first?.id)
        #expect(try box.start(["queue", "cancel", "\(id)"]).code() == 0)
        #expect(eventually { box.store.all().isEmpty })
        // Something small is let go, not stopped.
        let small = try start(box, "--soft --ram 1", "/bin/sleep 6 & echo $!")
        let pid = try #require(Int32(small.out(when: 0).trimmingCharacters(in: .whitespacesAndNewlines)))
        #expect(eventually { box.store.all().isEmpty } && TicketStore.alive(pid))
        kill(pid, SIGKILL)
    }

    /// The shell is gone a millisecond after it started the work, and what it left has no parent to be found by.
    @Test(arguments: ["nohup %@ > /dev/null 2>&1 &", "(%@ > /dev/null 2>&1 &)"]) func workLeftBehindAtOnceIsStillWatched(line: String) throws {
        let box = try Sandbox(), big = #"/usr/bin/perl -e 'my $x = "x" x (350*1024*1024); sleep 20'"#
        let job = try start(box, "--soft --ram 1", line.replacingOccurrences(of: "%@", with: big) + "\necho gone")
        #expect(job.out(when: 0) == "gone\n")
        #expect(eventually { (box.store.all().first?.used ?? 0) > 0.3 }, "\(box.store.all())")
        let t = try #require(box.store.all().first)
        #expect(t.root?.isAlive == true && t.root?.pid != job.process.processIdentifier, "somebody else could take over from here")
        #expect(try box.start(["queue", "cancel", "\(t.id)"]).code() == 0)
        #expect(eventually { box.store.all().isEmpty })
    }

    /// `psql` in the middle of a transaction: paused, it would keep the tables of a server locked for everybody. It is small, and small ones are left alone.
    @Test func aSmallCommandIsNotPaused() throws {
        let box = try Sandbox(freePct: 80, #","graceMs":300,"worthGb":0.5"#)
        let job = try start(box, "--soft --ram 1", "sleep 1.5; echo whole")
        #expect(eventually { box.store.all().first?.state == .running })
        try box.setMachine(freePct: 5, #","graceMs":300,"worthGb":0.5"#)
        for _ in 0..<10 { #expect(box.store.all().first?.isFrozen != true); usleep(100_000) }
        #expect(job.code() == 0 && job.out == "whole\n")
    }

    /// Short of memory, but not falling: a fast fall is an emergency of its own.
    func becomeShort(_ box: Sandbox, _ extra: String) throws {
        try box.setMachine(freePct: 17, extra)
        usleep(1_500_000)
        #expect(eventually { box.store.all().first?.isFrozen != true })
        try box.setMachine(freePct: 14, extra)
    }

    @Test func whatChangesThingsElsewhereIsNotPausedForLong() throws {
        let slow = #","graceMs":8000"#, box = try Sandbox(freePct: 80, slow), other = try Sandbox(), psql = box.dir + "/psql"
        try FileManager.default.copyItem(atPath: Sandbox.binary, toPath: psql)  // any program of that name
        let job = try start(box, "--soft --ram 1", #"HOG_QUEUE_TEST='{"freePct":80}' "# + "HOG_QUEUE_DIR='\(other.store.directory)' HOG_QUEUE_LOG=/dev/null '\(psql)' run --ram 1 -- /bin/sleep 4; echo saved; /bin/sleep 1; echo whole")
        #expect(eventually { box.store.all().first?.firm == true })
        try becomeShort(box, slow)
        usleep(700_000)
        #expect(box.store.all().first?.isFrozen != true && !job.out.contains("saved"), "well past the 0.1 s after which others are paused")
        #expect(eventually { box.store.all().first?.isFrozen == true }, "done elsewhere: like any other command")
        #expect(job.out.contains("saved") && !job.out.contains("whole") && box.store.all().first?.firm == nil)
        try box.setMachine(freePct: 80)
        #expect(job.code() == 0 && job.out == "saved\nwhole\n")
    }

    /// hog sees by itself that something in it works a screen. One other command has a place next to it, further back than usual; the next one waits for the CPU.
    @Test func whileAScreenIsTestedOthersGoOneByOne() throws {
        let box = try Sandbox(freePct: 80, #","cpuIdle":20"#), data = box.dir + "/.config/hog/calm.d", mark = box.dir + "/ran"
        // In this home `cat` is such a program.
        try FileManager.default.createDirectory(atPath: data, withIntermediateDirectories: true)
        try Data(#"{"id":"test","programs":[{"name":"cat"}]}"#.utf8).write(to: URL(fileURLWithPath: data + "/test.json"))
        let test = try box.start(shell: "\(hog) enter --for $$ --soft --ram 1; /bin/sleep 60 | /bin/cat", ["CFFIXED_USER_HOME": box.dir])
        #expect(eventually { box.store.all().first?.needsCalm == true })
        let first = try start(box, "--soft --ram 1 --wait 9 --name first", "ps -o nice= -p $$; /bin/sleep 60")
        #expect(eventually { box.store.all().contains { $0.name == "first" && $0.state == .running } })
        #expect(eventually { Int32(first.out.trimmingCharacters(in: .whitespacesAndNewlines)) == max(getpriority(PRIO_PROCESS, 0), 15) }, "\(first.out) \(first.err)")
        let second = try start(box, "--soft --ram 1 --wait 9 --name second", "touch '\(mark)'")
        #expect(eventually { box.store.all().contains { $0.name == "second" && $0.why?.contains("needs a calm machine") == true } })
        #expect(access(mark, F_OK) != 0 && test.process.isRunning && first.process.isRunning)
        try box.setMachine(freePct: 80, #","cpuIdle":30"#)
        #expect(second.code() == 0 && access(mark, F_OK) == 0, "\(second.err)")
        for name in ["first", "shell \(test.process.processIdentifier)"] {
            let number = try #require(box.store.all().first { $0.name == name }?.id, "\(name): \(box.store.all().map(\.name))")
            #expect(try box.start(shell: "\(hog) queue cancel \(number)").code() == 0)
        }
        #expect(first.code() != nil && test.code() != nil && eventually { box.store.all().isEmpty })
    }

    /// A migration next to a build: it is the last to give way, and then the other side sees a broken connection, not the end of the data.
    @Test func aBigCommandThatWorksOutsideIsStoppedInAnOrderThatHurtsNobody() throws {
        let quick = #","graceMs":4000,"worthGb":0.1"#, box = try Sandbox(freePct: 80, quick), data = box.dir + "/.config/hog/outside.d", table = box.dir + "/table"
        // In this home `cat` is a program that changes something elsewhere.
        try FileManager.default.createDirectory(atPath: data, withIntermediateDirectories: true)
        try Data(#"{"id":"test","programs":[{"name":"cat"}]}"#.utf8).write(to: URL(fileURLWithPath: data + "/test.json"))
        let big = #"/usr/bin/perl -e 'my $x = "x" x (150*1024*1024); sleep 20'"#
        let job = try box.start(shell: "\(hog) enter --for $$ --soft --ram 1; (echo one; /bin/sleep 20; echo two) | /bin/cat > '\(table)' & \(big); echo next >> '\(table)'", ["CFFIXED_USER_HOME": box.dir])
        #expect(eventually { (box.store.all().first?.used ?? 0) > 0.14 && box.store.all().first?.firm == true })
        try becomeShort(box, quick)
        usleep(300_000)
        #expect(box.store.all().first?.isFrozen != true && job.process.isRunning, "not paused below the brake")
        #expect(job.code() == SIGHUP && job.err.contains("STOPPED (exit 137)") && job.err.contains("look before you run it again"), "but stopped when that lasts and nobody else is there: \(job.err)")
        #expect(eventually { box.store.all().isEmpty })
        #expect(try String(contentsOfFile: table, encoding: .utf8) == "one\n")
    }

    /// Scripts put back what they changed for a while (`trap … EXIT`), and some forget to exit when they are told to end.
    @Test(arguments: ["EXIT", "EXIT INT TERM", "EXIT HUP INT TERM"], ["", "/usr/bin/nohup "]) func aScriptThatIsStoppedPutsThingsBack(signals: String, nohup: String) throws {
        let box = try Sandbox(), file = box.dir + "/source", script = box.dir + "/try.sh"
        try Data("trap \"echo original > '\(file)'\" \(signals)\necho changed > '\(file)'\n/bin/sleep 20\necho next >> '\(file)'\n".utf8).write(to: URL(fileURLWithPath: script))
        let job = try start(box, "--soft --ram 1", "\(nohup)/bin/bash '\(script)' > /dev/null 2>&1; echo after >> '\(file)'")
        #expect(eventually { lines(file) == ["changed"] })
        usleep(100_000)
        let id = try #require(box.store.all().first?.id)
        #expect(try box.start(["queue", "cancel", "\(id)"]).code() == 0)
        #expect(job.code() == QueueCode.stopped && lines(file) == ["original"], "\(lines(file))")
    }

    /// The same trap in the line of the session itself.
    @Test(arguments: ["EXIT", "EXIT HUP INT TERM"]) func aTrapInTheLineItselfDoesNotLetItGoOn(signals: String) throws {
        let box = try Sandbox(), file = box.dir + "/source"
        let job = try start(box, "--soft --ram 1", "trap \"echo original > '\(file)'\" \(signals); echo changed > '\(file)'; /bin/sleep 20; echo next >> '\(file)'")
        #expect(eventually { lines(file) == ["changed"] })
        usleep(100_000)
        #expect(try box.start(["queue", "cancel", "\(try #require(box.store.all().first?.id))"]).code() == 0)
        #expect(job.code() == QueueCode.stopped && lines(file) == ["original"], "\(lines(file))")
    }

    /// Whoever reads the shell's output sees the end as soon as the shell is done.
    @Test func thePipeIsNotKeptOpen() throws {
        let box = try Sandbox(), start = Date()
        let job = try box.start(shell: "/bin/sh -c '\(hog.replacingOccurrences(of: "'", with: "")) enter --for $$ --soft --ram 1; /bin/sleep 5 >/dev/null 2>&1 & exit 0' 2>&1 | /bin/cat > /dev/null; echo read")
        #expect(job.out(when: 0) == "read\n" && Date().timeIntervalSince(start) < 3)
    }

    @Test func aRunInsideAnEnteredShellDoesNotQueueAgain() throws {
        let box = try Sandbox()
        let job = try start(box, "--ram 8", "\(hog) run --ram 8 --wait 0 -- /bin/echo inside; \(hog) enter --for $$ --ram 8 --wait 0; echo $?")
        #expect(job.out(when: 0) == "inside\n0\n", "\(job.err)")
    }

    /// `killall hog`: what waits must not start all at once, and what runs must not be stopped.
    @Test func withoutItsWatcherNothingNewStartsAndNothingRunningStops() throws {
        let box = try Sandbox(freePct: 20), mark = box.dir + "/ran"
        let waiting = try start(box, "--ram 3", "touch '\(mark)'")
        #expect(eventually { box.store.all().first?.state == .waiting })
        kill(try #require(box.store.all().first?.id), SIGTERM)
        #expect(waiting.code() == QueueCode.cancelled && access(mark, F_OK) != 0)
        // Killed without a chance to answer: another one waits in its place.
        let again = try start(box, "--ram 3", "touch '\(mark)'")
        #expect(eventually { box.store.all().first?.state == .waiting })
        let first = try #require(box.store.all().first?.id)
        kill(first, SIGKILL)
        #expect(eventually { box.store.all().contains { $0.id != first && $0.state == .waiting } })
        #expect(access(mark, F_OK) != 0)
        try box.setMachine(freePct: 80)
        #expect(again.code() == 0 && access(mark, F_OK) == 0)

        let running = try start(box, "--soft --ram 1", "sleep 3; echo whole")
        #expect(eventually { box.store.all().contains { $0.state == .running && $0.root != nil } })
        let watcher = try #require(box.store.all().first)
        kill(watcher.id, SIGTERM)
        #expect(eventually { !TicketStore.alive(watcher.id) })
        let left = FileManager.default.contents(atPath: box.store.file(watcher.id)).flatMap { try? JSONDecoder().decode(Ticket.self, from: $0) }
        #expect(left?.root == watcher.root, "whoever watches next finds it")
        #expect(running.out(when: 0) == "whole\n")
    }

    /// The session gives up while the command still waits.
    @Test func aShellThatIsGoneLeavesTheLine() throws {
        let box = try Sandbox(freePct: 20)
        let job = try start(box, "--ram 3", "echo no")
        #expect(eventually { box.store.all().first?.state == .waiting })
        kill(job.process.processIdentifier, SIGKILL)
        #expect(eventually { box.store.all().isEmpty }, "\(box.store.all())")
    }
}

extension RunTests.Sandbox {
    /// A shell line, as Claude Code runs one.
    func start(shell line: String, _ more: [String: String] = [:]) throws -> RunTests.Job {
        let p = Process(), out = dir + "/out-\(UUID().uuidString)", err = dir + "/err-\(UUID().uuidString)"
        for f in [out, err] { FileManager.default.createFile(atPath: f, contents: nil) }
        p.executableURL = URL(fileURLWithPath: "/bin/zsh")
        p.arguments = ["-fc", "eval \"$1\"", "zsh", line]
        p.currentDirectoryURL = URL(fileURLWithPath: dir)
        p.environment = ["PATH": "/usr/bin:/bin", "HOG_LANG": "en", "HOG_QUEUE_DIR": store.directory, "HOG_QUEUE_LOG": log, "HOG_QUEUE_POLICY": "{}", "HOG_QUEUE_TEST": machine].merging(more) { $1 }
        p.standardInput = FileHandle.nullDevice
        p.standardOutput = try FileHandle(forWritingTo: URL(fileURLWithPath: out))
        p.standardError = try FileHandle(forWritingTo: URL(fileURLWithPath: err))
        try p.run()
        return RunTests.Job(process: p, outFile: out, errFile: err)
    }
}

extension RunTests.Job {
    func out(when expected: Int32) -> String {
        let c = code()
        return c == expected ? out : "exit \(c.map(String.init) ?? "none"): \(out) \(err)"
    }
}

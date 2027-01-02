import Darwin
import Foundation
import Testing
@testable import HogCore

/// The always-on part. Only processes these tests start are ever signalled; the machine's numbers are fake, the "Claude session" is
/// the test itself.
@Suite(.serialized) struct KeeperTests {
    final class Box {
        let dir = NSTemporaryDirectory() + "hog-keeper-test-\(UUID().uuidString)"
        var started: [Process] = []
        var store: TicketStore { TicketStore(directory: dir + "/queue") }
        var machine: String { dir + "/machine.json" }

        init() throws {
            try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
            #expect(store.prepare())
            try setMachine(80)
        }
        deinit {
            // With all that is under it: a shell that is killed leaves what it runs behind, 120 MB each for half a minute.
            let running = ProcessTree.table()
            var its = Set(started.filter(\.isRunning).map(\.processIdentifier)), found = 0
            while its.count > found {
                found = its.count
                its.formUnion(running.filter { its.contains($0.ppid) }.map(\.id.pid))
            }
            for pid in its { kill(pid, SIGCONT); kill(pid, SIGKILL) }
            for p in started where p.isRunning { p.waitUntilExit() }
            try? FileManager.default.removeItem(atPath: dir)
        }

        func setMachine(_ free: Double, totalGb: Double = 16) throws {
            try Data(#"{"freePct":\#(free),"totalGb":\#(totalGb),"brakeMs":100,"graceMs":60000,"worthGb":0}"#.utf8).write(to: URL(fileURLWithPath: machine), options: .atomic)
        }

        func start(_ path: String, _ args: [String]) throws -> Int32 {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: path)
            p.arguments = args
            p.standardOutput = FileHandle.nullDevice
            try p.run()
            started.append(p)
            return p.processIdentifier
        }

        func keeper(sessions: [Int32] = [], bigGb: Double = 1) -> Keeper {
            var k = Keeper(store: store, policy: QueuePolicy(), probe: MachineProbe(["HOG_QUEUE_TEST": machine]), log: QueueLog(file: dir + "/log.jsonl"), sessions: { sessions })
            k.bigGb = bigGb
            return k
        }

        var log: String { (try? String(contentsOfFile: dir + "/log.jsonl", encoding: .utf8)) ?? "" }
    }

    func deadPid() throws -> Int32 {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/true")
        try p.run()
        p.waitUntilExit()
        return p.processIdentifier
    }

    /// `SSTOP`: stopped by a signal.
    func isStopped(_ pid: Int32) -> Bool {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        return proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size && info.pbi_status == 4
    }

    func eventually(_ s: Double = 5, _ ready: () -> Bool) -> Bool {
        let until = Date().addingTimeInterval(s)
        while Date() < until { if ready() { return true }; usleep(10_000) }
        return ready()
    }

    @Test func whatADeadWatcherPausedIsWokenByWhoeverLooksNext() throws {
        let box = try Box(), pid = try box.start("/bin/sleep", ["30"]), mark = try #require(ProcessMark(living: pid)), owner = try deadPid()
        kill(pid, SIGSTOP)
        #expect(eventually { isStopped(pid) })
        var left = Ticket(id: owner, state: .running, at: 1, ram: 2, name: "build", since: 1, frozen: true, by: "hog", root: mark, held: [mark])
        (left.elsewhere, left.calm) = (2, true)
        box.store.save(left)
        let seen = box.store.all()
        #expect(eventually { !isStopped(pid) }, "nobody else would ever wake it")
        #expect(seen.map(\.id) == [pid] && seen[0].by == TicketStore.heir && !seen[0].isFrozen && seen[0].held == nil)
        #expect(seen[0].elsewhere == nil && seen[0].calm == nil, "whoever watches it from now on finds out about these")
        #expect(box.store.all().map(\.id) == [pid], "the command still counts while it runs")
        kill(pid, SIGKILL)
        #expect(eventually(8) { box.store.all().isEmpty }, "no keeper has written it for a while")
    }

    /// Killed in the moment between stopping a command and writing that down: the ticket says nothing of it. All of the command goes on, the steps under it too.
    @Test func whatWasPausedWithoutAWordIsWokenToo() throws {
        let box = try Box(), pid = try box.start("/bin/sh", ["-c", "/bin/sleep 30 & wait"]), mark = try #require(ProcessMark(living: pid))
        // Not only two of them: one that is still turning into `sleep` may miss the signal.
        #expect(eventually { ProcessTree.below(mark).count == 2 && ProcessTree.below(mark).contains { ProcessReader.read($0.pid).exePath == "/bin/sleep" } })
        let all = ProcessTree.below(mark)
        for m in all { kill(m.pid, SIGSTOP) }
        #expect(eventually { all.allSatisfy { isStopped($0.pid) } })
        box.store.save(Ticket(id: try deadPid(), state: .running, at: 1, ram: 2, name: "build", since: 1, by: "hog", root: mark))
        #expect(box.store.all().first?.id == pid)
        #expect(eventually { !all.contains { isStopped($0.pid) } })
        for m in all { kill(m.pid, SIGKILL) }
    }

    /// Its watcher lives, but hangs: nobody knows for how long.
    @Test func whatAWatcherThatHangsPausedGoesOnInTheEnd() throws {
        // `hog run` by its name, so its ticket is still that of somebody who watches.
        let box = try Box(), hog = box.dir + "/hog"
        #expect(symlink("/bin/sleep", hog) == 0)
        let watcher = try box.start("/bin/sh", ["-c", "exec -a hog /bin/sleep 30"]), pid = try box.start("/bin/sleep", ["30"]), mark = try #require(ProcessMark(living: pid))
        #expect(eventually { TicketStore.stillOwner(watcher) })
        let paused = Ticket(id: watcher, state: .running, at: 1, ram: 2, name: "build", since: 1, frozen: true, by: "hog", root: mark, held: [mark])
        kill(pid, SIGSTOP)
        #expect(eventually { isStopped(pid) })
        try write(paused, ago: 60_000, to: box.store)
        #expect(box.store.all().first?.isFrozen == true && isStopped(pid), "it may only be slow")
        try write(paused, ago: 200_000, to: box.store)
        #expect(box.store.all().first.map { $0.id == watcher && !$0.isFrozen } == true && eventually { !isStopped(pid) })
    }

    /// As it would be on disk when whoever wrote it did so `ago` milliseconds earlier.
    func write(_ ticket: Ticket, ago: Double, to store: TicketStore) throws {
        var t = ticket
        t.beat = TicketStore.nowMs() - ago
        try JSONEncoder().encode(t).write(to: URL(fileURLWithPath: store.file(t.id)), options: .atomic)
    }

    /// Killed, or replaced by an update, with a command it looks after paused.
    @Test func theNextKeeperWakesWhatTheLastOnePaused() throws {
        let box = try Box(), pid = try box.start("/bin/sleep", ["30"])
        box.store.save(Ticket(id: pid, state: .running, at: 1, ram: 2, name: "server", since: 1, soft: true, by: TicketStore.heir, root: ProcessMark(living: pid)))
        var first = box.keeper()
        _ = first.look(at: 1000)
        try box.setMachine(10)
        for ms in [1100.0, 1250, 1400] { _ = first.look(at: ms) }
        #expect(eventually { isStopped(pid) })

        try box.setMachine(80)
        var second = box.keeper()  // the first one is gone without a word
        _ = second.look(at: 2000)
        #expect(eventually { !isStopped(pid) && box.store.all().first?.isFrozen == false }, "or it would stand still for ever, and the whole queue with it")
        try box.setMachine(10)
        for ms in [2100.0, 2250, 2400] { _ = second.look(at: ms) }
        #expect(eventually { isStopped(pid) }, "a new shortage: paused like any other")

        second.letGo()
        #expect(eventually { !isStopped(pid) } && second.watching == 0, "told to go: nothing stays stopped")
        let left = try #require(box.store.all().first)
        #expect(left.id == pid && !left.isFrozen && left.held == nil, "and whoever watches next finds it")
    }

    /// The keeper was removed for good.
    @Test func withoutAnyKeeperAPausedCommandGoesOnInTheEnd() throws {
        let box = try Box(), pid = try box.start("/bin/sleep", ["30"]), mark = try #require(ProcessMark(living: pid))
        let paused = Ticket(id: pid, state: .running, at: 1, ram: 2, name: "server", since: 1, frozen: true, soft: true, by: TicketStore.heir, root: mark, held: [mark])
        kill(pid, SIGSTOP)
        #expect(eventually { isStopped(pid) })
        try write(paused, ago: 60_000, to: box.store)
        #expect(box.store.all().first?.isFrozen == true && isStopped(pid), "it may only be slow")
        #expect(QueueControl(store: box.store).ask(.resume, pid) && eventually { !isStopped(pid) }, "a person says go on: there is nobody else to do it")
        kill(pid, SIGSTOP)
        #expect(eventually { isStopped(pid) })
        try write(paused, ago: 200_000, to: box.store)
        #expect(box.store.all().first?.isFrozen == false && eventually { !isStopped(pid) })
    }

    /// A shell that has ended, with its work going on.
    @Test func aWardWhoseFirstProcessHasEndedStaysPaused() throws {
        let box = try Box(), root = try box.start("/bin/sh", ["-c", "/bin/sleep 30 & exec /bin/sleep 0.6"])
        var child: Int32 = 0
        #expect(eventually { child = ProcessTree.table().first { $0.ppid == root }?.id.pid ?? 0; return child > 0 })
        defer { if child > 1 { kill(child, SIGCONT); kill(child, SIGKILL) } }
        box.store.save(Ticket(id: root, state: .running, at: 1, ram: 2, name: "shell", since: 1, soft: true, by: TicketStore.heir, root: ProcessMark(living: root)))
        var k = box.keeper()
        _ = k.look(at: 1000)
        box.started[0].waitUntilExit()
        _ = k.look(at: 2000)
        #expect(k.watching == 1 && box.store.all().first?.root?.pid == child, "the ticket names one that lives")
        try box.setMachine(10)
        for ms in [2100.0, 2250, 2400] { _ = k.look(at: ms) }
        #expect(eventually { isStopped(child) })
        for _ in 0..<3 { #expect(box.store.all().first?.isFrozen == true) }  // whoever reads the queue
        usleep(100_000)
        #expect(isStopped(child), "nobody took the command for ended and woke the rest")
    }

    @Test func aSessionInstalledOnItsOwnIsASession() {
        #expect(Keeper.isClaude("/Users/me/.local/share/claude/versions/2.1.300") && Keeper.isClaude("/Users/me/.editor/extensions/claude-code/native-binary/claude"))
        #expect(!Keeper.isClaude("/usr/bin/true") && !Keeper.isClaude("/Users/me/claude/notes"))
    }

    @Test func aReusedPidIsNeverSignalled() throws {
        let box = try Box(), pid = try box.start("/bin/sleep", ["30"]), real = try #require(ProcessMark(living: pid)), owner = try deadPid()
        let stale = ProcessMark(pid: pid, sec: real.sec - 100, usec: real.usec)
        #expect(!stale.isAlive && real.isAlive)
        kill(pid, SIGSTOP)
        #expect(eventually { isStopped(pid) })
        box.store.save(Ticket(id: owner, state: .running, at: 1, ram: 2, name: "x", since: 1, frozen: true, by: "hog", root: stale, held: [stale]))
        #expect(box.store.all().isEmpty)
        usleep(100_000)
        #expect(isStopped(pid), "it is another process now")
    }

    @Test func aWaitingOwnerThatDiesLeavesNothing() throws {
        let box = try Box(), pid = try box.start("/bin/sleep", ["30"]), owner = try deadPid()
        box.store.save(Ticket(id: owner, at: 1, ram: 2, name: "x", root: ProcessMark(living: pid)))
        #expect(box.store.all().isEmpty)
    }

    @Test func anOrphanedCommandIsWatchedAgain() throws {
        let box = try Box(), pid = try box.start("/bin/sleep", ["30"])
        box.store.save(Ticket(id: try deadPid(), state: .running, at: 1, ram: 2, name: "build", since: 1, by: "hog", root: ProcessMark(living: pid)))
        var k = box.keeper()
        #expect(k.look(at: 1000) <= 1000 && k.watching == 1)
        try box.setMachine(10)
        for ms in [1100.0, 1250, 1400] { _ = k.look(at: ms) }
        #expect(eventually { isStopped(pid) } && box.store.all().first?.isFrozen == true, "short of memory: paused, like any other")
        #expect(box.store.all().first?.held?.map(\.pid) == [pid])
        #expect(QueueControl(store: box.store).ask(.resume, pid))
        _ = k.look(at: 1500)
        #expect(eventually { !isStopped(pid) }, "a person said go on")
        #expect(QueueControl(store: box.store).ask(.cancel, pid))
        _ = k.look(at: 1600)
        #expect(eventually { _ = k.look(at: 1700); return !box.started[0].isRunning && k.watching == 0 && box.store.all().isEmpty })
        k.log.flush()
        #expect(box.log.contains(#""event":"adopt""#) && box.log.contains(#""event":"pause""#) && box.log.contains(#""why":"cancelled""#))
    }

    /// One of them cleans up after itself for seconds. The others can take all the memory there is in that time.
    @Test func stoppingOneLeavesTheOthersWatched() throws {
        let box = try Box(), slow = try box.start("/bin/sh", ["-c", "trap '/bin/sleep 3' EXIT; /bin/sleep 30; :"]), other = try box.start("/bin/sleep", ["30"])
        #expect(eventually { ProcessTree.table().contains { $0.ppid == slow } })
        for pid in [slow, other] { box.store.save(Ticket(id: pid, state: .running, at: 1, ram: 2, name: "x", since: 1, soft: true, by: TicketStore.heir, root: ProcessMark(living: pid))) }
        var k = box.keeper()
        _ = k.look(at: 1000)
        #expect(k.watching == 2 && QueueControl(store: box.store).ask(.cancel, slow))
        let began = Date()
        _ = k.look(at: 1100)
        try box.setMachine(10)
        for ms in [1200.0, 1350, 1500] { _ = k.look(at: ms) }
        #expect(eventually(1) { isStopped(other) } && Date().timeIntervalSince(began) < 2)
        #expect(k.watching == 2 && box.store.all().contains { $0.id == slow && $0.leaving != nil }, "still on its way out, and nobody takes it a second time")
        try box.setMachine(80)
        #expect(eventually { _ = k.look(at: 2000 + Date().timeIntervalSince(began) * 1000); return k.watching == 1 && !isStopped(other) })
        #expect(!box.started[0].isRunning && box.store.all().map(\.id) == [other])
        // Told to go in the middle of it: that is finished first.
        #expect(QueueControl(store: box.store).ask(.cancel, other))
        _ = k.look(at: 60_000)
        k.letGo()
        #expect(eventually { !box.started[1].isRunning } && box.store.all().isEmpty)
    }

    /// Somebody puts a link in the place of the queue's folder while a command stands still.
    @Test func withoutItsFolderWhatIsWatchedStillIs() throws {
        let box = try Box(), pid = try box.start("/bin/sleep", ["30"])
        box.store.save(Ticket(id: pid, state: .running, at: 1, ram: 2, name: "server", since: 1, soft: true, by: TicketStore.heir, root: ProcessMark(living: pid)))
        var k = box.keeper()
        _ = k.look(at: 1000)
        try box.setMachine(10)
        for ms in [1100.0, 1250, 1400] { _ = k.look(at: ms) }
        #expect(eventually { isStopped(pid) })
        #expect(rename(box.store.directory, box.dir + "/moved") == 0 && symlink(box.dir + "/moved", box.store.directory) == 0 && !box.store.prepare())
        try box.setMachine(80)
        for ms in [1600.0, 1750, 1900] { _ = k.look(at: ms) }
        #expect(eventually { !isStopped(pid) } && k.watching == 1)
        #expect(box.keeper().watching == 0)
    }

    @Test func aBigCommandThatCameRoundTheGateIsPutInTheBooks() throws {
        let box = try Box(), eat = #"my $x = "a" x (120*1024*1024); sleep 30"#
        let big = try box.start("/bin/sh", ["-c", ": /tmp/me/shell-snapshots/snapshot-zsh.sh; /usr/bin/perl -e '\(eat)'; :"])
        let small = try box.start("/bin/sh", ["-c", ": /tmp/me/shell-snapshots/snapshot-zsh.sh; /bin/sleep 30; :"])
        let server = try box.start("/bin/sh", ["-c", "/usr/bin/perl -e '\(eat)'; :"])
        var k = box.keeper(sessions: [getpid()], bigGb: 0.1)
        #expect(eventually(20) { _ = k.look(); return k.watching == 1 })
        let t = try #require(box.store.all().first)
        #expect(t.id == big && t.isStray && t.rank == 2 && t.name.hasPrefix("perl"), "not \(small) (small), not \(server) (part of the session itself)")
        for _ in 0..<3 { _ = k.look() }
        #expect(k.watching == 1 && box.store.all().count == 1, "once")
        // The same in a session that works on its own, while somebody is at the machine.
        let other = try Box()
        var own = other.keeper(sessions: [getpid()], bigGb: 0.1)
        own.policy.busyHours = .init(days: Array(0...6), ranges: [["00:00", "24:00"]])
        (own.policy.unattended, own.folders) = (["/work/box"], { [big: ["/work/box/a"]][$0] ?? [] })
        #expect(eventually(20) { _ = own.look(); return own.watching == 1 } && other.store.all().map(\.rank) == [2 + Courtesy.behind])
        // It counts as memory in use, not as the queue's own.
        let me = Ticket(id: 7, at: 1, ram: 3, alone: true, name: "timed")
        let limits = QueuePolicy().idle
        #expect(Admission.decide(me, among: box.store.all() + [me], machine: MachineState(totalGb: 16, freePct: 80, pressure: 1), policy: QueuePolicy(), mode: .idle, limits: limits) == nil)
    }

    /// It came round the gate and holds more than the machine has. Its session sees it end and hears nothing, so the books say that.
    @Test func whatHoldsMoreThanTheMachineHasIsStoppedHereToo() throws {
        let box = try Box()
        _ = try box.start("/bin/sh", ["-c", #": /tmp/me/shell-snapshots/snapshot-zsh.sh; /usr/bin/perl -e 'my $x = "a" x (120*1024*1024); sleep 30'; :"#])
        var k = box.keeper(sessions: [getpid()], bigGb: 0.1)
        #expect(eventually(20) { _ = k.look(); return k.watching == 1 })
        try box.setMachine(80, totalGb: 0.1)
        #expect(eventually { _ = k.look(); return k.watching == 0 && !box.started[0].isRunning })
        k.letGo()
        let end = try #require(QueueNews.read(Data(box.log.utf8), since: .distantPast).last)
        #expect(end.kind == .stopped && end.cause == .size && end.isStray && QueueNews.message([end], .vi)?.body.contains("Claude chưa biết lý do") == true, "\(box.log)")
    }

    @Test func aCommandUnderHogRunIsNotTakenTwice() throws {
        let box = try Box(), eat = #"my $x = "a" x (120*1024*1024); sleep 30"#
        let shell = try box.start("/bin/sh", ["-c", ": /tmp/me/shell-snapshots/snapshot-zsh.sh; /usr/bin/perl -e '\(eat)'; :"])
        #expect(eventually { ProcessTree.table().contains { $0.ppid == shell } })
        let inside = try #require(ProcessTree.table().first { $0.ppid == shell }?.id.pid)
        box.store.save(Ticket(id: inside, state: .running, at: 1, ram: 1, name: "hog run", since: 1, by: "hog"))
        var k = box.keeper(sessions: [getpid()], bigGb: 0.1)
        usleep(300_000)
        for _ in 0..<5 { _ = k.look(); usleep(20_000) }
        #expect(k.watching == 0)
    }

    @Test func pulseSaysWhetherItLives() throws {
        let box = try Box(), file = box.dir + "/state/keeper.json"
        #expect(KeeperPulse.living(file) == nil)
        let p = KeeperPulse(pid: getpid(), version: "1", since: 1, beat: 100_000, watching: 0)
        p.write(to: file)
        #expect(KeeperPulse.living(file, now: 110_000) == p)
        #expect(KeeperPulse.living(file, now: 130_000) == nil, "too long without a beat")
        KeeperPulse(pid: try deadPid(), version: "1", since: 1, beat: 100_000, watching: 0).write(to: file)
        #expect(KeeperPulse.living(file, now: 100_001) == nil)
    }
}

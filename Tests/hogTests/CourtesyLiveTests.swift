import Darwin
import Foundation
import Testing
@testable import hog
@testable import HogCore

/// Two sessions, somebody at the machine, and commands for real. What makes a process a session is the name of its program, so hog itself plays it, under that name.
@Suite(.serialized) struct CourtesyLiveTests {
    typealias Sandbox = RunTests.Sandbox

    func eventually(_ s: Double = 10, _ ready: () -> Bool) -> Bool {
        let until = Date().addingTimeInterval(s)
        while Date() < until { if ready() { return true }; usleep(10_000) }
        return ready()
    }

    /// A line of shell that the session opened in `folder` runs. Its commands ask in the sandbox's queue; what the session is started with has one of its own.
    func start(_ box: Sandbox, session folder: String, _ line: String) throws -> Process {
        let p = Process(), name = (folder as NSString).lastPathComponent
        p.executableURL = URL(fileURLWithPath: box.dir + "/claude")
        p.arguments = ["run", "--ram", "0.1", "--", "/bin/sh", "-c", "cd / && export HOG_RUN= HOG_QUEUE_DIR='\(box.store.directory)' HOG_QUEUE_TEST='\(box.machine)'\n\(line)"]
        p.currentDirectoryURL = URL(fileURLWithPath: folder)
        p.environment = ["PATH": "/usr/bin:/bin", "HOG_LANG": "en", "HOG_QUEUE_DIR": box.dir + "/queue-of-\(name)", "HOG_QUEUE_LOG": box.log, "HOG_QUEUE_POLICY": box.policy, "HOG_QUEUE_TEST": #"{"freePct":80,"tickMs":40}"#]
        let err = box.dir + "/err-\(name)"
        FileManager.default.createFile(atPath: err, contents: nil)
        (p.standardInput, p.standardOutput, p.standardError) = (FileHandle.nullDevice, FileHandle.nullDevice, try FileHandle(forWritingTo: URL(fileURLWithPath: err)))
        try p.run()
        return p
    }

    /// Somebody is at the machine, all day long, and what is opened in `own` works on its own.
    func sandbox(freePct: Double = 80) throws -> (box: Sandbox, own: String, other: String) {
        let box = try Sandbox(freePct: freePct), own = box.dir + "/own", other = box.dir + "/other"
        for d in [own, other] { try FileManager.default.createDirectory(atPath: d, withIntermediateDirectories: true) }
        try FileManager.default.copyItem(atPath: Sandbox.binary, toPath: box.dir + "/claude")
        box.policy = #"{"busyHours":{"days":[0,1,2,3,4,5,6],"ranges":[["00:00","24:00"]]},"busy":{"budgetPct":60,"keepFreePct":20,"brakePct":15},"unattended":["\#(own)"]}"#
        return (box, own, other)
    }
    private let hog = "'\(RunTests.Sandbox.binary)'"

    /// The one that came first works on its own, and lets the other one go first. Both ways a command can ask for its turn.
    @Test(arguments: [false, true]) func whoeverIsAtTheMachineGoesFirst(enters: Bool) throws {
        let (box, own, other) = try sandbox(), order = box.dir + "/order"
        func line(_ word: String) -> String {
            enters ? "\(hog) enter --for $$ --ram 8 --name \(word) || exit\necho \(word) >> '\(order)'" : "\(hog) run --ram 8 --name \(word) -- /bin/sh -c \"echo \(word) >> '\(order)'\""
        }
        func ticket(_ word: String) -> Ticket? { box.store.all().first { $0.name == word } }

        let first = try box.start(["run", "--ram", "8", "--", "/bin/sleep", "3"])
        #expect(eventually { box.ticket(first)?.state == .running } && box.ticket(first)?.rank == 1, "a person started it")
        let mine = try start(box, session: own, line("own"))
        #expect(eventually { ticket("own")?.why != nil } && ticket("own")?.rank == 1 + Courtesy.behind)
        let theirs = try start(box, session: other, line("other"))
        #expect(eventually { ticket("other")?.why != nil } && ticket("other")?.rank == 1)
        #expect(eventually { ticket("own")?.why == "behind 1 other command (somebody is at the machine: other sessions' commands go first)" }, "\(ticket("own")?.why ?? "")")
        #expect(eventually { !mine.isRunning && !theirs.isRunning })
        for p in [mine, theirs] where p.isRunning { p.terminate() }
        #expect(((try? String(contentsOfFile: order, encoding: .utf8)) ?? "") == "other\nown\n" && first.code() == 0)
    }

    /// The first of them has waited its ten minutes and stands in its own place. Once it runs it is the first to give way all the same, also when nobody decides who goes next.
    @Test(arguments: [false, true]) func itsOwnRankIsForTheWaiting(isOff: Bool) throws {
        let (box, own, _) = try sandbox(freePct: 21), now = TicketStore.nowMs()
        #expect(box.store.prepare())
        box.store.save(Courtesy.Head(since: now - Courtesy.turnMs - 60_000, beat: now))
        func ticket() -> Ticket? { box.store.all().first { $0.name == "own" } }
        let mine = try start(box, session: own, "\(hog) run --ram 8 --name own -- /bin/sleep 2")
        #expect(eventually { ticket()?.why != nil && ticket()?.rank == 1 && ticket()?.lineOnly == true && (ticket()?.dueAt ?? 0) >= now }, "\(String(describing: ticket()))")
        if isOff { #expect(try box.start(["queue", "off"]).code() == 0) } else { try box.setMachine(freePct: 80) }
        #expect(eventually { ticket()?.state == .running && ticket()?.rank == 1 + Courtesy.behind && ticket()?.lineOnly == nil }, "\(String(describing: ticket()))")
        #expect(eventually { !mine.isRunning })
        if mine.isRunning { mine.terminate() }
    }

    /// Two of them have waited long enough, and there is room for one. What the first was let in with is set aside for it, though it has not taken any of it yet.
    @Test func twoWhoseTurnHasComeDoNotGetTheSameRoom() throws {
        let (box, own, _) = try sandbox(freePct: 21), now = TicketStore.nowMs()
        #expect(box.store.prepare())
        func ticket(_ word: String) -> Ticket? { box.store.all().first { $0.name == word } }
        var sessions: [Process] = []
        for word in ["one", "two"] {
            box.store.save(Courtesy.Head(since: now - Courtesy.turnMs - 60_000, beat: TicketStore.nowMs()))
            sessions.append(try start(box, session: own, "\(hog) run --ram 4 --name \(word) -- /bin/sleep 3"))
            #expect(eventually { ticket(word)?.lineOnly == true && ticket(word)?.rank == 1 }, "\(String(describing: ticket(word)))")
        }
        // 20 % are kept back: 4.8 GB, and each wants 4.
        try box.setMachine(freePct: 50)
        #expect(eventually { ticket("one")?.state == .running || ticket("two")?.state == .running })
        usleep(600_000)
        #expect(["one", "two"].filter { ticket($0)?.state == .running }.count == 1, "\(box.store.all())")
        #expect(eventually(20) { sessions.allSatisfy { !$0.isRunning } })
        for p in sessions where p.isRunning { p.terminate() }
    }

    /// Nobody stood in its way, so it got in without a turn: those that come after it wait from there on.
    @Test func whoGetsInByItselfStartsTheClockAgain() throws {
        let (box, own, _) = try sandbox(), now = TicketStore.nowMs()
        #expect(box.store.prepare())
        box.store.save(Courtesy.Head(since: now - 5 * 60_000, beat: now))
        let mine = try start(box, session: own, "\(hog) run --ram 1 --name own -- /usr/bin/true")
        #expect(eventually { !mine.isRunning })
        #expect((box.store.courtesy()?.since ?? 0) >= now, "\(String(describing: box.store.courtesy()))")
    }

    /// One that is not theirs goes before theirs anyway. What a session says about it takes nothing from it.
    @Test func aSessionDoesNotMoveWhatIsNotTheirs() throws {
        let (box, own, _) = try sandbox()
        let first = try box.start(["run", "--ram", "8", "--", "/bin/sleep", "5"])
        #expect(eventually { box.ticket(first)?.state == .running })
        let theirs = try box.start(["run", "--ram", "4", "--", "/usr/bin/true"])
        #expect(eventually { box.ticket(theirs)?.why?.contains("short") == true })
        let session = try start(box, session: own, "\(hog) queue first \(theirs.process.processIdentifier)")
        #expect(eventually { !session.isRunning })
        #expect(box.store.setFlag(QueueControl.Ask.ahead.rawValue, theirs.process.processIdentifier))  // nor when an older hog asks for it
        #expect(eventually { access(box.store.flagFile("ahead", theirs.process.processIdentifier), F_OK) != 0 })
        #expect(box.ticket(theirs)?.rank == 1 && box.ticket(theirs)?.lineOnly == nil, "\(String(describing: box.ticket(theirs)))")
        for p in [session, theirs.process, first.process] where p.isRunning { p.terminate() }
    }

    /// `hog queue first`: a session that works on its own changes the order and no more; whoever sits at the machine lets it in on the memory that is there. 9.6 GB are above what is kept back, and what runs has asked for 8.
    @Test func aSessionPutsItFirstAndAPersonLetsItIn() throws {
        let (box, own, _) = try sandbox()
        let first = try box.start(["run", "--ram", "8", "--", "/bin/sleep", "6"])
        #expect(eventually { box.ticket(first)?.state == .running })
        func wanted() -> Ticket? { box.store.all().first { $0.name == "wanted" } }
        let own1 = try start(box, session: own, "\(hog) run --ram 4 --name wanted -- /usr/bin/true")
        #expect(eventually { wanted()?.why?.hasPrefix("running commands hold 8.0 GB") == true }, "\(wanted()?.why ?? "")")
        let id = wanted()?.id ?? 0, session = try start(box, session: own, "\(hog) queue first \(id)")
        #expect(eventually { (wanted()?.rank ?? 0) < 0 && wanted()?.lineOnly == true }, "\(String(describing: wanted()))")
        usleep(300_000)
        #expect(wanted()?.state == .waiting)
        #expect(try box.start(["queue", "first", "\(id)"]).code() == 0)
        #expect(eventually(4) { !own1.isRunning }, "it did not wait for what runs")
        for p in [own1, session, first.process] where p.isRunning { p.terminate() }
    }
}

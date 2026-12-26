import Darwin
import Foundation
import Testing
@testable import hog
@testable import HogCore

/// Somebody is at the machine, and a session that works on its own wants to build an app. For real: `xcodebuild` is a script here, first in the path.
@Suite(.serialized) struct AwayLiveTests {
    private let live = CourtesyLiveTests()
    private let hog = "'\(RunTests.Sandbox.binary)'"

    /// `untouched`: for how many seconds nobody has touched the machine, by a clock that says that nobody has to be there.
    private func sandbox(untouched: Double) throws -> (box: RunTests.Sandbox, own: String, other: String) {
        let (box, own, other) = try live.sandbox()
        box.policy = #"{"busy":{"budgetPct":60,"keepFreePct":20,"brakePct":15},"awayHours":{"days":[0,1,2,3,4,5,6],"ranges":[["00:00","24:00"]],"idleMinutes":5},"unattended":["\#(own)"]}"#
        try Data("#!/bin/sh\necho built >> '\(box.dir)/built'\n".utf8).write(to: URL(fileURLWithPath: box.dir + "/xcodebuild"))
        chmod(box.dir + "/xcodebuild", 0o755)
        try touch(box, untouched)
        return (box, own, other)
    }
    private func touch(_ box: RunTests.Sandbox, _ s: Double) throws { try box.setMachine(freePct: 80, #","untouchedS":\#(s)"#) }
    private func ticket(_ box: RunTests.Sandbox) -> Ticket? { box.store.all().first { $0.name == "app" } }
    private func builds(_ box: RunTests.Sandbox) -> Int { ((try? String(contentsOfFile: box.dir + "/built", encoding: .utf8)) ?? "").split(separator: "\n").count }

    @Test func itWaitsForNobodyToBeThereAndDoesNotGrowOldOverIt() throws {
        let (box, own, _) = try sandbox(untouched: 1)
        // A second is all that its caller would wait for its turn.
        let build = try live.start(box, session: own, "PATH='\(box.dir)':$PATH \(hog) run --ram 1 --name app --wait 0.02 -- xcodebuild build")
        #expect(live.eventually { ticket(box)?.untilAway == true && ticket(box)?.why?.contains("once keyboard and mouse have been still for 5 min") == true }, "\(String(describing: ticket(box)))")
        usleep(2_500_000)
        #expect(ticket(box)?.state == .waiting && builds(box) == 0)
        let listed = try box.start(["queue"])
        #expect(listed.code() == 0 && listed.out.contains("Waiting: 0\nFor when nobody is at the machine: 1\n"), "\(listed.out)")
        let small = try box.start(["run", "--ram", "8", "--", "/usr/bin/true"])
        #expect(small.code(within: 4) == 0, "it is in nobody's way")
        try touch(box, 400)
        #expect(live.eventually { !build.isRunning })
        if build.isRunning { build.terminate() }
        #expect(builds(box) == 1 && ticket(box) == nil)
    }

    /// The person wants it now: they said so to the session, or press the button.
    @Test(arguments: ["asked", "first"]) func untilThePersonWantsIt(how: String) throws {
        let (box, own, _) = try sandbox(untouched: 1)
        let build = try live.start(box, session: own, "PATH='\(box.dir)':$PATH \(how == "asked" ? "HOG_ASKED='build it now' " : "")\(hog) run --ram 1 --name app -- xcodebuild build")
        if how == "first" {
            #expect(live.eventually { ticket(box)?.untilAway == true })
            #expect(try box.start(["queue", "first", "\(ticket(box)?.id ?? 0)"]).code() == 0)
        }
        #expect(live.eventually { !build.isRunning })
        if build.isRunning { build.terminate() }
        #expect(builds(box) == 1)
        if how == "asked" { #expect((try? String(contentsOfFile: box.log, encoding: .utf8))?.contains("asked: build it now") == true) }
    }

    /// That nothing is built this time does not make it run before the hour its caller chose, and is written down either way.
    @Test func thatNothingIsBuiltIsWrittenDown() throws {
        let (box, own, _) = try sandbox(untouched: 1), script = box.dir + "/app.sh"
        try Data("if [ \"$1\" = build ]; then xcodebuild build; fi\n".utf8).write(to: URL(fileURLWithPath: script))
        func log() -> [String] { ((try? String(contentsOfFile: box.log, encoding: .utf8)) ?? "").split(separator: "\n").map(String.init).filter { $0.contains("no build: only lists the films") } }
        let later = try live.start(box, session: own, "HOG_NO_BUILD='only lists the films' \(hog) run --ram 1 --name app --when-away -- /usr/bin/true")
        #expect(live.eventually { ticket(box)?.untilAway == true })
        #expect(try box.start(["queue", "cancel", "\(ticket(box)?.id ?? 0)"]).code() == 0)
        #expect(live.eventually { !later.isRunning })
        if later.isRunning { later.terminate() }
        // As the gate writes it.
        let shell = try live.start(box, session: own, "\(hog) enter --for $$ --ram 1 --no-build 'only lists the films' --name app || exit; /bin/sh '\(script)' films")
        #expect(live.eventually { !shell.isRunning })
        if shell.isRunning { shell.terminate() }
        #expect(live.eventually { log().contains { $0.contains(#""event":"start""#) && $0.contains(#""why":"leave""#) } }, "\(log())")
    }

    /// Two things are said about one command: what the person asked for counts, and they hear of it.
    @Test(arguments: ["HOG_NO_BUILD='only lists the films' HOG => run --asked 'build it now' -- xcodebuild build", "HOG_ASKED='build it now' HOG => run --no-build 'only lists the films' -- xcodebuild build",
                      "HOG => run --no-build 'only lists the films' -- \"HOG_ASKED='build it now' xcodebuild build\"", "HOG => run --no-build 'only lists the films' -- \"/bin/sh APP build; HOG_ASKED='build it now' true\"",
                      "HOG_NO_BUILD='only lists the films' HOG => run -- \"/bin/sh APP build; HOG_ASKED='build it now' true\"",
                      "HOG_NO_BUILD='only lists the films' HUB_ASKED='build it now' HOG => run -- xcodebuild build"]) func whatTheyAskedForGoesFirst(_ line: String) throws {
        let (box, own, _) = try sandbox(untouched: 1), script = box.dir + "/app.sh"
        try Data("if [ \"$1\" = build ]; then xcodebuild build; fi\n".utf8).write(to: URL(fileURLWithPath: script))
        let build = try live.start(box, session: own, "export PATH='\(box.dir)':$PATH; " + line.replacingOccurrences(of: "HOG => run", with: "\(hog) run --ram 1 --name app").replacingOccurrences(of: "APP", with: "'\(script)'"))
        #expect(live.eventually { !build.isRunning } && builds(box) == 1)
        if build.isRunning { build.terminate() }
        let log = ((try? String(contentsOfFile: box.log, encoding: .utf8)) ?? "").split(separator: "\n")
        #expect(log.contains { $0.contains(#""event":"start""#) && $0.contains(#""why":"leave""#) && $0.contains("asked: build it now") }, "\(log)")
    }

    /// That nothing is built is no word for a build that the line itself names, and what they asked for elsewhere in it is none either.
    @Test func whatNobodyAskedForWaits() throws {
        let (box, own, _) = try sandbox(untouched: 1)
        let build = try live.start(box, session: own, "export PATH='\(box.dir)':$PATH; \(hog) run --ram 1 --name app --no-build 'only lists the films' -- \"xcodebuild build; HOG_ASKED='show it now' true\"")
        #expect(live.eventually { ticket(box)?.untilAway == true } && builds(box) == 0)
        #expect(try box.start(["queue", "cancel", "\(ticket(box)?.id ?? 0)"]).code() == 0)
        #expect(live.eventually { !build.isRunning })
        if build.isRunning { build.terminate() }
    }

    /// A program that hog does not read builds an app in the middle of a command that has its turn. Nobody has asked whether somebody is there, and it cannot wait in the middle of that: nothing is built, and it hears why.
    @Test func whatNobodySawComingIsNotBuiltInTheMiddle() throws {
        let (box, own, _) = try sandbox(untouched: 1), said = box.dir + "/said", program = box.dir + "/all.pl"
        try Data("system('\(RunTests.Sandbox.binary)', 'run', '--ram', '1', '--', 'xcodebuild', 'build'); exit($? >> 8);\n".utf8).write(to: URL(fileURLWithPath: program))
        func all(_ before: String = "") throws -> Int32? {
            let p = try live.start(box, session: own, "PATH='\(box.dir)':$PATH \(before)\(hog) run --ram 1 --name all -- /usr/bin/perl '\(program)' 2> '\(said)'; exit $?")
            let ended = live.eventually { !p.isRunning }
            if p.isRunning { p.terminate() }
            return ended ? p.terminationStatus : nil
        }
        #expect(try all() == QueueCode.notYet && builds(box) == 0)
        let words = (try? String(contentsOfFile: said, encoding: .utf8)) ?? ""
        #expect(words.contains("NOTHING was run") && words.contains("wrapped in: hog run --when-away -- <command>") && words.contains("export HOG_ASKED="), "\(words)")
        #expect(try all("HOG_ASKED='build it now' ") == 0 && builds(box) == 1, "they said so")
        try touch(box, 400)
        #expect(try all() == 0 && builds(box) == 2, "nobody is there")
    }

    /// The gate says nothing about a flag that a script adds only when it is told to (`aFlagBehindAConditionKeepsNobodyWaiting`). When it is told to, the command waits by itself; in the middle of a turn that did not
    /// know of it nothing is run, and it hears why.
    @Test func aScriptThatIsToldToLeavesItForLater() throws {
        let (box, own, _) = try sandbox(untouched: 1), said = box.dir + "/said", script = box.dir + "/turn.sh", mark = box.dir + "/ran"
        try Data("co=(--ram 1 --name app)\n[ -n \"${LATER:-}\" ] && co+=(--when-away)\nexec \(hog) run \"${co[@]}\" -- \"$@\"\n".utf8).write(to: URL(fileURLWithPath: script))
        func call(_ before: String, _ after: String = "") throws -> Process { try live.start(box, session: own, "\(before)/bin/bash '\(script)' /usr/bin/touch '\(mark)'\(after) 2> '\(said)'; exit $?") }
        func ended(_ p: Process) -> Int32? {
            let ended = live.eventually { !p.isRunning }
            if p.isRunning { p.terminate() }
            return ended ? p.terminationStatus : nil
        }
        #expect(try ended(call("")) == 0 && FileManager.default.fileExists(atPath: mark), "nobody told it to")
        try FileManager.default.removeItem(atPath: mark)
        #expect(try ended(call("LATER=1 \(hog) run --ram 1 --name all -- ")) == QueueCode.notYet && !FileManager.default.fileExists(atPath: mark))
        #expect((try? String(contentsOfFile: said, encoding: .utf8))?.contains("wrapped in: hog run --when-away -- <command>") == true)
        let waits = try call("LATER=1 ")
        #expect(live.eventually { ticket(box)?.untilAway == true } && !FileManager.default.fileExists(atPath: mark))
        try touch(box, 400)
        #expect(ended(waits) == 0 && FileManager.default.fileExists(atPath: mark), "nobody is there")
    }

    /// Whoever sits there builds when they like. Anything can be left for later, by anybody.
    @Test func theirOwnDoNotWait() throws {
        let (box, _, other) = try sandbox(untouched: 1)
        let build = try live.start(box, session: other, "PATH='\(box.dir)':$PATH \(hog) run --ram 1 --name app -- xcodebuild build")
        #expect(live.eventually { !build.isRunning } && builds(box) == 1)
        if build.isRunning { build.terminate() }
        let later = try live.start(box, session: other, "\(hog) run --ram 1 --name app --when-away -- /usr/bin/true")
        #expect(live.eventually { ticket(box)?.untilAway == true })
        #expect(try box.start(["queue", "cancel", "\(ticket(box)?.id ?? 0)"]).code() == 0)
        #expect(live.eventually { !later.isRunning })
        if later.isRunning { later.terminate() }
    }
}

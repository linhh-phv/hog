import Foundation
import Testing
@testable import HogCore

/// What the gate answers to a session's command. Fake machine numbers, own queue folder.
@Suite struct GateTests {
    final class Box {
        let dir = NSTemporaryDirectory() + "hog-gate-test-\(UUID().uuidString)"
        let store: TicketStore, log: QueueLog
        init() throws {
            store = TicketStore(directory: dir + "/queue"); log = QueueLog(file: dir + "/log.jsonl")
            try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
            #expect(store.prepare())
        }
        deinit { try? FileManager.default.removeItem(atPath: dir) }

        func gate(freePct: Double = 80, cpuIdle: Double = 100, lang: Lang = .en, files: [String: String] = [:]) -> Gate {
            var gate = Gate(scan: HeavyScan(tools: HeavyScanTests.tools, home: "/Users/me") { files[$0] }, store: store, policy: QueuePolicy(),
                            probe: MachineProbe(["HOG_QUEUE_TEST": #"{"freePct":\#(freePct),"cpuIdle":\#(cpuIdle)}"#]), log: log, lang: lang, hogPath: "/opt/hog tools/hog")
            gate.simulatorIsOn = { false }  // whatever runs on the machine that runs the tests
            return gate
        }

        func entry(_ command: String, freePct: Double = 80, agent: String? = nil, input: [String: Any]? = nil, tool: String = "Bash", files: [String: String] = [:]) throws -> GateAnswer.Entry {
            let a = gate(freePct: freePct, files: files).answer(GateCall(tool: tool, command: command, cwd: "/Users/me/code/web-app", agent: agent, input: input))
            guard case .enter(let e) = a else { throw Unexpected(answer: a) }
            return e
        }
    }
    struct Unexpected: Error { var answer: GateAnswer }

    @Test func lightCommandsPassUntouched() throws {
        let box = try Box()
        for c in ["ls -la", "git status", "yarn eslint src/a.ts", "hog run --ram 2 -- yarn test", "./box heavy yarn test", "hog queue", "kill 999999",
                  "cd app && hog enter --for $$ --ram 2 && x=$(yarn test) && yarn jest"] {
            #expect(box.gate().answer(GateCall(command: c, cwd: "/")) == .silent, "\(c)")
        }
        #expect(!FileManager.default.fileExists(atPath: box.log.file), "nothing is written down about them")
    }

    @Test func aHeavyCommandAsksForATurnAndStaysAsTyped() throws {
        let box = try Box(), typed = "cd src/web-app && yarn jest 'a b' <<'E'\n$x\nE\necho \"$?\""
        let e = try box.entry(typed, input: ["command": typed, "description": "Run the cart's tests", "timeout": 300_000])
        let parts = e.command.split(separator: "\n", maxSplits: 1).map(String.init)
        #expect(parts.count == 2 && parts[1] == typed, "word for word: \(e.command)")
        #expect(parts[0] == #"'/opt/hog tools/hog' enter --for $$ --soft --ram 3 --wait 2.5 --kind jest:part --where web-app --quick --name 'Run the cart'\''s tests'; case $? in 75|130|137|143) exit;; esac; trap 'exit 137' XCPU"#, "\(parts[0])")
        #expect(!e.background && e.context == nil && e.timeoutMs == nil)
        #expect(box.gate().answer(GateCall(command: e.command, cwd: "/")) == .silent, "asked once is enough")
        #expect(!HeavyScanTests().hits("yarn jest && hog enter --for $$ --ram 2").isEmpty, "what comes before it has no turn")
    }

    /// What a session says a command is for is read by others: it stands in the menu, in the log, and in what another session is told that waits for it.
    @Test func whatItIsCalledKeepsItsSecrets() throws {
        let box = try Box(), e = try box.entry("yarn jest", input: ["command": "yarn jest", "description": "Test with --token abc123 against https://me:hunter2@example.com"])
        #expect(e.command.contains("--name 'Test with --token *** against https://me:***@example.com'"), "\(e.command)")
    }

    @Test func theAnswerGivesEveryFieldBack() throws {
        let box = try Box(), input: [String: Any] = ["command": "yarn test", "description": "d", "timeout": 1234, "dangerouslyDisableSandbox": true]
        let json: [String: Any] = ["tool_name": "Bash", "cwd": "/w", "tool_input": input, "session_id": "s"]
        let sent = try JSONSerialization.data(withJSONObject: json)
        let call = try #require(GateCall(json: sent))
        let bytes = try #require(box.gate(freePct: 10).answer(call).json(for: call))
        let out = try JSONSerialization.jsonObject(with: bytes) as? [String: Any]
        let h = try #require(out?["hookSpecificOutput"] as? [String: Any]), updated = try #require(h["updatedInput"] as? [String: Any])
        #expect(h["hookEventName"] as? String == "PreToolUse" && h["permissionDecision"] == nil, "whether it may run at all is not hog's to say")
        #expect(updated["description"] as? String == "d" && updated["timeout"] as? Int == 1234 && updated["dangerouslyDisableSandbox"] as? Bool == true)
        #expect(updated["run_in_background"] as? Bool == true && (updated["command"] as? String)?.hasSuffix("\nyarn test") == true)
        #expect((h["additionalContext"] as? String)?.contains("number 1 in line") == true)
        for junk in ["", "{", "[]", "{}", #"{"tool_input":{}}"#, #"{"tool_input":{"command":5}}"#] { #expect(GateCall(json: Data(junk.utf8)) == nil, "\(junk)") }
    }

    @Test func noRoomSendsItToTheBackgroundAndSaysWhy() throws {
        let box = try Box()
        box.store.save(Ticket(id: getppid(), state: .running, at: 1, ram: 8, name: "tests", since: 1, used: 8))
        let e = try box.entry("yarn test")
        #expect(e.background && e.timeoutMs == nil && !e.command.contains("--quick"), "it goes on with something else, so nobody stands there any more")
        #expect(e.context?.contains("running commands hold 8.0 GB") == true && e.context?.contains("do not call it again") == true, "\(e.context ?? "")")
        // Another one runs that somebody stands and waits for: only one at a time goes in without waiting for the CPU.
        var other = Ticket(id: getppid(), state: .running, at: 1, ram: 2, name: "tests", since: 1, used: 2)
        other.quick = true
        box.store.save(other)
        guard case .enter(let busy) = box.gate(cpuIdle: 5).answer(GateCall(command: "yarn test", cwd: "/")) else { Issue.record("not queued"); return }
        #expect(busy.background && busy.context?.contains("only 5 % of the CPU is idle") == true, "\(busy)")
        box.store.save(Ticket(id: getppid(), state: .running, at: 1, ram: 8, name: "tests", since: 1, used: 8))
        let already = try box.entry("yarn test", input: ["command": "yarn test", "run_in_background": true])
        #expect(already.background && already.context != nil)
    }

    /// There was room when it asked, and somebody else was quicker. The tool gives it two minutes, or as many as the call says: the session has to hear from hog that it got no turn before those are over.
    @Test func whoWasToldThatThereIsRoomDoesNotWaitForLong() throws {
        let box = try Box()
        for (input, minutes) in [([:], "1"), (["timeout": 600_000], "5"), (["timeout": 10_000], "0.5"), (["run_in_background": true], "240")] as [([String: Any], String)] {
            let e = try box.entry("yarn test", input: input.merging(["command": "yarn test"]) { a, _ in a })
            #expect(e.command.contains(" --wait \(minutes) ") && e.context == nil && !e.background, "\(input): \(e.command)")
        }
    }

    /// While somebody is at the machine a session that works on its own stands behind everybody, also behind one that lets others go first, and hears so.
    @Test func whoStandsBehindTheOthersHearsWhere() throws {
        let box = try Box()
        box.store.save(Ticket(id: getppid(), rank: 2, at: 1, ram: 1, name: "theirs"))
        for (folder, place) in [("/work/box/a", "number 2 in line"), ("/work/app", "number 1 in line")] {
            var gate = box.gate(freePct: 20)
            gate.policy.busyHours = .init(days: Array(0...6), ranges: [["00:00", "24:00"]])
            (gate.policy.unattended, gate.folders) = (["/work/box"], { [folder] })
            guard case .enter(let e) = gate.answer(GateCall(command: "yarn test", cwd: "/")) else { Issue.record("not queued"); return }
            #expect(e.context?.contains(place) == true, "\(folder): \(e.context ?? "")")
        }
    }

    /// What a sub-agent leaves in the background may be gone when it ends.
    @Test func aSubAgentWaitsWhereItIs() throws {
        let box = try Box(), e = try box.entry("yarn test", freePct: 20, agent: "a1", input: ["command": "yarn test", "timeout": 60_000])
        #expect(!e.background && e.timeoutMs == 600_000 && e.command.contains("--wait 9.5 "))
        #expect(e.context?.contains("waited right here") == true)
        let room = try box.entry("yarn test", agent: "a1")
        #expect(room.timeoutMs == nil && room.context == nil)
        let own = try box.entry("yarn test", freePct: 20, agent: "a1", input: ["command": "yarn test", "run_in_background": true])
        #expect(own.background && own.timeoutMs == nil, "it chose the background itself")
    }

    /// `claude -p` is gone after its answer, and what it left in the background with it.
    @Test func aSessionOfOneAnswerWaitsWhereItIsToo() throws {
        let box = try Box()
        var gate = box.gate(freePct: 20)
        gate.sessionGoesOn = false
        guard case .enter(let e) = gate.answer(GateCall(command: "yarn test", cwd: "/")) else { Issue.record("not queued"); return }
        #expect(!e.background && e.timeoutMs == 600_000)
        #expect(!Gate.sessionGoesOn(["CLAUDE_CODE_ENTRYPOINT": "sdk-cli"]) && !Gate.sessionGoesOn(["CLAUDE_CODE_DISABLE_BACKGROUND_TASKS": "1"]))
        #expect(Gate.sessionGoesOn([:]) && Gate.sessionGoesOn(["CLAUDE_CODE_ENTRYPOINT": "claude-vscode", "CLAUDE_CODE_DISABLE_BACKGROUND_TASKS": "0"]))
    }

    @Test func aMonitorCommandCannotBeChangedSoItIsRefusedWithTheWay() throws {
        let box = try Box()
        guard case .deny(let why) = box.gate(lang: .vi).answer(GateCall(tool: "Monitor", command: "yarn test --watch", cwd: "/w")) else { Issue.record("not refused"); return }
        #expect(why.contains("run --ram 3 --"), "\(why)")
        #expect(box.gate().answer(GateCall(tool: "Monitor", command: "tail -f log", cwd: "/w")) == .silent)
    }

    @Test func whatStopsEverybodyIsRefused() throws {
        let box = try Box()
        for c in ["pkill -f node", "killall Code", "kill -9 -1", "hog queue off", "yarn test; pkill -f node", "hog run -- pkill -f node"] {
            guard case .deny(let why) = box.gate().answer(GateCall(command: c, cwd: "/")) else { Issue.record("\(c) passed"); continue }
            #expect(why.contains("kill \"$pid\""), "says what to do instead")
        }
        #expect(!Gate.keepsWatch(getpid()) && !Gate.keepsWatch(1) && !Gate.keepsWatch(999_999))
    }

    /// The menu reads these to tell the person at the machine.
    @Test func whatWasRefusedIsWrittenDown() throws {
        let box = try Box(), decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        _ = box.gate().answer(GateCall(command: "echo hi\npkill -f node --token 's3cret value' <<'E'\nbody\nE", cwd: "/no/such/web-app"))
        _ = box.gate(freePct: 30).answer(GateCall(command: "xcrun simctl boot ABC", cwd: "/"))
        _ = box.gate().answer(GateCall(tool: "Monitor", command: "yarn test", cwd: "/"))
        let lines = try String(contentsOfFile: box.log.file, encoding: .utf8).split(separator: "\n")
        #expect(lines.count == 1, "no room and Monitor are not news: \(lines)")
        let e = try decoder.decode(QueueLog.Entry.self, from: Data(try #require(lines.first).utf8))
        #expect(e.event == "blocked" && e.place == "web-app" && e.name.contains("pkill -f node") && e.note?.contains("matches processes of other sessions") == true, "\(e)")
        #expect(!lines[0].contains("s3cret") && !lines[0].contains("body"))
    }

    @Test func aReasonIsBelievedWhileThereIsPlenty() throws {
        let box = try Box(), c = #"HOG_LIGHT="runs in the cloud" make test"#
        #expect(box.gate().answer(GateCall(command: c, cwd: "/w")) == .silent)
        #expect(try String(contentsOfFile: box.log.file, encoding: .utf8).contains(#""event":"light""#), "and written down")
        _ = try box.entry(c, freePct: 15)
    }

    @Test func aVirtualDeviceNeedsRoomThatStaysFree() throws {
        let box = try Box()
        #expect(box.gate().answer(GateCall(command: "xcrun simctl boot ABC", cwd: "/")) == .silent)
        guard case .deny(let why) = box.gate(freePct: 30, lang: .vi).answer(GateCall(command: "xcrun simctl boot ABC", cwd: "/")) else { Issue.record("passed"); return }
        #expect(why.contains("bật máy ảo iOS"), "\(why)")
        var on = box.gate(freePct: 30)
        on.simulatorIsOn = { true }
        #expect(on.answer(GateCall(command: "xcrun simctl boot ABC", cwd: "/")) == .silent, "it is on already, and takes nothing more")
    }

    @Test func switchedOffItSaysNothing() throws {
        let box = try Box()
        #expect(QueueControl(store: box.store).turnOff())
        for c in ["yarn test", "xcrun simctl boot x"] { #expect(box.gate(freePct: 5).answer(GateCall(command: c, cwd: "/")) == .silent) }
        guard case .deny = box.gate().answer(GateCall(command: "pkill -f node", cwd: "/")) else { Issue.record("whoever switches the queue off does not want everybody's programs stopped"); return }
    }

    /// A session that waits for the result does nothing else meanwhile, and such commands are short: they go before others (`Ticket.quick`).
    @Test func whoeverIsStoodForGoesFirst() throws {
        let box = try Box()
        func isQuick(_ input: [String: Any] = [:], agent: String? = nil) throws -> Bool { try box.entry("yarn jest", agent: agent, input: input.merging(["command": "yarn jest"]) { a, _ in a }).command.contains(" --quick ") }
        #expect(try isQuick() && isQuick(agent: "a1"))
        #expect(try !isQuick(["run_in_background": true]), "nobody stands there for it")
        func ran(_ seconds: Double, times: Int) { for _ in 0..<times { box.log.append(.init(event: "end", ticket: Ticket(id: 1, at: 0, ram: 3, name: "x", place: "web-app"), peak: 1, seconds: seconds, kind: "jest:all")) } }
        ran(300, times: 2); ran(4, times: 3)
        #expect(try isQuick(), "most of the last five were")
        ran(300, times: 3)
        #expect(try !isQuick(), "all of the tests, minutes each time: like any other that somebody waits for")
        for _ in 0..<5 { box.log.append(.init(event: "end", ticket: Ticket(id: 1, at: 0, ram: 3, name: "x", place: "web-app"), peak: 1, seconds: 2, code: 1, kind: "jest:all")) }
        #expect(try !isQuick(), "those failed at once, that says nothing about how long they take")
        func isQuick(at place: String) throws -> Bool { if case .enter(let e) = box.gate().answer(GateCall(command: "yarn jest", cwd: "/x/worktrees/web-app/\(place)")) { e.command.contains(" --quick ") } else { throw Unexpected(answer: .silent) } }
        for _ in 0..<3 { box.log.append(.init(event: "end", ticket: Ticket(id: 1, at: 0, ram: 3, name: "x", place: "web-app/old"), peak: 1, seconds: 300, kind: "jest:all")) }
        #expect(try !isQuick(at: "old") && !isQuick(at: "new"), "another checkout of the same project takes as long")
        for _ in 0..<3 { box.log.append(.init(event: "end", ticket: Ticket(id: 1, at: 0, ram: 3, name: "x", place: "shop/red"), peak: 1, seconds: 489, code: 1, kind: "eslint:all")) }
        #expect(box.log.usual(kind: "eslint:all", place: "shop/red").seconds == 489, "those never pass, and are waited for just as long every time")
        #expect(try !box.entry("xcodebuild -scheme App build").command.contains("--quick"), "an app is never built in a moment")
        // With the CPU gone and a build running it does not have to wait, so the session need not hear that it does. One that nobody stands for waits.
        box.store.save(Ticket(id: getppid(), state: .running, at: 1, ram: 2, name: "build", since: Date().timeIntervalSince1970 * 1000 - 90_000, used: 2))
        func isSentAway(_ c: String) -> Bool? { if case .enter(let e) = box.gate(cpuIdle: 0).answer(GateCall(command: c, cwd: "/Users/me/code/web-app")) { e.background } else { nil } }
        #expect(isSentAway("yarn eslint .") == false && isSentAway("yarn jest") == true)
    }

    /// Scripts that take a tenth of a gigabyte and are gone within two seconds: a guess of five would keep each of them waiting for days.
    @Test func whatIsAlwaysOverAtOnceTeachesHogToo() throws {
        let box = try Box()
        func ran(_ kind: String, _ peak: Double, at place: String = "web-app", code: Int32? = nil, times: Int) { for _ in 0..<times { box.log.append(.init(event: "end", ticket: Ticket(id: 1, at: 0, ram: 3, name: "x", place: place), peak: peak, seconds: 2, code: code, kind: kind)) } }
        func ram(_ c: String) throws -> String { try #require(try box.entry(c).command.split(separator: " ").drop { $0 != "--ram" }.dropFirst().first.map(String.init)) }
        ran("deno:all", 0.1, times: 2)
        #expect(try ram("deno test -A") == "5", "it may have failed")
        ran("deno:all", 0.1, code: 1, times: 5)
        #expect(try ram("deno test -A") == "5", "and these did")
        ran("deno:all", 0.1, at: "bank", times: 5)
        #expect(try ram("deno test -A") == "5", "another project")
        ran("deno:all", 0.1, at: "web-app/search", times: 1)
        #expect(try ram("deno test -A") == "1", "another checkout of this one says as much")
        ran("deno:all", 2, times: 1)
        #expect(try ram("deno test -A") == "2.4", "one that says more goes before all of them")
    }

    @Test func theShareComesFromWhatSuchCommandsReallyTook() throws {
        let box = try Box()
        func ran(_ kind: String, _ place: String, _ peak: Double, code: Int32? = nil, seconds: Double = 60) {
            box.log.append(.init(event: "end", ticket: Ticket(id: 1, at: 0, ram: 3, name: "x", place: place), peak: peak, seconds: seconds, code: code, kind: kind))
        }
        for p in [6.0, 1.0, 1.5, 1.2, 1.1, 1.4] { ran("jest:all", "web-app", p) }  // the first is too long ago to count
        ran("jest:all", "other", 5); ran("eslint:all", "web-app", 5); ran("jest:all", "web-app", 0.1, seconds: 1); ran("jest:all", "web-app", 9, code: QueueCode.cancelled)
        ran("jest:all", "web-app", 42.2, code: 143)  // stopped by its caller, or by hog: a fault that has been put right since
        #expect(box.log.usual(kind: "jest:all", place: "web-app", below: 16).peak == .init(gb: 1.5, ofSuchRuns: true))
        #expect(box.log.usual(kind: "jest:all", place: "web-app", below: 0).peak?.gb == 42.2, "what the machine has could not be read")
        #expect(try box.entry("yarn jest").command.contains("--ram 1.8 "))
        ran("eslint:all", "shop/search", 2)
        #expect(box.log.usual(kind: "eslint:all", place: "shop/cart").peak?.gb == 2 && box.log.usual(kind: "eslint:all", place: "bank").peak == nil)
        #expect(try box.entry("yarn eslint . && yarn tsc").command.contains("--ram 3.5 --wait 1 --kind eslint+typescript:all "), "nothing known about the pair: the bigger family")
    }

    /// Five quick runs of one test file once made hog give the whole suite half a gigabyte.
    @Test func aFewFilesSayNothingAboutTheWholeSuite() throws {
        let box = try Box()
        func ran(_ kind: String, _ peak: Double, times: Int = 5) {
            for _ in 0..<times { box.log.append(.init(event: "end", ticket: Ticket(id: 1, at: 0, ram: 3, name: "x", place: "web-app"), peak: peak, seconds: 7, kind: kind)) }
        }
        func ram(_ c: String) throws -> String { try #require(try box.entry(c).command.split(separator: " ").drop { $0 != "--ram" }.dropFirst().first.map(String.init)) }
        ran("jest:files", 0.35)
        #expect(try ram("yarn jest src/a.test.ts") == "0.5")
        for c in ["yarn jest", "yarn test:all --coverage", "yarn jest src/ui"] { #expect(try ram(c) == "3", "\(c)") }
        ran("jest:files", 4, times: 1)
        #expect(try ram("yarn jest") == "4.8", "one file took more than usual: everything takes that at least")
        ran("jest:part", 1)
        #expect(try ram("yarn jest src/ui") == "1.2")
        ran("jest:all", 2)
        #expect(try ram("yarn jest") == "2.4" && ram("yarn jest src/a.test.ts") == "4.8")
    }

    /// Written down before runs were told apart: it may have been one file.
    @Test func oldEntriesNeverLowerTheShare() throws {
        let box = try Box()
        func ran(_ peak: Double) { box.log.append(.init(event: "end", ticket: Ticket(id: 1, at: 0, ram: 3, name: "x", place: "web-app"), peak: peak, seconds: 60, kind: "jest")) }
        ran(0.35)
        for c in ["yarn jest", "yarn jest a.test.ts"] { #expect(try box.entry(c).command.contains("--ram 3 "), "\(c)") }
        ran(5)
        #expect(try box.entry("yarn jest").command.contains("--ram 6 "))
    }

    /// The container is there already; only its first start may be refused.
    @Test func workInAContainerIsNeverRefused() throws {
        let box = try Box()
        for c in ["docker exec app yarn build", "docker compose exec web npm run build"] {
            let e = try box.entry(c, freePct: 32)
            #expect(e.command.contains("--ram 2 ") && e.command.contains("--kind containers "), "\(e.command)")
        }
        for c in ["docker logs build", "docker compose logs up", "docker build --help", "docker inspect build", "docker image ls build", "open ~/code/Simulator/README.md", "supabase start --help", "docker ps"] {
            #expect(box.gate(freePct: 32).answer(GateCall(command: c, cwd: "/w")) == .silent, "\(c)")
        }
        for c in ["docker compose -f x.yml up -d", "docker build .", "docker buildx build .", "open -a Simulator", "supabase start"] {
            guard case .deny = box.gate(freePct: 32).answer(GateCall(command: c, cwd: "/w")) else { Issue.record("\(c) passed"); continue }
        }
    }

    /// A message that names a command must not wait for a turn: by then it may commit something else.
    @Test func aCommitThatNamesACommandRunsAtOnce() throws {
        let box = try Box()
        for c in ["git commit -m 'fix `yarn test`'", "gh pr create --title x --body 'Ran `yarn lint`.'", "rg -n '`yarn jest`' docs", "git commit -m \"$(cat <<'EOF'\nfix: `yarn test`, don't `pkill -f node`\nEOF\n)\""] {
            #expect(box.gate(freePct: 10).answer(GateCall(command: c, cwd: "/w")) == .silent, "\(c)")
        }
    }

    @Test func placesAreNamedAfterTheProject() throws {
        #expect(Gate.place("/Users/me/hub/worktrees/shop/search/app/src") == "shop/search")
        #expect(Gate.place("/no/such/web-app") == "web-app" && Gate.place("/") == "/" && Gate.place("/no/such/web-app/$W/src") == "web-app")
        let box = try Box()
        try FileManager.default.createDirectory(atPath: box.dir + "/web-app/.git", withIntermediateDirectories: true)
        try FileManager.default.createDirectory(atPath: box.dir + "/web-app/src/ui", withIntermediateDirectories: true)
        #expect(Gate.place(box.dir + "/web-app/src/ui") == "web-app")
        // Where the command goes, not where the session sits.
        let e = try box.entry("cd ../../hub/worktrees/shop/search/app && (cd src; yarn jest) && cd /elsewhere")
        #expect(e.command.contains(" --where shop/search "), "\(e.command)")
    }
}

/// A shell that asked for a turn is not hog's child: once it is gone, its number can belong to anybody.
@Suite struct BorrowedRootTests {
    @Test func anotherProcessWithTheSameNumberIsNotTheShell() throws {
        let shell = Process()
        shell.executableURL = URL(fileURLWithPath: "/bin/sh")
        shell.arguments = ["-c", "/bin/sleep 20 & wait"]
        try shell.run()
        defer { shell.terminate() }
        let pid = shell.processIdentifier, mark = try #require(ProcessMark(living: pid))
        let until = Date().addingTimeInterval(5)
        var tree = ProcessTree(mark), found = tree.members()
        // Its child is another `sh` for a moment, before it becomes `sleep`.
        while !found.contains(where: { $0.name == "sleep" }), Date() < until { usleep(20_000); found = tree.members() }
        #expect(found.contains { $0.pid == pid } && found.contains { $0.name == "sleep" }, "\(found)")
        var other = ProcessTree(ProcessMark(pid: pid, sec: mark.sec - 1, usec: mark.usec))
        #expect(other.members().isEmpty)
        for m in found where m.pid != pid { ProcessTree.send(SIGKILL, to: m.mark) }
    }

    @Test func hogKnowsWhatItIsAskedToRun() {
        let scan = HeavyScan(tools: HeavyScanTests.tools, home: "/Users/me") { _ in nil }
        #expect(Gate.about(["yarn", "jest", "a b"], cwd: "/", scan: scan).kind == "jest:part")
        #expect(Gate.about(["cd x && yarn tsc && yarn eslint ."], cwd: "/", scan: scan).kind == "eslint+typescript:all")
        #expect(Gate.about(["/bin/sleep", "1"], cwd: "/", scan: scan).kind == nil && Gate.about([], cwd: "/", scan: scan).kind == nil)
    }
}

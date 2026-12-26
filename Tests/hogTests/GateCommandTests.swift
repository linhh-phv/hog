import Foundation
import Testing
@testable import hog
@testable import HogCore

/// `hog gate` as a session's hook runs it: JSON in, JSON or nothing out, and then the changed command in a real shell.
@Suite(.serialized) struct GateCommandTests {
    typealias Sandbox = RunTests.Sandbox

    func gate(_ box: Sandbox, _ sent: String?, keepOpen: Bool = false, _ more: [String: String] = [:]) throws -> (code: Int32?, out: String) {
        let p = Process(), stdin = Pipe(), out = box.dir + "/gate-\(UUID().uuidString)"
        FileManager.default.createFile(atPath: out, contents: nil)
        p.executableURL = URL(fileURLWithPath: Sandbox.binary)
        p.arguments = ["gate"]
        p.environment = ["PATH": "/usr/bin:/bin", "HOG_LANG": "en", "HOG_QUEUE_DIR": box.store.directory, "HOG_QUEUE_LOG": box.log, "HOG_QUEUE_POLICY": "{}", "HOG_QUEUE_TEST": box.machine].merging(more) { $1 }
        p.standardInput = stdin
        p.standardOutput = try FileHandle(forWritingTo: URL(fileURLWithPath: out))
        p.standardError = FileHandle.nullDevice
        try p.run()
        if let sent { try stdin.fileHandleForWriting.write(contentsOf: Data(sent.utf8)) }
        if !keepOpen { try stdin.fileHandleForWriting.close() }
        let job = RunTests.Job(process: p, outFile: out, errFile: "/dev/null"), code = job.code()
        if keepOpen { try? stdin.fileHandleForWriting.close() }
        return (code, job.out)
    }

    func call(_ command: String, _ more: [String: Any] = [:]) throws -> String {
        var o: [String: Any] = ["session_id": "s", "hook_event_name": "PreToolUse", "tool_name": "Bash", "cwd": "/private/tmp", "tool_input": ["command": command]]
        for (k, v) in more { o[k] = v }
        return String(decoding: try JSONSerialization.data(withJSONObject: o), as: UTF8.self)
    }

    /// From the hook's answer to the command's own exit code.
    @Test func aHeavyCommandGoesThroughTheWholeWay() throws {
        let box = try Sandbox(), typed = "yarn() { echo \"yarn $* in $PWD\"; return 3; }\ncd /private/tmp && yarn test 'a  b' <<'E'\n$(not run)\nE"
        let (code, out) = try gate(box, call(typed))
        let answer = try #require(try JSONSerialization.jsonObject(with: Data(out.utf8)) as? [String: Any], "exit \(String(describing: code)): \(out)")
        let changed = try #require(((answer["hookSpecificOutput"] as? [String: Any])?["updatedInput"] as? [String: Any])?["command"] as? String)
        #expect(code == 0 && changed.hasSuffix("\n" + typed) && changed.contains("/hog enter --for $$ --soft --ram 3 "), "\(changed)")
        let job = try box.start(shell: changed)
        #expect(job.out(when: 3) == "yarn test a  b in /private/tmp\n", "\(job.err)")
        // The shell does not wait for its watcher, which writes the last line a moment later.
        #expect(EnterTests().eventually { box.store.all().isEmpty })
        let end = try box.end()
        #expect(end["kind"] as? String == "jest:part" && end["place"] as? String == "tmp" && end["ram"] as? Double == 3, "\(end)")
    }

    @Test func nothingToSayMeansNoOutput() throws {
        let box = try Sandbox(), other = #"{"tool_name":"Read","tool_input":{"file_path":"/a"}}"#
        for sent in [try call("git status"), other] {
            let (code, out) = try gate(box, sent)
            #expect(code == 0 && out.isEmpty, "\(sent): \(out)")
        }
    }

    @Test func withNoRoomItKnowsWhichSessionsCanBeToldLater() throws {
        let box = try Sandbox(freePct: 20)
        #expect(try gate(box, call("yarn test")).out.contains(#""run_in_background":true"#))
        let once = try gate(box, call("yarn test"), ["CLAUDE_CODE_ENTRYPOINT": "sdk-cli"]).out
        #expect(!once.contains("run_in_background") && once.contains(#""timeout":600000"#), "\(once)")
    }

    /// Whatever stands behind hog can tell "no objection" from "hog does not work".
    @Test func aBrokenHookFailsAndDoesNotAnswer() throws {
        let box = try Sandbox()
        for sent in ["", "{", "[1]"] {
            let (code, out) = try gate(box, sent)
            #expect(code == 1 && out.isEmpty, "\(sent): \(out)")
        }
    }

    /// Every command of every session waits for it.
    @Test func itNeverHangs() throws {
        let box = try Sandbox(), start = Date(), (code, out) = try gate(box, "{", keepOpen: true)
        #expect(code == 1 && out.isEmpty && Date().timeIntervalSince(start) < 10)
    }

    /// What the hook calls asks once more when hog has ended badly, and never when it hung. Then the command that is written down for that decides.
    @Test func theHookAsksOnceMore() throws {
        let home = NSTemporaryDirectory() + "hog-hook-\(UUID().uuidString)", script = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../scripts/hog-gate").standardizedFileURL.path
        try FileManager.default.createDirectory(atPath: home + "/.local/bin", withIntermediateDirectories: true)
        try FileManager.default.createDirectory(atPath: home + "/.config/hog", withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: home) }
        try Data("cat > /dev/null; echo other".utf8).write(to: URL(fileURLWithPath: home + "/.config/hog/gate-fallback"))
        /// What the hook says, and how often hog was asked.
        func asked(_ hog: String) throws -> (out: String, times: Int) {
            let bin = home + "/.local/bin/hog", log = home + "/asked"
            try? FileManager.default.removeItem(atPath: log)
            try Data("#!/bin/sh\ncat > '\(home)/input'; echo . >> '\(log)'; n=$(wc -l < '\(log)')\n\(hog)\n".utf8).write(to: URL(fileURLWithPath: bin))
            chmod(bin, 0o755)
            let p = Process(), given = Pipe(), out = Pipe()
            (p.executableURL, p.arguments, p.environment) = (URL(fileURLWithPath: "/bin/sh"), [script], ["HOME": home, "PATH": "/usr/bin:/bin"])
            (p.standardInput, p.standardOutput) = (given, out)
            try p.run()
            given.fileHandleForWriting.write(Data("{call}".utf8))
            try given.fileHandleForWriting.close()
            let said = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            p.waitUntilExit()
            #expect(p.terminationStatus == 0 && (try? String(contentsOfFile: home + "/input", encoding: .utf8)) == "{call}")
            return (said, ((try? String(contentsOfFile: log, encoding: .utf8)) ?? "").split(separator: "\n").count)
        }
        #expect(try asked("echo yes") == ("yes", 1))
        #expect(try asked("[ $n -gt 1 ] || kill -TRAP $$; echo yes") == ("yes", 2), "a trap, and then it answers")
        #expect(try asked("exit 1") == ("other", 2), "it is broken")
        #expect(try asked("exec /bin/sleep 9") == ("other", 1), "it hung")
    }

    /// The whole program, as a session waits for it: a long document must not cost more than a moment.
    @Test func aLongDocumentCostsNoTime() throws {
        let box = try Sandbox(), code = String(repeating: "std::cout << x << \"it's\" << std::endl; // don't\n", count: 6000)
        let start = Date(), (exit, out) = try gate(box, call("cat > x.cpp <<'END-1'\n\(code)END-1\nyarn test"))
        #expect(exit == 0 && out.contains(" enter --for $$ ") && Date().timeIntervalSince(start) < 3)
    }

    /// `hog run` writes down what it ran, so the gate knows better than the family's number the next time.
    @Test func theGateLearnsFromHogRun() throws {
        let box = try Sandbox(), script = box.dir + "/yarn"
        try Data("#!/bin/sh\nexec /usr/bin/perl -e 'my $x = \"x\" x (700*1024*1024); select(undef,undef,undef,0.4)'\n".utf8).write(to: URL(fileURLWithPath: script))
        chmod(script, 0o755)
        #expect(try box.start(["run", "--ram", "3", "--", script, "test"]).code() == 0)
        let end = try box.end(), peak = try #require(end["peak"] as? Double)
        #expect(end["kind"] as? String == "jest:all" && peak >= 0.68, "\(end)")
        let (_, out) = try gate(box, call("yarn test", ["cwd": box.dir]))
        let asked = String(format: "--ram %.1f ", (peak * 1.2 * 10).rounded(.up) / 10)
        #expect(out.contains(asked), "\(asked): \(out)")
    }
}

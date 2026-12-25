import Darwin
import Foundation
import Testing
@testable import HogCore

@Suite struct LsofParserTests {
    @Test func listeningSocketsPerPid() throws {
        let l = LsofParser.listening(try Fixtures.text("lsof/listen.txt"))
        #expect(l[501] == [ListenSocket(addr: "*", port: 3000)], "duplicate fds collapse into one socket")
        #expect(l[777] == [ListenSocket(addr: "127.0.0.1", port: 5432), ListenSocket(addr: "::1", port: 5432)])
        #expect(l[888]?.first?.port == 8081)
    }

    @Test func establishedConnections() throws {
        let c = LsofParser.established(try Fixtures.text("lsof/established.txt"))
        #expect(c.count == 4)
        #expect(c.filter { $0.pid == 501 && $0.localPort == 3000 }.count == 2)
        #expect(c.contains { $0.pid == 900 && $0.remotePort == 3000 })
        #expect(c.contains { $0.localPort == 54895 && $0.remotePort == 64678 }, "IPv6 with zone and brackets")
    }
}

@Suite struct LaunchctlParserTests {
    @Test func listMapsRunningPidsToLabels() throws {
        let jobs = LaunchctlParser.list(try Fixtures.text("launchctl/list.txt"))
        #expect(jobs == [4100: "com.github.facebook.watchman", 4200: "application.com.example.Editor.123"])
    }

    @Test(arguments: [
        ("print-crashed-true.txt", false as Bool?),          // KeepAlive {Crashed = true}: only after a crash
        ("print-crashed-false.txt", true),                   // Crashed = false: restarts on normal exit
        ("print-successful-exit-false.txt", true),           // SuccessfulExit = false: SIGTERM is restarted
        ("print-plain.txt", false),                          // no KeepAlive at all
        ("print-submitted-keepalive.txt", true),             // submitted job without plist, KeepAlive = true
        ("print-path-state.txt", nil),                       // not classified → unknown
    ])
    func restartsAfterStop(file: String, expected: Bool?) throws {
        #expect(LaunchctlParser.restartsAfterStop(printOutput: try Fixtures.text("launchctl/\(file)")) == expected)
    }

    @Test func inferredProgramIsNotKeepAlive() {
        // "properties = runatload | inferred program" must be split on "|", not substring-matched.
        let text = "x = {\n\tproperties = runatload | inferred program\n}\n"
        #expect(LaunchctlParser.restartsAfterStop(printOutput: text) == false)
    }
}

@Suite struct CodeStatusParserTests {
    @Test func windowsByIndexIgnoringGarbageMemory() throws {
        let w = CodeStatusParser.windows(try Fixtures.text("code-status/status.txt"))
        #expect(w.keys.sorted() == [2, 7])
        #expect(w[2]?.title == "index.ts — web-app (Workspace)")
        #expect(w[2]?.windowPid == 1100)
        #expect(w[2]?.extensionHostPid == 1200)
        #expect(w[2]?.fileWatcherPid == 1202)
        #expect(w[7]?.extensionHostPid == 1301)
    }

    @Test func rolesForProcessesWithIdenticalArguments() throws {
        let s = CodeStatusParser.parse(try Fixtures.text("code-status/status.txt"))
        #expect(s.roles[1202] == "file-watcher")
        #expect(s.roles[1001] == "gpu-process")
        #expect(s.roles[1300] == "window")
        #expect(s.roles[1201] == nil, "command lines are not roles")
    }
}

@Suite struct ClaudeSessionParserTests {
    let start = Date(timeIntervalSince1970: 1_792_984_800)

    @Test func parsesKnownKeysAndIgnoresUnknown() throws {
        let s = try #require(ClaudeSessionParser.parse(Data(contentsOf: Fixtures.url("claude/idle.json"))))
        #expect(s.pid == 1201)
        #expect(s.busy == false)
        #expect(s.cwd == "/Users/me/work/web-app")
        #expect(s.procStart == start, "procStart is a UTC lstart string")
    }

    @Test func procStartIsUTCEvenUnderAnotherTimeZone() throws {
        // CI runners are usually UTC; force a non-UTC zone so a local-time parse would fail.
        // TimeZone.current is cached, so set the default zone explicitly (works on a UTC CI runner too).
        let saved = NSTimeZone.default
        NSTimeZone.default = TimeZone(identifier: "Asia/Ho_Chi_Minh")!
        defer { NSTimeZone.default = saved }
        // Premise: a formatter that does NOT pin UTC now reads the string 7 h off — so a local-time bug would fail.
        let naive = DateFormatter()
        naive.locale = Locale(identifier: "en_US_POSIX")
        naive.dateFormat = "EEE MMM d HH:mm:ss yyyy"
        #expect(naive.date(from: "Mon Oct 26 03:20:00 2026") != start)
        #expect(ClaudeSessionParser.parseLstartUTC("Mon Oct 26 03:20:00 2026") == start)
        #expect(ClaudeSessionParser.parseLstartUTC("Thu Oct  1 08:31:17 2026") != nil, "space-padded day")
    }

    @Test func matchingUsesProcStartThenStartedAt() throws {
        let idle = try #require(ClaudeSessionParser.parse(Data(contentsOf: Fixtures.url("claude/idle.json"))))
        #expect(ClaudeSessionParser.matches(idle, processStart: start))
        #expect(ClaudeSessionParser.matches(idle, processStart: start.addingTimeInterval(0.9)))
        #expect(!ClaudeSessionParser.matches(idle, processStart: start.addingTimeInterval(30)), "stale file / reused PID")
        #expect(!ClaudeSessionParser.matches(idle, processStart: nil))

        let busy = try #require(ClaudeSessionParser.parse(Data(contentsOf: Fixtures.url("claude/busy-no-procstart.json"))))
        #expect(busy.busy == true)
        #expect(busy.procStart == nil)
        #expect(ClaudeSessionParser.matches(busy, processStart: start.addingTimeInterval(3)), "startedAt within 5 s")
        #expect(!ClaudeSessionParser.matches(busy, processStart: start.addingTimeInterval(10)))
    }

    @Test func garbageIsNotASession() throws {
        #expect(ClaudeSessionParser.parse(try Data(contentsOf: Fixtures.url("claude/garbage.json"))) == nil)
    }
}

@Suite struct WatchmanParserTests {
    @Test func rootsAndSubscriptions() throws {
        #expect(WatchmanParser.roots(try Fixtures.text("watchman/watch-list.json")) == ["/Users/me/work/web-app", "/Users/me/work/api"])
        #expect(WatchmanParser.subscriptionCount(try Fixtures.text("watchman/subscriptions-empty.json")) == 0)
        #expect(WatchmanParser.subscriptionCount(try Fixtures.text("watchman/subscriptions-one.json")) == 1)
        #expect(WatchmanParser.subscriptionCount(try Fixtures.text("watchman/error.json")) == nil, "an error is not 'zero subscribers'")
        #expect(WatchmanParser.subscriptionCount("") == nil)
    }
}

@Suite struct CommandTests {
    @Test func runsAndCapturesOutput() throws {
        let r = try #require(Command.run("/bin/echo", ["hello"]))
        #expect(r.status == 0 && r.stdout == "hello\n" && !r.timedOut)
    }

    /// A reader that starts only after it was told to stop (a busy machine) keeps what the command wrote, and waits for nothing.
    @Test func aLateReaderKeepsTheOutput() {
        var fd: [Int32] = [0, 0]
        #expect(pipe(&fd) == 0)
        defer { close(fd[0]); close(fd[1]) }  // the write end stays open, as with a stray process
        #expect(write(fd[1], "hello\n", 6) == 6)
        let late = Command.Buffer(), start = Date()
        late.cancel()
        late.drain(fd[0]) {}
        #expect(String(decoding: late.data, as: UTF8.self) == "hello\n" && !late.overflowed)
        let empty = Command.Buffer()
        empty.cancel()
        empty.drain(fd[0]) {}
        #expect(empty.data.isEmpty && Date().timeIntervalSince(start) < 5)
    }

    @Test func killsOnTimeout() throws {
        let r = try #require(Command.run("/bin/sleep", ["60"], timeout: 0.3))
        #expect(r.timedOut)
        #expect(r.tookMs < 30_000, "a busy machine takes its time, but it is not the minute the command would take")
    }

    @Test func nobodyWaitsLongerThanSaidForAChild() {
        var pid: pid_t = 0, status: Int32 = 0
        let args: [UnsafeMutablePointer<CChar>?] = [strdup("sleep"), strdup("60"), nil]
        defer { args.forEach { free($0) } }
        #expect(posix_spawn(&pid, "/bin/sleep", nil, nil, args, environ) == 0)
        let start = Date()
        #expect(!Command.ended(pid, within: 0.05, &status) && Date().timeIntervalSince(start) < 30, "still there: it is not waited for")
        kill(pid, SIGKILL)
        #expect(Command.ended(pid, within: 30, &status) && status & 0x7f == SIGKILL)
    }

    @Test func aReaderToldToStopStillTakesWhatWasWritten() {
        var ends: [Int32] = [0, 0]
        #expect(pipe(&ends) == 0)
        defer { close(ends[0]); close(ends[1]) }  // somebody keeps the other end open: there is no end of file
        #expect(write(ends[1], "hello\n", 6) == 6)
        let b = Command.Buffer()
        b.cancel()
        b.drain(ends[0]) {}
        #expect(String(decoding: b.data, as: UTF8.self) == "hello\n")
    }

    @Test func missingExecutableIsNil() {
        #expect(Command.run("/nonexistent/hog-test", []) == nil)
    }

    @Test func locatorUsesAbsolutePathsAndOverrides() {
        let loc = CommandLocator(home: "/Users/me", overrides: ["sleep": ["/nonexistent/sleep"]])
        #expect(loc.candidates("sleep").first == "/nonexistent/sleep")
        #expect(loc.candidates("sleep").allSatisfy { $0.hasPrefix("/") })
        #expect(loc.find("sleep") == "/bin/sleep")
        #expect(loc.candidates("code").contains("/Applications/Visual Studio Code.app/Contents/Resources/app/bin/code"))
        #expect(loc.find("hog-command-that-does-not-exist") == nil)
    }
}

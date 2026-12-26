import Foundation
import Testing
@testable import HogCore

/// Patterns tried on what runs right now. The machine here: two sessions in an editor, what each of them runs, hog, a terminal of the person, browsers without a window, and what has lost its parent.
@Suite struct RunningProgramsTests {
    static let hub = "/Users/me/hub", hog = "/Users/me/Applications/Hog.app/Contents/MacOS/hog"
    static let claude = "/Users/me/.vscode/extensions/anthropic.claude-code-2.1.0-darwin-arm64/resources/native-binary/claude"
    /// Every session carries all folders that are open.
    static let folders = ["--add-dir=\(hub)/worktrees/shop/search-speed/shop", "--add-dir=\(hub)/worktrees/bank/cart/bank"]
    static func p(_ pid: Int32, _ ppid: Int32, _ path: String, _ args: String...) -> RunningPrograms.Process { .init(pid: pid, ppid: ppid, path: path, argv: [path] + args) }
    static let editor = "/Applications/Visual Studio Code.app/Contents/", browser = "/Applications/Google Chrome.app/Contents/"
    static let machine: [RunningPrograms.Process] = [
        .init(pid: 99, ppid: 1, path: editor + "MacOS/Code", argv: [editor + "MacOS/Code"], group: 99),
        .init(pid: 100, ppid: 99, path: editor + "Frameworks/Code Helper (Plugin).app/Contents/MacOS/Code Helper (Plugin)", argv: ["Code Helper (Plugin)", "--type=utility"], group: 99),
        .init(pid: 200, ppid: 100, path: claude, argv: [claude, "--resume=1"] + folders, group: 99), .init(pid: 201, ppid: 100, path: claude, argv: [claude, "--resume=2"] + folders, group: 99),
        p(300, 200, "/bin/zsh", "-c", "python3 check.py after"), p(301, 300, "/usr/bin/python3", "check.py", "after"), p(302, 300, hog, "run", "--", "node", "\(hub)/worktrees/shop/search-speed/bench.js"),
        p(310, 201, "/bin/zsh", "-c", "node totals.js"), p(311, 310, "/opt/homebrew/bin/node", "\(hub)/worktrees/bank/cart/totals.js"),
        p(312, 310, hog, "run", "--ram", "2", "--", "node", "ledger.js"), p(313, 312, "/opt/homebrew/bin/node", "ledger.js"),
        p(400, 1, hog, "keeper"), p(401, 1, hog, "guard", "--for", "310.5.6", "--name", "count the coins"), p(402, 1, hog, "guard", "--for", "300.5.6", "--name", "measure twice"),
        // Between a terminal and its shell stands a program of root's.
        p(500, 1, "/System/Applications/Utilities/Terminal.app/Contents/MacOS/Terminal"), .init(pid: 503, ppid: 500, path: "/usr/bin/login", argv: [], isForeign: true), p(501, 503, "/bin/zsh", "-l"),
        p(502, 501, "/opt/homebrew/bin/node", "blog/server.js"),
        p(600, 1, "/usr/bin/python3", "left-behind.py"), p(601, 1, "/Applications/Xcode.app/Contents/Developer/Library/Frameworks/Python3.framework/Versions/3.9/Resources/Python.app/Contents/MacOS/Python", "watch-me.py"),
        p(700, 300, claude, "-p", "say hello"), p(701, 700, "/bin/zsh", "-c", "echo hello"),
        p(800, 310, browser + "MacOS/Google Chrome", "--headless", "shot.html"), p(801, 1, "/usr/libexec/pboard"), p(802, 1, "/Library/Developer/PrivateFrameworks/Devices.framework/Support/deviced"),
        // Of the first session: without a window, and with one that its program has opened. Only the browser itself says so, not its helpers.
        p(810, 300, browser + "MacOS/Google Chrome", "--headless=new", "--user-data-dir=/tmp/profile-7"), p(811, 810, browser + "Frameworks/Helpers/Google Chrome Helper.app/Contents/MacOS/Google Chrome Helper", "--type=renderer", "--user-data-dir=/tmp/profile-7"),
        p(820, 300, browser + "MacOS/Google Chrome", "--user-data-dir=/tmp/profile-8"), p(830, 1, browser + "MacOS/Google Chrome", "--user-data-dir=/tmp/profile-9"),
        // Their parents are gone.
        p(900, 1, "/w/pg/bin/postgres", "-D", "tmp/ledger-data"), p(901, 900, "/w/pg/bin/postgres", "writer"), p(910, 1, "/opt/homebrew/bin/node", "old/night-watch.js"), p(911, 1, "/opt/homebrew/bin/node", "own/night-shift.js"),
        p(912, 1, "/opt/homebrew/bin/syncthing", "serve"), p(913, 1, hog, "run", "--", "node", "ledger-night.js"), p(914, 1, "/bin/bash", "quiet-hours.sh"), p(915, 914, "/opt/homebrew/bin/node", "quiet-hours.js"),
    ]
    /// Asked by a shell of the first session. The ids of sessions stay, their numbers do not: 77 was the second one before its window was loaded again.
    static let book = SessionBook([.init(pid: 200, sessionId: "one", name: "shop"), .init(pid: 201, sessionId: "two", name: "bank")])
    static let carried: [Int32: (id: String?, number: String?)] = [900: ("two", "77"), 910: ("three", "78"), 911: ("one", "79"), 912: (nil, nil), 913: ("two", "201"), 915: (nil, "201")]
    static let now = RunningPrograms(machine, me: 300) { pid in carried[pid].map { book.starter(id: $0.id, number: $0.number, among: [200, 201]) } }

    @Test func whoseItIs() {
        func owner(_ pid: Int32) -> RunningPrograms.Owner { Self.now.owner(pid) }
        #expect(owner(301) == .session(200) && owner(302) == .session(200) && owner(311) == .session(201) && owner(313) == .session(201), "hog stands above the commands it runs, and they are the session's")
        #expect(owner(400) == .hog && owner(401) == .session(201) && owner(402) == .session(200), "the one that watches a shell goes with that shell")
        #expect(owner(502) == .person && owner(100) == .person && owner(801) == .person && owner(802) == .person)
        #expect(owner(600) == .nobody && owner(601) == .nobody, "Xcode's Python is no app of the person")
        #expect(owner(800) == .session(201) && owner(811) == .session(200) && owner(820) == .session(200) && owner(830) == .person, "nor is a browser without a window, or one that a program has opened")
        #expect(owner(901) == .session(201) && owner(910) == .nobody && owner(911) == .session(200) && owner(912) == .person && owner(913) == .session(201) && owner(914) == .nobody && owner(915) == .session(201),
                "what has lost its parent goes by the session that has started it, whatever its number is now")
        let others = Self.machine.map(\.pid).filter(Self.now.isOthers)
        #expect(others == [99, 100, 200, 201, 310, 311, 312, 313, 400, 401, 500, 503, 501, 502, 800, 801, 802, 830, 900, 901, 912, 913, 915], "its own session too, and not one that it has started itself: \(others)")
        #expect(!Self.now.others.contains { $0.name == "login" }, "nobody here can stop what is root's")
        #expect(RunningPrograms(Self.machine, me: 501).isOthers(301), "from a terminal every session is somebody else's")
        #expect(RunningPrograms([], me: 1).others.isEmpty && RunningPrograms([Self.p(5, 5, "/bin/sh")], me: 5).others.isEmpty, "one that is its own parent is no reason to go round for ever")
    }

    /// It may be gone a moment after it was asked: every answer is only there once.
    @Test func oneThatEndsMeanwhileIsNoTrap() {
        final class Asked: @unchecked Sendable { var pids: [Int32] = [] }
        let asked = Asked()
        let now = RunningPrograms(Self.machine, me: 300) { pid in
            defer { asked.pids.append(pid) }
            return pid == 900 && !asked.pids.contains(900) ? .session(201) : nil
        }
        #expect(now.owner(901) == .session(201) && asked.pids == [901, 900])
        #expect(now.owner(901) == .nobody, "gone by now")
    }

    static func kills(_ c: String) -> [KillRules.Reason] {
        var scan = HeavyScan(tools: HeavyTools(), home: "/Users/me") { _ in nil }
        scan.running = { now.others }
        return scan.look(at: c, cwd: hub).kills
    }

    /// The first one is what happened.
    @Test(arguments: [
        #"pkill -f "search|check.py after"; pkill -f "bench.py after"; cd x"#, "pkill -f search-speed", "pkill -f worktrees/bank/cart", "pkill -f totals", "pkill -9 -f 'ledger'", "pkill -f server.js", "pkill -f 'count the coins'",
        "A=/Users/me/hub/worktrees/shop; pkill -f \"$A\"", "kill $(pgrep -f search-speed)", "for p in $(pgrep -f totals); do kill $p; done", "ps aux | grep totals | awk '{print $2}' | xargs kill", "pgrep -f totals | xargs kill -9",
        "bash -c 'pkill -f totals'", "python3 -c 'import os; os.system(\"pkill -f totals\")'",
        // In brackets, in capitals, behind `--`, at the edge of a word.
        #"pkill -f "(search|check.py)""#, "pkill -f 'worktrees/(shop|garden)/'", "pkill -f 'node.*(totals|x)'", "pkill -f '^(nothing|(also-nothing|/bin/zsh -c node totals))'", "pkill -f \"(totals|$X)\"", "pkill -f \"no-such-(a|${X})|totals\"",
        "kill $(pgrep -f '(totals|zzz)')", "ps aux | grep -E '(totals|zzz)' | awk '{print $2}' | xargs kill", "ps aux | grep -i TOTALS | awk '{print $2}' | xargs kill", "ps aux | grep -iE 'zzz|TOTALS' | awk '{print $2}' | xargs kill",
        "ps aux | grep -e zzz -e totals | awk '{print $2}' | xargs kill", #"ps aux | grep 'zzz\|totals' | awk '{print $2}' | xargs kill"#, "ps aux | grep -F totals.js | awk '{print $2}' | xargs kill", "ps aux | grep -f names.txt | awk '{print $2}' | xargs kill",
        "ps aux | awk '/TOTALS/i {print $2}' | xargs kill", "ps aux | awk 'tolower($0) ~ /totals/ {print $2}' | xargs kill", "ps aux | perl -ne 'print if /totals/' | awk '{print $2}' | xargs kill", #"ps aux | sed -n '/zzz\|totals/p' | awk '{print $2}' | xargs kill"#,
        "pkill -fi TOTALS", "pkill -if TOTALS", "pkill -f -- --add-dir", "pkill -f -- -speed", "pkill -f '[[:<:]]totals'", "pkill -f 'totals[[:>:]]'", "pkill -int -f totals", "pkill -fu 501 totals",
        "killall -m laud", "killall -m 'no.e'", "cd /Users/me/hub/worktrees/shop/search-speed && pkill -f \"${PWD##*/}\"", "F=/w/bank/totals.js; pkill -f \"$(basename \"${F%.js}\")\"", "F=$X/totals.js; pkill -f \"${F##*/}\"",
        // The numbers go through a file.
        "pgrep -f totals > /tmp/p; kill $(cat /tmp/p)", "pgrep -f totals > /tmp/p; kill $(</tmp/p)", "pgrep -f totals > /tmp/p; xargs kill < /tmp/p", "pgrep -f totals >> /tmp/p; pgrep -f zzz >> /tmp/p; while read n; do kill $n; done < /tmp/p",
        "pgrep -f totals | tee /tmp/p; kill $(cat /tmp/p)",
        // All that belong to one: the group of the editor has every session in it.
        "kill -- -99", "kill -9 -99", "kill -TERM -- -99", "pkill -g 99", "pkill -P 201", "pkill -P 310 -f totals", "pkill -P 310,300 -f x", "pkill -P201",
        // Started by others, and their parents are gone.
        "pkill -f ledger-data", "pkill -f night-watch\\|ledger-night", "pkill -f syncthing", "pkill -f quiet-hours", "pkill -f profile-9",
    ]) func refused(_ c: String) { #expect(!Self.kills(c).isEmpty, "\(c)") }

    @Test(arguments: [
        #"pkill -f "check.py after""#, "pkill -f left-behind.py", "pkill -f watch-me.py", "pkill -f search-speed/bench.js", "pkill -f 'say hello'", "pgrep -fl totals; kill \"$pid\"", "pkill -f nothing-like-that",
        "ps aux | grep totals | grep check.py | awk '{print $2}' | xargs kill", "grep -rn 'pkill -f totals' docs", "pkill totals",
        "pkill -f '(check.py after|left-behind.py)'", "pkill -f 'search-speed/(bench|x).js'", "pkill -f my-app-(a|b)", "pkill -f 'my-app-(a|b)'", "ps aux | grep -E 'check.py (after|x)' | awk '{print $2}' | xargs kill",
        "ps aux | grep '(totals|x)' | awk '{print $2}' | xargs kill", "ps aux | grep -F 'tot.ls' | awk '{print $2}' | xargs kill", "ps aux | awk '/check.py/ {print $2}' | xargs kill", "killall -m otals", "pkill -f -- 'check.py after'",
        "pgrep -f 'check.py after' > /tmp/p; kill $(cat /tmp/p)", "pgrep -f totals > /tmp/p; pgrep -f 'check.py after' > /tmp/p; kill $(cat /tmp/p)", "kill -- -300", "kill -- -$$", "pkill -P 300", "pkill -P 200 -f check.py", "pkill -g 300", "pkill -P $$",
        "pkill -f profile-7", "pkill -f profile-8", "pkill -f night-watch", "pkill -f night-shift.js", "pkill -f \"${F##*/}\"", "pkill -f \"$X/totals.js\"",
    ]) func allowed(_ c: String) { #expect(Self.kills(c).isEmpty, "\(c): \(Self.kills(c))") }

    @Test func itSaysWhatWouldBeHit() {
        #expect(Self.kills("pkill -f search-speed").map { $0.text(.en) } == ["`pkill search-speed`: finds what runs right now and is not this session's as well (claude × 2): something in their command lines fits"])
        #expect(Self.kills("pkill -f 'totals|ledger'").map { $0.text(.vi) } == ["`pkill totals|ledger`: trúng cả thứ đang chạy không phải của phiên này (hog × 2, zsh, node × 2, postgres), vì dòng lệnh của chúng có chữ khớp mẫu đó"])
        #expect(!KillRules.hint(.vi).contains("đường dẫn thư mục việc của mình)"), "that finds every session")
        #expect(Self.kills("kill -9 -99").map { $0.text(.en) } == ["`kill -9 -99`: among those is what runs right now and is not this session's (claude × 2, Code, Code Helper (Plugin))"])
        #expect(Self.kills("pkill -P 310").map { $0.text(.vi) } == ["`pkill -P 310`: trong đó có thứ đang chạy không phải của phiên này (hog, node, Google Chrome)"])
    }

    /// A file on disk with nothing but numbers in it: whose they are now can be asked.
    @Test func numbersInAFileAreRead() {
        let scan = HeavyScan(tools: HeavyTools(), home: "/Users/me") { ["/w/a.pid": "4711\n", "/w/b.pid": "12 13\n14", "/w/c.txt": "kill 5\n", "/w/d.pid": String(repeating: "7 ", count: 5000)][$0] }
        func stopped(_ c: String) -> [Int32] { scan.look(at: c, cwd: "/w").stopped }
        #expect(stopped("kill $(cat a.pid)") == [4711] && stopped("kill $(cat b.pid)") == [12, 13, 14] && stopped("kill -9 `cat /w/a.pid`") == [4711] && stopped("xargs kill < b.pid") == [12, 13, 14] && stopped("kill $(<a.pid)") == [4711])
        #expect(stopped("kill $(cat c.txt)").isEmpty && stopped("kill $(cat d.pid)").isEmpty && stopped("kill $(cat none.pid)").isEmpty)
    }

    @Test func aPatternIsTakenApartWhereItFindsSomethingOnItsOwn() {
        func sides(_ p: String) -> [String] { KillRules.sides(p) }
        #expect(sides("a|b") == ["a", "b"] && sides("(a|b)") == ["a", "b"] && sides("^(a|(b|c))$") == ["^a$", "^b$", "^c$"] && sides("((a))") == ["a"] && sides("x(a|b)y|z") == ["x(a|b)y", "z"])
        #expect(sides("(a)|(b)") == ["a", "b"] && sides("(a)(b)") == ["(a)(b)"] && sides("(a|b)+") == ["(a|b)+"] && sides(#"a\|b"#) == [#"a\|b"#] && sides("[|]a|b") == ["[|]a", "b"] && sides("[]|]a|[^]|]b") == ["[]|]a", "[^]|]b"])
        #expect(sides("[[:alpha:]|]x|y") == ["[[:alpha:]|]x", "y"] && sides("my-app/[") == ["my-app/["] && sides("(a|b") == ["(a|b"] && sides("a)|b") == ["a)", "b"] && sides("") == [] && sides("|") == [] && sides("a||b") == ["a", "b"])
        let deep = String(repeating: "(", count: 900) + "a" + String(repeating: ")", count: 900)
        #expect(sides(deep) == ["a"])
    }

    /// Only a line that stops something by a pattern has hog look at what runs.
    @Test func otherLinesAskNobody() {
        var scan = HeavyScan(tools: HeavyScanTests.tools, home: "/Users/me") { _ in nil }
        scan.running = { Issue.record("asked"); return [] }
        for c in ["git status", "yarn jest", "kill 123", "grep -rn pkill docs", "echo pkill -f x"] { _ = scan.look(at: c, cwd: "/w") }
    }

    /// This machine: whoever runs the tests is found among what runs, and nothing takes long.
    @Test func theRealListIsRead() {
        let real = RunningPrograms.now()
        #expect(real.owner(getpid()) != .hog && !real.others.contains { $0.line.isEmpty })
        // Root's are only there for who stands above whom.
        #expect(!real.others.contains { $0.line == "/usr/sbin/syslogd" })
    }

    /// The shell of a session carries hundreds of letters before what it is to do. Only the one command is written down, and no secret in it.
    @Test func whichCommandOfALineItWas() {
        func part(_ argv: [String], _ word: String = "pkill") -> String { SignalSender.part(of: argv, around: word) }
        let front = "source /Users/me/.claude/shell-snapshots/snapshot-zsh-1700000000000-abc.sh 2>/dev/null || true && setopt NO_EXTENDED_GLOB 2>/dev/null || true && " + String(repeating: "export A=1 && ", count: 40)
        #expect(part(["/bin/zsh", "-c", front + #"eval 'cd /w; pkill -f "search|check.py after"; sleep 1; ls' < /dev/null && pwd -P >| /tmp/x-cwd"#]) == "pkill -f search|check.py after")
        #expect(part(["/bin/zsh", "-c", front + #"eval 'pkill -f '\''search|check.py'\''' < /dev/null && pwd"#]) == "pkill -f search|check.py")
        #expect(part(["/bin/bash", "-c", "echo a; kill -TERM 12 --token 'two words' && echo kill"], "kill") == "kill -TERM 12 --token ***")
        #expect(part(["/bin/bash", "stop-all.sh", "--password", "two words", "x"]) == "/bin/bash stop-all.sh --password *** x", "it is in the script")
        #expect(part(["/bin/bash", "-c", "my-pkill.sh; ./pkill.d/x; pkillall"]) == "/bin/bash -c my-pkill.sh; ./pkill.d/x; pkillall")
        #expect(part(["/bin/zsh", "-c", "/usr/bin/pkill -x " + String(repeating: "a", count: 500)]).count == 160)
        #expect(SignalSender(pid: 7, name: "pkill", command: "pkill -f x", session: "shop").text(.vi) == " từ `pkill` (7) của phiên shop, trong lệnh: pkill -f x")
        #expect(SignalSender(pid: 7).text(.en) == " by process 7")
    }

    /// The two things that are asked of an environment, of a program that the test starts itself.
    @Test func itIsAskedWhoStartedIt() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("hog-sessions-\(getpid())-\(UInt32.random(in: 0 ... .max))")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try Data(#"{"pid":200,"sessionId":"one","name":"shop","kind":"interactive"}"#.utf8).write(to: folder.appendingPathComponent("200.json"))
        try Data(#"{"pid":"?"}"#.utf8).write(to: folder.appendingPathComponent("201.json"))
        try Data("x".utf8).write(to: folder.appendingPathComponent("200.key"))
        let book = SessionBook.read(folder.path)
        #expect(book.name(200) == "shop" && book.name(201) == nil && SessionBook.read("/no/such/folder").name(200) == nil)
        #expect(book.starter(id: "one", number: "5", among: [200]) == .session(200) && book.starter(id: "one", number: nil, among: [7]) == .nobody && book.starter(id: "x", number: "7", among: [7]) == .session(7))
        #expect(book.starter(id: nil, number: nil, among: [200]) == .person)
        // macOS hides what its own programs were started with, so this one is a copy.
        let copy = folder.appendingPathComponent("waits")
        try FileManager.default.copyItem(at: URL(fileURLWithPath: "/bin/sleep"), to: copy)
        let sign = Process()
        (sign.executableURL, sign.arguments, sign.standardError) = (URL(fileURLWithPath: "/usr/bin/codesign"), ["--force", "--sign", "-", copy.path], FileHandle.nullDevice)
        try sign.run()
        sign.waitUntilExit()
        let its = Process()
        (its.executableURL, its.arguments, its.environment) = (copy, ["20"], ["CLAUDE_CODE_SESSION_ID": "one", "CLAUDE_PID": "5", "SOME_TOKEN": "s3cret"])
        try its.run()
        defer { its.terminate() }
        #expect(ProcessReader.settings(["CLAUDE_CODE_SESSION_ID", "CLAUDE_PID"], its.processIdentifier) == ["CLAUDE_CODE_SESSION_ID": "one", "CLAUDE_PID": "5"])
        #expect(book.starter(of: its.processIdentifier, among: [200]) == .session(200))
        #expect(ProcessReader.startedWith("CLAUDE_PID=5", its.processIdentifier) == true && ProcessReader.startedWith("CLAUDE_PID=6", its.processIdentifier) == false)
    }
}

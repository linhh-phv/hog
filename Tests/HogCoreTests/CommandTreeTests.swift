import Darwin
import Foundation
import Testing
@testable import HogCore

/// Only processes started here are signalled.
@Suite(.serialized) struct CommandTreeTests {
    func start(_ line: String) throws -> Process {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", line]
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        try p.run()
        return p
    }

    func isStopped(_ pid: Int32) -> Bool {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        return proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size && info.pbi_status == 4
    }

    func eventually(_ s: Double = 8, _ ready: () -> Bool) -> Bool {
        let until = Date().addingTimeInterval(s)
        while Date() < until { if ready() { return true }; usleep(10_000) }
        return ready()
    }

    @Test func pausesEverythingAndLetsEverythingGoOn() throws {
        let p = try start("/bin/sleep 30 & /bin/sleep 31; :"), tree = CommandTree(ProcessTree(root: p.processIdentifier))
        defer { tree.stop(urgent: false) }
        // Not while a child is still becoming `sleep`: macOS loses the signal then, and only the next look stops it (`whatRunsAllTheSameIsStoppedAgain`).
        #expect(eventually { let all = tree.members(); return tree.isFresh && all.count == 3 && all.filter { $0.name == "sleep" }.count == 2 })
        let pids = tree.members().map(\.pid)
        tree.pause([])  // nothing known yet: it looks for itself
        #expect(eventually { pids.allSatisfy(isStopped) } && tree.held.count == 3)
        tree.letGo()
        #expect(eventually { !pids.contains(where: isStopped) } && tree.held.isEmpty)
    }

    /// The parent is gone, the list no longer shows the child under it: what was stopped goes on all the same.
    @Test func whatWasStoppedIsLetGoEvenWhenTheListForgotIt() throws {
        let p = try start("exec /bin/sleep 30"), other = try start("exec /bin/sleep 30")
        defer { for x in [p, other] { kill(x.processIdentifier, SIGCONT); x.terminate() } }
        let tree = CommandTree(ProcessTree(root: p.processIdentifier)), stranger = CommandTree(ProcessTree(root: other.processIdentifier))
        #expect(eventually { stranger.members().map(\.name) == ["sleep"] && tree.members().map(\.name) == ["sleep"] })
        tree.pause(stranger.members())
        #expect(eventually { isStopped(other.processIdentifier) && isStopped(p.processIdentifier) })
        tree.letGo()
        #expect(eventually { !isStopped(other.processIdentifier) && !isStopped(p.processIdentifier) })
    }

    /// An app the command had opened, and whose parent is gone: it is the person's now, and stands still for no reason.
    @Test func whatIsNotTheCommandsAnyMoreGoesOnAtOnce() throws {
        let p = try start("exec /bin/sleep 30"), other = try start("exec /bin/sleep 30")
        defer { for x in [p, other] { kill(x.processIdentifier, SIGCONT); x.terminate() } }
        let tree = CommandTree(ProcessTree(root: p.processIdentifier)), stranger = CommandTree(ProcessTree(root: other.processIdentifier))
        #expect(eventually { stranger.members().map(\.name) == ["sleep"] && tree.members().map(\.name) == ["sleep"] })
        tree.pause(tree.members() + stranger.members())
        #expect(eventually { isStopped(other.processIdentifier) && isStopped(p.processIdentifier) } && tree.held.count == 2)
        #expect(eventually { let all = tree.members(); tree.letGoOfOthers(all); return tree.held.count == 1 })
        #expect(eventually { !isStopped(other.processIdentifier) } && isStopped(p.processIdentifier))
    }

    /// Somebody else sends it on, or the signal got lost.
    @Test func whatRunsAllTheSameIsStoppedAgain() throws {
        let p = try start("/bin/sleep 30 & /bin/sleep 31; :"), tree = CommandTree(ProcessTree(root: p.processIdentifier))
        defer { tree.stop(urgent: false) }
        #expect(eventually { tree.members().filter { $0.name == "sleep" }.count == 2 }, "a copy of the shell until it has become what it is to run")
        tree.pause([])
        #expect(eventually { let all = tree.members(); return tree.isFresh && all.count == 3 && !tree.leaks(all) })
        let child = try #require(tree.members().first { $0.name == "sleep" }?.pid)
        kill(child, SIGCONT)
        #expect(eventually { tree.leaks(tree.members()) })
        #expect(tree.hold(tree.members()) && eventually { isStopped(child) && !tree.leaks(tree.members()) })
        tree.letGo()
        #expect(eventually { !isStopped(child) })
    }

    /// A folder with a program that plays a database client: it keeps what it is sent, and `COMMIT` once the data has come to its end.
    func client() throws -> (dir: String, line: String, table: String) {
        let dir = NSTemporaryDirectory() + "hog-client-\(UUID().uuidString)"
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        let tool = dir + "/psql.pl", table = dir + "/table"
        try Data(#"$| = 1; open(my $t, ">", $ARGV[0]); $t->autoflush(1); while (<STDIN>) { print $t $_; print $_ } print $t "COMMIT\n";"#.utf8).write(to: URL(fileURLWithPath: tool))
        return (dir, "/usr/bin/perl -MIO::Handle '\(tool)' '\(table)'", table)
    }

    func read(_ file: String) -> String { (try? String(contentsOfFile: file, encoding: .utf8)) ?? "" }

    @Test func aCommandThatWorksOutsideIsPausedAsAWholeToo() throws {
        let c = try client()
        let p = try start("(echo one; /bin/sleep 30) | \(c.line) | /bin/cat > /dev/null & /usr/bin/perl -e 'sleep 31'; :"), tree = CommandTree(ProcessTree(root: p.processIdentifier))
        defer { tree.stop(urgent: false); try? FileManager.default.removeItem(atPath: c.dir) }
        #expect(eventually { read(c.table) == "one\n" && tree.worksOutside(tree.members()) })
        #expect(tree.members().filter(\.isOutside).count == 1)
        tree.pause(tree.members())
        let all = tree.members().map(\.pid)
        // What was started while the signals went out is caught at the next look, as whoever watches it does.
        #expect(all.count >= 5 && eventually {
            let now = tree.members(), leaks = tree.leaks(now)
            if leaks { _ = tree.hold(now) }
            return !leaks && all.allSatisfy(isStopped)
        })
        tree.letGo()
        #expect(eventually { !all.contains(where: isStopped) })
    }

    /// The other side takes back what is half done when the connection breaks. It keeps it when the data seems to have come to its end.
    @Test(arguments: [
        "(echo one; /bin/sleep 30; echo two) | %",                                    // the shell that feeds it would go on with its next line
        "(echo one; /bin/sleep 30; echo two) | /usr/bin/sed -l s/x/y/ | %",
        "(echo one; /bin/sleep 30) | @ | %",                                          // two clients: neither may see the other one go
        "(echo one; /bin/sleep 30) | % 2>&1 | /usr/bin/tee /dev/null > /dev/null",    // who reads its output ends before it
        "(echo one; /bin/sleep 30; echo two) | % & /usr/bin/perl -e 'my $x = \"x\" x (40*1024*1024); sleep 31'; echo next >> '#'",
    ], [true, false]) func theConnectionIsCutBeforeTheDataEnds(line: String, urgent: Bool) throws {
        let c = try client(), first = try client()
        defer { for d in [c.dir, first.dir] { try? FileManager.default.removeItem(atPath: d) } }
        let whole = line.replacingOccurrences(of: "%", with: c.line).replacingOccurrences(of: "@", with: first.line).replacingOccurrences(of: "#", with: c.table)
        let p = try start(whole + "; echo after >> '\(c.table)'"), tree = CommandTree(ProcessTree(root: p.processIdentifier))
        #expect(eventually { read(c.table) == "one\n" && tree.worksOutside(tree.members()) })
        usleep(100_000)
        tree.stop(tree.members(), urgent: urgent)
        #expect(tree.members().isEmpty && eventually { !p.isRunning }, "`Process` hears of it a moment later")
        #expect(read(c.table) == "one\n", "neither the end of the data nor a next line")
    }

    /// `terraform` asks its providers to stop, waits for them, and only then gives back its lock.
    @Test func aProgramThatWorksOutsideMayAskWhatItStarted() throws {
        let dir = NSTemporaryDirectory() + "hog-lock-\(UUID().uuidString)", lock = dir + "/lock"
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: dir) }
        let tool = #"""
        use IPC::Open2; my $lock = $ARGV[1]; my $pid = open2(my $r, my $w, "/usr/bin/perl", "-e", '$| = 1; <STDIN>; select(undef, undef, undef, 0.2); print "ok\n"');
        $SIG{TERM} = sub { print $w "stop\n"; close $w; my $a = <$r>; unlink $lock; exit 0 };
        open(my $l, ">", $lock); close $l; sleep 30 while 1;
        """#
        try Data(tool.utf8).write(to: URL(fileURLWithPath: dir + "/terraform.pl"))
        let p = try start("/usr/bin/perl '\(dir)/terraform.pl' apply '\(lock)'; echo next > '\(dir)/next'"), tree = CommandTree(ProcessTree(root: p.processIdentifier))
        #expect(eventually { access(lock, F_OK) == 0 && tree.members().count == 3 && tree.members().filter(\.isOutside).count == 1 })
        tree.stop(tree.members(), urgent: true)
        #expect(access(lock, F_OK) != 0 && access(dir + "/next", F_OK) != 0)
        #expect(eventually { !p.isRunning }, "`Process` hears of it a moment later")
    }

    /// `hog run export | psql`: the client is not under the command, but it reads what the command writes. Another one in the same line has nothing to do with it, and
    /// `timeout` starts it in a group of its own.
    @Test(arguments: ["%", "/usr/bin/sed -l s/x/y/ | %", "/usr/bin/perl -e 'setpgrp; exec @ARGV' %"]) func aClientThatReadsWhatTheCommandWritesCountsToo(reader: String) throws {
        let c = try client(), other = try client()
        defer { for d in [c.dir, other.dir] { try? FileManager.default.removeItem(atPath: d) } }
        let p = try start("(echo mine; exec /bin/sleep 32) | \(other.line) & /usr/bin/perl -e '$| = 1; print \"one\\n\"; sleep 30' | \(reader.replacingOccurrences(of: "%", with: c.line)); wait")
        defer { CommandTree(ProcessTree(root: p.processIdentifier)).stop(urgent: false) }
        func under(_ what: String) -> CommandTree? {
            ProcessTree.table().first { $0.ppid == p.processIdentifier && ProcessReader.procArgs2($0.id.pid)?.argv.contains { $0.contains(what) } == true }.map { CommandTree(ProcessTree(root: $0.id.pid)) }
        }
        #expect(eventually { read(c.table) == "one\n" && read(other.table) == "mine\n" })
        let export = try #require(under("sleep 30"))
        #expect(eventually { export.worksOutside(export.members()) } && export.members().count == 1)
        export.stop(export.members(), urgent: true)
        usleep(300_000)
        #expect(read(c.table) == "one\n", "its connection was cut, it did not see the end of the data")
        #expect(read(other.table) == "mine\n" && ProcessTree.table().contains { ProcessReader.procArgs2($0.id.pid)?.argv.contains(other.table) == true }, "that one goes on")
    }

    /// Whatever the shell, however the step was written: one that hog ended is the last one, and what the script does on its way out is still done.
    @Test(arguments: ["/bin/sh", "/bin/bash", "/bin/ksh", "/bin/zsh", "/bin/dash"],
          ["", "trap 'echo clean >> \"$0\"' EXIT", "trap 'echo clean >> \"$0\"' EXIT INT TERM", "trap 'echo clean >> \"$0\"' EXIT HUP INT TERM", "trap 'echo clean >> \"$0\"; exit 1' HUP INT TERM", "trap 'echo clean >> \"$0\"; exit 1' INT TERM",
           "trap 'echo clean >> \"$0\"; exit 1' HUP", "trap '' TERM"])
    func noShellGoesOnWithItsNextLine(shell: String, trap: String) throws {
        // Known: those two have to be told with a hang-up, and go on when a trap for it forgets to exit. See `aNextStepThatTakesMemoryEndsItAll`.
        guard !trap.contains("EXIT HUP") || !["/bin/zsh", "/bin/dash"].contains(shell) else { return }
        let file = NSTemporaryDirectory() + "hog-next-\(UUID().uuidString)"
        defer { unlink(file) }
        for urgent in [true, false] {
            unlink(file)
            let p = Process()
            p.executableURL = URL(fileURLWithPath: shell)
            p.arguments = ["-c", "\(trap)\n(/bin/sleep 30; echo inner >> \"$0\"); echo outer >> \"$0\"", file]
            try p.run()
            let tree = CommandTree(ProcessTree(root: p.processIdentifier))
            #expect(eventually { tree.members().contains { $0.name == "sleep" } })
            usleep(50_000)
            tree.stop(tree.members(), urgent: urgent)
            #expect(!p.isRunning || eventually { !p.isRunning })
            // ksh may finish one more step of what it runs in `( )`: it sees the end of the last one before it sees the signal.
            #expect(!read(file).contains(shell == "/bin/ksh" ? "outer" : "er"), "\(read(file))")
            // dash does nothing at its EXIT when a signal ends it. Without a trap for that the others have to be told with the signal they have one for, and only bash lets
            // on which.
            let hears = trap.contains("EXIT") ? shell != "/bin/dash" : shell == "/bin/zsh" || shell == "/bin/dash" ? trap.contains("HUP") : shell != "/bin/ksh"
            if trap.contains("clean"), hears { #expect(read(file).contains("clean"), "\(shell): \(trap)") }
        }
    }

    /// The line the gate puts in front of a command, in the shell of a session: whatever the command does with the other signals.
    @Test(arguments: ["/bin/zsh", "/bin/bash"], ["", "trap 'echo clean >> \"$0\"' EXIT", "trap 'echo clean >> \"$0\"' EXIT HUP INT TERM", "trap '' HUP; trap 'echo clean >> \"$0\"' EXIT"])
    func theShellOfASessionSaysWhatHogSays(shell: String, trap: String) throws {
        let file = NSTemporaryDirectory() + "hog-session-\(UUID().uuidString)", p = Process()
        defer { unlink(file) }
        p.executableURL = URL(fileURLWithPath: shell)
        p.arguments = ["-c", "trap 'exit 137' XCPU\n\(trap)\n(/bin/sleep 30; echo inner >> \"$0\"); echo outer >> \"$0\"", file]
        p.standardError = FileHandle.nullDevice
        try p.run()
        let tree = CommandTree(ProcessTree(root: p.processIdentifier))
        #expect(eventually { tree.members().contains { $0.name == "sleep" } })
        usleep(50_000)
        tree.stop(tree.members(), urgent: true)
        #expect(eventually { !p.isRunning } && p.terminationStatus == 137 && p.terminationReason == .exit)
        #expect(read(file) == (trap.contains("EXIT") ? "clean\n" : ""), "\(read(file))")
    }

    /// zsh with a trap for a hang-up that forgets to exit does go on with its next line. That may put things back; it may not take the memory hog was just getting back.
    @Test func aNextStepThatTakesMemoryEndsItAll() throws {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/zsh")
        p.arguments = ["-c", "trap ':' HUP\n/bin/sleep 30\n/usr/bin/perl -e 'my $n = 330*1024*1024; my $x = \"x\" x $n; sleep 20'"]
        try p.run()
        let tree = CommandTree(ProcessTree(root: p.processIdentifier))
        #expect(eventually { tree.members().contains { $0.name == "sleep" } })
        usleep(50_000)
        let began = Date()
        tree.stop(tree.members(), urgent: true)
        #expect(Date().timeIntervalSince(began) < 3 && tree.members().isEmpty && eventually { !p.isRunning })
    }

    /// `poetry run alembic …`: one Python becomes another, in the same process and under the same name.
    @Test func aProgramThatBecomesAnotherOfItsKindIsLookedAtAgain() throws {
        let dir = NSTemporaryDirectory() + "hog-exec-\(UUID().uuidString)"
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: dir) }
        try Data(#"select(undef, undef, undef, 1.5); exec "/usr/bin/perl", "psql.pl";"#.utf8).write(to: URL(fileURLWithPath: dir + "/wrapper.pl"))
        try Data("sleep 30;".utf8).write(to: URL(fileURLWithPath: dir + "/psql.pl"))
        let p = try start("cd '\(dir)'; /usr/bin/perl wrapper.pl; :"), tree = CommandTree(ProcessTree(root: p.processIdentifier))
        defer { tree.stop(urgent: false) }
        #expect(eventually { tree.members().contains { $0.name.hasPrefix("perl") } })
        let before = tree.members()
        #expect(!tree.worksOutside(before), "it only wraps")
        #expect(eventually { tree.worksOutside(tree.members()) })
        #expect(tree.members().map(\.pid) == before.map(\.pid), "the same process")
    }

    /// zsh wakes what it runs in `( )` when that is stopped before zsh itself.
    @Test func aPausedShellDoesNotWakeItsChild() throws {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/zsh")
        p.arguments = ["-c", "(/bin/sleep 30; :); :"]
        try p.run()
        let tree = CommandTree(ProcessTree(root: p.processIdentifier))
        defer { tree.stop(urgent: false) }
        // Not while the last one is still becoming `sleep`: macOS loses the signal then, and the next look stops it again (`leaks`).
        #expect(eventually { let m = tree.members(); return m.count == 3 && m.last?.name == "sleep" })
        let all = tree.members().map(\.pid)
        #expect(all.first == p.processIdentifier, "parents before their children")
        tree.pause(tree.members())
        for _ in 0..<20 { #expect(all.allSatisfy(isStopped)); usleep(10_000) }
        tree.letGo()
        #expect(eventually { !all.contains(where: isStopped) })
    }

    @Test(arguments: [
        "/Applications/Browser.app/Contents/MacOS/Browser", "/Applications/Utilities/Tool.app/Contents/MacOS/Tool", "/Applications/Vendor/App 2026/App.app/Contents/MacOS/App",
        "/Applications/Browser.app/Contents/Frameworks/Browser Framework.framework/Versions/1/Helpers/Browser Helper.app/Contents/MacOS/Browser Helper",
        "/Users/me/Applications/Editor.app/Contents/MacOS/Editor", "/System/Library/CoreServices/Finder.app/Contents/MacOS/Finder",
        "/Applications/Xcode.app/Contents/Developer/Applications/Simulator.app/Contents/MacOS/Simulator",
    ]) func anInstalledAppIsThePersons(path: String) { #expect(ProcessTree.isInstalledApp(path)) }

    @Test(arguments: [
        "/Applications/Xcode.app/Contents/Developer/Library/Frameworks/Python3.framework/Versions/3.9/Resources/Python.app/Contents/MacOS/Python",
        "/opt/homebrew/Cellar/python@3.13/3.13.1/Frameworks/Python.framework/Versions/3.13/Resources/Python.app/Contents/MacOS/Python",
        "/Applications/Xcode.app/Contents/Developer/Toolchains/XcodeDefault.xctoolchain/usr/bin/swift-frontend", "/Applications/Studio.app/Contents/jbr/Contents/Home/bin/java",
        "/Applications/Containers.app/Contents/MacOS/xbin/docker",
        "/Users/me/web-app/node_modules/electron/dist/Electron.app/Contents/MacOS/Electron", "/Users/me/Library/Caches/ms-playwright/chromium-1200/chrome-mac/Chromium.app/Contents/MacOS/Chromium",
        "/Users/me/web-app/build/Debug/Web.app/Contents/MacOS/Web", "/usr/bin/perl", "",
    ]) func whatCommandsRunIsTheirs(path: String) { #expect(!ProcessTree.isInstalledApp(path)) }

    /// Sessions run their search with the session's own program, under another name.
    @Test func aToolThatIsTheSessionsProgramIsNotASession() {
        let path = "/Users/me/.vscode/extensions/vendor.claude-code-1.0/resources/native-binary/claude"
        #expect(Keeper.isClaude(path) && Keeper.isClaude(path, argv: [path, "--output-format"]) && Keeper.isClaude("/Users/me/.local/share/claude/versions/2.1.0", argv: ["claude"]))
        #expect(!Keeper.isClaude(path, argv: ["ugrep", "-G", "x"]) && !Keeper.isClaude("/usr/bin/grep"))
    }

    /// An app in the same group whose parent has gone is the person's.
    @Test func anAppLeftBehindIsNotPartOfTheCommand() {
        func row(_ pid: Int32, _ ppid: Int32) -> ProcessTree.Row { .init(id: .init(pid: pid, sec: 1, usec: 0), ppid: ppid, pgid: 100) }
        var seen = Set<ProcessTree.Identity>()
        let rows = [row(101, 1), row(102, 101), row(103, 1), row(104, 103)]
        let found = ProcessTree.select(root: 0, group: 100, leader: .init(pid: 100, sec: 1, usec: 0), rows: rows, seen: &seen, me: 7) { $0.id.pid == 103 }
        #expect(found.map(\.id.pid) == [101, 102] && seen.count == 2)
    }

    func source(_ json: String) throws -> DataSource {
        let dir = URL(fileURLWithPath: NSTemporaryDirectory() + "hog-outside-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try Data(json.utf8).write(to: dir.appendingPathComponent("test.json"))
        return DataSource(bundledDirectory: dir, localDirectory: nil)
    }

    @Test func stopsWhatIsPausedAndWhatIgnoresTheRequest() throws {
        let p = try start("trap '' TERM HUP XCPU; /usr/bin/perl -e 'sleep 30'; while :; do /bin/sleep 0.1; done"), tree = CommandTree(ProcessTree(root: p.processIdentifier))
        #expect(eventually { tree.members().contains { $0.name.hasPrefix("perl") } })
        tree.pause(tree.members())
        let began = Date()
        tree.stop(urgent: false)
        #expect(Date().timeIntervalSince(began) > 2.4, "each of them had its time")
        #expect(eventually { !p.isRunning } && tree.members().isEmpty)
    }
}

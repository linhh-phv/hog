import Darwin
import Foundation
import Testing
@testable import HogCore

/// "Nên tắt" is what nobody seems to need any more. Each of these stood on it, on a real machine, while somebody was using it.
@Suite struct LeftBehindTests {
    let now = Date(timeIntervalSince1970: 1_792_990_000)
    let analyzer: Analyzer = {
        let bundled = { (k: String) in DataSource(bundledDirectory: DataSource.standard(k).bundledDirectory, localDirectory: nil) }
        return Analyzer(catalog: .load(bundled("catalog")), rules: .load(bundled("rules")), explain: .load(bundled("explain")), lang: .en)
    }()

    func p(_ pid: Int32, _ ppid: Int32, _ exe: String, args: String = "", mb: Int64 = 100, residentMb: Int64? = nil, ageH: Double = 5, cpuSec: Double = 1, childCpuSec: Double = 0, group: Int32? = nil) -> RawProcess {
        var r = RawProcess(pid: pid)
        (r.ppid, r.pgid, r.uid, r.exePath, r.args, r.cwd) = (ppid, group ?? pid, 501, exe, [exe] + args.split(separator: " ").map(String.init), "/Users/me/code/web-app")
        (r.startSec, r.startUsec) = (Int64(now.timeIntervalSince1970 - ageH * 3600), 0)
        (r.footprintBytes, r.residentBytes) = (mb << 20, (residentMb ?? mb) << 20)
        (r.cpuTimeNs, r.childCpuNs) = (UInt64(cpuSec * 1e9), UInt64(childCpuSec * 1e9))
        return r
    }

    func scan(_ processes: [RawProcess], connectionsOf: [Int32]? = [], cpuNow: [Int32: Double] = [:], queue: [Ticket]? = []) -> Scan {
        let all = [p(1, 0, "/sbin/launchd"), p(20, 1, "/usr/local/bin/hog")] + processes
        var s = Scan(takenAt: now, home: "/Users/me", selfPid: 20, selfUid: 501, system: RawSystem(memTotalBytes: 17_179_869_184, ncpu: 8, pageSize: 16384),
                     processes: Dictionary(uniqueKeysWithValues: all.map { ($0.pid, $0) }), cpuNowPct: cpuNow, launchd: [:],
                     network: connectionsOf.map { .init(listening: [:], connections: $0.map { .init(pid: $0, localPort: 5432, remotePort: 50_000) }) })
        (s.queue, s.sessions) = (queue, [:])
        return s
    }

    /// `offered`: "Nên tắt" has a line for it. `sure`: with a button. `wroteAgo`: seconds since the last write, of the processes that have a file open for that.
    func look(_ s: Scan, _ pid: Int32, wroteAgo: [Int32: Double] = [:], partner: Bool? = false) throws -> (finding: Finding?, item: Item, offered: Bool, sure: Bool, bytes: Int64?) {
        var analyzer = analyzer
        analyzer.partner = { _ in partner }
        analyzer.lastWrite = { [now] pids in pids.compactMap { wroteAgo[$0] }.min().map { now.addingTimeInterval(-$0) } }
        let shot = analyzer.analyze(s), item = try #require(shot.items.first { $0.pids == [pid] })
        let line = Overview.make(shot, catalog: analyzer.catalog).cleanups.first { $0.itemId == item.id }
        return (shot.findings.first { $0.itemId == item.id }, item, line != nil, line?.isSure == true, line?.bytes)
    }

    /// The language server of a VS Code window that is closed: it talks to that window and to nobody else.
    static let helper = (exe: "/Applications/Visual Studio Code.app/Contents/Frameworks/Code Helper (Plugin).app/Contents/MacOS/Code Helper (Plugin)", args: "/x/typescript/lib/tsserver.js --useNodeIpc")
    static let node = "/opt/homebrew/bin/node"

    /// As a PostgreSQL does that a test suite uses all the time: one process for each visitor, gone when the visitor is, and nothing left in the server's own numbers.
    @Test func aServerIsJudgedTogetherWithWhatItStarts() throws {
        let (server, known) = Self.helper
        let forgotten = try look(scan([p(500, 1, server, args: known, cpuSec: 2), p(501, 500, server)]), 500)
        #expect(forgotten.finding?.rules == ["orphan-quiet"] && forgotten.finding?.verdict == .mayStop && forgotten.offered && forgotten.sure)

        let worked = try look(scan([p(500, 1, server, args: known, cpuSec: 2, childCpuSec: 900), p(501, 500, server)]), 500)
        #expect(worked.finding == nil && !worked.offered, "5 % of a core for five hours, all of it in processes that are over")
        let works = try look(scan([p(500, 1, server, args: known, cpuSec: 2), p(501, 500, server, cpuSec: 1), p(502, 501, server, cpuSec: 900)]), 500)
        #expect(works.finding == nil, "or in one two steps below")
        let used = try look(scan([p(500, 1, server, args: known, cpuSec: 2), p(501, 500, server)], connectionsOf: [501]), 500)
        #expect(used.finding == nil && used.item.facts["net.established"] == .int(0) && used.item.facts["tree.established"] == .int(1))
        let unknown = try look(scan([p(500, 1, server, args: known, cpuSec: 2)], connectionsOf: nil), 500)
        #expect(unknown.finding == nil && unknown.item.facts["tree.established"] == .null, "nobody could count the connections: no reason to say there are none")
        let busy = try look(scan([p(500, 1, server, args: known, cpuSec: 2), p(501, 500, server)], cpuNow: [500: 0, 501: 40]), 500)
        #expect(busy.finding == nil && busy.item.facts["tree.cpu_now_pct"] == .double(40), "at work right now, whatever the average says")

        let writes = try look(scan([p(500, 1, server, args: known, cpuSec: 2), p(501, 500, server)]), 500, wroteAgo: [501: 6, 500: 90_000])
        #expect(writes.finding == nil && !writes.offered && writes.item.facts["tree.wrote_s"] == .int(6), "its journal is six seconds old")
        let wrote = try look(scan([p(500, 1, server, args: known, cpuSec: 2), p(501, 500, server)]), 500, wroteAgo: [501: 7300])
        #expect(wrote.finding?.verdict == .mayStop && wrote.finding?.evidence["tree.wrote_s"] == .int(7300), "two hours: that is evidence, too")
    }

    /// A loop that waits for a language server, a log of one that is read, a program in a folder with such a name, a session that was asked about it: all of them were taken for the server itself, and a
    /// press on "Tắt" ended them.
    @Test(arguments: [
        ("/bin/bash", "-c while pgrep -f /x/typescript/lib/tsserver.js --useNodeIpc; do sleep 5; done"), ("/usr/bin/tail", "-F /x/exthost/ms-python.vscode-pylance-1/pylance.log"),
        ("/opt/homebrew/bin/node", "/w/tsserver.js-proxy/server.js --port 1"), ("/x/native-binary/claude", "-p why does /x/typescript/lib/tsserver.js --useNodeIpc hang"),
        ("/opt/homebrew/bin/node", "/w/node_modules/typescript/lib/typingsInstaller.js.map"),
        // `node` as well, and what it runs is something else: a benchmark of the server, an agent that was asked about it, a program that starts it next to a dev server, a line of code.
        ("/opt/homebrew/bin/node", "/w/node_modules/.bin/tsreplay /w requests.txt /w/node_modules/typescript/lib/tsserver.js --cpuprofile"),
        ("/opt/homebrew/bin/node", "/opt/homebrew/bin/agent exec why does /x/typescript/lib/tsserver.js --useNodeIpc hang"),
        ("/opt/homebrew/bin/node", "/w/node_modules/.bin/concurrently node /x/typescript/lib/tsserver.js --stdio vite"),
        ("/opt/homebrew/bin/node", "-e run() /x/typescript/lib/tsserver.js --useNodeIpc"),
        ("/opt/homebrew/bin/node", "/w/watch.js /x/extensions/ms-python.vscode-pylance-1/dist/server.bundle.js"),
    ]) func whoeverOnlyMentionsALanguageServerIsNone(exe: String, args: String) throws {
        let l = try look(scan([p(500, 1, exe, args: args, mb: 200)], cpuNow: [500: 0]), 500)
        #expect(!l.sure && l.finding?.rules.contains("orphan-quiet") != true, "\(l.finding?.rules ?? [])")
    }

    /// Started through a script that has ended it has no parent, and answers an editor all the same.
    @Test func aLanguageServerThatStillAnswersIsNotOffered() throws {
        let (server, known) = Self.helper, one = [p(500, 1, server, args: known, mb: 900)]
        #expect(try look(scan(one, cpuNow: [500: 0]), 500, partner: false).sure)
        for partner in [true, nil] { #expect(try !look(scan(one, cpuNow: [500: 0]), 500, partner: partner).offered, "somebody at the other end, or nobody could look") }
        #expect(analyzer.partner([500]) == nil, "nobody has looked: that is not the same as nobody there")
        // And what still has a session in it is not left behind, whatever has become of its window.
        let claude = "/Users/me/.vscode/extensions/anthropic.claude-code/resources/native-binary/claude"
        var s = scan([p(500, 1, server, args: "--inspect-port=0", mb: 900), p(501, 500, claude, mb: 300)], cpuNow: [500: 0, 501: 0])
        s.sessions = [501: ClaudeSession(pid: 501, sessionId: "s", cwd: "/Users/me/code/web-app", busy: true, statusUpdatedAt: now, startedAt: nil, procStart: now.addingTimeInterval(-5 * 3600))]
        #expect(try !look(s, 500).sure)
        // Whether there is one has to be known: from its file, or from the program itself where that file lies somewhere else.
        s.sessions = [:]
        let elsewhere = try look(s, 500)
        #expect(!elsewhere.sure && elsewhere.item.facts["tree.sessions"] == .int(1), "started with a folder of its own for its settings")
        s = scan([p(500, 1, server, args: known, mb: 900)], cpuNow: [500: 0])
        s.sessions = nil
        let blind = try look(s, 500)
        #expect(!blind.offered && blind.item.facts["tree.sessions"] == .null, "nobody could look: that is not the same as none")
    }

    /// Its parent has gone, and it goes on: for an editor that got it from a script, for a Claude session under it. "Nothing is lost" stood on the page of the process and in `hog stop` all the same, because
    /// they asked for nothing but the parent.
    @Test func aHelperThatSomebodyMayStillUseIsAskedAbout() throws {
        let (server, known) = Self.helper, claude = "/Users/me/.vscode/extensions/anthropic.claude-code/resources/native-binary/claude"
        func stop(_ s: Scan, partner: Bool? = false) throws -> (plan: StopPlan, entry: Overview.Entry, listed: Bool) {
            var analyzer = analyzer
            (analyzer.partner, analyzer.full) = ({ _ in partner }, true)
            let shot = analyzer.analyze(s), stopper = Stopper(catalog: analyzer.catalog, lang: .en), o = Overview.make(shot, catalog: analyzer.catalog), (identity, item) = try stopper.resolve(pid: 500, in: shot, scan: s)
            #expect(analyzer.item(forPid: 500, in: s)?.facts["tree.partner"] == item?.facts["tree.partner"], "a process that is in no list is asked about in the same way")
            return (stopper.plan(identity, item: item, snapshot: shot, scan: s), try #require(o.groups.flatMap(\.entries).first { $0.pids == [500] }), o.cleanups.contains { $0.itemId == item?.id })
        }
        func one(_ mb: Int64 = 900, ageH: Double = 5, connectionsOf: [Int32] = [], under: [RawProcess] = []) -> Scan { scan([p(500, 1, server, args: known, mb: mb, ageH: ageH)] + under, connectionsOf: connectionsOf, cpuNow: [500: 0, 501: 0]) }

        let left = try stop(one())
        #expect(left.plan.action == .sigterm && left.plan.effect.hasPrefix("Nothing is lost") && left.listed && left.entry.safety == .canStop)
        let young = try stop(one(ageH: 0.1))
        #expect(young.plan.action == .sigterm && young.plan.effect.contains("nothing starts it again") && !young.plan.effect.contains("Nothing is lost") && young.entry.stopEffect == young.plan.effect, "\(young.plan.effect)")
        #expect(young.entry.safety == nil && !young.listed, "nobody is there, and it has rested for six minutes")

        // Whoever has read what depends on it may still go on: every `node` of an editor listens somewhere, and hog cannot say which of them wait in vain.
        let connected = "something else is connected to it, or can connect", unseen = "hog could not see whether anybody still uses it", session = p(501, 500, claude, mb: 300)
        for (s, partner, words) in [(one(), true, connected), (one(ageH: 0.1), true, connected), (one(connectionsOf: [500]), false, connected), (one(1300), true, connected), (one(), nil, unseen)] as [(Scan, Bool?, String)] {
            let used = try stop(s, partner: partner), sheet = MenuText.stop(used.plan, .en)
            #expect(used.plan.action == .sigterm && used.plan.effect.contains(words) && !used.plan.effect.contains("Nothing is lost") && !used.listed, "\(words): \(used.plan.effect)")
            #expect(used.plan.askFirst?.gate == "G2" && used.plan.askFirst?.reason.contains(words) == true && sheet.confirm == "Stop anyway", "\(sheet)")
            #expect(used.entry.safety == nil && used.entry.stopEffect == used.plan.effect && used.entry.orphaned, "the page says what the question says, and no label says more than that")
        }
        // A session hog does not stop, and not by way of what it runs in either.
        let host = try stop(one(under: [session]))
        #expect(host.plan.gates.first { $0.gate == "G2" }?.reason.contains("a Claude session runs under it") == true, "and no gate says that it is part of no session")
        #expect(host.plan.action == .manual && host.plan.effect.contains("a Claude session still runs under it") && MenuText.stop(host.plan, .en).confirm.isEmpty && host.entry.safety == .inUse && !host.listed, "\(host.plan.effect)")

        func use(_ facts: [String: FactValue], _ rules: [String] = []) -> OrphanUse? { OrphanUse(["orphan": .bool(true), "tree.sessions": .int(0), "tree.established": .int(0), "tree.partner": .bool(false)].merging(facts) { $1 }, rules: rules) }
        #expect(use([:]) == .nobody && use([:], ["orphan-quiet"]) == .forgotten && use(["orphan": .bool(false)]) == nil && use(["orphan": .null]) == nil, "not known to be an orphan is none")
        #expect(use(["tree.sessions": .int(2), "tree.partner": .bool(true)]) == .sessions && use(["tree.partner": .null, "tree.established": .int(1)]) == .somebody)
        for fact in ["tree.sessions", "tree.established", "tree.partner"] { #expect(use([fact: .null]) == .unknown, "\(fact): not measured is not nobody") }
        let entry = try #require(analyzer.catalog.entries["tsserver"])
        for use in [OrphanUse.forgotten, .nobody, .sessions, .somebody, .unknown] {
            for lang in Lang.allCases { for line in Format.points(entry.stopping(orphan: use, lang).effect ?? "") { #expect(line.count <= 150, "\(line.count): \(line)") } }
            #expect((entry.stopping(orphan: use, .en).strategy == .signal) == (use != .sessions) && entry.stopping(orphan: use, .en).effect?.contains("Nothing is lost") == (use == .forgotten))
        }
    }

    /// Two of a name that are stopped in two ways were one line, with the words of whichever came first.
    @Test func oneThatIsUsedAndOneThatIsNotAreTwoLines() throws {
        let (server, known) = Self.helper
        var analyzer = analyzer
        (analyzer.partner, analyzer.full) = ({ $0.contains(600) }, true)
        let shot = analyzer.analyze(scan([500, 510, 600].map { p($0, 1, server, args: known, mb: 300, ageH: 0.1) }, cpuNow: [500: 0, 510: 0, 600: 0]))
        let lines = Overview.make(shot, catalog: analyzer.catalog).groups.flatMap(\.entries).filter(\.orphaned)
        #expect(Set(lines.map { Set($0.pids) }) == [[500, 510], [600]], "\(lines.map(\.pids))")
        #expect(lines.first { $0.pids == [600] }?.stopEffect?.contains("something else is connected to it") == true && lines.first { $0.pids != [600] }?.stopEffect?.contains("nothing starts it again") == true)
    }

    /// Big, and without a parent, as every server is that a session has started: but somebody is connected to it.
    @Test func aBigServerWithAVisitorIsNotLeftBehind() throws {
        func server(_ connectionsOf: [Int32]) -> Scan { scan([p(500, 1, Self.node, args: "/w/node_modules/.bin/vite", mb: 1300)], connectionsOf: connectionsOf, cpuNow: [500: 0]) }
        let used = try look(server([500]), 500), quiet = try look(server([]), 500)
        #expect(used.finding?.rules == ["memory-heavy"] && !used.offered, "that much is in what runs already")
        #expect(quiet.finding?.rules.contains("orphan-tool") == true && quiet.offered && !quiet.sure)
    }

    /// "Holds 1.3 GB", and stopping it was to make 2.2 GB available: the first was about the process, the second about everything it had started, too.
    @Test func whatItHoldsAndWhatItGivesIsAboutTheSameProcesses() throws {
        let (server, known) = Self.helper
        var s = scan([p(500, 1, server, args: known, mb: 1300, residentMb: 10, ageH: 0.1), p(501, 500, server, mb: 1000, residentMb: 10, ageH: 0.1)], cpuNow: [500: 0, 501: 0]), analyzer = analyzer
        (s.system.compressorBytes, s.system.compressedStoredBytes) = (9 << 30, 10 << 30)
        (analyzer.partner, analyzer.full) = ({ _ in false }, true)
        let shot = analyzer.analyze(s), o = Overview.make(shot, catalog: analyzer.catalog), line = try #require(o.cleanups.first { $0.itemId.hasPrefix("proc:500:") })
        let shown = try #require(MenuCleanup.make(shot, overview: o, catalog: analyzer.catalog, lang: .en).first { $0.pids == [500] }), gain = try #require(shown.gainBytes)
        #expect(line.why == "2.2 GB" && line.bytes == 2300 << 20 && shown.bytes == line.bytes, "\(line.why)")
        #expect(gain > 1300 << 20 && gain < 2300 << 20, "nine tenths of what is compressed: \(gain >> 20) MB")
        #expect(shown.what == MenuPoint("Orphan process", "· its parent exited; nothing controls it."), "\"takes 1.3 GB\" is about the process alone, and its line says 2.2: \(shown.what)")
        // Alone it is one number, and what the rules say stays.
        s.processes[501] = nil
        let one = analyzer.analyze(s), alone = MenuCleanup.make(one, overview: Overview.make(one, catalog: analyzer.catalog), catalog: analyzer.catalog, lang: .en).first
        #expect(alone?.bytes == 1300 << 20 && alone?.what.text == "· takes 1.3 GB.", "\(alone?.what.text ?? "-")")
    }

    /// Two sessions that nobody uses, one of them started by the other, whose terminal is closed: the first was counted with the second in it, and the second once more.
    @Test func aSessionUnderAnotherCountsOnce() throws {
        let claude = "/Users/me/.local/bin/claude", began = now.addingTimeInterval(-5 * 3600)
        var s = scan([p(500, 1, claude, mb: 400), p(501, 500, Self.node, args: "/w/node_modules/.bin/vite", mb: 700), p(502, 501, claude, mb: 500)], cpuNow: [500: 0, 501: 0, 502: 0]), analyzer = analyzer
        s.sessions = Dictionary(uniqueKeysWithValues: [500, 502].map { ($0, ClaudeSession(pid: $0, sessionId: "\($0)", cwd: "/Users/me/code/web-app", busy: false, statusUpdatedAt: began, startedAt: nil, procStart: began)) })
        (analyzer.partner, analyzer.full) = ({ _ in false }, true)
        let shot = analyzer.analyze(s), lines = MenuCleanup.make(shot, overview: Overview.make(shot, catalog: analyzer.catalog), catalog: analyzer.catalog, lang: .en).filter(\.manual)
        #expect(Set(lines.map { [$0.id.split(separator: ":").last.map(String.init) ?? "", "\(($0.bytes ?? 0) >> 20)"] }) == [["500", "400"], ["502", "500"]], "\(lines.map { ($0.id, $0.bytes) })")
        #expect(lines.allSatisfy { $0.what.text.contains(Format.bytes($0.bytes ?? 0, .en)) }, "\(lines.map(\.what))")
    }

    @Test func seesWhoIsAtTheOtherEnd() throws {
        func holder(_ end: Int32) throws -> Process {
            let p = Process()
            (p.executableURL, p.arguments, p.standardInput, p.standardOutput, p.standardError) = (URL(fileURLWithPath: "/bin/sleep"), ["30"], FileHandle(fileDescriptor: end), FileHandle.nullDevice, FileHandle.nullDevice)
            try p.run()
            return p
        }
        for makes in [{ pipe($0) }, { socketpair(AF_UNIX, SOCK_STREAM, 0, $0) }] as [(UnsafeMutablePointer<Int32>) -> Int32] {
            var ends: [Int32] = [0, 0]
            #expect(makes(&ends) == 0)
            // Nobody else that this process starts meanwhile may get hold of them.
            for e in ends { _ = fcntl(e, F_SETFD, FD_CLOEXEC) }
            let p = try holder(ends[0])
            defer { p.terminate() }
            close(ends[0])
            #expect(ProcessReader.hasPartner([p.processIdentifier]) == true && ProcessReader.hasPartner([p.processIdentifier, getpid()]) != nil)
            close(ends[1])
            // A program that some other test is starting right now has a copy of it until it runs.
            let until = Date().addingTimeInterval(5)
            while ProcessReader.hasPartner([p.processIdentifier]) == true, Date() < until { usleep(20_000) }
            #expect(ProcessReader.hasPartner([p.processIdentifier]) == false, "this end has gone")
        }
        #expect(ProcessReader.hasPartner([99_999_990]) == nil && ProcessReader.hasPartner([]) == nil, "nothing to look at")
    }

    /// An editor may hold on to a server in ways that do not look like two programs with one end each.
    @Test func seesWhoeverCannotBeSeenAtFirst() throws {
        func holder(_ input: Int32, _ output: Int32? = nil) throws -> Process {
            let p = Process(), null = FileHandle.nullDevice
            (p.executableURL, p.arguments, p.standardError) = (URL(fileURLWithPath: "/bin/sleep"), ["30"], null)
            (p.standardInput, p.standardOutput) = (FileHandle(fileDescriptor: input), output.map { FileHandle(fileDescriptor: $0) } ?? null)
            try p.run()
            return p
        }
        func settles(_ pid: Int32, _ expected: Bool?) -> Bool {
            let until = Date().addingTimeInterval(5)
            while ProcessReader.hasPartner([pid]) != expected, Date() < until { usleep(20_000) }
            return ProcessReader.hasPartner([pid]) == expected
        }
        for makes in [{ pipe($0) }, { socketpair(AF_UNIX, SOCK_STREAM, 0, $0) }] as [(UnsafeMutablePointer<Int32>) -> Int32] {
            var ends: [Int32] = [0, 0]
            #expect(makes(&ends) == 0)
            for e in ends { _ = fcntl(e, F_SETFD, FD_CLOEXEC) }
            let p = try holder(ends[0], ends[1])
            defer { p.terminate() }
            close(ends[0])
            #expect(settles(p.processIdentifier, true), "it has inherited a copy of the other end, and this program still holds that end, too")
            close(ends[1])
            #expect(settles(p.processIdentifier, false), "it talks to itself, as every `node` does")
        }
        let dir = NSTemporaryDirectory() + "hog-ends-\(getpid())"
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: dir) }
        #expect(mkfifo(dir + "/in", 0o600) == 0)
        let fifo = open(dir + "/in", O_RDWR | O_CLOEXEC)
        var (terminal, inside): (Int32, Int32) = (0, 0)
        #expect(fifo >= 0 && openpty(&terminal, &inside, nil, nil, nil) == 0)
        for e in [terminal, inside] { _ = fcntl(e, F_SETFD, FD_CLOEXEC) }
        defer { for e in [fifo, terminal, inside] { close(e) } }
        for (end, what) in [(fifo, "a named pipe: whoever knows its name may open it"), (inside, "a terminal")] {
            let p = try holder(end)
            defer { p.terminate() }
            #expect(settles(p.processIdentifier, nil), "\(what)")
        }
        // Nobody is there at the moment, and somebody may come.
        for code in ["IO::Socket::INET->new(LocalAddr => '127.0.0.1', Listen => 1)", "IO::Socket::UNIX->new(Local => '\(dir)/s', Listen => 1)"] {
            let p = try Child("/usr/bin/perl", ["-MIO::Socket", "-e", "my $s = \(code) or die; sleep 30"])
            #expect(settles(p.pid, true), "it listens: \(code)")
        }
    }

    /// VS Code that was opened from the Dock works in `/`, and so does everything it starts: measured on a real machine, where the one thing that may be offered was never found.
    @Test func whatVSCodeStartsWorksInTheRoot() throws {
        let (server, known) = Self.helper
        func inRoot(_ pid: Int32, _ ppid: Int32, _ exe: String, _ args: String) -> RawProcess { var r = p(pid, ppid, exe, args: args, mb: 900); r.cwd = "/"; return r }
        let left = try look(scan([inRoot(500, 1, server, known)], cpuNow: [500: 0]), 500)
        #expect(left.item.facts["orphan"] == .bool(true) && left.finding?.rules == ["orphan-quiet"] && left.sure, "\(left.finding?.rules ?? [])")
        let open = try look(scan([p(400, 1, "/Applications/Visual Studio Code.app/Contents/MacOS/Code"), inRoot(500, 400, server, known)], cpuNow: [500: 0]), 500)
        #expect(open.item.facts["orphan"] == .bool(false) && !open.offered, "its window is open")
        let daemon = try look(scan([inRoot(500, 1, Self.node, "/w/server.js")], cpuNow: [500: 0]), 500)
        #expect(daemon.item.facts["orphan"] == .bool(false), "anything else that works there is a daemon, and was meant to have no parent")
        var s = scan([inRoot(500, 1, server, known)], cpuNow: [500: 0])
        s.launchd = nil
        #expect(try look(s, 500).item.facts["orphan"] == .null, "nobody could say whether launchd keeps it")
    }

    /// What it did hours ago does not matter: a language server that has worked for six minutes and lost its window is left behind like any other. And what keeps the machine at work without anybody who
    /// asked for it is worth a line, though not a button.
    @Test func whatCountsIsWhatItDoesNow() throws {
        let (server, known) = Self.helper
        let worked = try look(scan([p(500, 1, server, args: known, mb: 900, ageH: 8, cpuSec: 360)], cpuNow: [500: 0]), 500)
        #expect(worked.finding?.rules == ["orphan-quiet"] && worked.sure && worked.bytes == 900 << 20)
        let next = try look(scan([p(500, 1, Self.node, args: "/w/node_modules/.bin/vite", mb: 950, ageH: 10, cpuSec: 600)], cpuNow: [500: 0]), 500)
        #expect(next.finding?.rules == ["orphan-tool"] && !next.sure)
        for (share, why) in [(0.2, "2.5 % CPU"), (0.79, "9.9 % CPU")] {
            let s = scan([p(500, 1, "/Users/me/code/web-app/bin/job", mb: 40, ageH: 20, cpuSec: 20 * 3600 * share)], cpuNow: [500: share * 100])
            let l = try look(s, 500), line = Overview.make(analyzer.analyze(s), catalog: analyzer.catalog).cleanups.first
            #expect(l.finding?.rules == ["orphan-busy"] && l.offered && !l.sure && line?.why == why && line?.whyKind == .heavy, "\(line?.why ?? "-")")
            #expect(l.finding?.reason.contains("20 hours") == true && l.finding?.reason.contains(String(why.dropLast(4)) + " of the machine's CPU on average") == true, "\(l.finding?.reason ?? "-")")
        }
        // Hard work that is over: what is left lies still, and nothing may say that it "keeps working", least of all next to a button.
        let idle = try look(scan([p(500, 1, server, args: known, mb: 900, ageH: 8, cpuSec: 3600)], cpuNow: [500: 0]), 500)
        #expect(idle.finding?.rules == ["orphan-quiet"] && idle.sure, "\(idle.finding?.rules ?? [])")
        let trained = try look(scan([p(500, 1, "/Users/me/code/web-app/bin/job", mb: 400, ageH: 24, cpuSec: 10_800)], cpuNow: [500: 0]), 500)
        #expect(trained.finding?.rules == ["orphan-unknown"], "\(trained.finding?.rules ?? [])")
        let built = try look(scan([p(500, 1, Self.node, args: "/w/node_modules/.bin/vite", mb: 950, ageH: 10, cpuSec: 3900)], cpuNow: [500: 0]), 500)
        #expect(built.finding?.rules == ["orphan-tool"], "\(built.finding?.rules ?? [])")
        #expect(try look(scan([p(500, 1, server, args: known, mb: 900, ageH: 8, cpuSec: 3600)], cpuNow: [500: 40]), 500).finding == nil, "a language server at work has somebody who gives it work")
        #expect(try look(scan([p(500, 1, "/Users/me/code/web-app/bin/job", mb: 400, ageH: 24, cpuSec: 10_800)]), 500).finding == nil, "only the average is known: neither that it works nor that it rests")
        #expect(try look(scan([p(500, 1, "/Users/me/code/web-app/bin/job", mb: 40, ageH: 20, cpuSec: 20 * 3600)], connectionsOf: [500], cpuNow: [500: 100]), 500).finding?.rules.contains("orphan-busy") != true, "somebody is connected")
    }

    static let xcode = "/Applications/Xcode.app/Contents", chrome = "/Applications/Google Chrome.app/Contents", temp = "/private/var/folders/ab/c0d1e2/T"
    static let swiftTest = xcode + "/Developer/Toolchains/XcodeDefault.xctoolchain/usr/libexec/swift/pm/swiftpm-testing-helper"

    /// At work for this many hours, with this much of a core all the time.
    func busy(_ exe: String, in cwd: String, hours: Double = 5, core: Double = 0.3, parent: Int32 = 1, mb: Int64 = 176) -> RawProcess {
        var r = p(500, parent, exe, mb: mb, ageH: hours, cpuSec: hours * 3600 * core)
        r.cwd = cwd
        return r
    }

    /// Measured on 2027-01-01: a test of a copy in /private/tmp hung, whoever had started it was gone, and it kept more than one core busy for 16 hours. hog said that it was a part of Xcode, whose
    /// `swift` had run it, and that it was no orphan.
    @Test func aTestThatHangsInATemporaryFolderIsLeftBehind() throws {
        let hung = busy(Self.swiftTest, in: "/private/tmp/check/modules/web-kit", hours: 57_543 / 3600, core: 1.131), open = p(400, 1, Self.xcode + "/MacOS/Xcode", mb: 2000)
        for others in [[], [open]] {
            let s = scan([hung] + others, cpuNow: [500: 114.9, 400: 1]), l = try look(s, 500), shot = analyzer.analyze(s)
            #expect(l.item.facts["orphan"] == .bool(true) && l.item.ownerId.value == nil && shot.processes.first { $0.pid == 500 }?.orphan.value == true, "whether Xcode is open or not")
            #expect(Set(l.finding?.rules ?? []) == ["orphan-busy", "cpu-heavy"] && l.finding?.verdict == .watch && l.offered && !l.sure, "\(l.finding?.rules ?? [])")
            #expect(l.finding?.reason.contains("it may hang") == true && l.finding?.reason.contains("14 % of the machine's CPU on average") == true, "\(l.finding?.reason ?? "-")")
            let line = try #require(MenuCleanup.make(shot, overview: Overview.make(shot, catalog: analyzer.catalog), catalog: analyzer.catalog, lang: .en).first { $0.pids == [500] })
            #expect(line.tag == .orphan(count: 1) && line.unsure != nil && line.sheet == nil, "it is told about, without a button")
            #expect(shot.cpu.top.value?.contains { $0.label == "swiftpm-testing-helper" } == true, "its work does not count as Xcode's")
        }
        for lang in Lang.allCases { for line in Format.points(analyzer.rules.rules.first { $0.id == "orphan-busy" }?.reason.text(lang) ?? "") { #expect(line.count <= 180, "\(line)") } }
    }

    @Test func aTemporaryFolderIsOneWhereverItIs() throws {
        for cwd in ["/private/tmp", "/tmp/check", "/private/var/tmp/check", Self.temp, Self.temp + "/check/web-app", "/Users/me/code/web-app"] {
            for exe in [Self.swiftTest, Self.node] { #expect(try look(scan([busy(exe, in: cwd)], cpuNow: [500: 30]), 500).finding?.rules == ["orphan-busy"], "\(exe) in \(cwd)") }
        }
        for cwd in ["/", "/tmpfiles/check", "/private", "/private/var/folders/ab/c0d1e2/C/check", "/private/var/folders/ab/c0d1e2", "/private/var/db/check", "/opt/tmp/check", "/Users/other/code"] {
            let l = try look(scan([busy(Self.swiftTest, in: cwd)], cpuNow: [500: 30]), 500)
            #expect(l.item.facts["orphan"] == .bool(false) && l.finding == nil, "\(cwd)")
        }
    }

    /// Half an hour is enough where it takes nearly a whole core all the time; for less it takes an hour, as before.
    @Test func theHarderItWorksTheSooner() throws {
        func rules(_ minutes: Double, _ core: Double, now: Double? = nil) throws -> [String] {
            try look(scan([busy(Self.swiftTest, in: "/private/tmp/check", hours: minutes / 60, core: core)], cpuNow: [500: now ?? core * 100]), 500).finding?.rules.filter { $0 != "cpu-heavy" } ?? []
        }
        #expect(try rules(31, 0.85) == ["orphan-busy"] && rules(31, 4) == ["orphan-busy"] && rules(61, 0.2) == ["orphan-busy"])
        #expect(try rules(29, 4).isEmpty && rules(31, 0.75).isEmpty && rules(59, 0.2).isEmpty && rules(61, 0.05).isEmpty)
        #expect(try !rules(600, 1, now: 0).contains("orphan-busy"), "it has come to rest")
    }

    /// `nohup … &`: without a parent from the first second, and big or busy because it has just been started. That alone is no reason to speak of it, wherever it works.
    @Test func whatWasJustPutInTheBackgroundIsNotOffered() throws {
        for cwd in ["/private/tmp/check", "/Users/me/code/web-app"] {
            func line(_ exe: String, _ minutes: Double, _ core: Double, mb: Int64 = 176) throws -> (rules: [String], offered: Bool) {
                let l = try look(scan([busy(exe, in: cwd, hours: minutes / 60, core: core, mb: mb)], cpuNow: [500: core * 100]), 500)
                return (l.finding?.rules ?? [], l.offered)
            }
            for (minutes, core) in [(2, 0.95), (2, 4), (29, 0.95), (29, 4)] as [(Double, Double)] {
                let young = try line(Self.node, minutes, core)
                #expect(young.rules == ["cpu-heavy"] && !young.offered, "\(minutes) minutes in \(cwd)")
            }
            #expect(try line(Self.node, 31, 0.95).offered && line(Self.swiftTest, 31, 4).offered)
            let big = try line(Self.node, 2, 0.1, mb: 1300)
            #expect(big.rules == ["memory-heavy"] && !big.offered, "big, and as young, in \(cwd)")
            #expect(try line(Self.node, 31, 0.1, mb: 1300).offered)
            // Its window is closed: nobody will use it again, and it takes a whole core.
            var server = p(500, 1, Self.helper.exe, args: Self.helper.args, ageH: 0.1, cpuSec: 360)
            server.cwd = cwd
            let helper = try look(scan([server], cpuNow: [500: 100]), 500)
            #expect(helper.finding?.rules == ["cpu-heavy"] && helper.offered && !helper.sure, "\(cwd)")
        }
    }

    /// launchd is the parent of every app, of what apps hand over to it, and of every service. None of it is forgotten, however hard it works and wherever it does.
    @Test func whatBelongsToAnAppThatIsOpenIsNotLeftBehind() throws {
        let code = "/Applications/Visual Studio Code.app/Contents", open = [p(400, 1, Self.xcode + "/MacOS/Xcode"), p(401, 1, Self.chrome + "/MacOS/Google Chrome"), p(402, 1, code + "/MacOS/Code")]
        let helper = Self.chrome + "/Frameworks/Google Chrome Framework.framework/Versions/1/Helpers/Google Chrome Helper.app/Contents/MacOS/Google Chrome Helper"
        func none(_ r: RawProcess, job: String? = nil, _ why: String) throws {
            var s = scan(open + [r], cpuNow: [500: 30])
            if let job { s.launchd = [500: job] }
            let l = try look(s, 500)
            #expect(l.item.facts["orphan"] == .bool(false) && l.finding == nil && !l.offered, "\(why): \(l.finding?.rules ?? [])")
        }
        for cwd in [Self.temp, "/private/tmp/check", "/"] {
            try none(busy(Self.xcode + "/MacOS/Xcode", in: cwd), "Xcode itself, opened from a terminal that is closed")
            try none(busy(code + "/MacOS/Code", in: cwd), "an editor")
            try none(busy(Self.xcode + "/SharedFrameworks/Build.framework/Versions/A/Support/BuildService", in: cwd), "what Xcode builds with")
            try none(busy(helper, in: cwd), "a part of a browser that has no other parent")
            try none(busy(helper, in: cwd, parent: 401), "a part of a browser")
            try none(busy(code + "/Frameworks/Code Helper.app/Contents/MacOS/Code Helper", in: cwd), "a part of an editor")
            try none(busy(Self.xcode + "/SharedFrameworks/Source.framework/Versions/A/XPCServices/Source.xpc/Contents/MacOS/Source", in: cwd), "a service of an app")
            try none(busy("/Applications/Word.app/Contents/PlugIns/Widget.appex/Contents/MacOS/Widget", in: cwd), "a widget")
            try none(busy("/System/Library/PrivateFrameworks/Cloud.framework/cloudd", in: cwd), "macOS")
            try none(busy("/opt/homebrew/opt/redis/bin/worker", in: cwd), job: "homebrew.mxcl.worker", "a service that launchd keeps")
        }
        // In somebody's own folder it is the app itself that is never one.
        for app in [Self.xcode + "/MacOS/Xcode", code + "/MacOS/Code"] { try none(busy(app, in: "/Users/me/code/web-app"), "opened in a project") }
    }

    /// An open app answers for what it has started for itself, and for nothing else.
    @Test func whatNoOpenAppAnswersForIsLeftBehind() throws {
        let part = Self.chrome + "/Frameworks/Google Chrome Framework.framework/Versions/1/Helpers/Google Chrome Helper.app/Contents/MacOS/Google Chrome Helper", alone = busy(part, in: Self.temp)
        #expect(try look(scan([alone, p(400, 1, Self.xcode + "/MacOS/Xcode")], cpuNow: [500: 30]), 500).finding?.rules == ["orphan-busy"], "another app is open, this one is not")
        #expect(try look(scan([busy("/private/tmp/check/build/Demo.app/Contents/MacOS/Demo", in: "/private/tmp/check")], cpuNow: [500: 30]), 500).finding?.rules == ["orphan-busy"], "an app that was built and started there does not answer for itself")
        // The one thing with a button: the window of this language server is closed, and VS Code has others.
        var server = p(500, 1, Self.helper.exe, args: Self.helper.args, mb: 900)
        server.cwd = "/private/tmp/check"
        let left = try look(scan([server, p(400, 1, "/Applications/Visual Studio Code.app/Contents/MacOS/Code")], cpuNow: [500: 0]), 500)
        #expect(left.finding?.rules == ["orphan-quiet"] && left.sure)
    }

    @Test func whatIsUsedInATemporaryFolderIsNotLeftBehind() throws {
        let server = busy(Self.node, in: "/private/tmp/check", mb: 900)
        #expect(try look(scan([server], connectionsOf: [500], cpuNow: [500: 30]), 500).finding == nil, "somebody is connected")
        #expect(try look(scan([server, p(400, 20, "/bin/zsh")].map { var r = $0; if r.pid == 500 { r.ppid = 400 }; return r }, cpuNow: [500: 30]), 500).finding == nil, "its shell is there")
        let job = Ticket(id: 20, state: .running, at: 0, ram: 2, name: "test", beat: now.timeIntervalSince1970 * 1000, root: ProcessMark(pid: 500, sec: server.startSec ?? 0, usec: 0))
        #expect(try !look(scan([server], cpuNow: [500: 30], queue: [job]), 500).offered, "a job of the queue")
        var s = scan([server], cpuNow: [500: 30])
        s.launchd = nil
        #expect(try look(s, 500).item.facts["orphan"] == .null && look(s, 500).finding == nil, "nobody could say whether launchd keeps it")
    }

    /// An app has a label of launchd's, too. It may hold work that is not saved, and nobody but the person opens it again.
    @Test func anAppThatIsOpenIsNotToBeCleanedUp() throws {
        let slack = "/Applications/Slack.app/Contents/MacOS/Slack"
        var s = scan([p(700, 1, slack, mb: 900, residentMb: 9)], connectionsOf: [700], cpuNow: [700: 0.1])
        s.launchd = [700: "application.com.vendor.slack.1.2"]
        #expect(try !look(s, 700).offered, "it is connected: little of it in RAM says nothing")
        s = scan([p(700, 1, slack, mb: 900, residentMb: 9)], cpuNow: [700: 0.1])
        s.launchd = [700: "application.com.vendor.slack.1.2"]
        let l = try look(s, 700)
        #expect(l.offered && !l.sure && l.finding?.stop.strategy == .manual && l.finding?.stop.effect.contains("macOS starts it again") == false, "\(l.finding?.stop.effect ?? "-")")
        let shot = analyzer.analyze(s), stopper = Stopper(catalog: analyzer.catalog, lang: .en), (identity, item) = try stopper.resolve("700", in: shot, scan: s)
        let plan = stopper.plan(identity, item: item, snapshot: shot, scan: s)
        #expect(plan.action == .manual && plan.steps.first?.contains("⌘Q") == true)
    }

    /// The three of one evening: a test suite's database, a loop that a session started on purpose and that sleeps between two looks, and a test that ran in the queue.
    @Test func theThreeThatWereOfferedWhileSomebodyUsedThem() throws {
        let database = try look(scan([p(500, 1, "/Users/me/code/web-app/node_modules/pg/bin/postgres", mb: 26, cpuSec: 0.8)]), 500)
        #expect(database.finding == nil && database.item.catalogId.value == "postgres", "a database is started to stay, quiet or not")
        let loop = "/opt/homebrew/Frameworks/Python.framework/Versions/3.13/Resources/Python.app/Contents/MacOS/Python"
        let small = try look(scan([p(510, 1, loop, mb: 23, ageH: 25, cpuSec: 78)]), 510, wroteAgo: [510: 97_345])
        #expect(small.finding == nil && !small.offered, "it holds next to nothing, and hog does not know what it is for")
        let test = try look(scan([p(520, 1, "/usr/local/bin/hog"), p(521, 520, "/bin/bash"), p(522, 521, "/opt/homebrew/bin/deno", mb: 720, ageH: 0.05, cpuSec: 170)], cpuNow: [522: 91],
                                 queue: [Ticket(id: 520, state: .running, at: 0, ram: 2, name: "test", beat: now.timeIntervalSince1970 * 1000)]), 522)
        #expect(!test.offered && test.item.facts["queue.job"] == .bool(true), "known by whoever watches it: this ticket names no process")
    }

    /// A shell that ends leaves what it put in the background without a parent: that is how a session starts a server, not a sign that nobody wants it. Hog looks once, and a phone that sleeps or a
    /// tab that was just closed looks the same as nobody.
    @Test(arguments: [
        ("/w/node_modules/.bin/react-native start", 900, "Metro, and the phone sleeps"), ("/w/node_modules/.bin/vite --port 5173", 300, "its tab was closed a minute ago"),
        ("/opt/homebrew/bin/pnpm dev", 200, "a script that runs a server"), ("/w/node_modules/typescript/bin/tsc --watch", 700, "it waits for the next change"),
    ]) func aToolThatSomebodyMayComeBackToIsNotOffered(args: String, mb: Int64, why: String) throws {
        let l = try look(scan([p(500, 1, Self.node, args: args, mb: mb, ageH: 10)]), 500)
        #expect(l.finding?.rules == ["orphan-tool"] && l.finding?.verdict == .watch && l.offered && !l.sure, "\(why)")
        #expect(l.finding?.reason.contains("may still need it") == true && l.finding?.reason.contains("10 hours") == true)
        #expect(try look(scan([p(500, 1, Self.node, args: args, mb: mb, ageH: 10)], cpuNow: [500: 140]), 500).finding?.rules.contains("orphan-tool") != true, "at work")
    }

    /// Something that hog has no entry for may be somebody's work that happens to be quiet: it is shown, and that it may be forgotten is as far as hog goes.
    @Test func whatHogDoesNotKnowIsNeverCalledForgotten() throws {
        let server = "/Users/me/code/web-app/bin/server"
        let big = try look(scan([p(500, 1, server, mb: 700, cpuSec: 2)]), 500)
        #expect(big.finding?.rules == ["orphan-unknown"] && big.finding?.verdict == .watch && big.offered && !big.sure)
        #expect(big.finding?.reason.contains("does not know what it is") == true && big.finding?.reason.contains("5 hours") == true, "\(big.finding?.reason ?? "-")")
        #expect(try look(scan([p(500, 1, server, mb: 40, cpuSec: 2)]), 500).finding == nil, "too small to speak of")
        #expect(try look(scan([p(500, 1, server, mb: 700, cpuSec: 2)]), 500, wroteAgo: [500: 60]).finding == nil)
        // Small itself, and what it has started is not: the line is there, with all of it.
        let wrapper = try look(scan([p(500, 1, "/opt/homebrew/bin/uv", mb: 20, ageH: 50), p(501, 500, "/opt/homebrew/bin/python3", mb: 3000, ageH: 50)]), 500)
        #expect(wrapper.finding?.rules == ["orphan-unknown"] && wrapper.offered && wrapper.bytes == 3020 << 20)
        // A database that is big and idle is told about, too.
        #expect(try look(scan([p(500, 1, "/opt/homebrew/bin/postgres", mb: 900, ageH: 200)]), 500).finding?.rules == ["orphan-tool"])
        #expect(try look(scan([p(500, 1, "/opt/homebrew/bin/tmux", mb: 900, ageH: 200)]), 500).finding == nil, "somebody's terminals")
        #expect(try look(scan([p(500, 1, "/bin/bash", args: "loop.sh", mb: 2, ageH: 20)]), 500).finding == nil, "a loop somebody started")
    }

    /// Names that only look like it.
    @Test func aToolIsKnownByItsOwnFolderNotByAWord() {
        func id(_ args: String) -> String? { analyzer.catalog.match(MatchSubject(exeName: "node", args: "node " + args)) }
        for other in ["/w/invite-service/server.js", "/w/node_modules/.bin/vitest --watch", "/w/node_modules/vitest/vitest.mjs", "/w/metro-map/worker.js", "/w/src/metro.js", "/w/server.js --mode=vite"] {
            #expect(id(other) == nil, "\(other)")
        }
        for vite in ["/w/node_modules/.bin/vite", "/w/node_modules/.bin/vite --port 1", "node_modules/vite/bin/vite.js", "/w/node_modules/.pnpm/vite@5/node_modules/vite/bin/vite.js dev"] { #expect(id(vite) == "vite-dev", "\(vite)") }
        for metro in ["/w/node_modules/.bin/react-native start", "/w/node_modules/react-native/cli.js start --port 8081", "/w/node_modules/.bin/expo start", "/w/node_modules/expo/bin/cli start", "/w/node_modules/metro/src/cli.js serve",
                      "/w/node_modules/.bin/metro serve"] { #expect(id(metro) == "metro", "\(metro)") }
    }

    /// 900 watches 901, which runs a test (902); 903 lost its parent on the way and stayed in the group, with a child of its own.
    func job(began: Double = 5) -> [RawProcess] {
        [p(900, 20, "/usr/local/bin/hog", mb: 8), p(901, 900, "/bin/bash", ageH: began), p(902, 901, "/opt/homebrew/bin/deno", mb: 2000, ageH: 1, cpuSec: 3500, group: 901),
         p(903, 1, "/opt/homebrew/bin/node", mb: 300, group: 901), p(904, 903, "/opt/homebrew/bin/node", mb: 300, residentMb: 5, group: 904)]
    }

    func ticket(_ state: Ticket.State = .running, began: Double = 5, beat: Double? = nil) -> Ticket {
        let nowMs = now.timeIntervalSince1970 * 1000
        return Ticket(id: 900, state: state, at: nowMs, ram: 2, name: "deno test", beat: beat ?? nowMs, root: ProcessMark(pid: 901, sec: Int64(now.timeIntervalSince1970 - began * 3600), usec: 0))
    }

    @Test func whatAJobRunsIsNeverLeftBehind() throws {
        let busy: [Int32: Double] = [902: 95]
        for (pid, why) in [(Int32(902), "the test itself"), (903, "its parent is gone, its group is not"), (904, "under that one")] as [(Int32, String)] {
            let l = try look(scan(job(), cpuNow: busy, queue: [ticket()]), pid)
            #expect(!l.offered && l.item.facts["queue.job"] == .bool(true) && l.finding?.verdict != .mayStop, "\(why)")
            #expect(l.item.protection.value?.rules.contains("protect-queue-job") == true && l.item.protection.value?.level == .soft, "\(why): stopping it asks first")
        }
        #expect(Analyzer.jobPids(scan(job(), queue: [ticket()]), [900: [901], 901: [902], 903: [904]]) == [20, 900, 901, 902, 903, 904], "20 started all of it")
        #expect(try look(scan(job(), cpuNow: busy, queue: [ticket(began: 9, beat: 0)]), 903).offered, "another process has its PID by now")
        #expect(try look(scan(job(began: 9), queue: [ticket(began: 9, beat: 0)]), 903).offered == false, "known by when it began, though its watcher has not written for long")
        let blind = try look(scan(job(), cpuNow: busy, queue: nil), 903)
        #expect(!blind.offered && blind.item.protection.value?.rules.contains("protect-queue-job") == true, "nobody could read the queue: as if it were one")
    }

    /// Whoever stops a script stops the job that it waits for, and whoever closes a session everything that session has going.
    @Test func whatAJobRunsOrWaitsInIsInUseAsWell() throws {
        for state in [Ticket.State.waiting, .running] {
            let script = [p(600, 1, Self.node, args: "/opt/homebrew/bin/pnpm test", mb: 300), p(900, 600, "/usr/local/bin/hog", mb: 8), p(901, 900, "/bin/bash", ageH: 5)]
            #expect(try look(scan(script, queue: []), 600).offered && !look(scan(script, queue: [ticket(state)]), 600).offered, "\(state)")
        }
        let claude = "/Users/me/.vscode/extensions/anthropic.claude-code/resources/native-binary/claude"
        func session(_ under: [RawProcess], queue: [Ticket] = []) throws -> Finding? {
            var s = scan([p(300, 1, claude, mb: 300)] + under, queue: queue)
            s.sessions = [300: ClaudeSession(pid: 300, sessionId: "s", cwd: "/Users/me/code/web-app", busy: false, statusUpdatedAt: now.addingTimeInterval(-10_800), startedAt: nil,
                                             procStart: now.addingTimeInterval(-5 * 3600))]
            let shot = analyzer.analyze(s)
            return shot.findings.first { $0.itemId == "claude:300" }
        }
        #expect(try session([])?.verdict == .mayStop, "three hours without a word, and nothing under it")
        #expect(try session([p(301, 300, "/bin/zsh", args: "-c source /Users/me/.claude/shell-snapshots/snapshot-zsh-1.sh && ./watch.sh")]) == nil, "it waits for something that runs in the background")
        #expect(try session([p(302, 300, "/bin/zsh"), p(900, 302, "/usr/local/bin/hog"), p(901, 900, "/bin/bash", ageH: 5)], queue: [ticket(.waiting)]) == nil)
        #expect(try session([p(303, 300, Self.node, args: "/w/mcp-server.js")])?.verdict == .mayStop, "a helper it always has is no work")
    }

    @Test func untouchedMeansOldAndStill() throws {
        func rules(_ q: RawProcess, cpuNow: Double?) throws -> [String] {
            try look(scan([q], cpuNow: cpuNow.map { [q.pid: $0] } ?? [:]), q.pid).finding?.rules ?? []
        }
        let tool = "/opt/homebrew/bin/tool"
        #expect(try rules(p(600, 20, tool, mb: 900, residentMb: 9), cpuNow: 0.2) == ["dormant-large"])
        #expect(try rules(p(600, 20, tool, mb: 900, residentMb: 9, ageH: 0.2), cpuNow: 0.2).isEmpty, "just started: most of what draws has little in RAM")
        #expect(try rules(p(600, 20, tool, mb: 900, residentMb: 9), cpuNow: 15).isEmpty, "at work")
        #expect(try rules(p(600, 20, tool, mb: 900, residentMb: 9), cpuNow: nil).isEmpty, "not measured")
    }

    @Test func bigOrBusyIsNoReasonByItself() {
        func offered(_ rules: [String], _ facts: [String: FactValue] = [:], _ level: ProtectionLevel? = nil, _ strategy: StopStrategy = .signal) -> Bool {
            let item = Item(id: "a", kind: .process, label: "tool", pids: [1], protection: level.map { Protection(level: $0, rules: ["protect"]) }, facts: facts)
            return Overview.isLeftBehind(Finding(itemId: "a", verdict: .watch, confidence: .low, rules: rules, reason: "r", evidence: [:], unmeasured: [],
                                                 stop: StopAdvice(strategy: strategy, respawns: nil, effect: "e")), item)
        }
        #expect(!offered(["memory-heavy"]) && !offered(["cpu-heavy"]) && !offered(["cpu-heavy", "memory-heavy"]))
        #expect(offered(["memory-heavy"], ["orphan": .bool(true), "age_s": .int(1800)]) && !offered(["memory-heavy"], ["orphan": .bool(true), "age_s": .int(1799)]) && !offered(["memory-heavy"], ["orphan": .bool(true)]), "and nobody knows how old it is")
        #expect(offered(["memory-heavy"], ["orphan": .bool(true), "catalog.family": .string("language-server")]) && offered(["dormant-large", "memory-heavy"]), "nobody left, or untouched for long")
        let stuck: [String: FactValue] = ["age_s": .int(7200), "cpu.avg_pct": .double(96)]
        #expect(offered(["cpu-heavy"], stuck) && !offered(["memory-heavy"], stuck))
        #expect(!offered(["cpu-heavy"], stuck.merging(["owner.busy": .bool(true)]) { $1 }), "the session it belongs to is at work")
        #expect(!offered(["cpu-heavy"], stuck.merging(["age_s": .int(600)]) { $1 }) && !offered(["cpu-heavy"], stuck.merging(["cpu.avg_pct": .double(20)]) { $1 }))
        #expect(!offered(["dormant-large"], [:], .hard), "macOS's own: hog would refuse")
        #expect(offered(["dormant-large"], [:], .hard, .manual) && offered(["dormant-large"], [:], .soft), "a person closes it, or is asked")
        #expect(!offered(["dormant-large"], ["queue.job": .bool(true)]))
    }

    @Test func aScanLeavesTheQueueAsItIs() throws {
        let dir = NSTemporaryDirectory() + "hog-peek-\(UUID().uuidString)", store = TicketStore(directory: dir)
        defer { chmod(dir, 0o700); try? FileManager.default.removeItem(atPath: dir) }
        #expect(store.peek() == [], "never used")
        #expect(store.prepare())
        // Nobody has this PID: `all()` clears such a ticket away.
        #expect(store.save(Ticket(id: 99_999_990, state: .running, at: 0, ram: 1, name: "gone")))
        try Data("{".utf8).write(to: URL(fileURLWithPath: dir + "/77.json"))
        #expect(store.peek()?.map(\.id) == [99_999_990] && store.peek()?.count == 1, "looked at twice, still there")
        // Somebody is there and says something hog does not understand: that is not the same as nobody.
        try Data(#"{"id":\#(getpid()),"state":"resting"}"#.utf8).write(to: URL(fileURLWithPath: dir + "/\(getpid()).json"))
        #expect(store.peek() == nil)
        unlink(dir + "/\(getpid()).json")
        #expect(store.all().isEmpty && store.peek() == [])
        chmod(dir, 0)
        #expect(store.peek() == nil, "there, and cannot be read")
    }

    @Test func readsTheGroupAndTheWorkOfFinishedChildren() throws {
        let before = ProcessReader.read(getpid(), includeArgs: false)
        #expect(before.pgid == getpgrp())
        #expect(Command.run("/bin/sh", ["-c", "i=0; while [ $i -lt 60000 ]; do i=$((i+1)); done"], timeout: 60)?.status == 0)
        let after = ProcessReader.read(getpid(), includeArgs: false)
        #expect(try #require(after.childCpuNs) > (try #require(before.childCpuNs)) + 5_000_000, "the loop took more than five milliseconds")
    }

    @Test func seesWhenAnOpenFileWasLastWrittenTo() throws {
        let file = NSTemporaryDirectory() + "hog-write-\(UUID().uuidString)"
        defer { try? FileManager.default.removeItem(atPath: file) }
        try Data("x".utf8).write(to: URL(fileURLWithPath: file))
        let old = Date(timeIntervalSince1970: 1_700_000_000)
        try FileManager.default.setAttributes([.modificationDate: old], ofItemAtPath: file)
        // A process of its own: this one has many files open. `sleep` inherits the file as its standard output.
        func holder(_ handle: FileHandle) throws -> Process {
            let p = Process()
            (p.executableURL, p.arguments, p.standardOutput, p.standardInput, p.standardError) = (URL(fileURLWithPath: "/bin/sleep"), ["30"], handle, FileHandle.nullDevice, FileHandle.nullDevice)
            try p.run()
            return p
        }
        let writer = try holder(#require(FileHandle(forWritingAtPath: file))), reader = try holder(#require(FileHandle(forReadingAtPath: file)))
        defer { writer.terminate(); reader.terminate() }
        #expect(ProcessReader.lastWrite([writer.processIdentifier]) == old && ProcessReader.lastWrite([reader.processIdentifier]) == nil, "only what it can write to")
        #expect(ProcessReader.lastWrite([reader.processIdentifier, writer.processIdentifier]) == old && ProcessReader.lastWrite([]) == nil)
    }
}

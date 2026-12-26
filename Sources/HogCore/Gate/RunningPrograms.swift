import Darwin
import Foundation

/// What runs on this machine right now, and whose it is. `Everybody` knows what other people's lines look like on most machines, not what else is in them: a session carries the path of every folder it may use, so
/// `pkill -f "tran|check.py"`, meant for one script, stopped all five sessions of a machine. Each had a folder called `tran-…` open. Asks nobody but the kernel.
struct RunningPrograms: Sendable {
    struct Process: Sendable, Equatable {
        var pid: Int32, ppid: Int32, path: String, argv: [String]
        /// `kill -- -<number>` takes all of a group.
        var group: Int32 = 0
        /// Another user's: nothing here can stop it, but it may stand between two of ours. A shell in a terminal has `login` above it, and that is root's.
        var isForeign = false
        var name: String { ShellText.base(path) }
    }
    enum Owner: Equatable, Sendable { case session(Int32), person, hog, nobody }

    private let all: [Process], byPid: [Int32: Process], under: [Int32: [Int32]]
    /// The session that asks.
    private let mine: Int32?
    /// Who has started it, as far as it carries that with it (`SessionBook.starter`). `nil` = it does not say.
    private let startedBy: @Sendable (Int32) -> Owner?

    /// `me`: the process that asks; the first session above it is its own.
    init(_ all: [Process], me: Int32, startedBy: @escaping @Sendable (Int32) -> Owner? = { _ in nil }) {
        (self.all, self.startedBy) = (all, startedBy)
        byPid = Dictionary(all.map { ($0.pid, $0) }) { a, _ in a }
        under = Dictionary(grouping: all.map(\.pid)) { [byPid] in byPid[$0]?.ppid ?? 0 }
        mine = Self.line(from: me, byPid).first(where: Self.isSession)?.pid
    }

    static func now(me: Int32 = getpid()) -> RunningPrograms {
        let user = getuid(), all = ProcessReader.allPids().compactMap { pid -> Process? in
            guard pid > 1, let b = ProcessReader.bsdInfo(pid) ?? ProcessReader.kinfoProc(pid), let path = ProcessReader.pidPath(pid) else { return nil }
            let isForeign = b.uid != user
            return Process(pid: pid, ppid: b.ppid, path: path, argv: isForeign ? [] : ProcessReader.procArgs2(pid)?.argv ?? [], group: b.pgid, isForeign: isForeign)
        }
        let book = SessionBook.read(), sessions = Set(all.filter(isSession).map(\.pid))
        return RunningPrograms(all, me: me) { book.starter(of: $0, among: sessions) }
    }

    /// Itself and those above it, up to the one that started with the machine.
    private static func line(from pid: Int32, _ byPid: [Int32: Process]) -> [Process] {
        var out: [Process] = [], at = pid
        while out.count < 64, let p = byPid[at] { out.append(p); at = p.ppid }
        return out
    }

    private static func isSession(_ p: Process) -> Bool { Keeper.isClaude(p.path, argv: p.argv.isEmpty ? nil : p.argv) }
    private static func isHog(_ p: Process) -> Bool { p.path.hasSuffix("/Hog.app/Contents/MacOS/hog") || p.path.hasSuffix("/Hog.app/Contents/MacOS/HogBar") }
    /// The app it is part of, `/Applications/X.app`. An app has programs in apps of their own inside.
    private static func app(_ path: String) -> Substring? { ProcessTree.isInstalledApp(path) ? path.range(of: ".app/").map { path[..<$0.upperBound] } : nil }

    /// Whose it is. The first session or app above it says so.
    func owner(_ pid: Int32) -> Owner {
        let line = Self.line(from: pid, byPid)
        var n = 0
        while n < line.count {
            defer { n += 1 }
            let p = line[n]
            if Self.isSession(p) { return .session(p.pid) }
            if Self.isHog(p) {
                // It stands above the commands it runs and is not what they are part of. The one that watches a shell from outside goes with that shell.
                if p.name == "HogBar" || p.argv.dropFirst().first == "keeper" { return .hog }
                if let k = p.argv.firstIndex(of: "--for"), k + 1 < p.argv.count, let shell = p.argv[k + 1].split(separator: ".").first.flatMap({ Int32($0) }), shell != pid { return owner(shell) }
            } else if let app = Self.app(p.path) {
                // How it was started is said by the app itself, not by its helpers.
                while n + 1 < line.count, Self.app(line[n + 1].path) == app { n += 1 }
                // The person has opened it when only macOS stands above it. One that a program has started belongs to whom that program does, and a browser without a window is nobody's app.
                if line[n].ppid == 1, !line[n].argv.contains(where: { $0.hasPrefix("--headless") }) { return .person }
            } else if p.ppid == 1, ["/System/", "/Library/", "/usr/libexec/", "/usr/sbin/"].contains(where: p.path.hasPrefix) { return .person }
        }
        // What has lost its parent still knows who started it. A shell does not say so, macOS hides that of its own programs, but what it runs has heard it from there. When nobody says, it may well be the caller's own, left in the
        // background.
        // Asked once each: `lazy.compactMap` asks again for the one it has found, and one that has ended in between is a trap there.
        for p in line.map(\.pid) + below(pid) { if let whose = startedBy(p) { return whose } }
        return .nobody
    }

    private func below(_ pid: Int32) -> [Int32] {
        var out: [Int32] = [], open = under[pid] ?? []
        while let next = open.popLast(), out.count < 64 { out.append(next); open += under[next] ?? [] }
        return out
    }

    /// Would somebody else miss it? A session is somebody's in any case, the one that asks as well, except one that it has started itself.
    func isOthers(_ pid: Int32) -> Bool {
        switch owner(pid) {
        case .session(let s): !isUnderMine(s) && (s != mine || s == pid)
        case .person, .hog: true
        case .nobody: false
        }
    }

    /// A session that this one has started, or one that such a session has.
    private func isUnderMine(_ session: Int32) -> Bool { mine != nil && Self.line(from: session, byPid).dropFirst().contains { $0.pid == mine } }

    func isSession(_ pid: Int32) -> Bool { byPid[pid].map(Self.isSession) ?? false }

    /// As `pkill` sees them: the name, and with `-f` all of the line.
    var others: [Everybody.Program] {
        all.filter { !$0.isForeign && isOthers($0.pid) }.map {
            // A line may go by ports a hundred times.
            let its = Once { [pid = $0.pid] in ProcessReader.opened(pid) }
            return Everybody.Program(name: $0.name, line: $0.argv.isEmpty ? $0.path : $0.argv.joined(separator: " "), isHog: Self.isHog($0), parent: $0.ppid, group: $0.group) { its.answer }
        }
    }

    /// The first session above this one.
    static func session(above pid: Int32) -> Int32? {
        var at = pid
        for _ in 0..<32 {
            guard at > 1, let path = ProcessReader.pidPath(at), let b = ProcessReader.bsdInfo(at) ?? ProcessReader.kinfoProc(at) else { return nil }
            if Keeper.isClaude(path, argv: ProcessReader.procArgs2(at)?.argv) { return at }
            at = b.ppid
        }
        return nil
    }
}

/// The answer to a question, asked when somebody first wants it. For one thread.
final class Once<Answer>: @unchecked Sendable {
    private let ask: () -> Answer
    private(set) lazy var answer = ask()
    init(_ ask: @escaping () -> Answer) { self.ask = ask }
}

/// Which sessions are open. Claude Code writes a file for each, with its number, its id and its name. When its window is loaded again a session gets another number and keeps its id, and everything it has ever started carries
/// that id: so what is left of a server still says whose it is. None of it is documented: what cannot be read is not known.
struct SessionBook: Sendable {
    struct Session: Decodable, Sendable { var pid: Int32, sessionId: String, name: String? }
    private let byId: [String: [Session]], byPid: [Int32: Session]

    init(_ sessions: [Session]) {
        byId = Dictionary(grouping: sessions, by: \.sessionId)
        byPid = Dictionary(sessions.map { ($0.pid, $0) }) { a, _ in a }
    }

    static func read(_ folder: String = (ProcessInfo.processInfo.environment["CLAUDE_CONFIG_DIR"] ?? NSHomeDirectory() + "/.claude") + "/sessions") -> SessionBook {
        let files = ((try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? []).filter { $0.hasSuffix(".json") }.prefix(200)
        return SessionBook(files.compactMap { file in FileManager.default.contents(atPath: folder + "/" + file).flatMap { try? JSONDecoder().decode(Session.self, from: $0) } })
    }

    func name(_ pid: Int32) -> String? { byPid[pid]?.name.flatMap { $0.isEmpty ? nil : $0 } }

    /// `open`: the sessions that run. One that is gone has left it to nobody; what no session has started is the person's.
    func starter(of pid: Int32, among open: Set<Int32>) -> RunningPrograms.Owner? {
        guard let said = ProcessReader.settings(["CLAUDE_CODE_SESSION_ID", "CLAUDE_PID"], pid) else { return nil }
        return starter(id: said["CLAUDE_CODE_SESSION_ID"], number: said["CLAUDE_PID"], among: open)
    }

    func starter(id: String?, number: String?, among open: Set<Int32>) -> RunningPrograms.Owner {
        // A file may have been left behind by the number it had before.
        if let known = id.flatMap({ byId[$0] })?.first(where: { open.contains($0.pid) }) { return .session(known.pid) }
        if let number = number.flatMap({ Int32($0) }), open.contains(number) { return .session(number) }
        return id == nil && number == nil ? .person : .nobody
    }
}

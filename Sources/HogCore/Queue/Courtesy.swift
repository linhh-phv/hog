import Darwin
import Foundation

/// While somebody is at the machine (`QueuePolicy.busyHours`), what sessions run that work on their own (`QueuePolicy.unattended`) stands behind everybody else's commands. In the line that is a matter
/// of `Ticket.rank` alone, so every tool that reads the tickets sees the same order; and nothing that runs is paused or stopped for it.
public struct Courtesy: Sendable, Equatable {
    /// Added to the rank its caller asked for: behind all others, and among themselves in the same order as before.
    static let behind = 3
    /// So long the first of them lets others go before it. Then it has its own rank again, and the next one waits as long: where others come all the time one of theirs gets in now and then.
    static let turnMs = 600_000.0
    /// Nobody of them has asked for so long: whoever comes now is not in their place any more, but the first of a new line.
    static let forgetMs = 300_000.0

    /// The place at the head of those that stand behind, whoever has it: since when nobody has got in from there, and when somebody last stood there. All of them share it (`TicketStore.courtesy`).
    /// One clock for each would not do: a sub-agent's command gives up after nine minutes and asks again, and would never have waited for ten.
    struct Head: Sendable, Equatable { var since: Double, beat: Double }

    private(set) var isFirst = false
    /// It has let others go before it for long enough, and keeps its own rank from now on.
    private(set) var isDue = false

    init() {}

    /// The rank to stand in line with now. `isBehind`: such a session asked for it, and somebody is at the machine.
    mutating func rank(_ asked: Int, me: Int32, isBehind: Bool, among tickets: [Ticket], head: inout Head?, now: Double) -> Int {
        guard isBehind else { self = Courtesy(); return asked }
        guard !isDue else { return asked }
        // Its own ticket is as old as its last look: after the machine slept it seems to be asleep still.
        isFirst = Admission.waiting(tickets).first { $0.rank >= Self.behind && ($0.id == me || !$0.isAsleep(now: now)) }?.id == me
        guard isFirst else { return asked + Self.behind }
        let since = head.flatMap { h in (0..<Self.forgetMs).contains(now - h.beat) && h.since <= now ? h.since : nil } ?? now
        isDue = now - since >= Self.turnMs
        head = Head(since: isDue ? now : since, beat: now)
        return isDue ? asked : asked + Self.behind
    }

    /// It has got in. When it was the first of them, the next one waits from here on.
    func entered(_ head: inout Head?, now: Double) { if isFirst, !isDue { head = Head(since: now, beat: now) } }

    // MARK: whose command it is

    /// The rank that a command of this process starts out with.
    public static func rank(_ asked: Int, _ policy: QueuePolicy, at now: Date, _ environment: [String: String]) -> Int {
        policy.mode(at: now).limits.othersFirst && policy.isUnattended(folders(of: getpid(), environment)) ? asked + behind : asked
    }

    /// The folders of the Claude sessions that `pid` works for: those among the processes above it; when they are gone (`nohup … &`) the one its environment names, and at last the folder it is in
    /// itself. Empty for what a person typed. Asks nobody but the kernel.
    static func folders(of pid: Int32, _ environment: [String: String]) -> [String] {
        var found: [String] = [], at = pid
        for _ in 0..<64 where at > 1 {
            if let folder = sessionFolder(at) { found.append(folder) }
            guard let b = ProcessReader.bsdInfo(at) ?? ProcessReader.kinfoProc(at) else { break }
            at = b.ppid
        }
        if found.isEmpty, let named = environment["CLAUDE_PID"].flatMap(Int32.init), let folder = sessionFolder(named) { found = [folder] }
        if found.isEmpty, environment["CLAUDECODE"] != nil, let folder = ProcessReader.cwd(pid) { found = [folder] }
        return found
    }

    /// `nil` when `pid` is not a session. Its working directory stays where the session was opened, wherever its commands go.
    private static func sessionFolder(_ pid: Int32) -> String? {
        guard let path = ProcessReader.pidPath(pid), Keeper.isClaude(path), Keeper.isClaude(path, argv: ProcessReader.procArgs2(pid)?.argv) else { return nil }
        return ProcessReader.cwd(pid)
    }
}

extension QueuePolicy {
    /// Is one of these folders, or a folder it is in, named in `unattended`?
    func isUnattended(_ folders: [String]) -> Bool {
        let named = unattended.compactMap(Self.real)
        return !named.isEmpty && folders.compactMap(Self.real).contains { f in named.contains { f == $0 || f.hasPrefix($0 == "/" ? $0 : $0 + "/") } }
    }

    /// With links resolved, as the kernel tells the folder of a process. `nil` when it is no path at all.
    private static func real(_ path: String) -> String? {
        let path = (path as NSString).expandingTildeInPath
        guard path.hasPrefix("/") else { return nil }
        guard let found = realpath(path, nil) else { return path.count > 1 && path.hasSuffix("/") ? String(path.dropLast()) : path }
        defer { free(found) }
        return String(cString: found)
    }
}

extension TicketStore {
    /// Two numbers in a small file next to the tickets. What cannot be read is as good as nothing: then the line of those that stand behind begins now.
    private var courtesyFile: String { directory + "/behind" }

    func courtesy() -> Courtesy.Head? {
        guard let data = FileManager.default.contents(atPath: courtesyFile), data.count < 100 else { return nil }
        let n = String(decoding: data, as: UTF8.self).split(whereSeparator: \.isWhitespace).compactMap { Double($0) }
        return n.count == 2 && n.allSatisfy(\.isFinite) ? .init(since: n[0], beat: n[1]) : nil
    }

    /// Reads it, and writes it when `body` has changed it. Nobody else has anything to do with it.
    @discardableResult
    func courtesy<T>(_ isBehind: Bool, _ body: (inout Courtesy.Head?) -> T) -> T {
        var head = isBehind ? courtesy() : nil
        let before = head, result = body(&head)
        if let head, head != before { save(head) }
        return result
    }

    func save(_ head: Courtesy.Head) {
        let side = "\(directory)/.behind.\(getpid()).tmp"
        guard FileManager.default.createFile(atPath: side, contents: Data(String(format: "%.0f %.0f", head.since, head.beat).utf8), attributes: [.posixPermissions: 0o600]) else { return }
        if rename(side, courtesyFile) != 0 { unlink(side) }
    }
}

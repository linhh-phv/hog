import Darwin
import Foundation

/// Who told hog to stop. A `pkill` with a wider pattern than was meant takes the commands of other sessions with it and is gone a moment later: whoever looks into it afterwards finds a command that ended with 143, and nothing
/// that says why. So its name and its parent are looked up in the very moment the signal comes, and what it is part of right after that.
struct SignalSender: Sendable, Equatable {
    var pid: Int32
    /// `nil` when it was gone already.
    var name: String?
    /// The command it is part of, without what looks like a secret.
    var command: String?
    /// The session that has started it: its name, or else its number.
    var session: String?

    nonisolated(unsafe) private static var from: pid_t = 0
    nonisolated(unsafe) private static var short = proc_bsdshortinfo()

    /// Before any signal can come: nothing here may be set up in the middle of one.
    static func ready() { (from, short) = (0, proc_bsdshortinfo()) }

    /// Called by the handler itself: a number copied and one question to the kernel. The first one counts. A key pressed in a terminal comes from the program that holds that terminal.
    static func note(_ info: UnsafeMutablePointer<siginfo_t>?) {
        guard from == 0, let sender = info?.pointee.si_pid, sender > 0 else { return }
        // Whatever this is in the middle of may be about to read it.
        let before = errno
        defer { errno = before }
        from = sender
        _ = proc_pidinfo(sender, PROC_PIDT_SHORTBSDINFO, 0, &short, Int32(MemoryLayout<proc_bsdshortinfo>.size))
    }

    /// `nil` = nobody that is known.
    static func last() -> SignalSender? {
        guard from > 0 else { return nil }
        let name = withUnsafeBytes(of: short.pbsi_comm) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        guard !name.isEmpty else { return SignalSender(pid: from) }
        // `kill` is a word of the shell itself; `pkill` is a program that a shell has called.
        let place = shells.contains(name) ? Int32(from) : Int32(short.pbsi_ppid)
        return SignalSender(pid: from, name: name, command: ProcessReader.procArgs2(place).map { Self.part(of: $0.argv, around: shells.contains(name) ? "kill" : name) }, session: session(above: place))
    }

    private static let shells: Set<String> = ["sh", "bash", "zsh", "dash", "ksh"]

    private static func session(above pid: Int32) -> String? {
        var at = pid
        for _ in 0..<32 {
            guard at > 1, let path = ProcessReader.pidPath(at), let b = ProcessReader.bsdInfo(at) ?? ProcessReader.kinfoProc(at) else { return nil }
            if Keeper.isClaude(path, argv: ProcessReader.procArgs2(at)?.argv) { return SessionBook.read().name(at) ?? String(at) }
            at = b.ppid
        }
        return nil
    }

    /// The one command in there with that word. A session hands its shell all of a line behind `eval`, with hundreds of letters in front of it. Taken apart as a shell does it: a secret with spaces in it is one word then.
    static func part(of argv: [String], around word: String) -> String {
        let its = Rx(#"(?s)(?<![\w.-])"# + NSRegularExpression.escapedPattern(for: word) + #"(?![\w.-]).*"#)
        var words = argv
        if let script = argv.dropFirst().first(where: its.test) {
            let all = ShellText.words(script), given = all.firstIndex(of: "eval").flatMap { $0 + 1 < all.count ? all[$0 + 1] : nil }
            if let found = (given.flatMap(its.groups) ?? its.groups(script))?.first ?? nil { words = ShellText.firstCommand(found) }
        }
        return String(Privacy.scrubArgs(words).split(whereSeparator: \.isWhitespace).joined(separator: " ").prefix(160))
    }

    func text(_ lang: Lang) -> String {
        let vi = lang == .vi, who = name.map { "`\($0)` (\(pid))" } ?? (vi ? "tiến trình \(pid)" : "process \(pid)")
        return (vi ? " từ \(who)" : " by \(who)") + (session.map { vi ? " của phiên \($0)" : " of session \($0)" } ?? "") + (command.map { (vi ? ", trong lệnh: " : ", part of: ") + $0 } ?? "")
    }
}

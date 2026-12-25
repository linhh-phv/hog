import Darwin
import Foundation

/// Who called whom.
public enum Ancestry {
    /// Is `pid` the process `from`, or one of those above it?
    public static func contains(_ pid: Int32, above from: Int32) -> Bool {
        var at = from
        for _ in 0..<64 where at > 1 {
            if at == pid { return true }
            guard let b = ProcessReader.bsdInfo(at) ?? ProcessReader.kinfoProc(at) else { return false }
            at = b.ppid
        }
        return false
    }

    private static let shells: Set<String> = ["sh", "bash", "zsh", "dash", "ksh"]

    /// A shell with a script or a line to run. Not one that somebody types into: hog would watch that until its window is closed, and stop it when memory runs short. Nor a program that is no shell at all, like
    /// the session that started one. What cannot be read counts as one: it asked for a turn.
    public static func isShellWithWork(_ pid: Int32) -> Bool {
        guard let path = ProcessReader.pidPath(pid) else { return true }
        guard shells.contains(ShellText.base(path)) else { return false }
        return ProcessReader.procArgs2(pid)?.argv.dropFirst().contains { !$0.hasPrefix("-") } ?? true
    }
}

/// Starts the process that watches a shell, and carries its one answer back: may the shell go on?
public enum Watcher {
    /// Starts it apart from the shell (a session of its own, so what ends the shell does not end it) with nothing of the shell's but
    /// the standard error, and waits for the answer. `nil` = it could not be started, or ended without one.
    public static func start(_ argv: [String], environment: [String: String]) -> Int32? {
        var ends: [Int32] = [0, 0]
        guard let program = argv.first, pipe(&ends) == 0 else { return nil }
        defer { close(ends[0]) }
        var actions: posix_spawn_file_actions_t?, attributes: posix_spawnattr_t?
        guard posix_spawn_file_actions_init(&actions) == 0, posix_spawnattr_init(&attributes) == 0 else { close(ends[1]); return nil }
        defer { posix_spawn_file_actions_destroy(&actions); posix_spawnattr_destroy(&attributes) }
        posix_spawn_file_actions_addopen(&actions, 0, "/dev/null", O_RDONLY, 0)
        posix_spawn_file_actions_adddup2(&actions, ends[1], 1)
        posix_spawn_file_actions_addinherit_np(&actions, 2)
        posix_spawn_file_actions_addchdir(&actions, "/")
        posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETSID | POSIX_SPAWN_CLOEXEC_DEFAULT))
        var cArgs: [UnsafeMutablePointer<CChar>?] = argv.map { strdup($0) } + [nil]
        var cEnv: [UnsafeMutablePointer<CChar>?] = environment.map { strdup("\($0)=\($1)") } + [nil]
        defer { cArgs.forEach { free($0) }; cEnv.forEach { free($0) } }
        var pid: pid_t = 0
        let started = posix_spawn(&pid, program, &actions, &attributes, &cArgs, &cEnv) == 0
        close(ends[1])
        guard started else { return nil }
        var said: [UInt8] = [], byte: UInt8 = 0
        while said.count < 16 {
            let n = read(ends[0], &byte, 1)
            if n < 0 && errno == EINTR { continue }
            if n <= 0 || byte == 0x0A { break }
            said.append(byte)
        }
        if let code = Int32(String(decoding: said, as: UTF8.self)) { return code }
        // It has ended. Until it is collected its number still looks alive, and so does its ticket, in front of the next one's.
        for _ in 0..<50 where waitpid(pid, nil, WNOHANG) == 0 { usleep(20_000) }
        return nil
    }

    /// Called in the watcher, once.
    public static func answer(_ code: Int32) {
        let line = Array("\(code)\n".utf8)
        _ = line.withUnsafeBytes { write(1, $0.baseAddress, $0.count) }
        let null = open("/dev/null", O_WRONLY)
        if null >= 0 { dup2(null, 1); if null > 2 { close(null) } } else { close(1) }
    }
}

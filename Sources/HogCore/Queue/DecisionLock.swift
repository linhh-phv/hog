import Darwin
import Foundation

/// Held while one command reads all tickets, decides, and writes its own. The kernel gives it back when its process ends, however that happens.
///
/// Whoever stands still in the middle of deciding — stopped, or on a machine choked by swapping — must not keep all others out, and must not write down what it decided on numbers that are old by then.
/// So after a few seconds the others put a new file in the place of the one it holds, and it looks once more right before it writes (`isOurs`).
public final class DecisionLock {
    private let fd: Int32
    private let path: String
    /// The lock of those before this one, once it is held too: they know no other, and take it from whoever stood still for five seconds.
    fileprivate var older: (path: String, file: ino_t)?

    private init(_ fd: Int32, _ path: String) { (self.fd, self.path) = (fd, path) }
    deinit { close(fd) }

    /// Is the file it holds still the one that everybody asks for?
    public var isOurs: Bool {
        var mine = stat(), there = stat()
        guard fstat(fd, &mine) == 0, stat(path, &there) == 0, mine.st_ino == there.st_ino, mine.st_dev == there.st_dev else { return false }
        return older.map { lstat($0.path, &there) == 0 && there.st_ino == $0.file } ?? true
    }

    /// Who holds it, for whoever looks for a fault; and it tells those that wait that somebody is still at it.
    func touch() {
        let line = Array("\(getpid())\n".utf8)
        ftruncate(fd, 0)
        _ = line.withUnsafeBytes { pwrite(fd, $0.baseAddress, $0.count, 0) }
    }

    /// A decision takes milliseconds.
    static let staleMs = 6000.0
    /// It is there and no file that this user may write: a folder, a link, one without the rights.
    private static let odd: Set<Int32> = [EISDIR, ELOOP, EACCES, EPERM, ENXIO, EOPNOTSUPP, ENOTSUP]
    private static let flags = O_RDWR | O_CREAT | O_EXLOCK | O_NONBLOCK | O_CLOEXEC | O_NOFOLLOW

    /// `nil` when it could not be had by then. `untilMs`: by a clock that stands still while the machine sleeps, or everybody would find everybody else hanging when it wakes up.
    static func take(_ path: String, untilMs: Double, staleMs: Double = staleMs, noFolder: () -> Bool) -> DecisionLock? {
        /// The same one for how long? As this process has seen it.
        var held: (file: ino_t, sec: Int, nsec: Int)?, since = 0.0, isCleared = false
        while true {
            let fd = open(path, flags, 0o600), error = errno, now = nowMs()
            if fd >= 0 {
                let lock = DecisionLock(fd, path)
                if lock.isOurs { lock.touch(); return lock }
                // Somebody has put another one in its place just now.
            } else if error == EWOULDBLOCK {
                var st = stat()
                if stat(path, &st) == 0 {
                    let seen = (file: st.st_ino, sec: st.st_mtimespec.tv_sec, nsec: st.st_mtimespec.tv_nsec)
                    if held.map({ $0 == seen }) != true { (held, since) = (seen, now) } else if now - since > staleMs, let lock = replace(path) { return lock }
                }
            } else if odd.contains(error), !isCleared {
                // Nobody who decides leaves such a thing there, and with it nobody ever gets in: out of the way, once.
                isCleared = true
                putAside(path)
            } else if error != ENOENT || !noFolder() { return nil }
            guard now < untilMs else { return nil }
            usleep(10_000 + UInt32.random(in: 0..<30_000))
        }
    }

    static func putAside(_ path: String) { rename(path, "\(path).odd.\(UInt32.random(in: 0...UInt32.max))") }

    /// Whoever holds the old one goes on holding it; nobody asks for that any more.
    private static func replace(_ path: String) -> DecisionLock? {
        let side = "\(path).\(getpid()).\(UInt32.random(in: 0...UInt32.max))", fd = open(side, flags | O_EXCL, 0o600)
        guard fd >= 0 else { return nil }
        let lock = DecisionLock(fd, path)
        lock.touch()
        guard rename(side, path) == 0 else { unlink(side); return nil }
        // The other one may have looked just before, and be writing its ticket right now.
        usleep(20_000)
        return lock.isOurs ? lock : nil
    }

    static func nowMs() -> Double { Double(clock_gettime_nsec_np(CLOCK_UPTIME_RAW)) / 1e6 }
}

extension TicketStore {
    private var decidingFile: String { directory + "/deciding" }
    /// What a hog before this one, and other tools that share the queue, go by. An empty folder says nothing about whose it is, so it goes by its age.
    private var olderLock: String { directory + "/lock" }

    /// Runs `body` while no other command is deciding. `nil` when that could not be had in time: the caller tries again at its next turn instead of deciding blind. Right before `body` writes something it asks
    /// `isOurs`, and leaves it when that is over; and right after, because it may have stood still while it wrote.
    public func exclusively<T>(waitS: Double = 10, _ body: (DecisionLock) -> T) -> T? { exclusively(waitS: waitS, staleMs: DecisionLock.staleMs, body) }

    func exclusively<T>(waitS: Double, staleMs: Double, _ body: (DecisionLock) -> T) -> T? {
        let until = DecisionLock.nowMs() + waitS * 1000
        // Somebody cleaned up /tmp: the folder comes back, and with it the queue.
        guard let lock = DecisionLock.take(decidingFile, untilMs: until, staleMs: staleMs, noFolder: prepare) else { return nil }
        while mkdir(olderLock, 0o700) != 0 {
            let error = errno
            if error == ENOENT, prepare(), DecisionLock.nowMs() < until { continue }
            guard error == EEXIST, DecisionLock.nowMs() < until else { return nil }
            var st = stat()
            // One from the future: the clock was set back.
            if lstat(olderLock, &st) == 0, abs(Date().timeIntervalSince1970 - Double(st.st_mtimespec.tv_sec)) > Self.staleLockS + 1, rmdir(olderLock) != 0, errno != ENOENT {
                // A file, a link, a folder with something in it: nobody's lock.
                DecisionLock.putAside(olderLock)
            }
            lock.touch()
            usleep(20_000 + UInt32.random(in: 0..<40_000))
        }
        // Whoever stood still in here for seconds finds somebody else's in its place, and leaves that alone; one that is still its own goes, whoever holds the other lock by now.
        var mine = stat(), there = stat()
        if lstat(olderLock, &mine) == 0 { lock.older = (olderLock, mine.st_ino) }
        defer {
            lock.older = nil
            if lstat(olderLock, &there) == 0, there.st_ino == mine.st_ino { rmdir(olderLock) }
        }
        return body(lock)
    }
}

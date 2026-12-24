import Darwin

/// Messages of `hog run`. What is said must never hurt what is watched: a reader that went away or stopped reading costs the
/// message, not the command. (`FileHandle.write` can raise, and a full pipe would block the watching loop.)
public enum QuietOutput {
    public static func error(_ text: String) {
        let bytes = Array((text + "\n").utf8)
        bytes.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            var sent = 0
            while sent < raw.count {
                // A pipe reported writable takes 512 bytes without blocking.
                var ready = pollfd(fd: 2, events: Int16(POLLOUT), revents: 0)
                let r = poll(&ready, 1, 100)
                if r < 0 && errno == EINTR { continue }
                guard r > 0, ready.revents & Int16(POLLOUT) != 0 else { return }
                let n = write(2, base + sent, min(512, raw.count - sent))
                if n < 0 && errno == EINTR { continue }
                guard n > 0 else { return }
                sent += n
            }
        }
    }

    /// Lets go of the standard error it inherited: whoever reads it sees the end, and nothing hog says reaches it any more.
    public static func silence() {
        let null = open("/dev/null", O_WRONLY)
        guard null >= 0 else { close(2); return }
        dup2(null, 2)
        if null > 2 { close(null) }
    }
}

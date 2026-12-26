import Darwin
import Foundation

/// The queue on disk: one JSON file per command, named after the PID that owns it (run-queue design, section 4). There is no
/// server to crash: every `hog run` reads the same folder and applies the same rules. A ticket dies with its process, and the
/// folder is under /tmp, so a restart starts clean.
public struct TicketStore: Sendable {
    public var directory: String

    /// A ticket is rewritten every few seconds; older than this, its PID may belong to something else by now.
    static let staleBeatMs = 120_000.0
    /// See `exclusively`: held for milliseconds, so one older than this belongs to a process that died.
    static let staleLockS = 5.0

    public init(directory: String) { self.directory = directory }

    /// `HOG_QUEUE_DIR`, else one folder per user that every caller on the machine shares.
    public static func standard(_ environment: [String: String] = ProcessInfo.processInfo.environment) -> TicketStore {
        if let d = environment["HOG_QUEUE_DIR"], d.hasPrefix("/") { return TicketStore(directory: d) }
        return TicketStore(directory: "/tmp/hog-queue-\(getuid())")
    }

    public static func nowMs() -> Double { (Date().timeIntervalSince1970 * 1000).rounded() }

    /// Creates the folder if needed. False when it cannot be trusted: /tmp is shared, so it must be a real folder of this user.
    public func prepare() -> Bool {
        if mkdir(directory, 0o700) != 0 && errno == ENOENT {
            try? FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        }
        var st = stat()
        return lstat(directory, &st) == 0 && st.st_mode & S_IFMT == S_IFDIR && st.st_uid == getuid()
    }

    func file(_ id: Int32) -> String { "\(directory)/\(id).json" }

    /// Written to a side file and renamed, so a reader never sees half a ticket.
    @discardableResult
    public func save(_ ticket: Ticket) -> Bool {
        var t = ticket
        t.beat = Self.nowMs()
        guard let data = try? JSONEncoder().encode(t) else { return false }
        let side = "\(directory)/.\(t.id).tmp"
        let fd = open(side, O_WRONLY | O_CREAT | O_TRUNC | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { return false }
        let written = data.withUnsafeBytes { write(fd, $0.baseAddress, $0.count) }
        close(fd)
        guard written == data.count, rename(side, file(t.id)) == 0 else { unlink(side); return false }
        return true
    }

    /// What was asked of a command that had this number before.
    func clearFlags(_ id: Int32) { for ask in QueueControl.Ask.allCases { unlink(flagFile(ask.rawValue, id)) } }

    public func drop(_ id: Int32) {
        unlink(file(id))
        clearFlags(id)
        for side in ["tmp", "cancel.tmp"] { unlink("\(directory)/.\(id).\(side)") }
    }

    /// Every ticket whose owner is still alive; the others are removed.
    public func all() -> [Ticket] {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: directory) else { return [] }
        return names.compactMap { name in
            if name.hasSuffix(Self.claimed) { giveBack(name) }
            guard let t = read(name) else { return nil }
            let id = t.id
            if t.by == Self.heir { return kept(t) }
            let isLate = Self.nowMs() - t.beat >= Self.staleBeatMs
            guard Self.alive(id), !isLate || Self.stillOwner(id) else { return inherit(t) }
            // Its watcher lives, but has not looked for minutes: it hangs, or was stopped itself. Its command must not stand still for as long as that.
            return isLate && t.isFrozen ? awake(t) : t
        }
    }

    /// Unreadable: just removed by its owner, or damaged. Never a reason to stop. A paused command with as many processes as macOS allows one user fits.
    private func read(_ name: String) -> Ticket? {
        guard name.hasSuffix(".json"), let id = Int32(name.dropLast(5)), id > 1, let data = FileManager.default.contents(atPath: file(id)), data.count < 1024 * 1024,
              let t = try? JSONDecoder().decode(Ticket.self, from: data), t.id == id else { return nil }
        return t
    }

    /// What the folder says, and nothing is done about it: unlike `all()` it removes no ticket and takes none over. For a scan, which only looks. `nil` = the folder, or the ticket of somebody
    /// who is there, cannot be read; without a folder nobody has used the queue.
    public func peek() -> [Ticket]? {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: directory) else { return access(directory, F_OK) != 0 && errno == ENOENT ? [] : nil }
        var found: [Ticket] = []
        for name in names where name.hasSuffix(".json") {
            if let t = read(name) { found.append(t) } else if let id = Int32(name.dropLast(5)), Self.alive(id), access(file(id), F_OK) == 0 { return nil }
        }
        return found
    }

    /// Written in `by` when nobody watches a command any more: its ticket goes under the command's own PID until the keeper takes over.
    public static let heir = "keeper"

    /// While the keeper lives it writes its tickets again every second, and knows best what they say.
    static let keeperBeatMs = 4000.0

    /// A ticket of the keeper, as long as there is something to it.
    private func kept(_ t: Ticket) -> Ticket? {
        let age = Self.nowMs() - t.beat
        if age < Self.keeperBeatMs { return t }
        guard t.root?.isAlive == true else { return inherit(t) }
        // Paused, and for minutes no keeper that could let it go on.
        return t.isFrozen && age >= Self.staleBeatMs ? awake(t) : t
    }

    private func awake(_ t: Ticket) -> Ticket {
        var next = t
        wake(&next)
        save(next)
        return next
    }

    /// Lets everything go on that was paused. Nobody else would ever wake it. Not only what the ticket says: whoever paused it writes that down first, but does not wait long for a disk that is choked.
    func wake(_ t: inout Ticket) {
        let known = (t.held ?? []) + (t.beside ?? []), more = t.root.map { ProcessTree.below($0) } ?? []
        // Children first, like `CommandTree.letGo`.
        for m in more.reversed() + known.filter({ !more.contains($0) }) { ProcessTree.send(SIGCONT, to: m) }
        (t.frozen, t.held, t.beside, t.leaving) = (nil, nil, nil, nil)
    }

    /// The owner died. What it had paused goes on, and if its command still runs, the ticket passes to the command itself: its memory
    /// still counts, and the keeper finds it and watches it.
    func inherit(_ t: Ticket) -> Ticket? {
        // Several readers may see the dead ticket at once: the rename lets one of them have it. That one may be killed at any moment, a hook after five seconds for example. What it leaves behind is found (`giveBack`).
        let claimed = "\(directory)/.\(t.id)\(Self.claimed)"
        guard rename(file(t.id), claimed) == 0 else { return nil }
        defer {
            drop(t.id)
            unlink(claimed)
        }
        var next = t
        wake(&next)
        guard t.state == .running, let root = ([t.root] + (t.held ?? [])).lazy.compactMap({ $0 }).first(where: { $0.pid != t.id && $0.isAlive }) else { return nil }
        (next.id, next.root, next.by, next.soft, next.quick, next.over, next.quiet, next.firm, next.calm, next.elsewhere) = (root.pid, root, Self.heir, true, nil, nil, nil, nil, nil, nil)
        return save(next) ? next : nil
    }

    private static let claimed = ".claimed"

    /// Whoever took this ticket over did not come to the end, and its command may still stand still. Back under its name it is a dead ticket like any other. Not in the place of somebody who has that number by now.
    private func giveBack(_ name: String) {
        let path = directory + "/" + name
        var st = stat()
        guard let id = Int32(name.dropFirst().dropLast(Self.claimed.count)), id > 1, stat(path, &st) == 0, Date().timeIntervalSince1970 - Double(st.st_ctimespec.tv_sec) > Self.staleLockS else { return }
        renamex_np(path, file(id), UInt32(RENAME_EXCL))
    }

    public static func alive(_ pid: Int32) -> Bool { pid > 1 && (kill(pid, 0) == 0 || errno == EPERM) }

    /// After sleep or a hang the beat is old: is this PID still a queue command, or was the number given to another program?
    static func stillOwner(_ pid: Int32) -> Bool {
        guard let args = ProcessReader.procArgs2(pid)?.argv else { return false }
        return args.prefix(6).contains { a in ["hog", "heavy"].contains((a as NSString).lastPathComponent) }
    }

    /// Asks a command to stop: its own `hog run` sees the file and cleans up its own processes. Nobody has to send a signal.
    @discardableResult
    public func askCancel(_ id: Int32) -> Bool { FileManager.default.createFile(atPath: "\(directory)/\(id).cancel", contents: Data()) }

    public func cancelAsked(_ id: Int32) -> Bool { access("\(directory)/\(id).cancel", F_OK) == 0 }
}

/// `~/.local/state/hog/queue.jsonl`: what ran, how much memory it took, why it was stopped. It survives a restart, so after a
/// crash it says what was running. Not being able to write it never stops anything.
public struct QueueLog: Sendable {
    public var file: String
    static let maxBytes = 256 * 1024
    static let keptLines = 500

    public init(file: String) { self.file = file }

    public static func standard(_ environment: [String: String] = ProcessInfo.processInfo.environment, home: String = NSHomeDirectory()) -> QueueLog {
        QueueLog(file: environment["HOG_QUEUE_LOG"] ?? home + "/.local/state/hog/queue.jsonl")
    }

    public struct Entry: Codable, Sendable, Equatable {
        public var at = Date()
        /// `start` · `end` · `timeout` · `pause` · `resume` · `idle` · `adopt` · `told` (hog was, to stop, before it was done), and from the gate `light` · `blocked` · `leave`
        public var event: String
        public var id: Int32
        public var place: String
        public var name: String
        public var ram: Double
        public var waited: Double?
        /// The seconds it waited, by reason (`WaitReason.kind`).
        public var waits: [String: Double]?
        /// How much of the CPU was idle, in percent, when it was let in next to others.
        public var idle: Double?
        public var peak: Double?
        public var seconds: Double?
        public var code: Int32?
        public var note: String?
        /// Which family of tools (`HeavyFamily`), when hog knows: what the next one like it will need is read from these.
        public var kind: String?
        /// Why hog stopped or paused it (`StopReason.key`, `signal`), or let it in although whoever sits at the machine feels it (`leave`). `note` says it in words, for the one who called.
        public var why: String?
        /// The always-on part watches it, not a `hog run` of its own, or no longer: its session sees it end, and nobody tells it why.
        public var stray: Bool?
        /// It went on for what was said, and would have waited otherwise (`Leave`).
        static let leave = "leave"

        public init(event: String, ticket: Ticket, waited: Double? = nil, waits: [String: Double]? = nil, idle: Double? = nil, peak: Double? = nil, seconds: Double? = nil, code: Int32? = nil,
                    note: String? = nil, kind: String? = nil, why: String? = nil) {
            self.event = event; id = ticket.id; place = ticket.place; name = ticket.name; ram = ticket.ram; stray = ticket.isStray ? true : nil
            self.waited = waited; self.waits = waits; self.idle = idle; self.peak = peak; self.seconds = seconds; self.code = code; self.note = note; self.kind = kind; self.why = why
        }
    }

    /// Written on a thread of its own: with the disk choked by swapping that can take seconds, and whoever watches a command must not wait for it.
    private static let writer = DispatchQueue(label: "hog.log", qos: .userInitiated)

    func later(_ entry: Entry) { Self.writer.async { append(entry) } }

    /// Before hog ends: what was to be written later, but not at any price.
    func flush(withinMs ms: Int = 1000) {
        let done = DispatchSemaphore(value: 0)
        Self.writer.async { done.signal() }
        _ = done.wait(timeout: .now() + .milliseconds(ms))
    }

    public func append(_ entry: Entry) {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        guard var line = try? encoder.encode(entry) else { return }
        line.append(0x0A)
        let folder = (file as NSString).deletingLastPathComponent
        try? FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        trim()
        let fd = open(file, O_WRONLY | O_CREAT | O_APPEND, 0o600)
        guard fd >= 0 else { return }
        // It holds command lines. One that an older hog began may be open to others.
        fchmod(fd, 0o600)
        _ = line.withUnsafeBytes { write(fd, $0.baseAddress, $0.count) }
        close(fd)
    }

    private func trim() {
        var st = stat()
        guard stat(file, &st) == 0, st.st_size > Self.maxBytes, let data = FileManager.default.contents(atPath: file) else { return }
        let kept = data.split(separator: 0x0A).suffix(Self.keptLines).joined(separator: [0x0A])
        try? (Data(kept) + Data([0x0A])).write(to: URL(fileURLWithPath: file), options: .atomic)
    }
}

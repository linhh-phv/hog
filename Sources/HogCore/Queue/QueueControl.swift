import Foundation

/// What a person can ask of the queue, from the menu bar or the command line. Every request is a small file next to the ticket:
/// the process that owns the ticket sees it and acts, so nobody else has to signal its processes, and an app that crashes takes
/// nothing with it.
public struct QueueControl: Sendable {
    public enum Ask: String, Sendable, CaseIterable, Codable {
        /// Stop it, or take it out of the line.
        case cancel
        /// Now: before everything else that waits, and as soon as the memory for it is really there (`Admission.needsOnlyRoom`).
        case first
        /// The same, asked for by a session that works on its own: before everything else that waits, but only that (`Ticket.lineOnly`).
        case ahead
        /// Go on now, although the machine is still short of memory.
        case resume
    }

    public var store: TicketStore
    public init(store: TicketStore = .standard()) { self.store = store }

    /// `inLineOnly`, for `cancel`: whoever asks saw it wait, and means "out of the line" (`CancelRequest`). It may have got in since: then it is not stopped.
    @discardableResult
    public func ask(_ what: Ask, _ id: Int32, inLineOnly: Bool = false) -> Bool {
        // Just ended: a request left behind would hit whoever gets this number next.
        guard knows(id) else { return false }
        if what == .cancel, inLineOnly { return store.askCancel(id, .init(seen: .waiting)) }
        // Written in any case: a keeper that was only slow must not pause it again.
        if what == .resume { store.wakeIfNobodyWatches(id) }
        return store.setFlag(what.rawValue, id)
    }

    /// Is there still something to ask? A command may end by itself in the moment a button is pressed.
    public func knows(_ id: Int32) -> Bool { access(store.file(id), F_OK) == 0 }

    // MARK: the switch

    /// While off, commands run without a turn and without a share, those in line one after the other; what ran is still logged, and a
    /// command is still paused when memory is about to run out. It ends by itself, so it cannot be forgotten.
    @discardableResult
    public func turnOff(minutes: Double = 60, now: Date = Date()) -> Bool {
        guard store.prepare(), minutes.isFinite, minutes > 0 else { return false }
        let until = now.timeIntervalSince1970 + min(minutes, 24 * 60) * 60
        return FileManager.default.createFile(atPath: switchFile, contents: Data(String(Int(until)).utf8), attributes: [.posixPermissions: 0o600])
    }

    @discardableResult
    public func turnOn() -> Bool { unlink(switchFile) == 0 || errno == ENOENT }

    /// `nil` = coordinating.
    public func offUntil(now: Date = Date()) -> Date? {
        guard let d = FileManager.default.contents(atPath: switchFile), d.count < 64, let t = Double(String(decoding: d, as: UTF8.self)),
              t > now.timeIntervalSince1970, t - now.timeIntervalSince1970 <= 24 * 3600 else { return nil }
        return Date(timeIntervalSince1970: t)
    }

    var switchFile: String { store.directory + "/off" }
}

/// What a `<pid>.cancel` file may say. An empty one, as the command line and other tools write it, says: stop it, whatever it is doing. A reader that does not know of this only
/// sees that the file is there, and does just that.
struct CancelRequest: Codable, Equatable {
    /// The command as whoever asked saw it. `waiting`: it was to leave the line, and nobody said that work may be lost.
    var seen: Ticket.State?
}

extension TicketStore {
    /// Written aside and renamed: a reader that found the file still empty would stop what was only to leave the line.
    func askCancel(_ id: Int32, _ request: CancelRequest) -> Bool {
        guard id > 1, let data = try? JSONEncoder().encode(request) else { return false }
        let side = "\(directory)/.\(id).cancel.tmp", fd = open(side, O_WRONLY | O_CREAT | O_TRUNC | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { return false }
        let written = data.withUnsafeBytes { write(fd, $0.baseAddress, $0.count) }
        close(fd)
        guard written == data.count, rename(side, flagFile(QueueControl.Ask.cancel.rawValue, id)) == 0 else { unlink(side); return false }
        return true
    }

    /// The same question once it runs. `inLine`: it was asked to leave the line and has got in since, so it stays. The file stays too: a later request takes its place, and taking
    /// it away here could take that one.
    func cancelAskedOfRunning(_ id: Int32) -> (stop: Bool, inLine: Bool) {
        guard cancelAsked(id) else { return (false, false) }
        // There, and it cannot be read right now: nobody knows which of the two it is. The next look asks again.
        guard let data = FileManager.default.contents(atPath: flagFile(QueueControl.Ask.cancel.rawValue, id)) else { return (false, false) }
        let inLine = data.count < 1024 && (try? JSONDecoder().decode(CancelRequest.self, from: data))?.seen == .waiting
        return (!inLine, inLine)
    }

    func flagFile(_ flag: String, _ id: Int32) -> String { "\(directory)/\(id).\(flag)" }

    @discardableResult
    func setFlag(_ flag: String, _ id: Int32) -> Bool { id > 1 && FileManager.default.createFile(atPath: flagFile(flag, id), contents: Data(), attributes: [.posixPermissions: 0o600]) }

    /// Paused by a keeper that is gone: nobody would read the request, so it is carried out here.
    func wakeIfNobodyWatches(_ id: Int32) {
        guard let data = FileManager.default.contents(atPath: file(id)), var t = try? JSONDecoder().decode(Ticket.self, from: data),
              t.isStray, t.isFrozen, Self.nowMs() - t.beat > 2 * Self.keeperBeatMs else { return }
        wake(&t)
        save(t)
    }

    /// When it was asked for (milliseconds since 1970), once per request: reading it takes it away. `nil` = nobody has asked.
    func takeFlag(_ flag: String, _ id: Int32) -> Double? {
        let file = flagFile(flag, id)
        var s = stat()
        guard stat(file, &s) == 0, unlink(file) == 0 else { return nil }
        return Double(s.st_mtimespec.tv_sec) * 1000 + Double(s.st_mtimespec.tv_nsec) / 1e6
    }
}

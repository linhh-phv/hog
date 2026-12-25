import Foundation

/// What the queue did on its own that a person should hear about, read from the queue's log. Pure: the menu bar app only posts it.
/// The log's `note` is written for Claude and for whoever looks for a fault; a person gets a sentence of their own.
public enum QueueNews {
    public struct Item: Sendable, Equatable {
        public enum Kind: String, Sendable, Equatable { case paused, stopped, blocked, asked }
        /// Why it was stopped; `nil` = the log does not say.
        public enum Cause: String, Sendable, Equatable {
            case share, memory, burst, size
            case pausedTooLong = "paused"
        }
        public var kind: Kind
        public var at: Date
        public var id: Int32
        public var name: String
        public var place: String
        /// The family of tools, when the log has it.
        public var family: String?
        public var cause: Cause?
        /// What the person is said to have said.
        public var said: String?
        /// Nobody could tell the session (`QueueLog.Entry.stray`).
        public var isStray = false

        /// The command; a PID alone may belong to another one by now.
        var command: String { "\(id) \(name)" }
        /// The same thing happening again: this command paused again, or somebody trying again what was blocked (each try has its own PID).
        var key: String { kind.rawValue + " " + (kind == .blocked ? place + " " + name : command) }

        /// "Chạy test · web-app"
        func title(_ lang: Lang) -> String {
            let what = kind == .blocked ? (lang == .vi ? "Chặn lệnh dừng chương trình" : "Blocked: stopping programs")
                : CommandWords.read(name, lang).kind ?? CommandWords.family(family, lang) ?? String(name.prefix(60)).capitalizedFirst
            return place.isEmpty ? what : what + " · " + place
        }

        func sentence(_ lang: Lang) -> String {
            let vi = lang == .vi
            let told = isStray ? vi ? " Claude chưa biết lý do: lệnh này không qua hàng của hog." : " Claude does not know why: it had not come through hog's queue."
                : vi ? " Claude đã được báo." : " Claude has been told."
            switch (kind, cause) {
            case (.asked, _):
                return vi ? "Máy có thể ì vài phút. Phiên chạy nó ghi rằng bạn đã bảo: “\(said ?? "")”. Không phải vậy thì huỷ nó trong menu."
                    : "The machine may be slow for a few minutes. The session that runs it says you asked for it: “\(said ?? "")”. If you did not, cancel it in the menu."
            case (.paused, _):
                return vi ? "Máy thiếu RAM nên hog cho job này nghỉ. Đủ chỗ thì nó tự chạy tiếp, không mất gì."
                    : "The machine ran short of memory, so hog paused it. It goes on by itself when there is room; nothing is lost."
            case (.blocked, _):
                return (vi ? "Lệnh này có thể tắt cả những thứ không liên quan nên hog không cho chạy." : "It could have stopped things it has nothing to do with, so hog did not let it run.") + told
            case (.stopped, .memory?):
                return (vi ? "Máy hết RAM nên hog dừng hẳn job này." : "The machine ran out of memory, so hog stopped it for good.") + told
            case (.stopped, .share?):
                return (vi ? "Job này dùng quá phần RAM đã xin nên hog dừng hẳn." : "It used more memory than it had asked for, so hog stopped it for good.") + told
            case (.stopped, .burst?):
                return (vi ? "Job này phình quá nhanh so với chỗ còn lại của máy nên hog dừng hẳn." : "It grew too fast for what the machine had left, so hog stopped it for good.") + told
            case (.stopped, .size?):
                return (vi ? "Job này giữ nhiều RAM hơn cả máy có nên hog dừng hẳn. Thường là lỗi của chính lệnh đó." : "It held more memory than the machine has, so hog stopped it for good. Mostly that is a fault of the command itself.") + told
            case (.stopped, .pausedTooLong?):
                return (vi ? "Job này đã nghỉ hơn 15 phút mà máy vẫn thiếu RAM nên hog dừng hẳn." : "It was paused for more than 15 minutes and memory was still short, so hog stopped it for good.") + told
            case (.stopped, nil):
                return (vi ? "hog đã dừng hẳn job này." : "hog stopped it for good.") + told
            }
        }
    }

    public struct Message: Sendable, Equatable {
        /// The same for the same command and the same kind of news: macOS then puts the new one in the place of the old one.
        public var id: String
        public var title: String
        public var body: String
    }

    /// Log lines newer than `since`, oldest first. The log is rewritten when it grows, so lines are told apart by their time and
    /// not by where they stand; a damaged line is skipped.
    public static func read(_ log: Data, since: Date) -> [Item] {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return log.split(separator: 0x0A).compactMap { line in
            guard let e = try? decoder.decode(QueueLog.Entry.self, from: Data(line)), e.at > since, let kind = kind(e) else { return nil }
            return Item(kind: kind, at: e.at, id: e.id, name: CommandWords.short(e.name), place: e.place, family: e.kind, cause: kind == .stopped ? e.why.flatMap(Item.Cause.init) : nil,
                        said: kind == .asked ? e.note.map { String($0.dropFirst(Leave.askedNote.count).prefix(120)) } : nil, isStray: e.stray == true)
        }
    }

    /// Commands that ended by themselves, were stopped by someone, or went on after a pause are no news.
    static func kind(_ e: QueueLog.Entry) -> Item.Kind? {
        switch e.event {
        // Held for a few seconds because it grew so fast: nobody has to know, and the machine has room. If it is stopped for that, that is news.
        case "pause": e.why == "burst" ? nil : .paused
        case "end" where e.why == "cancelled" || e.why == "signal": nil
        // A command may end with 137 by itself: only when hog wrote down a reason was it hog.
        case "end": e.code == QueueCode.stopped && (e.why != nil || e.note != nil) ? .stopped : nil
        case "blocked": .blocked
        // It speaks for the person, so they hear of it at once. That something builds nothing is only written down.
        case "start", QueueLog.Entry.leave: e.why == QueueLog.Entry.leave && e.note?.hasPrefix(Leave.askedNote) == true ? .asked : nil
        default: nil
        }
    }

    /// One message for everything that happened since the last one, so a bad minute is not twenty banners.
    public static func message(_ items: [Item], _ lang: Lang) -> Message? {
        let vi = lang == .vi
        guard let first = items.first else { return nil }
        if items.count == 1 { return Message(id: "queue " + first.key, title: first.title(lang), body: first.sentence(lang)) }
        func count(_ k: Item.Kind) -> Int { items.filter { $0.kind == k }.count }
        let parts = [(count(.paused), vi ? "tạm dừng" : "paused"), (count(.stopped), vi ? "dừng hẳn" : "stopped"), (count(.blocked), vi ? "chặn" : "blocked"), (count(.asked), vi ? "chạy theo lời bạn" : "run because you asked")]
            .filter { $0.0 > 0 }.map { "\($0.1) \($0.0)" }
        let names = items.reduce(into: [String]()) { all, i in let n = i.title(lang); if !all.contains(n) { all.append(n) } }
        let more = names.count > 3 ? (vi ? " và \(names.count - 3) job nữa" : " and \(names.count - 3) more") : ""
        return Message(id: "queue several", title: vi ? "hog vừa can thiệp \(items.count) job" : "hog stepped in on \(items.count) commands",
                       body: parts.joined(separator: " · ").capitalizedFirst + "\n" + names.prefix(3).joined(separator: ", ") + more)
    }
}

/// Decides what is told and when: at most one message every ten seconds, and nothing twice within ten minutes. While memory hovers
/// at the brake a command may be paused four times in half a minute, and a session may try a blocked command again and again.
public struct QueueDigest: Sendable {
    public static let quietS = 10.0, repeatS = 600.0
    /// Untold for this long it is history: "it is paused" would no longer be true.
    static let keepS = 3600.0

    public private(set) var pending: [QueueNews.Item] = []
    private var told: [String: Date] = [:]
    private var lastPost: Date?

    public init() {}

    public mutating func add(_ news: [QueueNews.Item], at now: Date) {
        told = told.filter { (0..<Self.repeatS).contains(now.timeIntervalSince($0.value)) }
        for item in news where told[item.key] == nil {
            told[item.key] = now
            // Paused, then stopped before anybody heard of the pause: only how it ended matters.
            pending.removeAll { $0.command == item.command }
            pending.append(item)
        }
        pending.removeAll { now.timeIntervalSince($0.at) > ($0.kind == .paused ? Self.repeatS : Self.keepS) }
    }

    /// What is due now. It stays pending until `posted`: macOS may not have been given leave to show anything yet.
    public func due(_ lang: Lang, at now: Date) -> QueueNews.Message? {
        if let lastPost, (0..<Self.quietS).contains(now.timeIntervalSince(lastPost)) { return nil }
        return QueueNews.message(pending, lang)
    }

    public mutating func posted(at now: Date) { (pending, lastPost) = ([], now) }
}

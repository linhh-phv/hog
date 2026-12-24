import Foundation

/// What the queue did on its own that a person should hear about, read from the queue's log. Pure: the menu bar app only posts it.
public enum QueueNews {
    public struct Item: Sendable, Equatable {
        public enum Kind: Sendable, Equatable { case paused, stopped, blocked }
        public var kind: Kind
        public var at: Date
        public var name: String
        public var place: String
        public var note: String?
    }

    public struct Message: Sendable, Equatable {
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
            return Item(kind: kind, at: e.at, name: CommandWords.short(e.name), place: e.place, note: e.note)
        }
    }

    /// Commands that ended by themselves, were cancelled by someone, or went on after a pause are no news.
    static func kind(_ e: QueueLog.Entry) -> Item.Kind? {
        switch e.event {
        case "pause": .paused
        case "end": e.note != nil && e.code == QueueCode.stopped ? .stopped : nil
        case "blocked": .blocked
        default: nil
        }
    }

    /// One message for everything that happened since the last one, so a bad minute is not twenty banners.
    public static func message(_ items: [Item], _ lang: Lang) -> Message? {
        let vi = lang == .vi
        guard let first = items.first else { return nil }
        if items.count == 1 {
            let name = String(first.name.prefix(80)), note = first.note.map { String($0.prefix(200)) }
            return switch first.kind {
            case .paused:
                Message(title: vi ? "hog tạm dừng một lệnh" : "hog paused a command",
                        body: name + "\n" + (vi ? "Máy chỉ còn trống \(note ?? "ít") RAM. Đủ chỗ thì lệnh tự chạy tiếp, không mất gì."
                            : "Only \(note ?? "little") of the memory is free. It goes on by itself when there is room; nothing is lost."))
            case .stopped:
                Message(title: vi ? "hog đã dừng một lệnh" : "hog stopped a command", body: name + (note.map { "\n" + $0 } ?? ""))
            case .blocked:
                Message(title: vi ? "hog chặn một lệnh dừng tiến trình" : "hog blocked a command that stops processes", body: note ?? name)
            }
        }
        func count(_ k: Item.Kind) -> Int { items.filter { $0.kind == k }.count }
        let parts = [(count(.paused), vi ? "tạm dừng" : "paused"), (count(.stopped), vi ? "đã dừng" : "stopped"), (count(.blocked), vi ? "đã chặn" : "blocked")]
            .filter { $0.0 > 0 }.map { "\($0.1) \($0.0)" }
        let names = items.reduce(into: [String]()) { all, i in let n = String(i.name.prefix(40)); if !all.contains(n) { all.append(n) } }
        let more = names.count > 3 ? (vi ? " và \(names.count - 3) lệnh nữa" : " and \(names.count - 3) more") : ""
        return Message(title: vi ? "hog vừa can thiệp \(items.count) lần" : "hog stepped in \(items.count) times",
                       body: parts.joined(separator: " · ") + "\n" + names.prefix(3).joined(separator: ", ") + more)
    }
}

import Foundation

// What VoiceOver reads. On the screen a line is a name and numbers in columns; read out one after the other they say nothing, so each line is one sentence here, and each button says
// what it does and to what. No seconds: a sentence that changes every second is never read to its end.

extension MenuText {
    private static func sentence(of parts: [String?]) -> String { parts.compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: ", ") + "." }

    /// "8 phút", for what the screen shows as "8:12".
    private static func span(_ seconds: TimeInterval, _ lang: Lang) -> String {
        let s = seconds.isFinite ? Int64(min(max(seconds, 0), 1e7)) : 0
        return s < 60 ? t(lang, "chưa tới 1 phút", "less than a minute") : Format.duration(s, lang)
    }

    /// "web-app, nên dọn, RAM 1,2 GB, CPU 3 %."
    public static func spoken(name: String, flag: String? = nil, bytes: Int64?, cpuPct: Double?, _ lang: Lang) -> String {
        let unknown = t(lang, "chưa đo được", "not measured")
        return sentence(of: [name, flag, "RAM " + (bytes.map { Format.bytes($0, lang) } ?? unknown), "CPU " + (cpuPct.map { percent($0, lang) } ?? unknown)])
    }

    /// "Jest · web-app, của bạn, đứng thứ 2, cần 1,5 GB, chờ 3 phút, thiếu 600 MB."
    public static func spoken(_ job: MenuQueue.Job, at now: Date, _ lang: Lang) -> String {
        let time = span(now.timeIntervalSince(job.since), lang), used = job.usedGb.map { t(lang, "đang dùng \(gb($0, lang)) RAM", "using \(gb($0, lang)) of RAM") }
        let yours = job.owner == .you ? t(lang, "của bạn", "yours") : nil
        switch job.state {
        case .running where job.isLeaving: return sentence(of: [job.title, yours, t(lang, "đang dừng", "being stopped")])
        case .running: return sentence(of: [job.title, yours, t(lang, "đang chạy \(time)", "running for \(time)"), used])
        case .paused: return sentence(of: [job.title, yours, label(.pausedLine, lang).replacingOccurrences(of: " · ", with: ", "), job.overLimit])
        case .waiting(let place):
            let state: String? = switch job.slot {
            case .short(let s)?: t(lang, "thiếu \(gb(s.shortGb, lang))", "\(gb(s.shortGb, lang)) short")
            case .held(let words)?: words.lowercasedFirst
            case .starting?: t(lang, "đang vào", "starting")
            case .button?, nil: nil
            }
            return sentence(of: [job.title, yours, job.untilAway ? label(.untilAway, lang) : t(lang, "đứng thứ \(place)", "number \(place) in line"), t(lang, "cần \(gb(job.askedGb, lang))", "needs \(gb(job.askedGb, lang))"),
                                 job.untilAway ? nil : t(lang, "chờ \(time)", "waiting for \(time)"), job.overLimit, state])
        }
    }

    /// "watchman, 0 client, file watcher · rảnh 3 giờ, lấy lại 1,8 GB."
    public static func spoken(_ c: MenuCleanup, _ lang: Lang) -> String { sentence(of: [c.name, c.tagText, c.detail, c.unsure ?? c.bytes.map { frees($0, lang) }]) }
    public static func spoken(_ n: MenuNotice, _ lang: Lang) -> String { sentence(of: [n.name, n.tagText, n.measure, n.detail]) }

    /// A button and what it is for: "Chạy trước: Jest · web-app". It begins with the words on the button, so that it can also be pressed by saying them.
    public static func spoken(button: String, of what: String) -> String { button.trimmingCharacters(in: CharacterSet(charactersIn: "….")) + ": " + what }

    /// An item of the jump bar: "Queue, 3 job đang chờ".
    public static func spokenJump(queue waiting: Int, _ lang: Lang) -> String { label(.queue, lang) + ", " + t(lang, "\(waiting) job đang chờ", "\(jobs(waiting, lang)) waiting") }
    public static func spokenJump(cleanups n: Int, _ lang: Lang) -> String { label(.cleanUp, lang) + ", " + t(lang, "\(n) thứ", "\(n) thing\(n == 1 ? "" : "s")") }

    /// Whether the line shows what is under it.
    public static func spoken(isOpen: Bool, _ lang: Lang) -> String { isOpen ? t(lang, "đang mở", "expanded") : t(lang, "đang đóng", "collapsed") }

    /// What pressing "Dọn" does, for a pointer that rests on it as well.
    public static func cleanHint(_ c: MenuCleanup, _ lang: Lang) -> String {
        c.manual ? t(lang, "Chỉ bạn đóng được: xem cách đóng.", "Only you can close it: shows how.") : c.losesNothing ? losesNothing(lang) : t(lang, "Hỏi lại trước khi dừng, vì có thể mất việc.", "Asks before it stops it: work may be lost.")
    }
}

private extension String {
    var lowercasedFirst: String { prefix(1).lowercased() + dropFirst() }
}

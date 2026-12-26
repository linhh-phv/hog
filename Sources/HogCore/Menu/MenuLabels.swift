import Foundation

/// The menu's fixed words: one name for each, so that the app holds no sentence of its own and both languages are in one place.
public enum MenuLabel: String, Sendable, CaseIterable {
    case updated, scanAgain, settings, back, cancel, stop, clean, quit, openSettings
    case ramAvailable, cpu, swap, ram
    case running, queue, cleanUp, everything
    case yours, paused, waiting, starting, pausedLine
    case task, command, folder
    case looking, aboutTwoSeconds, nothingToClean, noMatch, search, clearSearch, byRAM, byCPU
    case ramColumnHint, cpuColumnHint, resumeHint
    case queueSetting, queueSettingHint, smallOrphans, smallOrphansHint, language, followSystem, openAtLogin, catRuns, catColour, notMeasured, privacy
    case gone, untilAway, howToClose, close, cleaning, unsure, showProcess, lookingAtMachine, scanStuck, meterHint
}

extension MenuText {
    public static func label(_ label: MenuLabel, _ lang: Lang) -> String {
        let (vi, en): (String, String) = switch label {
        case .updated: ("Cập nhật", "Updated")
        case .scanAgain: ("Quét lại", "Scan again")
        case .settings: ("Cài đặt", "Settings")
        case .back: ("Quay lại", "Back")
        case .cancel: ("Thôi", "Cancel")
        case .stop: ("Dừng", "Stop")
        case .clean: ("Tắt", "Stop")
        case .quit: ("Thoát", "Quit")
        case .openSettings: ("Mở Settings", "Open Settings")
        case .ramAvailable: ("RAM khả dụng", "RAM available")
        case .cpu: ("CPU", "CPU")
        case .swap: ("Swap", "Swap")
        case .ram: ("RAM", "RAM")
        case .running: ("Đang chạy", "Running")
        case .queue: ("Queue", "Queue")
        case .cleanUp: ("Nên tắt", "Worth stopping")
        case .everything: ("Mọi thứ đang chạy", "Everything that runs")
        case .yours: ("của bạn", "yours")
        case .paused: ("Đang nghỉ", "Paused")
        case .waiting: ("Đang chờ", "Waiting")
        case .starting: ("Đang vào", "Starting")
        case .pausedLine: ("hog cho nghỉ · chờ RAM", "paused by hog · waiting for RAM")
        case .task: ("Việc", "Task")
        case .command: ("Lệnh", "Command")
        case .folder: ("Thư mục", "Folder")
        case .looking: ("Đang quét máy…", "Scanning…")
        case .aboutTwoSeconds: ("Khoảng 2 giây", "About 2 seconds")
        case .nothingToClean: ("Không có orphan process hay thứ nào để không.", "No orphan or idle processes.")
        case .noMatch: ("Không có process nào khớp.", "No matching process.")
        case .search: ("Tìm theo tên process, app, project", "Search processes, apps, projects")
        case .clearSearch: ("Xoá", "Clear")
        case .byRAM: ("Theo RAM", "By RAM")
        case .byCPU: ("Theo CPU", "By CPU")
        case .ramColumnHint: ("Footprint: RAM process thật sự chiếm, tính cả phần đã nén và phần đã đẩy xuống swap, nên cộng các dòng có thể hơn RAM của máy. Bấm để xếp theo RAM.",
                              "Footprint: what a process really takes, compressed and swapped memory included, so the lines may add up to more than the machine has. Press to sort by RAM.")
        case .cpuColumnHint: ("% sức của mọi core; cộng mọi dòng ra đúng ô CPU. Bấm để xếp theo CPU.", "% of all cores; the lines add up to the CPU tile. Press to sort by CPU.")
        case .resumeHint: ("Chạy tiếp ngay dù máy còn thiếu RAM", "Goes on now, although RAM is still short")
        case .queueSetting: ("Queue", "Queue")
        case .queueSettingHint: ("hog xếp lượt cho job nặng của các Claude session. Tắt thì job chạy thẳng, không ai giữ RAM cho máy.",
                                 "hog schedules heavy jobs of Claude sessions. Off: jobs run at once and nothing keeps RAM for the machine.")
        case .smallOrphans: ("Hiện orphan process nhỏ", "Show small orphan processes")
        case .smallOrphansHint: ("Cả những thứ dưới 50 MB. Không bật thì mục Nên tắt chỉ còn thứ đáng tắt.", "Including those under 50 MB. Off: only what is worth stopping is listed.")
        case .language: ("Ngôn ngữ", "Language")
        case .followSystem: ("Theo máy", "System")
        case .openAtLogin: ("Mở cùng máy", "Open at login")
        case .catRuns: ("Mèo chạy theo tải máy", "The cat runs with the load")
        case .catColour: ("Mèo đổi màu khi máy đầy hoặc nóng", "Colour the cat when full or hot")
        case .notMeasured: ("Chưa đo được:", "Not measured:")
        case .privacy: ("hog không gửi dữ liệu đi đâu. Nhật ký tắt: ~/.local/state/hog/actions.jsonl", "hog sends nothing anywhere. Stop log: ~/.local/state/hog/actions.jsonl")
        case .untilAway: ("chờ lúc vắng máy", "until nobody is here")
        case .howToClose: ("Cách đóng", "How to close")
        case .close: ("Đóng", "Close")
        case .cleaning: ("Đang tắt…", "Stopping…")
        case .unsure: ("chưa chắc", "not sure")
        case .showProcess: ("Xem process", "Show process")
        case .lookingAtMachine: ("Đang xem máy…", "Looking at the machine…")
        case .scanStuck: ("macOS chưa trả lời", "macOS has not answered")
        case .meterHint: ("Bấm để xem số này nghĩa là gì", "Press to see what this number means")
        case .gone: ("Không còn thấy thứ này: có thể nó đã thoát.", "Not there any more: it may have exited.")
        }
        return lang == .vi ? vi : en
    }

    /// Under a waiting job's title: "cần 1,5 GB RAM · chờ 8:12". What it is for has no room next to that, and is in the opened line. Over the limit it is that instead of the time, and the menu sets it off
    /// (`MenuQueue.Job.overLimit`): only the first part here, without "RAM" so that both fit: "cần 5 GB · vượt hạn mức 8 GB".
    public static func waits(_ job: MenuQueue.Job, at now: Date, _ lang: Lang) -> String {
        let amount = t(lang, "cần \(gb(job.askedGb, lang))", "needs \(gb(job.askedGb, lang))"), needs = amount + " RAM"
        if job.untilAway { return needs + " · " + label(.untilAway, lang) }
        guard job.overLimit == nil else { return amount }
        return needs + " · " + t(lang, "chờ ", "waiting ") + clock(now.timeIntervalSince(job.since))
    }

    /// Next to "Đang nghỉ": "giữ 3,8 GB RAM".
    public static func holding(_ heldGb: Double, _ lang: Lang) -> String { t(lang, "giữ \(Format.gb(heldGb, lang)) RAM", "holding \(Format.gb(heldGb, lang)) of RAM") }
    /// Next to "Đang chờ": "còn nhận được 0,9 GB RAM".
    public static func roomFor(_ roomGb: Double, _ lang: Lang) -> String { t(lang, "còn nhận được \(gb(roomGb, lang)) RAM", "room for \(gb(roomGb, lang)) of RAM") }
    /// Under those that wait, while not all of them are listed (never for one alone, `MenuQueue.brief`); and once they are, the way back.
    public static func moreJobs(_ n: Int, _ lang: Lang) -> String { t(lang, "Xem \(n) job nữa", "Show \(n) more jobs") }
    public static func fewerJobs(_ lang: Lang) -> String { t(lang, "Thu gọn", "Show fewer") }

    /// The two lines where a button would be: "Thiếu" over "600 MB"; in English the number comes first.
    public static func shortSlot(_ shortGb: Double, _ lang: Lang) -> (top: String, bottom: String) { lang == .vi ? ("Thiếu", gb(shortGb, lang)) : (gb(shortGb, lang), "short") }

    /// In a button's place while what it asked for is on its way. Short: it has to fit where the button was.
    public static func working(_ ask: QueueControl.Ask, isWaiting: Bool, _ lang: Lang) -> String {
        switch ask {
        case .cancel: isWaiting ? t(lang, "Đang bỏ…", "Removing…") : t(lang, "Đang dừng…", "Stopping…")
        case .first, .ahead: t(lang, "Đang lên…", "Moving up…")
        case .resume: t(lang, "Chạy tiếp…", "Resuming…")
        }
    }

    /// What a pointer resting on a job's button is told. `position`: in the line; `nil` for one that stands in none. `losesWork`: it has begun (`QueueButton`).
    public static func hint(_ ask: QueueControl.Ask, owner: JobOwner?, position: Int?, losesWork: Bool = false, _ lang: Lang) -> String {
        switch ask {
        case .resume: label(.resumeHint, lang)
        case .cancel: losesWork ? t(lang, "Dừng job này. Phải chạy lại từ đầu.", "Stops this job. It starts over.") : t(lang, "Bỏ job khỏi queue. Chưa chạy nên không mất gì.", "Takes the job out of the queue. It has not run, so nothing is lost.")
        case .first, .ahead:
            owner == .you ? t(lang, "Đưa lên đầu queue; tự chạy khi còn nhận được đủ RAM", "To the front of the queue; starts when there is room")
                : position == 1 ? t(lang, "Bỏ hạn mức, điều kiện CPU và phần đặt trước; chạy ngay khi đủ RAM", "Skips the limit, the CPU and the reservations; starts as soon as RAM allows")
                : t(lang, "Đưa lên đầu queue, bỏ hạn mức, CPU và phần đặt trước", "To the front of the queue, without limit, CPU and reservations")
        }
    }

    /// "PID 40122 · session của bạn"
    public static func pid(_ pid: Int32, owner: JobOwner?, _ lang: Lang) -> String { "PID \(pid)" + (owner.map { " · " + self.owner($0, lang) } ?? "") }
    public static func pids(_ pids: [Int32]) -> String { "PID " + pids.map(String.init).joined(separator: ", ") }

    /// The last line of an opened row: what is not listed one by one.
    public static func others(_ n: Int, _ lang: Lang) -> String { t(lang, "\(n) process khác", "\(n) other process\(n == 1 ? "" : "es")") }
    /// The last line of "Đang chạy": "Tất cả 213 process", and what the groups below the first few use.
    public static func more(processes n: Int, _ lang: Lang) -> String { t(lang, "Tất cả \(n) process", "All \(processes(n, lang))") }
    public static func rest(_ rest: MenuUsage.Rest, _ lang: Lang) -> String {
        t(lang, "\(rest.count) nhóm khác", "\(rest.count) more group\(rest.count == 1 ? "" : "s")") + " · \(Format.bytes(rest.bytes, lang)) · \(percent(rest.cpuPct, lang))"
    }
    /// The title of the page of everything: "213 process".
    public static func all(processes n: Int, _ lang: Lang) -> String { processes(n, lang) }

    /// The number of the Swap tile. Next to nothing is "0 GB", as the tile's explanation says it: a few megabytes are no swapping. `nil` = not measured.
    public static func swap(_ bytes: Int64?, _ lang: Lang) -> String {
        guard let bytes else { return "–" }
        return bytes < 50 << 20 ? "0 GB" : Format.bytes(bytes, lang)
    }

    /// After the big number of the RAM tile: "/ 16 GB".
    public static func ofTotal(_ totalGb: Double, _ lang: Lang) -> String { "/ \(Format.number(totalGb, 0, lang)) GB" }
    public static func updated(_ clock: String, _ lang: Lang) -> String { label(.updated, lang) + " " + clock }
    public static func usesRAM(_ bytes: Int64, _ lang: Lang) -> String { t(lang, "Tự dùng \(Format.bytes(bytes, lang)) RAM", "Uses \(Format.bytes(bytes, lang)) of RAM") }
    public static func notMeasured(_ what: [String], _ lang: Lang) -> String { label(.notMeasured, lang) + " " + what.joined(separator: ", ") }

    /// In the settings, while the queue is off: "Đang tắt, còn 42 phút."
    public static func queueOff(until: Date, at now: Date, _ lang: Lang) -> String {
        let left = max(1, QueueText.whole((until.timeIntervalSince(now) / 60).rounded(.up)))
        return t(lang, "Đang tắt, còn \(left) phút.", "Off, \(left) min left.")
    }

    /// The question before the queue is switched off: what that sets loose at once.
    public static func queueOffSheet(_ q: QueueOverview, _ lang: Lang) -> MenuSheet {
        MenuSheet(title: t(lang, "Tắt queue?", "Switch the queue off?"),
                  points: [MenuPoint(nil, q.offWarning(lang) ?? t(lang, "Giờ không có job nào đang chờ.", "No job waits right now.")), MenuPoint(nil, t(lang, "Sau 1 giờ hog tự bật lại.", "After an hour hog switches it on again."))],
                  confirm: t(lang, "Tắt", "Switch off"))
    }
}

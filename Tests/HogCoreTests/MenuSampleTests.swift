import Foundation
import Testing
@testable import HogCore

/// The six scenes the menu was designed around. They are what the app is drawn from before there is a machine in that state, so what they say has to add up.
@Suite struct MenuSampleTests {
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    func scene(_ s: MenuModel.Scene, _ lang: Lang = .vi) -> MenuModel { MenuModel.sample(s, at: now, lang: lang) }

    @Test func everyLineOfCPUAddsUpToTheTile() throws {
        let tile: [MenuModel.Scene: Double] = [.idle: 9, .busy: 100, .yoursFirst: 88, .yoursFourth: 74, .cleanup: 31, .tight: 96]
        for s in MenuModel.Scene.allCases {
            let m = scene(s), usage = try #require(m.usage)
            #expect(usage.cpuPct == tile[s] && m.meters.cpuBusyPct == tile[s], "\(s): \(usage.cpuPct)")
            for sort in [MenuUsage.Sort.ram, .cpu] {
                let top = usage.sorted(by: sort).prefix(5).reduce(0) { $0 + ($1.cpuPct ?? 0) }, rest = usage.rest(after: 5, by: sort)
                #expect(top + rest.cpuPct + (usage.system?.cpuPct ?? 0) + (usage.unassigned?.cpuPct ?? 0) == tile[s], "\(s), by \(sort): what is not shown is still counted")
                #expect(rest.count == max(0, usage.rows.count - 5))
            }
        }
        #expect(scene(.cleanup).usage?.unassigned == nil, "nothing unassigned: no line, not a line that says 0")
    }

    @Test func theLineAtTheTopSaysWhatTheDesignSays() {
        #expect(scene(.idle).status == MenuStatus(tone: .ok, title: "Máy rảnh", detail: "Không cần làm gì."))
        #expect(scene(.busy).status == MenuStatus(tone: .working, title: "Máy chạy hết công suất", detail: "Queue chờ RAM. Không cần làm gì."))
        #expect(scene(.yoursFirst).status == MenuStatus(tone: .act, title: "Job của bạn chờ RAM", detail: "Thiếu 0,6 GB RAM · tắt watchman là đủ."))
        #expect(scene(.yoursFourth).status == MenuStatus(tone: .working, title: "Máy đang chạy job", detail: "Job của bạn chờ RAM · thiếu 3,8 GB."))
        #expect(scene(.cleanup).status == MenuStatus(tone: .ok, title: "Máy ổn", detail: "Nên tắt 2 thứ, đang giữ 2,2 GB RAM.", brief: "Nên tắt 2 thứ."), "and nothing about Spotlight, which nobody can stop: it has its own line")
        #expect(scene(.tight).status == MenuStatus(tone: .critical, title: "Máy thiếu RAM", detail: "hog đang cho 1 job nghỉ · nên tắt watchman, giữ 1,8 GB.", brief: "hog đang cho 1 job nghỉ · nên tắt watchman."))
        #expect(scene(.yoursFirst, .en).status == MenuStatus(tone: .act, title: "Your job is waiting for RAM", detail: "0.6 GB of RAM short · stopping watchman is enough."))
        #expect(scene(.tight, .en).status.detail == "hog paused 1 job · stop watchman, 1.8 GB.")
    }

    @Test func whatIsLeftAndWhatIsMissingAreTheSumOfTheNumbersShown() throws {
        for s in MenuModel.Scene.allCases {
            let m = scene(s).meters
            let (available, kept, claimed, room) = try (#require(m.availableGb), #require(m.keptGb), #require(m.claimedGb), #require(m.roomGb))
            #expect(room == (available < m.safeFloorGb ? 0 : max(0, MenuRoom.shown(available - kept - claimed))), "\(s)")
            for job in scene(s).queue.waiting {
                guard case .short(let card)? = job.slot else { continue }
                // With nothing left the sum is below nothing, and that much has to come free as well.
                #expect(card.shortGb > 0 && (card.roomGb > 0 ? card.shortGb == MenuRoom.shown(card.askedGb - card.roomGb) : card.shortGb > card.askedGb), "\(s) \(job.title)")
            }
        }
        let busy = scene(.busy)
        #expect(busy.meters.claimedGb == 3.0 && busy.queue.roomGb == 0)
        #expect(busy.queue.commonReason == MenuPoint("Chưa còn chỗ", "· khả dụng 6,2 GB − chừa cho máy 4,8 GB − job đang chạy đặt trước 3 GB."))
        #expect(busy.meters.ram.points[1] == MenuPoint("hog quyết theo số này:", "trừ 4,8 GB chừa cho máy, 3 GB job đang chạy đặt trước, còn nhận được 0 GB."))
        #expect(scene(.tight).queue.commonReason == MenuPoint("RAM khả dụng 2,9 GB, dưới mức an toàn 3,2 GB", "· hog cho 1 job nghỉ, chưa nhận thêm job."))
        #expect(scene(.yoursFourth).queue.roomGb == 1.2, "only the person's own running job counts against the person's job: 6,9 − 4,8 − 0,9")
    }

    @Test func aJobSomebodyWaitsForSaysWhatItIsShortOfAndWhatWouldHelp() throws {
        let first = try #require(scene(.yoursFirst).queue.waiting.first)
        guard case .short(let card)? = first.slot else { Issue.record("\(String(describing: first.slot))"); return }
        #expect(first.owner == .you && card.shortGb == 0.6 && card.roomGb == 0.9 && card.text.plain == "Có 0,9 GB / cần 1,5 GB · đủ là tự chạy." && card.text.filter(\.bold).map(\.text) == ["0,9 GB", "1,5 GB"])
        #expect(card.fix?.cleanupId == "watchman" && card.fix?.isEnough == true && card.fix?.text.plain == "Tắt watchman là đủ (thêm chừng 0,8 GB)." && card.fix?.text.filter(\.bold) == [MenuRun("watchman", bold: true)])
        #expect(first.explain.map(\.text) == ["khả dụng 4,9 GB − chừa 4 GB cho macOS và app = còn nhận được 0,9 GB", "· thiếu 0,6 GB."])
        #expect(first.notes == ["Chừa 4 GB thay vì 4,8 GB vì job số 1 đã chờ hơn 1 phút.", "Job của bạn chỉ trừ phần job của chính bạn đã đặt trước."])

        let tight = try #require(scene(.tight).queue.waiting.first)
        guard case .short(let short)? = tight.slot else { Issue.record("\(String(describing: tight.slot))"); return }
        #expect(short.roomGb == 0 && short.fix?.isEnough == false && short.fix?.text.plain == "Tắt watchman thêm chừng 0,8 GB, chưa đủ.", "below the floor stopping one thing does not open the door")

        let fourth = scene(.yoursFourth).queue.waiting
        guard case .short(let big)? = fourth[0].slot else { Issue.record("\(String(describing: fourth[0].slot))"); return }
        #expect(big.fix == nil && big.holder == MenuPoint("Jest · photo-app", "đang dùng 1,3 GB, xong là trả."), "nothing to stop: who holds the memory")
        #expect(fourth[3].slot == .button(QueueButton(ask: .first, losesWork: false)) && fourth[3].notes.last == "Đứng sau 3 job.")
    }

    @Test func aJobOfASessionThatWorksAloneGetsAButtonAndNoCard() {
        let busy = scene(.busy).queue
        #expect(busy.waiting.allSatisfy { $0.slot == .button(QueueButton(ask: .first, losesWork: false)) && $0.owner == .unattended })
        #expect(busy.waiting[3].overLimit == "hết hạn mức 8 GB" && busy.waiting[3].explain.first?.text == "job đang chạy xin 6,8 GB + job này 5 GB = 11,8 GB > 8 GB")
        #expect(busy.summary == "3 đang chạy · 7 chờ" && busy.yours == .init(running: 0, waiting: 0))
        #expect(busy.running[2].notes == ["Job này cần máy yên nên hog cho job khác vào chậm hơn."] && busy.running[0].stop?.points.first == MenuPoint("Mất:", "2:14 đã chạy. Phải chạy lại từ đầu."))
        let tight = scene(.tight).queue
        #expect(tight.paused.first?.slot == .button(QueueButton(ask: .resume, losesWork: false)) && tight.summary == "1 đang chạy · 1 đang nghỉ · 2 chờ" && scene(.yoursFirst).queue.yours?.waiting == 1)
        #expect(scene(.idle).queue.emptyText == "Không có job nặng nào. hog đang theo dõi 2 Claude session: bạn và 1 session tự chạy." && scene(.idle).queue.summary == "trống")
        #expect(scene(.idle, .en).queue.emptyText == "No heavy jobs. hog is watching 2 Claude sessions: yours and 1 unattended.")
    }

    @Test func aSceneComesBackFromAFileAsItWas() throws {
        for s in MenuModel.Scene.allCases {
            for lang in Lang.allCases {
                let m = scene(s, lang)
                #expect(try MenuModel.load(m.json()) == m, "\(s) \(lang)")
            }
        }
        let later = now.addingTimeInterval(3600), moved = try MenuModel.load(scene(.yoursFirst).json(), at: later)
        #expect(moved.takenAt == later && moved.queue.waiting.first?.since == later.addingTimeInterval(-492), "eight minutes of waiting are eight minutes again")
    }

    @Test func numbersReadTheSameEverywhere() {
        #expect(MenuText.gb(0.6, .vi) == "0,6 GB" && MenuText.gb(1.5, .vi) == "1,5 GB" && MenuText.gb(1.5, .en) == "1.5 GB" && MenuText.gb(0, .vi) == "0 GB" && MenuText.gb(0.024, .vi) == "0 GB")
        #expect(Format.gb(0.6, .vi) == "614 MB" && Format.gb(0.7, .en) == "717 MB" && Format.bytes(700 << 20, .vi) == "700 MB" && Format.bytes(1003 << 20, .vi) == "1 GB" && Format.gb(1.5, .vi) == "1,5 GB", "measured: as Activity Monitor says it")
        #expect(MenuText.gb(.nan, .vi) == "–" && MenuText.gb(-1, .vi) == "0 GB" && MenuText.gb(0.996, .vi) == "1 GB")
        #expect(MenuText.clock(492) == "8:12" && MenuText.clock(5) == "0:05" && MenuText.clock(-3) == "0:00" && MenuText.clock(.infinity) == "0:00")
        #expect(MenuText.percent(18, .vi) == "18 %" && MenuText.percent(2, .vi) == "2 %" && MenuText.percent(3.5, .vi) == "4 %" && MenuText.percent(1.4, .en) == "1 %" && MenuText.percent(99.6, .vi) == "100 %")
        #expect(MenuText.percent(0, .vi) == "0 %" && MenuText.percent(0.6, .vi) == "<1 %" && MenuText.percent(0.04, .vi) == "0 %" && MenuText.percent(-2, .vi) == "0 %" && MenuText.percent(.nan, .vi) == "–")
        #expect(MenuMeters.swapLevel(0) == .ok && MenuMeters.swapLevel(2 << 30) == .mid && MenuMeters.swapLevel(5 << 30) == .critical)
    }

    /// `HOG_WRITE_SCENES=<folder>`: writes each scene there as `<scene>.json`, for drawing the app from a file (`MenuModel.load`).
    @Test func writesTheScenesWhereAsked() throws {
        guard let folder = ProcessInfo.processInfo.environment["HOG_WRITE_SCENES"], !folder.isEmpty else { return }
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        for s in MenuModel.Scene.allCases { try scene(s).json().write(to: URL(fileURLWithPath: folder).appendingPathComponent("\(s.rawValue).json"), options: .atomic) }
    }
}

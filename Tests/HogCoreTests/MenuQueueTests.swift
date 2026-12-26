import Foundation
import Testing
@testable import HogCore

/// The queue as the menu shows it, from made-up tickets through the queue's own rules: the six moments of the design, and what a ticket of an older hog or another tool gives.
@Suite struct MenuQueueTests {
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    var nowMs: Double { now.timeIntervalSince1970 * 1000 }

    /// Somebody is at the machine all day, some sessions work alone, and heavy jobs may hold 8 of 16 GB: 4,8 GB kept back, the brake at 3,2 GB.
    var busy: QueuePolicy {
        var p = QueuePolicy()
        p.busyHours = .init(days: Array(0...6), ranges: [["00:00", "24:00"]])
        p.busy = QueueLimits(budgetPct: 50, keepFreePct: 30, brakePct: 20)
        p.unattended = ["/work/agents"]
        return p
    }

    /// `alone`: a session that works on its own asked for it, so it stands behind (`Courtesy.behind`). `ago`: seconds since it was asked for, or since it started.
    func ticket(_ id: Int32, _ state: Ticket.State = .waiting, ram: Double, used: Double? = nil, alone: Bool? = true, ago: Double = 30, front: Double? = nil, frozen: Bool? = nil, name: String = "swift test",
                project: String? = "photo-app", tool: String? = "swift test") -> Ticket {
        var t = Ticket(id: id, state: state, rank: alone == true ? 1 + Courtesy.behind : 1, at: nowMs - ago * 1000, ram: ram, name: name, place: "hub", since: state == .running ? nowMs - ago * 1000 : nil, used: used,
                       frozen: frozen, by: "hog")
        (t.unattended, t.project, t.tool, t.front) = (alone, project, tool, front.map { nowMs - $0 * 1000 })
        if state == .running { t.root = ProcessMark(pid: id + 1000, sec: 0, usec: 0) }
        return t
    }
    func machine(freeGb: Double?, pressure: Int = 1, cpuIdle: Double? = 90) -> MachineState { MachineState(totalGb: 16, freePct: freeGb.map { $0 / 16 * 100 }, pressure: pressure, cpuIdlePct: cpuIdle, diskFreeGb: 100) }
    func overview(_ tickets: [Ticket], _ m: MachineState, _ policy: QueuePolicy? = nil, off: Date? = nil) -> QueueOverview {
        QueueOverview.make(tickets: tickets, machine: m, policy: policy ?? busy, at: now, offUntil: off, lang: .vi)
    }
    func menu(_ tickets: [Ticket], _ m: MachineState, _ policy: QueuePolicy? = nil, cleanups: [MenuCleanup] = [], lang: Lang = .vi) -> MenuQueue {
        MenuQueue.make(QueueOverview.make(tickets: tickets, machine: m, policy: policy ?? busy, at: now, lang: lang), cleanups: cleanups, sessions: MenuSessions(all: 5, unattended: 4), at: now, lang: lang)
    }
    /// `gb`: what it holds; `gain`: how much more is available once it is gone, all of it when nothing is said.
    func cleanup(_ id: String, gb: Double?, gain: Double? = nil) -> MenuCleanup {
        func bytes(_ gb: Double?) -> Int64? { gb.map { Int64($0 * 1_073_741_824) } }
        return MenuCleanup(id: id, name: id, tag: .noClients, tagText: "0 client", detail: "", bytes: bytes(gb), pids: [1], what: MenuPoint(nil, ""), loses: MenuPoint(nil, ""), losesNothing: true, gainBytes: bytes(gain ?? gb))
    }
    let first = QueueButton(ask: .first, losesWork: false)

    // MARK: the six moments

    /// "Thiếu 1 GB", and 2,9 were missing: whoever cleaned up 1 GB waited all the same.
    @Test func whatIsMissingIsCountedFromBelowNothing() {
        let room = MenuRoom(availableGb: 6.2, keptGb: 4.8, claimedGb: 3.3, floorGb: 3.2)
        #expect(room.leftGb == -1.9 && room.roomGb == 0 && room.shortGb(asked: 1) == 2.9 && MenuText.shortCard(room, asked: 1, .vi).plain == "Còn thiếu 2,9 GB · đủ là tự chạy.")
        #expect(MenuText.shortCard(room, asked: 1, .en).plain == "Still 2.9 GB short · starts once it fits.")
        let low = MenuRoom(availableGb: 2.9, keptGb: 2, claimedGb: 0, floorGb: 3.2)
        #expect(low.roomGb == 0 && low.shortGb(asked: 0.5) == 0.3, "the sum has room for it, and below the floor nothing gets in")
        #expect(MenuRoom(availableGb: 6, keptGb: 4, claimedGb: 0, floorGb: 3.2).shortGb(asked: 1.5) == 0)
        #expect(MenuText.overLimitShort(asked: 5, budget: 8, .vi) == "hết hạn mức 8 GB" && MenuText.overLimitShort(asked: 40, budget: 8, .vi) == "vượt hạn mức 8 GB" && MenuText.overLimitShort(asked: 5, budget: 8, .en) == "8 GB limit used up")
        #expect(MenuText.clock(3599) == "59:59" && MenuText.clock(3600) == "1h00" && MenuText.clock(5460) == "1h31")
        #expect("macOS báo".capitalizedFirst == "macOS báo" && "queue chờ".capitalizedFirst == "Queue chờ" && "iOS".capitalizedFirst == "iOS" && "CPU cao".uncapitalizedFirst == "CPU cao" && "Thứ đã".uncapitalizedFirst == "thứ đã")
    }

    @Test func idleNothingQueued() {
        let q = menu([], machine(freeGb: 9.6))
        #expect(q.isEmpty && q.summary == "trống" && q.yours == .init(running: 0, waiting: 0) && q.roomGb == nil && q.commonReason == nil)
        #expect(q.emptyText == "Không có job nặng nào. hog đang theo dõi 5 Claude session: bạn và 4 session tự chạy.")
        #expect(menu([], machine(freeGb: 9.6), QueuePolicy()).yours == nil, "no session works alone here: nothing is anybody's")
    }

    @Test func busyTenJobsOfSessionsThatWorkAlone() throws {
        let running = [ticket(1, .running, ram: 2.4, used: 1.1), ticket(2, .running, ram: 2.6, used: 1.1), ticket(3, .running, ram: 1.8, used: 1.6)]
        let waiting = [ticket(11, ram: 1, ago: 57), ticket(12, ram: 1.5, ago: 53), ticket(13, ram: 3, ago: 50), ticket(14, ram: 5, ago: 40)]
        let q = menu(running + waiting, machine(freeGb: 6.2))
        #expect(q.summary == "3 đang chạy · 4 chờ" && q.roomGb == 0 && q.yours == .init(running: 0, waiting: 0))
        #expect(q.commonReason == MenuPoint("Chưa còn chỗ", "· khả dụng 6,2 GB − chừa cho máy 4,8 GB − job đang chạy đặt trước 3 GB."))
        #expect(q.waiting[0].slot == .button(first) && q.waiting[0].owner == .unattended && q.waiting[0].title == "swift test · photo-app", "first in line, and the queue's share keeps it out: pressing does something")
        #expect(q.waiting[0].explain.map(\.text) == ["khả dụng 6,2 GB − chừa 4,8 GB cho macOS và app − 3 GB job đang chạy đã đặt trước = −1,6 GB, chưa còn chỗ", "· thiếu 2,6 GB."], "1,6 below nothing, and the 1 it needs")
        let big = q.waiting[3]
        #expect(big.overLimit == "hết hạn mức 8 GB" && big.slot == .button(first) && big.explain.first == MenuPoint("Vượt hạn mức job nặng:", "job đang chạy xin 6,8 GB + job này 5 GB = 11,8 GB > 8 GB"))
        #expect(big.explain.last?.text == "8 GB là phần hog dành cho job nặng lúc có người ngồi máy. Bấm Chạy trước thì bỏ hạn mức này.")
        #expect(q.running[0].explain == [MenuPoint("Đang giữ 1,1 GB", "(xin 2,4 GB). Xong là trả RAM cho queue.")] && q.running[0].rootPid == 1001 && q.running[0].buttons == [QueueButton(ask: .cancel, losesWork: true)])
        #expect(q.running[0].stop?.title == "Dừng swift test · photo-app?" && q.running[0].stop?.points.map(\.text) == ["0:30 đã chạy. Phải chạy lại từ đầu.", "trả 1,1 GB RAM cho queue.", "Đây là job của một session tự chạy: session đó nhận lỗi và có thể chạy lại."])
    }

    @Test func yoursFirstAndSixHundredMegabytesShort() throws {
        let tickets = [ticket(1, .running, ram: 2.4, used: 1.4), ticket(2, .running, ram: 2.6, used: 1.5),
                       ticket(21, ram: 1.5, alone: false, ago: 492, front: 100, name: "go test ./... -race", project: "api", tool: "Go test"), ticket(13, ram: 3, ago: 1068)]
        let q = menu(tickets, machine(freeGb: 4.9, pressure: 2), cleanups: [cleanup("watchman", gb: 1.8)])
        let mine = try #require(q.waiting.first)
        #expect(mine.id == 21 && mine.owner == .you && mine.title == "Go test · api" && mine.note == "./... -race" && q.yours == .init(running: 0, waiting: 1))
        #expect(mine.wait?.kind == "room" && mine.buttons == [QueueButton(ask: .cancel, losesWork: false)] && mine.stop == nil)
        guard case .short(let card)? = mine.slot else { Issue.record("\(String(describing: mine.slot))"); return }
        #expect(card.shortGb == 0.6 && card.roomGb == 0.9 && card.askedGb == 1.5 && card.text.plain == "Có 0,9 GB / cần 1,5 GB · đủ là tự chạy.")
        #expect(card.fix?.cleanupId == "watchman" && card.fix?.isEnough == true && card.fix?.text.plain == "Tắt watchman là đủ (thêm chừng 1,8 GB).")
        #expect(mine.explain.map(\.text) == ["khả dụng 4,9 GB − chừa 4 GB cho macOS và app = còn nhận được 0,9 GB", "· thiếu 0,6 GB."])
        #expect(mine.notes == ["Chừa 4 GB thay vì 4,8 GB vì job số 1 đã chờ hơn 1 phút.", "Job của bạn chỉ trừ phần job của chính bạn đã đặt trước."])
        #expect(q.roomGb == 0.9 && q.commonReason == nil, "there is something to give, only not enough for this one")
        let theirs = q.waiting[1]
        #expect(theirs.slot == .button(first) && theirs.notes.contains("Memory pressure cao: session tự chạy chừa thêm 1,6 GB."), "\(theirs.notes)")
        #expect(menu(tickets, machine(freeGb: 4.9, pressure: 2), lang: .en).waiting[0].notes == ["4 GB kept instead of 4.8 GB: the first job has waited over a minute.", "Your job only counts what your own running jobs reserved."])
    }

    @Test func yoursFourAndTheHeadOfTheLineIsBig() throws {
        let tickets = [ticket(1, .running, ram: 2.4, used: 1.3, ago: 95, name: "jest", tool: "Jest"), ticket(2, .running, ram: 2.0, used: 1.1, alone: false, name: "go test ./... -race", project: "api", tool: "Go test"),
                       ticket(31, ram: 5, alone: false, ago: 48, project: "mobile-app", tool: "Gradle"), ticket(32, ram: 3.5, alone: false, ago: 41, project: "mobile-app", tool: "Jest"),
                       ticket(33, ram: 2.5, alone: false, ago: 33, project: "web-admin", tool: "Vite"), ticket(15, ram: 3, ago: 33)]
        let q = menu(tickets, machine(freeGb: 6.9))
        #expect(q.yours == .init(running: 1, waiting: 3) && q.roomGb == 1.2, "only the person's own running job counts against the person's: 6,9 − 4,8 − 0,9")
        guard case .short(let card)? = q.waiting[0].slot else { Issue.record("\(String(describing: q.waiting[0].slot))"); return }
        #expect(card.shortGb == 3.8 && card.fix == nil && card.holder == MenuPoint("Jest · photo-app", "đang dùng 1,3 GB, xong là trả."))
        #expect(q.waiting[2].slot == .button(first) && q.waiting[2].owner == .you && q.waiting[2].notes.last == "Đứng sau 2 job.", "behind others, it can be put first whoever it belongs to")
        #expect(q.waiting[3].owner == .unattended && q.waiting.map(\.id) == [31, 32, 33, 15], "the person's jobs go before those of sessions that work alone")
        #expect(q.commonReason == nil)
    }

    @Test func cleanupOneJobRunsAndNobodyWaits() {
        let q = menu([ticket(1, .running, ram: 1.2, used: 0.7, ago: 26, name: "jest src/features/editor", tool: "Jest")], machine(freeGb: 7.4))
        #expect(q.summary == "1 đang chạy · 0 chờ" && q.waiting.isEmpty && q.roomGb == nil && q.emptyText == nil && q.running[0].slot == nil && q.running[0].note == "src/features/editor")
        #expect(q.running[0].explain == [MenuPoint("Đang giữ 717 MB", "(xin 1,2 GB). Xong là trả RAM cho queue.")])
    }

    @Test func tightBelowTheFloorAJobIsPaused() throws {
        let tickets = [ticket(1, .running, ram: 1.5, used: 1.2, ago: 187, name: "jest --ci", project: "shop", tool: "Jest"), ticket(2, .running, ram: 3.5, used: 3.1, ago: 80, frozen: true, name: "swift build -c release", tool: "swift build"),
                       ticket(21, ram: 1.5, alone: false, ago: 145, name: "go test ./... -race", project: "api", tool: "Go test"), ticket(15, ram: 3, ago: 333)]
        let q = menu(tickets, machine(freeGb: 2.9, pressure: 2), cleanups: [cleanup("watchman", gb: 1.8)])
        #expect(q.summary == "1 đang chạy · 1 đang nghỉ · 2 chờ" && q.pausedHeldGb == 3.1 && q.roomGb == 0)
        #expect(q.commonReason == MenuPoint("RAM khả dụng 2,9 GB, dưới mức an toàn 3,2 GB", "· hog cho 1 job nghỉ, chưa nhận thêm job."))
        let paused = try #require(q.paused.first)
        #expect(paused.slot == .button(QueueButton(ask: .resume, losesWork: false)) && paused.title == "swift build · photo-app" && paused.explain.first?.lead == "hog cho nghỉ (SIGSTOP)")
        #expect(paused.explain.first?.text.contains("dưới mức an toàn 3,2 GB") == true && paused.explain.first?.text.contains("(3,1 GB)") == true)
        guard case .short(let card)? = q.waiting[0].slot else { Issue.record("\(String(describing: q.waiting[0].slot))"); return }
        #expect(card.shortGb == 3.4 && card.roomGb == 0 && card.fix?.isEnough == false && card.fix?.text.plain == "Tắt watchman thêm chừng 1,8 GB, chưa đủ.", "2,9 − 4,8, and the 1,5 it needs: more than the 1,8 of watchman")
        #expect(card.text.plain == "Còn thiếu 3,4 GB · đủ là tự chạy.")
        #expect(q.waiting[0].explain.first?.text == "khả dụng 2,9 GB − chừa 4,8 GB cho macOS và app = −1,9 GB, chưa còn chỗ", "what it is short of can be added up on the page")
        // Without the person's job in front of it, the paused one is what the next of them waits for.
        let theirs = try #require(menu(tickets.filter { $0.id != 21 }, machine(freeGb: 2.9, pressure: 2)).waiting.first)
        #expect(theirs.wait?.kind == "paused" && theirs.slot == .button(first) && theirs.notes.last == "\"swift build -c release\" đang tạm dừng chờ đủ RAM, việc đó chạy tiếp trước.", "\(theirs.notes)")
    }

    /// hog stops it, because somebody pressed the button or for a reason of its own: everything of it stands still on its way out. That is not a machine that is short of memory.
    @Test func aJobOnItsWayOutIsNotPaused() throws {
        var out = ticket(1, .running, ram: 2.4, used: 1.4, ago: 187, frozen: true, name: "jest --ci", project: "shop", tool: "Jest")
        (out.leaving, out.calm, out.over) = (nowMs - 2000, true, true)
        let q = menu([out, ticket(2, .running, ram: 1.8, used: 0.7)], machine(freeGb: 9.6)), job = try #require(q.running.first)
        #expect(q.paused.isEmpty && q.summary == "2 đang chạy · 0 chờ" && q.running.map(\.isLeaving) == [true, false])
        #expect(job.buttons.isEmpty && job.slot == nil && job.stop == nil && job.notes.isEmpty && job.explain.map(\.lead) == ["hog đang dừng job này."], "there is nothing left to press")
        let model = MenuModel.make(scan: nil, queue: overview([out], machine(freeGb: 9.6)), at: now, lang: .vi)
        #expect(model.status.title == "Máy đang chạy job" && model.status.tone == .working, "\(model.status)")
        out.leaving = nil
        #expect(MenuModel.make(scan: nil, queue: overview([out], machine(freeGb: 9.6)), at: now, lang: .vi).status == MenuStatus(tone: .working, title: "hog đang cho 1 job nghỉ", detail: "Đủ RAM là tự chạy tiếp."),
                "paused, and the memory is back: nothing to be alarmed about")
        #expect(MenuModel.make(scan: nil, queue: overview([out], machine(freeGb: 2.9)), at: now, lang: .vi).status.title == "Máy thiếu RAM")
    }

    /// The memory may be somebody else's: then hog has nothing to pause, and only keeps new ones out.
    @Test func belowTheFloorWithNothingPausedItDoesNotCountNone() {
        let waits = ticket(15, ram: 3, ago: 333), low = machine(freeGb: 2.9)
        #expect(menu([waits], low).commonReason == MenuPoint("RAM khả dụng 2,9 GB, dưới mức an toàn 3,2 GB", "· hog chưa nhận thêm job."))
        #expect(menu([waits], low, lang: .en).commonReason?.text == "· hog takes no new jobs.")
    }

    /// Paused because it was growing too fast, or RAM is back above the line and not yet enough to go on: "it fell below" is not what the number next to it says.
    @Test func whyAJobIsPausedFitsTheNumberNextToIt() throws {
        let paused = ticket(2, .running, ram: 3.5, used: 3.1, ago: 80, frozen: true)
        func why(_ freeGb: Double) throws -> String { try #require(menu([paused], machine(freeGb: freeGb)).paused.first?.explain.first).text }
        #expect(try why(2.9).hasPrefix("vì RAM khả dụng xuống dưới mức an toàn 3,2 GB. Chưa mất gì"))
        #expect(try why(5.1).hasPrefix("để máy không cạn RAM. Chưa mất gì"))
        #expect(try why(2.9).contains("nghỉ quá \(Int(JobGuard.maxPauseMinutes)) phút, thì hog dừng hẳn và báo bạn."), "it does not wait for ever, and says so")
    }

    /// What a program holds is mostly compressed or swapped out, and what is not counts as available already: 1,8 GB held gave 0,8 GB more, and the job that was told "is enough" went on waiting.
    @Test func whatHelpsIsWhatBecomesAvailableAndNotWhatItHolds() throws {
        let room = MenuRoom(availableGb: 4.9, keptGb: 4, claimedGb: 0, floorGb: 3.2)  // 0,6 short for 1,5
        func fix(_ all: [MenuCleanup], asked: Double = 1.5, _ lang: Lang = .vi) -> MenuQueue.Fix? { MenuAdvice.fix(room, asked: asked, cleanups: all, lang) }
        #expect(fix([cleanup("watchman", gb: 1.8, gain: 0.8)])?.text.plain == "Tắt watchman là đủ (thêm chừng 0,8 GB)." && fix([cleanup("watchman", gb: 1.8, gain: 0.8)])?.isEnough == true)
        #expect(fix([cleanup("watchman", gb: 1.8, gain: 0.5)])?.text.plain == "Tắt watchman thêm chừng 0,5 GB, chưa đủ.")
        #expect(fix([cleanup("watchman", gb: 1.8, gain: 0.58)])?.isEnough == false, "never rounded up to what is missing")
        #expect(fix([cleanup("watchman", gb: 1.8, gain: 0.02)]) == nil, "all of it lies in RAM: stopping it lets nobody in")
        var unknown = cleanup("watchman", gb: 1.8)
        unknown.gainBytes = nil
        #expect(fix([unknown]) == nil, "not measured, so nothing is promised")
        #expect(fix([cleanup("a", gb: 3, gain: 0.3), cleanup("b", gb: 1, gain: 0.9), cleanup("c", gb: 2, gain: 0.7)])?.cleanupId == "b", "the first in the list that is enough")
        #expect(fix([cleanup("a", gb: 3, gain: 0.3), cleanup("b", gb: 1, gain: 0.5)])?.cleanupId == "b", "none is: the one that gives most, not the biggest")
        #expect(fix([cleanup("b", gb: 1, gain: 0.9)], asked: 0.5) == nil && fix([cleanup("b", gb: 1, gain: 0.9)], .en)?.text.plain == "Stopping b is enough (about 0.9 GB more).")
        #expect(fix([cleanup("b", gb: 1, gain: 0.4)], .en)?.text.plain == "Stopping b gives about 0.4 GB more, not enough.")
    }

    /// The line at the top speaks of the first in line, also where that has a button and no card: a job of a session that works alone, and any job outside the hours.
    @Test func whatTheFirstInLineIsShortOfIsKnownWhateverStandsAtTheEndOfItsLine() throws {
        let theirs = menu([ticket(1, .running, ram: 2, used: 2), ticket(11, ram: 3, ago: 40), ticket(12, ram: 1, ago: 30)], machine(freeGb: 7), cleanups: [cleanup("watchman", gb: 1.8, gain: 1)])
        let first = try #require(theirs.waiting.first)
        #expect(first.slot == .button(self.first) && first.owner == .unattended && first.shortOf?.shortGb == 0.8 && first.shortOf?.fix?.isEnough == true && theirs.waiting[1].shortOf == nil)
        let model = MenuModel.make(scan: nil, queue: overview([ticket(11, ram: 9, ago: 40)], machine(freeGb: 7)), at: now, lang: .vi)
        #expect(model.queue.waiting.first?.shortOf == nil || model.status.title != "Queue chờ RAM", "nothing to stop: nothing to do")
    }

    /// The limit is used up while most of the memory is free: that is not waiting for memory, and stopping something would not help.
    @Test func whatWaitsForTheLimitIsNotSaidToWaitForMemory() throws {
        let tickets = [ticket(1, .running, ram: 6.8, used: 1), ticket(14, ram: 5, ago: 40)], q = overview(tickets, machine(freeGb: 14)), big = cleanup("watchman", gb: 1.8, gain: 0.8)
        let first = try #require(menu(tickets, machine(freeGb: 14), cleanups: [big]).waiting.first)
        let wait = try #require(first.wait)
        #expect(wait.kind == "budget" && first.shortOf == nil && MenuText.waitsFor(wait, .vi) == "Chờ hạn mức")
        let made = MenuQueue.make(q, cleanups: [big], at: now, lang: .vi)
        func status(_ lang: Lang, _ queue: MenuQueue) -> MenuStatus {
            MenuStatus.make(availableGb: 14, floorGb: 3.2, pressure: .normal, cpuBusyPct: 20, usage: MenuUsage(rows: []), queue: queue, cleanups: [big], notices: [], lang: lang)
        }
        #expect(status(.vi, made) == MenuStatus(tone: .working, title: "Máy đang chạy job", detail: "Queue chờ lượt · hết hạn mức 8 GB."))
        #expect(status(.en, MenuQueue.make(q, cleanups: [big], at: now, lang: .en)).detail == "Queue is waiting · 8 GB limit used up.")
    }

    @Test func whileMacOSReportsPressureEnoughIsNotCalledEnough() throws {
        let waits = menu([ticket(1, .running, ram: 1, used: 1), ticket(11, ram: 1, ago: 40)], machine(freeGb: 12, pressure: 4)), first = try #require(waits.waiting.first)
        #expect(first.wait?.kind == "pressure" && first.explain.count == 1 && first.explain[0].lead == "macOS báo memory pressure cao:" && first.shortOf == nil, "\(first.explain)")
    }

    @Test func aPausedJobOfThePersonIsNotCalledRunning() {
        let q = menu([ticket(2, .running, ram: 3, used: 2, alone: false, frozen: true), ticket(21, ram: 1.5, alone: false, ago: 20)], machine(freeGb: 2.9))
        #expect(q.yours == .init(running: 0, paused: 1, waiting: 1), "\(String(describing: q.yours))")
    }

    // MARK: the sum

    @Test func theSumShownIsTheOneTheQueueDecidedOn() {
        let tickets = [ticket(1, .running, ram: 2.4, used: 1.4), ticket(2, .running, ram: 2.0, used: 1.1, alone: false), ticket(21, ram: 1.5, alone: false, ago: 492, front: 100), ticket(13, ram: 3, ago: 1068), ticket(14, ram: 1.2, ago: 20)]
        for (free, pressure) in [(4.9, 2), (6.2, 1), (2.9, 2), (9.0, 1), (5.37, 2)] {
            let o = overview(tickets, machine(freeGb: free, pressure: pressure))
            for c in o.waiting {
                guard case .room(let asked, let freeGb, let kept, let claimed)? = c.reason, let sum = c.sum else { continue }
                #expect(asked == c.askedGb && freeGb == sum.freeGb && kept == sum.keptGb && claimed == sum.claimedGb, "\(c.id) at \(free): \(sum)")
                #expect(sum.keptGb == sum.usualKeptGb - sum.patientGb + sum.warnedGb)
                let room = MenuRoom(sum, shortOf: asked), short = room.shortGb(asked: asked)
                func with(_ gb: Double) -> MenuRoom { MenuRoom(availableGb: room.availableGb + gb, keptGb: room.keptGb, claimedGb: room.claimedGb, floorGb: room.floorGb) }
                #expect(short > 0, "whoever waits for memory is shown to be short of some")
                #expect(!with(short).isBelowFloor && with(short).roomGb >= MenuRoom.shown(asked) && with(short).shortGb(asked: asked) == 0, "with that much more it gets in: \(c.id) at \(free)")
                #expect(with(short - 0.1).isBelowFloor || with(short - 0.1).roomGb < MenuRoom.shown(asked), "and not with less")
            }
            #expect(o.sum == o.waiting.first?.sum)
        }
        #expect(overview(tickets, machine(freeGb: nil)).waiting.allSatisfy { $0.sum == nil } && menu(tickets, machine(freeGb: nil)).roomGb == nil, "not measured is not 0")
        #expect(overview([], machine(freeGb: 9.6)).sum?.keptGb == 4.8, "nobody waits: the sum of an ordinary job, for the tile")
    }

    @Test func roundedNumbersNeverHideWhatIsMissing() {
        #expect(WaitReason.room(asked: 1.5, free: 4.94, kept: 4.0, claimed: 0).shortGb() == 0.6 && WaitReason.room(asked: 1.5, free: 4.94, kept: 4.0, claimed: 0).roomGb() == 0.9)
        let close = WaitReason.room(asked: 1.5, free: 5.52, kept: 4.0, claimed: 0.04)
        #expect(close.shortGb() == 0.1 && close.roomGb() == 1.4, "5,5 − 4,0 would read as enough: a tenth less is shown")
        #expect(WaitReason.room(asked: 1.5, free: 2.9, kept: 4.8, claimed: 0).shortGb(floorGb: 3.2) == 3.4 && WaitReason.cpu(idle: 3).shortGb() == nil && WaitReason.behind(2).roomGb() == nil)
    }

    // MARK: buttons

    @Test func aButtonIsThereOnlyWhenPressingItDoesSomething() {
        func command(_ position: Int, onlyRoom: Bool, wanted: Bool = false) -> QueueOverview.Command {
            var c = QueueOverview.Command(id: 1, name: "swift test", place: "web-app", state: .waiting(position: position), askedGb: 2, since: now)
            (c.onlyRoom, c.isWanted) = (onlyRoom, wanted)
            return c
        }
        func asks(_ c: QueueOverview.Command) -> [QueueControl.Ask] { QueueButton.all(for: c).map(\.ask) }
        #expect(asks(command(1, onlyRoom: true)) == [.cancel], "first in line and only the memory counts: it gets in by itself")
        #expect(asks(command(1, onlyRoom: false)) == [.cancel, .first] && asks(command(2, onlyRoom: true)) == [.cancel, .first])
        #expect(asks(command(1, onlyRoom: false, wanted: true)) == [.cancel] && asks(command(3, onlyRoom: true, wanted: true)) == [.cancel])
    }

    @Test func outsideTheHoursTheQueuesShareKeepsThePersonsJobOutAndAButtonGetsItIn() throws {
        var free = QueuePolicy()
        free.unattended = ["/work/agents"]
        let q = menu([ticket(1, .running, ram: 8, used: 3), ticket(21, ram: 3, alone: false, ago: 20)], machine(freeGb: 12), free)
        #expect(q.waiting[0].wait?.kind == "budget" && q.waiting[0].slot == .button(first) && q.waiting[0].owner == .you, "nobody stands behind at this hour: its own share is what it waits for")
        #expect(q.waiting[0].explain.last?.text == "9,6 GB là phần hog dành cho job nặng lúc máy rảnh. Bấm Chạy ngay thì bỏ hạn mức này.")
        #expect(q.yours?.waiting == 1, "whose it is does not depend on the hour")
    }

    @Test func aJobAPersonPressedSaysWhatItIsShortOfAndWhatWasSkipped() throws {
        var wanted = ticket(13, ram: 3, ago: 300)
        wanted.rank = Admission.rank(firstAt: nowMs - 5000)
        let q = menu([ticket(1, .running, ram: 2.4, used: 1.4), wanted, ticket(21, ram: 1.5, alone: false, ago: 20)], machine(freeGb: 6.0))
        let job = try #require(q.waiting.first)
        #expect(job.id == 13 && job.isWanted && job.buttons.map(\.ask) == [.cancel])
        guard case .short(let card)? = job.slot else { Issue.record("\(String(describing: job.slot))"); return }
        #expect(card.shortGb == 1.8 && card.roomGb == 1.2 && job.notes == ["Đã bấm chạy: bỏ hạn mức, CPU và phần đặt trước."], "6,0 − 4,8, and nothing that others reserved")
    }

    @Test func waitingForTheCPUSaysSoInTheQueuesOwnWords() throws {
        var t = ticket(11, ram: 1, ago: 20)
        t.why = "CPU chỉ còn rảnh 5 % — chờ việc đang chạy nhả bớt"
        let q = menu([ticket(1, .running, ram: 2, used: 2), t], machine(freeGb: 12, cpuIdle: 5))
        #expect(q.waiting[0].wait == .cpu(idle: 5) && q.waiting[0].slot == .button(first))
        #expect(q.waiting[0].explain.first == MenuPoint("RAM đủ:", "khả dụng 12 GB − chừa 4,8 GB cho macOS và app = còn nhận được 7,2 GB") && q.waiting[0].explain.last?.text == "· đủ.")
        #expect(q.waiting[0].notes == ["CPU chỉ còn rảnh 5 % — chờ việc đang chạy nhả bớt."] && q.commonReason == MenuPoint("CPU đang kín", "· còn rảnh 5 %, job nặng chờ."))
    }

    /// Whoever reads the line sees a job before one that has waited for longer.
    @Test func aJobThatPassedOthersSaysWhy() {
        func line(_ quick: Bool, ago: Double) -> MenuQueue {
            var late = ticket(2, ram: 1, alone: nil, ago: ago)
            late.quick = quick ? true : nil
            return menu([ticket(9, .running, ram: 8, used: 8, alone: nil), ticket(1, ram: 2, alone: nil, ago: 100), late], machine(freeGb: 5), QueuePolicy())
        }
        let why = "Xếp trước job tới sớm hơn tối đa 3 phút, vì có session đang đứng chờ nó và job loại này thường xong nhanh."
        #expect(line(true, ago: 5).waiting.map(\.id) == [2, 1] && line(true, ago: 5).waiting[0].notes.contains(why) && !line(true, ago: 5).waiting[1].notes.contains(why))
        #expect(line(false, ago: 5).waiting.map(\.id) == [1, 2] && !line(true, ago: 200).waiting[0].notes.contains(why), "it came first anyway: nothing to explain")
        #expect(MenuText.goesFirst(.vi).count <= 150 && MenuText.goesFirst(.en).count <= 150)
    }

    @Test func whyAJobStandsLastIsWhatItsTicketSays() throws {
        var last = ticket(13, ram: 1, ago: 30)
        last.why = "đứng sau 1 việc (giờ có người ngồi máy: lệnh của phiên khác đi trước)"
        var head = ticket(21, ram: 9, alone: false, ago: 400, front: 300)
        head.why = "cần 9,0 GB"
        let q = menu([ticket(1, .running, ram: 3, used: 1, ago: 500), head, last], machine(freeGb: 8))
        let job = try #require(q.waiting.last)
        guard case .behind? = job.wait else { return }  // the rule may let it past; when it does not, the words are the ticket's
        #expect(job.notes.last == "Đứng sau 1 việc (giờ có người ngồi máy: lệnh của phiên khác đi trước).")
    }

    // MARK: tickets that say less

    @Test func aTicketOfAnOlderHogOrAnotherToolStillGivesAProperLine() throws {
        var old = Ticket(id: 41, rank: 1, at: nowMs - 60_000, ram: 2, name: "swift test --filter Cart", place: "web-app/fix-login", by: "other-tool")
        var said = Ticket(id: 42, rank: 1, at: nowMs - 50_000, ram: 2, name: "web-app: all tests", place: "hub", by: "other-tool")
        var script = Ticket(id: 43, state: .running, rank: 1, at: nowMs - 90_000, ram: 2, name: "bash check.sh test src", place: "", since: nowMs - 80_000, by: "other-tool")
        (old.why, said.why, script.used) = (nil, nil, nil)
        let q = menu([old, said, script], machine(freeGb: 12))
        #expect(q.waiting[0].title == "swift test · web-app" && q.waiting[0].note == "--filter Cart" && q.waiting[0].owner == nil && q.waiting[0].folder == "web-app/fix-login")
        #expect(q.waiting[1].title == "all tests · web-app" && q.waiting[1].note == nil && q.waiting[1].command == "web-app: all tests")
        #expect(q.running[0].title == "Chạy test" && q.running[0].project == nil && q.running[0].folder == nil && q.running[0].usedGb == nil && q.running[0].rootPid == nil)
        #expect(q.running[0].explain == [MenuPoint("Đang chạy", "(xin 2 GB). Xong là trả RAM cho queue.")] && q.running[0].usedGb == nil, "what nobody measured is not 0")
        #expect(q.yours?.running == 0 && q.yours?.waiting == 0, "nobody said whose they are: not counted as the person's")
        #expect(q.running[0].stop?.points.count == 1, "nothing is said about what stopping gives back, or whose it is")
    }

    @Test func whatFollowsTheToolIsTheNote() {
        #expect(MenuQueue.arguments(of: "Go test", in: "go test ./... -race") == "./... -race" && MenuQueue.arguments(of: "Jest", in: "jest") == nil)
        #expect(MenuQueue.arguments(of: "Jest", in: "jest --ci && eslint .") == nil && MenuQueue.arguments(of: "ESLint + Jest", in: "eslint . && jest") == nil)
        #expect(MenuQueue.arguments(of: "swift test", in: "swift test --filter Sky") == "--filter Sky")
    }

    @Test func switchedOffNobodyWaitsForRoom() {
        let off = now.addingTimeInterval(1800)
        let q = MenuQueue.make(overview([ticket(1, .running, ram: 8, used: 8), ticket(11, ram: 3)], machine(freeGb: 4), off: off), at: now, lang: .vi)
        #expect(q.summary == "đang tắt" && q.offUntil == off && q.waiting[0].slot == .starting && q.commonReason == nil && q.roomGb == nil)
    }

    // MARK: how many of them are listed

    /// A line of ten pushed what is worth stopping off the screen.
    @Test func aLongLineShowsItsFirstFewAndSaysHowManyMoreThereAre() {
        func line(_ n: Int, yours: Set<Int> = []) -> MenuQueue {
            MenuQueue(waiting: (1...n).map { .init(id: Int32($0), title: "job \($0)", owner: yours.contains($0) ? .you : .unattended, state: .waiting(position: $0), askedGb: 1, since: now, command: "") }, summary: "")
        }
        func ids(_ q: MenuQueue, all: Bool = false, opened: Int32? = nil) -> [Int32] { q.listed(all: all, opened: opened).shown.map(\.id) }
        #expect(ids(line(7)) == [1, 2, 3] && line(7).listed().more == 4)
        #expect(ids(line(3)) == [1, 2, 3] && line(3).listed().more == 0)
        #expect(ids(line(4)) == [1, 2, 3, 4] && line(4).listed().more == 0, "a line that says \"1 more\" takes the room of the one it stands for")
        #expect(ids(line(5)) == [1, 2, 3] && line(5).listed().more == 2)
        // The person's own are never the ones that are left out, nor is the one somebody is reading.
        #expect(ids(line(9, yours: [2, 6])) == [1, 2, 3, 6] && line(9, yours: [2, 6]).listed().more == 5)
        #expect(ids(line(9), opened: 8) == [1, 2, 3, 8] && line(9).listed(opened: 8).more == 5 && ids(line(9), opened: 99) == [1, 2, 3])
        #expect(ids(line(9), all: true) == Array(1...9) && line(9).listed(all: true).more == 0, "asked for")
        #expect(MenuText.moreJobs(4, .vi) == "Xem 4 job nữa" && MenuText.moreJobs(4, .en) == "Show 4 more jobs")
    }

    /// While something runs, "0 chờ" is an answer; with nothing at all there is one word for it.
    @Test func theHeadOfTheQueueCountsWhatIsInIt() {
        func words(_ running: Int = 0, paused: Int = 0, waiting: Int = 0, later: Int = 0, _ lang: Lang = .vi) -> String { MenuText.queueSummary(running: running, paused: paused, waiting: waiting, later: later, isOff: false, lang) }
        #expect(words(1) == "1 đang chạy · 0 chờ" && words(3, waiting: 7) == "3 đang chạy · 7 chờ" && words(1, .en) == "1 running · 0 waiting")
        #expect(words(waiting: 2) == "2 chờ" && words(paused: 1) == "1 đang nghỉ · 0 chờ" && words() == "trống")
        #expect(words(1, later: 2) == "1 đang chạy · 2 chờ lúc vắng" && words(later: 2) == "2 chờ lúc vắng", "those do wait: no 0 next to them")
    }

    @Test func oneThatWaitsUntilNobodyIsThereStandsApartFromTheLine() throws {
        var q = overview([ticket(1, .running, ram: 2.4, used: 1.4), ticket(11, ram: 1, ago: 57), ticket(12, ram: 5, ago: 300, name: "xcodebuild -scheme App", tool: "xcodebuild")], machine(freeGb: 6.2))
        // Even if it were listed first: what it waits for is in its own words, and the sums are those of the one behind it.
        #expect(q.waiting.map(\.id) == [12, 11])
        q.waiting[0].untilAway = true
        q.waiting[0].why = "chờ tới lúc không ai ngồi máy"
        let m = MenuQueue.make(q, at: now, lang: .vi), away = try #require(m.waiting.first)
        #expect(away.untilAway && away.slot == .button(first) && away.explain.isEmpty && away.notes == ["Chờ tới lúc không ai ngồi máy."] && away.overLimit == nil)
        #expect(m.inLine.map(\.id) == [11] && m.summary == "1 đang chạy · 1 chờ · 1 chờ lúc vắng", "it waits, and it is not in the line: the cat says 1 as well")
        #expect(MenuQueue.front(q) == q.waiting[1].sum.map { MenuRoom($0, shortOf: 1) }, "the sum at the top is that of the first that waits for room")
        #expect(MenuText.button(.first, position: nil, losesWork: false, .vi) == "Chạy trước", "its button puts it first, wherever it is listed")
        let status = MenuStatus.make(availableGb: 6.2, floorGb: 3.2, pressure: .normal, cpuBusyPct: 40, usage: nil, queue: MenuQueue.make({ var only = q; only.waiting.removeLast(); return only }(), at: now, lang: .vi),
                                     cleanups: [], notices: [], lang: .vi)
        #expect(status.detail == "Không cần làm gì.", "nothing waits for memory: \(status)")
    }

    @Test func aTicketForWhenNobodyIsThereComesOutApartFromTheLine() throws {
        var away = ticket(12, ram: 5, alone: false, ago: 300, name: "xcodebuild -scheme App", tool: "xcodebuild")
        (away.untilAway, away.why) = (true, "để lúc không ai ngồi máy: tự chạy từ 19:15")
        let q = overview([away, ticket(1, .running, ram: 2.4, used: 1.4), ticket(11, ram: 1, ago: 57)], machine(freeGb: 6.2))
        #expect(q.waiting.map(\.id) == [11, 12] && q.inLine.map(\.id) == [11] && q.waiting.map(\.untilAway) == [false, true], "after the others, though it was asked for first")
        let m = MenuQueue.make(q, at: now, lang: .vi), job = try #require(m.waiting.last)
        #expect(m.inLine.map(\.id) == [11] && job.untilAway && job.slot == .button(first) && job.notes == ["Để lúc không ai ngồi máy: tự chạy từ 19:15."])
        #expect(m.yours?.waiting == 1, "whose it is does not depend on that")
        #expect(overview([away], machine(freeGb: 6.2)).inLine.isEmpty)
    }

    // MARK: advice

    @Test func oneThingToCleanUpThatIsEnoughOrTheBiggestThatIsNot() {
        let room = MenuRoom(availableGb: 4.9, keptGb: 4.0, claimedGb: 0, floorGb: 3.2)
        let all = [cleanup("small", gb: 0.05), cleanup("cache", gb: 0.4), cleanup("watchman", gb: 1.8), cleanup("unknown", gb: nil)]
        #expect(MenuAdvice.fix(room, asked: 1.5, cleanups: all, .vi)?.cleanupId == "watchman" && MenuAdvice.fix(room, asked: 1.5, cleanups: all, .vi)?.isEnough == true)
        #expect(MenuAdvice.fix(room, asked: 1.2, cleanups: all, .vi)?.cleanupId == "cache", "the first that is enough, in the order they are listed")
        #expect(MenuAdvice.fix(room, asked: 5, cleanups: all, .en)?.text.plain == "Stopping watchman gives about 1.8 GB more, not enough." && MenuAdvice.fix(room, asked: 5, cleanups: all, .en)?.isEnough == false)
        #expect(MenuAdvice.fix(room, asked: 5, cleanups: [cleanup("small", gb: 0.05), cleanup("unknown", gb: nil)], .vi) == nil, "nothing worth a line")
        let low = MenuRoom(availableGb: 1.0, keptGb: 4.8, claimedGb: 0, floorGb: 3.2)
        #expect(MenuAdvice.fix(low, asked: 0.5, cleanups: all, .vi)?.isEnough == false, "still below the floor after it")
    }
}

import Foundation
import Testing
@testable import HogCore

/// What keeps the menu still under the pointer, moment by moment.
@Suite struct MenuSteadyTests {
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    func at(_ s: Double) -> Date { now.addingTimeInterval(s) }
    func usage(_ gb: [(String, Double)]) -> MenuUsage { MenuUsage(rows: gb.map { MenuUsage.Row(id: $0.0, kind: .app, name: $0.0, bytes: Int64($0.1 * 1_073_741_824), cpuPct: 10 - $0.1) }) }

    // MARK: the order of "Đang chạy"

    @Test func theListIsSortedOnceMoreWhenTheScanTheOpeningStartedIsBack() {
        let old = usage([("editor", 4), ("browser", 3), ("web-app", 1)]), new = usage([("editor", 4), ("browser", 3), ("web-app", 6), ("photo-app", 5)])
        var order = UsageOrder()
        order.sort(old, by: .ram)
        order.sortWithTheNextScan()
        #expect(order.rows(old, by: .ram).map(\.id) == ["editor", "browser", "web-app"], "what is known at once, before the scan is back")
        order.scanned(new, by: .ram)
        #expect(order.rows(new, by: .ram).map(\.id) == ["web-app", "photo-app", "editor", "browser"], "what became heavy since the last time is on top, not behind \"N nhóm khác\"")
        let later = usage([("editor", 9), ("browser", 3), ("web-app", 6), ("photo-app", 5), ("api", 8)])
        order.scanned(later, by: .ram)
        #expect(order.rows(later, by: .ram).map(\.id) == ["web-app", "photo-app", "editor", "browser", "api"], "and never again by itself: a new line stands after the others")
    }

    @Test func scanAgainKeepsTheOldOrderUntilTheNewNumbersAreThere() {
        let old = usage([("editor", 4), ("browser", 3)]), new = usage([("editor", 1), ("browser", 3)])
        var order = UsageOrder()
        order.scanned(old, by: .ram)
        #expect(order.ids == ["editor", "browser"], "the first scan of all")
        order.sortWithTheNextScan()
        // The menu is made again every second meanwhile: that is not a scan, and must not use the press up.
        for _ in 0..<3 { #expect(order.rows(old, by: .ram).map(\.id) == ["editor", "browser"]) }
        order.scanned(new, by: .ram)
        #expect(order.ids == ["browser", "editor"])
    }

    @Test func aColumnHeadSortsAtOnce() {
        var order = UsageOrder()
        order.sort(usage([("editor", 4), ("browser", 3)]), by: .cpu)
        #expect(order.ids == ["browser", "editor"])
        order.sort(nil, by: .ram)
        #expect(order.ids.isEmpty, "nothing scanned yet")
    }

    // MARK: buttons that rest

    func layout(_ m: MenuModel, _ chosen: MenuLayout.Chosen = .init()) -> MenuLayout { MenuLayout(m, chosen: chosen, top: Array((m.usage?.sorted(by: .ram) ?? []).prefix(5))) }
    func scene(_ s: MenuModel.Scene) -> MenuModel { MenuModel.sample(s, at: now, lang: .vi) }

    @Test func numbersAloneMoveNothing() {
        for lang in Lang.allCases {
            let m = MenuModel.sample(.busy, at: now, lang: lang)
            var other = m
            other.queue.commonReason = MenuText.commonReason(MenuRoom(availableGb: 5.1, keptGb: 4.8, claimedGb: 0.9, floorGb: 3.2), paused: 0, lang)
            var same = m
            same.queue.commonReason = MenuText.commonReason(MenuRoom(availableGb: 6.2, keptGb: 4.8, claimedGb: 3, floorGb: 3.2), paused: 0, lang)
            #expect(layout(other) == layout(same), "\(lang)")
        }
        let cpu = { MenuText.commonReason(.cpu(idle: $0), .vi)! }
        #expect(MenuLayout.shape(cpu(3).text) == MenuLayout.shape(cpu(0.4).text) && MenuLayout.shape("còn nhận được 0,9 GB.") == MenuLayout.shape("còn nhận được 1,2 GB."))
        #expect(MenuLayout.shape("Chưa còn chỗ") != MenuLayout.shape("CPU đang kín"))
    }

    @Test func aFrameThatComesOrGoesHoldsTheQueueAndWhatIsUnderIt() {
        var locks = MenuLocks(), m = scene(.busy)
        locks.add(layout(m), at: now)
        #expect(!locks.holdsQueue(at: now) && !locks.holdsClean(at: now), "the menu just opened: nothing moved")
        m.queue.commonReason = m.queue.commonReason == nil ? MenuPoint("CPU đang kín", "") : nil
        locks.add(layout(m), at: at(1))
        #expect(locks.holdsQueue(at: at(1)) && locks.holdsClean(at: at(1)) && locks.holdsQueue(at: at(1.9)) && !locks.holdsQueue(at: at(2)))
        locks.add(layout(m), at: at(3))
        #expect(!locks.holdsQueue(at: at(3)), "as it was")
        #expect(!locks.holdsQueue(at: at(-60)), "a clock set back does not hold for a minute")
    }

    @Test func aJobThatEndsMovesTheLinesUnderItThoughNoneOfThemChanged() {
        var locks = MenuLocks(), queueLocks = QueueLocks(), m = scene(.busy)
        func commands(_ m: MenuModel) -> [QueueOverview.Command] { (m.queue.running + m.queue.waiting).map { .init(id: $0.id, name: $0.title, place: "", state: $0.state, askedGb: 1, since: now) } }
        locks.add(layout(m), at: now)
        queueLocks.add(commands(m), at: now)
        m.queue.running.removeFirst()
        locks.add(layout(m), at: at(1))
        queueLocks.add(commands(m), at: at(1))
        #expect(queueLocks.locked(at: at(1)).isEmpty && locks.holdsQueue(at: at(1)), "\"Chạy trước\" of the job above is where the pointer was")
    }

    @Test func whatAPersonOpensHoldsNothingAndWhatChangesInItDoes() throws {
        var locks = MenuLocks(), m = scene(.tight)
        let job = try #require(m.queue.waiting.first)
        locks.add(layout(m), at: now)
        locks.add(layout(m, .init(job: job.id)), at: at(1))
        #expect(!locks.holdsQueue(at: at(1)), "opened by hand: its buttons work at once")
        m.queue.waiting[0].notes.append("Đứng sau 2 job.")
        locks.add(layout(m, .init(job: job.id)), at: at(3))
        #expect(locks.holdsQueue(at: at(3)), "a line more above \"Bỏ khỏi queue\"")
        locks.add(layout(m, .init(meter: "ram", job: job.id)), at: at(5))
        #expect(!locks.holdsQueue(at: at(5)))
        locks.open()
        locks.add(layout(scene(.idle)), at: at(6))
        #expect(!locks.holdsQueue(at: at(6)), "opened again: what was there last time does not count")
    }

    /// What is not listed moves nothing; asking for all of them puts lines where the pointer is, and their buttons rest for a moment.
    @Test func jobsThatAreNotListedMoveNothing() throws {
        var locks = MenuLocks(), m = scene(.busy)
        #expect(m.queue.waiting.count == 7 && m.queue.listed().more == 4)
        locks.add(layout(m), at: now)
        m.queue.waiting.removeLast()
        locks.add(layout(m), at: at(1))
        #expect(!locks.holdsQueue(at: at(1)) && !locks.holdsClean(at: at(1)), "\"Xem 4 job nữa\" says 3 now")
        locks.add(layout(m, .init(allJobs: true)), at: at(2))
        #expect(locks.holdsQueue(at: at(2)) && locks.holdsClean(at: at(2)) && !locks.holdsQueue(at: at(3)))
        locks.add(layout(m, .init(allJobs: true)), at: at(4))
        m.queue.waiting.removeLast()
        locks.add(layout(m, .init(allJobs: true)), at: at(5))
        #expect(locks.holdsQueue(at: at(5)), "now it was on the page")
        // The line that says how many more there are takes a place like any other: when the last two behind it go, what is below moves up.
        var few = scene(.busy)
        few.queue.waiting.removeLast(2)
        var again = MenuLocks()
        again.add(layout(few), at: now)
        #expect(few.queue.listed().more == 2)
        few.queue.waiting.removeLast(2)
        again.add(layout(few), at: at(1))
        #expect(few.queue.listed().more == 0 && again.holdsQueue(at: at(1)) && again.holdsClean(at: at(1)))
        #expect(scene(.yoursFourth).queue.listed().shown.filter { $0.owner == .you }.count == 4, "the person's own are all there")
    }

    @Test func aScanMovesWhatCanBeCleanedAndNotTheQueue() {
        var locks = MenuLocks(), m = scene(.cleanup)
        locks.add(layout(m), at: now)
        m.cleanups.removeFirst()
        locks.add(layout(m), at: at(1))
        #expect(locks.holdsClean(at: at(1)) && !locks.holdsQueue(at: at(1)))
        // Before the first scan the page keeps five places; fewer lines than that move what is below.
        var pending = scene(.busy)
        let rows = layout(pending)
        pending.usage = nil
        #expect(MenuLayout(pending, chosen: .init(), top: []).above.lines == ["5"] && rows.above.lines == ["5"])
    }

    @Test func nothingIsCleanedByWhatTheScanBeforeSaw() {
        var locks = MenuLocks()
        locks.scanning(true, at: now)
        locks.open()
        #expect(locks.holdsClean(at: now) && locks.holdsClean(at: at(40)) && !locks.holdsQueue(at: now), "as long as the scan takes")
        locks.scanning(false, at: at(41))
        #expect(locks.holdsClean(at: at(41.9)) && !locks.holdsClean(at: at(42)), "and a moment longer: the lines just came")
        locks.scanning(false, at: at(50))
        #expect(!locks.holdsClean(at: at(50)), "no scan was running")
    }

    // MARK: the reason above the waiting jobs

    @Test func theReasonIsThereAtOnceAndDoesNotFlicker() {
        let full = MenuPoint("CPU đang kín", "· còn rảnh 3 %, job nặng chờ."), fuller = MenuPoint("CPU đang kín", "· còn rảnh 1 %, job nặng chờ.")
        var r = SteadyReason()
        #expect(r.add(full, at: now) == full && r.add(fuller, at: at(1)) == fuller, "its numbers move")
        #expect(r.add(nil, at: at(2)) == fuller && r.add(full, at: at(3)) == full && r.add(nil, at: at(4)) == full, "around the limit it stays")
        #expect(r.add(nil, at: at(6)) == full && r.add(nil, at: at(7)) == nil, "gone for three seconds is gone")
        #expect(r.add(full, at: at(8)) == nil && r.add(nil, at: at(9)) == nil && r.add(full, at: at(10)) == nil && r.add(full, at: at(13)) == full)
        var none = SteadyReason()
        #expect(none.add(nil, at: now) == nil && none.add(full, at: at(1)) == nil)
    }

    // MARK: sentences that keep their height

    /// A sentence gets the height it has with its numbers at their widest, so two that differ in their numbers only are given the same.
    @Test func aSentenceIsAsWideWithOneNumberAsWithAnother() {
        for (a, b) in [("Có 0,9 GB / cần 1,5 GB", "Có 12,3 GB / cần 8 GB"), ("còn rảnh <1 %, chờ", "còn rảnh 100 %, chờ"), ("Nhiệt 95 °C", "Nhiệt 101 °C"), ("**0:07** đã chạy", "**1h40** đã chạy"), ("**0 GB** left", "**7.9 GB** left")] {
            #expect(MenuText.widest(a) == MenuText.widest(b), "\(a)")
            #expect(MenuText.widest(a).count >= max(a.count, b.count) && MenuText.widest(b).count >= b.count)
        }
        #expect(MenuText.widest("cần 1234,5 GB").contains("1234,5 GB"), "never narrower than the number itself")
        #expect(MenuText.widest("Đứng sau 3 job, port 8081, jest --shard=1/3") == "Đứng sau 3 job, port 8081, jest --shard=1/3", "what is no measurement stays")
    }

    // MARK: a scan that hangs

    @Test func anotherScanMayBeginOnceOneHangs() throws {
        var turns = ScanTurns()
        let begun = turns.begin(at: now), first = try #require(begun)
        #expect(!turns.canBegin(at: at(29)) && !turns.isLate(at: at(29)), "it is on its way")
        #expect(turns.canBegin(at: at(30)) && turns.isLate(at: at(30)))
        let next = turns.begin(at: at(30)), second = try #require(next)
        let third = turns.begin(at: at(31)), oldCounts = turns.end(first)
        #expect(!turns.isLate(at: at(31)) && third == nil && !oldCounts, "what the first one brings is old by now")
        #expect(!turns.canBegin(at: at(32)), "and the one that counts is still on its way")
        let counts = turns.end(second)
        #expect(counts && turns.canBegin(at: at(33)))
    }

    @Test func threadsThatHangAreCounted() {
        var turns = ScanTurns(), begun: [Int] = []
        for n in 0..<20 { if let id = turns.begin(at: at(Double(n) * 60)) { begun.append(id) } }
        #expect(begun.count == ScanTurns.most && !turns.canBegin(at: at(9999)), "macOS answers none of them: no more")
        let counts = turns.end(begun[0])
        #expect(!counts && turns.canBegin(at: at(9999)), "one thread is back")
    }

    @Test func scansThatComeBackCountOneAfterTheOther() throws {
        var turns = ScanTurns()
        for n in 0..<10 {
            let id = turns.begin(at: at(Double(n))), counts = turns.end(try #require(id))
            #expect(counts)
        }
    }
}

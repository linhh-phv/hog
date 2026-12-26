import AppKit
import SwiftUI
import Testing
@testable import HogBar
@testable import HogCore

/// Real presses on the real menu. What each leads to is worked out and tested in HogCore; here it is that the button is there, that it can be hit, and that it asks for the right thing.
@MainActor @Suite(.serialized) struct PressTests {
    /// How long a question rests before its buttons take a press.
    static let restS = Theme.questionRestS + 0.3

    /// The menu over a queue: one job runs, two wait that are too big for this machine.
    static func queue(_ s: Stage) throws -> (running: Int32, first: Int32, second: Int32) {
        let running = try s.job("yarn jest", .running), first = try s.job("yarn lint", .waiting, ram: 40, ageS: 50), second = try s.job("yarn tsc", .waiting, ram: 40, ageS: 40)
        s.model.menu(open: true)
        s.expect(s.waits { s.places["job:\(second)"] != nil && !s.model.board.rests(second) }, "the menu lists the jobs: \(s.places.keys.sorted())")
        s.rest(1.2)  // the buttons of a menu that has just opened rest for a moment
        return (running, first, second)
    }

    @Test func putFirstReachesTheQueue() async {
        let wrong = await Stage.play { s in
            let (running, first, second) = try Self.queue(s)
            try s.pressSlot("job:\(second)")
            s.expect(s.waits { s.asked(.first, second) }, "it asks to go first")
            s.expect(!s.asked(.first, first) && !s.asked(.cancel, running) && !s.asked(.cancel, second), "and nothing else is asked of anybody")
            s.picture("1-put-first")
        }
        #expect(wrong.isEmpty, "\(wrong)")
    }

    @Test func whatLosesWorkAsksFirst() async {
        let wrong = await Stage.play { s in
            let (running, _, _) = try Self.queue(s)
            try s.pressLine("job:\(running)")
            s.expect(s.waits { s.has("Stop: ") }, "the opened line has a button to stop it: \(s.buttons)")
            try s.press("Stop: ")
            s.expect(s.waits { s.model.question == .stopJob(running) && s.places["ask:confirm"] != nil } && !s.asked(.cancel, running), "a question, and nothing has happened yet")
            s.picture("2-before-stopping")
            // The card comes up under the pointer: the second click of a double click is not the answer.
            try s.answer("ask:confirm")
            s.expect(s.model.question == .stopJob(running) && !s.asked(.cancel, running), "a press that comes too soon says nothing")
            s.rest(Self.restS)
            try s.answer("ask:cancel")
            s.expect(s.waits { s.model.question == nil } && !s.asked(.cancel, running), "no is no")
            try s.press("Stop: ")
            s.expect(s.waits { s.places["ask:confirm"] != nil }, "asked again")
            s.rest(Self.restS)
            // Next to the card: the question goes away, and that is never a yes.
            s.click(CGPoint(x: 20, y: s.window.frame.height - 20))
            s.expect(s.waits { s.model.question == nil } && !s.asked(.cancel, running), "a press next to the card")
            try s.press("Stop: ")
            s.rest(Self.restS)
            try s.answer("ask:confirm")
            s.expect(s.waits { s.asked(.cancel, running) } && !s.store.cancelAskedOfRunning(running).inLine, "yes is yes, whatever it is doing")
        }
        #expect(wrong.isEmpty, "\(wrong)")
    }

    @Test func leavingTheLineIsAskedOfTheLineOnly() async {
        let wrong = await Stage.play { s in
            let (running, first, _) = try Self.queue(s)
            try s.pressLine("job:\(first)")
            s.expect(s.waits { s.has("Remove from queue") }, "\(s.buttons)")
            try s.press("Remove from queue")
            s.expect(s.waits { s.asked(.cancel, first) }, "it is asked to leave, without another question")
            s.expect(s.store.cancelAskedOfRunning(first).inLine && !s.asked(.cancel, running), "had it got in by now, it would go on")
        }
        #expect(wrong.isEmpty, "\(wrong)")
    }

    @Test func whatIsPausedGoesOnWhenAsked() async {
        let wrong = await Stage.play(freePct: 12) { s in
            let paused = try s.job("swift build", .running, ram: 2) { $0.frozen = true }
            s.model.menu(open: true)
            s.expect(s.waits { s.places["job:\(paused)"] != nil }, "\(s.places.keys.sorted())")
            s.rest(1.2)
            try s.pressSlot("job:\(paused)")
            s.expect(s.waits { s.asked(.resume, paused) }, "it is asked to go on")
            s.picture("3-go-on")
        }
        #expect(wrong.isEmpty, "\(wrong)")
    }

    /// Five wait: three are on the page, one press shows them all, another puts them away, and a menu that is opened again begins with three.
    @Test func aLongLineIsOnePressAway() async {
        let wrong = await Stage.play { s in
            let waiting = try (1...5).map { try s.job("yarn lint", .waiting, ram: 40, ageS: 100 - Double($0)) }
            @MainActor func shown() -> Int { waiting.filter { s.places["job:\($0)"] != nil }.count }
            s.model.menu(open: true)
            s.expect(s.waits { s.places["queue:more"] != nil }, "\(s.places.keys.sorted())")
            s.rest(1.2)
            s.expect(shown() == 3, "\(shown()) of them")
            s.picture("5-long-line")
            try s.pressLine("queue:more")
            s.expect(s.waits { shown() == 5 && s.places["queue:fewer"] != nil && s.places["queue:more"] == nil }, "all of them, and the way back")
            s.picture("6-all-of-it")
            // Reading one of them does not take the way back away: without it on the page only one would be left out, and that is never said.
            s.model.board.opened = waiting[3]
            s.rest(0.3)
            s.expect(s.places["queue:fewer"] != nil, "still there")
            s.model.board.opened = nil
            try s.pressLine("queue:fewer")
            s.expect(s.waits { shown() == 3 && s.places["queue:more"] != nil }, "put away")
            // Nothing rests any more from the press before.
            s.expect(s.waits { !s.model.board.isHeld && !s.model.cleanHeld }, "at rest")
            // Lines came where the pointer is: the second click of a double click must not put a job first.
            s.model.showJobs(all: true)
            s.expect(s.model.board.isHeld && s.model.cleanHeld, "the buttons rest from the press on, not from the next look at the queue")
            // The last of them can be put first like any other.
            s.rest(1.2)
            try s.pressSlot("job:\(waiting[4])")
            s.expect(s.waits { s.asked(.first, waiting[4]) }, "asked to go first")
            s.model.menu(open: false)
            s.expect(!s.model.board.showsAll, "closed")
        }
        #expect(wrong.isEmpty, "\(wrong)")
    }

    @Test func stoppingSomethingAsksWhereWorkMayBeLost() async {
        let wrong = await Stage.play { s in
            s.model.show(MenuModel.sample(.cleanup, lang: .en))
            s.expect(s.waits { s.has("Stop: TypeScript") && s.has("Stop: watchman") }, "\(s.buttons)")
            s.expect(!s.has("Stop: Vite"), "hog is not sure of that one")
            try s.press("Stop: TypeScript")
            s.expect(s.waits { s.model.question == .clean("language-server") && s.places["ask:cancel"] != nil }, "a question first")
            s.picture("4-before-stopping")
            s.rest(Self.restS)
            try s.answer("ask:cancel")
            s.expect(s.waits { s.model.question == nil } && s.model.cleaning == nil, "no is no")
        }
        #expect(wrong.isEmpty, "\(wrong)")
    }

    /// On the page of all processes a line inside an opened one leads to the page of its process.
    @Test func aLineOnThePageOfAllProcessesLeadsToItsOwn() async {
        let wrong = await Stage.play { s in
            var m = MenuModel.sample(.idle, lang: .en)
            guard let row = m.usage?.rows.first, let line = row.lines.first else { throw Stage.NotThere(description: "the sample has lines") }
            m.usage?.rows[0].lines[0].entry = .init(id: "e", name: line.name, detail: "", bytes: 1 << 30, cpu: 1, pids: [4321], itemId: nil, unknown: false, cleanup: nil)
            s.model.show(m)
            (s.model.page, s.model.openUsage) = (.all, row.id)
            s.expect(s.waits { s.places["part:" + line.id] != nil }, "\(s.places.keys.sorted())")
            s.picture("7-all-processes")
            try s.pressLine("part:" + line.id)
            s.expect(s.waits { s.model.page == .entry(group: row.id, entry: line.id) }, "its page")
        }
        #expect(wrong.isEmpty, "\(wrong)")
    }

    /// The first line has room for one sentence. Where the amount does not fit the name stays, and nothing is cut.
    @Test func theFirstLineLeavesOutTheAmountBeforeTheName() async {
        let wrong = await Stage.play { s in
            var m = MenuModel.sample(.cleanup, lang: .vi)
            m.status = MenuStatus(tone: .ok, title: "Máy ổn", detail: "Nên tắt watchman, đang giữ 1,8 GB RAM.", brief: "Nên tắt watchman.")
            s.model.show(m)
            s.expect(s.waits { s.places["status"] != nil } && s.places["status:brief"] == nil, "there is room for all of it")
            m.status = MenuStatus(tone: .ok, title: "Máy ổn", detail: "Nên tắt Storybook (xem thử giao diện), đang giữ 1,8 GB RAM.", brief: "Nên tắt Storybook (xem thử giao diện).")
            s.model.show(m)
            s.expect(s.waits { s.places["status:brief"] != nil }, "\(s.places.keys.sorted())")
        }
        #expect(wrong.isEmpty, "\(wrong)")
    }

    /// Nothing on a calm page is orange, but for the line of what is worth stopping: that one does ask for something.
    @Test func whatIsWorthStoppingStandsOutOnACalmPage() throws {
        let model = HogModel(live: false)
        model.overrideLang = .en
        func orange(_ flag: MenuUsage.Flag?) throws -> Int {
            let row = MenuUsage.Row(id: "a", kind: .tool, name: "watchman", bytes: 1 << 30, cpuPct: 0, flag: flag)
            let host = NSHostingView(rootView: UsageBlock(row: row, total: 16).environmentObject(model).environment(\.calm, true).frame(width: 340).background(.white))
            host.appearance = NSAppearance(named: .aqua)
            host.frame = CGRect(origin: .zero, size: host.fittingSize)
            host.layoutSubtreeIfNeeded()
            let rep = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: rep)
            var n = 0
            for x in 0..<rep.pixelsWide {
                for y in 0..<rep.pixelsHigh {
                    if let c = rep.colorAt(x: x, y: y)?.usingColorSpace(.sRGB), c.redComponent - c.blueComponent > 0.3, c.redComponent - c.greenComponent > 0.12 { n += 1 }
                }
            }
            return n
        }
        let (worth, high, none) = try (orange(.cleanable), orange(.ramHigh), orange(nil))
        #expect(worth > 20 && high == 0 && none == 0, "\(worth) \(high) \(none)")
    }

    @Test func thePagesAreOnePressAway() async {
        let wrong = await Stage.play { s in
            s.model.show(MenuModel.sample(.idle, lang: .en))
            s.expect(s.waits { s.places["usage:more"] != nil }, "\(s.places.keys.sorted())")
            try s.pressLine("usage:more")
            s.expect(s.waits { s.model.page == .all }, "all processes")
            s.model.page = .settings
            s.expect(s.waits { s.has("Quit") }, "\(s.buttons)")
            let before = s.askedToQuit
            try s.press("Quit")
            s.expect(s.waits { s.askedToQuit == before + 1 }, "quitting quits")
        }
        #expect(wrong.isEmpty, "\(wrong)")
    }
}

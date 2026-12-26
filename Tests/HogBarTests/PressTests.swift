import AppKit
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

    /// Six wait: three are on the page, one press shows them all, another puts them away, and a menu that is opened again begins with three.
    @Test func aLongLineIsOnePressAway() async {
        let wrong = await Stage.play { s in
            let waiting = try (1...6).map { try s.job("yarn lint", .waiting, ram: 40, ageS: 100 - Double($0)) }
            @MainActor func shown() -> Int { waiting.filter { s.places["job:\($0)"] != nil }.count }
            s.model.menu(open: true)
            s.expect(s.waits { s.places["queue:more"] != nil }, "\(s.places.keys.sorted())")
            s.rest(1.2)
            s.expect(shown() == 3, "\(shown()) of them")
            s.picture("5-long-line")
            try s.pressLine("queue:more")
            s.expect(s.waits { shown() == 6 && s.places["queue:fewer"] != nil && s.places["queue:more"] == nil }, "all of them, and the way back")
            s.picture("6-all-of-it")
            // The last of them can be put first like any other.
            s.rest(1.2)
            try s.pressSlot("job:\(waiting[5])")
            s.expect(s.waits { s.asked(.first, waiting[5]) }, "asked to go first")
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

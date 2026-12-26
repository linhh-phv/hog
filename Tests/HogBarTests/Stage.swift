import AppKit
import Foundation
import SwiftUI
import Testing
@testable import HogBar
@testable import HogCore

/// The menu as a person has it in front of them, for a test: the real views in a real window that is on no screen, pressed with real mouse events, over a queue in a folder of its own. What a press
/// did is read off that folder. The machine's numbers are made up, no scan is taken, and the jobs are small shells that belong to the test and do nothing.
@MainActor final class Stage {
    let store: TicketStore
    let model: HogModel
    let window: NSWindow
    private(set) var failures: [String] = []
    private let host: NSView
    private var jobs: [Process] = []
    private static let stay = Stay()

    /// Nothing that is pressed here may end the run: "Thoát" ends the process with 0, and half a run would look like one that passed.
    final class Stay: NSObject, NSApplicationDelegate {
        var askedToQuit = 0
        func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply { askedToQuit += 1; return .terminateCancel }
    }
    var askedToQuit: Int { Self.stay.askedToQuit }

    private nonisolated(unsafe) static var isOpen = false
    private static let isOnScreen = ProcessInfo.processInfo.environment["HOG_BAR_ON_SCREEN"] != nil
    private static let guardsTheEnd: Void = {
        atexit {
            guard Stage.isOpen else { return }
            fputs("error: the process ended in the middle of a test\n" + Thread.callStackSymbols.joined(separator: "\n") + "\n", stderr)
            _exit(86)
        }
    }()

    /// Plays a scene in the run loop, as the app itself would run, and says afterwards what went wrong in it.
    ///
    /// Not in the test function: an event that comes in stops the run loop that is turning, and when that is the one the whole test run lives in, the process is over, with 0. So there is always another one
    /// turning inside of it. It cannot be turned from a job of the main actor either: nothing else that waits for the main actor would get its turn.
    static func play(freePct: Double = 80, lang: Lang = .en, _ scene: @escaping @MainActor (Stage) throws -> Void) async -> [String] {
        await withCheckedContinuation { (done: CheckedContinuation<[String], Never>) in
            RunLoop.main.perform {
                MainActor.assumeIsolated {
                    var failures: [String]?
                    RunLoop.main.perform {
                        MainActor.assumeIsolated {
                            do {
                                let s = try Stage(freePct: freePct, lang: lang)
                                do { try scene(s) } catch { s.failures.append("\(error)") }
                                s.close()
                                failures = s.failures
                            } catch { failures = ["\(error)"] }
                        }
                    }
                    while failures == nil { RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.05)) }
                    done.resume(returning: failures ?? [])
                }
            }
        }
    }

    private init(freePct: Double, lang: Lang) throws {
        let dir = NSTemporaryDirectory() + "hog-stage-\(UUID().uuidString)"
        store = TicketStore(directory: dir + "/queue")
        try FileManager.default.createDirectory(atPath: store.directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        // Read when the model is made. Every stage sets all of them, one after the other on the main actor.
        for (name, value) in ["HOG_QUEUE_DIR": store.directory, "HOG_QUEUE_LOG": dir + "/log.jsonl", "HOG_KEEPER_FILE": dir + "/keeper.json", "HOG_QUEUE_POLICY": "{}",
                              "HOG_QUEUE_TEST": #"{"freePct":\#(freePct),"cpuIdle":90}"#] { setenv(name, value, 1) }
        Theme.measures = true  // every line and every button says where it is
        Theme.frames = [:]
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.prohibited)
        NSApp.delegate = Self.stay
        Self.isOpen = true
        _ = Self.guardsTheEnd
        model = HogModel(live: false)
        model.overrideLang = lang
        let host = NSHostingView(rootView: MenuView().environmentObject(model).environmentObject(model.board))
        self.host = host
        // On the screen only for whoever wants to see the glass, which nobody but the window server can draw.
        window = NSWindow(contentRect: NSRect(x: Self.isOnScreen ? 60 : -5000, y: 100, width: Theme.width, height: 900), styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.orderFrontRegardless()
        model.menuWindow = window
    }

    private func close() {
        model.menu(open: false)
        window.orderOut(nil)
        rest(0.2)  // what a closing window still has to say
        for j in jobs where j.isRunning { j.terminate() }
        try? FileManager.default.removeItem(atPath: (store.directory as NSString).deletingLastPathComponent)
        Self.isOpen = false
    }

    /// Kept for the end: out here nobody knows which test this is.
    func expect(_ ok: Bool, _ what: @autoclosure () -> String, line: Int = #line) { if !ok { failures.append("line \(line): \(what())") } }

    /// A job with a ticket, owned by a process that is really there.
    @discardableResult
    func job(_ name: String, _ state: Ticket.State, ram: Double = 1, ageS: Double = 60, _ more: (inout Ticket) -> Void = { _ in }) throws -> Int32 {
        let p = Process()
        // It goes when the test does, whatever way that ends, and holds nothing open that somebody waits for.
        (p.executableURL, p.arguments) = (URL(fileURLWithPath: "/bin/sh"), ["-c", "while kill -0 \(getpid()) 2>/dev/null; do sleep 1; done"])
        (p.standardInput, p.standardOutput, p.standardError) = (FileHandle.nullDevice, FileHandle.nullDevice, FileHandle.nullDevice)
        try p.run()
        jobs.append(p)
        let at = TicketStore.nowMs() - ageS * 1000
        var ticket = Ticket(id: p.processIdentifier, state: state, at: at, ram: ram, name: name, place: "web-app", since: state == .running ? at : nil, by: "hog")
        more(&ticket)
        expect(store.save(ticket), "the ticket of \(name) is written")
        return p.processIdentifier
    }

    /// What a press left behind for this job.
    func asked(_ what: QueueControl.Ask, _ id: Int32) -> Bool { FileManager.default.fileExists(atPath: store.flagFile(what.rawValue, id)) }

    // MARK: looking and pressing

    /// Lets the app work.
    func rest(_ seconds: Double = 0.1) {
        let end = Date().addingTimeInterval(seconds)
        repeat { turn() } while Date() < end
    }

    private func turn() {
        while let e = NSApp.nextEvent(matching: .any, until: .distantPast, inMode: .default, dequeue: true) { NSApp.sendEvent(e) }
        RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.01))
        fit()
        window.displayIfNeeded()
    }

    func waits(upTo seconds: Double = 8, for ok: () -> Bool) -> Bool {
        let end = Date().addingTimeInterval(seconds)
        while !ok() {
            if Date() > end { return false }
            rest(0.05)
        }
        return true
    }

    struct NotThere: Error, CustomStringConvertible { let description: String }

    /// The window is as high as the menu wants to be, as it is on the menu bar.
    private func fit() {
        let size = host.fittingSize
        if window.frame.size != size { window.setContentSize(size) }
        host.layoutSubtreeIfNeeded()
    }

    /// Everything that says where it is: "job:123", "button:Tắt: watchman", "ask:confirm"; from the top left corner of the menu.
    var places: [String: CGRect] { Theme.frames }
    /// The buttons at the end of a job's line belong to the line.
    var buttons: [String] { places.keys.filter { $0.hasPrefix("button:") }.map { String($0.dropFirst(7)) }.sorted() }

    /// A button by its words, or by how they begin.
    func has(_ words: String) -> Bool { buttons.contains { $0.hasPrefix(words) } }

    /// A person presses what stands still: not while the lines move, nor while a button rests because one of them just did (`MenuLocks`). On a busy machine that takes longer than any fixed pause.
    private func settle() {
        var (was, since) = (places, Date())
        let end = Date().addingTimeInterval(8)
        while Date() < end, Date().timeIntervalSince(since) < 0.2 {
            rest(0.05)
            if places != was || model.board.isHeld || !model.board.locked.isEmpty { (was, since) = (places, Date()) }
        }
    }

    func press(_ words: String) throws {
        settle()
        guard let name = buttons.first(where: { $0.hasPrefix(words) }), let r = places["button:" + name] else { throw NotThere(description: "no button \(words) among \(buttons)") }
        click(CGPoint(x: r.midX, y: r.midY))
    }

    /// The answer to the question that is open: "ask:cancel", "ask:confirm".
    func answer(_ name: String) throws {
        guard let r = places[name] else { throw NotThere(description: "no \(name): no question is open") }
        click(CGPoint(x: r.midX, y: r.midY))
    }

    /// The button at the end of a job's line; the name on it opens it.
    func pressSlot(_ line: String) throws { try press(line) { $0.maxX - 46 } }
    func pressLine(_ line: String) throws { try press(line) { $0.minX + 70 } }

    private func press(_ line: String, x: (CGRect) -> CGFloat) throws {
        settle()
        guard let r = places[line] else { throw NotThere(description: "no line \(line) among \(places.keys.sorted())") }
        click(CGPoint(x: x(r), y: r.minY + min(r.height, 46) / 2))
    }

    func picture(_ name: String) {
        guard let dir = ProcessInfo.processInfo.environment["HOG_BAR_PICTURES"], let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return }
        host.cacheDisplay(in: host.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: "\(dir)/\(name).png"))
        if Self.isOnScreen { _ = Command.run("/usr/sbin/screencapture", ["-x", "-o", "-l\(window.windowNumber)", "\(dir)/\(name)-glass.png"], timeout: 10) }
    }

    /// A press and the release after it. Both are on their way before the first is looked at: a button of AppKit waits for the second.
    func click(_ p: CGPoint) {
        let at = host.convert(p, to: nil)
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            guard let e = NSEvent.mouseEvent(with: type, location: at, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil, eventNumber: 0,
                                             clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0) else { continue }
            NSApp.postEvent(e, atStart: false)
        }
        rest(0.15)
    }
}

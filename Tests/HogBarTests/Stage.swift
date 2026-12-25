import AppKit
import Foundation
import SwiftUI
import Testing
@testable import HogBar
@testable import HogCore

/// The menu as a person has it in front of them, for a test: the real views in a real window that is on no screen, pressed with real mouse events, over a queue in a folder of its own. What a press
/// did is read off that folder. The machine's numbers are made up, no scan is taken, and the jobs are `sleep`s that belong to the test.
@MainActor final class Stage {
    let store: TicketStore
    let model: HogModel
    let window: NSWindow
    private let host: NSView
    private var jobs: [Process] = []

    init(freePct: Double = 80, lang: Lang = .en) throws {
        let dir = NSTemporaryDirectory() + "hog-stage-\(UUID().uuidString)"
        store = TicketStore(directory: dir + "/queue")
        try FileManager.default.createDirectory(atPath: store.directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        // Read when the model is made. Every stage sets all of them, one after the other on the main actor.
        for (name, value) in ["HOG_QUEUE_DIR": store.directory, "HOG_QUEUE_LOG": dir + "/log.jsonl", "HOG_KEEPER_FILE": dir + "/keeper.json", "HOG_QUEUE_POLICY": "{}",
                              "HOG_QUEUE_TEST": #"{"freePct":\#(freePct),"cpuIdle":90}"#] { setenv(name, value, 1) }
        Theme.measures = true  // every line says where it is
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.prohibited)
        model = HogModel(live: false)
        model.overrideLang = lang
        let host = NSHostingView(rootView: MenuView().environmentObject(model).environmentObject(model.board))
        self.host = host
        window = NSWindow(contentRect: NSRect(x: -5000, y: 100, width: Theme.width, height: 900), styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.orderFrontRegardless()
        model.menuWindow = window
    }

    func close() {
        model.menu(open: false)
        window.orderOut(nil)
        for j in jobs where j.isRunning { j.terminate() }
        try? FileManager.default.removeItem(atPath: (store.directory as NSString).deletingLastPathComponent)
    }

    /// A job with a ticket, owned by a process that is really there.
    @discardableResult
    func job(_ name: String, _ state: Ticket.State, ram: Double = 1, ageS: Double = 60) throws -> Int32 {
        let p = Process()
        (p.executableURL, p.arguments) = (URL(fileURLWithPath: "/bin/sleep"), ["900"])
        try p.run()
        jobs.append(p)
        let at = TicketStore.nowMs() - ageS * 1000
        #expect(store.save(Ticket(id: p.processIdentifier, state: state, at: at, ram: ram, name: name, place: "web-app", since: state == .running ? at : nil, by: "hog")))
        return p.processIdentifier
    }

    /// What a press left behind for this job.
    func asked(_ what: QueueControl.Ask, _ id: Int32) -> Bool { FileManager.default.fileExists(atPath: store.flagFile(what.rawValue, id)) }

    // MARK: looking and pressing

    /// Lets the app work: its events and timers here, whatever waits for the main actor in between.
    func rest(_ seconds: Double = 0.1) async throws {
        let end = Date().addingTimeInterval(seconds)
        repeat {
            turn()
            try await Task.sleep(for: .milliseconds(10))
        } while Date() < end
    }

    private func turn() {
        while let e = NSApp.nextEvent(matching: .any, until: .distantPast, inMode: .default, dequeue: true) { NSApp.sendEvent(e) }
        RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.005))
        fit()
        window.displayIfNeeded()
    }

    func waits(upTo seconds: Double = 5, for ok: () -> Bool) async throws -> Bool {
        let end = Date().addingTimeInterval(seconds)
        while !ok() {
            if Date() > end { return false }
            try await rest(0.05)
        }
        return true
    }

    /// Where a line of the menu is, by the name it is tracked under ("job:123", "meters"); from the top left corner of the menu.
    func line(_ name: String) -> CGRect? { Theme.frames[name] }

    /// The window is as high as the menu wants to be, as it is on the menu bar.
    func fit() {
        let size = host.fittingSize
        if window.frame.size != size { window.setContentSize(size) }
        host.layoutSubtreeIfNeeded()
    }

    /// The button at the end of a line, where every line has its own.
    func pressSlot(_ name: String) async throws {
        let r = try #require(line(name), "no line \(name) in \(Theme.frames.keys.sorted())")
        try await press(at: CGPoint(x: r.maxX - 46, y: r.minY + min(r.height, 46) / 2))
    }

    /// A place in the menu, from its top left corner.
    func press(at p: CGPoint) async throws { try await click(host.convert(p, to: nil)) }

    func picture(_ file: String) {
        guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return }
        host.cacheDisplay(in: host.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: file))
    }

    private func click(_ p: NSPoint) async throws {
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            guard let e = NSEvent.mouseEvent(with: type, location: p, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil, eventNumber: 0,
                                             clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0) else { continue }
            NSApp.postEvent(e, atStart: false)
        }
        try await rest(0.1)
    }
}

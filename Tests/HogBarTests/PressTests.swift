import AppKit
import Testing
@testable import HogBar
@testable import HogCore

@MainActor @Suite(.serialized) struct PressTests {
    @Test func aPressReachesTheQueue() async throws {
        let s = try Stage()
        defer { s.close() }
        let running = try s.job("yarn jest", .running), first = try s.job("yarn lint", .waiting, ram: 40, ageS: 50), second = try s.job("yarn tsc", .waiting, ram: 40, ageS: 40)
        s.model.menu(open: true)
        #expect(try await s.waits { s.line("job:\(second)") != nil })
        try await s.rest(1.5)
        print("khung:", Theme.frames.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }, "cửa sổ", s.window.frame, "menu", s.model.menu?.queue.waiting.count ?? -1)
        if let d = ProcessInfo.processInfo.environment["HOG_BAR_PICTURES"] { s.picture(d + "/1.png") }
        try await s.pressSlot("job:\(second)")
        #expect(try await s.waits { s.asked(.first, second) })
        #expect(!s.asked(.first, first) && !s.asked(.cancel, running))
        if let d = ProcessInfo.processInfo.environment["HOG_BAR_PICTURES"] { s.picture(d + "/2.png") }
    }
}

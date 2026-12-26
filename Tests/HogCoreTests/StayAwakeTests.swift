import Foundation
import IOKit.pwr_mgt
import Testing
@testable import HogCore

/// When the machine stays awake for what runs, and when it may sleep.
@Suite struct StayAwakeTests {
    /// Looks at the queue at a time in minutes: does the machine stay awake?
    private final class Watch {
        private var work = StayAwake.Work()
        func stays(_ tickets: [Ticket], at minute: Double, away: Bool = true) -> Bool { work.look(tickets, isAwayHour: away, now: minute * 60_000) }
    }

    private func ticket(_ id: Int32, _ state: Ticket.State = .running, untilAway: Bool? = nil, by: String = "hog") -> Ticket {
        var t = Ticket(id: id, state: state, at: 0, ram: 1, name: "c\(id)", by: by)
        t.untilAway = untilAway
        return t
    }

    @Test func whileSomethingRunsOrWaitsAndAWhileAfter() {
        let watch = Watch()
        #expect(!watch.stays([], at: 0) && !watch.stays([], at: 10), "there has been nothing yet")
        #expect(watch.stays([ticket(1)], at: 20) && watch.stays([ticket(1, .waiting)], at: 40, away: false))
        #expect(watch.stays([], at: 41) && watch.stays([], at: 55), "the session reads what came out")
        #expect(!watch.stays([], at: 55.1) && !watch.stays([], at: 90) && watch.stays([ticket(2)], at: 91))
    }

    /// Kept for when nobody is there: at such an hour it gets in within minutes. In the middle of the day it would keep the machine awake until the evening.
    @Test func whatIsForLaterCountsAtItsHour() {
        let later = ticket(1, .waiting, untilAway: true)
        #expect(!Watch().stays([later], at: 0, away: false) && Watch().stays([later], at: 0) && Watch().stays([later, ticket(2)], at: 0, away: false))
    }

    /// The hours are those of the settings.
    @Test func itsHourIsTheOneInTheSettings() {
        for (ranges, isHour) in [([], false), ([["00:00", "24:00"]], true)] as [([[String]], Bool)] {
            var policy = QueuePolicy()
            policy.awayHours = .init(days: Array(0...6), ranges: ranges, idleMinutes: 5)
            #expect(StayAwake(MachineProbe(["HOG_QUEUE_TEST": #"{"pluggedIn":true}"#])).look([ticket(1, .waiting, untilAway: true)], policy) == isHour)
        }
    }

    /// Asked of the machine this runs on, and compared with what macOS itself says.
    @Test func whetherItIsPluggedInIsWhatMacOSSays() throws {
        let p = Process(), out = Pipe()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/pmset")
        (p.arguments, p.standardOutput) = (["-g", "ps"], out)
        try p.run()
        let said = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        #expect(MachineProbe([:]).isPluggedIn() == said.contains("'AC Power'"), "\(said)")
    }

    /// A server that a session left running stays for days.
    @Test func whatHogOnlyFoundIsNoReason() {
        #expect(!Watch().stays([ticket(1, by: TicketStore.heir)], at: 0) && Watch().stays([ticket(1, by: TicketStore.heir), ticket(2)], at: 0))
    }

    @Test func whatNeverEndsIsNoReasonForEver() {
        let watch = Watch(), hour = 60.0
        #expect(watch.stays([ticket(1)], at: hour) && watch.stays([ticket(1)], at: 7 * hour) && !watch.stays([ticket(1)], at: 7.1 * hour))
        #expect(!watch.stays([ticket(1), ticket(2)], at: 7.2 * hour), "that another begins says nothing")
        #expect(watch.stays([ticket(1)], at: 7.3 * hour) && watch.stays([ticket(1)], at: 13.3 * hour) && !watch.stays([ticket(1)], at: 13.4 * hour), "that one ends does")
        // It is gone after all; then nothing, and then something new.
        #expect(watch.stays([], at: 13.5 * hour) && !watch.stays([], at: 14 * hour) && watch.stays([ticket(3)], at: 30 * hour))
    }

    /// For real, on the machine this runs on: macOS knows it by name, and forgets it when it is given back.
    @Test func macOSHearsOfIt() throws {
        func holds() -> Bool {
            var all: Unmanaged<CFDictionary>?
            guard IOPMCopyAssertionsByProcess(&all) == kIOReturnSuccess, let mine = (all?.takeRetainedValue() as? [NSNumber: [[String: Any]]])?[NSNumber(value: getpid())] else { return false }
            return mine.contains { $0[kIOPMAssertionNameKey] as? String == StayAwake.reason && $0[kIOPMAssertionTypeKey] as? String == kIOPMAssertPreventUserIdleSystemSleep }
        }
        let file = NSTemporaryDirectory() + "hog-awake-test-\(UUID().uuidString).json"
        defer { try? FileManager.default.removeItem(atPath: file) }
        func plug(_ isIn: Bool) throws { try Data(#"{"pluggedIn":\#(isIn)}"#.utf8).write(to: URL(fileURLWithPath: file)) }
        try plug(true)
        var policy = QueuePolicy(), awake: StayAwake? = StayAwake(MachineProbe(["HOG_QUEUE_TEST": file]))
        #expect(awake?.look([], policy) == false && !holds())
        #expect(awake?.look([ticket(1)], policy) == true && holds())
        #expect(awake?.look([], policy) == true && holds(), "a while after")
        try plug(false)
        #expect(awake?.look([ticket(1)], policy) == false && !holds(), "on battery")
        try plug(true)
        policy.keepAwake = false
        #expect(awake?.look([ticket(1)], policy) == false && !holds(), "switched off")
        policy.keepAwake = true
        #expect(awake?.look([ticket(1)], policy) == true && holds())
        awake = nil
        #expect(!holds())
        #expect(try JSONDecoder().decode(QueuePolicy.self, from: Data("{}".utf8)).keepAwake && !JSONDecoder().decode(QueuePolicy.self, from: Data(#"{"keepAwake":false}"#.utf8)).keepAwake)
        // Made-up numbers alone never touch the real machine.
        #expect(!StayAwake(MachineProbe(["HOG_QUEUE_TEST": "{}"])).look([ticket(1)], policy))
    }
}

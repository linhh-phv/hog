import Foundation
import IOKit.ps
import IOKit.pwr_mgt

/// Keeps the machine from falling asleep while commands run or stand in line.
///
/// macOS goes by the person, not by the work: with nobody there and the display dark the machine sleeps after a minute (`pmset sleep`), whatever runs on it. Seen: five seconds after the last program that held it
/// awake had ended, in the middle of three commands, and for 75 minutes. So the part of hog that is always there holds what `caffeinate -i` holds. The display goes dark as ever, and the machine still sleeps
/// when its lid is closed, when somebody tells it to and when the battery runs low. Whatever becomes of hog, macOS takes back what a process held as soon as that is gone.
///
/// Only while it is plugged in: what is worth the battery is for the person to say.
public final class StayAwake: @unchecked Sendable {  // for one thread at a time
    /// Is there work to stay awake for?
    struct Work {
        /// Sessions read and think between two commands. In a day of work the longest such gap was under 9 minutes.
        var afterMs = 15 * 60_000.0
        /// Nothing has ended for that long: what runs hangs, or never ends.
        static let hopeMs = 6 * 3_600_000.0
        private var running: Set<Int32> = [], wasBusy = false, busyAt = -Double.infinity, endedAt = 0.0

        /// `now`: by a clock that stands still while the machine sleeps.
        mutating func look(_ tickets: [Ticket], isAwayHour: Bool, now: Double) -> Bool {
            // What a session started past the gate, or left running, is in the books only for its memory: it may be a server that stays for days. A command whose own watcher was killed looks the same, which is rare:
            // then the others in the queue are what counts.
            let own = tickets.filter { $0.by != TicketStore.heir }, runs = Set(Admission.running(own).map(\.id))
            // One that waits for nobody to be there gets in within minutes at such an hour. At any other it would keep the machine awake all day for nothing.
            let isBusy = !runs.isEmpty || !Admission.waiting(own).isEmpty || isAwayHour && !Admission.untilAway(own).isEmpty
            if !running.isSubset(of: runs) || isBusy && !wasBusy { endedAt = now }
            (running, wasBusy) = (runs, isBusy)
            if isBusy { busyAt = now }
            return now - busyAt <= afterMs && now - endedAt <= Self.hopeMs
        }
    }

    /// What `pmset -g assertions` says it is for.
    static let reason = "hog: commands are running or waiting"

    private let probe: MachineProbe
    private var work = Work()
    private var held: IOPMAssertionID?

    public init(_ probe: MachineProbe) {
        self.probe = probe
        if let s = probe.fake?.awakeS { work.afterMs = s * 1000 }
    }

    /// Every few seconds. Returns whether it holds the machine awake now.
    public func look(_ tickets: [Ticket], _ policy: QueuePolicy) -> Bool {
        let isWanted = work.look(tickets, isAwayHour: policy.isAwayHour(Date()), now: Double(DispatchTime.now().uptimeNanoseconds) / 1e6)
        if isWanted, policy.keepAwake, probe.isPluggedIn() {
            var id = IOPMAssertionID(0)
            if held == nil, IOPMAssertionCreateWithName(kIOPMAssertPreventUserIdleSystemSleep as CFString, IOPMAssertionLevel(kIOPMAssertionLevelOn), Self.reason as CFString, &id) == kIOReturnSuccess { held = id }
        } else if let id = held {
            IOPMAssertionRelease(id)
            held = nil
        }
        return held != nil
    }

    deinit { if let held { IOPMAssertionRelease(held) } }
}

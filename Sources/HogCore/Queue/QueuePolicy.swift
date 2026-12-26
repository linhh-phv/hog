import Foundation

/// Limits for heavy commands, in percent of the machine's RAM (run-queue design, section 3).
public struct QueueLimits: Codable, Sendable, Equatable {
    /// The most that running commands may reserve together.
    public var budgetPct: Double
    /// What must still be free after one more command is let in.
    public var keepFreePct: Double
    /// Below this while commands run, one of them gives way.
    public var brakePct: Double
    /// With less idle CPU than this one more command waits; `nil` = as `QueuePolicy.cpuIdlePct` says.
    public var cpuIdlePct: Double?
    /// Not a setting: somebody is at the machine, and some sessions work on their own. Everybody else's commands need no more than the memory they take (`Admission.needsOnlyRoom`).
    public var othersFirst = false

    enum CodingKeys: String, CodingKey { case budgetPct, keepFreePct, brakePct, cpuIdlePct }

    /// Below this the machine is about to go down: 10 % with the brake at 15. One machine panicked at 12, after minutes of getting there.
    public var floorPct: Double { brakePct * 2 / 3 }

    /// For a command that is running already: the brake it was let in with, if that was lower. It must not be stopped because the clock says that somebody is at the machine now.
    public func keeping(brakePct: Double) -> QueueLimits {
        var limits = self
        limits.brakePct = min(self.brakePct, brakePct)
        return limits
    }

    public init(budgetPct: Double, keepFreePct: Double, brakePct: Double, cpuIdlePct: Double? = nil) {
        self.budgetPct = budgetPct; self.keepFreePct = keepFreePct; self.brakePct = brakePct; self.cpuIdlePct = cpuIdlePct
    }

    /// As a file has them: what it does not name stays what it is for that hour. Only the CPU's number is then the general one (`QueuePolicy.cpuIdlePct`).
    struct Given: Decodable {
        var budgetPct: Double?, keepFreePct: Double?, brakePct: Double?, cpuIdlePct: Double?
        func over(_ usual: QueueLimits) -> QueueLimits {
            QueueLimits(budgetPct: budgetPct ?? usual.budgetPct, keepFreePct: keepFreePct ?? usual.keepFreePct, brakePct: brakePct ?? usual.brakePct, cpuIdlePct: cpuIdlePct)
        }
    }
}

/// When heavy commands may run together. Read from `~/.config/hog/config.json` › `queue`; every missing key keeps its default,
/// and a file that cannot be read never stops hog: it uses the defaults and says so.
public struct QueuePolicy: Codable, Sendable, Equatable {
    /// Hours a person sits at the machine: more is kept free then.
    public struct BusyHours: Codable, Sendable, Equatable {
        /// 0 = Sunday … 6 = Saturday. A file that does not name them means all.
        public var days: [Int]
        /// `["08:00", "11:15"]` pairs; the end is not included. One that ends before it begins goes on after midnight, if that day is one of them too. A file that names none means the whole day.
        public var ranges: [[String]]
        public init(days: [Int] = [], ranges: [[String]] = []) { self.days = days; self.ranges = ranges }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            self.init(days: try c.decodeIfPresent([Int].self, forKey: .days) ?? Array(0...6), ranges: try QueuePolicy.times(c.decodeIfPresent([[String]].self, forKey: .ranges) ?? [["00:00", "24:00"]]))
        }
    }

    /// `7:45` → `07:45`: they are compared as text. What is no time of day would quietly stand for some other hour, so a file with that in it is refused.
    static func times(_ ranges: [[String]]) throws -> [[String]] {
        try ranges.map { range in
            let times = range.compactMap { s -> String? in
                let p = s.split(separator: ":", omittingEmptySubsequences: false).map { $0.count <= 2 ? Int($0) : nil }
                guard p.count == 2, let h = p[0], let m = p[1], s.hasSuffix(String(format: ":%02d", m)), (0...59).contains(m), h >= 0, h * 60 + m <= 24 * 60 else { return nil }
                return String(format: "%02d:%02d", h, m)
            }
            guard range.count == 2, times.count == 2 else { throw DecodingError.dataCorrupted(.init(codingPath: [], debugDescription: "\(range) is not a pair of times like [\"19:15\", \"07:45\"]")) }
            return times
        }
    }

    /// When nobody sits at the machine. What whoever does would feel for minutes (`HeavyFamily.Program.disturbs`) waits for that, when a session runs it that works on its own (`unattended`).
    public struct AwayHours: Codable, Sendable, Equatable {
        /// 0 = Sunday … 6 = Saturday. On every other day it is only a matter of `idleMinutes`.
        public var days: [Int]
        /// As in `BusyHours`. One that ends before it begins goes on after midnight. Let it end a little before the person is back: nothing that runs by then is stopped.
        public var ranges: [[String]]
        /// And nobody has touched the keyboard, the mouse or the trackpad for so long.
        public var idleMinutes: Double
        public init(days: [Int] = [], ranges: [[String]] = [], idleMinutes: Double = 5) { self.days = days; self.ranges = ranges; self.idleMinutes = idleMinutes }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            self.init(days: try c.decodeIfPresent([Int].self, forKey: .days) ?? [], ranges: try QueuePolicy.times(c.decodeIfPresent([[String]].self, forKey: .ranges) ?? []), idleMinutes: try c.decodeIfPresent(Double.self, forKey: .idleMinutes) ?? 5)
        }
    }

    public var busyHours = BusyHours()
    /// `nil` = nothing waits for that.
    public var awayHours: AwayHours?
    public var busy = QueueLimits(budgetPct: 25, keepFreePct: 30, brakePct: 20)
    public var idle = QueueLimits(budgetPct: 60, keepFreePct: 20, brakePct: 15, cpuIdlePct: 10)
    /// Reserved for a command that does not say how much it needs.
    public var defaultRamGb = 3.0
    /// With less idle CPU than this, a second command waits, unless the limits of the hour say something else. An urgent one never does: it has a better priority than the
    /// others (`niceness`), and gets its part of the CPU from them. Next to one that needs the machine to be calm (`Ticket.calm`) this is the number at any hour.
    public var cpuIdlePct = 25.0
    /// Memory overflows to the disk: with less free disk than this nothing heavy starts.
    public var minDiskGb = 8.0
    /// A command that uses no CPU for this long goes on, but nothing more is set aside for it than what it holds.
    public var stuckMinutes = 10.0
    /// Folders whose Claude sessions work on their own: nobody sits there waiting for them. In `busyHours` everybody else's commands go before theirs (`Courtesy`).
    public var unattended: [String] = []
    /// While commands run or stand in line, and the machine is plugged in, it does not fall asleep (`StayAwake`).
    public var keepAwake = true

    /// The brake never sits lower than this, whatever a file says: a 16 GB machine has panicked while `freePct` read 12.
    public static let lowestBrakePct = 15.0

    public init() {}

    enum CodingKeys: String, CodingKey { case busyHours, awayHours, busy, idle, defaultRamGb, cpuIdlePct, minDiskGb, stuckMinutes, unattended, keepAwake }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = QueuePolicy()
        busyHours = try c.decodeIfPresent(BusyHours.self, forKey: .busyHours) ?? d.busyHours
        awayHours = try c.decodeIfPresent(AwayHours.self, forKey: .awayHours)
        busy = try c.decodeIfPresent(QueueLimits.Given.self, forKey: .busy)?.over(d.busy) ?? d.busy
        idle = try c.decodeIfPresent(QueueLimits.Given.self, forKey: .idle)?.over(d.idle) ?? d.idle
        defaultRamGb = try c.decodeIfPresent(Double.self, forKey: .defaultRamGb) ?? d.defaultRamGb
        let general = try c.decodeIfPresent(Double.self, forKey: .cpuIdlePct)
        cpuIdlePct = general ?? d.cpuIdlePct
        // The general number is meant for every hour unless the hour has its own. When a file says neither, nobody has chosen the general one.
        if general == nil, idle.cpuIdlePct == nil { idle.cpuIdlePct = d.idle.cpuIdlePct }
        minDiskGb = try c.decodeIfPresent(Double.self, forKey: .minDiskGb) ?? d.minDiskGb
        stuckMinutes = try c.decodeIfPresent(Double.self, forKey: .stuckMinutes) ?? d.stuckMinutes
        unattended = try c.decodeIfPresent([String].self, forKey: .unattended) ?? d.unattended
        keepAwake = try c.decodeIfPresent(Bool.self, forKey: .keepAwake) ?? d.keepAwake
    }

    public enum Mode: String, Codable, Sendable { case busy, idle }

    /// How far a command steps back behind what the person is doing. An urgent one, and one that needs the machine to be calm, less than the others; one that starts while
    /// another needs that, further, and so does one that stands behind the others (`Courtesy`). Once is all there is: macOS lets nobody but root take it back.
    static func niceness(_ mode: Mode, rank: Int, calm: Bool = false, besideCalm: Bool = false) -> Int32 {
        min(20, (mode == .busy ? 15 : 10) - (Ticket.isUrgent(rank) || calm ? 5 : 0) + (besideCalm && !calm ? 5 : 0) + (rank >= Courtesy.behind ? 5 : 0))
    }

    /// The mode and its limits at a moment, with the brake raised to `lowestBrakePct` when a file asks for less.
    public func mode(at date: Date, calendar: Calendar = .current) -> (mode: Mode, limits: QueueLimits) {
        let (day, hhmm) = Self.clock(date, calendar)
        let isBusy = busyHours.days.contains(day) && Self.isIn(busyHours.ranges, hhmm)
        var limits = isBusy ? busy : idle
        limits.brakePct = max(limits.brakePct, Self.lowestBrakePct)
        limits.othersFirst = isBusy && !unattended.isEmpty
        return (isBusy ? .busy : .idle, limits)
    }

    /// 0 = Sunday, and `19:15`.
    private static func clock(_ date: Date, _ calendar: Calendar) -> (day: Int, hhmm: String) {
        let c = calendar.dateComponents([.weekday, .hour, .minute], from: date)
        return ((c.weekday ?? 1) - 1, String(format: "%02d:%02d", c.hour ?? 0, c.minute ?? 0))
    }

    /// Texts like these compare as the times they are. A range that ends before it begins goes on after midnight.
    private static func isIn(_ ranges: [[String]], _ hhmm: String) -> Bool {
        ranges.contains { r in r.count == 2 && (r[0] <= r[1] ? hhmm >= r[0] && hhmm < r[1] : hhmm >= r[0] || hhmm < r[1]) }
    }

    /// Is this one of `awayHours`?
    func isAwayHour(_ date: Date, _ calendar: Calendar = .current) -> Bool {
        guard let awayHours else { return true }
        let (day, hhmm) = Self.clock(date, calendar)
        return !awayHours.days.contains(day) || Self.isIn(awayHours.ranges, hhmm)
    }

    /// `nil` = nobody is at the machine: it is an hour for that, and nobody has touched it for a while (`untouchedS`; where that cannot be measured the clock decides alone). Otherwise what a command
    /// that waits for it is told.
    public func presence(at date: Date, untouchedS: Double?, calendar: Calendar = .current) -> WaitReason? {
        guard let awayHours else { return nil }
        if isAwayHour(date, calendar) { return (untouchedS ?? .infinity) >= awayHours.idleMinutes * 60 ? nil : .present(from: nil, inDays: 0, idleMinutes: awayHours.idleMinutes) }
        let today = calendar.startOfDay(for: date)
        // Such an hour begins with one of the ranges, or with a day that has none.
        let next = (0...7).lazy.flatMap { ahead -> [(at: Date, days: Int)] in
            guard let day = calendar.date(byAdding: .day, value: ahead, to: today) else { return [] }
            let starts = ["00:00"] + awayHours.ranges.compactMap(\.first)
            return starts.compactMap { s in
                let p = s.split(separator: ":").compactMap { Int($0) }
                return p.count == 2 ? calendar.date(bySettingHour: p[0], minute: p[1], second: 0, of: day).map { ($0, ahead) } : nil
            }.sorted { $0.at < $1.at }
        }.first { $0.at > date && isAwayHour($0.at, calendar) }
        return .present(from: next.map { Self.clock($0.at, calendar).hhmm }, inDays: next?.days, idleMinutes: awayHours.idleMinutes)
    }

    /// `limits` for `t`, which runs and was let in when the brake was at `brakePct`. While somebody is at the machine the brake is higher so that what sessions run on their own gives way early; those that
    /// go first give way where they would at any other hour. Otherwise one that was let in with nobody there would go on, and the person's own command stand still for it.
    func limits(_ limits: QueueLimits, for t: Ticket, since brakePct: Double) -> QueueLimits {
        limits.keeping(brakePct: Admission.needsOnlyRoom(t, limits) ? min(brakePct, max(idle.brakePct, Self.lowestBrakePct)) : brakePct)
    }

    /// `HOG_QUEUE_POLICY` (a file, or the JSON itself), else `~/.config/hog/config.json` › `queue`, else the defaults.
    public static func load(environment: [String: String] = ProcessInfo.processInfo.environment,
                            home: String = NSHomeDirectory()) -> (policy: QueuePolicy, warning: String?) {
        let given = environment["HOG_QUEUE_POLICY"].flatMap { $0.isEmpty ? nil : $0 }
        let path = given ?? home + "/.config/hog/config.json"
        let data: Data
        if let given, given.hasPrefix("{") {
            data = Data(given.utf8)
        } else if let d = FileManager.default.contents(atPath: path) {
            data = d
        } else {
            return (QueuePolicy(), given == nil ? nil : "cannot read \(Privacy.scrubPath(path, home: home))")
        }
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return (QueuePolicy(), "\(given?.hasPrefix("{") == true ? "HOG_QUEUE_POLICY" : Privacy.scrubPath(path, home: home)) is not a JSON object")
        }
        // The config file holds other settings too: without a `queue` key there is nothing to read in it.
        guard let found = object["queue"] ?? (given == nil ? nil : object) else { return (QueuePolicy(), nil) }
        // Anything else would end the program (`JSONSerialization` throws what Swift cannot catch).
        guard let section = found as? [String: Any] else { return (QueuePolicy(), "queue settings ignored: not an object") }
        do {
            let policy = try JSONDecoder().decode(QueuePolicy.self, from: JSONSerialization.data(withJSONObject: section))
            return (policy, nil)
        } catch {
            return (QueuePolicy(), "queue settings ignored: \(error)")
        }
    }
}

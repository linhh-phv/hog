import Foundation

/// The queue as a person reads it: which commands run, are paused or wait, and whether there is room for more. Pure: tickets and
/// measurements in, words and numbers out; the menu bar app only draws it.
public struct QueueOverview: Sendable, Equatable {
    public struct Command: Sendable, Equatable, Identifiable {
        public enum State: Sendable, Equatable, Codable { case running, paused, waiting(position: Int) }
        public var id: Int32
        /// What it does, in plain words ("Chạy test"), when hog can tell.
        public var kind: String?
        /// The command without its wrappers and folders ("jest --shard=1/3").
        public var name: String
        /// `name` is what somebody said the command is for, not the command itself.
        public var isDescribed = false
        public var place: String
        public var state: State
        public var askedGb: Double
        public var usedGb: Double?
        /// It uses more than was planned for it, so of its kind it is the first to give way.
        public var isOver = false
        /// The keeper watches it: it did not come through the queue, or whoever watched it is gone.
        public var rescued = false
        /// It is changing something outside this machine right now, so it is the last one to give way.
        public var isOutside = false
        /// When it started; when it was asked for while it waits.
        public var since: Date
        /// Why it waits, as the tool that wrote the ticket says it.
        public var why: String?
        /// A person has said that it is to run now, and there is not enough memory for it yet.
        public var isWanted = false
        /// hog is stopping it: it is listed with those that run until it is gone, and nothing about it can be pressed any more.
        public var isLeaving = false
        /// It was asked to leave the line, had got in by then, and goes on (`Ticket.stays`).
        public var stays = false
        /// Why it waits, worked out from the tickets and the machine as they are now (`Admission.decide`). `nil` = it is about to get in, or it does not wait.
        public var reason: WaitReason?
        /// The sum the queue does for it, short or not; `nil` = free memory is not measured, or it does not wait.
        public var sum: Sum?
        /// Only the memory that is really there counts for it (`Admission.needsOnlyRoom`): first in line, nothing a person could press would get it in any sooner.
        public var onlyRoom = false
        /// What the ticket says it is for (`JobLabel`); `nil` on a ticket that does not say.
        public var project: String?
        public var tool: String?
        public var unattended: Bool?
        /// The top of its tree of processes, once it runs.
        public var rootPid: Int32?
        /// It works a screen or measures time: next to it others get in more slowly.
        public var needsCalm = false
        /// It waits, a session stands there for it, and it is before one that came earlier (`Ticket.quick`).
        public var passes = false
        /// It waits until nobody is at the machine, apart from the line of the others: it stands after all of them and has no place among them.
        public var untilAway = false
    }

    /// What is compared when a command asks for memory, as `Admission.fits` does it: there is room when `freeGb − keptGb − claimedGb` is at least what it asks for.
    public struct Sum: Sendable, Equatable {
        public var freeGb: Double
        /// Kept back from this command: what the hour keeps (`usualKeptGb`), less `patientGb` once it has been first in line for a minute, more by `warnedGb` while macOS warns.
        public var keptGb: Double
        /// What those that run have asked for and not taken yet, as far as they count against this one.
        public var claimedGb: Double
        /// Below this a running command gives way (`QueueLimits.brakePct`).
        public var floorGb: Double
        public var usualKeptGb: Double
        public var patientGb: Double
        public var warnedGb: Double
        /// Only those like it count against it (`Admission.rivals`).
        public var ownOnly: Bool
    }

    public var running: [Command] = []
    public var paused: [Command] = []
    public var waiting: [Command] = []
    /// Memory that could still be given out now; `nil` = not measured.
    public var roomGb: Double?
    /// Why not even a small new command gets in right now.
    public enum Full: Sendable, Equatable { case memory, cpu, disk, ports, held }
    /// `nil`: there is room.
    public var full: Full?
    public var accepting: Bool { full == nil }
    /// One command asked to run alone and does: the others wait, though the machine is not full.
    public var alone = false
    /// Coordination is switched off until then.
    public var offUntil: Date?
    /// Every command in the queue was let in by another tool that shares it: hog itself is not coordinating right now.
    public var byBackup = false
    /// The sum for the first in line, or for an ordinary command when nobody waits; `nil` = free memory is not measured.
    public var sum: Sum?
    /// Some sessions work on their own here (`QueuePolicy.unattended`), so a command is either theirs or the person's.
    public var hasUnattended = false
    /// The machine as it was measured for all of the above, and where its brake is at this hour.
    public var machine = MachineState(totalGb: 0, freePct: nil)
    public var floorGb = 0.0

    public init() {}

    public var isEmpty: Bool { running.isEmpty && paused.isEmpty && waiting.isEmpty }
    /// Those that wait for room or for their turn. One that waits until nobody is at the machine is listed with them and is not in the line: no badge counts it.
    public var inLine: [Command] { waiting.filter { !$0.untilAway } }
    public var total: Int { running.count + paused.count + waiting.count }

    /// The smallest command worth queueing. "Full" means not even this fits; asking about a big one would call a machine full that
    /// still takes work.
    public static let smallestGb = 1.0

    public static func make(tickets: [Ticket], machine: MachineState, policy: QueuePolicy, at now: Date, offUntil: Date? = nil, lang: Lang) -> QueueOverview {
        var o = QueueOverview()
        o.offUntil = offUntil
        let queued = tickets.filter { !$0.isStray }
        o.byBackup = !queued.isEmpty && queued.allSatisfy { $0.by != "hog" }
        let nowMs = now.timeIntervalSince1970 * 1000
        let running = Admission.running(tickets), (mode, limits) = policy.mode(at: now)
        o.running = running.filter { !$0.isPaused }.map { command($0, .running, lang) }
        o.paused = running.filter(\.isPaused).map { command($0, .paused, lang) }
        o.hasUnattended = !policy.unattended.isEmpty
        (o.machine, o.floorGb) = (machine, limits.brakePct / 100 * machine.totalGb)
        // Those for when nobody is at the machine come last: they wait for no room, and their tickets say for what.
        let line = Admission.waiting(tickets)
        o.waiting = (line + Admission.untilAway(tickets)).enumerated().map { i, t in
            var c = command(t, .waiting(position: i + 1), lang)
            c.untilAway = t.untilAway == true
            guard !c.untilAway else { return c }
            c.passes = Admission.passes(t, in: line)
            // Switched off: nobody waits for room.
            if offUntil == nil { c.reason = Admission.decide(t, among: tickets, machine: machine, policy: policy, mode: mode, limits: limits, now: nowMs) }
            c.sum = Admission.sum(for: t, among: tickets, machine: machine, limits: limits, now: nowMs)
            c.onlyRoom = Admission.needsOnlyRoom(t, limits)
            return c
        }
        o.sum = o.waiting.first { !$0.untilAway }?.sum ?? Admission.sum(for: Ticket(id: 0, at: nowMs, ram: 0, name: ""), among: tickets, machine: machine, limits: limits, now: nowMs)

        o.roomGb = Admission.spareGb(tickets, machine: machine, limits: limits, now: nowMs)
        let small = Ticket(id: 0, at: nowMs, ram: smallestGb, name: "")
        guard offUntil == nil else { return o }  // switched off: everything runs
        // Only what runs decides: those who wait stand in line, that is not the machine being full. Nor is it while one of them is being stopped.
        switch Admission.decide(small, among: running.filter { $0.leaving == nil }, machine: machine, policy: policy, mode: mode, limits: limits, now: nowMs) {
        case .pressure, .room, .pausedFirst: o.full = .memory
        case .cpu, .calm(_, .some, _): o.full = .cpu
        case .disk: o.full = .disk
        case .ports: o.full = .ports
        case .budget: o.full = .held
        case .soloRunning: o.alone = true
        case nil, .behind, .wantsSolo, .unmeasured, .calm, .present: break
        }
        return o
    }

    static func command(_ t: Ticket, _ state: Command.State, _ lang: Lang) -> Command {
        let (name, kind) = CommandWords.read(t.name, lang)
        let waits = if case .waiting = state { true } else { false }
        return Command(id: t.id, kind: kind, name: name, isDescribed: !t.isStray && CommandWords.isDescription(t.name), place: t.place, state: state, askedGb: t.ram, usedGb: t.used.map { $0 + (t.elsewhere ?? 0) }, isOver: t.over == true, rescued: t.isStray, isOutside: t.firm == true,
                       since: Date(timeIntervalSince1970: (waits ? t.at : t.since ?? t.at) / 1000), why: waits ? t.why : nil, isWanted: waits && t.rank < 0 && t.lineOnly != true, isLeaving: t.leaving != nil, stays: t.stays != nil,
                       project: t.project, tool: t.tool, unattended: t.unattended, rootPid: waits ? nil : t.root?.pid, needsCalm: t.needsCalm)
    }

    /// One line above the list: is there room, why not, and is hog coordinating at all. The machine may be fine and still have no
    /// room for one more heavy command, so it never says the machine is in trouble.
    public func headline(_ lang: Lang) -> String {
        let vi = lang == .vi
        if offUntil != nil { return vi ? "Đang tạm ngưng điều phối" : "Coordination is off" }
        switch full {
        case .memory?: return vi ? "Chưa đủ RAM cho job nặng mới" : "Not enough RAM for a heavy job"
        case .cpu?: return vi ? "CPU đang kín, job nặng chờ" : "CPU is busy, heavy jobs wait"
        case .disk?: return vi ? "Ổ đĩa sắp đầy, job nặng chờ" : "Disk nearly full, jobs wait"
        case .ports?: return vi ? "Cổng mạng gần hết, job nặng chờ" : "Network ports nearly gone"
        case .held?: return vi ? "Hết chỗ, job nặng chờ" : "No room left, heavy jobs wait"
        case nil: break
        }
        if alone { return vi ? "Có job xin chạy một mình" : "A job asked to run alone" }
        guard let roomGb else { return vi ? "Chưa đo được còn bao nhiêu chỗ" : "Free room not measured" }
        return vi ? "Còn chỗ cho \(Format.gb(roomGb, lang)) nữa" : "Room for \(Format.gb(roomGb, lang)) more"
    }

    /// "còn 42 phút": until hog coordinates again; `nil` while it does.
    public func offLeft(at now: Date, _ lang: Lang) -> String? {
        guard let offUntil else { return nil }
        let left = max(1, Int((offUntil.timeIntervalSince(now) / 60).rounded(.up).clamped(to: 0...10_000)))
        return lang == .vi ? "còn \(left) phút" : "\(left) min left"
    }

    /// What switching the coordination off sets loose at once; `nil` when nothing waits, so there is nothing to ask about.
    public func offWarning(_ lang: Lang) -> String? {
        let vi = lang == .vi
        let parts = [(waiting.count, vi ? "đang chờ" : "waiting"), (paused.count, vi ? "đang nghỉ" : "paused")].filter { $0.0 > 0 }
            .map { n, what in vi ? "\(n) job \(what)" : "\(n) \(what) job\(n == 1 ? "" : "s")" }
        guard !parts.isEmpty else { return nil }
        return vi ? parts.joined(separator: " và ") + " sẽ lần lượt chạy ngay, hog chỉ còn can thiệp khi máy sắp cạn hẳn RAM."
            : parts.joined(separator: " and ") + " will start right away, one after another. hog then only steps in when memory is about to run out."
    }
}

extension Admission {
    /// The numbers `fits` compares for `me`, for whoever shows them: also when there is room, and something else keeps it waiting. Put together from the same parts as `look` does
    /// it, so the two cannot say different things.
    static func sum(for me: Ticket, among tickets: [Ticket], machine: MachineState, limits: QueueLimits, now: Double) -> QueueOverview.Sum? {
        guard let free = machine.freePct else { return nil }
        // A more urgent one that came later is not overtaken by one that has had the first place for longer.
        let isOvertaken = waiting(tickets).contains { $0.id != me.id && before($0, me) && !$0.isAsleep(now: now) && $0.rank < me.rank }
        let patient = isOvertaken ? limits : Self.limits(limits, for: me, now: now), own = Self.limits(patient, warnedBy: machine, for: me)
        let rivals = rivals(running(tickets.filter { $0.id != me.id }), of: me, own), gb = machine.totalGb / 100
        return .init(freeGb: free * gb, keptGb: own.keepFreePct * gb, claimedGb: claimedGb(rivals, now: now), floorGb: limits.brakePct * gb, usualKeptGb: limits.keepFreePct * gb,
                     patientGb: (limits.keepFreePct - patient.keepFreePct) * gb, warnedGb: (own.keepFreePct - patient.keepFreePct) * gb, ownOnly: needsOnlyRoom(me, limits))
    }
}

/// Turns a command line into something a person can read at a glance.
public enum CommandWords {
    /// Words that only start another program, with how many words of their own follow them.
    static let wrappers: [String: Int] = ["bash": 0, "sh": 0, "zsh": 0, "node": 0, "env": 0, "nice": 0, "nohup": 0, "time": 0, "exec": 0, "command": 0,
                                          "corepack": 0, "npx": 0, "caffeinate": 0, "timeout": 1, "gtimeout": 1, "xcrun": 0, "perl": 2, "sudo": 0]
    /// Flags of those wrappers that take a value.
    static let valueFlags: Set<String> = ["-n", "-u", "-s", "-k", "-t", "-w"]

    /// What common tools do. First match wins; every word must appear in the readable name.
    static let kinds: [(words: [String], vi: String, en: String)] = [
        (["test"], "Chạy test", "Running tests"), (["tests"], "Chạy test", "Running tests"), (["jest"], "Chạy test", "Running tests"), (["vitest"], "Chạy test", "Running tests"),
        (["pytest"], "Chạy test", "Running tests"), (["xctest"], "Chạy test", "Running tests"), (["maestro"], "Chạy test", "Running tests"),
        (["eslint"], "Soát mã", "Checking code"), (["lint"], "Soát mã", "Checking code"), (["tsc"], "Kiểm kiểu dữ liệu", "Checking types"),
        (["typecheck"], "Kiểm kiểu dữ liệu", "Checking types"), (["type-check"], "Kiểm kiểu dữ liệu", "Checking types"),
        (["xcodebuild"], "Dựng app", "Building an app"), (["gradle"], "Dựng app", "Building an app"), (["gradlew"], "Dựng app", "Building an app"),
        (["build"], "Dựng bản", "Building"), (["export"], "Đóng gói", "Packaging"), (["bundle"], "Đóng gói", "Packaging"), (["push"], "Đẩy mã lên", "Pushing code"),
    ]

    /// The same for a family of tools in the log (`HeavyFamily`), where one name leaves no doubt what it does.
    static let families: [String: (vi: String, en: String)] = [
        "jest": ("Chạy test", "Running tests"), "node-test": ("Chạy test", "Running tests"), "pytest": ("Chạy test", "Running tests"), "browser-test": ("Chạy test", "Running tests"),
        "eslint": ("Soát mã", "Checking code"), "typescript": ("Kiểm kiểu dữ liệu", "Checking types"), "xcode": ("Dựng app", "Building an app"),
        "gradle": ("Dựng app", "Building an app"), "web-build": ("Dựng bản", "Building"), "whole-disk-search": ("Tìm trên cả ổ đĩa", "Searching the whole disk"),
    ]

    /// `kind` as the log has it: one family, or several with `+`.
    static func family(_ kind: String?, _ lang: Lang) -> String? {
        kind?.split(separator: "+").lazy.compactMap { families[String($0)] }.first.map { lang == .vi ? $0.vi : $0.en }
    }

    /// Words of a sentence that no command line has.
    private static let prose: Set<String> = ["the", "a", "an", "and", "for", "with", "of", "to"]

    /// Did somebody say what it does ("Run the unit tests"), or is this the command itself (`swift test`)? In doubt it is a command.
    static func isDescription(_ raw: String) -> Bool {
        let words = raw.split(whereSeparator: \.isWhitespace).map(String.init)
        guard words.count > 1, let first = words.first, !first.contains("="), !first.contains("/") else { return false }
        if raw.unicodeScalars.contains(where: { $0.properties.isAlphabetic && !$0.isASCII }) || first.first?.isUppercase == true { return true }
        guard !words.contains(where: { $0.hasPrefix("-") || $0.contains("/") || ["&&", "||", "|", ";"].contains($0) }) else { return false }
        return first.hasSuffix(":") || words.contains { prose.contains($0) }
    }

    public static func read(_ raw: String, _ lang: Lang) -> (name: String, kind: String?) {
        let name = short(raw)
        let words = Set(name.lowercased().split { !($0.isLetter || $0.isNumber || $0 == "-") }.map(String.init))
        let kind = kinds.first { $0.words.allSatisfy(words.contains) }
        return (name, kind.map { lang == .vi ? $0.vi : $0.en })
    }

    /// `nice -n 15 node node_modules/jest/bin/jest.js --shard=1/3` → `jest --shard=1/3`. A name somebody typed stays as it is.
    static func short(_ raw: String) -> String {
        let words = raw.split(whereSeparator: \.isWhitespace).map(String.init)
        var i = 0
        while i < words.count {
            let word = words[i]
            if word.contains("="), let first = word.first, first.isLetter || first == "_", !word.hasPrefix("-") { i += 1; continue }  // VAR=value
            guard let own = wrappers[(word as NSString).lastPathComponent] else { break }
            i += 1
            while i < words.count, words[i].hasPrefix("-") { i += valueFlags.contains(words[i]) ? 2 : 1 }
            i += own
        }
        guard i < words.count else { return raw }
        guard i > 0 || words[i].contains("/") else { return raw }
        var program = (words[i] as NSString).lastPathComponent
        for end in [".js", ".mjs", ".cjs"] where program.hasSuffix(end) { program = String(program.dropLast(end.count)) }
        let rest = words[(i + 1)...].map { $0.contains("/") && !$0.contains("=") ? ($0 as NSString).lastPathComponent : $0 }
        return ([program] + rest).joined(separator: " ")
    }
}

private extension Double {
    func clamped(to r: ClosedRange<Double>) -> Double { isFinite ? Swift.min(Swift.max(self, r.lowerBound), r.upperBound) : r.lowerBound }
}

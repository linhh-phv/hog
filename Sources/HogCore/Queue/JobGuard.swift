import Foundation

/// Why a running command was stopped.
public enum StopReason: Sendable, Equatable {
    case cancelled
    case overAsked(used: Double, asked: Double, biggest: String, biggestGb: Double)
    case machineLow(freePct: Double?)
    case pausedTooLong(minutes: Double)
    case stuck(minutes: Double)

    /// Memory is about to run out: the biggest process is killed at once instead of being asked.
    public var urgent: Bool {
        switch self {
        case .overAsked, .machineLow: true
        case .cancelled, .pausedTooLong, .stuck: false
        }
    }

    public var code: Int32 { self == .cancelled ? QueueCode.cancelled : QueueCode.stopped }

    /// For the log: whoever shows it to a person finds their own words.
    public var key: String {
        switch self {
        case .cancelled: "cancelled"
        case .overAsked: "share"
        case .machineLow: "memory"
        case .pausedTooLong: "paused"
        case .stuck: "stuck"
        }
    }

    public func text(_ lang: Lang) -> String {
        let vi = lang == .vi
        func gb(_ v: Double) -> String { QueueText.gb(v, lang) }
        switch self {
        case .cancelled: return vi ? "có người xin dừng (hog queue cancel)" : "someone asked it to stop (hog queue cancel)"
        case .overAsked(let used, let asked, let name, let big):
            return vi ? "cả cây dùng \(gb(used)), quá \(gb(asked)) đã xin (lớn nhất: \(name) \(gb(big))). Bớt luồng / chia nhỏ dữ liệu; thật sự cần hơn thì xin `--ram` cao hơn."
                : "it used \(gb(used)), more than the \(gb(asked)) it asked for (biggest: \(name) \(gb(big))). Use fewer workers or smaller batches, or ask for more with `--ram`."
        case .machineLow(let free):
            let left = free.map { "\(QueueText.whole($0)) %" } ?? "?"
            return vi ? "máy chỉ còn trống \(left) RAM, tạm dừng rồi vẫn chưa đủ. Không phải lỗi của lệnh: gọi lại, sẽ chạy khi máy đủ chỗ."
                : "only \(left) of the memory is free, and pausing it was not enough. Nothing is wrong with the command: run it again and it starts when there is room."
        case .pausedTooLong(let m):
            return vi ? "tạm dừng đã \(QueueText.whole(m)) phút mà máy chưa đủ RAM để chạy tiếp. Không phải lỗi của lệnh: gọi lại sau." : "paused for \(QueueText.whole(m)) minutes without enough memory to go on. Nothing is wrong with the command: run it again later."
        case .stuck(let m):
            return vi ? "đứng yên \(QueueText.whole(m)) phút (không dùng CPU) — coi như treo, nhả chỗ cho việc sau." : "no CPU used for \(QueueText.whole(m)) minutes: treated as hung, so others can run."
        }
    }
}

/// Exit codes of `hog run` besides the command's own.
public enum QueueCode {
    public static let usage: Int32 = 2
    /// Not its turn yet; nothing was run (EX_TEMPFAIL).
    public static let notYet: Int32 = 75
    public static let cannotRun: Int32 = 127
    public static let cancelled: Int32 = 130
    public static let stopped: Int32 = 137
}

/// Watches one running command, one tick at a time. Pure: measurements in, an action out, so every case is tested without
/// filling a real machine.
///
/// Order when memory runs short: **pause** first (nothing is lost, and what stops growing can be compressed), resume when there
/// is room, and only stop when the machine is still short after that.
public struct JobGuard: Sendable {
    public enum Action: Sendable, Equatable { 
        case none, pause, resume, stop(StopReason)
        /// The share hog guessed no longer fits: from now on it is this much.
        case share(Double)
        /// No CPU for a long time. A command whose share the caller named is stopped then; a guessed one only gives its place back.
        case idle
    }

    public struct Input: Sendable {
        public var ms: Double
        public var usedGb: Double
        public var cpuS: Double
        public var biggest: String = ""
        public var biggestGb: Double = 0
        public var machine: MachineState
        public var limits: QueueLimits
        public var cancelAsked = false
        /// A person said: go on now.
        public var resumeAsked = false
        /// The queue is switched off: nothing is stopped, except on request, and paused only when memory is about to run out.
        public var switchedOff = false
        /// It is changing something outside this machine right now (see `OutsideWork`), and there is hardly anything else to pause in it.
        public var isOutside = false
        /// Some of it is working outside, whatever the rest does.
        public var worksOutside = false
        public init(ms: Double, usedGb: Double, cpuS: Double, biggest: String = "", biggestGb: Double = 0, machine: MachineState, limits: QueueLimits, cancelAsked: Bool = false) {
            self.ms = ms; self.usedGb = usedGb; self.cpuS = cpuS; self.biggest = biggest; self.biggestGb = biggestGb
            self.machine = machine; self.limits = limits; self.cancelAsked = cancelAsked
        }
    }

    public let me: Int32
    public private(set) var askedGb: Double
    /// The share was hog's own guess, not the caller's word: it follows what the command really uses, and only the machine itself
    /// running short pauses or stops the command.
    let soft: Bool
    /// So long the guess counts even if much less is used; then what it has really needed is the better guess. Otherwise a server, or
    /// a build that stays open afterwards, would keep others out for hours.
    static let guessMs = 120_000.0
    private var peakGb = 0.0
    let stuckMinutes: Double
    /// Short this long before acting; half of it when macOS says critical.
    let brakeMs: Double
    /// How long a pause gets to help before the command is stopped.
    let graceMs: Double
    let tickMs: Double
    static let maxPauseMinutes = 15.0
    /// A command that does nothing but work outside the machine is not touched while it holds less than this.
    static let outsideGb = 1.0
    /// With less than this besides what works outside, pausing the rest would free nothing.
    public static let worthPausingGb = 0.3

    private var startedMs: Double
    private var trend = FreeTrend()
    private var lowSince: Double?
    private var roomSince: Double?
    private var stir: (ms: Double, cpuS: Double)
    private var last: (ms: Double, gb: Double)?
    private(set) var growthPerSecond = 0.0
    private(set) var pausedMs: Double?
    /// After a person said "go on", not paused again until then, unless memory is about to run out.
    private var leaveAloneUntilMs = 0.0
    static let leaveAloneMs = 60_000.0
    private var near = true

    public init(me: Int32, askedGb: Double, soft: Bool = false, startedMs: Double, stuckMinutes: Double = 10, brakeMs: Double = 3000, graceMs: Double = 10_000, tickMs: Double = 250) {
        self.me = me; self.askedGb = askedGb; self.soft = soft; self.startedMs = startedMs; self.stuckMinutes = stuckMinutes
        self.brakeMs = brakeMs; self.graceMs = graceMs; self.tickMs = tickMs
        stir = (startedMs, 0)
    }

    public var isPaused: Bool { pausedMs != nil }

    /// `tickets` is read only when somebody has to give way.
    public mutating func step(_ i: Input, tickets: () -> [Ticket]) -> Action {
        if let l = last {
            if i.ms > l.ms { growthPerSecond = max(0, (i.usedGb - l.gb) / (i.ms - l.ms) * 1000) }
            // The machine slept, hog itself was stopped, or the clock was set: nobody looked, so none of that time counts against the
            // command. A few seconds always do — on a choked machine that is how far apart two looks can be.
            let gap = i.ms - l.ms
            if gap < 0 || gap > Self.gapMs { shift(gap < 0 ? gap : gap - Self.gapMs) }
        }
        last = (i.ms, i.usedGb)
        if let free = i.machine.freePct { trend.add(ms: i.ms, freePct: free) }
        if i.cancelAsked { return .stop(.cancelled) }
        if i.resumeAsked {
            (lowSince, stir) = (nil, (i.ms, i.cpuS))
            if isPaused {
                (pausedMs, roomSince) = (nil, nil)
                leaveAloneUntilMs = i.ms + Self.leaveAloneMs
                return .resume
            }
        }
        if soft, !i.switchedOff {
            peakGb = max(peakGb, i.usedGb)
            let fit = max(peakGb * 1.2, 0.1)
            if i.usedGb > askedGb || (!isPaused && i.ms - startedMs >= Self.guessMs && fit < askedGb * 0.9) {
                askedGb = fit
                return .share(fit)
            }
        }
        let free = i.machine.freePct, critical = (i.machine.pressure ?? 1) >= 4
        if i.switchedOff { return whileSwitchedOff(i, tickets: tickets) }
        let low = critical || free.map { $0 < i.limits.brakePct } ?? false
        let floor = i.limits.brakePct / 2
        let imminent = free.map { $0 < floor } ?? false || trend.seconds(until: floor).map { $0 < 1 } ?? false
        near = low || imminent || free.map { $0 < i.limits.brakePct + 10 } ?? true || trend.seconds(until: i.limits.brakePct).map { $0 < 4 } ?? false

        // Waiting for a server uses no CPU.
        if i.worksOutside || i.isOutside { stir = (i.ms, i.cpuS) }
        // Half of what it does must not be left behind on the other side. Only when it is big itself and the machine is about to go
        // down, and the work with it, is it treated like any other.
        if i.isOutside, !isPaused, !(imminent && i.usedGb >= Self.outsideGb) {
            (lowSince, turn) = (nil, nil)
            return .none
        }
        if i.usedGb > askedGb * 1.1 { return .stop(.overAsked(used: i.usedGb, asked: askedGb, biggest: i.biggest, biggestGb: i.biggestGb)) }

        if let pausedAt = pausedMs { return whilePaused(i, since: pausedAt, low: low || imminent, tickets: tickets) }

        if abs(i.cpuS - stir.cpuS) >= 1 { stir = (i.ms, i.cpuS) }
        if imminent {
            // No time to agree on one: whoever is growing stops growing, and so does the one whose turn it is to give way.
            if growthPerSecond > 0.3 || giveWay(tickets(), paused: false, at: i.ms, patienceMs: brakeMs / 3, last: i.isOutside) { return pause(i.ms) }
        } else if low, i.ms >= leaveAloneUntilMs {
            let since = lowSince ?? i.ms
            lowSince = since
            if i.ms - since >= (critical ? brakeMs / 2 : brakeMs) {
                if giveWay(tickets(), paused: false, at: i.ms, patienceMs: brakeMs) { return pause(i.ms) }
                lowSince = i.ms  // another one gives way first; look again if that was not enough
            }
        } else {
            (lowSince, turn) = (nil, nil)
        }
        if i.ms - stir.ms > stuckMinutes * 60_000 {
            guard soft else { return .stop(.stuck(minutes: stuckMinutes)) }
            stir = (i.ms, i.cpuS)
            settle(i.usedGb)
            return .idle
        }
        return .none
    }

    /// Nobody queues, no share counts, nothing is stopped. What stays is the last resort: whoever switched hog off did not mean the
    /// machine to go down.
    private mutating func whileSwitchedOff(_ i: Input, tickets: () -> [Ticket]) -> Action {
        (lowSince, stir) = (nil, (i.ms, i.cpuS))
        let floor = i.limits.brakePct / 2, free = i.machine.freePct
        let imminent = free.map { $0 < floor } ?? false || trend.seconds(until: floor).map { $0 < 1 } ?? false
        near = imminent || free.map { $0 < i.limits.brakePct } ?? true
        if let since = pausedMs {
            guard !imminent, free.map({ $0 >= floor + 3 }) ?? true, i.ms - since >= brakeMs else { return .none }
            (pausedMs, roomSince) = (nil, nil)
            return .resume
        }
        guard imminent, !(i.isOutside && i.usedGb < Self.outsideGb) else { turn = nil; return .none }
        return growthPerSecond > 0.3 || giveWay(tickets(), paused: false, at: i.ms, patienceMs: brakeMs / 3, last: i.isOutside) ? pause(i.ms) : .none
    }

    /// Further apart than this, two looks are not one watch.
    static let gapMs = 5000.0

    /// Moves every "since" along with time nobody was looking.
    private mutating func shift(_ ms: Double) {
        startedMs += ms
        stir.ms += ms
        leaveAloneUntilMs += ms
        turn?.ms += ms
        (pausedMs, lowSince, roomSince) = (pausedMs.map { $0 + ms }, lowSince.map { $0 + ms }, roomSince.map { $0 + ms })
    }

    /// What it needed before no longer matters: the share follows what is used now.
    public mutating func settle(_ usedGb: Double) {
        guard soft else { return }
        (peakGb, askedGb) = (usedGb, max(usedGb * 1.2, 0.1))
    }

    private mutating func pause(_ ms: Double) -> Action {
        (pausedMs, lowSince, roomSince, turn) = (ms, nil, nil, nil)
        return .pause
    }

    private mutating func whilePaused(_ i: Input, since: Double, low: Bool, tickets: () -> [Ticket]) -> Action {
        if i.ms - since > Self.maxPauseMinutes * 60_000 { return .stop(.pausedTooLong(minutes: Self.maxPauseMinutes)) }
        if low {
            roomSince = nil
            return !i.isOutside && i.ms - since >= graceMs && giveWay(tickets(), paused: true, at: i.ms, patienceMs: brakeMs) ? .stop(.machineLow(freePct: i.machine.freePct)) : .none
        }
        let all = tickets()
        let othersRun = Admission.running(all).contains { $0.id != me && !$0.isFrozen }
        // Alone, a small margin is enough: nobody else is going to give memory back.
        guard let free = i.machine.freePct, free >= i.limits.brakePct + (othersRun ? 6 : 2) else { roomSince = nil; return .none }
        let from = roomSince ?? i.ms
        roomSince = from
        let first = Admission.running(all).filter(\.isFrozen).min { ($0.rank, $0.since ?? 0, Double($0.id)) < ($1.rank, $1.since ?? 0, Double($1.id)) }
        guard i.ms - from >= brakeMs, first == nil || first?.id == me else { return .none }
        (pausedMs, roomSince) = (nil, nil)
        stir = (i.ms, i.cpuS)
        return .resume
    }

    /// Whose turn it is to give way, and since when.
    private var turn: (id: Int32, ms: Double)?

    /// Is it this command's turn to give way, among the paused or the not paused ones? Each one gets `patienceMs` to do it; after that
    /// the next one acts as well: a watcher that hangs must not keep the others from saving the machine. A queue that cannot be read
    /// means yes.
    ///
    /// `last`: it is not in that line because it works outside the machine. It is asked too, after all the others.
    private mutating func giveWay(_ tickets: [Ticket], paused: Bool, at ms: Double, patienceMs: Double, last: Bool = false) -> Bool {
        let line = Admission.givingWay(tickets.filter { $0.isFrozen == paused && !(last && $0.id == me) }) + (last ? tickets.filter { $0.id == me } : [])
        guard let first = line.first else { return true }
        if turn?.id != first.id { turn = (first.id, ms) }
        let missed = (ms - (turn?.ms ?? ms)) / max(patienceMs, 1)
        return line.prefix(1 + QueueText.whole(min(max(missed, 0), 1000).rounded(.down))).contains { $0.id == me }
    }

    /// How long to sleep before looking again. A process can take gigabytes in a second, so look twenty times a second while it
    /// starts, grows fast, nears what it asked for, or the machine nears the brake.
    public func nextDelayMs(at ms: Double) -> Double {
        if isPaused { return min(tickMs, 250) }
        let used = last?.gb ?? 0
        // Passing a guessed share costs nothing, so only its growth matters.
        let nearShare = soft ? growthPerSecond > 0.3 : used > askedGb * 0.6 || used + growthPerSecond * 1.5 > askedGb
        let close = ms - startedMs < 2000 || nearShare || near
        return close ? min(tickMs, 50) : tickMs
    }
}

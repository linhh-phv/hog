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
/// When memory runs short, commands give way one after the other, all in the same order (`Admission.givingWay`): each is **paused** first — nothing is
/// lost, but nothing comes back either, it only stops growing — goes on when there is room, and is stopped when that was not enough.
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
        /// The queue is switched off: nobody gives way until memory is about to run out.
        public var switchedOff = false
        /// It holds something open outside this machine: a transaction, a lock, a change that is half made (see `OutsideWork`).
        public var worksOutside = false
        public init(ms: Double, usedGb: Double, cpuS: Double, biggest: String = "", biggestGb: Double = 0, machine: MachineState, limits: QueueLimits, cancelAsked: Bool = false) {
            self.ms = ms; self.usedGb = usedGb; self.cpuS = cpuS; self.biggest = biggest; self.biggestGb = biggestGb
            self.machine = machine; self.limits = limits; self.cancelAsked = cancelAsked
        }
    }

    /// How badly the machine needs memory back. `falling`: at this speed it is about to go down within a second, but it is not there yet, and commands are only
    /// paused for that.
    enum Need { case none, short, falling, urgent }

    public let me: Int32
    public private(set) var askedGb: Double
    /// The share was hog's own guess, not the caller's word: it follows what the command really uses, and only the machine itself
    /// running short pauses or stops the command.
    let soft: Bool
    /// It keeps everybody else waiting.
    let alone: Bool
    let stuckMinutes: Double
    /// Short this long before acting; half of it when macOS says critical.
    let brakeMs: Double
    /// How long a pause gets to help before the command is stopped.
    let graceMs: Double
    let tickMs: Double
    /// Below this a command is left alone, whatever it does: pausing or stopping it would give the machine nothing. So a program hog does not know, in the
    /// middle of something on a server, is hardly ever interrupted.
    let worthGb: Double
    public static let worthStoppingGb = 0.5
    /// So long the guess counts even if much less is used; then what it has really needed is the better guess. Otherwise a server, or
    /// a build that stays open afterwards, would keep others out for hours.
    static let guessMs = 120_000.0
    static let maxPauseMinutes = 15.0
    /// This much memory that nobody uses is room, whatever `freePct` says (see `MachineState.unusedGb`).
    static let roomyGb = 0.6
    /// After a person said "go on", not paused again until then, unless memory is about to run out.
    static let leaveAloneMs = 60_000.0
    /// Further apart than this, two looks are not one watch.
    static let gapMs = 5000.0

    /// With the machine about to go down a pause has no time to help: what is paused keeps its memory.
    var urgentGraceMs: Double { graceMs / 5 }
    /// A command that works outside keeps others out over there while it is paused, so that is for a moment: at least so long, at most so long.
    var momentMs: ClosedRange<Double> { graceMs * 0.1...graceMs * 0.3 }

    private var peakGb = 0.0
    private var startedMs: Double
    private var trend = FreeTrend()
    private(set) var growthPerSecond = 0.0
    private var last: (ms: Double, gb: Double)?
    /// Since when the machine has been short without a break.
    private var shortSince: Double?
    /// When it was last asked to give way, and did not have to.
    private var askedMs = -Double.infinity
    private var roomSince: Double?
    private var stir: (ms: Double, cpuS: Double)
    private(set) var pausedMs: Double?
    /// It was working outside when it was paused, and hog knew.
    private var pausedForAMoment = false
    private var looksWhilePaused = 0
    private var leaveAloneUntilMs = 0.0
    private var near = true
    /// Whose turn it is to be paused, and whose to be stopped, since when.
    private var turns: [Bool: (id: Int32, ms: Double)] = [:]

    public init(me: Int32, askedGb: Double, soft: Bool = false, alone: Bool = false, startedMs: Double, stuckMinutes: Double = 10, brakeMs: Double = 3000, graceMs: Double = 10_000,
                tickMs: Double = 250, worthGb: Double = worthStoppingGb) {
        self.me = me; self.askedGb = askedGb; self.soft = soft; self.alone = alone; self.startedMs = startedMs; self.stuckMinutes = stuckMinutes
        self.brakeMs = brakeMs; self.graceMs = graceMs; self.tickMs = tickMs; self.worthGb = worthGb
        stir = (startedMs, 0)
    }

    public var isPaused: Bool { pausedMs != nil }

    /// `tickets` is read only when somebody has to give way.
    public mutating func step(_ i: Input, tickets: () -> [Ticket]) -> Action {
        measure(i)
        if i.cancelAsked { return .stop(.cancelled) }
        if i.resumeAsked {
            (shortSince, stir) = (nil, (i.ms, i.cpuS))
            if isPaused {
                leaveAloneUntilMs = i.ms + Self.leaveAloneMs
                return resume(i)
            }
        }
        let share = i.switchedOff ? nil : follow(i), need = need(i)
        if need == .none { (shortSince, turns) = (nil, [:]) } else { shortSince = shortSince ?? i.ms }
        // Waiting for a server uses no CPU.
        if i.worksOutside || i.switchedOff || abs(i.cpuS - stir.cpuS) >= 1 { stir = (i.ms, i.cpuS) }
        // Passing its share is no reason to cut something off half-way on the other side.
        if !i.worksOutside, !i.switchedOff, i.usedGb > askedGb * 1.1 { return .stop(.overAsked(used: i.usedGb, asked: askedGb, biggest: i.biggest, biggestGb: i.biggestGb)) }
        let action = if let since = pausedMs { whilePaused(i, for: i.ms - since, need, tickets) } else { whileRunning(i, need, tickets) }
        return action == .none ? share.map(Action.share) ?? .none : action
    }

    private mutating func measure(_ i: Input) {
        if let l = last {
            if i.ms > l.ms { growthPerSecond = max(0, (i.usedGb - l.gb) / (i.ms - l.ms) * 1000) }
            // The machine slept, hog itself was stopped, or the clock was set: nobody looked, so none of that time counts against the
            // command. A few seconds always do — on a choked machine that is how far apart two looks can be.
            let gap = i.ms - l.ms
            if gap < 0 || gap > Self.gapMs { shift(gap < 0 ? gap : gap - Self.gapMs) }
        }
        last = (i.ms, i.usedGb)
        if let free = i.machine.freePct { trend.add(ms: i.ms, freePct: free) }
    }

    /// Moves every "since" along with time nobody was looking.
    private mutating func shift(_ ms: Double) {
        startedMs += ms
        stir.ms += ms
        leaveAloneUntilMs += ms
        askedMs += ms
        for k in turns.keys { turns[k]?.ms += ms }
        (pausedMs, shortSince, roomSince) = (pausedMs.map { $0 + ms }, shortSince.map { $0 + ms }, roomSince.map { $0 + ms })
    }

    private mutating func need(_ i: Input) -> Need {
        let free = i.machine.freePct, roomy = (i.machine.unusedGb ?? 0) >= Self.roomyGb, floor = i.limits.floorPct, brake = i.limits.brakePct
        let critical = (i.machine.pressure ?? 1) >= 4, low = critical || !roomy && free.map { $0 < brake } ?? false
        let falling = trend.seconds(until: floor).map { $0 < 1 } ?? false
        near = low || falling || free.map { $0 < brake + 10 } ?? true || trend.seconds(until: brake).map { $0 < 4 } ?? false
        return !roomy && free.map { $0 < floor } ?? false ? .urgent : falling ? .falling : low && !i.switchedOff ? .short : .none
    }

    /// What it needed before no longer matters: the share follows what is used now.
    public mutating func settle(_ usedGb: Double) {
        guard soft else { return }
        (peakGb, askedGb) = (usedGb, max(usedGb * 1.2, 0.1))
    }

    /// A guessed share that no longer fits.
    private mutating func follow(_ i: Input) -> Double? {
        guard soft else { return nil }
        peakGb = max(peakGb, i.usedGb)
        let fit = max(peakGb * 1.2, 0.1)
        guard i.usedGb > askedGb || (!isPaused && i.ms - startedMs >= Self.guessMs && fit < askedGb * 0.9) else { return nil }
        askedGb = fit
        return fit
    }

    // MARK: running

    private mutating func whileRunning(_ i: Input, _ need: Need, _ tickets: () -> [Ticket]) -> Action {
        let big = i.usedGb >= worthGb, critical = (i.machine.pressure ?? 1) >= 4
        switch need {
        case .none:
            break
        case .falling, .urgent:
            // No time to agree on one: whoever is growing stops growing, and so does the one whose turn it is to give way.
            if growthPerSecond > 0.3, big || !i.worksOutside { return pause(i) }
            if big, isMyTurn(i, tickets(), toStop: false, patienceMs: brakeMs / 3) { return pause(i) }
        case .short where big && !i.worksOutside:
            guard i.ms >= leaveAloneUntilMs, i.ms - max(shortSince ?? i.ms, askedMs) >= (critical ? brakeMs / 2 : brakeMs) else { break }
            if isMyTurn(i, tickets(), toStop: false, patienceMs: brakeMs) { return pause(i) }
            askedMs = i.ms  // another one gives way first; look again if that was not enough
        case .short:
            // Paused for minutes it would keep others out over there. So it goes on, until everybody else has given way and that was not enough: a machine
            // has gone down with this much free, too.
            guard big, i.ms >= leaveAloneUntilMs, i.ms - (shortSince ?? i.ms) >= brakeMs + graceMs,
                  isMyTurn(i, tickets(), toStop: true, patienceMs: graceMs) else { break }
            return .stop(.machineLow(freePct: i.machine.freePct))
        }
        if i.ms - stir.ms > stuckMinutes * 60_000 {
            stir = (i.ms, i.cpuS)
            if soft {
                settle(i.usedGb)
                return .idle
            }
            // Waiting for a build elsewhere takes no CPU either, and a small one keeps nobody out.
            if big || alone { return .stop(.stuck(minutes: stuckMinutes)) }
        }
        return .none
    }

    private mutating func pause(_ i: Input) -> Action {
        (pausedMs, pausedForAMoment, looksWhilePaused, roomSince) = (i.ms, i.worksOutside, 0, nil)
        return .pause
    }

    // MARK: paused

    private mutating func whilePaused(_ i: Input, for held: Double, _ need: Need, _ tickets: () -> [Ticket]) -> Action {
        looksWhilePaused += 1
        if held > Self.maxPauseMinutes * 60_000 { return .stop(.pausedTooLong(minutes: Self.maxPauseMinutes)) }
        if i.worksOutside {
            if need == .urgent || need == .falling {
                guard held >= momentMs.upperBound, looksWhilePaused >= 3 else { return .none }
                if need == .urgent, isMyTurn(i, tickets(), toStop: true, patienceMs: urgentGraceMs * 2) { return .stop(.machineLow(freePct: i.machine.freePct)) }
            } else if pausedForAMoment, held < momentMs.lowerBound {
                return .none
            }
            return resume(i)  // at once when it was paused like any other command and only then turned out to be working outside
        }
        if need != .none {
            roomSince = nil
            let grace = need == .urgent ? urgentGraceMs : graceMs
            return held >= grace && isMyTurn(i, tickets(), toStop: true, patienceMs: need == .urgent ? urgentGraceMs : brakeMs) ? .stop(.machineLow(freePct: i.machine.freePct)) : .none
        }
        let all = tickets()
        guard hasRoom(i, othersRun: Admission.running(all).contains { $0.id != me && !$0.isFrozen }) else { roomSince = nil; return .none }
        let from = roomSince ?? i.ms
        roomSince = from
        let first = Admission.running(all).filter(\.isFrozen).min { ($0.rank, $0.since ?? 0, Double($0.id)) < ($1.rank, $1.since ?? 0, Double($1.id)) }
        return i.ms - from >= brakeMs && (first == nil || first?.id == me) ? resume(i) : .none
    }

    /// Enough for it to go on: a margin above the brake (alone a small one, nobody else is going to give memory back), or memory that lies there unused for at
    /// least half of what it has to bring back.
    private func hasRoom(_ i: Input, othersRun: Bool) -> Bool {
        guard let free = i.machine.freePct else { return false }
        if i.switchedOff { return free >= i.limits.floorPct + 3 }
        return free >= i.limits.brakePct + (othersRun ? 6 : 2) || (i.machine.unusedGb ?? 0) >= max(1, i.usedGb / 2)
    }

    private mutating func resume(_ i: Input) -> Action {
        (pausedMs, roomSince, askedMs, stir) = (nil, nil, i.ms, (i.ms, i.cpuS))
        return .resume
    }

    // MARK: whose turn

    /// Is it this command's turn to give way: to be paused, or to be stopped? Each one gets `patienceMs` to do it; after that the next one acts as well: a
    /// watcher that hangs must not keep the others from saving the machine.
    ///
    /// To be stopped, paused commands stand in line. A command that works outside comes after all others, paused or not. One at a time: while another
    /// one is on its way out nobody else goes.
    private mutating func isMyTurn(_ i: Input, _ tickets: [Ticket], toStop: Bool, patienceMs: Double) -> Bool {
        // What it knows of itself is newer than what its ticket says.
        var mine = tickets.first { $0.id == me } ?? Ticket(id: me, state: .running, at: startedMs, ram: askedGb, name: "", since: startedMs)
        (mine.used, mine.firm, mine.frozen) = (i.usedGb, i.worksOutside ? true : nil, isPaused ? true : nil)
        let others = tickets.filter { $0.id != me }
        if toStop, others.contains(where: { $0.isLeaving(now: i.ms) }) { return false }
        let line = Admission.givingWay(others + [mine], worthGb: worthGb).filter { toStop ? i.worksOutside || $0.isFrozen && $0.firm != true : !$0.isFrozen }
        guard let first = line.first else { return false }
        if turns[toStop]?.id != first.id { turns[toStop] = (first.id, i.ms) }
        let missed = (i.ms - (turns[toStop]?.ms ?? i.ms)) / max(patienceMs, 1)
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

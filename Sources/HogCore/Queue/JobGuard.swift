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

    /// How badly the machine needs memory back.
    struct Need {
        /// Below the brake, or macOS says critical.
        var short = false
        /// Below the floor: it is about to go down.
        var urgent = false
        /// At this speed it is at the floor within a second, but it is not there yet. Commands are only paused for that, never stopped.
        var falling = false
    }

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
    /// Below this a command is left alone, whatever it does and however fast it grows: pausing or stopping it would give the machine nothing. So a program hog does
    /// not know, in the middle of something on a server, is hardly ever interrupted.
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
    /// Long enough for a number that only flickered to be right again, and for what the last command gave back to be seen in it.
    var blinkMs: Double { brakeMs / 3 }
    /// A command that works outside keeps others out over there while it is paused, so that is for a moment: at least so long, at most so long.
    var momentMs: ClosedRange<Double> { graceMs * 0.1...graceMs * 0.3 }

    private var peakGb = 0.0
    private var startedMs: Double
    private var trend = FreeTrend()
    /// The free level of the last `brakeMs`.
    private var recent: [(ms: Double, free: Double)] = []
    private(set) var growthPerSecond = 0.0
    private var last: (ms: Double, gb: Double)?
    /// The last look came after a long time without any.
    private var wasAway = false
    /// Since when the machine has been short, below the floor, and there or on its way there: each without a break.
    private var shortSince: Double?, urgentSince: Double?, rushSince: Double?
    private var roomSince: Double?
    private var stir: (ms: Double, cpuS: Double)
    private(set) var pausedMs: Double?
    /// It was working outside when it was paused, and hog knew.
    private var pausedForAMoment = false
    private var looksWhilePaused = 0
    private var leaveAloneUntilMs = 0.0
    private var near = true
    /// The other big commands at the last look, and which of them were paused.
    private var others: [Int32: Bool] = [:]
    /// When one of them was last seen to be gone, on its way out, and newly paused.
    private var goneMs = -Double.infinity, leavingMs = -Double.infinity, pausedOtherMs = -Double.infinity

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
            (shortSince, urgentSince, rushSince, stir) = (nil, nil, nil, (i.ms, i.cpuS))
            if isPaused {
                leaveAloneUntilMs = i.ms + Self.leaveAloneMs
                return resume(i)
            }
        }
        let share = i.switchedOff ? nil : follow(i), need = need(i)
        shortSince = need.short ? shortSince ?? i.ms : nil
        urgentSince = need.urgent ? urgentSince ?? i.ms : nil
        rushSince = need.urgent || need.falling ? rushSince ?? i.ms : nil
        // Waiting for a server uses no CPU.
        if i.worksOutside || i.switchedOff || abs(i.cpuS - stir.cpuS) >= 1 { stir = (i.ms, i.cpuS) }
        // Passing its share is no reason to cut something off half-way on the other side.
        if !i.worksOutside, !i.switchedOff, i.usedGb > askedGb * 1.1 { return .stop(.overAsked(used: i.usedGb, asked: askedGb, biggest: i.biggest, biggestGb: i.biggestGb)) }
        let action = if let since = pausedMs { whilePaused(i, since: since, need, tickets) } else { whileRunning(i, need, tickets) }
        return action == .none ? share.map(Action.share) ?? .none : action
    }

    private mutating func measure(_ i: Input) {
        if let l = last {
            if i.ms > l.ms { growthPerSecond = max(0, (i.usedGb - l.gb) / (i.ms - l.ms) * 1000) }
            // The machine slept, hog itself was stopped, or the clock was set: nobody looked, so none of that time counts against the
            // command. A few seconds always do — on a choked machine that is how far apart two looks can be.
            let gap = i.ms - l.ms
            if gap < 0 || gap > Self.gapMs { shift(gap < 0 ? gap : gap - Self.gapMs) }
            // Everybody was away for as long, and every other ticket looks abandoned: they are given a moment to say that they are back. Once: on a machine so choked
            // that every look comes that late nobody would ever be stopped.
            let away = abs(gap) > Ticket.asleepMs - Self.gapMs
            if away, !wasAway { goneMs = i.ms }
            wasAway = away
        }
        last = (i.ms, i.usedGb)
        guard let free = i.machine.freePct else { return }
        trend.add(ms: i.ms, freePct: free)
        recent.append((i.ms, free))
        recent.removeAll { i.ms - $0.ms > brakeMs || $0.ms > i.ms }
    }

    /// The level a paused command goes by. A command is paused when the level passes the brake, so that is just where it stays then, and it is a whole number that
    /// flickers: look by look there would never be too little for long enough, nor enough.
    private var steadyPct: Double { recent.reduce(0) { $0 + $1.free } / Double(max(recent.count, 1)) }

    /// Moves every "since" along with time nobody was looking.
    private mutating func shift(_ ms: Double) {
        startedMs += ms
        stir.ms += ms
        leaveAloneUntilMs += ms
        (goneMs, leavingMs, pausedOtherMs) = (goneMs + ms, leavingMs + ms, pausedOtherMs + ms)
        func moved(_ since: Double?) -> Double? { since.map { $0 + ms } }
        (pausedMs, roomSince, shortSince, urgentSince, rushSince) = (moved(pausedMs), moved(roomSince), moved(shortSince), moved(urgentSince), moved(rushSince))
    }

    private mutating func need(_ i: Input) -> Need {
        let free = i.machine.freePct, roomy = (i.machine.unusedGb ?? 0) >= Self.roomyGb, floor = i.limits.floorPct, brake = i.limits.brakePct
        let critical = (i.machine.pressure ?? 1) >= 4, low = critical || !roomy && free.map { (isPaused ? steadyPct : $0) < brake } ?? false
        let falling = trend.seconds(until: floor).map { $0 < 1 } ?? false
        near = low || falling || free.map { $0 < brake + 10 } ?? true || trend.seconds(until: brake).map { $0 < 4 } ?? false
        let urgent = !roomy && free.map { $0 < floor } ?? false
        return Need(short: urgent || low && !i.switchedOff, urgent: urgent, falling: falling)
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
        let big = i.usedGb >= worthGb
        if big, rushSince != nil || need.short, let action = giveWay(i, tickets()) { return action }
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

    private mutating func giveWay(_ i: Input, _ all: [Ticket]) -> Action? {
        if let rushSince {
            // No time to agree on one: whoever is growing stops growing, and so does the one whose turn it is. One that works outside comes after all others, paused
            // or not, and not for a number that only flickered: while it stands still it keeps others out over there.
            let mine = i.worksOutside ? isMyTurn(i, all, toStop: true, from: rushSince + blinkMs, afterMs: blinkMs, patienceMs: urgentGraceMs * 2)
                : isMyTurn(i, all, toStop: false, from: rushSince, afterMs: 0, patienceMs: blinkMs)
            return mine || growthPerSecond > 0.3 ? pause(i) : nil
        }
        guard let shortSince else { return nil }
        if i.worksOutside {
            // Paused for minutes it would keep others out. So it goes on, until everybody else has given way and that was not enough: a machine has gone down
            // with this much free, too.
            let mine = isMyTurn(i, all, toStop: true, from: shortSince + brakeMs + graceMs, afterMs: brakeMs, patienceMs: graceMs)
            return mine && i.ms >= leaveAloneUntilMs ? .stop(.machineLow(freePct: i.machine.freePct)) : nil
        }
        let wait = (i.machine.pressure ?? 1) >= 4 ? brakeMs / 2 : brakeMs
        let mine = isMyTurn(i, all, toStop: false, from: shortSince + wait, afterMs: wait, patienceMs: brakeMs)
        return mine && i.ms >= leaveAloneUntilMs ? pause(i) : nil
    }

    private mutating func pause(_ i: Input) -> Action {
        (pausedMs, pausedForAMoment, looksWhilePaused, roomSince) = (i.ms, i.worksOutside, 0, nil)
        return .pause
    }

    // MARK: paused

    private mutating func whilePaused(_ i: Input, since pausedAt: Double, _ need: Need, _ tickets: () -> [Ticket]) -> Action {
        let held = i.ms - pausedAt
        looksWhilePaused += 1
        // What was big in it is gone: standing still gives nobody anything now, it only keeps new ones out.
        if i.usedGb < worthGb / 2 { return resume(i) }
        if i.worksOutside {
            if rushSince != nil {
                // Not counted from when it was paused: while others hang it may be paused, and go on, again and again.
                let mine = isMyTurn(i, tickets(), toStop: true, from: (urgentSince ?? i.ms) + blinkMs, afterMs: blinkMs, patienceMs: urgentGraceMs * 2)
                guard held >= momentMs.upperBound, looksWhilePaused >= 3 else { return .none }
                if need.urgent, mine { return .stop(.machineLow(freePct: i.machine.freePct)) }
            } else if pausedForAMoment, held < momentMs.lowerBound {
                return .none
            }
            return resume(i)  // at once when it was paused like any other command and only then turned out to be working outside
        }
        if let shortSince {
            roomSince = nil
            // Being stopped is for good. So the machine has to have been short for as long as a pause gets to help, however long this one has been paused already, and
            // what the one before gave back has to be seen first.
            let mine = if let urgentSince {
                isMyTurn(i, tickets(), toStop: true, from: max(urgentSince + blinkMs, pausedAt + urgentGraceMs), afterMs: blinkMs, patienceMs: urgentGraceMs)
            } else {
                isMyTurn(i, tickets(), toStop: true, from: max(shortSince, pausedAt) + graceMs, afterMs: brakeMs, patienceMs: brakeMs)
            }
            return mine ? .stop(.machineLow(freePct: i.machine.freePct)) : .none
        }
        let all = tickets()
        // One at a time here too: with what the first one gives back the others can go on.
        let longest = Self.maxPauseMinutes * 60_000
        if held > longest, !i.switchedOff, isMyTurn(i, all, toStop: true, from: pausedAt + longest, afterMs: graceMs, patienceMs: graceMs) {
            return .stop(.pausedTooLong(minutes: Self.maxPauseMinutes))
        }
        // Whose watcher does not look any more cannot go on, and must not keep the others from it.
        let first = Admission.running(all).filter { $0.isFrozen && !$0.isAsleep(now: i.ms) }.min { ($0.rank, $0.since ?? 0, Double($0.id)) < ($1.rank, $1.since ?? 0, Double($1.id)) }
        guard !need.falling, first == nil || first?.id == me, hasRoom(i, among: all, held: held) else { roomSince = nil; return .none }
        let from = roomSince ?? i.ms
        roomSince = from
        return i.ms - from >= brakeMs ? resume(i) : .none
    }

    /// Enough for it to go on: a margin above the brake (a small one when nobody else is going to give memory back), or memory that lies there unused for at
    /// least half of what it has to bring back. The longer it stands still the smaller the margin: with everybody paused at 16 % nothing would change any more, until
    /// all of them are stopped for it. Going on it either gets done, or makes the machine short again, and then one of them gives way for good.
    private func hasRoom(_ i: Input, among all: [Ticket], held: Double) -> Bool {
        guard i.machine.freePct != nil else { return false }
        let free = steadyPct, soon = held < graceMs * 3
        if i.switchedOff { return free >= i.limits.floorPct + (soon ? 3 : 0) }
        let othersRun = Admission.running(all).contains { $0.id != me && !$0.isFrozen && !$0.isResident(now: i.ms) && ($0.used ?? $0.ram) >= worthGb }
        let margin: Double = soon ? othersRun ? 6 : 2 : othersRun ? 2 : 0
        return free >= i.limits.brakePct + margin || (i.machine.unusedGb ?? 0) >= max(1, i.usedGb / 2)
    }

    private mutating func resume(_ i: Input) -> Action {
        (pausedMs, roomSince, stir) = (nil, nil, (i.ms, i.cpuS))
        return .resume
    }

    // MARK: whose turn

    /// Is it this command's turn to give way: to be paused, or to be stopped? The first in line goes, not before `from`, and not before the one that went last has had
    /// `afterMs` to show what that was worth: macOS is slow to say so. Each one behind the first goes `patienceMs` later, a watcher that hangs must not keep the others
    /// from saving the machine; one that has been silent for long stands in no line.
    ///
    /// To be stopped, paused commands stand in line. A command that works outside comes after all others, paused or not. While another one is on its way out
    /// nobody else goes. Only an end puts off the next stop: a command that is paused gives nothing back, and could be paused again and again.
    private mutating func isMyTurn(_ i: Input, _ tickets: [Ticket], toStop: Bool, from: Double, afterMs: Double, patienceMs: Double) -> Bool {
        let rest = Admission.running(tickets).filter { $0.id != me }, isPaused = Dictionary(rest.map { ($0.id, $0.isFrozen) }) { a, _ in a }
        // What is big in it was killed at once if memory was running out; only its cleaning up takes long.
        let isLeaving = rest.contains { $0.isLeaving(now: i.ms, withinMs: urgentSince == nil ? Ticket.leavingMs : urgentGraceMs) }
        if isLeaving { leavingMs = i.ms }
        if others.contains(where: { isPaused[$0.key] == nil }) { goneMs = i.ms }
        if others.contains(where: { !$0.value && isPaused[$0.key] == true }) { pausedOtherMs = i.ms }
        others = Dictionary(rest.filter { ($0.used ?? $0.ram) >= worthGb }.map { ($0.id, $0.isFrozen) }) { a, _ in a }
        if toStop, isLeaving { return false }
        // What it knows of itself is newer than what its ticket says.
        var mine = tickets.first { $0.id == me } ?? Ticket(id: me, state: .running, at: startedMs, ram: askedGb, name: "", since: startedMs)
        (mine.state, mine.used, mine.firm, mine.frozen) = (.running, i.usedGb, i.worksOutside ? true : nil, self.isPaused ? true : nil)
        let line = Admission.givingWay(rest.filter { !$0.isAsleep(now: i.ms) } + [mine], worthGb: worthGb).filter { toStop ? i.worksOutside || $0.isFrozen && $0.firm != true : !$0.isFrozen }
        guard let place = line.firstIndex(where: { $0.id == me }) else { return false }
        return i.ms >= max(from, max(goneMs, toStop ? leavingMs : pausedOtherMs) + afterMs) + Double(place) * patienceMs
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

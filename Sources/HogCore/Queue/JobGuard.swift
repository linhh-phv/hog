import Foundation

/// Why a running command was stopped.
public enum StopReason: Sendable, Equatable {
    case cancelled
    /// Only where the free level cannot be measured: there the caller's word is all there is to go by.
    case overAsked(used: Double, asked: Double, biggest: String, biggestGb: Double)
    case machineLow(freePct: Double?)
    /// It ran away with the memory before (`JobGuard.runsAway`), and there is not enough left to let it go on.
    case ranAway(used: Double, perSecond: Double, freePct: Double?)
    /// One of its processes holds more than the machine has (`JobGuard.hugeSince`).
    case tooBig(name: String, gb: Double, total: Double)
    case pausedTooLong(minutes: Double)

    /// Memory is about to run out: the biggest process is killed at once instead of being asked.
    public var urgent: Bool {
        switch self {
        case .overAsked, .machineLow, .ranAway, .tooBig: true
        case .cancelled, .pausedTooLong: false
        }
    }

    public var code: Int32 { self == .cancelled ? QueueCode.cancelled : QueueCode.stopped }

    /// For the log: whoever shows it to a person finds their own words.
    public var key: String {
        switch self {
        case .cancelled: "cancelled"
        case .overAsked: "share"
        case .machineLow: "memory"
        case .ranAway: "burst"
        case .tooBig: "size"
        case .pausedTooLong: "paused"
        }
    }

    public func text(_ lang: Lang) -> String {
        let vi = lang == .vi
        func gb(_ v: Double) -> String { QueueText.gb(v, lang) }
        switch self {
        case .cancelled: return vi ? "có người xin dừng (hog queue cancel)" : "someone asked it to stop (hog queue cancel)"
        case .overAsked(let used, let asked, let name, let big):
            return vi ? "cả cây dùng \(gb(used)), quá \(gb(asked)) đã xin, mà máy này không đo được RAM còn trống (lớn nhất: \(name) \(gb(big))). Bớt luồng / chia nhỏ dữ liệu; thật sự cần hơn thì xin `--ram` cao hơn."
                : "it used \(gb(used)), more than the \(gb(asked)) it asked for, and how much memory is free cannot be measured here (biggest: \(name) \(gb(big))). Use fewer workers or smaller batches, or ask for more with `--ram`."
        case .machineLow(let free):
            let left = free.map { "\(QueueText.whole($0)) %" } ?? "?"
            return vi ? "máy chỉ còn trống \(left) RAM, tạm dừng rồi vẫn chưa đủ. Không phải lỗi của lệnh: gọi lại, sẽ chạy khi máy đủ chỗ."
                : "only \(left) of the memory is free, and pausing it was not enough. Nothing is wrong with the command: run it again and it starts when there is room."
        case .ranAway(let used, let perSecond, let free):
            let left = free.map { "\(QueueText.whole($0)) %" } ?? "?"
            return vi ? "phình tới \(gb(perSecond)) mỗi giây, đang dùng \(gb(used)), mà máy chỉ còn trống \(left) RAM nên không cho chạy tiếp được. Bớt luồng / chia nhỏ dữ liệu; thật sự cần thì gọi lại với `--ram` đúng đỉnh, lúc máy trống hơn."
                : "it grew by \(gb(perSecond)) a second and uses \(gb(used)); with \(left) of the memory free it could not be let go on. Use fewer workers or smaller batches, or run it again with the `--ram` it really needs, when more is free."
        case .tooBig(let name, let big, let total):
            return vi ? "\(name) giữ \(gb(big)), nhiều hơn toàn bộ RAM của máy (\(gb(total))): phần thừa phải nén lại hoặc nằm trên ổ, hầu như không chạy xong được mà cả máy ì theo. Thường là nạp nhầm cả thư mục hay lặp không dừng: tìm chỗ nạp nhiều mà sửa, gọi lại y như cũ thì lại bị dừng."
                : "\(name) holds \(gb(big)), more than all the memory of this machine (\(gb(total))): what is too much is squeezed or on the disk, that hardly ever gets done, and the whole machine crawls. Mostly something loads a whole folder by mistake, or never ends: find what takes so much and fix that. Called again as it is, it is stopped again."
        case .pausedTooLong(let m):
            return vi ? "tạm dừng đã \(QueueText.whole(m)) phút mà máy chưa đủ RAM để chạy tiếp. Không phải lỗi của lệnh: gọi lại sau." : "paused for \(QueueText.whole(m)) minutes without enough memory to go on. Nothing is wrong with the command: run it again later."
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
        /// What is set aside for it no longer fits: from now on it is this much.
        case share(Double)
        /// No CPU for a long time: it goes on, but nothing more is set aside for it than what it holds.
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
        /// It holds something open outside this machine: a transaction, a lock, a change that is half made (see `KnownPrograms.outside`).
        public var worksOutside = false
        /// `usedGb` was measured just now. When macOS does not answer in time it is what was known before.
        public var isFresh = true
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
    /// What is set aside for it: what the caller said, or hog guessed, and more once it uses more.
    public private(set) var askedGb: Double
    /// What the caller said it needs at most; `nil` when that was hog's guess. Nobody is stopped for using more, but among those of its rank it gives way first then.
    let promisedGb: Double?
    /// It uses more than was set aside for it: more than the caller said, or more than hog guessed and got there by running away (`runsAway`), or twice as much as hog
    /// guessed. Then it is what the memory is short for, and gives way before others that only came later.
    public private(set) var isOver = false
    /// What it may take at once when it runs away again: all it took in one go when it did so before, but no more than its speed allows (`leapS`). One big block that a program
    /// loads is no more than that block; something that takes everything there is needs more room each time. 0 = it never has, or it has run for a minute since.
    private var leapGb = 0.0
    /// How fast it was then, at most.
    private var leapPerSecond = 0.0
    /// The go it is at, or was at last: what it has taken in it, held half-way or not, and how fast.
    private var burst = (gb: 0.0, perSecond: 0.0)
    /// How fast it is, when two looks in a row have seen it grow like that. What only one has seen may have begun just before that look, and be a good deal faster: then nobody knows.
    private var knownPerSecond: Double?
    /// It is paused because it ran away, not because the machine is short.
    public private(set) var isHeldForSpeed = false
    /// For the log, like `StopReason.key`.
    public var pauseKey: String { isHeldForSpeed ? "burst" : "memory" }
    /// It has used no CPU for a long time (`Action.idle`), and none since.
    public private(set) var isQuiet = false
    let stuckMinutes: Double
    /// Short this long before acting; half of it when macOS says critical.
    let brakeMs: Double
    /// How long a pause gets to help before the command is stopped.
    let graceMs: Double
    let tickMs: Double
    /// Whoever watches with it does not look more often than this.
    let leastMs: Double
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
    /// No machine is so choked that nobody looks for this long.
    static let sleptMs = 120_000.0
    /// Growing by this much in a second is fast.
    static let fastGb = 0.3
    /// Less than this at once is what every program does now and then.
    static let burstGb = 0.5
    /// Faster than programs get at their ordinary work, in a second.
    static let explosiveGb = 5.0
    /// The most a process has been seen to take in a second.
    static let fastestGb = 13.0
    /// So long something that runs away does so before it stands still: two looks, one of them late, and the signal.
    static let leapS = 0.3
    /// The same when the look comes in time.
    static let onTimeS = 0.12
    /// Nobody looks more often than this.
    public static let soonestMs = 50.0
    /// Later than this a look says no more about the next one: nobody was looking at all.
    static let latestS = 0.5
    /// When every look comes so late the machine is choked.
    static let chokedS = 0.1
    /// What ran away and has more than was set aside for it goes on only with this much above the floor, however slow it was before: that is how much the fastest takes
    /// until a look that comes in time.
    static let leastLeapGb = 1.5
    /// At it again so soon after it was let go on, it is still the same go: it was held half-way.
    static let sameGoMs = 2000.0
    /// It has run for so long: what it did before says nothing any more.
    static let calmMs = 60_000.0
    /// How far back `lately` goes.
    static let latelyMs = 1000.0

    /// With the machine about to go down a pause has no time to help: what is paused keeps its memory.
    var urgentGraceMs: Double { graceMs / 5 }
    /// Long enough for a number that only flickered to be right again, and for what the last command gave back to be seen in it.
    var blinkMs: Double { brakeMs / 3 }
    /// A command that works outside keeps others out over there while it is paused, so that is for a moment: at least so long, at most so long.
    var momentMs: ClosedRange<Double> { graceMs * 0.1...graceMs * 0.3 }
    /// Paused without room for what it may take at once, it keeps everybody else out. So long the others get to end and make that room: three minutes.
    var makeRoomMs: Double { graceMs * 18 }
    /// Up to here it only takes what it was said to need, or guessed to.
    private var ownGb: Double { neededGb * 1.1 }

    private var peakGb = 0.0
    /// What was set aside for it when it was let in, or when it gave its place back.
    private var plannedGb: Double
    /// What hog guessed that it needs, when nobody said anything. It may have been let in with less, because there was no more.
    private let guessedGb: Double
    /// What it needs at most, as far as anybody knows: the caller's word, hog's guess, or, once it has given its place back, what it held then.
    private var neededGb: Double
    /// When it last used more than the caller said.
    private var aboveMs = -Double.infinity
    private var startedMs: Double
    private var trend = FreeTrend()
    /// The free level of the last `brakeMs`.
    private var recent: [(ms: Double, free: Double)] = []
    private(set) var growthPerSecond = 0.0
    /// The same at the look before.
    private var grewPerSecond = 0.0
    private var lookedMs: Double?
    /// When this look was due.
    private var dueMs = Double.infinity
    /// How much later than planned looks of the last minute came, in seconds: the worst, then the worst since, and so on. One that was late says that the next one may be, too, and
    /// whatever runs away has that much longer then. That is a reason to let it go on a little later, never one to stop it.
    private var lates: [(ms: Double, s: Double)] = []
    /// The same of the last three looks, whatever they were.
    private var delays: [Double] = []
    /// What it used in the last second, and one look from before that.
    private var lately: [(ms: Double, gb: Double)] = []
    /// The most it had used before that.
    private var reachedGb = 0.0
    /// What the machine still has above the floor.
    private var leftGb: Double?
    /// For how long looks have come in time since the others were last given a moment to say that they are back (see `measure`).
    private var inTimeMs = Double.infinity
    /// Since when the free level cannot be measured.
    private var blindSince: Double?
    /// Since when one of its processes has held more than the machine has. macOS squeezes what nobody looks at and writes it away, so the level still tells of plenty: 42 GB on a machine of 16, with more
    /// than a quarter of it free all the time. That hardly ever gets done, everything else crawls, and the disk fills up. Not all of them together: what several read together counts for each
    /// of them (children of one that holds 120 MB count 122 each once they have looked at it), so eight workers on one set of data seem to hold eight of it.
    private var hugeSince: Double?
    /// Since when the machine has been short, below the floor, and there or on its way there: each without a break.
    private var shortSince: Double?, urgentSince: Double?, rushSince: Double?
    private var roomSince: Double?
    /// Since when there would not be enough for what it may take at once, not even with all that the others hold.
    private var hopelessSince: Double?
    private var stir: (ms: Double, cpuS: Double)
    private(set) var pausedMs: Double?
    private var resumedMs = -Double.infinity
    /// How long it has stood still before this pause, since it last ran for a minute.
    private var heldMs = 0.0
    /// It was working outside when it was paused, and hog knew.
    private var pausedForAMoment = false
    private var looksWhilePaused = 0
    private var leaveAloneUntilMs = 0.0
    private var near = true
    /// The other big commands at the last look, and which of them were paused.
    private var others: [Int32: Bool] = [:]
    /// When one of them was last seen to be gone, on its way out, and newly paused.
    private var goneMs = -Double.infinity, leavingMs = -Double.infinity, pausedOtherMs = -Double.infinity

    /// `soft`: `askedGb` is hog's own guess, not the caller's word; `guessedGb`: what it was at first, when it had to be let in with less. `fromNothing`: it is watched from its first moment on, so what it uses at the first look it has taken since.
    public init(me: Int32, askedGb: Double, soft: Bool = false, guessedGb: Double? = nil, fromNothing: Bool = false, startedMs: Double, stuckMinutes: Double = 10, brakeMs: Double = 3000, graceMs: Double = 10_000,
                tickMs: Double = 250, leastMs: Double = soonestMs, worthGb: Double = worthStoppingGb) {
        self.me = me; self.askedGb = askedGb; plannedGb = askedGb; promisedGb = soft ? nil : askedGb; self.startedMs = startedMs; self.stuckMinutes = stuckMinutes
        self.brakeMs = brakeMs; self.graceMs = graceMs; self.tickMs = tickMs; self.leastMs = leastMs; self.worthGb = worthGb
        self.guessedGb = max(askedGb, soft ? guessedGb ?? 0 : 0)
        neededGb = self.guessedGb
        stir = (startedMs, 0)
        if fromNothing { lately = [(startedMs, 0)] }
    }

    public var isPaused: Bool { pausedMs != nil }

    /// `tickets` is read only when somebody has to give way.
    public mutating func step(_ i: Input, tickets: () -> [Ticket]) -> Action {
        measure(i)
        defer { dueMs = i.ms + nextDelayMs(at: i.ms) }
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
        if i.worksOutside || i.switchedOff || abs(i.cpuS - stir.cpuS) >= 1 { (stir, isQuiet) = ((i.ms, i.cpuS), false) }
        if !isPaused, i.ms - resumedMs > Self.calmMs { (leapGb, leapPerSecond) = (0, 0) }
        let isAbove = i.usedGb > ownGb
        isOver = isAbove && (promisedGb != nil || leapGb > 0 || i.usedGb > guessedGb * 2)
        blindSince = i.machine.freePct == nil ? blindSince ?? i.ms : nil
        // Not one that works outside: cut off half-way it leaves something half done over there, so that goes by what the machine has left, as ever.
        if i.isFresh {
            hugeSince = i.machine.totalGb > 0 && i.biggestGb > i.machine.totalGb ? hugeSince ?? i.ms : nil
            if let hugeSince, i.ms - hugeSince >= blinkMs, !i.worksOutside, !i.switchedOff {
                return .stop(.tooBig(name: i.biggest, gb: i.biggestGb, total: i.machine.totalGb))
            }
        }
        // Without a level to go by nothing else would hold it. Not when it would be cut off half-way on the other side.
        if let promisedGb, isAbove, let blindSince, i.ms - blindSince >= brakeMs, !i.worksOutside, !i.switchedOff {
            return .stop(.overAsked(used: i.usedGb, asked: promisedGb, biggest: i.biggest, biggestGb: i.biggestGb))
        }
        let action = if let since = pausedMs { whilePaused(i, since: since, need, tickets) } else { whileRunning(i, need, tickets) }
        return action == .none ? share.map(Action.share) ?? .none : action
    }

    private mutating func measure(_ i: Input) {
        if let before = lookedMs {
            // The machine slept, hog itself was stopped, or the clock was set: nobody looked, so none of that time counts against the
            // command. A few seconds always do — on a choked machine that is how far apart two looks can be.
            let gap = i.ms - before
            if gap < 0 || gap > Self.gapMs { shift(gap < 0 ? gap : gap - Self.gapMs) }
            // Everybody was away for as long, and every other ticket looks abandoned: they are given a moment to say that they are back. Not again before somebody has been
            // looking for a while: on a machine so choked that hardly any look comes in time nobody would ever be stopped. Minutes, though, are a machine that slept.
            if abs(gap) <= Ticket.asleepMs - Self.gapMs { inTimeMs += max(gap, 0) } else if inTimeMs >= brakeMs || abs(gap) > Self.sleptMs { (goneMs, inTimeMs) = (i.ms, 0) }
        }
        lookedMs = i.ms
        let delay = i.ms - dueMs
        lates.removeAll { i.ms - $0.ms > Self.calmMs || $0.ms > i.ms }
        // Not the look after a pause: pausing itself takes a moment on a busy machine, and what is being paused takes nothing in it.
        if delay.isFinite, delay < Self.sleptMs, !(isPaused && looksWhilePaused == 0) {
            let s = min(max(delay, 0) / 1000, Self.latestS)
            delays = delays.suffix(2) + [s]
            if s > 0.02 {
                while let last = lates.last, last.s <= s { lates.removeLast() }
                lates.append((i.ms, s))
            }
        }
        // What was known before says nothing about how fast it grows.
        lately.removeAll { $0.ms > i.ms }
        if i.isFresh {
            if let l = lately.last, i.ms > l.ms { (grewPerSecond, growthPerSecond) = (growthPerSecond, max(0, (i.usedGb - l.gb) / (i.ms - l.ms) * 1000)) }
            lately.append((i.ms, i.usedGb))
            while lately.count > 2, i.ms - lately[1].ms >= Self.latelyMs { reachedGb = max(reachedGb, lately.removeFirst().gb) }
        }
        leftGb = i.machine.freePct.map { max(0, $0 - i.limits.floorPct) / 100 * i.machine.totalGb }
        guard let free = i.machine.freePct else { return }
        trend.add(ms: i.ms, freePct: free)
        recent.append((i.ms, free))
        recent.removeAll { i.ms - $0.ms > brakeMs || $0.ms > i.ms }
    }

    /// The level a paused command goes by. A command is paused when the level passes the brake, so that is just where it stays then, and it is a whole number that
    /// flickers: look by look there would never be too little for long enough, nor enough.
    private var steadyPct: Double { recent.reduce(0) { $0 + $1.free } / Double(max(recent.count, 1)) }
    /// The same of one third of that time, the last one first: while memory comes back that one is ahead, and one odd number does not decide.
    private func averagePct(_ i: Input, third: Double) -> Double {
        let part = recent.filter { i.ms - $0.ms <= brakeMs / 3 * (third + 1) && (third == 0 || i.ms - $0.ms > brakeMs / 3 * third) }
        return part.isEmpty ? steadyPct : part.reduce(0) { $0 + $1.free } / Double(part.count)
    }

    /// Moves every "since" along with time nobody was looking.
    private mutating func shift(_ ms: Double) {
        startedMs += ms
        stir.ms += ms
        leaveAloneUntilMs += ms
        (goneMs, leavingMs, pausedOtherMs, resumedMs, aboveMs) = (goneMs + ms, leavingMs + ms, pausedOtherMs + ms, resumedMs + ms, aboveMs + ms)
        func moved(_ since: Double?) -> Double? { since.map { $0 + ms } }
        (pausedMs, roomSince, shortSince, urgentSince, rushSince, blindSince) = (moved(pausedMs), moved(roomSince), moved(shortSince), moved(urgentSince), moved(rushSince), moved(blindSince))
        (hopelessSince, hugeSince) = (moved(hopelessSince), moved(hugeSince))
    }

    private mutating func need(_ i: Input) -> Need {
        let free = i.machine.freePct, roomy = (i.machine.unusedGb ?? 0) >= Self.roomyGb, floor = i.limits.floorPct, brake = i.limits.brakePct
        let critical = (i.machine.pressure ?? 1) >= 4, low = critical || !roomy && free.map { (isPaused ? steadyPct : $0) < brake } ?? false
        let falling = trend.seconds(until: floor).map { $0 < 1 } ?? false
        near = low || falling || free.map { $0 < brake + 10 } ?? true || trend.seconds(until: brake).map { $0 < 4 } ?? false
        let urgent = !roomy && free.map { $0 < floor } ?? false
        return Need(short: urgent || low && !i.switchedOff, urgent: urgent, falling: falling)
    }

    /// What it needed before no longer matters: only what it holds now is set aside, and when it takes more than that again it is new.
    public mutating func settle(_ usedGb: Double) {
        (peakGb, reachedGb, askedGb) = (usedGb, usedGb, max(usedGb * 1.2, 0.1))
        plannedGb = askedGb
        if promisedGb == nil { neededGb = askedGb }
    }

    /// What is set aside no longer fits. It grows with the command, so that those who wait know. It shrinks when it was a guess; what the caller said stays, there may
    /// be something big still to come, but what it took beyond that is given back once it has not needed it for a while.
    private mutating func follow(_ i: Input) -> Double? {
        if let promisedGb {
            if i.usedGb > promisedGb { aboveMs = i.ms }
            if askedGb > promisedGb, !isPaused, i.ms - aboveMs >= Self.guessMs {
                (peakGb, reachedGb, askedGb) = (i.usedGb, i.usedGb, promisedGb)
                return askedGb
            }
        }
        peakGb = max(peakGb, i.usedGb)
        let fit = max(peakGb * 1.2, 0.1)
        guard i.usedGb > askedGb || (promisedGb == nil && !isPaused && i.ms - startedMs >= Self.guessMs && fit < askedGb * 0.9) else { return nil }
        askedGb = fit
        return fit
    }

    /// Another second like the last one and the machine is at the brake; or a second at the speed of this very look, and nothing is left at all. That one does not wait to be
    /// sure: the next look may come late. Told by what the command itself took: the level macOS gives follows that only once other programs' memory has been squeezed.
    /// Memory it has had before and given back does not count, until others have been let in on what it took beyond the caller's word. Returns how fast and how much, `nil`
    /// when it does not.
    private func runsAway(_ i: Input) -> (gb: Double, perSecond: Double)? {
        guard i.isFresh, let free = i.machine.freePct, let from = lately.first else { return nil }
        let before = max(from.gb, reachedGb), taken = i.usedGb - before, perSecond = taken / max(1, (i.ms - from.ms) / 1000)
        func room(above pct: Double) -> Double { max((free - pct) / 100 * i.machine.totalGb, i.machine.unusedGb ?? 0) }
        // Not what every program of its size does now and then, but half of what the machine has left is a lot for any.
        guard taken > max(Self.burstGb, min(before * 0.3, room(above: i.limits.floorPct) / 2)) else { return nil }
        // What was set aside for it is its own to take as fast as programs do, until others have been let in on it (`Ticket.reservedGb`).
        let isItsOwn = i.usedGb <= plannedGb && i.ms - startedMs <= Ticket.settleMs
        let isLeap = growthPerSecond > max(room(above: i.limits.floorPct), isItsOwn ? Self.explosiveGb : 0)
        guard isLeap || !isItsOwn && perSecond > max(Self.fastGb, room(above: i.limits.brakePct)) else { return nil }
        return (taken, min(max(growthPerSecond, perSecond), Self.fastestGb))
    }

    /// The worst look of the last `ms`, in seconds.
    func late(_ i: Input, withinMs ms: Double) -> Double { lates.first { i.ms - $0.ms <= ms }?.s ?? 0 }

    /// What it takes until the next look, at the speed it had when it last ran away: when that look comes in time, when it comes as late as the worst one of the last minute, and when
    /// it comes as late as looks do on a busy machine. For that last one it counts for faster than it was seen to be: it may have begun just before the look that saw it.
    private var takesInTimeGb: Double { burst.perSecond * Self.onTimeS }
    private func takesIfLateGb(_ i: Input) -> Double { max(burst.perSecond * (Self.onTimeS + late(i, withinMs: Self.calmMs)), takesIfChokedGb) }
    private func takesAtMostGb(at perSecond: Double) -> Double { min(perSecond * 1.5, Self.fastestGb) * Self.leapS }
    /// The last three looks were all late: the machine is choked, and the next one is going to be late, too. Then half a second may lie between two looks, and what only one of them has seen
    /// growing may be as fast as anything can be.
    private var takesIfChokedGb: Double {
        let least = delays.count == 3 ? delays.min() ?? 0 : 0
        let atMost = knownPerSecond.map { min(max($0, burst.perSecond) * 1.5, Self.fastestGb) } ?? Self.fastestGb
        return least >= Self.chokedS ? atMost * (Self.onTimeS + least) : 0
    }

    /// What it may take at once before anybody can do something about it; `unseenGb` until the next look. Within what it was said to need that is no more than the rest of it: it was let
    /// in because the machine has that much. But callers are wrong at times, and near the brake that must not be the end of the machine: never less than what it takes until a look in time.
    /// And what hog only guessed is nobody's word: where looks are late, that is what counts.
    private func nextLeapGb(_ i: Input, unseenGb: Double) -> Double {
        if leapGb == 0 { return 0 }
        if i.usedGb > ownGb { return max(leapGb, unseenGb, Self.leastLeapGb) }
        if i.usedGb > neededGb { return max(leapGb, unseenGb) }
        let rest = ownGb - i.usedGb
        return max(min(leapGb, rest), takesInTimeGb, promisedGb == nil && unseenGb > takesInTimeGb ? unseenGb : min(unseenGb, rest))
    }

    /// What there is for that. The level has just fallen, so not by what it was a second ago.
    private func leapRoomGb(_ i: Input) -> Double { roomGb(i, above: i.limits.floorPct, at: min(steadyPct, i.machine.freePct ?? 0)) }
    private func roomGb(_ i: Input, above pct: Double, at level: Double) -> Double { max((level - pct) / 100 * i.machine.totalGb, i.machine.unusedGb ?? 0) }

    /// Would the machine stand it if it did that again? For one that has not run away it always would. After half a minute of standing still a look that was late once no longer counts, only
    /// that all of them are.
    private func canLeap(_ i: Input, held: Double) -> Bool {
        let next = nextLeapGb(i, unseenGb: heldMs + held < graceMs * 3 ? takesIfLateGb(i) : max(takesInTimeGb, takesIfChokedGb))
        return i.switchedOff || next == 0 || leapRoomGb(i) >= next
    }

    /// The same for one that works outside and cannot stand there any longer. Stopped, it may leave something half done over there, so it goes on when there is room for what it does
    /// before a look in time, and when the machine is still alive, with half of the last resort left, should that look come late: whoever has not taken all yet that it was said to need is
    /// going to.
    private func canLeapAtLast(_ i: Input, at level: Double) -> Bool {
        let isWithin = i.usedGb <= neededGb, rest = isWithin && promisedGb != nil ? ownGb - i.usedGb : .infinity
        let room = roomGb(i, above: i.limits.floorPct, at: level), last = roomGb(i, above: i.limits.floorPct / 2, at: level)
        let still = isWithin ? ownGb - i.usedGb : .infinity
        guard room >= max(takesInTimeGb, i.usedGb > ownGb ? Self.leastLeapGb : 0), last >= min(takesIfChokedGb, rest), !isWithin || last >= min(takesAtMostGb(at: burst.perSecond), still) else { return false }
        // It may have been faster a moment ago than it was this time. Then there has to be room for a look that comes late at that speed, or for all it took in one go then. For one that has
        // more than it was said to need nothing but the second will do: nobody promised that it ends.
        return isWithin && last >= min(takesAtMostGb(at: leapPerSecond), still) || room >= leapGb
    }

    /// Big enough to be worth it, see `worthGb`. Whoever uses more than its caller said counts from half of that on: many such together would take the machine down with
    /// nobody in the line.
    static func isWorthIt(_ usedGb: Double, over: Bool, worthGb: Double) -> Bool { usedGb >= (over ? worthGb / 2 : worthGb) }

    // MARK: running

    private mutating func whileRunning(_ i: Input, _ need: Need, _ tickets: () -> [Ticket]) -> Action {
        if Self.isWorthIt(i.usedGb, over: isOver, worthGb: worthGb) {
            // It stands still before the memory is gone: that loses nothing, and by the time it may go on the level tells the truth again. What it holds open elsewhere is no
            // reason to wait: nobody is served by a machine that goes down.
            if !i.switchedOff, i.ms >= leaveAloneUntilMs, let more = runsAway(i) {
                let isSameGo = i.ms - resumedMs < Self.sameGoMs, faster = max(grewPerSecond, growthPerSecond)
                let known = isSameGo ? knownPerSecond.flatMap { more.perSecond <= $0 * 1.2 ? $0 : nil } : nil
                knownPerSecond = min(grewPerSecond, growthPerSecond) > faster / 2 ? max(faster, known ?? 0) : known
                burst = isSameGo ? (burst.gb + more.gb, max(burst.perSecond, more.perSecond)) : more
                (leapGb, leapPerSecond) = (max(leapGb, min(burst.gb, burst.perSecond * Self.leapS)), max(leapPerSecond, burst.perSecond))
                isOver = i.usedGb > ownGb
                return pause(i, forSpeed: true)
            }
            if rushSince != nil || need.short, let action = giveWay(i, tickets()) { return action }
        }
        if i.ms - stir.ms > stuckMinutes * 60_000 {
            // It may hang. It may as well wait for a build on another machine, a phone, a simulator, or somebody who has not answered yet: from here that looks the same.
            (stir, isQuiet) = ((i.ms, i.cpuS), true)
            settle(i.usedGb)
            return .idle
        }
        return .none
    }

    private mutating func giveWay(_ i: Input, _ all: [Ticket]) -> Action? {
        if let rushSince {
            // No time to agree on one: whoever is growing stops growing, and so does the one whose turn it is. One that works outside comes after all others, paused
            // or not, and not for a number that only flickered: while it stands still it keeps others out over there.
            let mine = i.worksOutside ? isMyTurn(i, all, toStop: true, from: rushSince + blinkMs, afterMs: blinkMs, patienceMs: urgentGraceMs * 2)
                : isMyTurn(i, all, toStop: false, from: rushSince, afterMs: 0, patienceMs: blinkMs)
            return mine || growthPerSecond > Self.fastGb ? pause(i) : nil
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

    private mutating func pause(_ i: Input, forSpeed: Bool = false) -> Action {
        if i.ms - resumedMs > Self.calmMs { heldMs = 0 }
        (pausedMs, isHeldForSpeed, pausedForAMoment, looksWhilePaused, roomSince, hopelessSince) = (i.ms, forSpeed, i.worksOutside, 0, nil, nil)
        return .pause
    }

    // MARK: paused

    private mutating func whilePaused(_ i: Input, since pausedAt: Double, _ need: Need, _ tickets: () -> [Ticket]) -> Action {
        let held = i.ms - pausedAt
        looksWhilePaused += 1
        // What was big in it is gone: standing still gives nobody anything now, it only keeps new ones out.
        if i.usedGb < worthGb / 2 { return resume(i) }
        if i.worksOutside {
            var othersGoFirst = false
            if rushSince != nil {
                // Not counted from when it was paused: while others hang it may be paused, and go on, again and again.
                let mine = isMyTurn(i, tickets(), toStop: true, from: (urgentSince ?? i.ms) + blinkMs, afterMs: blinkMs, patienceMs: urgentGraceMs * 2)
                guard held >= momentMs.upperBound, looksWhilePaused >= 3 else { return .none }
                if need.urgent, mine { return .stop(.machineLow(freePct: i.machine.freePct)) }
                othersGoFirst = need.urgent
            } else if pausedForAMoment, held < momentMs.lowerBound {
                return .none
            }
            if leapGb > 0, !i.switchedOff {
                let now = i.machine.freePct ?? 0
                guard held >= momentMs.upperBound, looksWhilePaused >= 3 else {
                    return canLeap(i, held: held) && canLeapAtLast(i, at: min(steadyPct, now)) && steadyPct >= i.limits.brakePct ? resume(i) : .none
                }
                // At it again, it is held again. Never on a level that falls; nor is it stopped for one odd number, while others are to give way before it, or while memory comes back: there
                // may be enough in a moment.
                let level = averagePct(i, third: 0), before = averagePct(i, third: 1)
                if !need.falling, canLeapAtLast(i, at: min(level, now)) { return resume(i) }
                // One step down is not a fall, the level is a whole number, nor is one that is over: another one ran away a moment ago, and is about to give way. The first level after a pause is
                // a little higher than the next ones: it still took some until the signal got there.
                let isFalling = need.falling && level < before - 1.25 && before < averagePct(i, third: 2) - 1.25
                // The moment the others have given way: the average is still that of the second before.
                let lowest = recent.filter { i.ms - $0.ms <= brakeMs / 3 }.map(\.free).min() ?? now, isBack = now >= lowest + 2
                let mayWait = level > before + 0.25 || isBack || othersGoFirst && !isFalling
                return held >= momentMs.upperBound * 2 || !mayWait && !canLeapAtLast(i, at: level) ? .stop(tooFast(i)) : .none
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
        // Another leap like that and the machine is gone. When nobody is going to make room for it, not all the others together or not soon, standing still only keeps them out.
        if canLeap(i, held: held) { hopelessSince = nil } else {
            // Only what it takes before a look in time counts here. Looks that come late pass, and are nothing to stop it for: until then it stands still.
            let next = nextLeapGb(i, unseenGb: takesInTimeGb), room = leapRoomGb(i)
            // What one of them held is gone from the tickets the moment it ends, and in the level only seconds later; and one that is paused for a moment still has it. So
            // that has to be so for a while.
            hopelessSince = room + othersHoldGb(i, all) < next ? hopelessSince ?? i.ms : nil
            // Asked every time, so that it knows when one of them went.
            let mine = isMyTurn(i, all, toStop: true, from: pausedAt + graceMs, afterMs: graceMs, patienceMs: graceMs)
            if mine, held > makeRoomMs && room < next || heldMs + held > graceMs * 3 && hopelessSince.map({ i.ms - $0 >= graceMs }) == true { return .stop(tooFast(i)) }
        }
        // Whose watcher does not look any more cannot go on, and must not keep the others from it.
        let first = Admission.givingWay(all.filter { $0.isFrozen && !$0.isAsleep(now: i.ms) }, worthGb: 0).last
        guard !need.falling, first == nil || first?.id == me, canLeap(i, held: held), hasRoom(i, among: all, held: held) else { roomSince = nil; return .none }
        let from = roomSince ?? i.ms
        roomSince = from
        return i.ms - from >= brakeMs ? resume(i) : .none
    }

    /// Enough for it to go on: a margin above the brake (a small one when nobody else is going to give memory back), or memory that lies there unused for at
    /// least half of what it has to bring back. The longer it has stood still, all in all, the smaller the margin: with everybody paused at 16 % nothing would change any
    /// more, until all of them are stopped for it. Going on it either gets done, or makes the machine short again, and then one of them gives way for good.
    private func hasRoom(_ i: Input, among all: [Ticket], held: Double) -> Bool {
        guard i.machine.freePct != nil else { return false }
        let free = steadyPct, soon = heldMs + held < graceMs * 3
        if i.switchedOff { return free >= i.limits.floorPct + (soon ? 3 : 0) }
        let othersRun = othersRun(i, all), margin: Double = soon ? othersRun ? 6 : 2 : othersRun ? 2 : 0
        return free >= i.limits.brakePct + margin || (i.machine.unusedGb ?? 0) >= max(1, i.usedGb / 2)
    }

    /// The commands that give memory back when they end.
    private func othersThatEnd(_ i: Input, _ all: [Ticket]) -> [Ticket] { Admission.running(all).filter { $0.id != me && !$0.isFrozen && !$0.isResident(now: i.ms) } }
    private func othersRun(_ i: Input, _ all: [Ticket]) -> Bool { othersThatEnd(i, all).contains { ($0.used ?? $0.ram) >= worthGb } }
    private func othersHoldGb(_ i: Input, _ all: [Ticket]) -> Double { othersThatEnd(i, all).reduce(0) { $0 + ($1.used ?? $1.ram) } }

    private func tooFast(_ i: Input) -> StopReason { .ranAway(used: i.usedGb, perSecond: burst.perSecond, freePct: i.machine.freePct) }

    private mutating func resume(_ i: Input) -> Action {
        heldMs += max(0, i.ms - (pausedMs ?? i.ms))
        (pausedMs, resumedMs, roomSince, stir) = (nil, i.ms, nil, (i.ms, i.cpuS))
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
        others = Dictionary(rest.filter { Self.isWorthIt($0.used ?? $0.ram, over: $0.over == true, worthGb: worthGb) }.map { ($0.id, $0.isFrozen) }) { a, _ in a }
        if toStop, isLeaving { return false }
        // What it knows of itself is newer than what its ticket says.
        var mine = tickets.first { $0.id == me } ?? Ticket(id: me, state: .running, at: startedMs, ram: askedGb, name: "", since: startedMs)
        (mine.state, mine.used, mine.firm, mine.over, mine.frozen) = (.running, i.usedGb, i.worksOutside ? true : nil, isOver ? true : nil, self.isPaused ? true : nil)
        let line = Admission.givingWay(rest.filter { !$0.isAsleep(now: i.ms) } + [mine], worthGb: worthGb).filter { toStop ? i.worksOutside || $0.isFrozen && $0.firm != true : !$0.isFrozen }
        guard let place = line.firstIndex(where: { $0.id == me }) else { return false }
        return i.ms >= max(from, max(goneMs, toStop ? leavingMs : pausedOtherMs) + afterMs) + Double(place) * patienceMs
    }

    /// How long to sleep before looking again: twenty times a second while it starts, grows fast, or the machine nears the brake. Otherwise so that a process that begins to
    /// take memory as fast as it can is seen before a third of what the machine has left is gone.
    public func nextDelayMs(at ms: Double) -> Double {
        if isPaused { return min(tickMs, 250) }
        // What ran away in the last minute may do so again at any moment, whoever watches it (`onTimeS` is about looks that come so often).
        if leapGb > 0 { return min(tickMs, Self.soonestMs) }
        if ms - startedMs < 2000 || ms - resumedMs < 2000 || growthPerSecond > Self.fastGb || near { return min(tickMs, leastMs) }
        return min(tickMs, max(leastMs, (leftGb ?? 0) / Self.fastestGb / 3 * 1000))
    }
}

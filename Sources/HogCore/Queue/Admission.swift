import Foundation

/// One heavy command in the queue. The JSON shape is shared with other tools that queue on the same machine (run-queue design,
/// section 4): times are milliseconds since 1970, sizes are GB, and a reader ignores fields it does not know.
public struct Ticket: Codable, Sendable, Equatable, Identifiable {
    public enum State: String, Codable, Sendable { case waiting, running }

    /// PID of the `hog run` that owns this ticket: when it is gone, so is the ticket.
    public var id: Int32
    public var state: State
    /// 0 urgent · 1 normal · 2 lets others go first · below 0 a person wants it now · 3 to 5 the same as 0 to 2, but behind all others (`Courtesy`).
    public var rank: Int
    /// `rank` is its place in the line and nothing more, while it waits: one of those that stand behind, and it has let others go first for long enough (`Courtesy`), or a session has put it first
    /// (`QueueControl.Ask.ahead`). What it needs to get in is what all of those need.
    public var lineOnly: Bool?
    /// Since when it has its turn among those that stand behind, or when it last had it (`Courtesy`).
    public var dueAt: Double?
    public var at: Double
    public var ram: Double
    public var alone: Bool
    public var name: String
    public var place: String
    public var beat: Double
    public var since: Double?
    /// Since when it is first in line and still has to wait (see `Admission.passMs`).
    public var front: Double?
    /// It waits for nobody to be at the machine (`QueuePolicy.awayHours`), and stands in nobody's way until then: it is in no line. Its own process sees when that is; for the others this is all there is to know.
    public var untilAway: Bool?
    /// Whoever sits at the machine may feel what it does: nobody was there when it got in, or they said to run it (`Leave.asked`). Then nothing in it has to ask again.
    public var mayBeFelt: Bool?
    public var used: Double?
    public var peak: Double?
    /// What programs hold that it has set going, but that are not its own: a simulator's (`Simulators`). Stopping it gives none of that back, so it is no part of `used`.
    public var elsewhere: Double?
    public var why: String?
    /// Paused because the machine ran short. The state stays `running`, so a reader that does not know the field still counts it.
    public var frozen: Bool?
    /// `ram` was hog's guess, not what the caller said.
    public var soft: Bool?
    /// Whoever called stands and waits for it: a session does nothing else until it has the result (`Gate`). It goes before others for a while (`Admission.headStartMs`).
    public var quick: Bool?
    /// It uses more than its caller said, or once ran away with the memory (`JobGuard.isOver`): among those of its rank it gives way first.
    public var over: Bool?
    /// It has used no CPU for a long time (`JobGuard.isQuiet`): nothing is kept for it, and nobody waits for it to end.
    public var quiet: Bool?
    /// Its command holds something open outside this machine right now (`KnownPrograms.outside`): it gives way after everybody else, so nobody waits for it to.
    public var firm: Bool?
    /// It is working a screen or measuring time right now (`KnownPrograms.calm`), as far as hog sees. `asksCalm`: its caller said that it does, from beginning to end.
    /// While it runs there is a place next to it for one other command, and for more only when a good part of the CPU is idle.
    public var calm: Bool?
    public var asksCalm: Bool?
    /// Which tool wrote the ticket.
    public var by: String?
    /// The process at the top of the command's tree and, while it is paused, everything that was stopped: with these another hog can
    /// take over when the one watching dies.
    public var root: ProcessMark?
    public var held: [ProcessMark]?
    /// Programs that are not its own and stand still for a moment while it is stopped (`TreeLook.beside`). Woken like the others, but never taken for the command.
    public var beside: [ProcessMark]?
    /// Processes of its command whose parents are gone. Whoever goes by parents cannot tell whose they are.
    public var orphans: [Int32]?
    /// hog is stopping it, since then.
    public var leaving: Double?
    /// It was asked to leave the line, and had got in already (`CancelRequest`): since then it is known that it goes on.
    public var stays: Double?
    /// What it works for and the tool it runs, as a person would call them (`JobLabel`). Whoever writes the ticket says so, or not: a reader that shows the queue never looks it up.
    public var project: String?
    public var tool: String?
    /// A session that works on its own asked for it (`QueuePolicy.unattended`); `false`: somebody at the machine did. `nil`: whoever wrote the ticket does not tell them apart.
    public var unattended: Bool?

    enum CodingKeys: String, CodingKey {
        case id, state, rank, lineOnly, dueAt, at, ram, alone, name, place = "where", beat, since, front, untilAway, mayBeFelt, used, peak, elsewhere, why, frozen, soft, quick, over, quiet, firm, calm, asksCalm, by, root, held, beside, orphans, leaving, stays, project, tool, unattended
    }

    public init(id: Int32, state: State = .waiting, rank: Int = 1, at: Double, ram: Double, alone: Bool = false, name: String,
                place: String = "", beat: Double = 0, since: Double? = nil, used: Double? = nil, peak: Double? = nil,
                why: String? = nil, frozen: Bool? = nil, soft: Bool? = nil, by: String? = nil, root: ProcessMark? = nil, held: [ProcessMark]? = nil) {
        self.id = id; self.state = state; self.rank = rank; self.at = at; self.ram = ram; self.alone = alone; self.name = name
        self.place = place; self.beat = beat; self.since = since; self.used = used; self.peak = peak; self.why = why
        self.frozen = frozen; self.soft = soft; self.by = by; self.root = root; self.held = held
    }

    static func isUrgent(_ rank: Int) -> Bool { rank <= 0 || rank == Courtesy.behind }

    public var isFrozen: Bool { frozen == true }
    /// It stands still until there is room again. One that is being stopped stands still too, for a moment on its way out: nobody waits for memory then.
    public var isPaused: Bool { isFrozen && leaving == nil }
    /// Its memory is coming back, so nobody else has to go yet. A watcher that hangs half-way does not hold up the others for long.
    public func isLeaving(now: Double, withinMs ms: Double = leavingMs) -> Bool { leaving.map { abs(now - $0) < ms } ?? false }
    public static let leavingMs = 8000.0
    /// Watched by the keeper, not let in by the queue.
    public var isStray: Bool { by == TicketStore.heir }

    /// Not going to end soon: watched by the keeper, doing nothing, or let in with a guessed share and still there after half an hour, like a
    /// server somebody left running. It must not use up the queue's share, or keep a command that wants to run alone waiting for ever, and
    /// nobody waits for it to end. What it holds is in the measurement anyway.
    public func isResident(now: Double) -> Bool { isStray || state == .running && (quiet == true || soft == true && now - (since ?? now) > Self.residentMs) }
    static let residentMs = 30 * 60_000.0
    /// Worth waiting for? One that has been running for half an hour may go on for hours, whoever said what it needs. One that was younger than that when the first in line got there
    /// (`front`), or went past it, is given an hour: where commands of forty minutes follow each other there would be one too old to wait for all the time otherwise, each time another
    /// one would get past, and the first in line never in. Not one that works a screen: a session of tests does go on for hours, with most of the machine idle.
    func endsSoon(now: Double, front: Double = .infinity) -> Bool {
        let isYoung = (since ?? 0) >= front - Self.residentMs && !needsCalm
        return !isResident(now: now) && now - (since ?? now) <= (isYoung ? 2 : 1) * Self.residentMs
    }

    /// Does it need the machine to be calm? Not once it has done nothing for a long time: then nothing is being tested.
    public var needsCalm: Bool { state == .running && (calm == true || asksCalm == true) && quiet != true }

    /// Whoever waits or watches there has not looked for a while (it writes the ticket every second or two): its process is stopped — Ctrl-Z in a terminal — or hangs.
    /// It could not take its turn, give way, or let its command go on, so it does not keep others from it; when it wakes up it is back in its old place.
    public func isAsleep(now: Double) -> Bool { beat > 0 && now - beat > Self.asleepMs }
    static let asleepMs = 20_000.0

    /// What has to be set aside for it. At first all it asked for. Once it has shown for a while what it really takes, that plus a
    /// margin: most commands ask for far more than they use, and one that grows after all can be paused. Only for commands hog itself
    /// watches — another tool cannot pause.
    public func reservedGb(now: Double) -> Double {
        guard state == .running, by == "hog", let since, now - since > Self.settleMs, let peak else { return ram }
        return min(ram, max(peak * 1.3, (used ?? 0) + 0.3))
    }
    static let settleMs = 60_000.0
}

/// What the machine looks like right now. `nil` = could not be measured, never "fine".
public struct MachineState: Sendable, Equatable {
    public var totalGb: Double
    /// Share of RAM that is neither wired nor held by the compressor (`kern.memorystatus_level`). It falls when macOS has begun to squeeze memory, and
    /// rises again only when what was squeezed is back or gone: not at once when a command ends.
    public var freePct: Double?
    /// Memory nobody uses at all (`vm.page_free_count`). macOS puts it to use, so there is next to none; right after a command ended there is.
    public var unusedGb: Double?
    /// 1 normal · 2 warning · 4 critical.
    public var pressure: Int?
    public var cpuIdlePct: Double?
    public var diskFreeGb: Double?
    /// `nil` = nowhere near the end of them.
    public var ports: PortUse?

    public init(totalGb: Double, freePct: Double?, unusedGb: Double? = nil, pressure: Int? = nil, cpuIdlePct: Double? = nil, diskFreeGb: Double? = nil) {
        self.totalGb = totalGb; self.freePct = freePct; self.unusedGb = unusedGb; self.pressure = pressure; self.cpuIdlePct = cpuIdlePct; self.diskFreeGb = diskFreeGb
    }
}

/// Why a command is not let in yet.
public enum WaitReason: Sendable, Equatable, Codable {
    case behind(Int)
    case soloRunning(String)
    case wantsSolo(Int)
    case pausedFirst(String)
    case budget(held: Double, asked: Double, budget: Double, busy: Bool)
    case disk(free: Double, needed: Double)
    /// Nothing that connects would work now (`PortUse`). `by`: who has taken them.
    case ports(taken: Int, of: Int, by: String?)
    case pressure
    /// `claimed`: what others that run have asked for and not taken yet.
    case room(asked: Double, free: Double, kept: Double, claimed: Double)
    case cpu(idle: Double)
    /// `idle`: `nil` = another one has only just got in, and nobody knows yet what it leaves of the CPU.
    case calm(String, idle: Double?, needed: Double)
    case unmeasured
    /// Somebody is at the machine, and would feel this one for minutes. `from`: when nobody is by the clock, so many days from now; `nil` = this is such an hour, and all it takes is that nobody touches
    /// the machine for `idleMinutes`. With no day either there is no such hour in the settings.
    case present(from: String?, inDays: Int?, idleMinutes: Double)

    /// The kind of reason: a waiting command speaks again only when this changes.
    public var kind: String {
        switch self {
        case .behind(let n): "behind\(n)"
        case .soloRunning, .wantsSolo: "solo"
        case .pausedFirst: "paused"
        case .budget: "budget"
        case .disk: "disk"
        case .ports: "ports"
        case .pressure: "pressure"
        case .room: "room"
        case .cpu: "cpu"
        case .calm: "calm"
        case .unmeasured: "unmeasured"
        case .present: "present"
        }
    }

    public func text(_ lang: Lang) -> String {
        let vi = lang == .vi
        func gb(_ v: Double) -> String { QueueText.gb(v, lang) }
        switch self {
        case .behind(let n): return vi ? "đứng sau \(n) việc" : "behind \(n) other command\(n == 1 ? "" : "s")"
        case .soloRunning(let name): return vi ? "chờ \"\(name)\" — việc đó xin chạy một mình" : "waiting for \"\(name)\", which asked to run alone"
        case .wantsSolo(let n): return vi ? "xin chạy một mình nên chờ \(n) việc đang chạy xong" : "asked to run alone: \(n) still running"
        case .pausedFirst(let name): return vi ? "\"\(name)\" đang tạm dừng chờ đủ RAM, việc đó chạy tiếp trước" : "\"\(name)\" is paused until there is room, and goes first"
        case .budget(let held, let asked, let budget, let busy):
            return vi ? "việc đang chạy đã giữ \(gb(held)), thêm \(gb(asked)) là quá \(gb(budget)) dành cho việc nặng \(busy ? "lúc có người ngồi máy" : "lúc máy rảnh")"
                : "running commands hold \(gb(held)); \(gb(asked)) more passes the \(gb(budget)) for heavy work \(busy ? "while someone is at the machine" : "while the machine is free")"
        case .disk(let free, let needed):
            return vi ? "ổ chỉ còn \(gb(free)) trống (cần ≥ \(gb(needed)): RAM đầy thì tràn ra ổ)" : "only \(gb(free)) of disk free (needs \(gb(needed)): memory overflows to the disk)"
        case .ports(let taken, let of, let by):
            let numbers = PortUse(taken: taken, of: of).numbers(lang), who = by.map { vi ? "; \"\($0)\" đang mở quá nhiều kết nối mới" : "; \"\($0)\" opens too many connections" } ?? ""
            return vi ? "cổng mạng tạm của máy gần hết (\(numbers)), lệnh nào nối mạng lúc này cũng lỗi oan\(who). Chờ khoảng nửa phút" : "the machine's network ports are nearly all taken (\(numbers)), and whatever connects now would fail\(who). They come back within half a minute"
        case .pressure: return vi ? "macOS đang báo căng bộ nhớ" : "macOS reports memory pressure"
        case .room(let asked, let free, let kept, let claimed):
            // Whoever reads it adds the numbers up: so what is missing is counted with the numbers as they are shown. Where nothing would be missing then, a tenth less is shown to be free.
            func shown(_ v: Double) -> Double { Double(String(format: "%.1f", v)) ?? v }
            let needed = shown(asked) + shown(kept) + shown(claimed), there = min(shown(free), needed - 0.1), short = gb(needed - there), hasClaims = shown(claimed) > 0
            return vi ? "cần \(gb(asked)), còn thiếu \(short): máy trống \(gb(there)), chừa \(gb(kept)) cho máy" + (hasClaims ? " và \(gb(claimed)) cho các lệnh đang chạy" : "")
                : "needs \(gb(asked)), \(short) short: \(gb(there)) free, \(gb(kept)) kept back" + (hasClaims ? " and \(gb(claimed)) set aside for what runs" : "")
        case .cpu(let idle): return vi ? "CPU chỉ còn rảnh \(QueueText.whole(idle)) % — chờ việc đang chạy nhả bớt" : "only \(QueueText.whole(idle)) % of the CPU is idle"
        case .calm(let name, let idle, let needed):
            let left = idle.map { vi ? "CPU rảnh \(QueueText.whole($0)) %, từ \(QueueText.whole(needed)) % mới vào thêm" : "\(QueueText.whole($0)) % of the CPU is idle, \(QueueText.whole(needed)) % needed for one more" }
                ?? (vi ? "vừa có lệnh vào, đợi vài giây xem CPU còn bao nhiêu" : "one has just got in, a few seconds will show what it leaves of the CPU")
            return (vi ? "\"\(name)\" cần máy êm (thử màn hình hoặc đo giờ), cạnh nó đã có lệnh khác: " : "\"\(name)\" needs a calm machine (it works a screen or measures time) and has company already: ") + left
        case .unmeasured: return vi ? "không đo được RAM trống nên chỉ chạy từng việc một" : "free memory could not be measured, so commands run one at a time"
        case .present(let from, let days, let idle):
            let minutes = QueueText.whole(idle)
            guard let days else { return vi ? "để lúc không ai ngồi máy, mà cài đặt không có giờ nào như vậy (awayHours)" : "kept for when nobody is at the machine, and the settings have no such hour (awayHours)" }
            guard let from else { return vi ? "để lúc không ai ngồi máy: tự chạy khi bàn phím và chuột im \(minutes) phút" : "kept for when nobody is at the machine: it starts by itself once keyboard and mouse have been still for \(minutes) min" }
            let day = days == 0 ? "" : days == 1 ? (vi ? " ngày mai" : " tomorrow") : (vi ? " (\(days) ngày nữa)" : " in \(days) days")
            return vi ? "để lúc không ai ngồi máy: tự chạy từ \(from)\(day), khi bàn phím và chuột im \(minutes) phút" : "kept for when nobody is at the machine: it starts by itself from \(from)\(day), once keyboard and mouse have been still for \(minutes) min"
        }
    }
}

/// The queue's decisions. Pure: numbers in, a decision out — the same rules for every `hog run` on the machine, so each can decide
/// for itself and all agree.
public enum Admission {
    static func before(_ a: Ticket, _ b: Ticket) -> Bool { (a.rank, place(a), Double(a.id)) < (b.rank, place(b), Double(b.id)) }

    /// Its place among those of its rank: first come, first served, but one that somebody stands and waits for (`Ticket.quick`) goes before whatever came up to three minutes earlier. Of 46 real ones half were
    /// over within six seconds, and all of them together took a twentieth of what the queue ran: for the others that is next to nothing, and they waited for 72 seconds on average. Whoever has waited for three
    /// minutes has its place before every one of them that comes after that. Not for longer: a sub-agent's command gives up after nine and a half and asks again, so with ten it would never be old enough.
    private static func place(_ t: Ticket) -> Double { t.quick == true ? t.at - headStartMs : t.at }
    static let headStartMs = passMs

    /// Does it stand before one that came earlier? Whoever reads the line wants to know why.
    public static func passes(_ t: Ticket, in line: [Ticket]) -> Bool { t.quick == true && line.contains { $0.rank == t.rank && $0.at < t.at && before(t, $0) } }

    /// Waiting commands in the order they get in: urgent first, then first come, first served.
    public static func waiting(_ tickets: [Ticket]) -> [Ticket] { tickets.filter { $0.state == .waiting && $0.untilAway != true }.sorted(by: before) }

    /// Those that wait for nobody to be at the machine. They are in no line; when it is their time, they have the place in it that they came for.
    public static func untilAway(_ tickets: [Ticket]) -> [Ticket] { tickets.filter { $0.state == .waiting && $0.untilAway == true }.sorted(by: before) }

    /// The rank of one that was put first at that moment: the later one stands before the other. The time says so by itself. Going by the lowest rank in the line, two that are pressed right after each other
    /// each read the line before the other has written its new rank, and both get the same one. One that a session put first stands behind all that a person did: it counts in seconds, the others in
    /// milliseconds.
    static func rank(firstAt pressed: Double, bySession: Bool = false) -> Int { pressed.isFinite ? -max(1, Int(min(pressed / (bySession ? 1000 : 1), 1e15))) : -1 }

    /// Has it the place in the line that it has for a while only: its turn after it let others go first, or because a session put it first? That is over after `Courtesy.heldMs`, like any turn. Its rank
    /// says since when (`rank(firstAt:)`).
    static func isTurn(_ t: Ticket, now: Double) -> Bool { t.lineOnly == true && (t.rank >= 0 || now + Double(t.rank) * 1000 < Courtesy.heldMs) }

    /// The rank it stands in line with after it has waited for so long. One that lets others go first does so for a quarter of an hour, a good deal longer than ordinary ones wait: on a machine that always has
    /// more to do than it can none of them would ever get in otherwise. Once it runs it is what its caller said, and gives way first.
    static func rank(_ asked: Int, afterMs ms: Double) -> Int { asked > 1 && ms >= yieldMs ? 1 : asked }
    static let yieldMs = 900_000.0

    /// The one that running commands drain for: the first that is awake and gets in once they have ended.
    static func first(_ tickets: [Ticket], machine: MachineState, limits: QueueLimits, now: Double) -> Ticket? {
        waiting(tickets).first { !$0.isAsleep(now: now) && drainingHelps($0, among: tickets, machine: machine, limits: Self.limits(Self.limits(limits, for: $0, now: now), warnedBy: machine, for: $0), now: now) }
    }

    /// Running commands (paused ones too), oldest first.
    public static func running(_ tickets: [Ticket]) -> [Ticket] {
        tickets.filter { $0.state == .running }.sorted { ($0.since ?? 0) < ($1.since ?? 0) }
    }

    /// Only the memory that is really there counts for these: what a person wants now (`Ticket.rank` below 0), at any hour; and while somebody is at the machine what everybody else runs next to
    /// sessions that work on their own (`Courtesy`). Not the queue's share, not the CPU, and not what those that stand behind have asked for and not taken yet. If they do take it, and memory runs
    /// short, it is they that give way (`givingWay`).
    static func needsOnlyRoom(_ t: Ticket, _ limits: QueueLimits) -> Bool { t.lineOnly != true && (t.rank < 0 || limits.othersFirst && t.rank < Courtesy.behind) }

    /// Whose claims count against this one, of those that run.
    static func rivals(_ running: [Ticket], of t: Ticket, _ limits: QueueLimits) -> [Ticket] {
        guard needsOnlyRoom(t, limits) else { return running }
        return running.filter { needsOnlyRoom($0, limits) && (t.rank >= 0 || $0.rank < 0) }
    }

    /// Does it wait for the CPU, next to what runs? An urgent one never does. Nor does one whose turn it is (`Ticket.lineOnly`): where others come all the time the CPU is never idle, nobody has to wait behind it for
    /// that, and its turn would be over each time before there is any for it. It takes little from them: it runs with the lowest priority there is (`QueuePolicy.niceness`).
    /// Nor does one that somebody stands and waits for (`Ticket.quick`), as long as no other such one runs: where the CPU has nothing to spare for a quarter of an hour, it waited all that time for six seconds of
    /// work. One at a time, so they do not pile up, however long they turn out to take; not next to a test of a screen, which fails when it is short of the CPU; and not when one of the others stands before it:
    /// that one may be waiting for the CPU, and would do so for as long as they keep coming.
    static func needsCPU(_ t: Ticket, _ limits: QueueLimits, among tickets: [Ticket] = [], now: Double = 0) -> Bool {
        guard !Ticket.isUrgent(t.rank), t.lineOnly != true, !needsOnlyRoom(t, limits) else { return false }
        return t.quick != true || tickets.contains { other in
            guard other.id != t.id, !other.isAsleep(now: now) else { return false }
            return switch other.state {
            case .running: other.needsCalm || other.quick == true && !other.isResident(now: now)
            case .waiting: other.quick != true && other.untilAway != true && before(other, t)
            }
        }
    }

    /// What running commands have asked for and not taken yet.
    static func claimedGb(_ tickets: [Ticket], now: Double) -> Double { running(tickets).reduce(0) { $0 + max(0, $1.reservedGb(now: now) - ($1.used ?? 0) - ($1.elsewhere ?? 0)) } }

    /// Memory that could still be given out: free now, minus what is kept back, minus what running commands reserved but have not
    /// used yet. Programs outside the queue count by themselves — they lower what is free.
    public static func roomGb(_ tickets: [Ticket], totalGb: Double, freePct: Double, limits: QueueLimits, now: Double = TicketStore.nowMs()) -> Double {
        (freePct - limits.keepFreePct) / 100 * totalGb - claimedGb(tickets, now: now)
    }

    /// macOS warns as soon as it has to squeeze what programs hold: here always with less than 43 % free, never with more than 50, and as long as a simulator is open. That is hours before memory runs out,
    /// if it ever does. So a warning lets nobody in only where the free level is not known; where it is, so much more is kept back. Not from what a person waits for (`needsOnlyRoom`).
    static let warnedPct = 10.0
    static func limits(_ limits: QueueLimits, warnedBy machine: MachineState, for t: Ticket) -> QueueLimits {
        guard machine.freePct != nil, (machine.pressure ?? 1) > 1, !needsOnlyRoom(t, limits) else { return limits }
        var careful = limits
        careful.keepFreePct += warnedPct
        return careful
    }

    /// What one more command like `t` could take now, or an ordinary one of anybody's: the measured room, and what is left of the queue's share. `nil` = not measured.
    public static func spareGb(_ tickets: [Ticket], for t: Ticket = Ticket(id: 0, at: 0, ram: 0, name: ""), machine: MachineState, limits: QueueLimits, now: Double = TicketStore.nowMs()) -> Double? {
        guard let free = machine.freePct else { return nil }
        let limits = Self.limits(limits, warnedBy: machine, for: t)
        let room = roomGb(rivals(running(tickets), of: t, limits), totalGb: machine.totalGb, freePct: free, limits: limits, now: now)
        if needsOnlyRoom(t, limits) { return max(0, room) }
        let counted = running(tickets).filter { !$0.isResident(now: now) }
        let share = counted.isEmpty ? .infinity : limits.budgetPct / 100 * machine.totalGb - counted.reduce(0) { $0 + $1.reservedGb(now: now) }
        return max(0, min(room, share))
    }

    /// What a command goes in with that hog only guesses at, when there is no room for that much; `nil` = it waits. As a rule after a minute, when nothing that runs is going to give enough back, and otherwise
    /// after as long as the line is held for one. Not whoever goes before the others, or has somebody standing there (`Ticket.quick`) and need not wait for the CPU either: most need far less than hog guesses. Of 34
    /// real ones three out of four took less than three quarters of it, and none that hog guessed at more than two gigabytes took more than five sixths: the guess is a fifth more than what the last ones took. So
    /// it goes in when that much would still leave the machine above the brake; and what a person wants now, at once: nobody else gets in until it does.
    static func instead(of t: Ticket, among others: [Ticket], machine: MachineState, limits: QueueLimits, afterMinutes minutes: Double, now: Double) -> Double? {
        guard let spare = spareGb(others, for: t, machine: machine, limits: limits, now: now) else { return nil }
        let isFirst = needsOnlyRoom(t, limits) || t.quick == true && !needsCPU(t, limits, among: others, now: now), likely = t.rank < 0 ? 0 : t.ram * likelyShare - (limits.keepFreePct - limits.brakePct) / 100 * machine.totalGb
        if !isFirst || spare < max(leastGb, likely) {
            let ends = drainingHelps(t, among: others, machine: machine, limits: Self.limits(limits, warnedBy: machine, for: t), now: now)
            guard minutes >= (ends ? 3 : 1), spare >= max(leastGb, ends ? t.ram * 0.6 : 0) else { return nil }
        }
        let less = max(leastGb, (spare * 0.8 * 10).rounded(.down) / 10)
        return less < t.ram ? less : nil
    }
    static let likelyShare = 1 / 1.2
    /// With less than this no guess goes in.
    static let leastGb = 1.0

    /// The first in line lets others past while there is no room for it, but only for this long. After that nobody passes it who would make it wait any longer (`leavesRoom`), what
    /// runs drains, and it gets its turn: no command waits for ever behind a stream of others.
    static let passMs = 180_000.0
    static let holdMs = 300_000.0

    /// Does one that has been first in line for so long keep the others from passing it? For good, as a rule: where one long command follows the other it would never get in otherwise. But
    /// not while more urgent ones that came later run, and take every place that is freed (`isOvertaken`): then holding on does not help it, and twenty stand behind it with most of the
    /// machine idle. So they are let past again for a while after five minutes, and from then on after ten: whoever waits for longer than that has given up.
    static func holdsTheLine(afterMs ms: Double, isOvertaken: Bool = false) -> Bool {
        guard isOvertaken, ms >= passMs + holdMs else { return ms >= passMs }
        return (ms - passMs - holdMs).truncatingRemainder(dividingBy: passMs + 2 * holdMs) >= passMs
    }

    /// May `me` go past `t`, first in line since `front`, without making it wait a moment longer? When there is a place for both in the end, and until then `t` has one next to `me` as soon as it
    /// would have one without: whichever of those that were there before it end first. What came in since is taken to stay, so all that pass it together never take its place.
    /// The CPU does not count here: next to a test of a screen the one place there is may be gone (`calmWithCompany`).
    static func leavesRoom(_ me: Ticket, for t: Ticket, since front: Double, among tickets: [Ticket], machine: MachineState, limits: QueueLimits, now: Double) -> Bool {
        let ends = running(tickets).filter { $0.id != t.id && $0.endsSoon(now: now, front: front) && ($0.since ?? 0) < front }.map(\.id)
        // Nobody runs more big ones than that at once, and with every one more there are twice as many ways to end.
        guard machine.freePct != nil, ends.count <= 10 else { return false }
        let all = 1 << ends.count - 1
        return (0...all).allSatisfy { which in
            func isGone(_ r: Ticket) -> Bool { ends.firstIndex(of: r.id).map { which >> $0 & 1 == 1 } ?? false }
            if fitsLater(t, nextTo: me, among: tickets, machine: machine, limits: limits, now: now, ends: isGone) { return true }
            return which != all && !fitsLater(t, among: tickets, machine: machine, limits: limits, now: now, ends: isGone)
        }
    }

    /// Is there a place for `t`, and for `me` with it, when those that `ends` names have ended and all others are still there?
    private static func fitsLater(_ t: Ticket, nextTo me: Ticket? = nil, among tickets: [Ticket], machine: MachineState, limits: QueueLimits, now: Double, ends: (Ticket) -> Bool) -> Bool {
        guard let free = machine.freePct else { return true }
        let others = running(tickets).filter { $0.id != me?.id && $0.id != t.id }, stay = others.filter { !ends($0) }
        let counted = stay.filter { !$0.isResident(now: now) } + (me.map { [$0] } ?? [])
        if !counted.isEmpty {
            if t.alone || rivals(counted, of: t, limits).contains(where: \.alone) { return false }
            if !needsOnlyRoom(t, limits), counted.reduce(t.ram, { $0 + $1.reservedGb(now: now) }) > limits.budgetPct / 100 * machine.totalGb { return false }
        }
        let back = others.filter(ends).reduce(0) { $0 + ($1.used ?? 0) }
        return roomGb(rivals(stay, of: t, limits), totalGb: machine.totalGb, freePct: free, limits: limits, now: now) + back >= t.ram + (me?.ram ?? 0)
    }

    /// First in line for a minute and still a little short: from then on half of what is kept back above the brake is there for it. Otherwise one that is short by a hair
    /// holds everybody up until something ends, which may take hours, with gigabytes free.
    static func limits(_ limits: QueueLimits, for t: Ticket, now: Double) -> QueueLimits {
        // Another tool goes by its own rules: for one that does not take what is offered here nobody else has to wait.
        guard t.by == "hog", let front = t.front, now - front >= patienceMs else { return limits }
        var closer = limits
        closer.keepFreePct = min(limits.keepFreePct, (limits.keepFreePct + limits.brakePct) / 2)
        return closer
    }
    static let patienceMs = 60_000.0

    /// Would there be a place for it once what the queue let in has ended, as far as that is going to happen soon? When programs outside the queue hold the memory, or a session that
    /// has been open for an hour is in its way, waiting longer changes nothing for it, so nobody else has to wait with it.
    static func drainingHelps(_ t: Ticket, among tickets: [Ticket], machine: MachineState, limits: QueueLimits, now: Double) -> Bool {
        fitsLater(t, among: tickets, machine: machine, limits: limits, now: now) { $0.endsSoon(now: now, front: t.front ?? .infinity) }
    }

    /// `nil` = go now.
    public static func decide(_ me: Ticket, among tickets: [Ticket], machine: MachineState, policy: QueuePolicy,
                              mode: QueuePolicy.Mode, limits: QueueLimits, now: Double = TicketStore.nowMs()) -> WaitReason? {
        look(me, among: tickets, machine: machine, policy: policy, mode: mode, limits: limits, now: now).reason
    }

    /// The same, and `ready`: who in front of `me` could start right now, as far as `me` can see. They look every other second, so they are gone in a moment. One that is still there
    /// after a while goes by other rules — an older hog, another tool, other settings — and whoever has seen that says so in `overdue`: nobody has to stand behind it for that.
    static func look(_ me: Ticket, among tickets: [Ticket], machine: MachineState, policy: QueuePolicy, mode: QueuePolicy.Mode, limits: QueueLimits, overdue: Set<Int32> = [],
                     now: Double) -> (reason: WaitReason?, ready: [Int32]) {
        let ahead = waiting(tickets).filter { $0.id != me.id && before($0, me) && !$0.isAsleep(now: now) }
        /// A more urgent one that came later is not overtaken by one that has had the first place for longer.
        func patient(_ t: Ticket) -> QueueLimits { Self.limits(ahead.contains { $0.rank < t.rank } ? limits : Self.limits(limits, for: t, now: now), warnedBy: machine, for: t) }
        func fits(_ t: Ticket) -> WaitReason? { Self.fits(t, among: tickets.filter { $0.id != t.id }, machine: machine, policy: policy, mode: mode, limits: patient(t), now: now) }
        let ready = ahead.filter { fits($0) == nil }.map(\.id)
        // These keep their place: one that can start right now, one a person put first, and one that has been first for long enough, when what runs is going to make room for it.
        let kept = ahead.enumerated().contains { i, t in
            if ready.contains(t.id) { return !overdue.contains(t.id) }
            // Another tool may not say since when it is first; then its time in the queue counts.
            let front = t.front ?? (i == 0 ? t.at : now), own = patient(t)
            // More urgent ones that came later, and it is they that are in its way.
            let later = running(tickets).filter { $0.rank < t.rank && ($0.since ?? 0) >= front }.map(\.id)
            let isOvertaken = !later.isEmpty && fitsLater(t, among: tickets, machine: machine, limits: own, now: now) { later.contains($0.id) }
            // Whoever stands behind the others does not slip past them for three minutes either: each time it would take a part of what they wait for.
            let isGuest = me.rank >= Courtesy.behind && t.rank < Courtesy.behind
            // And one of those whose turn has come after ten minutes keeps the others from it for as long as its turn lasts; so does one that a session put first. What a person put first does for good.
            let isTurn = isTurn(t, now: now)
            guard t.rank < 0 && (isTurn || t.lineOnly != true) || (isGuest || isTurn || holdsTheLine(afterMs: now - front, isOvertaken: isOvertaken)) && !leavesRoom(me, for: t, since: front, among: tickets, machine: machine, limits: own, now: now) else { return false }
            return drainingHelps(t, among: tickets, machine: machine, limits: own, now: now)
        }
        return (kept ? .behind(ahead.count) : fits(me), ready)
    }
    static let overdueMs = 15_000.0

    /// Is there room for it next to what runs, whatever its place in the line?
    static func fits(_ me: Ticket, among others: [Ticket], machine: MachineState, policy: QueuePolicy, mode: QueuePolicy.Mode, limits: QueueLimits, now: Double) -> WaitReason? {
        let everything = running(others), running = everything.filter { !$0.isResident(now: now) }
        let rivals = rivals(everything, of: me, limits), onlyRoom = needsOnlyRoom(me, limits)
        if let solo = rivals.first(where: { $0.alone && !$0.isResident(now: now) }) { return .soloRunning(solo.name) }
        if me.alone, !running.isEmpty { return .wantsSolo(running.count) }
        if let paused = rivals.first(where: { $0.isFrozen && !$0.isAsleep(now: now) }) { return .pausedFirst(paused.name) }

        let held = running.reduce(0) { $0 + $1.reservedGb(now: now) }
        let budget = limits.budgetPct / 100 * machine.totalGb
        if !onlyRoom, !running.isEmpty, held + me.ram > budget { return .budget(held: held, asked: me.ram, budget: budget, busy: mode == .busy) }
        if let disk = machine.diskFreeGb, disk < policy.minDiskGb { return .disk(free: disk, needed: policy.minDiskGb) }
        // What a person wants now goes in all the same: they may know that it needs no network.
        if me.rank >= 0 || me.lineOnly == true, let p = machine.ports, p.holdsBack(now: now) { return .ports(taken: p.taken, of: p.of, by: p.by) }
        if let p = machine.pressure, p >= 4 || p > 1 && machine.freePct == nil { return .pressure }
        guard let free = machine.freePct else { return running.isEmpty ? nil : .unmeasured }
        if roomGb(rivals, totalGb: machine.totalGb, freePct: free, limits: limits, now: now) < me.ram {
            return .room(asked: me.ram, free: free / 100 * machine.totalGb, kept: limits.keepFreePct / 100 * machine.totalGb, claimed: claimedGb(rivals, now: now))
        }
        guard needsCPU(me, limits, among: others, now: now) else { return nil }
        let calm = calmWithCompany(everything, now: now)
        // Whoever has only just got in has not begun to work yet: without that, four would get in one after the other before the CPU shows the first.
        if let calm, now - calm.latest < calmSettleMs { return .calm(calm.name, idle: nil, needed: policy.cpuIdlePct) }
        guard let idle = machine.cpuIdlePct else { return nil }
        // Next to what has been running for long nothing gives the CPU back soon. Whoever is first in line waits three minutes in all for a better moment, not for ever. Next to a test of
        // a screen that goes for one more, not for a third.
        let isCrowded = everything.contains(where: \.needsCalm) && everything.filter { $0.quiet != true && ($0.needsCalm || !$0.isStray) }.count > 2
        let isInVain = me.front != nil && now - me.at >= passMs && !isCrowded && !everything.contains { $0.endsSoon(now: now) }
        if hasCompany(everything, now: now), idle < limits.cpuIdlePct ?? policy.cpuIdlePct, !isInVain { return .cpu(idle: idle) }
        if let calm, idle < policy.cpuIdlePct { return .calm(calm.name, idle: idle, needed: policy.cpuIdlePct) }
        return nil
    }
    static let calmSettleMs = 6000.0

    /// Does anything run that would have less of the CPU with one more? A session of tests that has been open for an hour as well.
    private static func hasCompany(_ running: [Ticket], now: Double) -> Bool { running.contains { !$0.isResident(now: now) || $0.needsCalm } }

    /// The one that needs the machine to be calm and has another command next to it already, and when the latest of those got in. The first one always gets in: a session of tests can be
    /// open for hours, and the line must not stand still for that. It goes on when that one ends, or has been there for so long that nobody would wait for it.
    private static func calmWithCompany(_ running: [Ticket], now: Double) -> (name: String, latest: Double)? {
        guard let calm = running.first(where: \.needsCalm) else { return nil }
        return running.filter { !$0.needsCalm && $0.endsSoon(now: now) }.map { $0.since ?? 0 }.max().map { (calm.name, $0) }
    }

    /// Over how long the CPU has to be measured before one more gets in; `nil` = it does not matter, nothing runs that would have less of it. Half a second says little:
    /// on a machine that was 18 % idle, four out of ten of those read 25 or more. Where calm is needed that is not good enough.
    static func cpuLookMs(for t: Ticket, _ limits: QueueLimits, among tickets: [Ticket], now: Double) -> Double? {
        let running = Self.running(tickets)
        guard needsCPU(t, limits, among: tickets, now: now) else { return nil }
        return calmWithCompany(running, now: now) != nil ? 3000 : hasCompany(running, now: now) ? 500 : nil
    }

    /// Who gives way when the machine runs short, in that order: the lowest rank; of one rank those that use more than they said, then whoever came in last; and after all
    /// of them, in the same order, the commands that hold something open elsewhere. Every guard computes the same line. Small ones are not in it, nothing would come back;
    /// a paused one is, it was big.
    public static func givingWay(_ tickets: [Ticket], worthGb: Double = JobGuard.worthStoppingGb) -> [Ticket] {
        func key(_ t: Ticket) -> (Int, Int, Int, Double, Double) { (t.firm == true ? 0 : 1, t.rank, t.over == true ? 1 : 0, t.since ?? 0, Double(t.id)) }
        return running(tickets).filter { $0.isFrozen || JobGuard.isWorthIt($0.used ?? $0.ram, over: $0.over == true, worthGb: worthGb) }.sorted { key($0) > key($1) }
    }
}

/// Numbers in the queue's messages.
public enum QueueText {
    /// A rounded number for a message. Never traps: a measurement may be NaN or infinite.
    public static func whole(_ v: Double) -> Int { v.isFinite ? Int(min(max(v, -1e9), 1e9).rounded()) : 0 }

    public static func gb(_ v: Double, _ lang: Lang) -> String {
        let s = String(format: "%.1f", v)
        return (lang == .vi ? s.replacingOccurrences(of: ".", with: ",") : s) + " GB"
    }

    /// `42s` · `3p05s` / `3m05s` · `2g10p` / `2h10m`.
    public static func span(ms: Double, _ lang: Lang) -> String {
        guard ms.isFinite, ms > 0 else { return "0s" }
        let s = Int(min(ms / 1000, 1e9).rounded())
        let (h, m) = lang == .vi ? ("g", "p") : ("h", "m")
        if s < 60 { return "\(s)s" }
        if s < 3600 { return "\(s / 60)\(m)" + String(format: "%02ds", s % 60) }
        return "\(s / 3600)\(h)" + String(format: "%02d", s % 3600 / 60) + m
    }
}

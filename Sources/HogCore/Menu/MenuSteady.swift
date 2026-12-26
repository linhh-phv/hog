import Foundation

// What keeps the menu still under the pointer: in which order its lines stand, and when a button rests because something just moved. All of it changes by itself every second,
// also in the moment of a click, so these are rules and not a matter of layout. Pure: whoever draws the menu says what happened and when.

/// The order of the lines of "Đang chạy". Their numbers change with every scan and the order with them, and a list that sorts itself cannot be read: it is sorted when the menu
/// opens, when a column head or "Quét lại" is pressed, once more when the scan that this started is back, and never in between.
public struct UsageOrder: Sendable, Equatable {
    public private(set) var ids: [String] = []
    private var isDue = false

    public init() {}

    /// The menu was opened, or a person asked for new numbers. Those on show are old until the scan is back: sorted by them now, whatever became heavy since stands at the end.
    public mutating func sortWithTheNextScan() { isDue = true }

    public mutating func sort(_ usage: MenuUsage?, by column: MenuUsage.Sort) { ids = usage?.sorted(by: column).map(\.id) ?? [] }

    /// A scan is back.
    public mutating func scanned(_ usage: MenuUsage, by column: MenuUsage.Sort) {
        guard isDue || ids.isEmpty else { return }
        isDue = false
        sort(usage, by: column)
    }

    /// The lines in that order; one that came later stands after them.
    public func rows(_ usage: MenuUsage, by column: MenuUsage.Sort) -> [MenuUsage.Row] {
        let place = Dictionary(ids.enumerated().map { ($1, $0) }, uniquingKeysWith: { a, _ in a })
        let known = usage.rows.filter { place[$0.id] != nil }.sorted { (place[$0.id] ?? 0) < (place[$1.id] ?? 0) }
        return known + usage.sorted(by: column).filter { place[$0.id] == nil }
    }
}

/// What stands where in the scrolled part of the menu, without its numbers: two of these differ when a line came, went, changed its place or its height.
public struct MenuLayout: Sendable, Equatable {
    /// What the person opened, and the column the list is sorted by. When this changes, things move because somebody wanted them to. `allJobs`: "Xem N job nữa" was pressed.
    public struct Chosen: Sendable, Equatable {
        public var meter: String?, usage: String?, clean: String?, job: Int32?, allJobs: Bool, sort: MenuUsage.Sort
        public init(meter: String? = nil, usage: String? = nil, clean: String? = nil, job: Int32? = nil, allJobs: Bool = false, sort: MenuUsage.Sort = .ram) {
            self.meter = meter; self.usage = usage; self.clean = clean; self.job = job; self.allJobs = allJobs; self.sort = sort
        }
    }

    /// The lines of a part, and what the opened one of them shows.
    struct Part: Sendable, Equatable { var lines: [String] = [], detail: [String] = [] }

    var chosen: Chosen
    var above = Part(), queue = Part(), clean = Part()

    /// `top`: the lines of "Đang chạy" on the page, in their order; `shown`: how many places it has, which are kept while there is no scan yet.
    public init(_ m: MenuModel, chosen: Chosen, top: [MenuUsage.Row], shown: Int = 5) {
        self.chosen = chosen
        above.lines = ["\(m.usage == nil ? shown : top.count)"]
        above.detail = (chosen.meter.map { m.meters.points($0) } ?? []).map(Self.shape)
        if let row = top.first(where: { $0.id == chosen.usage }) { above.detail += [row.id, row.summary.isEmpty ? "" : "summary", "\(row.brief(MenuUsage.briefLines, by: chosen.sort, .en).count)", row.advice.map(Self.shape) ?? "", row.cleanupId ?? ""] }

        let q = m.queue, waiting = q.listed(all: chosen.allJobs, opened: chosen.job)
        queue.lines = [q.trouble.map(Self.shape) ?? "", q.isEmpty ? Self.shape(q.emptyText ?? "") : ""]
        for (name, jobs) in [("running", q.running), ("paused", q.paused), ("waiting", waiting.shown)] where !jobs.isEmpty {
            queue.lines.append(name)
            if name == "waiting" { queue.lines.append(q.commonReason.map(Self.shape) ?? "") }
            queue.lines += jobs.map(Self.line)
        }
        // How many are not listed is a number like any other: only the line that says it takes a place.
        queue.lines.append(waiting.more > 0 ? "more" : "")
        if let job = (q.paused + q.running + q.waiting).first(where: { $0.id == chosen.job }) {
            queue.detail = ["\(job.id)", "\([job.note, job.folder].compactMap { $0 }.count + (job.rootPid == nil ? 0 : 1))"] + job.explain.map(Self.shape) + job.notes.map(Self.shape) + job.buttons.map { "\($0.ask)" }
        }

        clean.lines = [m.isPending ? "pending" : ""] + m.cleanups.map(\.id) + m.notices.map(\.id)
        if let c = m.cleanups.first(where: { $0.id == chosen.clean }) { clean.detail = [c.id, Self.shape(c.what), Self.shape(c.loses), "\(c.pids.count)"] }
        if let n = m.notices.first(where: { $0.id == chosen.clean }) { clean.detail = [n.id] }
    }

    /// Did something of the queue, or above it, move by itself?
    func movesQueue(since old: MenuLayout) -> Bool { moves(\.above, old) || moves(\.queue, old) }
    func movesClean(since old: MenuLayout) -> Bool { movesQueue(since: old) || moves(\.clean, old) }

    private func moves(_ part: KeyPath<MenuLayout, Part>, _ old: MenuLayout) -> Bool {
        self[keyPath: part].lines != old[keyPath: part].lines || chosen == old.chosen && self[keyPath: part].detail != old[keyPath: part].detail
    }

    /// A job's line and the card under it, with what stands where its button is.
    private static func line(_ job: MenuQueue.Job) -> String {
        let slot = switch job.slot {
        case .button(let b)?: "\(b.ask)"
        case .short(let s)?: "short " + (s.fix.map { shape($0.text.plain) } ?? s.holder.map(shape) ?? "")
        case .starting?, .held?, nil: ""
        }
        return "\(job.id) \(slot)"
    }

    private static func shape(_ p: MenuPoint) -> String { shape((p.lead ?? "") + " " + p.text) }

    /// A sentence without its numbers: as they change it stays as long as it was, near enough.
    static func shape(_ text: String) -> String {
        text.split(separator: " ").filter { word in !word.contains(where: \.isNumber) && !["GB", "MB", "KB", "%"].contains(word.trimmingCharacters(in: .punctuationCharacters)) }.joined(separator: " ")
    }
}

extension MenuMeters {
    /// The explanation of one of the three numbers: "ram", "cpu", "swap".
    public func points(_ meter: String) -> [MenuPoint] { switch meter { case "ram": ram.points; case "cpu": cpu.points; case "swap": swap.points; default: [] } }
}

/// When the buttons of a part rest. A click on its way was meant for what stood there before, and several of these buttons do what they say at once. `QueueLocks` holds the buttons
/// of a job that itself changed; this holds a whole part when something moved in it or above it, and "Tắt" while what it goes by is old.
public struct MenuLocks: Sendable, Equatable {
    public static let holdS = 1.0
    private var layout: MenuLayout?
    private var queueMoved: Date?, cleanMoved: Date?, scanned: Date?
    private var isScanning = false

    public init() {}

    /// The menu opens: what it looked like the last time holds nothing.
    public mutating func open() { (layout, queueMoved, cleanMoved) = (nil, nil, nil) }

    public mutating func add(_ new: MenuLayout, at now: Date) {
        if let old = layout, new != old {
            if new.movesQueue(since: old) { queueMoved = now }
            if new.movesClean(since: old) { cleanMoved = now }
        }
        layout = new
    }

    /// A scan began or came back. From the one to a moment after the other nothing is stopped: "0 client" is of the scan before, maybe hours old.
    public mutating func scanning(_ on: Bool, at now: Date) {
        if isScanning, !on { scanned = now }
        isScanning = on
    }

    public func holdsQueue(at now: Date) -> Bool { Self.holds(queueMoved, now) }
    public func holdsClean(at now: Date) -> Bool { isScanning || Self.holds(scanned, now) || Self.holds(cleanMoved, now) }

    /// A clock that was set back holds nothing for long.
    private static func holds(_ since: Date?, _ now: Date) -> Bool { since.map { (0..<holdS).contains(now.timeIntervalSince($0)) } ?? false }
}

/// The reason above the waiting jobs, kept for a moment. What is left to give moves around nothing, the CPU around its limit: a frame that comes and goes with that pushes every
/// job under it up and down. It is there or not at once when the menu opens, and after that only once the answer has lasted.
public struct SteadyReason: Sendable, Equatable {
    private var flag: SteadyFlag?
    private var last: MenuPoint?

    public init() {}

    public mutating func add(_ reason: MenuPoint?, at now: Date) -> MenuPoint? {
        if let reason { last = reason }
        guard var flag else { self.flag = SteadyFlag(reason != nil); return reason }
        flag.add(reason != nil, at: now)
        self.flag = flag
        return flag.value ? last : nil
    }
}

/// Which scan the menu goes by. macOS may hold on to one question about a process for minutes while it swaps, and nothing gets that thread back. After a while another scan may begin;
/// what the late one brings then is dropped. Every scan that hangs keeps its thread, so there are never more than a few.
public struct ScanTurns: Sendable, Equatable {
    /// A scan takes two seconds, on a choked machine ten.
    public static let patienceS = 30.0
    public static let most = 3
    /// Those that are not back, by number, with when they began.
    private var out: [Int: Date] = [:]
    private var newest = 0

    public init() {}

    /// The scan that counts is not back, and there was time for it.
    public func isLate(at now: Date) -> Bool { out[newest].map { abs(now.timeIntervalSince($0)) >= Self.patienceS } ?? false }
    public func canBegin(at now: Date) -> Bool { out.count < Self.most && (out[newest] == nil || isLate(at: now)) }

    /// The number of a new scan, or `nil` when none may begin now.
    public mutating func begin(at now: Date) -> Int? {
        guard canBegin(at: now) else { return nil }
        newest += 1
        out[newest] = now
        return newest
    }

    /// It is back. Does it count?
    public mutating func end(_ scan: Int) -> Bool {
        out[scan] = nil
        return scan == newest
    }
}

import Foundation

/// Everything the menu draws, in the order it draws it (docs/design): one phrase about the machine, three numbers, what runs, the queue, and what is worth stopping.
/// Pure: `Overview` and `QueueOverview` in, words and numbers out. It is made again every second while the menu is open, so nothing in here lists processes or reads a file.
/// `Codable` so that a scene can be kept in a file and drawn again as it was (`load`).
public struct MenuModel: Sendable, Equatable, Codable {
    public var status: MenuStatus
    public var meters: MenuMeters
    /// `nil`: no scan has come back yet (a choked machine may take a minute). The queue is drawn anyway; `cleanups` and `notices` are empty then and say nothing.
    public var usage: MenuUsage?
    public var queue: MenuQueue
    public var cleanups: [MenuCleanup]
    /// What uses a lot and cannot be stopped, with what does help (Spotlight).
    public var notices: [MenuNotice]
    /// What those of `cleanups` hold together that hog can stop: the number in the line at the top. Without those that hog is not sure about.
    public var reclaimableBytes: Int64?
    /// The same for those that only the person can close (a Claude session). Said apart: hog does not stop them.
    public var closableBytes: Int64?
    public var processCount: Int?
    /// hog's own footprint, for the settings page.
    public var selfBytes: Int64?
    public var takenAt: Date

    public var isPending: Bool { usage == nil }

    public init(status: MenuStatus, meters: MenuMeters, usage: MenuUsage?, queue: MenuQueue, cleanups: [MenuCleanup] = [], notices: [MenuNotice] = [], reclaimableBytes: Int64? = nil,
                closableBytes: Int64? = nil, processCount: Int? = nil, selfBytes: Int64? = nil, takenAt: Date) {
        self.status = status; self.meters = meters; self.usage = usage; self.queue = queue; self.cleanups = cleanups; self.notices = notices
        self.reclaimableBytes = reclaimableBytes; self.closableBytes = closableBytes; self.processCount = processCount; self.selfBytes = selfBytes; self.takenAt = takenAt
    }

    // MARK: a scene in a file

    /// Times are seconds since 1970.
    public func json() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .secondsSince1970
        return try encoder.encode(self)
    }

    /// `now`: every time in it is moved so that the scene was taken at that moment. A job that had waited for eight minutes has then waited for eight minutes again.
    public static func load(_ data: Data, at now: Date? = nil) throws -> MenuModel {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        let model = try decoder.decode(MenuModel.self, from: data)
        return now.map(model.moved) ?? model
    }

    public func moved(to now: Date) -> MenuModel {
        let by = now.timeIntervalSince(takenAt)
        var m = self
        m.takenAt = now
        m.queue.offUntil = queue.offUntil?.addingTimeInterval(by)
        func moved(_ jobs: [MenuQueue.Job]) -> [MenuQueue.Job] { jobs.map { var j = $0; j.since = j.since.addingTimeInterval(by); return j } }
        m.queue.running = moved(queue.running); m.queue.paused = moved(queue.paused); m.queue.waiting = moved(queue.waiting)
        return m
    }
}

/// A sentence with the words that carry it set apart: the menu draws `lead` in bold.
public struct MenuPoint: Sendable, Equatable, Codable {
    public var lead: String?
    public var text: String
    public init(_ lead: String? = nil, _ text: String) { self.lead = lead; self.text = text }
}

/// A piece of a sentence. Where a number or a name has to stand out inside one, the sentence comes as pieces and the menu draws the `bold` ones in bold.
public struct MenuRun: Sendable, Equatable, Codable {
    public var text: String
    public var bold: Bool
    public init(_ text: String, bold: Bool = false) { self.text = text; self.bold = bold }
}

extension Array where Element == MenuRun {
    /// The sentence without its emphasis.
    public var plain: String { map(\.text).joined() }
}

/// One more question before something is stopped: what is lost, what is not, and how to get it back.
public struct MenuSheet: Sendable, Equatable, Codable {
    public var title: String
    public var points: [MenuPoint]
    /// A command to copy, on a line of its own under them.
    public var command: String?
    public var confirm: String
    public init(title: String, points: [MenuPoint], command: String? = nil, confirm: String) { self.title = title; self.points = points; self.command = command; self.confirm = confirm }
}

public struct MenuStatus: Sendable, Equatable, Codable {
    /// `working`: busy, and that is what the machine is for — nothing to do, so no warning colour. `act`: there is something worth doing.
    public enum Tone: String, Sendable, Codable { case ok, working, act, critical }
    public var tone: Tone
    public var title: String
    /// One line, never wrapped.
    public var detail: String
    /// The same in fewer words, where the line is too short for `detail`: what to stop is worth more than how much it holds. `nil`: there is nothing to leave out.
    public var brief: String?
    public init(tone: Tone, title: String, detail: String, brief: String? = nil) { self.tone = tone; self.title = title; self.detail = detail; self.brief = brief }
}

public struct MenuMeters: Sendable, Equatable, Codable {
    public enum Level: String, Sendable, Codable { case ok, mid, warn, critical }

    /// How one of the three numbers is drawn, and what it means when somebody presses it.
    public struct Meter: Sendable, Equatable, Codable {
        public var level: Level
        /// "bận", "ít": `nil` where the number says it all.
        public var word: String?
        /// 0…1 of the small bar; `nil` = not measured, no bar.
        public var fill: Double?
        public var points: [MenuPoint]
        public init(level: Level = .ok, word: String? = nil, fill: Double? = nil, points: [MenuPoint] = []) { self.level = level; self.word = word; self.fill = fill; self.points = points }
    }

    public var totalGb: Double
    /// What the queue decides on: `MachineState.freePct` of the whole. `nil` = not measured, drawn as "–".
    public var availableGb: Double?
    /// Kept back from the first in line, what running jobs asked for and have not taken yet, and what is left to give: read at the same moment, and the first minus the
    /// other two is the third as they are shown.
    public var keptGb: Double?
    public var claimedGb: Double?
    public var roomGb: Double?
    /// Below this hog pauses jobs (`QueueLimits.brakePct`).
    public var safeFloorGb: Double
    /// What Activity Monitor calls Memory Used; only in the explanation.
    public var memoryUsedBytes: Int64?
    public var pressure: Pressure?
    /// Share of all cores, 0…100.
    public var cpuBusyPct: Double?
    public var swapBytes: Int64?
    public var ram: Meter, cpu: Meter, swap: Meter

    public init(totalGb: Double, availableGb: Double? = nil, keptGb: Double? = nil, claimedGb: Double? = nil, roomGb: Double? = nil, safeFloorGb: Double, memoryUsedBytes: Int64? = nil,
                pressure: Pressure? = nil, cpuBusyPct: Double? = nil, swapBytes: Int64? = nil, ram: Meter = .init(), cpu: Meter = .init(), swap: Meter = .init()) {
        self.totalGb = totalGb; self.availableGb = availableGb; self.keptGb = keptGb; self.claimedGb = claimedGb; self.roomGb = roomGb; self.safeFloorGb = safeFloorGb
        self.memoryUsedBytes = memoryUsedBytes; self.pressure = pressure; self.cpuBusyPct = cpuBusyPct; self.swapBytes = swapBytes; self.ram = ram; self.cpu = cpu; self.swap = swap
    }

    /// Below 1 GB is what a machine at work always has; from 4 GB on apps come back slowly.
    public static func swapLevel(_ bytes: Int64) -> Level { bytes >= 4 << 30 ? .critical : bytes >= 1 << 30 ? .mid : .ok }
    /// From here on the CPU reads "busy".
    public static let busyCPUPct = 70.0
}

public struct MenuUsage: Sendable, Equatable, Codable {
    public enum Sort: String, Sendable, Codable { case ram, cpu }
    public enum Flag: String, Sendable, Codable { case cleanable, ramHigh, cpuHigh }

    /// One thing inside a row.
    public struct Line: Sendable, Equatable, Codable, Identifiable {
        public var id: String
        public var name: String
        public var bytes: Int64?
        public var cpuPct: Double?
        public var pids: [Int32]
        /// What the page of one process shows. Not kept in a file.
        public var entry: Overview.Entry? = nil

        enum CodingKeys: String, CodingKey { case id, name, bytes, cpuPct, pids }
        public init(id: String, name: String, bytes: Int64?, cpuPct: Double?, pids: [Int32] = [], entry: Overview.Entry? = nil) {
            self.id = id; self.name = name; self.bytes = bytes; self.cpuPct = cpuPct; self.pids = pids; self.entry = entry
        }
    }

    public struct Row: Sendable, Equatable, Codable, Identifiable {
        /// `sessions`: all Claude sessions as one line. `tool`: something on its own that is worth stopping. `other`: small apps together.
        public enum Kind: String, Sendable, Codable { case project, app, sessions, tool, other, system, unassigned }
        public var id: String
        public var kind: Kind
        public var name: String
        /// `nil` is drawn as "–", never as 0.
        public var bytes: Int64?
        /// Share of the whole machine. All rows, `system` and `unassigned` add up to `MenuMeters.cpuBusyPct`.
        public var cpuPct: Double?
        public var flag: Flag?
        /// Under the name once the row is open: "2 cửa sổ · 15 process".
        public var summary: String
        public var lines: [Line]
        /// What to make of it, or what would bring it down.
        public var advice: MenuPoint?
        /// The line of `MenuModel.cleanups` that stops this row: it gets a "Tắt" button.
        public var cleanupId: String?
        /// An app's bundle, for its icon.
        public var appPath: String?
        /// What a pointer resting on it is told: the two rows that cannot be opened.
        public var hint: String?
        /// Whose it is, where the name does not say so.
        public var project: String?

        /// The first `n` lines by the column the list is sorted by, any other that is not small, and the rest as one: a project had 27, most of them next to nothing, and they pushed the queue out of
        /// sight. The page of all processes has every one.
        public func brief(_ n: Int, by sort: Sort, _ lang: Lang) -> [Line] {
            let order = sort == .ram ? lines : lines.sorted { ($0.cpuPct ?? 0, $0.bytes ?? 0, $1.id) > ($1.cpuPct ?? 0, $1.bytes ?? 0, $0.id) }
            let small = order.dropFirst(n).filter { !MenuUsage.isBig($0) }
            guard small.count > 1 else { return order }
            let told = Set(small.map(\.id)), bytes = small.compactMap(\.bytes), cpu = small.compactMap(\.cpuPct)
            return order.filter { !told.contains($0.id) } + [Line(id: "rest", name: MenuText.others(small.reduce(0) { $0 + max(1, $1.pids.count) }, lang), bytes: bytes.isEmpty ? nil : bytes.reduce(0, +),
                                                                  cpuPct: cpu.isEmpty ? nil : cpu.reduce(0, +))]
        }

        public init(id: String, kind: Kind, name: String, bytes: Int64?, cpuPct: Double?, flag: Flag? = nil, summary: String = "", lines: [Line] = [], advice: MenuPoint? = nil,
                    cleanupId: String? = nil, appPath: String? = nil, hint: String? = nil, project: String? = nil) {
            self.project = project
            self.id = id; self.kind = kind; self.name = name; self.bytes = bytes; self.cpuPct = cpuPct; self.flag = flag; self.summary = summary; self.lines = lines
            self.advice = advice; self.cleanupId = cleanupId; self.appPath = appPath; self.hint = hint
        }
    }

    /// Every group, biggest first. The menu shows the first five by the column it sorts on and keeps that order while it is open.
    public var rows: [Row]
    /// macOS's own programs, and what belongs to nobody: always below the others, whatever they use. `nil` = there is nothing to say.
    public var system: Row?
    public var unassigned: Row?

    public init(rows: [Row], system: Row? = nil, unassigned: Row? = nil) { self.rows = rows; self.system = system; self.unassigned = unassigned }

    /// Small apps together stay last, whatever they add up to: no one of them is worth a place among the first.
    public func sorted(by sort: Sort) -> [Row] {
        rows.sorted { a, b in
            if (a.kind == .other) != (b.kind == .other) { return b.kind == .other }
            let (ra, rb) = (a.bytes ?? 0, b.bytes ?? 0), (ca, cb) = (a.cpuPct ?? 0, b.cpuPct ?? 0)
            return sort == .cpu && ca != cb ? ca > cb : ra != rb ? ra > rb : a.id < b.id
        }
    }

    /// The line that stands for a thing of "Nên tắt": it leads to the page of that process. `nil`: it is no process (a container), or gone by now.
    public func place(of c: MenuCleanup) -> (row: String, line: String)? {
        for row in rows { if let line = row.lines.first(where: { $0.entry?.itemId == c.id || !Set($0.pids).isDisjoint(with: c.pids) }) { return (row.id, line.id) } }
        return nil
    }

    /// The line a page was opened for. Its id says how it is stopped, and the row what it belongs to: both may be others after the next scan, while somebody reads the page, and the old id may stand for
    /// another process of that name. So first by what the scan calls the process itself (`Overview.Entry.itemId`: its number and when it began). `nil`: gone.
    public func line(_ id: String, in row: String, item: String? = nil) -> (row: Row, entry: Overview.Entry)? {
        let all = rows + [system].compactMap { $0 }
        if let item { for r in all { if let e = r.lines.first(where: { $0.entry?.itemId == item })?.entry { return (r, e) } } }
        guard let r = all.first(where: { $0.id == row }), let e = r.lines.first(where: { $0.id == id })?.entry else { return nil }
        return (r, e)
    }

    public struct Rest: Sendable, Equatable { public var count: Int, bytes: Int64, cpuPct: Double }

    /// What the rows after the first `n` use together: "5 nhóm khác · 2,1 GB · 3 %".
    public func rest(after n: Int, by sort: Sort) -> Rest {
        let rest = sorted(by: sort).dropFirst(n)
        return Rest(count: rest.count, bytes: rest.reduce(0) { $0 + ($1.bytes ?? 0) }, cpuPct: rest.reduce(0) { $0 + ($1.cpuPct ?? 0) })
    }

    /// All rows added up: the number in the CPU tile.
    public var cpuPct: Double { (rows + [system, unassigned].compactMap { $0 }).reduce(0) { $0 + ($1.cpuPct ?? 0) } }
}

/// Who called a job: the person at the machine, or a session that works on its own (`QueuePolicy.unattended`).
public enum JobOwner: String, Sendable, Codable { case you, unattended }

public struct MenuQueue: Sendable, Equatable, Codable {
    /// A job that somebody waits for and that is short of memory: how much, and what would give it.
    public struct Short: Sendable, Equatable, Codable {
        /// As they are shown: `askedGb` minus `roomGb` is `shortGb`.
        public var shortGb: Double, roomGb: Double, askedGb: Double
        /// "Có **900 MB** / cần **1,5 GB** · đủ là tự chạy."
        public var text: [MenuRun]
        public var fix: Fix?
        /// Without anything to stop: who holds the memory, and that it comes back.
        public var holder: MenuPoint?
        public init(shortGb: Double, roomGb: Double, askedGb: Double, text: [MenuRun], fix: Fix? = nil, holder: MenuPoint? = nil) {
            self.shortGb = shortGb; self.roomGb = roomGb; self.askedGb = askedGb; self.text = text; self.fix = fix; self.holder = holder
        }
    }

    /// One thing to stop that helps a job that is short.
    public struct Fix: Sendable, Equatable, Codable {
        public var cleanupId: String
        /// "Tắt **watchman** là đủ (thêm chừng 0,8 GB)."
        public var text: [MenuRun]
        public var isEnough: Bool
        public init(cleanupId: String, text: [MenuRun], isEnough: Bool) { self.cleanupId = cleanupId; self.text = text; self.isEnough = isEnough }
    }

    /// What stands at the right end of a job's line. One of them at a time, so nothing is ever offered that does nothing.
    public enum Slot: Sendable, Equatable, Codable {
        /// There is room for it: it is getting in.
        case starting
        /// Somebody waits for it, and memory is all it waits for.
        case short(Short)
        /// Somebody waits for it, and it waits for something a number does not say; the words do.
        case held(String)
        case button(QueueButton)
    }

    public struct Job: Sendable, Equatable, Codable, Identifiable {
        public var id: Int32
        /// "Jest · web-app".
        public var title: String
        /// "Jest", "swift test"; `nil` = hog does not know the tool, the title is the command cut short.
        public var tool: String?
        public var project: String?
        /// What the caller said it is for.
        public var note: String?
        /// `nil`: no session works on its own here, or another tool wrote the ticket and did not say: no "Của bạn" label.
        public var owner: JobOwner?
        public var state: QueueOverview.Command.State
        public var askedGb: Double
        public var usedGb: Double?
        /// When it started; when it was asked for while it waits.
        public var since: Date
        /// Why it waits.
        public var wait: WaitReason?
        /// A person pressed "run".
        public var isWanted: Bool
        /// "vượt hạn mức 8 GB": instead of the waiting time under the title.
        public var overLimit: String?
        /// `nil` for a job that runs: its numbers stand there.
        public var slot: Slot?
        /// Under the opened line: stop it, or take it out of the line.
        public var buttons: [QueueButton]
        public var command: String
        public var folder: String?
        public var rootPid: Int32?
        /// The opened line: how it is doing, or the sum that keeps it waiting.
        public var explain: [MenuPoint]
        /// And below that, one sentence each: which rules apply to it, and why it stands where it does.
        public var notes: [String]
        /// The question before it is stopped; `nil` while it waits, when nothing is lost.
        public var stop: MenuSheet?
        /// It waits until nobody is at the machine: listed after all others that wait, without a number, and its button puts it first ("Chạy trước") whatever its place.
        public var untilAway = false
        /// hog is stopping it: "Đang dừng…" stands where its numbers were, and there is nothing left to press.
        public var isLeaving = false
        /// The first in line, while memory is what it waits for: the line at the top says what would help, also where a button stands at the end of its own.
        public var shortOf: Short?

        public init(id: Int32, title: String, tool: String? = nil, project: String? = nil, note: String? = nil, owner: JobOwner? = nil, state: QueueOverview.Command.State, askedGb: Double,
                    usedGb: Double? = nil, since: Date, wait: WaitReason? = nil, isWanted: Bool = false, overLimit: String? = nil, slot: Slot? = nil, buttons: [QueueButton] = [],
                    command: String, folder: String? = nil, rootPid: Int32? = nil, explain: [MenuPoint] = [], notes: [String] = [], stop: MenuSheet? = nil) {
            self.id = id; self.title = title; self.tool = tool; self.project = project; self.note = note; self.owner = owner; self.state = state; self.askedGb = askedGb
            self.usedGb = usedGb; self.since = since; self.wait = wait; self.isWanted = isWanted; self.overLimit = overLimit; self.slot = slot; self.buttons = buttons
            self.command = command; self.folder = folder; self.rootPid = rootPid; self.explain = explain; self.notes = notes; self.stop = stop
        }
    }

    /// How many of the jobs are the person's own: the line at the top speaks of those first.
    public struct Yours: Sendable, Equatable, Codable {
        public var running: Int, paused: Int, waiting: Int
        public init(running: Int, paused: Int = 0, waiting: Int) { self.running = running; self.paused = paused; self.waiting = waiting }
    }

    public var running: [Job], paused: [Job], waiting: [Job]
    /// "3 đang chạy · 7 chờ", "trống", "đang tắt".
    public var summary: String
    /// `nil`: no session works on its own here, so nothing is anybody's in particular.
    public var yours: Yours?
    /// Instead of a list when nothing is queued.
    public var emptyText: String?
    /// What the paused jobs hold; `nil` = not measured.
    public var pausedHeldGb: Double?
    /// What the first in line could get now, next to "Đang chờ".
    public var roomGb: Double?
    /// Why the first in line waits, where that goes for all of them.
    public var commonReason: MenuPoint?
    /// Coordination is switched off until then.
    public var offUntil: Date?
    /// The list may not be what the queue is right now, or part of hog is missing (`QueueTrouble`).
    public var trouble: MenuPoint?

    public init(running: [Job] = [], paused: [Job] = [], waiting: [Job] = [], summary: String, yours: Yours? = nil, emptyText: String? = nil, pausedHeldGb: Double? = nil, roomGb: Double? = nil,
                commonReason: MenuPoint? = nil, offUntil: Date? = nil) {
        self.running = running; self.paused = paused; self.waiting = waiting; self.summary = summary; self.yours = yours; self.emptyText = emptyText
        self.pausedHeldGb = pausedHeldGb; self.roomGb = roomGb; self.commonReason = commonReason; self.offUntil = offUntil
    }

    public var isEmpty: Bool { running.isEmpty && paused.isEmpty && waiting.isEmpty }
    /// Those that wait for memory, the CPU or their turn: not the ones that wait until nobody is at the machine.
    public var inLine: [Job] { waiting.filter { !$0.untilAway } }

    /// So many of those that wait stand on the page before "Xem N job nữa".
    public static let briefWaiting = 3

    /// Those that wait, as the page lists them: a line of ten pushed everything under it off the screen. Until somebody asks for `all` of them it is the first few, and wherever they stand the person's own
    /// and the one that is `opened`. `more`: how many are not listed; never just one, whose own line takes no more room than the one that would say so.
    public func listed(all: Bool = false, opened: Int32? = nil) -> (shown: [Job], more: Int) {
        let shown = waiting.enumerated().filter { $0.offset < Self.briefWaiting || $0.element.owner == .you || $0.element.id == opened }.map(\.element), more = waiting.count - shown.count
        return all || more < 2 ? (waiting, 0) : (shown, more)
    }
}

public struct MenuCleanup: Sendable, Equatable, Codable, Identifiable {
    /// Why it is listed. `heavy`, `broken`: it is in use or failing, and worth a look all the same.
    public enum Tag: Sendable, Equatable, Codable { case orphan(count: Int), noClients, idle, heavy, broken }
    public var id: String
    /// What the stop planner knows them as (`Stopper.resolve`): several for small things listed as one.
    public var itemIds: [String]
    /// With its project, for a sentence.
    public var name: String
    /// On its line there is no room for that: only what it is, and the project begins the words under it. `nil` = the name.
    public var title: String?
    public var tag: Tag
    /// "0 client", "orphan ×2".
    public var tagText: String
    /// "design-kit :5173 · chạy 3 giờ", or what kind of thing it is where there is no project.
    public var detail: String
    public var project: String?
    /// What it holds, compressed and swapped out or not.
    public var bytes: Int64?
    /// How much more is available once it is gone, about (`MenuCleanup.gain`): less than it holds. `nil` = not known, and then nothing is promised.
    public var gainBytes: Int64?
    /// That as the menu writes it, the same everywhere: down to a tenth of a GB, so that nobody waits for more than there will be. 0: next to nothing.
    public var gainGb: Double? { gainBytes.map { (Double($0) / 1_073_741_824 * 10 + 1e-6).rounded(.down) / 10 } }
    public var pids: [Int32]
    public var what: MenuPoint
    /// "Tắt: không mất gì." or "Tắt thì mất: …".
    public var loses: MenuPoint
    /// One press is enough. The safety gates are asked all the same, and when one of them says no the question comes after all.
    public var losesNothing: Bool
    /// The question for everything else. For what only a person can close it says how, and `confirm` is empty.
    public var sheet: MenuSheet?
    /// hog cannot stop it: a Claude session, a window. Its button opens `sheet`, and nothing is stopped.
    public var manual: Bool
    /// Orphans too small to matter one by one. A setting hides them.
    public var isSmall: Bool
    /// hog has signs that nobody needs it, and cannot say so for sure: these words stand where the others have their button, and nothing on this page stops it. What it holds is not promised to anybody.
    public var unsure: String?

    public init(id: String, itemIds: [String]? = nil, name: String, title: String? = nil, tag: Tag, tagText: String, detail: String, bytes: Int64?, pids: [Int32], what: MenuPoint, loses: MenuPoint, losesNothing: Bool,
                sheet: MenuSheet? = nil, manual: Bool = false, isSmall: Bool = false, unsure: String? = nil, project: String? = nil, gainBytes: Int64? = nil) {
        (self.unsure, self.title, self.project, self.gainBytes) = (unsure, title, project, gainBytes)
        self.id = id; self.itemIds = itemIds ?? [id]; self.name = name; self.tag = tag; self.tagText = tagText; self.detail = detail; self.bytes = bytes; self.pids = pids; self.what = what
        self.loses = loses; self.losesNothing = losesNothing; self.sheet = sheet; self.manual = manual; self.isSmall = isSmall
    }

    /// One press is enough: it loses nothing, and every gate lets every part of it pass without a question. Otherwise the question comes first, with the gate's reason.
    public func stopsAtOnce(_ plans: [StopPlan]) -> Bool { losesNothing && !manual && unsure == nil && plans.count == itemIds.count && plans.allSatisfy { $0.blocked == nil && $0.askFirst == nil && $0.action != .manual } }
}

extension [MenuCleanup] {
    /// Those with something to press: hog is sure enough of them, and only they are counted.
    public var offered: [MenuCleanup] { filter { $0.unsure == nil } }
    /// Those that hog itself can stop.
    var stoppable: [MenuCleanup] { offered.filter { !$0.manual } }
    /// Those that only the person can close.
    var closable: [MenuCleanup] { offered.filter(\.manual) }
    /// What they hold together; `nil` = nothing measured.
    var heldBytes: Int64? { let all = compactMap(\.bytes); return all.isEmpty ? nil : all.reduce(0, +) }
}

public struct MenuNotice: Sendable, Equatable, Codable, Identifiable {
    public var id: String
    public var name: String
    /// "CPU cao".
    public var tagText: String
    /// "1,4 / 8 core".
    public var measure: String
    /// "đang index · tự xong".
    public var detail: String
    public var what: MenuPoint
    public var whyNot: MenuPoint
    public var tip: MenuPoint?
    /// The page of System Settings where `tip` is carried out.
    public var settingsURL: String?
    /// The programs it is about, by name: among what runs they get a line of their own.
    public var processes: [String]

    public init(id: String, name: String, tagText: String, measure: String, detail: String, what: MenuPoint, whyNot: MenuPoint, tip: MenuPoint? = nil, settingsURL: String? = nil, processes: [String] = []) {
        self.id = id; self.name = name; self.tagText = tagText; self.measure = measure; self.detail = detail; self.what = what; self.whyNot = whyNot; self.tip = tip; self.settingsURL = settingsURL
        self.processes = processes
    }
}

import Foundation

extension MenuRoom {
    /// The queue's own sum for a command. `shortOf`: it does wait for memory, and asks for this much. Where the rounded numbers would say that nothing is missing, a tenth less is
    /// shown to be available (as `WaitReason.text` does): whoever adds them up must not find room that is not there.
    public init(_ sum: QueueOverview.Sum, shortOf asked: Double? = nil) {
        self.init(availableGb: sum.freeGb, keptGb: sum.keptGb, claimedGb: sum.claimedGb, floorGb: sum.floorGb)
        if let asked, shortGb(asked: asked) <= 0 { availableGb = Self.shown(keptGb + claimedGb + Self.shown(asked) - 0.1) }
    }
}

extension WaitReason {
    /// Only for `.room`: what is missing and what could be given, in the numbers as they are shown. `floorGb`: below it nothing is given at all.
    public func room(floorGb: Double) -> MenuRoom? {
        guard case .room(let asked, let free, let kept, let claimed) = self else { return nil }
        return MenuRoom(.init(freeGb: free, keptGb: kept, claimedGb: claimed, floorGb: floorGb, usualKeptGb: kept, patientGb: 0, warnedGb: 0, ownOnly: false), shortOf: asked)
    }
    public func shortGb(floorGb: Double = 0) -> Double? {
        guard case .room(let asked, _, _, _) = self else { return nil }
        return room(floorGb: floorGb)?.shortGb(asked: asked)
    }
    public func roomGb(floorGb: Double = 0) -> Double? { room(floorGb: floorGb)?.roomGb }
}

/// What would help a job that is short of memory.
public enum MenuAdvice {
    /// Not worth a line: stopping it gives next to nothing back.
    static let leastBytes: Int64 = 100_000_000

    /// One thing to clean up that makes room for `asked`, the first of them in the order they are listed; when none does, the one that gives most, and that it is not enough. By what becomes available
    /// (`MenuCleanup.gainBytes`), never by what it holds: that is more, and the job would still wait after the press. Rounded down for the same reason.
    public static func fix(_ room: MenuRoom, asked: Double, cleanups: [MenuCleanup], _ lang: Lang) -> MenuQueue.Fix? {
        let short = room.shortGb(asked: asked), all = cleanups.stoppable.compactMap { c in c.gainBytes.map { (c, gb: (Double($0) / 1_073_741_824 * 10 + 1e-6).rounded(.down) / 10) } }.filter { $0.gb >= 0.1 }
        guard short > 0, let fit = all.first(where: { $0.gb >= short }) ?? all.max(by: { ($0.gb, $1.0.id) < ($1.gb, $0.0.id) }) else { return nil }
        return MenuQueue.Fix(cleanupId: fit.0.id, text: MenuText.fix(name: fit.0.name, gainGb: fit.gb, isEnough: fit.gb >= short, lang), isEnough: fit.gb >= short)
    }

    /// The card of a job somebody waits for: what is missing, and one thing to clean up, or who holds the most and gives it back when done.
    public static func card(_ room: MenuRoom, asked: Double, cleanups: [MenuCleanup], running: [MenuQueue.Job], _ lang: Lang) -> MenuQueue.Short {
        var card = MenuQueue.Short(shortGb: room.shortGb(asked: asked), roomGb: room.roomGb, askedGb: MenuRoom.shown(asked), text: MenuText.shortCard(room, asked: asked, lang))
        card.fix = fix(room, asked: asked, cleanups: cleanups, lang)
        if card.fix == nil, let holder = running.filter({ ($0.usedGb ?? 0) > 0 }).max(by: { ($0.usedGb ?? 0, $1.id) < ($1.usedGb ?? 0, $0.id) }), let used = holder.usedGb {
            card.holder = MenuText.holder(title: holder.title, usedGb: used, lang)
        }
        return card
    }
}

extension MenuQueue {
    /// The sum that the RAM tile and the line above the waiting jobs both show: the first in line's, or an ordinary job's when nobody waits. `nil` = free memory is not measured.
    public static func front(_ q: QueueOverview) -> MenuRoom? {
        guard let first = q.waiting.first(where: { !$0.untilAway }) else { return q.sum.map { MenuRoom($0) } }
        return first.sum.map { MenuRoom($0, shortOf: first.reason?.kind == "room" ? first.askedGb : nil) }
    }

    /// `sessions`: how many Claude sessions hog sees, and how many of them work on their own; `nil` = not known (no scan yet). `keeperDown`: the always-on part does not answer.
    public static func make(_ q: QueueOverview, cleanups: [MenuCleanup] = [], sessions: MenuSessions? = nil, keeperDown: Bool = false, at now: Date, lang: Lang) -> MenuQueue {
        let running = q.running.map { job($0, in: q, cleanups: [], running: [], keeperDown: keeperDown, now: now, lang) }
        let paused = q.paused.map { job($0, in: q, cleanups: [], running: [], keeperDown: keeperDown, now: now, lang) }
        let waiting = q.waiting.map { job($0, in: q, cleanups: cleanups, running: running, keeperDown: keeperDown, now: now, lang) }
        var m = MenuQueue(running: running, paused: paused, waiting: waiting, summary: MenuText.queueSummary(running: running.count, paused: paused.count, waiting: q.inLine.count, later: waiting.count - q.inLine.count, isOff: q.offUntil != nil, lang),
                          offUntil: q.offUntil)
        if q.hasUnattended {
            func mine(_ jobs: [Job]) -> Int { jobs.filter { $0.owner == .you }.count }
            m.yours = Yours(running: mine(running), paused: mine(paused), waiting: mine(waiting), text: MenuText.yours(running: mine(running), paused: mine(paused), waiting: mine(waiting), lang))
        }
        if m.isEmpty { m.emptyText = MenuText.queueEmpty(sessions: sessions?.all, unattended: sessions?.unattended, lang) }
        func held(_ jobs: [Job]) -> Double? { jobs.contains { $0.usedGb != nil } ? jobs.reduce(0) { $0 + ($1.usedGb ?? 0) } : nil }
        (m.runningHeldGb, m.pausedHeldGb) = (held(running), held(paused))
        guard let first = q.waiting.first(where: { !$0.untilAway }), q.offUntil == nil else { return m }
        let room = front(q)
        m.roomGb = room?.roomGb
        // What keeps the first one out keeps all of them out when there is nothing to give at all, or the machine itself is what is full.
        switch first.reason {
        case .room?, .pausedFirst?, .pressure?:
            if let room, room.roomGb <= 0, !first.isWanted { m.commonReason = MenuText.commonReason(room, paused: paused.count, lang) }
        case let reason?: m.commonReason = MenuText.commonReason(reason, lang)
        case nil: break
        }
        return m
    }

    /// What a command is called: the tool and the project where the ticket says them, and otherwise what its name and its place give away. Words only: nothing is looked up.
    static func words(_ c: QueueOverview.Command) -> (title: String, tool: String?, project: String?, note: String?) {
        let said = c.isDescribed ? c.name : nil, subject = said.flatMap(CommandWords.subject)
        let tool = c.tool ?? CommandWords.tool(c.name)
        let project = c.project ?? subject?.subject ?? c.place.split(separator: "/").first.map(String.init)
        // "web-app: all tests" under the title "… · web-app" says the project once.
        let about = subject.flatMap { $0.subject.lowercased() == project?.lowercased() ? $0.rest : nil } ?? said
        let what = tool ?? about.map { String($0.prefix(40)) } ?? c.kind ?? c.name.split(whereSeparator: \.isWhitespace).first.map { String($0.prefix(24)) } ?? "?"
        let note = tool == nil ? nil : about ?? arguments(of: tool, in: c.name)
        return (what + (project.map { " · " + $0 } ?? ""), tool, project, note)
    }

    /// `go test ./... -race` → `./... -race`: what follows the tool's own words. `nil` for a line of several tools: the whole of it is in the opened row.
    static func arguments(of tool: String?, in command: String) -> String? {
        guard let entry = CommandWords.tools.first(where: { $0.name == tool }) else { return nil }
        var words = command.split(whereSeparator: \.isWhitespace).map(String.init)[...]
        guard let at = words.firstIndex(where: { ($0 as NSString).lastPathComponent.lowercased() == entry.words[0] }) else { return nil }
        words = words[(at + 1)...]
        if entry.words.count > 1, let next = words.firstIndex(of: entry.words[1]) { words = words[(next + 1)...] }
        guard !words.isEmpty, !words.contains(where: { ["&&", "||", ";", "|"].contains($0) }) else { return nil }
        return words.joined(separator: " ")
    }

    static func job(_ c: QueueOverview.Command, in q: QueueOverview, cleanups: [MenuCleanup], running: [Job], keeperDown: Bool, now: Date, _ lang: Lang) -> Job {
        let words = words(c), owner = c.unattended.map { $0 ? JobOwner.unattended : .you }, buttons = QueueButton.all(for: c, keeperDown: keeperDown)
        var m = Job(id: c.id, title: words.title, tool: words.tool, project: words.project, note: words.note, owner: owner, state: c.state, askedGb: c.askedGb, usedGb: c.usedGb, since: c.since,
                    wait: c.reason, isWanted: c.isWanted, buttons: buttons.filter { $0.ask == .cancel }, command: c.name, folder: c.place.isEmpty ? nil : c.place, rootPid: c.rootPid)
        switch c.state {
        case .running, .paused:
            if !m.buttons.isEmpty { m.stop = MenuText.stopJob(title: m.title, ranFor: now.timeIntervalSince(c.since), usedGb: c.usedGb, owner: owner, lang) }
            if c.state == .paused {
                m.slot = buttons.first { $0.ask == .resume }.map(Slot.button)
                m.explain = [MenuText.isPaused(usedGb: c.usedGb, floorGb: q.sum.flatMap { MenuRoom($0).isBelowFloor ? $0.floorGb : nil }, lang)]
            } else {
                m.explain = [c.isLeaving ? MenuText.isLeaving(lang) : MenuText.runs(usedGb: c.usedGb, askedGb: c.askedGb, lang)]
                m.isLeaving = c.isLeaving
            }
            // What it is like next to others, and when it gives way: no longer.
            guard !c.isLeaving else { return m }
            if c.needsCalm { m.notes.append(MenuText.needsCalm(lang)) }
            if c.isOutside { m.notes.append(MenuText.isOutside(lang)) }
            if c.rescued { m.notes.append(MenuText.isRescued(keeperDown: keeperDown, lang)) } else if c.isOver { m.notes.append(MenuText.usesMore(lang)) }
        case .waiting where c.untilAway:
            // Memory is not what it waits for: its ticket says what, and a person can still put it first.
            m.untilAway = true
            m.notes = [c.why ?? c.reason?.text(lang)].compactMap { $0.map { MenuText.asWritten($0.capitalizedFirst) + "." } }
            m.slot = buttons.first { $0.ask == .first }.map(Slot.button) ?? c.reason.map { .held(MenuText.waitsFor($0, lang)) }
        case .waiting(let position):
            let first = buttons.first { $0.ask == .first }, waitsForRoom = c.reason?.kind == "room"
            let room = c.sum.map { MenuRoom($0, shortOf: waitsForRoom ? c.askedGb : nil) }
            if case .budget(let held, let asked, let budget, let busy)? = c.reason {
                m.overLimit = MenuText.overLimitShort(asked: asked, budget: budget, lang)
                m.explain = MenuText.overLimit(held: held, asked: asked, budget: budget, busy: busy, button: MenuText.button(.first, position: position, losesWork: false, lang), lang)
            } else if let room {
                // "Enough RAM" next to "waiting for RAM" explains nothing: here macOS itself says that memory is tight.
                m.explain = c.reason?.kind == "pressure" && room.shortGb(asked: c.askedGb) <= 0 ? [MenuText.pressureAlone(lang)]
                    : MenuText.waitsForRoom(room, asked: c.askedGb, yoursOnly: c.sum?.ownOnly == true && owner == .you && !c.isWanted, lang)
            }
            if let sum = c.sum, c.reason?.kind != "budget" {
                if sum.patientGb >= 0.05 { m.notes.append(MenuText.keptLess(now: sum.usualKeptGb - sum.patientGb, usual: sum.usualKeptGb, lang)) }
                if sum.warnedGb >= 0.05 { m.notes.append(MenuText.keptMore(sum.warnedGb, lang)) }
                if c.isWanted { m.notes.append(MenuText.wasPressed(lang)) } else if sum.ownOnly, owner == .you { m.notes.append(MenuText.yoursOnly(lang)) }
            }
            // What else keeps it waiting, in the queue's own words: its ticket has them, with why it stands where it does.
            if let reason = c.reason, !waitsForRoom, reason.kind != "budget" {
                m.notes.append(MenuText.asWritten((c.why ?? reason.text(lang)).capitalizedFirst) + ".")
            } else if position > 1 {
                m.notes.append(MenuText.behind(position - 1, lang))
            }
            guard let reason = c.reason else { m.slot = .starting; return m }
            // Paused ones first, or macOS says memory is critical: that is waiting for memory too, and the sum says how much.
            let card = ["room", "paused", "pressure"].contains(reason.kind) ? room.flatMap { $0.shortGb(asked: c.askedGb) > 0 ? MenuAdvice.card($0, asked: c.askedGb, cleanups: cleanups, running: running, lang) : nil } : nil
            if position == 1 { m.shortOf = card }
            m.slot = first.map(Slot.button) ?? card.map(Slot.short) ?? .held(MenuText.waitsFor(reason, lang))
        }
        return m
    }
}

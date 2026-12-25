import Foundation

/// What one scan gives the menu, beyond `Overview`: the lists that take a walk through every process of it. Worked out once when the scan is back, and kept until the next one;
/// `MenuModel.make` then only puts it next to the queue as that is this second.
public struct MenuScan: Sendable, Equatable {
    public var overview: Overview
    public var usage: MenuUsage
    public var cleanups: [MenuCleanup]
    public var notices: [MenuNotice]
    public var sessions: MenuSessions
    public var cores: Int

    /// `queue`: as it was at the last look, for which job runs where. `policy`: which Claude sessions work on their own. Asks the disk where those sessions' folders really are;
    /// nothing else. `before`: the scan that is on show until this one is.
    public static func make(_ s: Snapshot, overview: Overview, catalog: Catalog, notices entries: [NoticeEntry], queue: QueueOverview, policy: QueuePolicy, before: MenuScan? = nil) -> MenuScan {
        let lang = s.lang, cores = max(1, s.host.ncpu)
        let folders = Dictionary(s.processes.compactMap { p in p.cwd.value.map { (p.pid, $0) } }, uniquingKeysWith: { a, _ in a })
        let own = s.items.filter { $0.kind == .claudeSession }
        let sessions = MenuSessions(all: own.count, unattended: policy.unattended.isEmpty ? nil : own.filter { policy.isUnattended($0.pids.compactMap { folders[$0] }) }.count)
        let cleanups = MenuCleanup.make(s, overview: overview, catalog: catalog, lang: lang), notices = MenuNotice.make(overview: overview, entries: entries, cores: cores, lang: lang)
        return MenuScan(overview: overview, usage: MenuUsage.make(s, overview: overview, queue: queue, sessions: sessions, cleanups: cleanups, notices: notices, before: before?.usage, lang: lang),
                        cleanups: cleanups, notices: notices, sessions: sessions, cores: cores)
    }
}

extension MenuModel {
    /// Asked once: it does not change while hog runs.
    private static let coreCount = ProcessInfo.processInfo.activeProcessorCount

    /// The menu, from the last scan and the queue as it is now. Called every second while the menu is open: pure, lists no process and reads no file. `scan`: `nil` before the
    /// first one is back; the queue is shown all the same, and what only a scan knows is left open, not shown as nothing. `lang` goes for the queue's lines; a scan's words are
    /// in the language it was made in.
    /// `showsSmall` false: orphans too small to matter are not listed, and not counted.
    /// `trouble`: the look at the queue is not what it should be; the queue's part says so in a line.
    public static func make(scan: MenuScan?, queue q: QueueOverview, trouble: QueueTrouble? = nil, keeperDown: Bool = false, showsSmall: Bool = true, at now: Date, lang: Lang) -> MenuModel {
        let cleanups = (scan?.cleanups ?? []).filter { showsSmall || !$0.isSmall }, notices = scan?.notices ?? [], front = MenuQueue.front(q)
        var queue = MenuQueue.make(q, cleanups: cleanups, sessions: scan?.sessions, keeperDown: keeperDown, at: now, lang: lang)
        queue.trouble = trouble.map { MenuText.trouble($0, lang) }
        // Nobody knows whether there are none.
        if trouble?.hidesJobs == true { queue.emptyText = nil }
        let pressure = q.pressure ?? scan?.overview.pressure
        let status = MenuStatus.make(availableGb: front?.availableGb, floorGb: MenuRoom.shown(q.floorGb), pressure: pressure, cpuBusyPct: q.cpuBusyPct ?? scan?.overview.cpuUsed,
                                     usage: scan?.usage, queue: queue, cleanups: cleanups, notices: notices, lang: lang)
        let meters = MenuMeters.make(overview: scan?.overview, queue: q, front: front, cores: scan?.cores ?? coreCount, isCritical: status.tone == .critical, lang: lang)
        return MenuModel(status: status, meters: meters, usage: scan?.usage, queue: queue, cleanups: cleanups, notices: notices,
                         reclaimableBytes: cleanups.offered.isEmpty ? nil : cleanups.offered.reduce(0) { $0 + ($1.bytes ?? 0) }, processCount: scan?.overview.processCount, selfBytes: scan?.overview.selfBytes,
                         takenAt: scan?.overview.takenAt ?? now)
    }
}

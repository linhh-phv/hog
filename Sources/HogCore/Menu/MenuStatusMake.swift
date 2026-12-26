import Foundation

extension MenuMeters {
    /// `front`: the sum for the first in line, the same one the queue's own lines show. `overview`: `nil` before the first scan is back: then what the queue's look measured is all
    /// there is, and what only a scan knows (swap, Memory Used) is not shown as 0. `isCritical`: the line at the top says that the machine is short of memory.
    public static func make(overview o: Overview?, queue q: QueueOverview, front: MenuRoom?, cores: Int, isCritical: Bool, lang: Lang) -> MenuMeters {
        let totalGb = o.map { Double($0.ramTotal) / 1_073_741_824 } ?? q.machine.totalGb
        // The last look's, like the queue's own lines next to it: the scan may be hours old when the menu opens, and "66 %" above "0 % idle, heavy jobs wait" explains nothing. The lines of what runs
        // are of the scan's moment; they add up to this when it was taken, and move away from it until the next one.
        let busy = q.cpuBusyPct ?? o?.cpuUsed
        var m = MenuMeters(totalGb: totalGb, availableGb: front?.availableGb, keptGb: front?.keptGb, claimedGb: front?.claimedGb, roomGb: front?.roomGb, safeFloorGb: MenuRoom.shown(q.floorGb),
                           memoryUsedBytes: o?.ramUsed, pressure: q.pressure ?? o?.pressure, cpuBusyPct: busy, swapBytes: o?.swapUsed)
        if let front {
            m.ram = Meter(level: front.isBelowFloor ? .critical : front.availableGb - front.keptGb < 1 ? .warn : .ok, fill: totalGb > 0 ? min(1, max(0, front.availableGb / totalGb)) : nil,
                          points: MenuText.ramPoints(front, totalGb: totalGb, memoryUsedBytes: o?.ramUsed, lang))
        }
        if let busy {
            let fans = o?.heat.fans.value?.compactMap(\.pct) ?? []
            m.cpu = Meter(level: busy >= busyCPUPct ? .mid : .ok, word: MenuText.cpuWord(busyPct: busy, lang), fill: min(1, max(0, busy / 100)),
                          points: MenuText.cpuPoints(busyPct: busy, cores: cores, tempC: o?.heat.cpuMaxC.value, fanPct: fans.isEmpty ? nil : Double(fans.reduce(0, +)) / Double(fans.count),
                                                     isThrottled: o?.thermal.map { $0 >= .serious }, lang))
        }
        if let swap = o?.swapUsed {
            let level = swapLevel(swap)
            // Swap goes down slowly: a lot of it is red only while the machine is short of memory now.
            m.swap = Meter(level: level == .critical && !isCritical ? .mid : level, word: MenuText.swapWord(level, lang), fill: min(1, Double(swap) / Double(6 << 30)), points: MenuText.swapPoints(bytes: swap, lang))
        }
        return m
    }
}

extension QueueOverview {
    /// As of the last look at the queue, a second ago. A scan's is as old as the scan: right after the menu opens that may be hours.
    var pressure: Pressure? { SystemReader.pressure(machine.pressure.map(Int32.init(clamping:))) }
    /// The same for the share of the CPU that is in use.
    var cpuBusyPct: Double? { machine.cpuIdlePct.map { min(100, max(0, 100 - $0)) } }
}

extension MenuStatus {
    /// From here on the machine is "at full capacity"; below `idleCPUPct`, with nothing queued, it is idle.
    static let fullCPUPct = 85.0, idleCPUPct = 30.0

    /// One phrase for the machine and the queue together, and what to do about it, if anything. In this order: the machine is short of memory; the queue waits for a disk that only a person can clean up;
    /// one press would let the first in line in; the person's own job waits; jobs run; something is worth stopping; nothing at all. `usage`: without one nobody knows what is worth stopping. What
    /// waits until nobody is there is nothing to speak of here.
    public static func make(availableGb: Double?, floorGb: Double, pressure: Pressure?, cpuBusyPct: Double?, usage: MenuUsage?, queue: MenuQueue, cleanups: [MenuCleanup], notices: [MenuNotice],
                            lang: Lang) -> MenuStatus {
        // What only the person can close is not for hog to stop: the head of "Nên tắt" has that number by itself.
        let toStop = MenuText.toStop(cleanups.stoppable, lang), paused = queue.paused.count, isBusy = (cpuBusyPct ?? 0) >= fullCPUPct
        /// What is worth stopping, after what is said `before` it on the same line.
        func status(_ tone: Tone, _ title: String, before: String? = nil) -> MenuStatus {
            func line(_ what: String?) -> String { MenuText.sentence([before, what].compactMap { $0 }) }
            return MenuStatus(tone: tone, title: title, detail: line(before == nil ? toStop?.alone : toStop?.next), brief: toStop.map { line($0.name) })
        }
        let isShort = (availableGb.map { $0 < floorGb } ?? false) || pressure == .critical
        // The memory is back, and hog looks for a moment whether it stays: nothing to be alarmed about.
        if paused > 0, !isShort { return status(.working, MenuText.pausedByHog(paused, lang), before: MenuText.goesOnByItself(lang)) }
        if isShort {
            guard paused > 0 || toStop != nil else { return MenuStatus(tone: .critical, title: MenuText.outOfRAM(lang), detail: MenuText.belowFloor(availableGb: availableGb, floorGb: floorGb, lang)) }
            return status(.critical, MenuText.outOfRAM(lang), before: paused > 0 ? MenuText.pausedByHog(paused, lang) : nil)
        }
        let isQuiet = queue.running.isEmpty && queue.inLine.isEmpty, working = isBusy ? MenuText.fullCapacity(lang) : queue.running.isEmpty ? MenuText.fine(lang) : MenuText.jobsRunning(lang)
        if queue.inLine.first?.wait?.kind == "disk" { return MenuStatus(tone: .act, title: MenuText.diskNearlyFull(lang), detail: MenuText.queueWaitsForDisk(lang)) }
        if let first = queue.inLine.first, let card = first.shortOf {
            // Whoever's job it is: one press and it runs, and everything behind it moves up.
            if let fix = card.fix, fix.isEnough, let c = cleanups.first(where: { $0.id == fix.cleanupId }) {
                return MenuStatus(tone: .act, title: first.owner == .you ? MenuText.yourJobWaits(lang) : MenuText.queueWaits(lang), detail: MenuText.shortAndFix(shortGb: card.shortGb, name: c.name, lang),
                                  brief: c.title.map { MenuText.shortAndFix(shortGb: card.shortGb, name: $0, lang) })
            }
            if first.owner == .you { return MenuStatus(tone: .working, title: working, detail: MenuText.yourJobShort(card.shortGb, lang)) }
        }
        if let yours = queue.yours, yours.waiting > 0 { return MenuStatus(tone: .working, title: working, detail: MenuText.yoursWaiting(yours.waiting, running: yours.running, lang)) }
        if let yours = queue.yours, yours.running > 0 { return MenuStatus(tone: .working, title: working, detail: MenuText.yourJobRuns(lang)) }
        if let first = queue.inLine.first {
            // The limit is not about what the machine has left: stopping something would not help.
            if let limit = first.overLimit { return MenuStatus(tone: .working, title: working, detail: MenuText.queueWaitsItsTurn(limit, lang)) }
            guard ["room", "paused", "pressure"].contains(first.wait?.kind ?? "") else { return MenuStatus(tone: .working, title: working, detail: MenuText.nothingToDo(lang)) }
            return toStop == nil ? MenuStatus(tone: .working, title: working, detail: MenuText.queueWaitsForRAM(lang)) : status(.working, working, before: MenuText.queueWaits(lang))
        }
        guard usage != nil else { return isQuiet ? MenuText.scanning(lang) : MenuStatus(tone: .working, title: working, detail: MenuText.nothingToDo(lang)) }
        // One thing on that line, and first what a press can change: what uses the CPU and cannot be stopped has a line of its own further down.
        if toStop != nil { return status(.ok, MenuText.fine(lang)) }
        if let notice = notices.first { return MenuStatus(tone: .ok, title: MenuText.fine(lang), detail: MenuText.sentence([MenuText.usesCPU(notice.name, lang)])) }
        if !isQuiet { return MenuStatus(tone: .working, title: working, detail: MenuText.nothingToDo(lang)) }
        if isBusy {
            let top = usage?.rows.max { ($0.cpuPct ?? 0) < ($1.cpuPct ?? 0) }
            return MenuStatus(tone: .working, title: MenuText.fullCapacity(lang), detail: top.flatMap { ($0.cpuPct ?? 0) >= 10 ? MenuText.sentence([MenuText.usesCPU($0.name, lang)]) : nil } ?? MenuText.nothingToDo(lang))
        }
        return (cpuBusyPct ?? 0) < idleCPUPct ? MenuText.idle(lang) : MenuStatus(tone: .ok, title: MenuText.fine(lang), detail: MenuText.nothingToDo(lang))
    }
}

import Foundation

extension MenuMeters {
    /// `front`: the sum for the first in line, the same one the queue's own lines show. `overview`: `nil` before the first scan is back: then what the queue's look measured is all
    /// there is, and what only a scan knows (swap, Memory Used) is not shown as 0. `isCritical`: the line at the top says that the machine is short of memory.
    public static func make(overview o: Overview?, queue q: QueueOverview, front: MenuRoom?, cores: Int, isCritical: Bool, lang: Lang) -> MenuMeters {
        let totalGb = o.map { Double($0.ramTotal) / 1_073_741_824 } ?? q.machine.totalGb
        // With a scan, its number: the lines below are of that moment, and they add up to it. The queue looks every second, the scan does not.
        let busy = o?.cpuUsed ?? q.machine.cpuIdlePct.map { max(0, 100 - $0) }
        var m = MenuMeters(totalGb: totalGb, availableGb: front?.availableGb, keptGb: front?.keptGb, claimedGb: front?.claimedGb, roomGb: front?.roomGb, safeFloorGb: MenuRoom.shown(q.floorGb),
                           memoryUsedBytes: o?.ramUsed, pressure: o?.pressure ?? SystemReader.pressure(q.machine.pressure.map(Int32.init(clamping:))), cpuBusyPct: busy, swapBytes: o?.swapUsed)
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

extension MenuStatus {
    /// From here on the machine is "at full capacity"; below `idleCPUPct`, with nothing queued, it is idle.
    static let fullCPUPct = 85.0, idleCPUPct = 30.0

    /// One phrase for the machine and the queue together, and what to do about it, if anything. In this order: the machine is short of memory; the person's own job waits; jobs
    /// run; something could be cleaned up; nothing at all. `hasScan`: without one nobody knows what could be cleaned up.
    public static func make(availableGb: Double?, floorGb: Double, pressure: Pressure?, cpuBusyPct: Double?, usage: MenuUsage?, queue: MenuQueue, cleanups: [MenuCleanup], notices: [MenuNotice],
                            lang: Lang) -> MenuStatus {
        let reclaimable = cleanups.reduce(Int64(0)) { $0 + ($1.bytes ?? 0) }
        let canFree = reclaimable >= MenuAdvice.leastBytes ? MenuText.canBeFreed(reclaimable, lang) : nil
        let paused = queue.paused.count, isBusy = (cpuBusyPct ?? 0) >= fullCPUPct
        if (availableGb.map { $0 < floorGb } ?? false) || pressure == .critical || paused > 0 {
            let parts = [paused > 0 ? MenuText.pausedByHog(paused, lang) : nil, canFree].compactMap { $0 }
            return MenuStatus(tone: .critical, title: MenuText.outOfRAM(lang), detail: parts.isEmpty ? MenuText.belowFloor(availableGb: availableGb, floorGb: floorGb, lang) : MenuText.sentence(parts))
        }
        let working = isBusy ? MenuText.fullCapacity(lang) : MenuText.jobsRunning(lang)
        if let first = queue.waiting.first, first.owner == .you, case .short(let card)? = first.slot {
            if let fix = card.fix, fix.isEnough, let name = cleanups.first(where: { $0.id == fix.cleanupId })?.name {
                return MenuStatus(tone: .act, title: MenuText.yourJobWaits(lang), detail: MenuText.shortAndFix(shortGb: card.shortGb, name: name, lang))
            }
            return MenuStatus(tone: .working, title: working, detail: MenuText.yourJobShort(card.shortGb, lang))
        }
        if let yours = queue.yours, yours.waiting > 0 { return MenuStatus(tone: .working, title: working, detail: MenuText.yoursWaiting(yours.waiting, running: yours.running, lang)) }
        if let yours = queue.yours, yours.running > 0 { return MenuStatus(tone: .working, title: working, detail: MenuText.yourJobRuns(lang)) }
        if let first = queue.waiting.first {
            let forMemory = ["room", "paused", "pressure", "budget"].contains(first.wait?.kind ?? "")
            return MenuStatus(tone: .working, title: working, detail: forMemory ? MenuText.queueWaitsForRAM(lang) : MenuText.nothingToDo(lang))
        }
        guard usage != nil else { return queue.isEmpty ? MenuText.scanning(lang) : MenuStatus(tone: .working, title: working, detail: MenuText.nothingToDo(lang)) }
        let parts = [canFree, notices.first.map { MenuText.usesCPU($0.name, lang) }].compactMap { $0 }
        if !parts.isEmpty { return MenuStatus(tone: .ok, title: MenuText.fine(lang), detail: MenuText.sentence(parts)) }
        if !queue.isEmpty { return MenuStatus(tone: .working, title: working, detail: MenuText.nothingToDo(lang)) }
        if isBusy {
            let top = usage?.rows.max { ($0.cpuPct ?? 0) < ($1.cpuPct ?? 0) }
            return MenuStatus(tone: .working, title: MenuText.fullCapacity(lang), detail: top.flatMap { ($0.cpuPct ?? 0) >= 10 ? MenuText.sentence([MenuText.usesCPU($0.name, lang)]) : nil } ?? MenuText.nothingToDo(lang))
        }
        return (cpuBusyPct ?? 0) < idleCPUPct ? MenuText.idle(lang) : MenuStatus(tone: .ok, title: MenuText.fine(lang), detail: MenuText.nothingToDo(lang))
    }
}

import Foundation

// What a press in the menu leads to, and what is said about it afterwards.

/// Why the queue on show may not be the queue as it is. One line in its part of the menu says so.
public enum QueueTrouble: Sendable, Equatable {
    /// No look at the queue has come back yet, though there was time for it.
    case never
    /// The last one is from then: looking hangs, and the numbers stand still.
    case old(Date)
    /// The folder with the tickets is there and cannot be read.
    case unreadable
    /// The always-on part of hog does not answer.
    case keeperDown

    /// A look takes a millisecond, and there is one every second.
    public static let patienceS = 5.0

    /// `start`: since when somebody has been looking; a look from before that (the machine slept, the menu was closed) is not late yet. The worst of them, one at a time.
    public static func find(lastLook: Date?, since start: Date, unreadable: Bool, keeperDown: Bool, at now: Date) -> QueueTrouble? {
        guard let lastLook else { return now.timeIntervalSince(start) >= patienceS ? .never : nil }
        if now.timeIntervalSince(max(lastLook, start)) >= patienceS { return .old(lastLook) }
        return unreadable ? .unreadable : keeperDown ? .keeperDown : nil
    }

    /// The jobs on show are not known to be the ones there are.
    public var hidesJobs: Bool { self != .keeperDown }
}

/// Something a person asked of a job, until the job does it.
public struct JobRequest: Sendable, Equatable {
    public var what: QueueControl.Ask
    /// As it was when the button was pressed: once it is gone nobody else knows its name.
    public var job: MenuQueue.Job
    public var at: Date
    /// "Bỏ khỏi queue", and not "Dừng": nobody asked whether work may be lost (`QueueButton.losesWork`), so it holds only while the job waits.
    public var inLineOnly: Bool
    public static let patienceS = 15.0

    public init(_ what: QueueControl.Ask, _ job: MenuQueue.Job, inLineOnly: Bool = false, at: Date) { self.what = what; self.job = job; self.inLineOnly = inLineOnly; self.at = at }

    public enum Answer: Sendable, Equatable {
        case pending
        /// It did; what to say about it, if anything.
        case done(String?)
        /// Nothing has happened for a while.
        case unheard
    }

    public func answer(_ q: QueueOverview, at now: Date, _ lang: Lang) -> Answer {
        let silent = now.timeIntervalSince(at) >= Self.patienceS ? Answer.unheard : .pending
        guard let c = (q.paused + q.running + q.waiting).first(where: { $0.id == job.id }) else {
            guard what == .cancel else { return .done(nil) }  // it came to its end by itself
            if inLineOnly { return .done(MenuText.removed(job.title, lang)) }
            return .done(MenuText.stopped(job.title, usedGb: job.usedGb, lang))
        }
        // hog is stopping it. Some need a while to end well: that is no silence. And whatever else was asked of it, there is nothing to say about that any more.
        if c.isLeaving { return what == .cancel ? .pending : .done(nil) }
        switch what {
        // It was to leave the line, and got in before anybody told it: nobody was asked whether that work may be lost.
        case .cancel: return inLineOnly && c.stays ? .done(MenuText.gotInFirst(job.title, lang)) : silent
        case .first, .ahead:
            guard case .waiting = c.state else { return .done(MenuText.isRunning(job.title, lang)) }
            return c.isWanted ? .done(MenuText.movedFirst(job.title, shortGb: c.reason?.shortGb(floorGb: q.floorGb), lang)) : silent
        case .resume: return c.state == .paused ? silent : .done(MenuText.resumed(job.title, lang))
        }
    }
}

/// "Dọn" on a line, once each thing in it has a plan of its own (`Stopper.plan`). One press spares the question, never the gates: what passes them all goes, and what a gate stops or
/// wants a "yes" for is asked about by itself.
public struct CleanPlans: Sendable, Equatable {
    public var ready: [StopPlan] = []
    public var held: [StopPlan] = []

    public init(_ c: MenuCleanup, _ plans: [StopPlan]) {
        // What only a person can close: nothing is stopped from here, whatever its plan says.
        guard !c.manual else { return }
        for p in plans { if p.blocked == nil && p.askFirst == nil && p.action != .manual { ready.append(p) } else { held.append(p) } }
    }
}

/// The machine looked at once more, right before something is stopped: what the menu shows is as old as its last scan, and whoever has come back to a thing since then keeps it.
public struct FreshLook: Sendable {
    public var scan: Scan
    public var snapshot: Snapshot
    private let analyzer: Analyzer

    /// The windows of VS Code stay those of the scan before: asking for them takes longer than all the rest, and they say whose a thing is, not whether it is in use.
    public static func take(after old: Scan, _ analyzer: Analyzer) -> FreshLook {
        var scanner = Scanner(cpuInterval: 0.5)
        scanner.windows = old.vscode
        return FreshLook(scanner.scan(), analyzer)
    }

    public init(_ scan: Scan, _ analyzer: Analyzer) { self.scan = scan; self.analyzer = analyzer; snapshot = analyzer.analyze(scan) }

    /// Stops it if everything that was said about it when a person agreed still holds (`Stopper.renew`).
    public func carryOut(_ plan: StopPlan, _ stopper: Stopper) -> Result<Stopper.Outcome, Stopper.ReconfirmError> {
        stopper.renew(plan, snapshot: snapshot, scan: scan, itemFor: { analyzer.item(forPid: $0, in: scan) }).map { stopper.execute($0, scan: scan) }
    }
}

/// What came of them, for the one line that is said about it.
public struct CleanTally: Sendable, Equatable {
    public private(set) var done = 0
    public private(set) var failure: String?
    /// One of them was left alone: what spoke for stopping it is no longer so.
    public private(set) var hasChanged = false
    /// What still wants an answer: it did not go when asked to (G4), or a gate held it back from the start.
    public private(set) var next: StopPlan?

    public init() {}

    public mutating func add(_ plan: StopPlan, _ result: Result<Stopper.Outcome, Stopper.ReconfirmError>) {
        switch result {
        case .success(let outcome): add(plan, outcome)
        case .failure(.blocked(let g)): add(plan, .blocked(g))
        case .failure: hasChanged = true
        }
    }

    public mutating func add(_ plan: StopPlan, _ outcome: Stopper.Outcome) {
        switch outcome {
        case .done: done += 1
        case .needsNewPlan(let k): next = next ?? k
        case .manual: next = next ?? plan
        case .blocked(let g): failure = failure ?? "\(g.gate): \(g.reason)"
        case .failed(let m): failure = failure ?? m
        }
    }

    public mutating func hold(_ plans: [StopPlan]) { next = next ?? plans.first }

    /// `nil`: nothing happened yet, and the question that opens says why.
    public func words(_ c: MenuCleanup, _ lang: Lang) -> (text: String, failed: Bool)? {
        let of = c.itemIds.count
        if done > 0, done >= of { return (MenuText.cleaned(c.name, bytes: c.bytes, lang), false) }
        let some = done > 0 ? MenuText.cleanedSome(done, of: of, lang) : nil
        if let failure { return ([some, failure].compactMap { $0 }.joined(separator: " "), true) }
        if hasChanged { return ([some, MenuText.notCleaned(of > 1 ? nil : c.name, lang)].compactMap { $0 }.joined(separator: " "), true) }
        return some.map { ($0, false) }
    }
}

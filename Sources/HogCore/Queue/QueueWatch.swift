import Foundation

/// Looks at the machine and the queue every second or two, for something that shows them. Keeps what one look cannot know: the CPU
/// between two looks, the limits from the settings file, and how far the log was read. A look costs about a millisecond, starts
/// nothing and never lists processes: macOS may hang that for a minute on a choked machine.
public actor QueueWatch {
    public struct Look: Sendable, Equatable {
        public var queue: QueueOverview
        /// 0…1, the worse of CPU and memory; `nil` when neither could be measured.
        public var load: Double?
        public var pressure: Pressure?
        /// What hog did on its own since the last look.
        public var news: [QueueNews.Item] = []
        /// The always-on part does not answer, though it is installed or a command is left in its care.
        public var keeperDown = false
        /// The folder with the tickets is there and cannot be read: an empty queue then says nothing.
        public var unreadable = false

        public init(queue: QueueOverview, load: Double?, pressure: Pressure?, news: [QueueNews.Item] = [], keeperDown: Bool = false) {
            self.queue = queue; self.load = load; self.pressure = pressure; self.news = news; self.keeperDown = keeperDown
        }
    }

    private let store: TicketStore
    private let probe: MachineProbe
    private let log: QueueLog
    private let environment: [String: String]

    /// What the CPU had done at the last looks, the oldest first.
    private var ticks: [(at: Date, count: SystemReader.CPUTicks)] = []
    /// "Now" is the last few seconds: a single one goes up and down with every small command that comes and goes.
    static let cpuWindowS = 3.0
    private var policy = QueuePolicy()
    private var policyAt: Date?
    private var logStamp: [Int64]?
    private var newsSince: Date
    /// Told already: the log's times are whole seconds, so the last two are read again.
    private var told: [QueueNews.Item] = []

    public init(environment: [String: String] = ProcessInfo.processInfo.environment, from start: Date = Date()) {
        self.environment = environment
        store = .standard(environment)
        probe = MachineProbe(environment)
        log = .standard(environment)
        newsSince = start
    }

    public func look(at now: Date = Date(), lang: Lang) -> Look {
        if policyAt.map({ now.timeIntervalSince($0) > 60 || now < $0 }) ?? true { (policy, policyAt) = (QueuePolicy.load(environment: environment).policy, now) }
        var machine = probe.full()
        if probe.fake == nil {
            // A machine that slept, or a clock that was set: what was counted before says nothing about now.
            ticks.removeAll { now < $0.at || now.timeIntervalSince($0.at) > 5 * Self.cpuWindowS }
            if let count = SystemReader.cpuTicks() {
                machine.cpuIdlePct = ticks.first.flatMap { SystemReader.cpuPercent(from: $0.count, to: count)?.idle }
                ticks.append((now, count))
                while ticks.count > 1, now.timeIntervalSince(ticks[1].at) >= Self.cpuWindowS { ticks.removeFirst() }
            } else {
                machine.cpuIdlePct = nil
            }
        }
        let tickets = store.all()
        let queue = QueueOverview.make(tickets: tickets, machine: machine, policy: policy, at: now, offUntil: QueueControl(store: store).offUntil(now: now), lang: lang)
        let load = MachineLoad.level(cpuBusyPct: machine.cpuIdlePct.map { 100 - $0 }, freePct: machine.freePct, brakePct: policy.mode(at: now).limits.brakePct)
        var look = Look(queue: queue, load: load, pressure: SystemReader.pressure(machine.pressure.map(Int32.init(clamping:))), news: news(),
                    keeperDown: (KeeperPulse.isInstalled() || tickets.contains(where: \.isStray)) && KeeperPulse.living(now: now.timeIntervalSince1970 * 1000) == nil)
        look.unreadable = access(store.directory, F_OK) == 0 && access(store.directory, R_OK | X_OK) != 0
        return look
    }

    /// The log is read only when it changed; it is small (at most 256 KB) and rewritten when it grows past that.
    private func news() -> [QueueNews.Item] {
        var st = stat()
        guard stat(log.file, &st) == 0 else { return [] }
        let stamp = [Int64(st.st_size), Int64(st.st_mtimespec.tv_sec), Int64(st.st_mtimespec.tv_nsec), Int64(clamping: st.st_ino)]
        guard stamp != logStamp else { return [] }
        logStamp = stamp
        guard let data = FileManager.default.contents(atPath: log.file), data.count <= 4 * QueueLog.maxBytes else { return [] }
        let fresh = QueueNews.read(data, since: newsSince.addingTimeInterval(-2)).filter { $0.at >= newsSince.addingTimeInterval(-1) && !told.contains($0) }
        if let last = fresh.map(\.at).max() { newsSince = max(newsSince, last) }
        told = (told + fresh).filter { $0.at >= newsSince.addingTimeInterval(-2) }
        return fresh
    }
}

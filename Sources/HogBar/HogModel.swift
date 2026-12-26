import AppKit
import HogCore
import ServiceManagement
import SwiftUI

/// The queue as it was last read. It changes every second while the menu is open, so it is an object of its own: only the views that
/// show commands are drawn again, not the whole menu.
@MainActor
final class QueueBoard: ObservableObject {
    @Published var queue = QueueOverview()
    /// When `queue` was read: the times on screen count from here.
    @Published var at = Date()
    /// The opened line; one at a time.
    @Published var opened: Int32?
    /// "Xem N job nữa" was pressed: until the menu closes all that wait are listed.
    @Published var showsAll = false
    /// What a person just asked of a command, until it shows.
    @Published var asked: [Int32: JobRequest] = [:]
    /// Lines whose buttons rest for a moment (`QueueLocks`).
    @Published var locked: Set<Int32> = []
    /// Something in the queue's part of the menu just moved, or what it shows is old: all its buttons rest (`MenuLocks`).
    @Published var isHeld = false

    func rests(_ id: Int32) -> Bool { isHeld || locked.contains(id) }
}

/// App state. All sensing, rules and stopping go through HogCore (the CLI uses the very same code).
@MainActor
final class HogModel: ObservableObject {
    /// The main page answers the four questions; the others are one press away (docs/design/design-system.md).
    enum Page: Equatable { case main, entry(group: String, entry: String), all, settings }
    enum LangSetting: String, CaseIterable { case system, vi, en }

    @Published var snapshot: Snapshot?
    @Published var overview: Overview?
    @Published var scanning = false
    /// "Quét lại" does something: no scan is on its way, or the one that is hangs (`ScanTurns`).
    @Published private(set) var canScan = true
    @Published private(set) var scanLate = false
    private var scans = ScanTurns()
    @Published var page: Page = .main {
        didSet {
            if case .entry = page { back = oldValue == .all ? .all : .main } else if page != .main { back = .main }
            if page == .settings { readLaunchAtLogin() }
        }
    }
    /// Where "‹ Back" goes from an entry: the full list when it was opened from there.
    var back: Page = .main
    // MARK: what the page shows

    /// Everything on the main page, as HogCore says it. `nil` before the first look at the queue.
    @Published private(set) var menu: MenuModel?
    /// A scene from a file is on show (`--render`): nothing measured may replace it.
    private var isFixed = false
    /// The column "Đang chạy" is sorted by.
    @Published private(set) var sort: MenuUsage.Sort = .ram
    /// The order the lines of "Đang chạy" stand in, and when it may change.
    @Published private(set) var usageOrder = UsageOrder()
    /// The opened number, the opened line of "Đang chạy" and of "Nên tắt": one of each. They are remembered by id, so a new scan does not close them.
    @Published var openMeter: String?
    @Published var openUsage: String?
    @Published var openClean: String?
    /// How high the main page is: the other pages are as high, so that going there and back does not resize the menu.
    var mainHeight: CGFloat = 0
    @Published var search = ""
    @Published var stopPlan: StopPlan?
    @Published var stopRunning = false
    /// What is being stopped right now: its button rests.
    @Published private(set) var cleaning: String?
    /// Every "Tắt" rests: the scan it goes by is not back yet, or something just moved (`MenuLocks`).
    @Published private(set) var cleanHeld = false
    /// What came of the last thing a person pressed; on every page, for a moment.
    struct Toast: Equatable { var text: String; var failed = false }
    @Published var toast: Toast? { didSet { fadeToast() } }
    private var toastEnd: Task<Void, Never>?
    static let toastS = 3.6
    /// Entry whose info was just copied (the button shows "Copied").
    @Published var copied: String?

    @Published var langSetting: String = UserDefaults.standard.string(forKey: "lang") ?? LangSetting.system.rawValue {
        // A scan that is on its way comes back in the old language: once more after that.
        didSet { UserDefaults.standard.set(langSetting, forKey: "lang"); reloadData(); scanAgain = scanning; refresh() }
    }
    @Published var coloredIcon: Bool = UserDefaults.standard.object(forKey: "coloredIcon") as? Bool ?? true {
        didSet { UserDefaults.standard.set(coloredIcon, forKey: "coloredIcon"); drawCat() }
    }
    @Published var catRuns: Bool = UserDefaults.standard.object(forKey: "catRuns") as? Bool ?? true {
        didSet { UserDefaults.standard.set(catRuns, forKey: "catRuns"); drawCat() }
    }
    /// "Nên tắt" also lists what is hardly worth the press (under 50 MB).
    @Published var showsSmall: Bool = UserDefaults.standard.object(forKey: "showsSmall") as? Bool ?? false {
        didSet { UserDefaults.standard.set(showsSmall, forKey: "showsSmall"); rebuildMenu() }
    }

    // MARK: the queue

    /// Everything that changes every second.
    let board = QueueBoard()
    var queue: QueueOverview { board.queue }
    /// Coordination is switched off until then.
    @Published private(set) var offUntil: Date?
    /// One more question before something that cannot be taken back.
    enum Question: Equatable { case stopJob(Int32), clean(String), turnOff }
    @Published var question: Question?
    private var locks = QueueLocks()
    private var blocks = MenuLocks()
    private var reason = SteadyReason()
    /// When a look at the queue last came back, and since when somebody has been looking.
    private var lastLook: Date?
    private var looksSince = Date()
    private var queueUnreadable = false
    /// The always-on part has been gone for a while: macOS should have started it again within seconds.
    @Published private(set) var keeperDown = false
    private var keeperGone = SteadyFlag(holdS: 10)
    /// The picture behind the running cat: empty while the cat runs, the cat itself when it cannot.
    @Published var label = CatIcon.image(phase: CatIcon.standing, badge: 0, tint: nil)

    private let control = QueueControl()
    private let watch = QueueWatch()
    private let cat = CatRunner()
    private let notifier = QueueNotifier()
    private var load = SmoothedLoad()
    private var full = SteadyFlag()
    private var thermal: ThermalState? = SystemReader.thermalNow()
    private var pressure: Pressure?
    private var look = CatRunner.Look()
    private var catAttached = false
    /// One look at a time, off the main thread: a look that hangs leaves the menu with older numbers, never frozen.
    private var looking = false, lookAgain = false
    private var menuOpen = false
    private var openedAt = Date.distantPast
    /// The window the menu is drawn in. SwiftUI does not promise `onDisappear` for it; the window itself knows whether it is there.
    weak var menuWindow: NSWindow?
    /// The menu may not grow past the screen it hangs on: what does not fit scrolls.
    @Published var tallest: CGFloat = .infinity
    /// Nobody sees the menu bar: display asleep, screen locked, another user in front.
    private var unseen = false

    private var scan: Scan?, scanAgain = false
    /// What the last scan gives the menu: worked out once, off the main thread, and put next to the queue every second.
    private var menuScan: MenuScan?
    private let notices = NoticeEntry.load().entries
    private var analyzer: Analyzer
    private(set) var explanations: Explanations
    private(set) var catalog: Catalog
    private var timer: Timer?
    private var observers: [NSObjectProtocol] = []

    /// Forced language (for --render).
    var overrideLang: Lang?
    private let live: Bool

    var lang: Lang {
        if let overrideLang { return overrideLang }
        return switch LangSetting(rawValue: langSetting) ?? .system {
        case .vi: .vi
        case .en: .en
        case .system: (Locale.preferredLanguages.first ?? "en").hasPrefix("vi") ? .vi : .en
        }
    }

    func t(_ vi: String, _ en: String) -> String { lang == .vi ? vi : en }

    /// `live` false: nothing is measured or followed (`--render` draws a fixed sample).
    init(live: Bool = true) {
        self.live = live
        analyzer = Analyzer.standard(lang: .en, full: true)
        explanations = .load(.standard("explain"))
        catalog = .load(.standard("catalog"))
        reloadData()
        guard live else { return }
        notifier.open = { [weak self] in self?.openMenu() }
        // One scan right after launch, so the first menu opening already has numbers. After that only the queue, memory, CPU and
        // heat are looked at: every two seconds, every second while the menu is open.
        Task { @MainActor in self.refresh(); self.lookAtQueue() }
        readLaunchAtLogin()
        schedule()
        follow(NotificationCenter.default, ProcessInfo.thermalStateDidChangeNotification) { $0.lookAtQueue() }
        let workspace = NSWorkspace.shared.notificationCenter
        follow(workspace, NSWorkspace.accessibilityDisplayOptionsDidChangeNotification) { $0.drawCat() }
        for (gone, back) in [(NSWorkspace.screensDidSleepNotification, NSWorkspace.screensDidWakeNotification),
                             (NSWorkspace.sessionDidResignActiveNotification, NSWorkspace.sessionDidBecomeActiveNotification)] {
            follow(workspace, gone) { $0.unseen = true; $0.drawCat() }
            follow(workspace, back) { $0.unseen = false; $0.drawCat() }
        }
        follow(DistributedNotificationCenter.default(), Notification.Name("com.apple.screenIsLocked")) { $0.unseen = true; $0.drawCat() }
        follow(DistributedNotificationCenter.default(), Notification.Name("com.apple.screenIsUnlocked")) { $0.unseen = false; $0.drawCat() }
    }

    private func follow(_ center: NotificationCenter, _ name: Notification.Name, _ act: @escaping @MainActor (HogModel) -> Void) {
        observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in if let self { act(self) } }
        })
    }

    // MARK: Watching the queue

    private func schedule() {
        timer?.invalidate()
        let t = Timer(timeInterval: menuOpen ? 1 : 2, repeats: true) { [weak self] _ in Task { @MainActor in self?.tick() } }
        t.tolerance = menuOpen ? 0.1 : 0.5
        RunLoop.main.add(t, forMode: .common)  // also while a menu or a scroll is tracked
        timer = t
    }

    private func tick() {
        // SwiftUI does not promise `onAppear` either: a menu that is on show and that nobody follows would stand still. Really on show: one that is only kept somewhere would cost a scan and a look every second.
        if !menuOpen, let window = menuWindow, window.isVisible, window.occlusionState.contains(.visible) {
            refresh()
            return menu(open: true)
        }
        showScan(at: Date())
        // Whether something may be cleaned up is judged by the last scan: while the menu stays open, that one must not get old.
        if menuOpen, !scanning, let scan, Date().timeIntervalSince(scan.takenAt) > Self.scanIsGoodS { refresh() }
        lookAtQueue()
    }
    static let scanIsGoodS = 60.0

    /// The menu was opened or closed: look at once, then more often or less.
    func menu(open: Bool) {
        guard open != menuOpen else { return }
        menuOpen = open
        // At once, from what is known: the look that follows takes a moment, and the first frame must not show a minute-old queue.
        if open {
            openedAt = Date()
            LineIcon.forget()
            measureScreen()
            (reason, looksSince) = (SteadyReason(), openedAt)
            blocks.open()
            // Sorted by the last scan, and once more when the one that began with the menu is back.
            usageOrder.sort(menuScan?.usage, by: sort)
            usageOrder.sortWithTheNextScan()
            rebuildMenu()
        } else {
            (board.opened, board.showsAll, question, openMeter) = (nil, false, nil, nil)
            // Its gates were asked for the machine as it was: nobody comes back to that question later.
            if !stopRunning { stopPlan = nil }
        }
        schedule()
        lookAtQueue()
    }

    private func measureScreen() {
        let height = (menuWindow?.screen ?? NSScreen.main).map { $0.visibleFrame.height - Theme.s3 } ?? .infinity
        if tallest != height { tallest = height }
    }

    private func lookAtQueue() {
        // The second: a menu that just opened may not be on the screen yet.
        if menuOpen, menuWindow?.isVisible != true, Date().timeIntervalSince(openedAt) > 1 { return menu(open: false) }
        if menuOpen { measureScreen() }
        guard !looking else {
            lookAgain = true
            // Looking hangs: the numbers stand still, and the menu has to say so.
            if queueTrouble(at: Date())?.hidesJobs == true { rebuildMenu() }
            return
        }
        looking = true
        let watch = watch, lang = lang
        Task { @MainActor in
            let seen = await watch.look(lang: lang)
            self.looking = false
            self.take(seen, at: Date())
            if self.lookAgain { self.lookAgain = false; self.lookAtQueue() }
        }
    }

    func take(_ seen: QueueWatch.Look, at now: Date) {
        (lastLook, queueUnreadable) = (now, seen.unreadable)
        if board.queue != seen.queue { board.queue = seen.queue }
        if menuOpen { board.at = now }
        if offUntil != seen.queue.offUntil { offUntil = seen.queue.offUntil }
        let down = keeperGone.add(seen.keeperDown, at: now)
        if keeperDown != down { keeperDown = down }
        rebuildMenu(at: now)
        let all = queue.paused + queue.running + queue.waiting, commands = Dictionary(all.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        locks.add(all, at: now)
        showLocks(at: now)
        for (id, request) in board.asked {
            switch request.answer(queue, at: now, lang) {
            case .pending: continue
            case .done(let words): if let words { toast = Toast(text: words) }
            case .unheard: toast = Toast(text: MenuText.unheard(lang), failed: true)
            }
            board.asked[id] = nil
        }
        if let id = board.opened, commands[id] == nil { board.opened = nil }
        if case .stopJob(let id)? = question, commands[id] == nil { question = nil }

        if let l = seen.load { load.add(l, at: now) }
        full.add(!seen.queue.accepting, at: now)
        (pressure, thermal) = (seen.pressure, SystemReader.thermalNow())
        drawCat()
        guard live else { return }  // a render asks for nothing and tells nobody
        if !queue.isEmpty { notifier.prepare() }
        notifier.add(seen.news, lang, now: now)
    }

    /// What rests now. The buttons come back by themselves, not only with the next look.
    private func showLocks(at now: Date) {
        applyLocks(at: now)
        guard live, !board.locked.isEmpty || board.isHeld || cleanHeld else { return }
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(QueueLocks.holdS + 0.02))
            self.applyLocks(at: Date())
        }
    }

    private func applyLocks(at now: Date) {
        let locked = locks.locked(at: now), held = blocks.holdsQueue(at: now) || queueTrouble(at: now)?.hidesJobs == true, clean = blocks.holdsClean(at: now)
        if board.locked != locked { board.locked = locked }
        if board.isHeld != held { board.isHeld = held }
        if cleanHeld != clean { cleanHeld = clean }
    }

    private func queueTrouble(at now: Date) -> QueueTrouble? { live ? .find(lastLook: lastLook, since: looksSince, unreadable: queueUnreadable, keeperDown: keeperDown, at: now) : nil }

    /// A button on a job's line. What loses work asks once more first.
    func press(_ b: QueueButton, _ id: Int32) {
        guard !board.rests(id) else { return }
        // By the button and not by the job as it is by now: what the button said is what the person agreed to.
        if b.losesWork { question = .stopJob(id) } else { ask(b.ask, id, inLineOnly: b.ask == .cancel) }
    }

    /// The person agreed to stop it.
    func confirmStopJob(_ id: Int32) {
        question = nil
        ask(.cancel, id)
    }

    /// Writing is off the main thread too: while the machine swaps, one small file may take seconds.
    private func ask(_ what: QueueControl.Ask, _ id: Int32, inLineOnly: Bool = false) {
        if toast?.failed == true { toast = nil }
        guard let job = menu?.queue.job(id) else { return }
        board.asked[id] = JobRequest(what, job, inLineOnly: inLineOnly, at: Date())
        let control = control
        Task { @MainActor in
            let (isSent, isThere) = await Task.detached { (control.ask(what, id, inLineOnly: inLineOnly), control.knows(id)) }.value
            // Over by itself in that very moment: the next look says so, and nothing went wrong.
            guard !isSent, isThere else { return }
            board.asked[id] = nil
            toast = Toast(text: MenuText.notSent(lang), failed: true)
        }
    }

    /// The switch in the settings: with commands waiting or paused, it says first what will happen to them.
    func askCoordinating(_ on: Bool) {
        if !on, queue.offWarning(lang) != nil { question = .turnOff } else { setCoordinating(on) }
    }

    func setCoordinating(_ on: Bool) {
        question = nil
        if toast?.failed == true { toast = nil }
        offUntil = on ? nil : Date().addingTimeInterval(3600)  // shown at once; the next look says how it really is
        board.queue.offUntil = offUntil
        let control = control
        Task { @MainActor in
            let done = await Task.detached { on ? control.turnOn() : control.turnOff(minutes: 60) }.value
            if !done {
                toast = Toast(text: on ? t("Không bật lại được queue. Thử lại.", "Could not switch the queue on again. Try again.")
                    : t("Không tắt được. Queue vẫn đang chạy.", "Could not switch it off. The queue is still on."), failed: true)
            }
            lookAtQueue()
        }
    }

    /// From a notification: opens the menu, and leaves it alone when it is open already.
    func openMenu() { if !menuOpen { cat.openMenu() } }

    // MARK: The cat

    private func drawCat() {
        let tone: CatRunner.Tone = !coloredIcon ? .normal : full.value || pressure == .critical || thermal == .critical ? .full
            : pressure == .warn || thermal == .serious ? .warn : .normal
        let runs = catRuns && !unseen && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        // Steps of a tenth: a change nobody can see is not worth sending to the window server.
        let new = CatRunner.Look(badge: queue.inLine.count, tone: tone, pace: runs ? (CatRunner.pace(load: load.value) * 10).rounded() / 10 : 0)
        let attached = live && cat.attach(), old = look, was = catAttached
        guard new != old || attached != was else { return }
        (look, catAttached) = (new, attached)
        cat.show(new, words: catWords)
        // A new picture behind the cat costs far more than a new pace (the menu bar takes a snapshot of it): only when it differs.
        guard new.badge != old.badge || new.tone != old.tone || attached != was else { return }
        label = attached ? CatIcon.blank : CatIcon.image(phase: CatIcon.standing, badge: new.badge, tint: new.tone == .full ? .systemRed : new.tone == .warn ? .systemOrange : nil)
        label.accessibilityDescription = catWords
    }

    /// What the cat says, for someone who cannot see it.
    var catWords: String {
        let speed = "hog, " + t("máy đang dùng \(Int((load.value * 100).rounded())) % sức", "machine at \(Int((load.value * 100).rounded())) %")
        let line = queue.inLine.isEmpty ? "" : t(", \(queue.inLine.count) job đang chờ", ", \(queue.inLine.count) waiting")
        return speed + line + (queue.accepting ? "" : ". " + queue.headline(lang))
    }

    func reloadData() {
        // Full analysis: "Đang chạy" and "Tất cả" list every readable process.
        analyzer = Analyzer.standard(lang: lang, full: true)
        explanations = .load(.standard("explain"))
        catalog = .load(.standard("catalog"))
    }

    /// Menu opened: show the last scan at once and scan again in the background. Not while one is on its way, unless that one hangs.
    func refresh() {
        guard let turn = scans.begin(at: Date()) else { return }
        (scanning, scanAgain) = (true, false)
        showScan(at: Date())
        blocks.scanning(true, at: Date())
        applyLocks(at: Date())
        let analyzer = self.analyzer, catalog = self.catalog, notices = self.notices, queue = self.queue, before = menuScan
        Task.detached(priority: .userInitiated) {
            let scan = Scanner().scan()
            let snapshot = analyzer.analyze(scan), overview = Overview.make(snapshot, catalog: catalog)
            // Here, not on the main thread: it walks through every process of the scan, and asks the disk where the sessions' folders are.
            let menuScan = MenuScan.make(snapshot, overview: overview, catalog: catalog, notices: notices, queue: queue, policy: QueuePolicy.load().policy, before: before)
            await MainActor.run {
                let now = Date(), counts = self.scans.end(turn)
                self.showScan(at: now)
                // Another one began because this one hung: what it brings now is old.
                guard counts else { return }
                (self.scan, self.snapshot, self.overview, self.menuScan) = (scan, snapshot, overview, menuScan)
                self.scanning = false
                self.usageOrder.scanned(menuScan.usage, by: self.sort)
                self.blocks.scanning(false, at: now)
                self.rebuildMenu(at: now)
                self.showLocks(at: now)
                if self.scanAgain { self.scanAgain = false; self.refresh() }
            }
        }
    }

    private func showScan(at now: Date) {
        let (can, late) = (scans.canBegin(at: now), scans.isLate(at: now))
        if canScan != can { canScan = can }
        if scanLate != late { scanLate = late }
    }

    /// Shows a scene as it is (`--render`): what HogCore made of a machine at some moment, kept in a file.
    func show(_ scene: MenuModel) {
        isFixed = true
        menu = scene
        board.at = scene.takenAt
        if usageOrder.ids.isEmpty { usageOrder.sort(scene.usage, by: sort) }
    }

    /// The page from what is known now: the last scan and the last look at the queue. While the menu is closed nobody reads it, and its clocks would make it a new one
    /// every two seconds: it is made when the menu opens, and from then on with every look.
    private func rebuildMenu(at now: Date = Date()) {
        guard !isFixed, menuOpen || menu == nil else { return }
        // Before the first look there is no queue to show; when it takes too long, that is what the menu says.
        let trouble = queueTrouble(at: now)
        guard lastLook != nil || trouble != nil else { return }
        var made = MenuModel.make(scan: menuScan, queue: queue, trouble: trouble, keeperDown: keeperDown, showsSmall: showsSmall, at: now, lang: lang)
        made.queue.commonReason = reason.add(made.queue.commonReason, at: now)
        if menu != made { menu = made }
        // A question about something that is gone would come up again by itself with a later scan; and there is nothing left to ask about something that is in use again.
        if case .clean(let id)? = question, !made.cleanups.offered.contains(where: { $0.id == id }) {
            question = nil
            toast = Toast(text: made.cleanups.first { $0.id == id }.map { MenuText.notCleaned($0.name, lang) } ?? MenuText.label(.gone, lang), failed: true)
        }
        let top = made.usage.map { Array(usageRows($0).prefix(UsageModule.shown)) } ?? []
        blocks.add(MenuLayout(made, chosen: .init(meter: openMeter, usage: openUsage, clean: openClean, job: board.opened, allJobs: board.showsAll, sort: sort), top: top, shown: UsageModule.shown), at: now)
        showLocks(at: now)
    }

    // MARK: "Đang chạy"

    /// The lines of "Đang chạy", in the order kept since the menu opened; a line that came later stands after them.
    func usageRows(_ usage: MenuUsage) -> [MenuUsage.Row] { usageOrder.rows(usage, by: sort) }

    func sort(by column: MenuUsage.Sort) {
        if sort != column { sort = column }
        usageOrder.sort(menu?.usage, by: column)
    }

    /// "Xem N job nữa", and the way back. Lines come or go right under the pointer, so the buttons rest from this press on: the next look at the queue may be a second away.
    func showJobs(all: Bool) {
        board.showsAll = all
        rebuildMenu()
    }

    /// "Quét lại": new numbers, and the list in their order once they are here.
    func rescan() {
        usageOrder.sortWithTheNextScan()
        refresh()
    }

    func toggleUsage(_ id: String) { openUsage = openUsage == id ? nil : id }

    /// The line of a process, for its page: the row it stands in and what the scan knows of it.
    func usageLine(_ row: String, _ line: String, item: String? = nil) -> (row: MenuUsage.Row, entry: Overview.Entry)? { menu?.usage?.line(line, in: row, item: item) }

    func glossary(_ id: String) -> GlossaryEntry? { explanations.glossary[id] }

    // MARK: Stop

    var stopper: Stopper { Stopper(catalog: catalog, lang: lang) }

    func plan(_ item: String) -> StopPlan? {
        let analyzer = self.analyzer
        guard let scan, let snapshot,
              let resolved = try? stopper.resolve(item, in: snapshot, scan: scan, itemFor: { analyzer.item(forPid: $0, in: scan) }) else { return nil }
        return stopper.plan(resolved.identity, item: resolved.item, snapshot: snapshot, scan: scan)
    }

    /// By its PID and nothing else: as a word to `resolve` the same number would first be looked for among the ports.
    private func plan(pid: Int32) -> StopPlan? {
        let analyzer = self.analyzer
        guard let scan, let snapshot,
              let resolved = try? stopper.resolve(pid: pid, in: snapshot, scan: scan, itemFor: { analyzer.item(forPid: $0, in: scan) }) else { return nil }
        return stopper.plan(resolved.identity, item: resolved.item, snapshot: snapshot, scan: scan)
    }

    /// "Tắt…" / "Cách đóng" for one thing: builds the plan (gates G1, G2, G6, G7) and shows the sheet. Nothing runs yet.
    func prepareStop(_ e: Overview.Entry) {
        stopPlan = e.itemId.map(plan) ?? e.pids.first.flatMap(plan(pid:))
        if stopPlan == nil { toast = Toast(text: MenuText.label(.gone, lang), failed: true) }
    }

    /// The person agreed in the sheet: execute (G3, G4, G5, G8 inside HogCore).
    func confirmStop() { if let plan = stopPlan { execute(plan) } }

    private func execute(_ plan: StopPlan) {
        guard let scan else { return }
        stopRunning = true
        let stopper = self.stopper, analyzer = self.analyzer, lang = lang
        Task.detached {
            let result = FreshLook.take(after: scan, analyzer).carryOut(plan, stopper)
            await MainActor.run {
                self.stopRunning = false
                // The menu was closed meanwhile: what is left to ask belongs to a page nobody looks at.
                guard self.menuOpen else { self.stopPlan = nil; return }
                let outcome: Stopper.Outcome
                switch result {
                case .success(let o): outcome = o
                case .failure(.blocked(let g)): outcome = .blocked(g)
                case .failure: (self.stopPlan, self.page) = (nil, .main); self.toast = Toast(text: MenuText.notCleaned(plan.label, lang), failed: true); self.refresh(); return
                }
                switch outcome {
                case .done(let m): self.stopPlan = nil; self.toast = Toast(text: m); self.page = .main; self.refresh()
                case .needsNewPlan(let k): self.stopPlan = k  // G4: a new plan, a new "yes"
                case .manual: self.stopPlan = plan
                case .blocked(let g): self.toast = Toast(text: g.reason, failed: true); self.stopPlan = nil; self.page = .main
                case .failed(let m): self.toast = Toast(text: m, failed: true); self.stopPlan = nil; self.page = .main
                }
            }
        }
    }

    // MARK: "Nên tắt"

    /// "Tắt" on a line. What loses nothing is done at once; everything else asks first, and says what is lost.
    func clean(_ id: String) {
        guard cleaning == nil, !cleanHeld, let c = menu?.cleanups.offered.first(where: { $0.id == id }) else { return }
        if c.losesNothing, !c.manual { runClean(id) } else { question = .clean(id) }
    }

    /// One plan for each thing the line stands for, and every plan through the gates (`CleanPlans`): what passes goes, one after the other; for the first that does not, its sheet opens
    /// with the reason.
    func runClean(_ id: String) {
        question = nil
        guard cleaning == nil, let c = menu?.cleanups.offered.first(where: { $0.id == id }), !c.manual, let scan else { return }
        let plans = CleanPlans(c, c.itemIds.compactMap { plan($0) })
        guard !plans.ready.isEmpty else {
            if let held = plans.held.first { stopPlan = held } else { toast = Toast(text: MenuText.label(.gone, lang), failed: true) }
            return
        }
        cleaning = id
        let stopper = self.stopper, analyzer = self.analyzer, lang = lang
        Task.detached {
            var tally = CleanTally()
            let look = FreshLook.take(after: scan, analyzer)
            for plan in plans.ready { tally.add(plan, look.carryOut(plan, stopper)) }
            tally.hold(plans.held)
            let result = tally
            await MainActor.run {
                self.cleaning = nil
                if self.menuOpen {
                    // Not in the place of a question the person is reading.
                    if self.stopPlan == nil, self.question == nil { self.stopPlan = result.next }
                    if let words = result.words(c, lang) { self.toast = Toast(text: words.text, failed: words.failed) }
                }
                if result.done > 0 || result.hasChanged { self.refresh() }
            }
        }
    }

    /// Nobody has to press it away: it lies over lines that have buttons.
    private func fadeToast() {
        toastEnd?.cancel()
        guard live, toast != nil else { return }
        toastEnd = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(Self.toastS))
            if !Task.isCancelled { self?.toast = nil }
        }
    }

    // MARK: Share

    /// "Chép thông tin": `hog.share/1` to the clipboard, to paste into a chat with Claude. hog sends nothing.
    func copyShare(_ e: Overview.Entry) {
        guard let info = shareInfo(e) else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(info.text(lang), forType: .string)
        copied = e.id
    }

    /// What an entry runs, cleaned like "Chép thông tin" (no directories, users, hosts or secrets): safe in a screenshot.
    func command(_ e: Overview.Entry) -> String? { shareInfo(e)?.item.args }

    private func shareInfo(_ e: Overview.Entry) -> ShareInfo? {
        guard let scan else { return nil }
        let item = e.itemId.flatMap { id in snapshot?.items.first { $0.id == id } } ?? e.pids.first.flatMap { analyzer.item(forPid: $0, in: scan) }
        return item.map { ShareInfo.make($0, scan: scan) }
    }

    // MARK: Settings

    /// macOS keeps it, and asking takes a while: read when the settings open, not whenever they are drawn.
    @Published private(set) var launchAtLogin = false

    private func readLaunchAtLogin() {
        guard live else { return }
        Task { @MainActor in
            let on = await Task.detached { SMAppService.mainApp.status == .enabled }.value
            if launchAtLogin != on { launchAtLogin = on }
        }
    }

    func setLaunchAtLogin(_ on: Bool) {
        launchAtLogin = on
        do { if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() } }
        catch { toast = Toast(text: t("Không đổi được \"mở cùng máy\": \(error.localizedDescription)", "Could not change \"open at login\": \(error.localizedDescription)"), failed: true) }
        readLaunchAtLogin()
    }
}

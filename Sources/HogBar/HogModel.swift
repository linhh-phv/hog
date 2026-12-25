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
    /// What a person just asked of a command, until it shows.
    @Published var asked: [Int32: (what: QueueControl.Ask, at: Date)] = [:]
    /// Lines whose buttons rest for a moment (`QueueLocks`).
    @Published var locked: Set<Int32> = []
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
    /// The lines of "Đang chạy" in the order they were in when the menu opened. Numbers change every second and the order with them: a list that sorts itself under the
    /// pointer cannot be read or pressed. So it is sorted when the menu opens, when a column head or "Quét lại" is pressed, and never in between.
    @Published private(set) var usageOrder: [String] = []
    /// The opened number, the opened line of "Đang chạy" and of "Nên dọn": one of each. They are remembered by id, so a new scan does not close them.
    @Published var openMeter: String?
    @Published var openUsage: String?
    @Published var openClean: String?
    /// The module at the top of the scrolled part, and where the jump bar sends it.
    @Published var section: String? = "run"
    /// How high the main page is: the other pages are as high, so that going there and back does not resize the menu.
    var mainHeight: CGFloat = 0
    @Published var search = ""
    @Published var stopPlan: StopPlan?
    @Published var stopRunning = false
    /// What is being cleaned away right now: its button rests.
    @Published private(set) var cleaning: String?
    /// What came of the last thing a person pressed; on every page, until the menu opens again.
    struct Toast: Equatable { var text: String; var failed = false }
    @Published var toast: Toast?
    /// Entry whose info was just copied (the button shows "Copied").
    @Published var copied: String?

    @Published var langSetting: String = UserDefaults.standard.string(forKey: "lang") ?? LangSetting.system.rawValue {
        didSet { UserDefaults.standard.set(langSetting, forKey: "lang"); reloadData(); refresh() }
    }
    @Published var coloredIcon: Bool = UserDefaults.standard.object(forKey: "coloredIcon") as? Bool ?? true {
        didSet { UserDefaults.standard.set(coloredIcon, forKey: "coloredIcon"); drawCat() }
    }
    @Published var catRuns: Bool = UserDefaults.standard.object(forKey: "catRuns") as? Bool ?? true {
        didSet { UserDefaults.standard.set(catRuns, forKey: "catRuns"); drawCat() }
    }
    /// "Nên dọn" also lists what is hardly worth the press (under 50 MB).
    @Published var showsSmall: Bool = UserDefaults.standard.object(forKey: "showsSmall") as? Bool ?? true {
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

    private var scan: Scan?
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
        let t = Timer(timeInterval: menuOpen ? 1 : 2, repeats: true) { [weak self] _ in Task { @MainActor in self?.lookAtQueue() } }
        t.tolerance = menuOpen ? 0.1 : 0.5
        RunLoop.main.add(t, forMode: .common)  // also while a menu or a scroll is tracked
        timer = t
    }

    /// The menu was opened or closed: look at once, then more often or less.
    func menu(open: Bool) {
        guard open != menuOpen else { return }
        menuOpen = open
        // At once, from what is known: the look that follows takes a moment, and the first frame must not show a minute-old queue.
        if open { openedAt = Date(); measureScreen(); rebuildMenu(); sortUsage() } else { (board.opened, question, openMeter) = (nil, nil, nil) }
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
        guard !looking else { lookAgain = true; return }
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
        if board.queue != seen.queue { board.queue = seen.queue }
        if menuOpen { board.at = now }
        if offUntil != seen.queue.offUntil { offUntil = seen.queue.offUntil }
        let down = keeperGone.add(seen.keeperDown, at: now)
        if keeperDown != down { keeperDown = down }
        rebuildMenu()
        let all = queue.paused + queue.running + queue.waiting, commands = Dictionary(all.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        locks.add(all, at: now)
        showLocks(at: now)
        var unheard = false
        let still = board.asked.filter { id, ask in
            guard let c = commands[id] else { return false }
            let waits = switch ask.what {
            case .cancel: true
            case .first, .ahead: if case .waiting = c.state { !c.isWanted } else { false }
            case .resume: c.state == .paused
            }
            guard waits, now.timeIntervalSince(ask.at) >= 15 else { return waits }
            unheard = true
            return false
        }
        if still.count != board.asked.count { board.asked = still }
        if unheard { toast = Toast(text: t("Lệnh chưa làm theo yêu cầu vừa bấm. Chờ vài giây rồi thử lại.", "The command has not done what was asked. Try again in a few seconds."), failed: true) }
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

    /// The buttons come back by themselves, not only with the next look.
    private func showLocks(at now: Date) {
        let locked = locks.locked(at: now)
        if board.locked != locked { board.locked = locked }
        guard live, !locked.isEmpty else { return }
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(QueueLocks.holdS + 0.02))
            let now = Date(), locked = self.locks.locked(at: now)
            if self.board.locked != locked { self.board.locked = locked }
        }
    }

    /// A button on a job's line. What loses work asks once more first.
    func press(_ b: QueueButton, _ id: Int32) {
        guard !board.locked.contains(id) else { return }
        if b.losesWork { question = .stopJob(id) } else { ask(b.ask, id) }
    }

    /// The person agreed to stop it.
    func confirmStopJob(_ id: Int32) {
        question = nil
        ask(.cancel, id)
    }

    /// Writing is off the main thread too: while the machine swaps, one small file may take seconds.
    private func ask(_ what: QueueControl.Ask, _ id: Int32) {
        if toast?.failed == true { toast = nil }
        board.asked[id] = (what, Date())
        let control = control
        Task { @MainActor in
            guard await !Task.detached(operation: { control.ask(what, id) }).value else { return }
            board.asked[id] = nil
            toast = Toast(text: t("Không gửi được yêu cầu tới lệnh này. Thử lại.", "Could not send the request to this command. Try again."), failed: true)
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
                toast = Toast(text: on ? t("Không bật lại được phần điều phối. Thử lại.", "Could not switch the coordination on again. Try again.")
                    : t("Không tạm ngưng được. hog vẫn đang điều phối.", "Could not switch it off. hog is still coordinating."), failed: true)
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
        let line = queue.inLine.isEmpty ? "" : t(", \(queue.inLine.count) lệnh đang chờ", ", \(queue.inLine.count) waiting")
        return speed + line + (queue.accepting ? "" : ". " + queue.headline(lang))
    }

    func reloadData() {
        // Full analysis: "Đang chạy" and "Tất cả" list every readable process.
        analyzer = Analyzer.standard(lang: lang, full: true)
        explanations = .load(.standard("explain"))
        catalog = .load(.standard("catalog"))
    }

    /// Menu opened: show the last scan at once and scan again in the background.
    func refresh() {
        guard !scanning else { return }
        scanning = true
        let analyzer = self.analyzer, catalog = self.catalog, notices = self.notices, queue = self.queue
        Task.detached(priority: .userInitiated) {
            let scan = Scanner().scan()
            let snapshot = analyzer.analyze(scan), overview = Overview.make(snapshot, catalog: catalog)
            // Here, not on the main thread: it walks through every process of the scan, and asks the disk where the sessions' folders are.
            let menuScan = MenuScan.make(snapshot, overview: overview, catalog: catalog, notices: notices, queue: queue, policy: QueuePolicy.load().policy)
            await MainActor.run {
                (self.scan, self.snapshot, self.overview, self.menuScan) = (scan, snapshot, overview, menuScan)
                self.rebuildMenu()
                self.scanning = false
            }
        }
    }

    /// Shows a scene as it is (`--render`): what HogCore made of a machine at some moment, kept in a file.
    func show(_ scene: MenuModel) {
        isFixed = true
        menu = scene
        board.at = scene.takenAt
        if usageOrder.isEmpty { sortUsage() }
    }

    /// The page from what is known now: the last scan and the last look at the queue. While the menu is closed nobody reads it, and its clocks would make it a new one
    /// every two seconds: it is made when the menu opens, and from then on with every look.
    private func rebuildMenu() {
        guard !isFixed, menuOpen || menu == nil else { return }
        let made = MenuModel.make(scan: menuScan, queue: queue, keeperDown: keeperDown, showsSmall: showsSmall, at: Date(), lang: lang)
        if menu != made { menu = made }
        if usageOrder.isEmpty, menu?.usage != nil { sortUsage() }
    }

    // MARK: "Đang chạy"

    /// The lines of "Đang chạy", in the order kept since the menu opened; a line that came later stands after them.
    func usageRows(_ usage: MenuUsage) -> [MenuUsage.Row] {
        let place = Dictionary(usageOrder.enumerated().map { ($1, $0) }, uniquingKeysWith: { a, _ in a })
        let known = usage.rows.filter { place[$0.id] != nil }.sorted { (place[$0.id] ?? 0) < (place[$1.id] ?? 0) }
        return known + usage.sorted(by: sort).filter { place[$0.id] == nil }
    }

    func sort(by column: MenuUsage.Sort) {
        if sort != column { sort = column }
        sortUsage()
    }

    func sortUsage() {
        let order = menu?.usage?.sorted(by: sort).map(\.id) ?? []
        if usageOrder != order { usageOrder = order }
    }

    /// "Quét lại": new numbers, and the list in their order.
    func rescan() {
        usageOrder = []
        refresh()
    }

    func toggleUsage(_ id: String) { openUsage = openUsage == id ? nil : id }

    /// The line of a process, for its page: the row it stands in and what the scan knows of it.
    func usageLine(_ row: String, _ line: String) -> (row: MenuUsage.Row, entry: Overview.Entry)? {
        guard let usage = menu?.usage, let r = (usage.rows + [usage.system].compactMap { $0 }).first(where: { $0.id == row }),
              let e = r.lines.first(where: { $0.id == line })?.entry else { return nil }
        return (r, e)
    }

    func glossary(_ id: String) -> GlossaryEntry? { explanations.glossary[id] }

    // MARK: Stop

    var stopper: Stopper { Stopper(catalog: catalog, lang: lang) }

    /// A stop target for an entry: its item, else its first process.
    func target(_ e: Overview.Entry) -> String { e.itemId ?? e.pids.first.map(String.init) ?? e.id }

    func plan(_ target: String) -> StopPlan? {
        let analyzer = self.analyzer
        guard let scan, let snapshot,
              let resolved = try? stopper.resolve(target, in: snapshot, scan: scan, itemFor: { analyzer.item(forPid: $0, in: scan) }) else { return nil }
        return stopper.plan(resolved.identity, item: resolved.item, snapshot: snapshot, scan: scan)
    }

    /// "Dừng…" / "Cách đóng" for one thing: builds the plan (gates G1, G2, G6, G7) and shows the sheet. Nothing runs yet.
    func prepareStop(_ target: String) { stopPlan = plan(target) }

    /// The person agreed in the sheet: execute (G3, G4, G5, G8 inside HogCore).
    func confirmStop() { if let plan = stopPlan { execute(plan) } }

    private func execute(_ plan: StopPlan) {
        guard let scan else { return }
        stopRunning = true
        let stopper = self.stopper
        Task.detached {
            let outcome = stopper.execute(plan, scan: scan)
            await MainActor.run {
                (self.stopRunning, self.cleaning) = (false, nil)
                switch outcome {
                case .done(let m): self.stopPlan = nil; self.toast = Toast(text: m); self.page = .main; self.refresh()
                case .needsNewPlan(let k): self.stopPlan = k  // G4: a new plan, a new "yes"
                case .manual: self.stopPlan = plan
                case .blocked(let g): self.toast = Toast(text: "\(g.gate): \(g.reason)", failed: true); self.stopPlan = nil; self.page = .main
                case .failed(let m): self.toast = Toast(text: m, failed: true); self.stopPlan = nil; self.page = .main
                }
            }
        }
    }

    // MARK: "Nên dọn"

    /// "Dọn" on a line. What loses nothing is done at once; everything else asks first, and says what is lost.
    func clean(_ id: String) {
        guard cleaning == nil, let c = menu?.cleanups.first(where: { $0.id == id }) else { return }
        if c.losesNothing { runClean(id) } else { question = .clean(id) }
    }

    /// One press spares the question, never the gates: when one of them is not passed, or wants a "yes", its sheet opens with the reason. A line of several small things
    /// is as many plans, and every one of them goes through the gates.
    func runClean(_ id: String) {
        question = nil
        guard let c = menu?.cleanups.first(where: { $0.id == id }), !c.manual else { return }
        let plans = c.itemIds.compactMap { plan($0) }
        guard !plans.isEmpty else {
            toast = Toast(text: MenuText.label(.gone, lang), failed: true)
            return
        }
        if let held = plans.first(where: { $0.blocked != nil || $0.askFirst != nil || $0.action == .manual }) { stopPlan = held; return }
        cleaning = id
        guard plans.count > 1 else { execute(plans[0]); return }
        executeAll(plans, c)
    }

    /// Several small things at one press: each as its own plan, one after the other, and one line about all of them at the end.
    private func executeAll(_ plans: [StopPlan], _ c: MenuCleanup) {
        guard let scan else { cleaning = nil; return }
        stopRunning = true
        let stopper = self.stopper, lang = lang
        Task.detached {
            var failed: String?, done = 0
            for plan in plans {
                switch stopper.execute(plan, scan: scan) {
                case .done: done += 1
                case .blocked(let g): failed = "\(g.gate): \(g.reason)"
                case .failed(let m): failed = m
                case .needsNewPlan, .manual: failed = plan.label
                }
            }
            let outcome = (failed, done)
            await MainActor.run {
                (self.stopRunning, self.cleaning) = (false, nil)
                self.toast = outcome.0.map { Toast(text: $0, failed: true) } ?? Toast(text: MenuText.cleaned(c.name, bytes: c.bytes, lang))
                if outcome.1 > 0 { self.refresh() }
            }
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

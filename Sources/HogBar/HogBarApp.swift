import AppKit
import HogCore
import SwiftUI

/// Menu bar app. `HogBar --render <dir> [--sample] [--lang vi|en]` writes PNGs of every page (light, and dark for the
/// main page) for comparing with the approved mock (docs/design/compact/screens.html) and exits.
@main
struct HogBarApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate
    @StateObject private var model = HogModel(live: !CommandLine.arguments.contains("--render"))

    var body: some Scene {
        MenuBarExtra {
            MenuView().environmentObject(model).environmentObject(model.board)
                .background(WindowReader { model.menuWindow = $0 })
                .onAppear { model.page = .main; model.toast = nil; model.copied = nil; model.refresh(); model.menu(open: true) }
                .onDisappear { model.menu(open: false) }
        } label: {
            Image(nsImage: model.label)
        }
        .menuBarExtraStyle(.window)
    }
}

/// Tells which window a view is drawn in.
struct WindowReader: NSViewRepresentable {
    let found: @MainActor (NSWindow) -> Void

    final class Probe: NSView {
        var found: (@MainActor (NSWindow) -> Void)?
        override func viewDidMoveToWindow() { if let window { found?(window) } }
    }

    func makeNSView(context: Context) -> Probe {
        let v = Probe()
        v.found = found
        return v
    }

    func updateNSView(_ v: Probe, context: Context) {}
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)  // no Dock icon (LSUIElement in the bundle does the same)
        let args = CommandLine.arguments
        if let i = args.firstIndex(of: "--render"), i + 1 < args.count {
            Task { @MainActor in
                await Renderer.render(to: URL(fileURLWithPath: args[i + 1]), sample: args.contains("--sample"))
                exit(0)
            }
        }
    }
}

@MainActor
enum Renderer {
    static func render(to dir: URL, sample: Bool) async {
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        Theme.offscreen = true
        let model = HogModel(live: false)
        if let i = CommandLine.arguments.firstIndex(of: "--lang"), i + 1 < CommandLine.arguments.count {
            model.overrideLang = Lang(rawValue: CommandLine.arguments[i + 1])
        }
        let snapshot: Snapshot
        if sample {
            snapshot = Self.sampleSnapshot(lang: model.lang)
        } else {
            let analyzer = Analyzer.standard(lang: model.lang, full: true)
            snapshot = await Task.detached { analyzer.analyze(Scanner().scan()) }.value
        }
        model.load(snapshot)
        model.scanning = false
        writeCat(dir)
        if sample {
            let first = HogModel(live: false)  // before the first scan is done
            first.overrideLang = model.overrideLang
            first.scanning = true
            first.take(Self.sampleQueue(lang: model.lang, few: true), at: Self.sampleNow)
            first.board.at = Self.sampleNow
            write(first, dir, "menu-queue-first-light")
            model.take(Self.sampleQueue(lang: model.lang, few: true), at: Self.sampleNow)
            model.board.at = Self.sampleNow
        }

        write(model, dir, "menu-main-light")
        write(model, dir, "menu-main-dark", dark: true)
        if let g = model.overview?.groups.first(where: { $0.kind == .project }) {
            model.expanded = [g.id]
            write(model, dir, "menu-project-light")
            model.expanded = []
            if let e = g.entries.first(where: \.unknown) ?? g.entries.first {
                model.page = .entry(group: g.id, entry: e.id)
                write(model, dir, "menu-entry-light")
            }
        }
        if let c = model.overview?.cleanups.first(where: { $0.whyKind == .heavy }) {
            model.open(c)
            write(model, dir, "menu-cleanup-entry-light")
        }
        // Something hog knows (catalog): explained, no "Chép thông tin".
        if let c = model.overview?.cleanups.first(where: { $0.whyKind == .idle }) {
            model.open(c)
            write(model, dir, "menu-cleanup-known-light")
        }
        model.page = .all
        write(model, dir, "menu-all-light")
        model.page = .settings
        write(model, dir, "menu-settings-light")
        model.page = .main
        if sample {
            // The queue in every state, on a machine short of memory: one paused, two running, a line; each kind of line opened.
            model.load(Self.sampleSnapshot(lang: model.lang, tight: true))
            model.take(Self.sampleQueue(lang: model.lang), at: Self.sampleNow)
            for (name, id) in [("menu-queue-running-light", 7201), ("menu-queue-paused-light", 7203), ("menu-queue-waiting-light", 7212), ("menu-queue-first-in-line-light", 7211)] as [(String, Int32)] {
                model.board.opened = id
                write(model, dir, name)
            }
            write(model, dir, "menu-queue-waiting-dark", dark: true)
            if let c = model.queue.running.first {
                model.question = .stop(c)
                write(model, dir, "menu-queue-stop-light")
            }
            model.tallest = 640  // a low screen: the middle scrolls, the foot stays
            model.question = nil
            write(model, dir, "menu-queue-low-screen-light")
            model.tallest = .infinity
            model.page = .settings
            model.question = .turnOff
            write(model, dir, "menu-queue-off-ask-light")
            model.question = nil
            model.page = .queue
            write(model, dir, "menu-queue-all-light")
            model.page = .main
            model.toast = .init(text: model.t("Không gửi được yêu cầu tới lệnh này. Thử lại.", "Could not send the request to this command. Try again."), failed: true)
            write(model, dir, "menu-queue-failed-light")
            model.toast = nil
            // The always-on part is gone, and with it whoever looked after one of the commands.
            var alone = Self.sampleQueue(lang: model.lang, few: true)
            alone.keeperDown = true
            alone.queue.running[0].rescued = true
            for s in [-11.0, 0] { model.take(alone, at: Self.sampleNow.addingTimeInterval(s)) }
            model.board.opened = alone.queue.running[0].id
            write(model, dir, "menu-queue-keeper-off-light")
            model.board.opened = nil
            model.load(snapshot)
            var off = Self.sampleQueue(lang: model.lang, few: true)
            off.queue.offUntil = Self.sampleNow.addingTimeInterval(42 * 60)
            model.take(off, at: Self.sampleNow)
            write(model, dir, "menu-queue-off-light")
            model.take(QueueWatch.Look(queue: QueueOverview(), load: 0.2, pressure: .normal), at: Self.sampleNow)
            model.batch = Self.samplePlans(model)
            write(model, dir, "menu-clean-light")
            model.batch = nil
            model.load(Self.sampleSnapshot(lang: model.lang, hot: true))
            write(model, dir, "menu-hot-light")
            model.load(Self.sampleSnapshot(lang: model.lang, calm: true))
            write(model, dir, "menu-calm-light")
        }
        print("rendered to \(dir.path)")
    }

    /// Lays the menu out in a real (off-screen) AppKit window, like the menu bar panel: unlike `ImageRenderer`, this draws
    /// `ScrollView` content. The menu's material is drawn as the window background colour (materials need a screen).
    static func write(_ model: HogModel, _ dir: URL, _ name: String, dark: Bool = false) {
        let view = MenuView().environmentObject(model).environmentObject(model.board)
            .background(Color(nsColor: .windowBackgroundColor))
            .environment(\.colorScheme, dark ? .dark : .light)
        let host = NSHostingView(rootView: view)
        host.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        let size = host.fittingSize
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: .borderless, backing: .buffered, defer: false)
        window.appearance = host.appearance
        window.contentView = host
        host.frame = NSRect(origin: .zero, size: size)
        host.layoutSubtreeIfNeeded()
        guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return }
        host.cacheDisplay(in: host.bounds, to: rep)
        if let png = rep.representation(using: .png, properties: [:]) {
            try? png.write(to: dir.appendingPathComponent("\(name).png"))
        }
    }

    /// The cat as the menu bar shows it, four times its size — running (four poses) and, last, standing still: a quiet machine, two
    /// waiting, full, and hot, on a light and a dark bar.
    static func writeCat(_ dir: URL) {
        let looks: [(badge: Int, tint: NSColor?)] = [(0, nil), (2, nil), (12, .systemRed), (0, .systemOrange)]
        let s: CGFloat = 4, cell = NSSize(width: 46 * s, height: 26 * s), poses = [0.0, 0.25, 0.5, 0.75, CatIcon.standing]
        let size = NSSize(width: cell.width * CGFloat(poses.count), height: cell.height * CGFloat(looks.count) * 2)
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width), pixelsHigh: Int(size.height), bitsPerSample: 8, samplesPerPixel: 4,
                                         hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
              let context = NSGraphicsContext(bitmapImageRep: rep) else { return }
        NSGraphicsContext.current = context
        for (half, dark) in [false, true].enumerated() {
            for (row, look) in looks.enumerated() {
                let y = size.height - cell.height * CGFloat(half * looks.count + row + 1)
                NSColor(white: dark ? 0.15 : 0.94, alpha: 1).set()
                NSRect(x: 0, y: y, width: size.width, height: cell.height).fill()
                for (i, phase) in poses.enumerated() {
                    guard let cat = CatIcon.bitmap(phase: phase, badge: look.badge, ink: look.tint ?? (dark ? .white : .black), scale: s) else { continue }
                    context.cgContext.draw(cat, in: CGRect(x: cell.width * CGFloat(i) + 8 * s, y: y + 2 * s, width: CatIcon.size.width * s, height: CatIcon.size.height * s))
                }
            }
        }
        context.flushGraphics()
        try? rep.representation(using: .png, properties: [:])?.write(to: dir.appendingPathComponent("menu-bar-cat.png"))
        NSGraphicsContext.current = nil
    }

    static let sampleNow = Date(timeIntervalSince1970: 1_793_000_000)

    /// Fake commands (no real names): `few` is an ordinary moment, else a crowded one.
    static func sampleQueue(lang: Lang, few: Bool = false) -> QueueWatch.Look {
        let vi = lang == .vi, now = sampleNow.timeIntervalSince1970 * 1000
        func t(_ id: Int32, _ name: String, _ place: String, ram: Double, used: Double? = nil, ago: Double, frozen: Bool? = nil, why: String? = nil) -> Ticket {
            Ticket(id: id, state: used == nil ? .waiting : .running, at: now - ago * 1000, ram: ram, name: name, place: place, since: used == nil ? nil : now - ago * 1000,
                   used: used, why: why, frozen: frozen, by: "hog")
        }
        let behind = { (n: Int) in vi ? "đứng sau \(n) việc" : "behind \(n) other command\(n == 1 ? "" : "s")" }
        let budget = vi ? "việc đang chạy đã giữ 7,0 GB, thêm 3,0 GB là quá 9,6 GB dành cho việc nặng" : "running commands hold 7.0 GB; 3.0 GB more passes the 9.6 GB for heavy work"
        let some = [t(7201, "node node_modules/jest/bin/jest.js --maxWorkers=2", "web-app", ram: 3.5, used: 1.4, ago: 130), t(7211, "swift test", "api", ram: 3, ago: 40, why: budget)]
        let many = [t(7203, "npx tsc --noEmit", "web-app", ram: 2, used: 1.8, ago: 300, frozen: true), some[0], t(7202, "yarn lint", "api", ram: 1.5, used: 0.9, ago: 25), some[1]]
            + (1...4).map { t(7211 + Int32($0), ["Build the shop for a preview", "yarn test", "swift build", "python3 -m pytest"][$0 - 1], ["shop", "web-app", "api", "tools"][$0 - 1], ram: 3, ago: Double(40 - $0 * 8), why: behind($0)) }
        let machine = MachineState(totalGb: 16, freePct: few ? 62 : 21, pressure: 1, cpuIdlePct: 60, diskFreeGb: 80)
        return QueueWatch.Look(queue: .make(tickets: few ? some : many, machine: machine, policy: QueuePolicy(), at: sampleNow, lang: lang), load: 0.5, pressure: .normal)
    }

    /// Fake data shaped like a real run (no real names): two projects, two apps, a few small things.
    static func sampleSnapshot(lang: Lang, hot: Bool = false, calm: Bool = false, tight: Bool = false) -> Snapshot {
        func proc(_ pid: Int32, _ exe: String, mb: Int64, cpu: Double, project: String? = nil, owner: String? = nil, item: String? = nil,
                  catalogId: String? = nil, port: Int? = nil, age: Int64 = 86_400) -> ProcessRecord {
            ProcessRecord(pid: pid, exe: Measured(exe), ageS: Measured(age), footprintBytes: Measured(mb * 1_000_000),
                          cpu: ProcessCPU(nowPct: Measured(cpu)), project: Measured(project),
                          net: ProcessNet(listen: port.map { [ListenSocket(addr: "*", port: $0)] } ?? []),
                          catalogId: Measured(catalogId), ownerId: Measured(owner), itemId: Measured(item))
        }
        let k = hot ? 1.0 : 0.0
        var processes = [
            proc(101, "Code Helper (Renderer)", mb: 3_100, cpu: 6 + 20 * k, owner: "vscode:1", catalogId: "vscode-renderer"),
            proc(102, "Code Helper (Plugin)", mb: 612, cpu: 2, owner: "vscode:1", catalogId: "tsserver"),
            proc(103, "node", mb: 484, cpu: 1, project: "web-app", owner: "vscode:1", port: 3000),
            proc(104, "watchman", mb: 323, cpu: 0, owner: nil, item: "proc:104:1", catalogId: "watchman", age: 10_800),
            proc(105, "claude", mb: 390, cpu: 0, project: "web-app", owner: "claude:105", catalogId: "claude-code-session"),
            proc(106, "python3.12", mb: 256, cpu: 0, project: "web-app", owner: "vscode:1", port: 8000, age: 172_800),
            proc(201, "Code Helper (Renderer)", mb: 1_100, cpu: 2, owner: "vscode:2", catalogId: "vscode-renderer"),
            proc(202, "node", mb: 393, cpu: hot ? 310 : 88, project: "api", owner: "vscode:2", item: "proc:202:1", port: 4000),
            proc(301, "Google Chrome Helper (Renderer)", mb: 2_900, cpu: 6, owner: "app:chrome"),
            proc(302, "Google Chrome", mb: 500, cpu: 1, owner: "app:chrome"),
            proc(401, "Discord Helper (Renderer)", mb: 857, cpu: 1, owner: "app:discord"),
            proc(501, "zsh", mb: 4, cpu: 0, project: "web-app", owner: "vscode:1", catalogId: "shell"),
            proc(601, "figma_agent", mb: 98, cpu: 0),
        ]
        if calm { processes.removeAll { $0.itemId.value != nil } }
        let owners = [
            Owner(id: "app:code", kind: .app, label: "Visual Studio Code"),
            Owner(id: "vscode:1", kind: .vscodeWindow, label: "web-app", parent: "app:code", project: "web-app"),
            Owner(id: "vscode:2", kind: .vscodeWindow, label: "api", parent: "app:code", project: "api"),
            Owner(id: "claude:105", kind: .claudeSession, label: "Claude — web-app", parent: "vscode:1", project: "web-app"),
            Owner(id: "app:chrome", kind: .app, label: "Google Chrome"),
            Owner(id: "app:discord", kind: .app, label: "Discord"),
        ]
        let watchman = Item(id: "proc:104:1", kind: .process, label: "Watchman", catalogId: "watchman", pids: [104],
                            footprintBytes: Measured(323_000_000), facts: ["age_s": .int(10_800)])
        let node = Item(id: "proc:202:1", kind: .process, label: "node", pids: [202], ownerId: "vscode:2",
                        footprintBytes: Measured(393_000_000), facts: ["cpu.now_pct": .double(hot ? 310 : 88)])
        func finding(_ id: String, _ v: Verdict, _ rules: [String], _ reason: String, _ strategy: StopStrategy) -> Finding {
            Finding(itemId: id, verdict: v, confidence: .high, rules: rules, reason: reason, evidence: [:], unmeasured: [],
                    stop: StopAdvice(strategy: strategy, respawns: .onDemand,
                                     effect: lang == .vi ? "Không mất dữ liệu.\nCần thì nó tự bật lại." : "No data is lost.\nIt starts again when needed."))
        }
        let vi = lang == .vi
        return Snapshot(
            lang: lang, takenAt: Date(timeIntervalSince1970: 1_793_000_000),  // fixed: renders are reproducible
            hog: HogInfo(pid: getpid(), ancestors: [], ancestorsComplete: true, selfFootprintBytes: Measured(23_000_000)),
            host: HostInfo(arch: "arm64", ncpu: 8, memTotalBytes: 17_179_869_184, uptimeS: nil),
            memory: MemoryInfo(usedBytes: Measured(hot ? 16_400_000_000 : (calm ? 9_800_000_000 : (tight ? 14_600_000_000 : 12_500_000_000))),
                               compressorBytes: Measured(3_330_000_000), compressedStoredBytes: Measured(6_900_000_000),
                               swapUsedBytes: Measured(hot ? 7_800_000_000 : (calm ? 0 : 5_600_000_000)),
                               pressure: Measured(hot ? .critical : (tight ? .warn : .normal)), unreadableProcessCount: 181, measuredFootprintBytes: 21_000_000_000),
            cpu: CPUInfo(idlePct: Measured(hot ? 22 : 88), thermal: Measured(hot ? .serious : .nominal),
                         top: Measured([CPUUser(id: "system", label: "macOS", pct: 34, count: 0)])),
            heat: HeatInfo(chip: Measured("Apple M1 Pro"), keyTable: Measured("m1"), keysVerified: Measured(true),
                           cpuAvgC: Measured(hot ? 88.4 : 52.8), cpuMaxC: Measured(hot ? 93.1 : 54.5), cpuSensors: 10,
                           gpuAvgC: Measured(hot ? 74.0 : 51.6), gpuMaxC: Measured(hot ? 75.2 : 52.9), gpuSensors: 2,
                           fans: Measured([HeatInfo.Fan(index: 0, rpm: Measured(hot ? 4_210 : 0), minRpm: Measured(1200), maxRpm: Measured(5779)),
                                           HeatInfo.Fan(index: 1, rpm: Measured(hot ? 4_530 : 0), minRpm: Measured(1200), maxRpm: Measured(6241))])),
            headline: Headline(level: .ok, text: "", glossaryIds: []),
            sensors: [], owners: owners, processes: processes, items: calm ? [] : [watchman, node],
            findings: calm ? [] : [
                finding(watchman.id, .mayStop, ["watchman-no-subscribers"],
                        vi ? "Watchman đã chạy 3 giờ mà không công cụ nào dùng tới nó." : "Watchman has been running for 3 hours and no tool is using it.", .watchmanShutdown),
                finding(node.id, hot ? .mayStop : .watch, ["cpu-heavy"],
                        vi ? "Đang dùng \(hot ? 39 : 11) % CPU của cả máy — một lý do máy nóng." : "Using \(hot ? 39 : 11) % of the machine's CPU — one reason the machine is hot.", .signal),
            ])
    }

    /// Plans for the "Dọn" sheet without a live scan (the sample processes do not exist on this machine).
    static func samplePlans(_ model: HogModel) -> [StopPlan] {
        guard let s = model.snapshot else { return [] }
        let scan = Scan(system: RawSystem(memTotalBytes: 0, ncpu: 1, pageSize: 16384), processes: [:])
        return s.items.filter { model.selected.contains($0.id) }.map { item in
            var plan = model.stopper.plan(.process(item.pids.first ?? 0, startSec: nil, startUsec: nil), item: item, snapshot: s, scan: scan)
            plan.gates = plan.gates.filter { $0.gate != "G6" }
            return plan
        }
    }
}

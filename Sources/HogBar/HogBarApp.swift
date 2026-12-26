import AppKit
import HogCore
import SwiftUI

/// Menu bar app. Besides that it draws itself into files, for comparing with the approved drawing and for the pictures in docs/design:
/// `HogBar --render <dir> [--scenes <dir>] [--shots <file>] [--lang vi|en] [--tall <points>] [--dump]` writes a PNG of every scene (a `MenuModel` kept as JSON;
/// without `--scenes` the samples of HogCore), light and dark; `--shots` names more pictures, one a line: `name scene light|dark [what is open…]`.
/// `HogBar --steady <scene> <scene> [what is open…] [--lang vi|en]` lays out two scenes that differ in their numbers only and says how far any line moved: it has to be nothing. It
/// also says how long the menu takes to be laid out again, which it is every second while it is open.
@main
struct HogBarApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate
    @StateObject private var model = HogModel(live: !CommandLine.arguments.contains { $0 == "--render" || $0 == "--steady" })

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
                await Renderer.render(to: URL(fileURLWithPath: args[i + 1]))
                exit(0)
            }
        } else if let i = args.firstIndex(of: "--steady"), i + 2 < args.count {
            Task { @MainActor in exit(await Renderer.steady(URL(fileURLWithPath: args[i + 1]), URL(fileURLWithPath: args[i + 2]))) }
        }
    }
}

@MainActor
enum Renderer {
    static func value(_ flag: String) -> String? {
        let args = CommandLine.arguments
        return args.firstIndex(of: flag).flatMap { $0 + 1 < args.count ? args[$0 + 1] : nil }
    }

    /// The scenes to draw, by name: the files of a folder, or what HogCore keeps as samples (made-up names, fit for a public repo).
    static func scenes(lang: Lang) -> [(name: String, scene: MenuModel)] {
        guard let dir = value("--scenes").map({ URL(fileURLWithPath: $0) }) else { return MenuModel.Scene.allCases.map { ($0.rawValue, MenuModel.sample($0, at: sampleNow, lang: lang)) } }
        let files = ((try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []).filter { $0.pathExtension == "json" }
        return files.sorted { $0.lastPathComponent < $1.lastPathComponent }.compactMap { url in
            guard let data = try? Data(contentsOf: url), let scene = try? MenuModel.load(data) else { print("cannot read \(url.lastPathComponent)"); return nil }
            return (url.deletingPathExtension().lastPathComponent, scene)
        }
    }

    /// Fixed, so that two renders of the samples are the same picture.
    static let sampleNow = Date(timeIntervalSince1970: 1_793_000_000)

    static func model(_ scene: MenuModel, lang: Lang) -> HogModel {
        let model = HogModel(live: false)
        model.overrideLang = lang
        model.scanning = false
        if let tall = value("--tall").flatMap(Double.init) { model.tallest = tall }
        model.show(scene)
        return model
    }

    static func render(to dir: URL) async {
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        Theme.offscreen = true
        let lang = value("--lang").flatMap(Lang.init(rawValue:)) ?? .vi, scenes = scenes(lang: lang)
        writeCat(dir)
        for (name, scene) in scenes {
            // `--dump`: the scene itself next to its picture, to be changed and drawn again (`--scenes`, `--steady`).
            if CommandLine.arguments.contains("--dump") { try? scene.json().write(to: dir.appendingPathComponent("\(name).json")) }
            let model = model(scene, lang: lang)
            write(model, dir, "\(name)-light")
            write(model, dir, "\(name)-dark", dark: true)
        }
        // More pictures of a scene with something opened: `name scene light|dark open…`, where what is open is `meter:ram`, `usage:<id>`, `job:<id>`, `jobs:all`, `clean:<id>`,
        // `ask:job:<id>`, `ask:clean:<id>`, `ask:off`, `ask:stop` (a made-up plan), `page:all`, `page:settings`, `sort:cpu`, `toast:<words>`, `tall:<points>` (0 = as high as it likes).
        let shots = value("--shots").flatMap { try? String(contentsOfFile: $0, encoding: .utf8) } ?? ""
        for line in shots.split(separator: "\n") where !line.hasPrefix("#") {
            let words = line.split(separator: " ").map(String.init)
            guard words.count >= 3, let scene = scenes.first(where: { $0.name == words[1] })?.scene else { continue }
            let model = model(scene, lang: lang)
            for what in words.dropFirst(3) { open(what, in: model) }
            write(model, dir, words[0], dark: words[2] == "dark")
        }
        print("rendered to \(dir.path)")
    }

    static func open(_ what: String, in model: HogModel) {
        let parts = what.split(separator: ":", maxSplits: 1).map(String.init), rest = parts.count > 1 ? parts[1] : ""
        // By place where the id is not known to whoever writes the list: `w2` the second that waits, `r1`, `p1`; `#3` the third line.
        func job(_ word: String) -> Int32? {
            guard let q = model.menu?.queue, let n = Int(word.dropFirst()), n >= 1 else { return Int32(word) }
            let list = word.hasPrefix("w") ? q.waiting : word.hasPrefix("r") ? q.running : word.hasPrefix("p") ? q.paused : []
            return n <= list.count ? list[n - 1].id : Int32(word)
        }
        func nth<T: Identifiable>(_ word: String, _ list: [T]) -> String where T.ID == String {
            guard word.hasPrefix("#"), let n = Int(word.dropFirst()), n >= 1, n <= list.count else { return word }
            return list[n - 1].id
        }
        let cleans = (model.menu?.cleanups.map(\.id) ?? []) + (model.menu?.notices.map(\.id) ?? [])
        func clean(_ word: String) -> String {
            guard word.hasPrefix("#"), let n = Int(word.dropFirst()), n >= 1, n <= cleans.count else { return word }
            return cleans[n - 1]
        }
        switch parts[0] {
        case "meter": model.openMeter = rest
        case "usage": model.openUsage = nth(rest, model.menu?.usage.map(model.usageRows) ?? [])
        case "job": model.board.opened = job(rest)
        case "jobs": model.board.showsAll = rest == "all"
        case "clean": model.openClean = clean(rest)
        case "sort": model.sort(by: rest == "cpu" ? .cpu : .ram)
        case "toast": model.toast = .init(text: rest.replacingOccurrences(of: "_", with: " "))
        case "page": model.page = rest == "all" ? .all : rest == "settings" ? .settings : .main
        case "tall": model.tallest = Double(rest).flatMap { $0 > 0 ? CGFloat($0) : nil } ?? .infinity
        case "ask":
            if rest == "off" { model.question = .turnOff }
            else if rest == "stop" { model.stopPlan = .sample(model.lang) }
            else if rest.hasPrefix("job:"), let id = job(String(rest.dropFirst(4))) { model.question = .stopJob(id) }
            else if rest.hasPrefix("clean:") { model.question = .clean(clean(String(rest.dropFirst(6)))) }
        default: print("unknown: \(what)")
        }
    }

    /// Two scenes with the same lines and other numbers, laid out one after the other in the same menu: no line may stand anywhere else afterwards, nor be another size.
    static func steady(_ a: URL, _ b: URL) async -> Int32 {
        Theme.offscreen = true
        Theme.measures = true
        guard let first = (try? Data(contentsOf: a)).flatMap({ try? MenuModel.load($0) }), let second = (try? Data(contentsOf: b)).flatMap({ try? MenuModel.load($0) }) else {
            print("cannot read the scenes")
            return 2
        }
        let model = model(first, lang: value("--lang").flatMap(Lang.init(rawValue:)) ?? .vi)
        let words = CommandLine.arguments
        if let i = words.firstIndex(of: "--steady") { for what in words.dropFirst(i + 3).prefix(while: { !$0.hasPrefix("--") }) { open(what, in: model) } }
        let host = NSHostingView(rootView: MenuView().environmentObject(model).environmentObject(model.board))
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: host.fittingSize), styleMask: .borderless, backing: .buffered, defer: false)
        window.contentView = host
        func frames() async -> [String: CGRect] {
            host.frame = NSRect(origin: .zero, size: host.fittingSize)
            host.layoutSubtreeIfNeeded()
            try? await Task.sleep(for: .milliseconds(200))  // the frames come with the next turn of the run loop
            return Theme.frames
        }
        let before = await frames()
        model.show(second)
        let after = await frames()
        var worst: CGFloat = 0, moved: [String] = []
        for (name, was) in before.sorted(by: { $0.key < $1.key }) {
            guard let now = after[name] else { continue }
            let d = max(abs(now.minX - was.minX), abs(now.minY - was.minY), abs(now.width - was.width), abs(now.height - was.height))
            worst = max(worst, d)
            if d > 0.01 { moved.append("  \(name): \(was) → \(now)") }
        }
        let common = before.keys.filter { after[$0] != nil }.count
        print("steady: \(common) lines in both scenes, moved by at most \(String(format: "%.2f", worst)) pt")
        moved.forEach { print($0) }
        var took: [Double] = []
        for n in 0..<40 {
            let began = ContinuousClock.now
            model.show(n % 2 == 0 ? first : second)
            _ = host.fittingSize
            host.layoutSubtreeIfNeeded()
            let t = began.duration(to: .now)
            took.append(Double(t.components.seconds) * 1000 + Double(t.components.attoseconds) / 1e15)
        }
        took.sort()
        print("laid out again in \(String(format: "%.1f", took[took.count / 2])) ms (median of \(took.count), slowest \(String(format: "%.1f", took.last ?? 0)) ms)")
        return common > 0 && moved.isEmpty ? 0 : 1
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
}

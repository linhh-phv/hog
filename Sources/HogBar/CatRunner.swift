import AppKit
import HogCore

/// Runs the cat in the menu bar. The frames are one Core Animation on a layer, so the window server turns the pages and hog does
/// nothing between two readings: 0.03–0.07 % of a core, readings included. Setting a new image for every frame instead — on the
/// status item or through SwiftUI — costs 5 % at a stroll and 15–17 % at full speed (measured 2026-12-24, M1 Pro).
@MainActor
final class CatRunner {
    enum Tone: Equatable { case normal, warn, full }

    /// Everything that changes what is seen. Equal looks draw nothing.
    struct Look: Equatable {
        var badge = 0
        var tone = Tone.normal
        /// Strides per second; 0 stands still.
        var pace = 0.0
    }

    /// From a stroll to a gallop.
    static func pace(load: Double) -> Double { 0.55 + 2.2 * min(max(load, 0), 1) }

    /// Pictures per stride: all of them at a stroll, fewer the faster it runs, so the picture never changes more than about eleven
    /// times a second. Each change makes the window server draw that piece of the menu bar again: at twenty-two a second that took
    /// it 1–4 % of a core, at eleven it cannot be told from noise.
    static func poses(pace: Double) -> Int { pace > 0 ? min(max(Int((11 / pace).rounded()), 4), CatIcon.frames) : 0 }

    private weak var button: NSStatusBarButton?
    private var view: CatView?
    private var look = Look(), words = ""

    /// SwiftUI's `MenuBarExtra` owns the status item and offers no way to it. Its window knows it; if a later macOS no longer says
    /// so, the menu bar keeps the still picture and everything else works.
    static func statusItem() -> NSStatusItem? {
        for w in NSApp.windows where w.className == "NSStatusBarWindow" && w.responds(to: Selector(("statusItem"))) {
            if let item = w.value(forKey: "statusItem") as? NSStatusItem, item.button != nil { return item }
        }
        return nil
    }

    /// True once the cat stands in the menu bar.
    func attach() -> Bool {
        if view?.window != nil { return true }
        guard let b = Self.statusItem()?.button else { return false }
        view?.removeFromSuperview()
        let v = CatView(frame: b.bounds)
        v.autoresizingMask = [.width, .height]
        b.addSubview(v)
        (button, view) = (b, v)
        // The menu bar was built again: the new cat goes on as the old one was.
        show(look, words: words)
        return true
    }

    /// `words`: the same for VoiceOver, which cannot see the layer. It reads the button's cell, not the button.
    func show(_ look: Look, words: String) {
        (self.look, self.words) = (look, words)
        view?.look = look
        button?.cell?.setAccessibilityLabel(words)
    }

    /// Opens the menu. macOS 27 opens it in a session of the menu bar and not through the button any more, and has no public way to
    /// ask for one (a click on the button does nothing there, tried 2026-12-24). Where neither works, a person still clicks the cat.
    func openMenu() {
        guard let item = Self.statusItem() else { return }
        let ask = Selector(("_requestExpandedInterfaceSession"))
        if item.responds(to: ask) { item.perform(ask) } else { item.button?.performClick(nil) }
    }
}

/// Lies over the status item's button and lets every click through.
final class CatView: NSView {
    var look = CatRunner.Look() { didSet { if look != oldValue { update(from: oldValue) } } }

    private let cat = CALayer()
    private static let key = "run"

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
        cat.contentsGravity = .center
        cat.actions = ["contents": NSNull(), "position": NSNull(), "bounds": NSNull(), "speed": NSNull()]
        layer?.addSublayer(cat)
        redraw()
        setPace()
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("not used") }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func isAccessibilityElement() -> Bool { false }

    override func layout() {
        super.layout()
        cat.frame = bounds
    }

    /// The menu bar turns light or dark with the picture behind it.
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        redraw()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        redraw()
    }

    private func update(from old: CatRunner.Look) {
        if look.badge != old.badge || look.tone != old.tone || CatRunner.poses(pace: look.pace) != CatRunner.poses(pace: old.pace) { redraw() }
        setPace()
    }

    private var ink: NSColor {
        switch look.tone {
        case .full: .systemRed
        case .warn: .systemOrange
        case .normal: effectiveAppearance.bestMatch(from: [.aqua, .darkAqua, .vibrantLight, .vibrantDark]).map { $0 == .darkAqua || $0 == .vibrantDark } == true ? .white : .black
        }
    }

    private func redraw() {
        let scale = window?.backingScaleFactor ?? 2, ink = ink, badge = look.badge, n = CatRunner.poses(pace: look.pace)
        var stride: [CGImage] = [], still: CGImage?
        effectiveAppearance.performAsCurrentDrawingAppearance {
            stride = (0..<n).compactMap { CatIcon.bitmap(phase: Double($0) / Double(n), badge: badge, ink: ink, scale: scale) }
            still = CatIcon.bitmap(phase: CatIcon.standing, badge: badge, ink: ink, scale: scale)
        }
        cat.contentsScale = scale
        cat.contents = still  // seen when it does not run
        if stride.isEmpty {
            cat.removeAnimation(forKey: Self.key)
        } else {
            let run = CAKeyframeAnimation(keyPath: "contents")
            run.values = stride
            run.calculationMode = .discrete
            run.duration = 1  // one stride; the layer's speed is the pace
            run.repeatCount = .infinity
            run.isRemovedOnCompletion = false
            run.beginTime = 1e-6  // counted from the layer's own clock and not from now: new pictures go on in the middle of the stride
            cat.add(run, forKey: Self.key)
        }
        superview?.needsDisplay = true  // the copies on other displays are snapshots of the button
    }

    /// Changes the speed from where the stride is now: setting `speed` alone would make the cat jump.
    private func setPace() {
        let now = CACurrentMediaTime(), pace = Float(max(0, look.pace))
        guard cat.speed != pace else { return }
        let local = cat.convertTime(now, from: nil)
        cat.speed = pace
        cat.timeOffset = local
        cat.beginTime = pace == 0 ? 0 : now
    }
}

import AppKit
import HogCore
import SwiftUI

/// macOS 26+ look (Liquid Glass): the menu is system glass, each part is a Control Center–style module of glass on it,
/// buttons are glass capsules. System semantic colours follow the accent colour, light/dark, Increase Contrast and Reduce
/// Transparency. Only sizes are hog's own. docs/design/design-system.md lists the rules.
enum Theme {
    // Spacing (multiples of 4), radius of a module, width of the menu.
    static let s1: CGFloat = 4, s2: CGFloat = 8, s3: CGFloat = 12, s4: CGFloat = 16
    static let rModule: CGFloat = 18
    static let rSheet: CGFloat = 24
    static let width: CGFloat = 360
    static let rTile: CGFloat = 12, rRow: CGFloat = 9

    // Every line has one of these heights and every number one of these widths, whatever stands in it: numbers change every second,
    // and nothing may move because of that (docs/design/design-system.md, "Không giật").
    static let rowOne: CGFloat = 32, rowTwo: CGFloat = 44, rowSoft: CGFloat = 24
    static let colRam: CGFloat = 62, colCpu: CGFloat = 46, colUsed: CGFloat = 54, colTime: CGFloat = 42, slot: CGFloat = 80
    /// Where the text of a line starts: its details stand under the text, not under the icon.
    static let indent: CGFloat = 28

    /// A question that has just come up takes no press for that long.
    static let questionRestS = 0.6

    /// Off-screen renders (`HogBar --render`) cannot draw glass: the window server composites it. They draw a flat fill
    /// instead, so the layout still shows.
    @MainActor static var offscreen = false
    /// `HogBar --steady` asks where every line stands (`View.track`), to see that none of them moves when only numbers change. Off, nothing is measured.
    @MainActor static var measures = false
    @MainActor static var frames: [String: CGRect] = [:]

    /// A module's shape: concentric with the menu's corners where it meets them, never under `rModule`.
    static var moduleShape: ConcentricRectangle { ConcentricRectangle(corners: .concentric(minimum: .fixed(rModule)), isUniform: true) }

    /// State colours: green fine, orange strain/hot, red struggling. Always paired with a word and a shape.
    static func tone(_ t: Overview.Tone) -> Color {
        switch t { case .ok: .green; case .warn: .orange; case .critical: .red }
    }

    static func pressure(_ p: Pressure?) -> Color {
        switch p { case .normal?: .green; case .warn?: .orange; case .critical?: .red; case nil: .secondary }
    }

    /// How a number is doing. `mid` is neither good nor bad: a machine that works at full capacity because its owner wants it to is not a warning.
    enum Level: Equatable { case ok, mid, warn, crit }

    private static func ink(light: UInt32, dark: UInt32) -> Color {
        func rgb(_ v: UInt32) -> NSColor { NSColor(srgbRed: CGFloat(v >> 16 & 255) / 255, green: CGFloat(v >> 8 & 255) / 255, blue: CGFloat(v & 255) / 255, alpha: 1) }
        return Color(nsColor: NSColor(name: nil) { $0.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? rgb(dark) : rgb(light) })
    }
    // Darker than the system's green, orange and red in the light look: these are colours of text, and that has to be readable on glass.
    // At least 4.5 : 1 on a module and on the ground of their own tag (the system colour at 16 %), in both looks (docs/design/design-system.md, "Tương phản").
    static let ok = ink(light: 0x176E31, dark: 0x5FD27C), warn = ink(light: 0x944A00, dark: 0xFFB340), crit = ink(light: 0xAC2319, dark: 0xFF9087)

    // MARK: the accent colour, readable

    // The accent colour is the person's choice, one of eight, and as it comes most of them cannot be read: the green is 1.9 : 1 as text on a light module, the yellow
    // 1.2 : 1, and white on either is no better. So text, symbols and grounds do not take it as it is but as near to it as can be read: mixed with black (with white in
    // the dark look) step by step until it is 4.5 : 1. Counted, not picked by eye, so it holds for a colour Apple adds later as well.

    typealias RGB = (r: Double, g: Double, b: Double)
    /// What the colours are counted against: a module in the light and in the dark look, each a little nearer to the text than it really is.
    static let groundLight: RGB = (0.894, 0.894, 0.894), groundDark: RGB = (0.227, 0.227, 0.235)
    /// How much of the accent colour lies under the person's own job.
    static let yoursShare = 0.13

    static func luminance(_ c: RGB) -> Double {
        func linear(_ v: Double) -> Double { v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
        return 0.2126 * linear(c.r) + 0.7152 * linear(c.g) + 0.0722 * linear(c.b)
    }

    /// The contrast of two colours as WCAG counts it, 1 to 21.
    static func contrast(_ a: RGB, _ b: RGB) -> Double {
        let (la, lb) = (luminance(a), luminance(b))
        return (max(la, lb) + 0.05) / (min(la, lb) + 0.05)
    }

    static func mix(_ a: RGB, _ b: RGB, _ t: Double) -> RGB { (a.r + (b.r - a.r) * t, a.g + (b.g - a.g) * t, a.b + (b.b - a.b) * t) }

    /// The accent colour as text or a symbol: readable on a module and on the ground of the person's own job.
    static func readable(_ accent: RGB, dark: Bool) -> RGB {
        let ground = dark ? groundDark : groundLight, yours = mix(ground, accent, yoursShare), end: RGB = dark ? (1, 1, 1) : (0, 0, 0)
        return (0...50).lazy.map { mix(accent, end, Double($0) * 0.02) }.first { min(contrast($0, ground), contrast($0, yours)) >= 4.5 } ?? end
    }

    /// The accent colour as a ground under white text.
    static func fill(_ accent: RGB) -> RGB {
        (0...50).lazy.map { mix(accent, (0, 0, 0), Double($0) * 0.02) }.first { contrast((1, 1, 1), $0) >= 4.5 } ?? (0, 0, 0)
    }

    private static func accent(_ make: @escaping (RGB, _ dark: Bool) -> RGB) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            var made = NSColor.controlAccentColor
            // The accent colour has two values of its own, one for each look: read under the look that is being drawn.
            appearance.performAsCurrentDrawingAppearance {
                let a = NSColor.controlAccentColor.usingColorSpace(.sRGB) ?? NSColor(srgbRed: 0.5, green: 0.5, blue: 0.5, alpha: 1)
                let c = make((Double(a.redComponent), Double(a.greenComponent), Double(a.blueComponent)), appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua)
                made = NSColor(srgbRed: c.r, green: c.g, blue: c.b, alpha: 1)
            }
            return made
        })
    }

    /// For text, symbols and outlines in the accent colour ("Tất cả … process", "‹ Quay lại", the person in "Session của bạn").
    static let accentInk = accent { readable($0, dark: $1) }
    /// For what white text or a white sign stands on (the "Của bạn" tag, a place in the line, the count on the jump bar, the button that does the main thing).
    static let accentFill = accent { c, _ in fill(c) }
    /// For text that is second in line, instead of `.secondary`: that is 3,6 : 1 on a light module, below the 4,5 : 1 every text here has to have, and lighter still inside something that is secondary itself.
    static let quietText = Color.primary.opacity(0.68)
    /// The pause sign is white on this (a sign needs 3 : 1), and the button that stops something has white text on that (5.7 : 1).
    static let pausedFill = Color.orange.mix(with: .black, by: 0.2), stopFill = Color(nsColor: NSColor(srgbRed: 0.769, green: 0.157, blue: 0.110, alpha: 1))

    /// `calm`: nothing on the page asks for anything to be done, so what would be orange is plain.
    static func color(_ l: Level, calm: Bool = false) -> Color {
        switch l { case .ok: ok; case .mid: quietText; case .warn: calm ? quietText : warn; case .crit: crit }
    }

    static func thermal(_ t: ThermalState?) -> Color {
        // Normal is not green: the machine can be at 90 °C and still nominal (user 2026-10-27).
        switch t { case .nominal?: .primary; case .fair?: .primary; case .serious?: .orange; case .critical?: .red; case nil: .secondary }
    }
}

extension View {
    /// A Control Center–style module: a block of system glass on the menu's glass.
    @MainActor @ViewBuilder func module() -> some View {
        if Theme.offscreen {
            background(.quaternary.opacity(0.6), in: Theme.moduleShape)
        } else {
            glassEffect(.regular, in: Theme.moduleShape)
        }
    }

    /// A glass button (prominent: on the accent colour made dark enough for its white text, or on `tint`); bordered in off-screen renders.
    @MainActor @ViewBuilder func glassButton(prominent: Bool = false, tint: Color = Theme.accentFill) -> some View {
        // A prominent button has white text: on the accent colour as it comes that cannot be read for most of the eight.
        switch (Theme.offscreen, prominent) {
        case (true, true): buttonStyle(.borderedProminent).tint(tint)
        case (true, false): buttonStyle(.bordered)
        case (false, true): buttonStyle(.glassProminent).tint(tint)
        case (false, false): buttonStyle(.glass)
        }
    }

    /// The search field: a capsule of glass, like the search fields of macOS 26.
    @MainActor @ViewBuilder func searchField() -> some View {
        if Theme.offscreen {
            background(.quaternary.opacity(0.6), in: Capsule())
        } else {
            glassEffect(.regular, in: Capsule())
        }
    }

    /// A row that lights up under the pointer, like the rows of macOS menus.
    func hoverRow() -> some View { modifier(HoverRow()) }
}

struct HoverRow: ViewModifier {
    @State private var hover = false
    func body(content: Content) -> some View {
        content
            .background {
                RoundedRectangle(cornerRadius: 8, style: .continuous).fill(.primary.opacity(hover ? 0.07 : 0)).padding(.horizontal, -6)
            }
            .onHover { hover = $0 }
    }
}

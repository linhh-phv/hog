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
    static let ok = ink(light: 0x1A7A36, dark: 0x5FD27C), warn = ink(light: 0xA85400, dark: 0xFFB340), crit = ink(light: 0xC4281C, dark: 0xFF7B70)

    /// The accent colour as a ground for white text (the "Của bạn" tag, a place in the line): as it comes it is too light for that, in both looks.
    static let accentFill = Color.accentColor.mix(with: .black, by: 0.3), pausedFill = Color.orange.mix(with: .black, by: 0.2)

    /// `calm`: nothing on the page asks for anything to be done, so what would be orange is plain.
    static func color(_ l: Level, calm: Bool = false) -> Color {
        switch l { case .ok: ok; case .mid: .secondary; case .warn: calm ? .secondary : warn; case .crit: crit }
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

    /// A glass button (prominent: tinted with the accent colour, or `.tint`); bordered in off-screen renders.
    @MainActor @ViewBuilder func glassButton(prominent: Bool = false) -> some View {
        switch (Theme.offscreen, prominent) {
        case (true, true): buttonStyle(.borderedProminent)
        case (true, false): buttonStyle(.bordered)
        case (false, true): buttonStyle(.glassProminent)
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

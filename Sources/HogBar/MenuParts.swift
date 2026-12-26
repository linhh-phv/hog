import AppKit
import HogCore
import SwiftUI

// The small parts the menu is built from (docs/design/design-system.md). None of them knows what it shows: they take words and numbers,
// and keep their size whatever those are.

private struct CalmKey: EnvironmentKey { static let defaultValue = false }
extension EnvironmentValues {
    /// Nothing on the page asks the person to do anything: no orange (`Theme.color`).
    var calm: Bool {
        get { self[CalmKey.self] }
        set { self[CalmKey.self] = newValue }
    }
}

/// In front of whatever opens when it is pressed (a line, one of the three numbers), and of nothing else. It points down while that is open.
struct Chevron: View {
    let isOpen: Bool

    var body: some View {
        Image(systemName: "chevron.right").font(.caption2.weight(.semibold)).foregroundStyle(Theme.quietText).rotationEffect(.degrees(isOpen ? 90 : 0)).frame(width: 10).accessibilityHidden(true)
    }
}

/// A thin bar: how much of something is taken.
struct MiniBar: View {
    @Environment(\.calm) private var calm
    let fraction: Double?
    var level: Theme.Level = .mid
    var height: CGFloat = 4

    var body: some View {
        GeometryReader { g in
            ZStack(alignment: .leading) {
                Capsule().fill(.primary.opacity(0.1))
                Capsule().fill(level == .mid ? AnyShapeStyle(.tertiary) : AnyShapeStyle(Theme.color(level, calm: calm)))
                    .frame(width: fraction.map { max(height, g.size.width * min(1, max(0, $0))) } ?? 0)
                    .animation(.linear(duration: 0.2), value: fraction)
            }
        }
        .frame(height: height)
        .accessibilityHidden(true)
    }
}

/// One of the three numbers under the title. Pressing it opens what the number means, under the three.
struct MeterTile: View {
    @Environment(\.calm) private var calm
    let label: String
    var word: String? = nil
    var level: Theme.Level = .mid
    let value: String
    var unit: String? = nil
    let fraction: Double?
    var help = ""
    let isOpen: Bool
    let press: () -> Void

    var body: some View {
        Button(action: press) {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 2) {
                    Text(label).foregroundStyle(Theme.quietText).lineLimit(1).layoutPriority(1)
                    Spacer(minLength: 0)
                    if let word { Text(word).fontWeight(.semibold).foregroundStyle(Theme.color(level, calm: calm)).lineLimit(1) }
                }
                .font(.subheadline)
                HStack(spacing: 2) {
                    HStack(alignment: .firstTextBaseline, spacing: 3) {
                        // "8" keeps the place that ",0" would take, so what stands after it does not move.
                        Text(isWhole ? "\(Text(value))\(Text(",0").foregroundStyle(.clear))" : "\(Text(value))").font(.title3.weight(.semibold)).monospacedDigit()
                        if let unit { Text(unit).font(.subheadline.weight(.medium)).foregroundStyle(Theme.quietText) }
                    }
                    .lineLimit(1)
                    Spacer(minLength: 0)
                    Chevron(isOpen: isOpen)
                }
                .padding(.top, 1)
                MiniBar(fraction: fraction, level: level).padding(.top, 4)
            }
            .padding(.horizontal, 9).padding(.top, 6).padding(.bottom, 7)
            .frame(maxWidth: .infinity, alignment: .leading)
            .tile()
            .overlay { if isOpen { RoundedRectangle(cornerRadius: Theme.rTile, style: .continuous).strokeBorder(Theme.accentInk, lineWidth: 1.5) } }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).help(help)
        .accessibilityLabel(label)
        .accessibilityValue([value, unit, word].compactMap { $0 }.joined(separator: " "))
    }

    /// A number with a unit after it, and no digit after its point.
    private var isWhole: Bool { unit != nil && !value.isEmpty && value.allSatisfy(\.isNumber) }
}

/// A word next to a name, in the colour of what it says. On no ground of its own: that is how a button looks, and this cannot be pressed.
struct Tag: View {
    enum Kind {
        case yours, warn, crit, plain
        @MainActor func colour(calm: Bool) -> Color {
            switch self { case .yours: Theme.accentInk; case .warn: calm ? Theme.quietText : Theme.warn; case .crit: Theme.crit; case .plain: Theme.quietText }
        }
    }
    @Environment(\.calm) private var calm
    let text: String
    var kind: Kind = .plain

    var body: some View {
        Text(text).font(.subheadline.weight(.semibold)).lineLimit(1).fixedSize().foregroundStyle(kind.colour(calm: calm))
    }
}

/// A `Tag` where there is no room for its words.
struct Dot: View {
    @Environment(\.calm) private var calm
    let kind: Tag.Kind

    var body: some View {
        Circle().fill(kind.colour(calm: calm)).frame(width: 7, height: 7)
    }
}

/// A number at the right end of a line, in a place of its own: it changes, the line does not.
struct NumberCell: View {
    let text: String
    let width: CGFloat
    var isStrong = true

    var body: some View {
        Text(text).monospacedDigit().lineLimit(1).fontWeight(isStrong ? .medium : .regular).foregroundStyle(isStrong ? Color.primary : Theme.quietText)
            .frame(width: width, alignment: .trailing)
    }
}

/// In front of a job, and nothing to press: a triangle in a filled circle was taken for a button. Running is a full dot and paused a ring, so the shape says it and not the colour alone; one that waits has
/// its place in the line, and one that waits until nobody is at the machine stands in none.
struct JobMark: View {
    let lead: JobLine.Lead
    var isYours = false

    var body: some View {
        Group {
            switch lead {
            case .running: Circle().fill(Theme.ok).frame(width: 7, height: 7)
            case .paused: Circle().strokeBorder(Theme.warn, lineWidth: 2).frame(width: 9, height: 9)
            case .place(let n): Text(n <= 99 ? "\(n)" : "…").font(.callout.weight(isYours ? .semibold : .regular)).monospacedDigit().foregroundStyle(isYours ? Theme.accentInk : Theme.quietText).lineLimit(1)
            case .apart: Image(systemName: "moon.fill").font(.system(size: 9, weight: .bold)).foregroundStyle(Theme.quietText)
            }
        }
        // The line's own sentence says it, and so does the head above.
        .accessibilityHidden(true)
    }
}

/// The head of a module: its name, and one thing about all of it.
struct ModuleHead<Trailing: View>: View {
    let title: String
    @ViewBuilder let trailing: Trailing

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title).font(.headline).accessibilityAddTraits(.isHeader)
            Spacer(minLength: 4)
            trailing.font(.subheadline).foregroundStyle(Theme.quietText).monospacedDigit().lineLimit(1)
        }
        .padding(.horizontal, 6).padding(.top, 1).padding(.bottom, 4)
    }
}

/// A smaller head inside a module ("Đang chờ · còn nhận được 1,2 GB").
struct SubHead: View {
    let title: String
    var trailing: String? = nil

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title).fontWeight(.semibold).foregroundStyle(Theme.quietText)
            Spacer(minLength: 4)
            if let trailing { Text(trailing).fontWeight(.medium).foregroundStyle(Theme.quietText).monospacedDigit() }
        }
        .font(.subheadline).lineLimit(1)
        .accessibilityElement(children: .combine).accessibilityAddTraits(.isHeader)
        .padding(.horizontal, 6).padding(.top, 7).padding(.bottom, 2)
    }
}

/// What opens under a line: set in under its text, on a ground of its own.
struct DetailBox<Content: View>: View {
    @ViewBuilder let content: Content
    var body: some View {
        VStack(alignment: .leading, spacing: 6) { content }
            .font(.callout)
            .padding(.horizontal, 10).padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.primary.opacity(0.055), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .padding(.leading, Theme.indent + 6).padding(.trailing, 6).padding(.bottom, 6)
    }
}

/// Names and values under one another ("Lệnh", "Thư mục", "PID").
struct KeyValues: View {
    struct Pair: Identifiable { let key: String; let value: String; var isCode = false; var id: String { key } }
    let pairs: [Pair]

    var body: some View {
        Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 8, verticalSpacing: 2) {
            ForEach(pairs) { p in
                GridRow {
                    Text(p.key).foregroundStyle(Theme.quietText).gridColumnAlignment(.leading)
                    Text(p.value).font(p.isCode ? .caption.monospaced() : .callout).foregroundStyle(.primary).monospacedDigit()
                        .lineLimit(p.isCode ? 3 : 1).truncationMode(.middle).textSelection(.enabled)
                }
            }
        }
    }
}

/// One sentence for the whole line of waiting commands, with its first words set off (`MenuPoint`: the text brings its own "·"). To be read, so without a ground.
struct Banner: View {
    @Environment(\.calm) private var calm
    let lead: String
    let rest: String
    var level: Theme.Level = .warn

    var body: some View {
        let quiet = calm && level == .warn
        // As `Rich`: as high as with its numbers at their widest.
        words(Rich.tied(MenuText.widest(lead)), Rich.tied(MenuText.widest(rest)), quiet).hidden().overlay(alignment: .topLeading) { words(Rich.tied(lead), Rich.tied(rest), quiet) }
            .font(.callout).monospacedDigit()
            .padding(.horizontal, 6).padding(.vertical, 4)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func words(_ lead: String, _ rest: String, _ quiet: Bool) -> some View {
        Text("\(Text(lead).fontWeight(.semibold).foregroundStyle(quiet ? AnyShapeStyle(.primary) : AnyShapeStyle(Theme.color(level)))) \(rest)").fixedSize(horizontal: false, vertical: true)
    }
}

/// A module with nothing in it still says so, in one line: the page keeps its parts.
struct EmptyLine: View {
    let text: String
    var body: some View {
        Text(text).font(.callout).foregroundStyle(Theme.quietText).fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 6).padding(.top, 8).padding(.bottom, 6)
    }
}

/// The small button at the end of a line. Its place is as wide with a long word as with a short one.
struct LineButton: View {
    let title: String
    var isProminent = false
    var help: String? = nil
    /// What it does that to, for VoiceOver: next to its line that can be seen, read out it cannot.
    var of: String? = nil
    let press: () -> Void

    var body: some View {
        let words = of.map { MenuText.spoken(button: title, of: $0) } ?? title
        Button(title, action: press).glassButton(prominent: isProminent).buttonBorderShape(.capsule).controlSize(.small).font(.callout.weight(.medium))
            .help(help ?? "")
            .accessibilityLabel(words)
            .track("button:" + words)
    }
}

extension View {
    /// A line of the menu: this high and no higher, lit under the pointer when it can be pressed.
    func line(_ height: CGFloat, isPressable: Bool = true) -> some View {
        frame(height: height).padding(.horizontal, 6).contentShape(Rectangle())
            .background { if isPressable { HoverGround() } }
    }

    /// A line that opens, for VoiceOver: one sentence, and whether it is open.
    func spoken(_ sentence: String, isOpen: Bool) -> some View { modifier(SpokenLine(sentence: sentence, isOpen: isOpen)) }

    /// The ground of one of the three numbers: glass like a module, with smaller corners.
    @MainActor @ViewBuilder func tile() -> some View {
        let shape = RoundedRectangle(cornerRadius: Theme.rTile, style: .continuous)
        if Theme.offscreen { background(.quaternary.opacity(0.6), in: shape) } else { glassEffect(.regular, in: shape) }
    }

}

private struct SpokenLine: ViewModifier {
    @EnvironmentObject var model: HogModel
    let sentence: String
    let isOpen: Bool
    func body(content: Content) -> some View {
        content.accessibilityLabel(sentence).accessibilityValue(MenuText.spoken(isOpen: isOpen, model.lang))
    }
}

/// The light under the pointer, as wide as the line itself.
private struct HoverGround: View {
    @State private var hover = false
    var body: some View {
        RoundedRectangle(cornerRadius: Theme.rRow, style: .continuous).fill(.primary.opacity(hover ? 0.055 : 0)).onHover { hover = $0 }
    }
}

/// The first thing read: how the machine is, and whether there is anything to do about it. Orange and the warning sign are kept for
/// when there is; a machine that is busy because its owner keeps it busy is drawn plain.
struct StatusLine: View {
    enum Tone: Equatable { case idle, working, act, critical }
    let tone: Tone
    let title: String
    let detail: String
    /// `detail` in fewer words, for a line that is too short for it.
    var brief: String? = nil

    var body: some View {
        HStack(spacing: 10) {
            // On no ground: a sign in a circle is what the buttons at the foot look like.
            Image(systemName: symbol).font(.system(size: 19, weight: .semibold)).foregroundStyle(ink).frame(width: 30, height: 30).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.title2.weight(.semibold)).foregroundStyle(tone == .working ? AnyShapeStyle(.primary) : AnyShapeStyle(ink)).lineLimit(1).minimumScaleFactor(0.8)
                // One line, always there: a longer or a missing sentence moves nothing under it.
                ViewThatFits(in: .horizontal) {
                    line(detail)
                    if let brief { line(brief).track("status:brief") }
                }
            }
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .combine)
    }

    private func line(_ text: String) -> some View { Text(text.isEmpty ? " " : text).font(.callout).foregroundStyle(Theme.quietText).monospacedDigit().lineLimit(1).truncationMode(.tail) }

    private var symbol: String {
        switch tone { case .idle: "checkmark"; case .working: Self.gauge; case .act, .critical: "exclamationmark.triangle.fill" }
    }
    /// A dial open at the bottom; the closed ones read as a clock at this size, and their ring as that of a button.
    private static let gauge = "gauge.open.with.lines.needle.33percent"

    private var ink: Color {
        switch tone { case .idle: Theme.ok; case .working: .secondary; case .act: Theme.warn; case .critical: Theme.crit }
    }
}

/// The foot of the main page: when the numbers were read, read them again, settings.
struct MenuFoot: View {
    @EnvironmentObject var model: HogModel
    let takenAt: Date?

    var body: some View {
        HStack(spacing: Theme.s2) {
            // The mark of a scan in progress has a place of its own, so the time next to it stands still.
            ProgressView().controlSize(.mini).opacity(model.scanning ? 1 : 0).accessibilityHidden(!model.scanning)
            Text(model.t("Cập nhật ", "Updated ") + (takenAt?.formatted(date: .omitted, time: .standard) ?? "–")).monospacedDigit().lineLimit(1)
            Spacer()
            Button { model.rescan() } label: { Image(systemName: "arrow.clockwise") }
                .help(MenuText.label(.scanAgain, model.lang)).accessibilityLabel(MenuText.label(.scanAgain, model.lang)).disabled(!model.canScan)
            Button { model.page = .settings } label: { Image(systemName: "gearshape") }
                .help(MenuText.label(.settings, model.lang)).accessibilityLabel(MenuText.label(.settings, model.lang))
        }
        .glassButton().buttonBorderShape(.circle).controlSize(.small)
        .font(.subheadline).foregroundStyle(Theme.quietText)
        .padding(.leading, Theme.s3).padding(.trailing, Theme.s3).padding(.vertical, 7)
    }
}

/// A setting: its name, one sentence about it, and its switch.
struct SettingRow<Control: View>: View {
    let title: String
    var detail: String? = nil
    @ViewBuilder let control: Control

    var body: some View {
        HStack(alignment: .center, spacing: 6) {
            VStack(alignment: .leading, spacing: 1) {
                Text(title).fontWeight(.medium)
                if let detail { Text(detail).font(.subheadline).foregroundStyle(Theme.quietText).fixedSize(horizontal: false, vertical: true) }
            }
            Spacer(minLength: 4)
            // The small switch: the big one takes a third of the line from the sentence next to it.
            control.labelsHidden().controlSize(.small)
        }
        .padding(.horizontal, 6).padding(.vertical, 8)
    }
}

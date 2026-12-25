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
                HStack(alignment: .firstTextBaseline, spacing: 3) {
                    // "8" keeps the place that ",0" would take, so what stands after it does not move.
                    Text(isWhole ? "\(Text(value))\(Text(",0").foregroundStyle(.clear))" : "\(Text(value))").font(.title3.weight(.semibold)).monospacedDigit()
                    if let unit { Text(unit).font(.subheadline.weight(.medium)).foregroundStyle(Theme.quietText) }
                }
                .lineLimit(1).padding(.top, 1)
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

/// Jumps to a part of the page, and says how much is in it: the list may be long, the counts stay in sight.
struct JumpBar: View {
    struct Item: Identifiable, Equatable { let id: String; let title: String; var count: Int? = nil; var isHot = false; var spoken = "" }
    @Environment(\.colorScheme) private var scheme
    let items: [Item]
    let current: String
    let jump: (String) -> Void

    var body: some View {
        HStack(spacing: 2) {
            ForEach(items) { item in
                let on = item.id == current
                Button { jump(item.id) } label: {
                    HStack(spacing: 4) {
                        // As wide as when it is the one that is on, and the count as wide as two digits: neither a press nor another job in the queue moves the words.
                        Text(item.title).fontWeight(.semibold).hidden().overlay { Text(item.title).fontWeight(on ? .semibold : .regular).foregroundStyle(on ? Color.primary : Theme.quietText) }
                        if let n = item.count {
                            Text("\(n)").font(.subheadline.weight(.semibold)).monospacedDigit()
                                .foregroundStyle(item.isHot ? AnyShapeStyle(.white) : AnyShapeStyle(Theme.quietText))
                                .padding(.horizontal, 4).frame(minWidth: 23, minHeight: 15)
                                .background(item.isHot ? AnyShapeStyle(Theme.accentFill) : AnyShapeStyle(.primary.opacity(0.1)), in: Capsule())
                        }
                    }
                    .font(.callout).lineLimit(1)
                    .frame(maxWidth: .infinity, minHeight: 24)
                    // Lighter than the bar it lies in, in the dark look too: the window's own background would be darker there.
                    .background { if on { RoundedRectangle(cornerRadius: 7, style: .continuous).fill(.white.opacity(scheme == .dark ? 0.14 : 0.85)).shadow(color: .black.opacity(0.18), radius: 1, y: 0.5) } }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(item.spoken.isEmpty ? item.title : item.spoken).accessibilityAddTraits(on ? .isSelected : [])
            }
        }
        .padding(2)
        .background(.primary.opacity(0.1), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
    }
}

/// A word in a capsule next to a name.
struct Tag: View {
    enum Kind { case yours, warn, crit, plain }
    @Environment(\.calm) private var calm
    let text: String
    var kind: Kind = .plain

    var body: some View {
        let quiet = kind == .plain || kind == .warn && calm
        Text(text).font(.caption.weight(.semibold)).lineLimit(1).fixedSize()
            .foregroundStyle(kind == .yours ? AnyShapeStyle(.white) : quiet ? AnyShapeStyle(Theme.quietText) : AnyShapeStyle(kind == .crit ? Theme.crit : Theme.warn))
            .padding(.horizontal, 6).padding(.vertical, 1)
            .background(kind == .yours ? AnyShapeStyle(Theme.accentFill) : quiet ? AnyShapeStyle(.primary.opacity(0.1)) : AnyShapeStyle((kind == .crit ? Color.red : Color.orange).opacity(0.16)), in: Capsule())
    }
}

/// A `Tag` where there is no room for its words.
struct Dot: View {
    @Environment(\.calm) private var calm
    let kind: Tag.Kind

    var body: some View {
        Circle().fill(kind == .plain || kind == .warn && calm ? AnyShapeStyle(Theme.quietText) : AnyShapeStyle(kind == .crit ? Theme.crit : kind == .yours ? Theme.accentFill : Theme.warn)).frame(width: 7, height: 7)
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

/// Where a command stands in the line; filled for the person's own.
struct PlaceBadge: View {
    let place: Int
    let isYours: Bool

    var body: some View {
        Text(place <= 99 ? "\(place)" : "…").font(.subheadline.weight(.semibold)).monospacedDigit()
            .foregroundStyle(isYours ? AnyShapeStyle(.white) : AnyShapeStyle(Theme.quietText))
            .frame(width: 20, height: 20)
            .background { if isYours { Circle().fill(Theme.accentFill) } else { Circle().strokeBorder(.tertiary, lineWidth: 1.2) } }
    }
}

/// Instead of a place in the line, for a job that stands in none: it waits until nobody is at the machine.
struct ApartBadge: View {
    var body: some View {
        Image(systemName: "moon.fill").font(.system(size: 9, weight: .bold)).foregroundStyle(Theme.quietText)
            .frame(width: 20, height: 20)
            .background { Circle().strokeBorder(.tertiary, lineWidth: 1.2) }
            .accessibilityHidden(true)
    }
}

/// Running or paused, as a filled circle with a sign in it: the shape says it, not the colour alone.
struct StateBadge: View {
    let isPaused: Bool
    var body: some View {
        Image(systemName: isPaused ? "pause.fill" : "play.fill").font(.system(size: 9, weight: .bold)).foregroundStyle(.white)
            .frame(width: 20, height: 20)
            .background(isPaused ? Theme.pausedFill : Theme.accentFill, in: Circle())
            // The head above these lines says it in words; read out, the sign would be a play button.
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

/// One sentence for the whole line of waiting commands, with its first words set off (`MenuPoint`: the text brings its own "·").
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
            .padding(.horizontal, 8).padding(.vertical, 6)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(quiet ? AnyShapeStyle(.primary.opacity(0.1)) : AnyShapeStyle((level == .crit ? Color.red : Color.orange).opacity(0.16)),
                        in: RoundedRectangle(cornerRadius: Theme.rRow, style: .continuous))
            .padding(.vertical, 2)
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

    /// The person's own command stands on the accent colour, the whole line: seen before anything is read.
    func yours(_ isYours: Bool) -> some View {
        background { if isYours { RoundedRectangle(cornerRadius: Theme.rRow, style: .continuous).fill(Color.accentColor.opacity(Theme.yoursShare)) } }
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

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: symbol).font(.system(size: 15, weight: .semibold)).foregroundStyle(ink)
                .frame(width: 30, height: 30).background(ground, in: Circle())
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.title2.weight(.semibold)).foregroundStyle(tone == .working ? AnyShapeStyle(.primary) : AnyShapeStyle(ink)).lineLimit(1).minimumScaleFactor(0.8)
                // One line, always there: a longer or a missing sentence moves nothing under it.
                Text(detail.isEmpty ? " " : detail).font(.callout).foregroundStyle(Theme.quietText).monospacedDigit().lineLimit(1).truncationMode(.tail)
            }
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .combine)
    }

    private var symbol: String {
        switch tone { case .idle: "checkmark"; case .working: Self.gauge; case .act, .critical: "exclamationmark.triangle.fill" }
    }
    /// A dial open at the bottom; the closed ones read as a clock at this size.
    private static let gauge = "speedometer"

    private var ink: Color {
        switch tone { case .idle: Theme.ok; case .working: .secondary; case .act: Theme.warn; case .critical: Theme.crit }
    }
    private var ground: Color {
        switch tone { case .idle: .green.opacity(0.14); case .working: .primary.opacity(0.1); case .act: .orange.opacity(0.16); case .critical: .red.opacity(0.14) }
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

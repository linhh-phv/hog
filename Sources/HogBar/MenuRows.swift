import AppKit
import HogCore
import SwiftUI

// The lines of the three modules (docs/design/design-system.md). Like `MenuParts` they are given words and numbers; what those are is
// decided in HogCore. A line never changes its height or the place of its numbers with what it shows.

/// Words with `**a part set off**`, as the texts of HogCore mark it. As high as they are with their numbers at their widest: a sentence with "900 MB" in it does not get a line more
/// when that becomes "1,2 GB".
struct Rich: View {
    let text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        Text(Self.parse(MenuText.widest(text))).fixedSize(horizontal: false, vertical: true).hidden()
            .overlay(alignment: .topLeading) { Text(Self.parse(text)).fixedSize(horizontal: false, vertical: true) }
            // Here and not on what it stands in: buttons and values in there would take the colour over.
            .monospacedDigit().foregroundStyle(Theme.quietText)
    }

    /// A number and its unit stay together when the sentence breaks.
    static func tied(_ text: String) -> String { text.replacing(/(\d) (GB|MB|%|°C|cores?\b|jobs?\b|process)/, with: { "\($0.1)\u{00A0}\($0.2)" }) }

    static func parse(_ text: String) -> AttributedString {
        var out = AttributedString()
        for (i, part) in tied(text).components(separatedBy: "**").enumerated() where !part.isEmpty {
            var piece = AttributedString(part)
            if i % 2 == 1 {
                piece.inlinePresentationIntent = .stronglyEmphasized
                piece.foregroundColor = .primary
            }
            out.append(piece)
        }
        return out
    }
}

extension Array where Element == MenuRun {
    /// A sentence of HogCore that comes in pieces, as `Rich` reads it.
    var marked: String { map { $0.bold ? "**\($0.text)**" : $0.text }.joined() }
}

// MARK: Đang chạy

/// A project, an app, the sessions: name · RAM with its share of the machine under it · CPU.
struct UsageLine: View {
    struct Flag: Equatable { let text: String; let kind: Tag.Kind }
    let symbol: String
    var appPath: String? = nil
    let name: String
    var flag: Flag? = nil
    let ram: String
    let ramShare: Double?
    var ramLevel: Theme.Level = .mid
    let cpu: String
    let isOpen: Bool
    /// What VoiceOver reads for the whole line (`MenuText.spoken`), as in every line below.
    var spoken = ""
    let press: () -> Void

    var body: some View {
        Button(action: press) {
            HStack(spacing: Theme.s2) {
                Image(systemName: "chevron.right").font(.caption2.weight(.semibold)).foregroundStyle(.tertiary).rotationEffect(.degrees(isOpen ? 90 : 0)).frame(width: 10)
                LineIcon(symbol: symbol, appPath: appPath)
                // What it is has to be readable: where the tag would cut the name short, a dot in its colour stands for it.
                ViewThatFits(in: .horizontal) {
                    if let flag { HStack(spacing: Theme.s2) { title; Tag(text: flag.text, kind: flag.kind) } }
                    HStack(spacing: Theme.s2) { title; if let flag { Dot(kind: flag.kind).help(flag.text) } }
                }
                Spacer(minLength: 4)
                VStack(alignment: .trailing, spacing: 3) {
                    NumberCell(text: ram, width: Theme.colRam)
                    MiniBar(fraction: ramShare, level: ramLevel, height: 3).frame(width: Theme.colRam)
                }
                NumberCell(text: cpu, width: Theme.colCpu, isStrong: false)
            }
            .line(Theme.rowOne)
        }
        .buttonStyle(.plain)
        .spoken(spoken, isOpen: isOpen)
    }

    private var title: some View { Text(name).fontWeight(.medium).lineLimit(1).truncationMode(.tail) }
}

/// What nobody can open or stop (macOS itself, what could not be told apart): lighter, and not a button.
struct SoftLine: View {
    let symbol: String
    let name: String
    let ram: String
    let cpu: String
    var help: String = ""
    var spoken = ""

    var body: some View {
        HStack(spacing: Theme.s2) {
            Color.clear.frame(width: 10)
            LineIcon(symbol: symbol)
            Text(name).foregroundStyle(Theme.quietText).lineLimit(1)
            Spacer(minLength: 4)
            NumberCell(text: ram, width: Theme.colRam, isStrong: false)
            NumberCell(text: cpu, width: Theme.colCpu, isStrong: false)
        }
        .line(Theme.rowSoft, isPressable: false)
        .help(help)
        .accessibilityElement(children: .ignore).accessibilityLabel(spoken)
    }
}

/// The app's own icon when it has one, else a symbol; always the same square.
struct LineIcon: View {
    let symbol: String
    var appPath: String? = nil

    /// Icons by path, `nil` for an app that is not there: the menu is drawn every second, and asking the disk for each line of it every time is not needed.
    private static var icons: [String: NSImage?] = [:]
    /// The menu opens: an app may have been installed or updated since.
    static func forget() { icons = [:] }
    private static func icon(_ path: String) -> NSImage? {
        if let known = icons[path] { return known }
        let full = (path as NSString).expandingTildeInPath, found = FileManager.default.fileExists(atPath: full) ? NSWorkspace.shared.icon(forFile: full) : nil
        icons[path] = .some(found)
        return found
    }

    var body: some View {
        Group {
            if let icon = appPath.flatMap(Self.icon) {
                Image(nsImage: icon).resizable()
            } else {
                Image(systemName: symbol).font(.system(size: 14)).foregroundStyle(Theme.quietText)
            }
        }
        .frame(width: 20, height: 20)
        .accessibilityHidden(true)
    }
}

/// One thing inside an opened line of "Đang chạy".
struct PartLine: View {
    let name: String
    let ram: String
    let cpu: String
    var spoken = ""
    var press: (() -> Void)? = nil

    var body: some View {
        let row = HStack(spacing: Theme.s2) {
            Text(name).foregroundStyle(.primary).lineLimit(1).truncationMode(.tail)
            Spacer(minLength: 4)
            Text(ram).foregroundStyle(.primary).frame(width: 56, alignment: .trailing)
            Text(cpu).frame(width: 40, alignment: .trailing)
        }
        .monospacedDigit().frame(height: 20).contentShape(Rectangle())
        if let press { Button(action: press) { row }.buttonStyle(.plain).accessibilityLabel(spoken) } else { row.accessibilityElement(children: .ignore).accessibilityLabel(spoken) }
    }
}

/// The last line of "Đang chạy": the way to everything, and what the lines above leave out.
struct MoreLine: View {
    let title: String
    let rest: String
    let press: () -> Void

    var body: some View {
        Button(action: press) {
            HStack {
                Text(title).fontWeight(.medium).foregroundStyle(Theme.accentInk)
                Spacer(minLength: 4)
                Text(rest).foregroundStyle(Theme.quietText).monospacedDigit()
            }
            .font(.callout).lineLimit(1)
            .line(30)
        }
        .buttonStyle(.plain)
    }
}

/// The heads of the two number columns. Pressing one sorts the list by it; that is one of the few moments the list changes its order.
struct ColumnHeads: View {
    let isByCPU: Bool
    let ramHelp: String
    let cpuHelp: String
    let sort: (_ byCPU: Bool) -> Void

    var body: some View {
        HStack(spacing: Theme.s2) {
            head("RAM", on: !isByCPU, width: Theme.colRam, help: ramHelp) { sort(false) }
            head("CPU", on: isByCPU, width: Theme.colCpu, help: cpuHelp) { sort(true) }
        }
    }

    private func head(_ title: String, on: Bool, width: CGFloat, help: String, _ press: @escaping () -> Void) -> some View {
        Button(action: press) {
            HStack(spacing: 2) {
                if on { Image(systemName: "arrowtriangle.down.fill").font(.system(size: 5)) }
                Text(title).fontWeight(on ? .semibold : .regular)
            }
            .foregroundStyle(on ? Color.primary : Theme.quietText)
            .frame(width: width, alignment: .trailing).contentShape(Rectangle())
        }
        .buttonStyle(.plain).help(help)
        .accessibilityLabel(title).accessibilityAddTraits(on ? .isSelected : [])
    }
}

// MARK: Queue

/// That hog sees the session the person types in, and what of it is in the queue.
struct YoursLine: View {
    let title: String
    let state: String
    var help: String = ""

    var body: some View {
        HStack(spacing: Theme.s2) {
            Image(systemName: "person.fill").font(.system(size: 11)).foregroundStyle(Theme.accentInk).frame(width: 14)
            Text(title).fontWeight(.semibold)
            Spacer(minLength: 4)
            Text(state).foregroundStyle(Theme.quietText).monospacedDigit()
        }
        .font(.callout).lineLimit(1)
        .padding(.horizontal, 8).frame(height: 28)
        .background(Color.accentColor.opacity(Theme.yoursShare), in: RoundedRectangle(cornerRadius: Theme.rRow, style: .continuous))
        .padding(.bottom, 2)
        .help(help)
        .accessibilityElement(children: .combine)
    }
}

/// What stands at the end of a waiting command's line, all in the same place: its button, how much is missing, or that it is getting in.
enum WaitSlot: Equatable {
    case button(title: String, help: String)
    case short(word: String, amount: String)
    /// It waits for something that is no amount: "Chờ CPU". Two lines where one is too short for it.
    case held(String)
    case starting(String)
    case asked(String)
    case none
}

/// A command of the queue. Running: name · memory · time. Paused or waiting: two lines of text, and its slot.
struct JobLine: View {
    /// `apart`: it waits, and stands in no line (until nobody is at the machine).
    enum Lead: Equatable { case running, paused, place(Int), apart }
    @Environment(\.calm) private var calm
    let lead: Lead
    let title: String
    var isYours = false
    var subtitle: String? = nil
    /// Part of `subtitle` that is a reason to look ("vượt hạn mức 8 GB").
    var note: String? = nil
    var memory: String? = nil
    var time: String? = nil
    var slot: WaitSlot = .none
    var isLocked = false
    let isOpen: Bool
    var spoken = ""
    let open: () -> Void
    var press: () -> Void = {}

    var body: some View {
        HStack(spacing: 6) {
            Button(action: open) {
                HStack(spacing: Theme.s2) {
                    switch lead {
                    case .running: StateBadge(isPaused: false)
                    case .paused: StateBadge(isPaused: true)
                    case .place(let n): PlaceBadge(place: n, isYours: isYours)
                    case .apart: ApartBadge()
                    }
                    VStack(alignment: .leading, spacing: 1) {
                        HStack(spacing: 5) {
                            Text(title).fontWeight(.medium).lineLimit(1).truncationMode(.tail)
                            if isYours { Tag(text: yoursWord, kind: .yours) }
                        }
                        if subtitle != nil || note != nil {
                            Text("\(Text(subtitle ?? ""))\(Text(note.map { (subtitle == nil ? "" : " · ") + $0 } ?? "").foregroundStyle(Theme.color(.warn, calm: calm)))")
                                // A touch tighter: "cần 1,5 GB · chờ 0:53 · …" is the longest line of the menu, and the slot next to it does not give.
                                .font(.subheadline).tracking(-0.2).foregroundStyle(Theme.quietText).monospacedDigit().lineLimit(1).truncationMode(.tail)
                        }
                    }
                    Spacer(minLength: 2)
                    if case .asked(let words) = slot, lead == .running {
                        // Where its numbers were, and as wide: the name next to them stays as it is.
                        WorkingWords(words: words).frame(width: Theme.colUsed + Theme.s2 + Theme.colTime, alignment: .trailing)
                    } else {
                        if let memory { NumberCell(text: memory, width: Theme.colUsed) }
                        if let time { NumberCell(text: time, width: Theme.colTime, isStrong: false) }
                    }
                }
                .frame(maxHeight: .infinity).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .spoken(spoken, isOpen: isOpen)
            // What a line is made of follows from its state alone, and the slot keeps its place when there is nothing in it: a button that comes or goes moves no text.
            if lead != .running { slotView.frame(width: Theme.slot, alignment: .trailing) }
        }
        .line(lead == .running ? Theme.rowOne : Theme.rowTwo)
    }

    @Environment(\.yoursWord) private var yoursWord

    @ViewBuilder private var slotView: some View {
        switch slot {
        case .button(let title, let help): LineButton(title: title, isProminent: isYours, help: help, of: self.title, press: press).disabled(isLocked)
        case .short(let word, let amount):
            VStack(alignment: .trailing, spacing: 0) { Text(word); Text(amount).monospacedDigit() }
                .font(.subheadline.weight(.semibold)).foregroundStyle(calm ? AnyShapeStyle(.primary) : AnyShapeStyle(Theme.warn)).lineLimit(1)
                // The line's own sentence says it, and so for what it waits for.
                .accessibilityHidden(true)
        case .held(let words):
            Text(words).font(.subheadline.weight(.semibold)).foregroundStyle(Theme.quietText).multilineTextAlignment(.trailing).lineLimit(2).accessibilityHidden(true)
        case .starting(let word): WorkingWords(words: word, isGood: true)
        case .asked(let word): WorkingWords(words: word)
        case .none: EmptyView()
        }
    }
}

/// Something is on its way.
struct WorkingWords: View {
    let words: String
    var isGood = false

    var body: some View {
        HStack(spacing: 5) {
            ProgressView().controlSize(.mini)
            Text(words).font(.subheadline.weight(.semibold)).foregroundStyle(isGood ? AnyShapeStyle(Theme.ok) : AnyShapeStyle(Theme.quietText)).lineLimit(1).minimumScaleFactor(0.85)
        }
    }
}

private struct YoursWordKey: EnvironmentKey { static let defaultValue = "Yours" }
extension EnvironmentValues {
    /// "Của bạn" in the menu's language: every line that shows the tag would otherwise be handed the same word.
    var yoursWord: String {
        get { self[YoursWordKey.self] }
        set { self[YoursWordKey.self] = newValue }
    }
}

/// Under a command that waits for memory only: how far it is, and the one thing that would get it in.
struct ShortCard: View {
    struct Fix: Equatable { let text: String; var cleanupId: String? = nil; var isEnough = false }
    @Environment(\.calm) private var calm
    let share: Double
    let text: String
    var fix: Fix? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            MiniBar(fraction: share, level: .warn, height: 6)
            Rich(text)
            if let fix {
                HStack(spacing: Theme.s2) {
                    Rich(fix.text)
                    Spacer(minLength: 4)
                    if let id = fix.cleanupId { CleanButton(id: id, isProminent: fix.isEnough, isInQueue: true) }
                }
                .frame(minHeight: 24)
            }
        }
        .font(.callout)
        .padding(.leading, Theme.indent + 6).padding(.trailing, 6).padding(.bottom, 8)
    }
}

// MARK: Nên dọn

/// "Dọn", wherever it stands: it rests while what it goes by is old or something just moved, and turns while its own work is done. For what only a person can close it says how.
struct CleanButton: View {
    @EnvironmentObject var model: HogModel
    @EnvironmentObject var board: QueueBoard
    let id: String
    var isManual = false
    var isProminent = true
    /// It stands under a job: it rests with that part of the menu as well.
    var isInQueue = false

    var body: some View {
        let isWorking = model.cleaning == id, thing = model.menu?.cleanups.first { $0.id == id }
        LineButton(title: MenuText.label(isManual ? .howToClose : .clean, model.lang), isProminent: isProminent && !isManual, help: thing.map { MenuText.cleanHint($0, model.lang) }, of: thing?.name) { model.clean(id) }
            .disabled(model.cleaning != nil || model.cleanHeld || isInQueue && board.isHeld)
            .opacity(isWorking ? 0 : 1)
            .overlay { if isWorking { ProgressView().controlSize(.mini) } }
    }
}

/// Something that can be cleaned away: what it is · why · what comes back · the button that does it.
struct CleanLine: View {
    let name: String
    let tag: UsageLine.Flag?
    let detail: String
    let amount: String
    /// It is being cleaned away right now.
    var working: String? = nil
    let id: String
    var isManual = false
    /// In the place of the button: hog cannot say that nobody needs it.
    var unsure: String? = nil
    let isOpen: Bool
    var spoken = ""
    let open: () -> Void

    var body: some View {
        HStack(spacing: 6) {
            Button(action: open) {
                HStack(spacing: 6) {
                    LineIcon(symbol: "circle.dashed")
                    TwoTexts(title: name, tag: tag, detail: detail)
                    Spacer(minLength: 2)
                    NumberCell(text: amount, width: Theme.colUsed).opacity(working == nil ? 1 : 0)
                }
                .frame(maxHeight: .infinity).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .spoken(spoken, isOpen: isOpen)
            // Under the words it keeps its place, so nothing else on the line moves.
            if let unsure {
                Text(unsure).font(.callout).foregroundStyle(Theme.quietText).lineLimit(1).accessibilityHidden(true)  // the line says it
            } else {
                CleanButton(id: id, isManual: isManual).opacity(working == nil ? 1 : 0)
            }
        }
        .overlay(alignment: .trailing) { if let working { WorkingWords(words: working) } }
        .line(Theme.rowTwo)
    }
}

/// Something that takes the machine and cannot be cleaned away: said all the same, with what helps.
struct NoticeLine: View {
    let symbol: String
    let name: String
    let tag: UsageLine.Flag?
    let detail: String
    let measure: String
    let isOpen: Bool
    var spoken = ""
    let open: () -> Void

    var body: some View {
        Button(action: open) {
            HStack(spacing: 6) {
                LineIcon(symbol: symbol)
                TwoTexts(title: name, tag: tag, detail: detail)
                Spacer(minLength: 4)
                Text(measure).font(.callout.weight(.medium)).monospacedDigit().lineLimit(1)
                Image(systemName: "chevron.right").font(.caption2.weight(.semibold)).foregroundStyle(.tertiary).rotationEffect(.degrees(isOpen ? 90 : 0)).frame(width: 10)
            }
            .line(Theme.rowTwo)
        }
        .buttonStyle(.plain)
        .spoken(spoken, isOpen: isOpen)
    }
}

/// A name with its tag, and one line under it.
struct TwoTexts: View {
    let title: String
    var tag: UsageLine.Flag? = nil
    let detail: String

    var body: some View {
        // What it is has to be readable: where the tag would cut the name short, the tag stands in front of the words under it.
        ViewThatFits(in: .horizontal) {
            if tag != nil { lines(tagAbove: true) }
            lines(tagAbove: false)
        }
    }

    private func lines(tagAbove: Bool) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            HStack(spacing: 5) {
                Text(title).fontWeight(.medium).lineLimit(1).truncationMode(.tail)
                if let tag, tagAbove { Tag(text: tag.text, kind: tag.kind) }
            }
            HStack(spacing: 5) {
                if let tag, !tagAbove { Tag(text: tag.text, kind: tag.kind) }
                // Its length decides nothing: it may be cut.
                Text(detail).font(.subheadline).tracking(-0.2).foregroundStyle(Theme.quietText).monospacedDigit().lineLimit(1).truncationMode(.tail).frame(minWidth: 0, idealWidth: 0, maxWidth: .infinity, alignment: .leading)
            }
        }
    }
}

// MARK: A question

/// One more question before something is lost: what is lost, what is not, and the two answers. Drawn over the page (`Sheet`).
struct AskCard: View {
    let title: String
    let points: [String]
    /// To be copied.
    var command: String? = nil
    let cancel: String
    /// `nil`: there is nothing to agree to, only something to read.
    let confirm: String?
    var isBusy = false
    let onCancel: () -> Void
    let onConfirm: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.s2) {
            Text(title).font(.title3.weight(.semibold)).fixedSize(horizontal: false, vertical: true).accessibilityAddTraits(.isHeader)
            VStack(alignment: .leading, spacing: 3) {
                ForEach(Array(points.enumerated()), id: \.offset) { _, p in
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text("•").foregroundStyle(Theme.quietText).accessibilityHidden(true)
                        Rich(p)
                    }
                }
            }
            .font(.body)
            if let command {
                Text(command).font(.caption.monospaced()).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 8).padding(.vertical, 6).frame(maxWidth: .infinity, alignment: .leading)
                    .background(.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: Theme.rRow, style: .continuous))
            }
            HStack(spacing: Theme.s2) {
                Spacer()
                if isBusy { ProgressView().controlSize(.small) }
                Button(cancel, action: onCancel).keyboardShortcut(.cancelAction).glassButton().buttonBorderShape(.capsule).track("ask:cancel")
                if let confirm { Button(confirm, action: onConfirm).glassButton(prominent: true, tint: Theme.stopFill).buttonBorderShape(.capsule).disabled(isBusy).track("ask:confirm") }
            }
            .controlSize(.large).padding(.top, 6)
        }
    }
}

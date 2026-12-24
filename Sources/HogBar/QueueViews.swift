import HogCore
import SwiftUI

/// "Lệnh của Claude": the commands that go through the queue — paused, running, waiting — and what a person can do about each. Only
/// there when there is something to say (`HogModel.showsQueue`). A line opens in place: the whole command, why, and its buttons.
struct QueueModule: View {
    @EnvironmentObject var model: HogModel
    /// Lines on the main page; the rest are one click away.
    static let lines = 5

    var body: some View {
        let all = QueueList.order(model.queue)
        VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .firstTextBaseline) {
                Text(model.t("Lệnh của Claude", "Claude's commands")).font(.headline)
                Spacer()
                QueueState()
            }
            .padding(.bottom, 2)
            QueueSwitch()
            if all.isEmpty { QueueEmpty() }
            QueueList(commands: Array(all.prefix(Self.lines)))
            if all.count > Self.lines {
                Button { model.page = .queue } label: {
                    HStack {
                        Text(model.t("Xem cả \(all.count) lệnh", "See all \(all.count)"))
                        Spacer()
                        Image(systemName: "chevron.right").font(.caption)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain).foregroundStyle(.tint).font(.callout).padding(.vertical, 4).hoverRow()
            }
        }
        .padding(.horizontal, Theme.s3).padding(.top, Theme.s2).padding(.bottom, 4)  // like "Đang chạy": the last row brings its own space
        .module()
    }
}

/// Is there room, or why not: grey with room, red when nothing more gets in, orange while hog does not coordinate (then: how long).
struct QueueState: View {
    @EnvironmentObject var model: HogModel
    var body: some View {
        let q = model.queue
        Text(q.offLeft(at: model.queueAt, model.lang) ?? q.headline(model.lang)).font(.caption).monospacedDigit().lineLimit(1)
            .foregroundStyle(q.offUntil != nil ? Color.orange : q.accepting ? Color.secondary : Color.red)
    }
}

/// Who coordinates when it is not hog: nobody for a while (with the way back), or the backup tool.
struct QueueSwitch: View {
    @EnvironmentObject var model: HogModel
    var body: some View {
        let q = model.queue
        if q.offUntil != nil {
            HStack(spacing: Theme.s2) {
                Group {
                    Image(systemName: "pause.circle").frame(width: QueueRow.icon)
                    Text(q.headline(model.lang))
                }
                .foregroundStyle(.orange)
                Spacer()
                Button(model.t("Bật lại", "Turn on")) { model.setCoordinating(true) }.glassButton().controlSize(.small)
            }
            .font(.callout).padding(.bottom, 2)
        } else if q.byBackup {
            Text(model.t("Công cụ dự phòng đang xếp hàng thay hog.", "The backup tool is running the queue for hog.")).font(.caption).foregroundStyle(.secondary)
        } else if model.keeperDown {
            Text(model.t("Phần chạy nền của hog đang tắt. Lệnh vẫn xếp hàng và được canh, chỉ thiếu phần cứu lệnh lọt lưới.",
                         "hog's background part is not running. Commands still queue and are watched; only what falls through is missed."))
                .font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// As high as a row: when the last command ends, the page under the pointer stays where it is.
struct QueueEmpty: View {
    @EnvironmentObject var model: HogModel
    var body: some View {
        Text(model.t("Không có lệnh nào đang chạy hay chờ.", "Nothing runs or waits.")).font(.callout).foregroundStyle(.secondary).frame(minHeight: QueueRow.height)
    }
}

struct QueueList: View {
    let commands: [QueueOverview.Command]

    /// What needs a person first, then what runs, then the line in its order.
    static func order(_ q: QueueOverview) -> [QueueOverview.Command] { q.paused + q.running + q.waiting }

    var body: some View { ForEach(commands) { QueueRow(c: $0) } }
}

/// One command: state · what it does · where · memory; opened: the command itself, the reason, the buttons that make sense now.
struct QueueRow: View {
    @EnvironmentObject var model: HogModel
    let c: QueueOverview.Command
    static let icon: CGFloat = 16, height: CGFloat = 36

    var open: Bool { model.openCommand == c.id }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button { withAnimation(.easeOut(duration: 0.15)) { model.openCommand = open ? nil : c.id } } label: {
                HStack(spacing: Theme.s2) {
                    Image(systemName: symbol).font(.title3).foregroundStyle(tone).frame(width: Self.icon).accessibilityLabel(stateWord)
                    VStack(alignment: .leading, spacing: 0) {
                        Text(title).lineLimit(1).truncationMode(.tail)
                        Text(line).font(.caption).monospacedDigit().foregroundStyle(.secondary).lineLimit(1).truncationMode(.tail)
                    }
                    Spacer(minLength: 4)
                    Text(memory).monospacedDigit().foregroundStyle(.secondary).fixedSize()
                    Image(systemName: "chevron.right").font(.caption2.weight(.semibold)).foregroundStyle(.tertiary).rotationEffect(.degrees(open ? 90 : 0))
                }
                .font(.callout)
                .frame(minHeight: Self.height)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .hoverRow()
            .accessibilityHint(model.t("Mở để xem lệnh và các nút", "Opens the command and its buttons"))
            if open { detail }
        }
    }

    var symbol: String {
        switch c.state {
        case .running: "play.circle.fill"
        case .paused: "pause.circle.fill"
        case .waiting(let n): n <= 50 ? "\(n).circle" : "ellipsis.circle"
        }
    }

    var tone: Color {
        switch c.state { case .running: .green; case .paused: .orange; case .waiting: .secondary }
    }

    var stateWord: String {
        switch c.state {
        case .running: model.t("Đang chạy", "Running")
        case .paused: model.t("Tạm dừng", "Paused")
        case .waiting(let n): model.t("Đang chờ, thứ \(n)", "Waiting, number \(n)")
        }
    }

    var title: String { c.kind ?? c.name }

    var line: String {
        let place = c.place.isEmpty ? "" : c.place + " · "
        let time = Format.duration(Int64(max(0, min(model.queueAt.timeIntervalSince(c.since), 1e9))), model.lang)
        return switch c.state {
        case .running: place + time
        case .paused: place + model.t("tạm dừng vì thiếu RAM", "paused, not enough memory")
        case .waiting: place + model.t("chờ \(time)", "waiting \(time)")
        }
    }

    /// In use while it runs, needed while it waits.
    var memory: String {
        switch c.state {
        case .running, .paused: c.usedGb.map { QueueText.gb($0, model.lang) } ?? "–"
        case .waiting: model.t("cần ", "needs ") + QueueText.gb(c.askedGb, model.lang)
        }
    }

    var detail: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(c.name).font(.caption.monospaced()).lineLimit(3).truncationMode(.tail).textSelection(.enabled)
            Text(explanation).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: Theme.s2) {
                Spacer()
                if let asked = model.asked[c.id] {
                    ProgressView().controlSize(.mini)
                    Text(working(asked.what)).font(.caption).foregroundStyle(.secondary)
                } else {
                    buttons
                }
            }
            .controlSize(.small)
            .frame(minHeight: 24)  // the same height with buttons and without: nothing jumps after a click
        }
        .padding(.leading, Self.icon + Theme.s2).padding(.bottom, Theme.s2)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    var explanation: String {
        switch c.state {
        case .running where c.isOutside:
            model.t("Lệnh này đang thay đổi thứ ở ngoài máy (cơ sở dữ liệu, kho mã, máy chủ), nên thiếu RAM hog cũng không cho nó nghỉ. Dừng ngang có thể để lại việc dở dang.",
                    "It is changing something outside this machine (a database, a repository, a server), so hog does not pause it. Stopping it now may leave that half done.")
        case .running where c.rescued:
            model.t("hog canh hộ lệnh này vì không ai canh nó. Máy thiếu RAM thì nó nghỉ trước. Dừng thì phần đang làm dở sẽ mất.",
                    "hog looks after it because nobody else does. If memory runs short it is paused first. If you stop it, unfinished work is lost.")
        case .running where c.guessed:
            model.t("hog dành sẵn \(QueueText.gb(c.askedGb, .vi)) cho lệnh này, cần thêm thì tự tăng. Dừng thì Claude biết, phần đang làm dở sẽ mất.",
                    "hog keeps \(QueueText.gb(c.askedGb, .en)) for it, and more if it needs more. If you stop it, Claude is told and unfinished work is lost.")
        case .running:
            model.t("Được dùng tối đa \(QueueText.gb(c.askedGb, .vi)). Dừng thì Claude biết, phần đang làm dở sẽ mất.",
                    "May use up to \(QueueText.gb(c.askedGb, .en)). If you stop it, Claude is told and unfinished work is lost.")
        case .paused:
            model.t("Máy thiếu RAM nên hog cho lệnh này nghỉ. Đủ chỗ thì nó tự chạy tiếp, không mất gì.",
                    "The machine ran short of memory, so hog paused it. It goes on by itself when there is room; nothing is lost.")
        case .waiting(let n):
            c.why.map { $0.capitalizedFirst + "." }
                ?? (n == 1 ? model.t("Đứng đầu hàng, vào ngay khi máy đủ chỗ.", "Next in line, as soon as there is room.") : model.t("Đứng thứ \(n) trong hàng.", "Number \(n) in line."))
        }
    }

    /// Only what works right now.
    @ViewBuilder var buttons: some View {
        switch c.state {
        case .running:
            Button(model.t("Dừng", "Stop")) { model.ask(.cancel, c) }.glassButton(prominent: true).tint(.red)
        case .paused:
            Button(model.t("Dừng hẳn", "Stop for good")) { model.ask(.cancel, c) }.glassButton()
            Button(model.t("Chạy tiếp", "Go on")) { model.ask(.resume, c) }.glassButton(prominent: true)
        case .waiting(let n):
            Button(model.t("Huỷ", "Cancel")) { model.ask(.cancel, c) }.glassButton()
            if n > 1 { Button(model.t("Chạy trước", "Run first")) { model.ask(.first, c) }.glassButton(prominent: true) }
        }
    }

    func working(_ what: QueueControl.Ask) -> String {
        switch what {
        case .cancel: model.t("Đang dừng…", "Stopping…")
        case .first: model.t("Đang đưa lên đầu…", "Moving to the front…")
        case .resume: model.t("Đang cho chạy tiếp…", "Going on…")
        }
    }
}

/// Every command, when there are more than the main page shows.
struct QueuePage: View {
    @EnvironmentObject var model: HogModel

    var body: some View {
        let all = QueueList.order(model.queue)
        VStack(alignment: .leading, spacing: Theme.s2) {
            BackButton()
            HStack(alignment: .firstTextBaseline) {
                Text(model.t("Lệnh của Claude", "Claude's commands")).font(.title3.weight(.semibold))
                Spacer()
                QueueState()
            }
            QueueSwitch()
            if all.isEmpty { QueueEmpty() }
            ScrollView {
                VStack(alignment: .leading, spacing: 0) { QueueList(commands: all) }.padding(.horizontal, 6)  // room for the light under the pointer
            }
            .padding(.horizontal, -6)
            .frame(maxHeight: 460)
        }
        .padding(Theme.s3)
    }
}

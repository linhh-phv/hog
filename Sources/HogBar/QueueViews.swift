import HogCore
import SwiftUI

/// "Lệnh của Claude": the commands that go through the queue — paused, running, waiting — and what a person can do about each. Only
/// there when there is something to say (`HogModel.showsQueue`). A line opens in place: the whole command, why, and its buttons.
struct QueueModule: View {
    @EnvironmentObject var model: HogModel
    @EnvironmentObject var board: QueueBoard
    /// Lines on the main page; the rest are one click away.
    static let lines = 5

    var body: some View {
        let all = QueueList.order(board.queue)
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
    @EnvironmentObject var board: QueueBoard
    var body: some View {
        let q = board.queue
        Text(q.offLeft(at: board.at, model.lang) ?? q.headline(model.lang)).font(.caption).monospacedDigit().lineLimit(1)
            .foregroundStyle(q.offUntil != nil ? Color.orange : q.accepting ? Color.secondary : Color.red)
    }
}

/// Who coordinates when it is not hog: nobody for a while (with the way back), or the backup tool.
struct QueueSwitch: View {
    @EnvironmentObject var model: HogModel
    @EnvironmentObject var board: QueueBoard
    var body: some View {
        let q = board.queue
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
            Text(model.t("Phần chạy nền của hog đang tắt. Lệnh vẫn xếp hàng và được canh. Khởi động lại máy là nó bật lại; vẫn tắt thì chạy lại bộ cài hog.",
                         "hog's background part is off. Commands still queue and are watched. Restarting the Mac starts it again; if it stays off, run hog's installer again."))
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
    @EnvironmentObject var board: QueueBoard
    let c: QueueOverview.Command
    static let icon: CGFloat = 16, height: CGFloat = 36

    var open: Bool { board.opened == c.id }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button { withAnimation(.easeOut(duration: 0.15)) { board.opened = open ? nil : c.id } } label: {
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
        let time = Format.duration(Int64(max(0, min(board.at.timeIntervalSince(c.since), 1e9))), model.lang)
        return switch c.state {
        case .running where c.isLeaving: place + model.t("đang dừng hẳn", "being stopped")
        case .running: place + time
        case .paused: place + model.t("tạm dừng, chờ đủ RAM", "paused until there is room")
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
            Group {
                if c.isDescribed {
                    Text(model.t("Lời mô tả của Claude: “\(c.name)”", "Claude's description: “\(c.name)”"))
                } else {
                    Text(c.name).font(.caption.monospaced())
                }
            }
            .font(.caption).lineLimit(3).truncationMode(.tail).textSelection(.enabled)
            Text(explanation).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            let all = QueueButton.all(for: c, keeperDown: model.keeperDown), asked = board.asked[c.id]
            if asked != nil || !all.isEmpty {
                HStack(spacing: Theme.s2) {
                    if let asked {
                        Spacer()
                        ProgressView().controlSize(.mini)
                        Text(working(asked.what)).font(.caption).foregroundStyle(.secondary)
                    } else {
                        buttons(all.filter { $0.side == .leading })
                        Spacer()
                        buttons(all.filter { $0.side == .trailing })
                    }
                }
                .disabled(board.locked.contains(c.id))
                .controlSize(.small)
                .frame(minHeight: 24)  // the same height with buttons and without: nothing jumps after a click
            }
        }
        .padding(.leading, Self.icon + Theme.s2).padding(.bottom, Theme.s2)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    var explanation: String {
        switch c.state {
        case .running where c.isLeaving:
            model.t("hog đang dừng hẳn lệnh này. Vài giây nữa nó mới thoát xong.", "hog is stopping it for good. It takes a few seconds to end.")
        case .running where c.rescued && model.keeperDown:
            model.t("Lệnh này do phần chạy nền của hog canh, mà phần đó đang tắt nên không dừng được từ đây.",
                    "hog's background part looks after it, and that part is off, so it cannot be stopped from here.")
        case .running where c.isOutside:
            model.t("Lệnh này đang thay đổi thứ ở ngoài máy (cơ sở dữ liệu, máy chủ), nên thiếu RAM thì nó nhường sau cùng.",
                    "It is changing something outside this machine (a database, a server), so when memory runs short it is the last one to give way.")
        case .running where c.rescued:
            model.t("hog canh hộ lệnh này vì không ai canh nó. Máy thiếu RAM thì nó nghỉ trước.",
                    "hog looks after it because nobody else does. If memory runs short it is paused first.")
        case .running where c.isOver:
            model.t("Lệnh này dùng nhiều RAM hơn dự tính. Máy còn chỗ thì cứ chạy, thiếu RAM thì nó nghỉ trước.",
                    "It uses more memory than planned. That is fine while there is room; if memory runs short it is paused first.")
        case .running:
            model.t("hog dành sẵn \(QueueText.gb(c.askedGb, .vi)) cho lệnh này, cần thêm thì tự tăng.",
                    "hog keeps \(QueueText.gb(c.askedGb, .en)) for it, and more if it needs more.")
        case .paused:
            model.t("hog cho lệnh này nghỉ để máy không cạn RAM. Đủ chỗ thì nó tự chạy tiếp, không mất gì.",
                    "hog paused it so that the machine does not run out of memory. It goes on by itself when there is room; nothing is lost.")
        case .waiting(let n):
            (c.isWanted ? model.t("Bạn đã cho lệnh này đi trước. ", "You put this one first. ") : "") + (c.why.map { $0.capitalizedFirst + "." }
                ?? (n == 1 ? model.t("Đứng đầu hàng, vào ngay khi máy đủ chỗ.", "Next in line, as soon as there is room.") : model.t("Đứng thứ \(n) trong hàng.", "Number \(n) in line.")))
        }
    }

    func buttons(_ some: [QueueButton]) -> some View {
        ForEach(some, id: \.ask) { b in Button(word(b)) { model.press(b, c) }.glassButton(prominent: b.side == .trailing) }
    }

    /// Dots where one more question follows, like "Dừng…" everywhere else in the menu.
    func word(_ b: QueueButton) -> String {
        switch (b.ask, c.state) {
        case (.cancel, .waiting): model.t("Huỷ", "Cancel")
        case (.cancel, .paused): model.t("Dừng hẳn…", "Stop for good…")
        case (.cancel, .running): model.t("Dừng…", "Stop…")
        case (.resume, _): model.t("Chạy tiếp", "Go on")
        // In front of it nobody stands: what is left to skip is the queue's share.
        case (.first, .waiting(position: 1)): model.t("Chạy ngay", "Run now")
        case (.first, _), (.ahead, _): model.t("Chạy trước", "Run first")
        }
    }

    func working(_ what: QueueControl.Ask) -> String {
        switch (what, c.state) {
        case (.cancel, .waiting): model.t("Đang huỷ…", "Cancelling…")
        case (.cancel, _): model.t("Đang dừng…", "Stopping…")
        case (.first, .waiting(position: 1)): model.t("Đang cho chạy…", "Starting…")
        case (.first, _), (.ahead, _): model.t("Đang đưa lên đầu…", "Moving to the front…")
        case (.resume, _): model.t("Đang cho chạy tiếp…", "Going on…")
        }
    }
}

/// "Dừng…" on a command's line: what is lost, then the button that really stops it.
struct QueueStopSheet: View {
    @EnvironmentObject var model: HogModel
    @EnvironmentObject var board: QueueBoard
    let c: QueueOverview.Command

    /// The command as it is now: it may have been paused, or gone on, since the question came up.
    var now: QueueOverview.Command { QueueList.order(board.queue).first { $0.id == c.id } ?? c }

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.s2) {
            Text(model.t("Dừng hẳn lệnh này?", "Stop this command for good?")).font(.headline)
            Text((c.kind ?? c.name) + (c.place.isEmpty ? "" : " · " + c.place)).font(.callout).lineLimit(2)
            Points(text: cost).font(.callout).foregroundStyle(.secondary)
            HStack(spacing: Theme.s2) {
                Spacer()
                Button(model.t("Không dừng", "Keep it")) { model.question = nil }.keyboardShortcut(.cancelAction).glassButton()
                Button(model.t("Dừng hẳn", "Stop")) { model.confirmStopCommand(c) }
                    .glassButton(prominent: true).tint(.red).disabled(board.locked.contains(c.id))
            }
            .padding(.top, 4)
        }
    }

    var cost: String {
        let lost = model.t("Phần đang làm dở sẽ mất. Claude được báo là lệnh đã bị dừng.", "Unfinished work is lost. Claude is told that it was stopped.")
        if now.state == .paused { return lost + "\n" + model.t("Cứ để yên thì khi đủ RAM nó tự chạy tiếp, không mất gì.", "Left alone it goes on by itself when there is room, and nothing is lost.") }
        if now.isOutside {
            return lost + "\n" + model.t("Nó đang thay đổi thứ ở ngoài máy (cơ sở dữ liệu, máy chủ). hog ngắt kết nối trước để bên kia bỏ phần làm dở, rồi mới dừng hẳn.",
                                         "It is changing something outside this machine (a database, a server). hog cuts the connection first, so the other side drops what is half done, and then stops it.")
        }
        return lost
    }
}

/// The switch "Tạm ngưng điều phối" while commands wait or are paused.
struct QueueOffSheet: View {
    @EnvironmentObject var model: HogModel
    @EnvironmentObject var board: QueueBoard

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.s2) {
            Text(model.t("Tạm ngưng điều phối?", "Stop coordinating?")).font(.headline)
            Points(text: (board.queue.offWarning(model.lang) ?? model.t("Giờ không còn lệnh nào đang chờ.", "No command waits any more.")) + "\n"
                   + model.t("Sau 1 giờ hog tự điều phối lại.", "After an hour hog coordinates again by itself."))
                .font(.callout).foregroundStyle(.secondary)
            HStack(spacing: Theme.s2) {
                Spacer()
                Button(model.t("Để như cũ", "Leave it on")) { model.question = nil }.keyboardShortcut(.cancelAction).glassButton()
                Button(model.t("Vẫn tạm ngưng", "Switch it off")) { model.setCoordinating(false) }.glassButton(prominent: true).tint(.red)
            }
            .padding(.top, 4)
        }
    }
}

/// Every command, when there are more than the main page shows.
struct QueuePage: View {
    @EnvironmentObject var model: HogModel
    @EnvironmentObject var board: QueueBoard

    var body: some View {
        let all = QueueList.order(board.queue)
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

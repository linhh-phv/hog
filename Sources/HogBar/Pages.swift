import AppKit
import HogCore
import SwiftUI

struct MenuView: View {
    @EnvironmentObject var model: HogModel

    var body: some View {
        ZStack(alignment: .top) {
            CappedColumn(tallest: model.tallest) { page }
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { if model.page == .main { model.mainHeight = $0 } }
                // The other pages are as high as the main one: going there and back does not resize the menu.
                .frame(minHeight: model.page == .main ? nil : min(model.mainHeight, model.tallest), alignment: .top)
                .environment(\.calm, model.menu?.status.tone == .working)
            // Over the page, not in it: what was just pressed stays where it was.
            .overlay(alignment: .bottom) {
                if let toast = model.toast {
                    // It lies over lines with buttons, so it only says something: a press goes to what is under it.
                    ToastBar(toast: toast).padding(.horizontal, Theme.s3).padding(.bottom, model.page == .main ? 48 : Theme.s3).allowsHitTesting(false).transition(.opacity)
                }
            }
            .animation(.easeOut(duration: 0.2), value: model.toast)
            // Outside the modules' container (`Glass`): a sheet's glass must not blend with the modules under it (user 2026-10-27: the page
            // showed through the "Dọn" confirmation and its text overlapped).
            sheets
        }
        .frame(width: Theme.width)
        .coordinateSpace(.named("menu"))
        .onPreferenceChange(LineFrames.self) { frames in Task { @MainActor in Theme.frames = frames } }
    }

    @ViewBuilder private var page: some View {
        switch model.page {
        case .main:
            if let m = model.menu {
                MenuHead(m: m)
                JumpBar(items: m.jumps(model.lang), current: model.section ?? "run") { id in withAnimation(.easeOut(duration: 0.2)) { model.section = id } }
                    .padding(.horizontal, 14).padding(.bottom, Theme.s2)
                MenuBody(m: m).layoutValue(key: CappedColumn.Gives.self, value: true)
                VStack(spacing: 0) {
                    Divider()
                    MenuFoot(takenAt: m.isPending ? nil : m.takenAt)
                }
            } else {
                Loading()
            }
        case .entry(let g, let e): Scrolls { EntryPage(groupId: g, entryId: e) }
        case .all: AllPage()
        case .settings: Scrolls { SettingsPage() }
        }
    }

    @ViewBuilder private var sheets: some View {
        let cancel = model.t("Thôi", "Cancel")
        // One after the other are two questions: the second begins like the first, with buttons that rest for a moment.
        if let plan = model.stopPlan { Sheet { StopSheet(plan: plan) }.id(plan.planId) }
        switch model.question {
        case .stopJob(let id)?:
            if let job = model.menu?.queue.job(id) {
                Sheet {
                    AskCard(title: job.stop?.title ?? model.t("Dừng \(job.title)?", "Stop \(job.title)?"), points: (job.stop?.points ?? []).map(\.rich), cancel: cancel,
                            confirm: job.stop?.confirm ?? model.t("Dừng", "Stop"), isBusy: model.board.locked.contains(id), onCancel: { model.question = nil }, onConfirm: { model.confirmStopJob(id) })
                }
            }
        case .clean(let id)?:
            if let c = model.menu?.cleanups.first(where: { $0.id == id }) {
                Sheet {
                    AskCard(title: c.sheet?.title ?? model.t("Dừng \(c.name)?", "Stop \(c.name)?"), points: (c.sheet?.points ?? [c.loses]).map(\.rich),
                            cancel: c.manual ? MenuText.label(.close, model.lang) : cancel, confirm: c.manual ? nil : c.sheet?.confirm ?? model.t("Dừng", "Stop"), onCancel: { model.question = nil }, onConfirm: { model.runClean(id) })
                }
            }
        case .turnOff?:
            Sheet {
                AskCard(title: model.t("Tắt queue?", "Switch the queue off?"),
                        points: [model.board.queue.offWarning(model.lang) ?? model.t("Giờ không còn job nào đang chờ.", "No job waits any more."),
                                 model.t("Sau 1 giờ hog tự bật lại.", "After an hour hog switches it on again.")],
                        cancel: cancel, confirm: model.t("Tắt", "Switch off"), onCancel: { model.question = nil }, onConfirm: { model.setCoordinating(false) })
            }
        case nil: EmptyView()
        }
    }
}

extension MenuQueue {
    func job(_ id: Int32) -> Job? { (paused + running + waiting).first { $0.id == id } }
}

/// A confirmation over the menu: dimmed backdrop + a card. The card is opaque (window background) with glass only at its
/// edge: clear glass let the page's text show through and mix with the card's (user 2026-10-27).
struct Sheet<Content: View>: View {
    @ViewBuilder let content: Content
    /// It comes up under the pointer: the second click of a double click, or one meant for what was there before, must not be the answer.
    @State private var isReady = Theme.offscreen
    static var restS: Double { 0.6 }

    var body: some View {
        ZStack(alignment: .top) {
            Color.black.opacity(0.4)
                .contentShape(Rectangle()).onTapGesture {}  // the page under it is not clickable while the sheet is open
            Group {
                if Theme.offscreen {
                    content.padding(Theme.s4).background(Color(nsColor: .windowBackgroundColor), in: .rect(cornerRadius: Theme.rSheet))
                } else {
                    content.padding(Theme.s4)
                        .background(Color(nsColor: .windowBackgroundColor), in: .rect(cornerRadius: Theme.rSheet))
                        .glassEffect(.regular, in: .rect(cornerRadius: Theme.rSheet))
                }
            }
            .allowsHitTesting(isReady)
            .shadow(color: .black.opacity(0.25), radius: 14, y: 6)
            .padding(Theme.s3).padding(.top, 48)
        }
        .task {
            try? await Task.sleep(for: .seconds(Self.restS))
            isReady = true
        }
    }
}

/// What came of the last press, over the foot of whatever page is open.
struct ToastBar: View {
    let toast: HogModel.Toast
    var body: some View {
        Label(toast.text, systemImage: toast.failed ? "exclamationmark.triangle.fill" : "checkmark").font(.callout).foregroundStyle(.primary)
            .labelStyle(ToastLabel(tint: toast.failed ? Theme.warn : Theme.ok))
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, Theme.s3).padding(.vertical, 9)
            .background(Color(nsColor: .windowBackgroundColor), in: RoundedRectangle(cornerRadius: 13, style: .continuous))
            .shadow(color: .black.opacity(0.28), radius: 11, y: 6)
    }
}

private struct ToastLabel: LabelStyle {
    let tint: Color
    func makeBody(configuration: Configuration) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: Theme.s2) {
            configuration.icon.fontWeight(.bold).foregroundStyle(tint)
            configuration.title.monospacedDigit()
        }
    }
}

/// The modules of a page are glass of the same material, and blend as they move. Always inside what scrolls, never around it: the container draws its glass, and what stands on it, at its own place
/// in the menu, and nothing that scrolls inside it is cut off. The modules went on under the foot of the menu, over its buttons.
struct Glass<Content: View>: View {
    @ViewBuilder let content: Content
    var body: some View { GlassEffectContainer(spacing: Theme.s2) { content } }
}

/// A page that scrolls as a whole when the screen is too low for it.
struct Scrolls<Content: View>: View {
    @ViewBuilder let content: Content
    var body: some View {
        ScrollView { Glass { content } }.scrollBounceBehavior(.basedOnSize).layoutValue(key: CappedColumn.Gives.self, value: true)
    }
}

/// Stacks the parts of the menu. Together they are as high as they like, up to the height of the screen; past that the part that
/// scrolls gives way, and what stands above and below it stays in sight.
struct CappedColumn: Layout {
    struct Gives: LayoutValueKey { static let defaultValue = false }
    let tallest: CGFloat

    private func heights(_ width: CGFloat?, _ subviews: Subviews) -> [CGFloat] {
        let wanted = subviews.map { $0.sizeThatFits(ProposedViewSize(width: width, height: nil)).height }
        let over = max(0, wanted.reduce(0, +) - tallest)
        return zip(subviews, wanted).map { $0[Gives.self] ? max(0, $1 - over) : $1 }
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        CGSize(width: proposal.width ?? Theme.width, height: heights(proposal.width, subviews).reduce(0, +))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for (view, height) in zip(subviews, heights(bounds.width, subviews)) {
            view.place(at: CGPoint(x: bounds.minX, y: y), proposal: ProposedViewSize(width: bounds.width, height: height))
            y += height
        }
    }
}

/// Before the first look at the queue is back: a moment, as high as a page so that the menu does not open small and grow.
struct Loading: View {
    @EnvironmentObject var model: HogModel
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            StatusLine(tone: .working, title: model.t("Đang xem máy…", "Looking at the machine…"), detail: model.t("Khoảng 2 giây", "About 2 seconds"))
            Spacer(minLength: 0)
        }
        .padding(14).frame(height: 420, alignment: .top)
    }
}

// MARK: Entry

/// One thing: numbers, why it is suggested, and the actions (copy info to ask about it; stop when possible).
struct EntryPage: View {
    @EnvironmentObject var model: HogModel
    let groupId: String
    let entryId: String
    /// What it runs (cleaned like "Chép thông tin"); read when the page opens, not on every redraw.
    @State private var command: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
          PageHead(title: "")
          VStack(alignment: .leading, spacing: Theme.s3) {
            if let (g, e) = model.usageLine(groupId, entryId) {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 4) {
                        Text(e.name).font(.title3.weight(.semibold))
                        if e.unknown { Image(systemName: "questionmark.circle").foregroundStyle(.orange) }
                    }
                    Text(subtitle(g, e)).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                if let what = e.summary { Points(text: what).font(.callout) }
                Grid(alignment: .leading, horizontalSpacing: Theme.s3, verticalSpacing: 4) {
                    row("RAM", e.bytes.map { Format.bytes($0, model.lang) } ?? "–")
                    row("CPU", e.cpu.map { Format.percent($0, model.lang) + model.t(" của cả máy", " of the machine") } ?? "–")
                    if e.pids.count > 1 { row("Process", "\(e.pids.count)") }
                    if let age = age(e) { row(model.t("Đã chạy", "Running for"), Format.duration(age, model.lang)) }
                    if !e.detail.isEmpty { row(model.t("Mạng", "Network"), e.detail) }
                    if let command {
                        GridRow(alignment: .firstTextBaseline) {
                            Text(model.t("Lệnh", "Runs")).foregroundStyle(.secondary)
                            Text(command).font(.caption.monospaced()).lineLimit(3).truncationMode(.tail).textSelection(.enabled)
                        }
                    }
                }
                .font(.callout)
                .padding(Theme.s3).frame(maxWidth: .infinity, alignment: .leading).module()
                let f = e.itemId.flatMap { id in model.snapshot?.findings.first { $0.itemId == id } }
                VStack(alignment: .leading, spacing: Theme.s2) {
                    if let f {
                        Part(title: e.cleanup != nil ? model.t("Vì sao nên dọn", "Why clean it up") : model.t("hog thấy", "hog noticed")) {
                            Points(text: f.reason)
                        }
                    }
                    // Every page says what stopping costs, not only suggestions (user 2026-10-27: "nếu lỡ mình dừng thì sao? nên giải
                    // thích mức độ của nó"): the label and what it means, then the catalog's effect — or that hog does not know.
                    Part(title: model.t("Nếu dừng", "If stopped")) {
                        if let s = e.safety {
                            HStack(alignment: .firstTextBaseline, spacing: 6) {
                                SafetyTag(s: s)
                                Text(Format.safetyMeaning(s, model.lang)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                            }
                        }
                        Points(text: f?.stop.effect ?? e.stopEffect
                               ?? model.t("hog chưa biết thứ này nên chưa biết tắt thì ảnh hưởng gì.", "hog does not know this yet, so it cannot say what stopping it does."))
                    }
                }
                .font(.callout)
                actions(e)
            } else {
                Text(model.t("Không còn thấy thứ này ở lần quét mới nhất — có thể nó đã thoát.", "Not seen in the latest scan — it may have exited."))
                    .font(.callout).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
          }
          .padding(.horizontal, 14).padding(.bottom, Theme.s3)
        }
        .task(id: entryId) { command = model.usageLine(groupId, entryId).flatMap { model.command($0.entry) } }
    }

    func subtitle(_ g: MenuUsage.Row, _ e: Overview.Entry) -> String {
        let part = g.kind == .project ? model.t("Thuộc dự án \(g.name)", "Part of project \(g.name)") : g.name
        guard e.unknown else { return part }
        return part + model.t(" · hog chưa biết thứ này là gì", " · hog does not know what this is yet")
    }

    func age(_ e: Overview.Entry) -> Int64? {
        guard let pid = e.pids.first else { return nil }
        return model.snapshot?.processes.first { $0.pid == pid }?.ageS.value
    }

    @ViewBuilder func row(_ k: String, _ v: String) -> some View {
        GridRow { Text(k).foregroundStyle(.secondary); Text(v).monospacedDigit() }
    }

    @ViewBuilder func actions(_ e: Overview.Entry) -> some View {
        VStack(alignment: .leading, spacing: Theme.s2) {
            if e.unknown {
                Text(model.t("Muốn biết nó là gì? Chép thông tin (đã bỏ tên thư mục, mật khẩu) rồi dán vào chat hỏi Claude. hog không gửi gì đi.",
                             "Want to know what it is? Copy the info (directories, secrets removed) and paste it into a chat with Claude. hog sends nothing."))
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Spacer()
                // Only for what hog does not know: something it knows is explained above, there is nothing to ask
                // (chủ dự án 2026-10-27). `hog explain <item> --share` still copies anything.
                if e.unknown {
                    let copied = model.copied == e.id
                    Button { model.copyShare(e) } label: { Label(copied ? model.t("Đã chép", "Copied") : model.t("Chép thông tin", "Copy info"),
                                                                 systemImage: copied ? "checkmark" : "doc.on.doc") }
                        .glassButton(prominent: true)
                }
                // A line of several processes (×N) is not one thing to stop: stop them from their own app or project.
                if e.pids.count == 1 || e.itemId != nil {
                    Button(e.cleanup?.manual == true ? model.t("Cách đóng", "How to close") : model.t("Dừng…", "Stop…")) {
                        model.prepareStop(e)
                    }
                    .glassButton()
                }
            }
            .controlSize(.regular)
        }
    }
}

// MARK: All processes

/// Everything that runs, with the same lines as the main page and a field to find one. A line inside an opened one goes to the page of that process.
struct AllPage: View {
    @EnvironmentObject var model: HogModel

    var body: some View {
        let m = model.menu, usage = m?.usage
        PageHead(title: m?.processCount.map { MenuText.all(processes: $0, model.lang) } ?? MenuText.label(.running, model.lang))
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass").font(.callout).foregroundStyle(.secondary)
            TextField(model.t("Tìm theo tên process, app, project", "Search processes, apps, projects"), text: $model.search).textFieldStyle(.plain)
            if !model.search.isEmpty {
                Button { model.search = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.tertiary) }.buttonStyle(.plain)
                    .accessibilityLabel(model.t("Xoá", "Clear"))
            }
        }
        .padding(.horizontal, 10).frame(height: 30).searchField()
        .padding(.horizontal, 14).padding(.bottom, Theme.s2)
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                ModuleHead(title: model.t("Mọi thứ đang chạy", "Everything that runs")) {
                    ColumnHeads(isByCPU: model.sort == .cpu, ramHelp: "", cpuHelp: "") { model.sort(by: $0 ? .cpu : .ram) }
                }
                let rows = usage.map(rows) ?? []
                ForEach(rows) { UsageBlock(row: $0, total: m?.meters.totalGb ?? 1, opensLines: true) }
                if rows.isEmpty { EmptyLine(text: usage == nil ? model.t("Đang xem máy…", "Looking at the machine…") : model.t("Không có process nào khớp.", "No matching process.")) }
                if let usage, query.isEmpty {
                    if let s = usage.system { UsageBlock(row: s, total: m?.meters.totalGb ?? 1, opensLines: true) }
                    if let u = usage.unassigned {
                        SoftLine(symbol: u.symbol, name: u.name, ram: "–", cpu: u.cpuPct.map { MenuText.percent($0, model.lang) } ?? "–", help: u.hint ?? "")
                    }
                }
            }
            .padding(.horizontal, Theme.s2).padding(.top, Theme.s2).padding(.bottom, 4)
            .module()
            .padding(.horizontal, 10).padding(.bottom, Theme.s3)
        }
        .scrollBounceBehavior(.basedOnSize)
        .layoutValue(key: CappedColumn.Gives.self, value: true)
    }

    var query: String { model.search.trimmingCharacters(in: .whitespaces).lowercased() }

    /// With the group's name: "chrome helper" finds "Helper (Renderer)" under Google Chrome, as Activity Monitor names it.
    func rows(_ usage: MenuUsage) -> [MenuUsage.Row] {
        model.usageRows(usage).filter { r in query.isEmpty || r.name.lowercased().contains(query) || r.lines.contains { "\(r.name) \($0.name)".lowercased().contains(query) } }
    }
}

// MARK: Settings

struct SettingsPage: View {
    @EnvironmentObject var model: HogModel

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            PageHead(title: model.t("Cài đặt", "Settings"))
            VStack(alignment: .leading, spacing: Theme.s2) {
                VStack(spacing: 0) {
                    SettingRow(title: "Queue", detail: model.t("hog xếp lượt cho job nặng của các Claude session. Tắt thì job chạy thẳng, không ai giữ RAM cho máy.",
                                                              "hog schedules heavy jobs of Claude sessions. Off: jobs run at once and nothing keeps RAM for the machine.")
                               + (model.board.queue.offLeft(at: model.board.at, model.lang).map { " " + model.t("Đang tắt, ", "Off, ") + $0 + "." } ?? "")) {
                        Toggle("Queue", isOn: Binding(get: { model.offUntil == nil && model.question != .turnOff }, set: { model.askCoordinating($0) })).toggleStyle(.switch)
                    }
                    SettingRow(title: model.t("Hiện orphan process nhỏ", "Show small orphan processes"),
                               detail: model.t("Cả những thứ dưới 50 MB. Tắt thì mục Nên dọn chỉ còn thứ đáng dọn.", "Including those under 50 MB. Off: Clean up only lists what is worth it.")) {
                        Toggle("", isOn: $model.showsSmall).toggleStyle(.switch)
                    }
                }
                .padding(.horizontal, Theme.s2).module()
                VStack(spacing: 0) {
                    SettingRow(title: model.t("Ngôn ngữ", "Language")) {
                        Picker("", selection: $model.langSetting) {
                            Text(model.t("Theo máy", "System")).tag(HogModel.LangSetting.system.rawValue)
                            Text("Tiếng Việt").tag(HogModel.LangSetting.vi.rawValue)
                            Text("English").tag(HogModel.LangSetting.en.rawValue)
                        }
                        .pickerStyle(.menu).fixedSize()
                    }
                    SettingRow(title: model.t("Mở cùng máy", "Open at login")) {
                        Toggle("", isOn: Binding(get: { model.launchAtLogin }, set: { model.setLaunchAtLogin($0) })).toggleStyle(.switch)
                    }
                    SettingRow(title: model.t("Mèo chạy theo tải máy", "The cat runs with the load")) { Toggle("", isOn: $model.catRuns).toggleStyle(.switch) }
                    SettingRow(title: model.t("Mèo đổi màu khi máy đầy hoặc nóng", "Colour the cat when full or hot")) { Toggle("", isOn: $model.coloredIcon).toggleStyle(.switch) }
                }
                .padding(.horizontal, Theme.s2).module()
                HStack(alignment: .center, spacing: 10) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text("hog " + Hog.version).fontWeight(.medium)
                        Text((model.menu?.selfBytes.map { model.t("Tự dùng \(Format.bytes($0, model.lang)) RAM", "Uses \(Format.bytes($0, model.lang)) of RAM") + " · " } ?? "") + "PID \(getpid())")
                            .font(.subheadline).foregroundStyle(.secondary).monospacedDigit()
                    }
                    Spacer()
                    LineButton(title: model.t("Thoát", "Quit")) { NSApp.terminate(nil) }
                }
                .padding(.horizontal, 14).padding(.vertical, Theme.s2).module()
                VStack(alignment: .leading, spacing: 2) {
                    Text(model.t("hog không gửi dữ liệu đi đâu. Nhật ký dừng: ~/.local/state/hog/actions.jsonl", "hog sends nothing anywhere. Stop log: ~/.local/state/hog/actions.jsonl"))
                    if let notes = model.overview?.notes, !notes.isEmpty {
                        Text(model.t("Chưa đo được: ", "Not measured: ") + notes.joined(separator: " · ")).fixedSize(horizontal: false, vertical: true)
                    }
                }
                .font(.caption).foregroundStyle(.secondary).padding(.horizontal, 6)
            }
            .padding(.horizontal, 10).padding(.bottom, Theme.s3)
            Spacer(minLength: 0)
        }
    }
}

// MARK: Stop sheets

struct StopSheet: View {
    @EnvironmentObject var model: HogModel
    let plan: StopPlan

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.s2) {
            Text(plan.action == .manual ? model.t("Cách tắt \(plan.label)", "How to stop \(plan.label)")
                 : model.t("Dừng \(plan.label)?", "Stop \(plan.label)?")).font(.headline)
            Text((plan.ownerLabel.map { model.t("Thuộc ", "Owned by ") + $0 } ?? model.t("Không thuộc phiên hay cửa sổ nào", "Not part of a session or window"))
                 + (plan.identity.pid.map { " · PID \($0)" } ?? ""))
                .font(.caption).foregroundStyle(.secondary)
            if let r = plan.reason { Points(text: r).font(.callout) }
            Points(text: plan.effect).font(.callout).foregroundStyle(.secondary)
            if plan.action == .manual {
                Text(plan.steps.joined(separator: "\n").replacingOccurrences(of: "`", with: "")).font(.callout).fixedSize(horizontal: false, vertical: true)
            } else {
                GateList(gates: plan.gates)
            }
            HStack(spacing: Theme.s2) {
                Spacer()
                if model.stopRunning { ProgressView().controlSize(.small) }
                Button(plan.action == .manual || plan.blocked != nil ? model.t("Đóng", "Close") : model.t("Huỷ", "Cancel")) { model.stopPlan = nil }
                    .keyboardShortcut(.cancelAction).glassButton()
                if plan.blocked == nil && plan.action != .manual {
                    let unsure = plan.gates.contains { $0.result == .confirm && ($0.gate == "G2" || $0.gate == "G4") }
                    Button(plan.action == .sigkill ? model.t("Buộc tắt", "Force stop")
                           : (unsure ? model.t("Vẫn dừng", "Stop anyway") : model.t("Dừng", "Stop"))) { model.confirmStop() }
                        .glassButton(prominent: true, tint: Theme.stopFill).disabled(model.stopRunning)
                }
            }
            .padding(.top, 4)
        }
    }
}

struct GateList: View {
    @EnvironmentObject var model: HogModel
    let gates: [GateCheck]
    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(gates, id: \.gate) { g in
                let (symbol, color): (String, Color) = switch g.result {
                case .pass: ("checkmark.circle.fill", .green)
                case .confirm: ("questionmark.circle.fill", .orange)
                case .block: ("xmark.circle.fill", .red)
                }
                Label(g.reason, systemImage: symbol).foregroundStyle(color)
            }
        }
        .font(.caption)
    }
}

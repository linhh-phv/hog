import AppKit
import HogCore
import SwiftUI

struct MenuView: View {
    @EnvironmentObject var model: HogModel

    var body: some View {
        ZStack(alignment: .top) {
            // One container: the modules of a page are glass of the same material, and blend as they move.
            GlassEffectContainer(spacing: Theme.s2) {
                CappedColumn(tallest: model.tallest) {
                    if let toast = model.toast { ToastBar(toast: toast) }
                    Group {
                        switch model.page {
                        case .main: Scrolls { MainPage() }
                        case .entry(let g, let e): Scrolls { EntryPage(groupId: g, entryId: e) }
                        case .settings: Scrolls { SettingsPage() }
                        // These keep their own title or search field in place and scroll only the list.
                        case .all: AllPage()
                        case .system: SystemPage()
                        case .queue: QueuePage()
                        }
                    }
                    if model.page == .main {
                        VStack(spacing: 0) {
                            Divider()
                            Footer()
                        }
                    }
                }
            }
            // Outside that container: a sheet's glass must not blend with the modules under it (user 2026-10-27: the page
            // showed through the "Dọn" confirmation and its text overlapped).
            if let plan = model.stopPlan { Sheet { StopSheet(plan: plan) } }
            if let plans = model.batch { Sheet { BatchSheet(plans: plans) } }
            switch model.question {
            case .stop(let c)?: Sheet { QueueStopSheet(c: c) }
            case .turnOff?: Sheet { QueueOffSheet() }
            case nil: EmptyView()
            }
        }
        .frame(width: Theme.width)
    }
}

/// A confirmation over the menu: dimmed backdrop + a card. The card is opaque (window background) with glass only at its
/// edge: clear glass let the page's text show through and mix with the card's (user 2026-10-27).
struct Sheet<Content: View>: View {
    @ViewBuilder let content: Content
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
            .shadow(color: .black.opacity(0.25), radius: 14, y: 6)
            .padding(Theme.s3).padding(.top, 48)
        }
    }
}

/// What came of the last press, at the top of whatever page is open.
struct ToastBar: View {
    let toast: HogModel.Toast
    var body: some View {
        Label(toast.text, systemImage: toast.failed ? "exclamationmark.triangle.fill" : "checkmark.circle.fill").font(.callout).foregroundStyle(.primary)
            .symbolRenderingMode(.multicolor)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading).padding(Theme.s2).module()
            .padding([.horizontal, .top], Theme.s3)
    }
}

/// A page that scrolls as a whole when the screen is too low for it.
struct Scrolls<Content: View>: View {
    @ViewBuilder let content: Content
    var body: some View {
        ScrollView { content }.scrollBounceBehavior(.basedOnSize).layoutValue(key: CappedColumn.Gives.self, value: true)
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

// MARK: Main

struct MainPage: View {
    @EnvironmentObject var model: HogModel

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let o = model.overview {
                content(o)
            } else {
                Loading()
                // The scan may hang on a choked machine; the queue is read without it, and stopping something is what helps then.
                if model.showsQueue { QueueModule().padding([.horizontal, .bottom], Theme.s3) }
            }
        }
    }

    @ViewBuilder func content(_ o: Overview) -> some View {
        VStack(alignment: .leading, spacing: Theme.s3) {
            StatusHeader(o: o)
            HStack(spacing: 6) {
                MetricChip(label: model.t("CPU đang bận", "CPU busy"), glossaryId: "cpu-machine") {
                    Text(o.cpuUsed.map { Format.percent($0, model.lang) } ?? "–")
                        .foregroundStyle((o.cpuUsed ?? 0) >= 80 ? Color.red : Color.primary)
                }
                MetricChip(label: model.t("Tràn ra ổ đĩa", "Swapped to disk"), glossaryId: "swap-used") {
                    Text(o.swapUsed.map { Format.bytes($0, model.lang) } ?? "–")
                }
                // Degrees (SMC) when hog knows this chip, coloured by macOS's state; the label says how hard the fans work
                // (or that macOS may slow down). Without degrees: macOS's word, as before.
                let word = o.thermal.map { Format.thermal($0, model.lang) }
                let degrees = o.heat.cpuAvgC.value.map { Format.celsius($0, model.lang) }
                let tag = degrees != nil ? Format.heatTag(o.heat, thermal: o.thermal, model.lang) : nil
                MetricChip(label: model.t("Nhiệt", "Heat") + (tag.map { " · " + $0 } ?? ""),
                           glossaryId: degrees != nil ? "temperature" : "thermal-state",
                           extra: Format.heatDetail(o.heat, thermal: o.thermal, model.lang).joined(separator: "\n")) {
                    Text(degrees ?? word?.capitalizedFirst ?? "–").foregroundStyle(Theme.thermal(o.thermal))
                }
            }
            if model.showsQueue { QueueModule() }
            if !o.cleanups.isEmpty { cleanups(o) }
        }
        .padding(Theme.s3)
        running(o)
    }

    @ViewBuilder func cleanups(_ o: Overview) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(model.t("Nên dọn", "Clean up")).font(.headline)
                Spacer()
                Text(Format.bytes(o.reclaimable, model.lang)).font(.callout).monospacedDigit().foregroundStyle(.secondary)
            }
            ForEach(o.cleanups) { CleanupRow(c: $0) }
            let n = o.cleanups.filter { model.selected.contains($0.itemId) && !$0.manual }.count
            // Only things a person closes (Claude sessions…): no batch button to show.
            if o.cleanups.contains(where: { !$0.manual }) { HStack {
                Text(model.t("Đã chọn \(n)", "\(n) selected")).font(.caption).foregroundStyle(.secondary)
                Spacer()
                // Opens the confirmation; the red "Dọn" that stops things is in there.
                Button(n == 0 ? model.t("Dọn", "Clean up") : model.t("Dọn \(n) thứ", n == 1 ? "Clean up 1" : "Clean up \(n)")) { model.prepareBatch() }
                    .glassButton(prominent: true).controlSize(.small).disabled(n == 0)
            }
            .padding(.top, 2) }
        }
        .padding(Theme.s3)
        .module()
    }

    @ViewBuilder func running(_ o: Overview) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(model.t("Đang chạy", "Running")).font(.headline)
                Spacer()
                Text("RAM · CPU").font(.caption).foregroundStyle(.secondary)
            }
            .padding(.bottom, 2)
            ForEach(o.groups.filter { $0.kind != .system && $0.kind != .other }.prefix(Overview.mainGroups)) { g in
                GroupRow(g: g)
                if model.expanded.contains(g.id) {
                    ForEach(g.entries) { EntryRow(g: g, e: $0) }
                }
            }
            Button { model.page = .all } label: {
                HStack {
                    Text(model.t("Tất cả \(o.processCount) tiến trình", "All \(o.processCount) processes"))
                    Spacer()
                    Image(systemName: "chevron.right").font(.caption)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain).foregroundStyle(.tint).font(.callout).padding(.vertical, 6).hoverRow()
        }
        .padding(.horizontal, Theme.s3).padding(.top, Theme.s2)
        .module()
        .padding(.horizontal, Theme.s3).padding(.bottom, Theme.s2)
    }
}

struct Loading: View {
    @EnvironmentObject var model: HogModel
    var body: some View {
        HStack(spacing: Theme.s3) {
            ProgressView().controlSize(.regular)
            VStack(alignment: .leading, spacing: 2) {
                Text(model.t("Đang xem máy…", "Looking at the machine…")).font(.title3.weight(.semibold))
                Text(model.t("Khoảng 2 giây", "About 2 seconds")).font(.callout).foregroundStyle(.secondary)
            }
        }
        .padding(Theme.s4)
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
        VStack(alignment: .leading, spacing: Theme.s3) {
            BackButton()
            if let g = model.group(groupId), let e = model.entry(groupId, entryId) {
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
                    if e.pids.count > 1 { row(model.t("Tiến trình", "Processes"), "\(e.pids.count)") }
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
        .padding(Theme.s3)
        .task(id: entryId) { command = model.entry(groupId, entryId).flatMap(model.command) }
    }

    func subtitle(_ g: Overview.Group, _ e: Overview.Entry) -> String {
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
                        model.prepareStop(model.target(e))
                    }
                    .glassButton()
                }
            }
            .controlSize(.regular)
        }
    }
}

// MARK: All processes

struct AllPage: View {
    @EnvironmentObject var model: HogModel

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.s2) {
            BackButton()
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField(model.t("Tìm tiến trình…", "Search processes…"), text: $model.search).textFieldStyle(.plain)
            }
            .padding(.horizontal, Theme.s3).padding(.vertical, 7).searchField()
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(groups) { g in
                        HStack {
                            GroupIcon(g: g)
                            Text(g.name).font(.subheadline.weight(.semibold))
                            Text("\(g.processCount)").font(.caption).foregroundStyle(.tertiary)
                            Spacer()
                            Text(g.kind == .system ? (g.cpu.map { Format.percent($0, model.lang) + " CPU" } ?? "") : Format.bytes(g.bytes, model.lang))
                                .font(.caption).monospacedDigit().foregroundStyle(.secondary)
                        }
                        .padding(.top, Theme.s2).padding(.bottom, 2)
                        if g.kind == .system {
                            Button(model.t("hog không đọc được từng cái · Đo chi tiết", "hog cannot read each one · Measure")) { model.measureSystem() }
                                .buttonStyle(.link).font(.caption).padding(.leading, 26)
                        }
                        ForEach(entries(g)) { EntryRow(g: g, e: $0) }
                        Divider().padding(.top, 4)
                    }
                }
            }
            .frame(maxHeight: 460)
        }
        .padding(Theme.s3)
    }

    var query: String { model.search.trimmingCharacters(in: .whitespaces).lowercased() }

    var groups: [Overview.Group] {
        (model.overview?.groups ?? []).filter { g in query.isEmpty || g.name.lowercased().contains(query) || !entries(g).isEmpty }
    }

    func entries(_ g: Overview.Group) -> [Overview.Entry] {
        guard !query.isEmpty, !g.name.lowercased().contains(query) else { return g.entries }
        // With the group's name: "chrome helper" finds "Helper (Renderer)" under Google Chrome, as Activity Monitor names it.
        return g.entries.filter { "\(g.name) \($0.name) \($0.detail)".lowercased().contains(query) }
    }
}

// MARK: System detail

struct SystemPage: View {
    @EnvironmentObject var model: HogModel
    var body: some View {
        VStack(alignment: .leading, spacing: Theme.s2) {
            BackButton()
            Text(model.t("macOS và hệ thống", "macOS and system")).font(.title3.weight(.semibold))
            Text(model.t("Tiến trình hog không đọc được trực tiếp; đo bằng top.", "Processes hog cannot read directly; measured with top."))
                .font(.callout).foregroundStyle(.secondary)
            if model.systemMeasuring {
                HStack { ProgressView().controlSize(.small); Text(model.t("Đang đo (~2 giây)…", "Measuring (~2 s)…")) }.font(.callout)
            } else if let rows = model.systemRows {
                ScrollView {
                    VStack(spacing: 4) {
                        ForEach(rows.prefix(25), id: \.pid) { r in
                            HStack { Text(r.command).lineLimit(1); Spacer(); Text(r.memBytes.map { Format.bytes($0, model.lang) } ?? "?").monospacedDigit() }
                                .font(.callout)
                        }
                    }
                }
                .frame(maxHeight: 360)
            }
            Text(model.t("hog không dừng tiến trình hệ thống.", "hog never stops system processes.")).font(.caption).foregroundStyle(.secondary)
        }
        .padding(Theme.s3)
    }
}

// MARK: Settings

struct SettingsPage: View {
    @EnvironmentObject var model: HogModel
    var body: some View {
        VStack(alignment: .leading, spacing: Theme.s3) {
            BackButton()
            Text(model.t("Cài đặt", "Settings")).font(.title3.weight(.semibold))
            Form {
                Picker(model.t("Ngôn ngữ", "Language"), selection: $model.langSetting) {
                    Text(model.t("Theo máy", "System")).tag(HogModel.LangSetting.system.rawValue)
                    Text("Tiếng Việt").tag(HogModel.LangSetting.vi.rawValue)
                    Text("English").tag(HogModel.LangSetting.en.rawValue)
                }
                Toggle(model.t("Mở cùng máy", "Open at login"), isOn: Binding(get: { model.launchAtLogin }, set: { model.setLaunchAtLogin($0) }))
                Toggle(model.t("Mèo chạy theo tải máy", "The cat runs with the load"), isOn: $model.catRuns)
                Toggle(model.t("Mèo đổi màu khi máy đầy hoặc nóng", "Colour the cat when full or hot"), isOn: $model.coloredIcon)
                Toggle(model.t("Tạm ngưng điều phối 1 giờ", "Stop coordinating for 1 hour"),
                       isOn: Binding(get: { model.offUntil != nil || model.question == .turnOff }, set: { model.askCoordinating(!$0) }))
            }
            Text(model.t("Khi tạm ngưng, lệnh của Claude chạy ngay không xếp hàng, hog chỉ can thiệp khi máy sắp cạn hẳn RAM. hog tự điều phối lại sau 1 giờ.",
                         "While it is off, Claude's commands run at once without a queue, and hog only steps in when memory is about to run out. hog starts again by itself after an hour."))
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Text(model.t("hog không gửi dữ liệu đi đâu. Nhật ký dừng: ~/.local/state/hog/actions.jsonl",
                         "hog sends nothing anywhere. Stop log: ~/.local/state/hog/actions.jsonl"))
                .font(.caption).foregroundStyle(.secondary)
            if let notes = notes, !notes.isEmpty {
                VStack(alignment: .leading, spacing: 2) {
                    Text(model.t("Chưa đo được", "Not measured")).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                    ForEach(notes, id: \.self) { Text($0).font(.caption).foregroundStyle(.secondary) }
                }
            }
            Divider()
            Button(model.t("Thoát hog", "Quit hog")) { NSApp.terminate(nil) }.glassButton()
        }
        .padding(Theme.s3)
    }

    /// Sensors that could not measure, in words (from HogCore; not on the main page).
    var notes: [String]? { model.overview?.notes }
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
                        .glassButton(prominent: true).tint(.red).disabled(model.stopRunning)
                }
            }
            .padding(.top, 4)
        }
    }
}

/// "Dọn N thứ": every checked thing with its gates; blocked ones are listed but not run.
struct BatchSheet: View {
    @EnvironmentObject var model: HogModel
    let plans: [StopPlan]

    var body: some View {
        let runnable = model.batchRunnable
        let frees = runnable.compactMap { p in model.overview?.cleanups.first { $0.itemId == p.itemId }?.bytes }.reduce(0, +)
        VStack(alignment: .leading, spacing: Theme.s2) {
            Text(model.t("Dọn \(runnable.count) thứ?", runnable.count == 1 ? "Clean up 1 thing?" : "Clean up \(runnable.count) things?")
                 + (frees > 0 ? model.t(" · lấy lại \(Format.bytes(frees, model.lang))", " · frees \(Format.bytes(frees, model.lang))") : ""))
                .font(.headline)
            ForEach(plans, id: \.planId) { p in
                VStack(alignment: .leading, spacing: 1) {
                    HStack {
                        Text(p.label).lineLimit(1)
                        Spacer()
                        if p.blocked != nil {
                            Label(model.t("bị chặn", "blocked"), systemImage: "xmark.circle.fill").foregroundStyle(.red)
                        } else if p.askFirst != nil {
                            Label(model.t("hỏi trước", "ask first"), systemImage: "questionmark.circle.fill").foregroundStyle(.orange)
                        } else {
                            Label(model.t("an toàn", "safe"), systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                        }
                    }
                    .font(.callout)
                    // Why it is blocked or why to ask (owner, unmeasured facts) before what stopping costs.
                    Text(p.blocked.map(\.reason) ?? p.askFirst?.reason ?? p.effect).font(.caption).foregroundStyle(.secondary).lineLimit(3)
                }
            }
            HStack(spacing: Theme.s2) {
                Spacer()
                if model.stopRunning { ProgressView().controlSize(.small) }
                Button(model.t("Huỷ", "Cancel")) { model.batch = nil }.keyboardShortcut(.cancelAction).glassButton()
                Button(model.t("Dọn", "Clean up")) { model.confirmBatch() }
                    .glassButton(prominent: true).tint(.red).disabled(runnable.isEmpty || model.stopRunning)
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

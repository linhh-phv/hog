import AppKit
import HogCore
import SwiftUI

// The main page: what the machine is doing, what the queue holds and who is first, and what could be cleaned away. Everything it says
// comes from `MenuModel` (HogCore); here it is only laid out.

extension Theme.Level {
    init(_ l: MenuMeters.Level) {
        self = switch l { case .ok: .ok; case .mid: .mid; case .warn: .warn; case .critical: .crit }
    }
}

extension StatusLine.Tone {
    init(_ t: MenuStatus.Tone) {
        self = switch t { case .ok: .idle; case .working: .working; case .act: .act; case .critical: .critical }
    }
}

extension MenuPoint {
    /// As `Rich` reads it: the words that carry the sentence set off.
    var rich: String { (lead.map { "**\($0)** " } ?? "") + text }
}

/// Lays its parts side by side, each as wide as its share.
struct Shares: Layout {
    let weights: [CGFloat]
    var spacing: CGFloat = 6

    private func widths(_ total: CGFloat, _ n: Int) -> [CGFloat] {
        let w = (0..<n).map { $0 < weights.count ? weights[$0] : 1 }, sum = max(0.001, w.reduce(0, +)), free = max(0, total - spacing * CGFloat(max(0, n - 1)))
        return w.map { free * $0 / sum }
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let total = proposal.width ?? Theme.width, ws = widths(total, subviews.count)
        let height = zip(subviews, ws).map { $0.sizeThatFits(ProposedViewSize(width: $1, height: nil)).height }.max() ?? 0
        return CGSize(width: total, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX
        for (view, w) in zip(subviews, widths(bounds.width, subviews.count)) {
            view.place(at: CGPoint(x: x, y: bounds.minY), proposal: ProposedViewSize(width: w, height: bounds.height))
            x += w + spacing
        }
    }
}

// MARK: the part that stays

/// The phrase about the machine and its three numbers. It does not scroll: whatever the lists below are doing, this is in sight.
struct MenuHead: View {
    @EnvironmentObject var model: HogModel
    let m: MenuModel

    var body: some View {
        let lang = model.lang, me = m.meters, hint = MenuText.label(.meterHint, lang)
        VStack(alignment: .leading, spacing: 0) {
            StatusLine(tone: .init(m.status.tone), title: m.status.title, detail: m.status.detail).track("status")
            Glass { Shares(weights: [1.25, 1, 1]) {
                MeterTile(label: model.t("RAM khả dụng", "RAM available"), word: me.ram.word, level: .init(me.ram.level),
                          value: me.availableGb.map { Format.tenths($0, lang) } ?? "–", unit: me.totalGb > 0 ? MenuText.ofTotal(me.totalGb, lang) : nil,
                          fraction: me.ram.fill, help: hint, isOpen: model.openMeter == "ram") { toggle("ram") }
                MeterTile(label: "CPU", word: me.cpu.word, level: .init(me.cpu.level), value: me.cpuBusyPct.map { "\(QueueText.whole($0)) %" } ?? "–",
                          fraction: me.cpu.fill, help: hint, isOpen: model.openMeter == "cpu") { toggle("cpu") }
                MeterTile(label: "Swap", word: me.swap.word, level: .init(me.swap.level), value: MenuText.swap(me.swapBytes, lang),
                          fraction: me.swap.fill, help: hint, isOpen: model.openMeter == "swap") { toggle("swap") }
            } }
            .padding(.top, 10).track("meters")
            if let points = opened, !points.isEmpty {
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(Array(points.enumerated()), id: \.offset) { _, p in
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            if points.count > 1 { Text("•").foregroundStyle(Theme.quietText) }
                            Rich(p.rich)
                        }
                    }
                }
                .font(.callout)
                .padding(.horizontal, 10).padding(.vertical, 8).frame(maxWidth: .infinity, alignment: .leading)
                .tile().padding(.top, 6)
            }
        }
        .padding(.horizontal, 14).padding(.top, 14).padding(.bottom, 8)
    }

    private var opened: [MenuPoint]? { model.openMeter.map { m.meters.points($0) } }

    private func toggle(_ id: String) { withAnimation(.easeOut(duration: 0.15)) { model.openMeter = model.openMeter == id ? nil : id } }
}

/// The three modules under one another; the one part of the menu that scrolls.
struct MenuBody: View {
    @EnvironmentObject var model: HogModel
    let m: MenuModel

    var body: some View {
        ScrollView {
            Glass {
                VStack(spacing: Theme.s2) {
                    UsageModule(m: m).id("run")
                    QueueModule(q: m.queue, isCritical: m.status.tone == .critical).id("queue")
                    CleanModule(m: m).id("clean")
                }
                .scrollTargetLayout()
            }
            .padding(.horizontal, 10).padding(.bottom, Theme.s2)
        }
        .scrollPosition(id: $model.section, anchor: .top)
        .scrollBounceBehavior(.basedOnSize)
    }
}

extension MenuModel {
    /// The three places the jump bar goes to, with what is in each.
    func jumps(_ lang: Lang) -> [JumpBar.Item] {
        [.init(id: "run", title: lang == .vi ? "Đang chạy" : "Running"),
         .init(id: "queue", title: "Queue", count: queue.inLine.count, isHot: queue.hasYoursWaiting, spoken: MenuText.spokenJump(queue: queue.inLine.count, lang)),
         .init(id: "clean", title: lang == .vi ? "Nên dọn" : "Clean up", count: cleanups.offered.count, spoken: MenuText.spokenJump(cleanups: cleanups.offered.count, lang))]
    }
}

// MARK: Đang chạy

extension MenuUsage.Row {
    var symbol: String {
        switch kind {
        case .project: "folder.fill"
        case .app, .sessions: "app"
        case .tool, .unassigned: "circle.dashed"
        case .other: "square.grid.2x2"
        case .system: "display"
        }
    }
}

struct UsageModule: View {
    @EnvironmentObject var model: HogModel
    let m: MenuModel
    /// So many lines stand on the main page; the rest is behind "Tất cả … process", with what it uses said in that line.
    static let shown = 5

    var body: some View {
        let lang = model.lang
        VStack(alignment: .leading, spacing: 0) {
            ModuleHead(title: model.t("Đang chạy", "Running")) {
                ColumnHeads(isByCPU: model.sort == .cpu, ramHelp: model.t("Footprint: RAM process thật sự chiếm, tính cả phần đã nén. Bấm để xếp theo RAM.", "Footprint: what a process really takes, compressed memory included. Press to sort by RAM."),
                            cpuHelp: model.t("% sức của mọi core; cộng các dòng ra đúng ô CPU. Bấm để xếp theo CPU.", "% of all cores; the lines add up to the CPU tile. Press to sort by CPU.")) {
                    model.sort(by: $0 ? .cpu : .ram)
                }
            }
            if let usage = m.usage {
                let all = model.usageRows(usage), top = Array(all.prefix(Self.shown)), rest = all.dropFirst(Self.shown)
                ForEach(top) { row in UsageBlock(row: row, total: m.meters.totalGb, isCritical: m.status.tone == .critical) }
                // Both always there: one that comes and goes with a scan would push everything under it.
                if let s = usage.system { soft(s) } else { SoftLine(symbol: "display", name: MenuText.systemName(lang), ram: "–", cpu: "–", spoken: MenuText.spoken(name: MenuText.systemName(lang), bytes: nil, cpuPct: nil, lang)) }
                if let u = usage.unassigned { soft(u) } else { unassigned }
                MoreLine(title: m.processCount.map { MenuText.more(processes: $0, lang) } ?? MenuText.label(.everything, lang),
                         rest: rest.isEmpty ? "" : model.t("\(rest.count) nhóm khác", rest.count == 1 ? "1 more group" : "\(rest.count) more groups") + " · "
                            + Format.bytes(rest.reduce(0) { $0 + ($1.bytes ?? 0) }, lang) + " · " + MenuText.percent(rest.reduce(0) { $0 + ($1.cpuPct ?? 0) }, lang)) {
                    model.page = .all
                }
                .track("usage:more")
            } else {
                // The scan is not back yet: the lines it will fill stand there already, so nothing below them moves when it is.
                ForEach(0..<Self.shown, id: \.self) { _ in UsageLine(symbol: "app", name: "Visual Studio Code", ram: "0,0 GB", ramShare: 0.2, cpu: "0 %", isOpen: false) {} }
                    .redacted(reason: .placeholder).disabled(true)
                SoftLine(symbol: "display", name: MenuText.systemName(lang), ram: "–", cpu: "–", spoken: MenuText.spoken(name: MenuText.systemName(lang), bytes: nil, cpuPct: nil, lang))
                unassigned
                MoreLine(title: MenuText.label(model.scanLate ? .scanStuck : .lookingAtMachine, lang), rest: "") {}.disabled(true)
            }
        }
        .padding(.horizontal, Theme.s2).padding(.top, Theme.s2).padding(.bottom, 2)
        .module()
    }

    private var unassigned: some View { SoftLine(symbol: "circle.dashed", name: MenuText.unassignedName(model.lang), ram: "–", cpu: "–", help: MenuText.unassignedHint(model.lang), spoken: MenuText.spoken(name: MenuText.unassignedName(model.lang), bytes: nil, cpuPct: nil, model.lang)) }

    private func soft(_ row: MenuUsage.Row) -> some View {
        SoftLine(symbol: row.symbol, name: row.name, ram: row.bytes.map { Format.bytes($0, model.lang) } ?? "–", cpu: row.cpuPct.map { MenuText.percent($0, model.lang) } ?? "–",
                 help: row.hint ?? "", spoken: MenuText.spoken(name: row.name, bytes: row.bytes, cpuPct: row.cpuPct, model.lang))
            .track("usage:" + row.id)
    }
}

/// A line of "Đang chạy" and, once it is opened, what it is made of and what to make of it.
struct UsageBlock: View {
    @EnvironmentObject var model: HogModel
    let row: MenuUsage.Row
    let total: Double
    var isCritical = false
    /// On the page of all processes a line inside opens the page of that process.
    var opensLines = false

    var body: some View {
        let lang = model.lang, open = model.openUsage == row.id
        VStack(alignment: .leading, spacing: 0) {
            UsageLine(symbol: row.symbol, appPath: row.appPath, name: row.name, flag: row.flag.map { .init(text: MenuText.flag($0, lang), kind: kind($0)) },
                      ram: row.bytes.map { Format.bytes($0, lang) } ?? "–", ramShare: row.bytes.map { Double($0) / 1_073_741_824 / max(1, total) },
                      ramLevel: row.flag == .cleanable ? .warn : row.flag == .ramHigh && isCritical ? .crit : .mid,
                      cpu: row.cpuPct.map { MenuText.percent($0, lang) } ?? "–", isOpen: open,
                      spoken: MenuText.spoken(name: row.name, flag: row.flag.map { MenuText.flag($0, lang) }, bytes: row.bytes, cpuPct: row.cpuPct, lang)) {
                withAnimation(.easeOut(duration: 0.15)) { model.toggleUsage(row.id) }
            }
            .track("usage:" + row.id)
            if open {
                DetailBox {
                    if !row.summary.isEmpty { Text(row.summary).foregroundStyle(Theme.quietText) }
                    if !row.lines.isEmpty {
                        VStack(spacing: 0) {
                            // Here only what is worth reading; the page of all processes has every line.
                            ForEach(opensLines ? row.lines : row.brief(MenuUsage.briefLines, by: model.sort, lang)) { line in
                                PartLine(name: line.name, ram: line.bytes.map { Format.bytes($0, lang) } ?? "–", cpu: line.cpuPct.map { MenuText.percent($0, lang) } ?? "–",
                                         spoken: MenuText.spoken(name: line.name, bytes: line.bytes, cpuPct: line.cpuPct, lang), press: opensLines && line.entry != nil ? { model.page = .entry(group: row.id, entry: line.id) } : nil)
                            }
                        }
                    }
                    if let advice = row.advice { Rich(advice.rich) }
                    if let id = row.cleanupId, let c = model.menu?.cleanups.first(where: { $0.id == id }) {
                        HStack {
                            Spacer()
                            CleanButton(id: id, isManual: c.manual)
                        }
                    }
                }
            }
        }
    }

    private func kind(_ flag: MenuUsage.Flag) -> Tag.Kind {
        switch flag { case .cleanable: .warn; case .ramHigh: isCritical ? .crit : .warn; case .cpuHigh: .plain }
    }
}

// MARK: Queue

struct QueueModule: View {
    @EnvironmentObject var model: HogModel
    let q: MenuQueue
    var isCritical = false

    var body: some View {
        let lang = model.lang
        VStack(alignment: .leading, spacing: 0) {
            ModuleHead(title: "Queue") { Text(q.summary) }
            if let trouble = q.trouble { Banner(lead: trouble.lead ?? "", rest: trouble.text) }
            if let yours = q.yours {
                YoursLine(title: model.t("Session của bạn", "Your session"), state: yours.text,
                          help: model.t("hog nhận ra session bạn đang gõ. Job của session này đi trước job của các session tự chạy.",
                                        "hog knows the session you type in. Its jobs go before those of unattended sessions."))
                    .track("queue:yours")
            }
            if q.isEmpty, let text = q.emptyText { EmptyLine(text: text) }
            if !q.paused.isEmpty {
                SubHead(title: model.t("Đang nghỉ", "Paused"), trailing: q.pausedHeldGb.map { model.t("giữ ", "holding ") + Format.gb($0, lang) })
                ForEach(q.paused) { JobBlock(job: $0) }
            }
            if !q.running.isEmpty {
                SubHead(title: model.t("Đang chạy · giữ chỗ", "Running · holding room"), trailing: q.runningHeldGb.map { model.t("giữ ", "holding ") + Format.gb($0, lang) })
                ForEach(q.running) { JobBlock(job: $0) }
            }
            if !q.waiting.isEmpty {
                SubHead(title: model.t("Đang chờ", "Waiting"), trailing: q.roomGb.map { model.t("còn nhận được ", "room for ") + MenuText.gb($0, lang) })
                if let why = q.commonReason { Banner(lead: why.lead ?? "", rest: why.text) }
                ForEach(q.waiting) { JobBlock(job: $0) }
            }
        }
        .padding(.horizontal, Theme.s2).padding(.top, Theme.s2).padding(.bottom, 6)
        .module()
        .environment(\.yoursWord, model.t("Của bạn", "Yours"))
        .animation(.snappy(duration: 0.25), value: q.waiting.map(\.id))
    }
}

/// A job: its line, the card that says how much memory it is short of, and what opens under it.
struct JobBlock: View {
    @EnvironmentObject var model: HogModel
    @EnvironmentObject var board: QueueBoard
    let job: MenuQueue.Job

    var body: some View {
        let lang = model.lang, open = board.opened == job.id, yours = job.owner == .you
        VStack(alignment: .leading, spacing: 0) {
            JobLine(lead: lead, title: job.title, isYours: yours, subtitle: subtitle, note: job.state == .running ? nil : job.overLimit,
                    memory: job.state == .running ? (job.usedGb.map { Format.gb($0, lang) } ?? "–") : nil,
                    time: job.state == .running ? MenuText.clock(board.at.timeIntervalSince(job.since)) : nil,
                    slot: slot, isLocked: board.rests(job.id), isOpen: open, spoken: MenuText.spoken(job, at: board.at, lang),
                    open: { withAnimation(.easeOut(duration: 0.15)) { board.opened = open ? nil : job.id } },
                    press: { if case .button(let b)? = job.slot { model.press(b, job.id) } })
                .track("job:\(job.id)")
            switch job.slot {
            case .short(let s)?:
                ShortCard(share: s.askedGb > 0 ? s.roomGb / s.askedGb : 0, text: s.text.marked,
                          fix: s.fix.map { .init(text: $0.text.marked, cleanupId: $0.cleanupId, isEnough: $0.isEnough) } ?? s.holder.map { .init(text: $0.rich) })
            default: EmptyView()
            }
            if open { detail }
        }
        .yours(yours)
        .padding(.top, 2)
    }

    private var lead: JobLine.Lead {
        switch job.state { case .running: .running; case .paused: .paused; case .waiting(let n): job.untilAway ? .apart : .place(n) }
    }

    private var subtitle: String? {
        switch job.state {
        case .running: return nil
        case .paused: return model.t("hog cho nghỉ · chờ RAM", "paused by hog · waiting for RAM")
        case .waiting:
            let needs = model.t("cần ", "needs ") + MenuText.gb(job.askedGb, model.lang)
            if job.untilAway { return needs + " · " + MenuText.label(.untilAway, model.lang) }
            if job.overLimit != nil { return needs }
            return needs + " · " + model.t("chờ ", "waiting ") + MenuText.clock(board.at.timeIntervalSince(job.since)) + (job.note.map { " · " + $0 } ?? "")
        }
    }

    /// Its place in the line. One that waits until nobody is there has none: its button puts it first, wherever it is listed.
    private var position: Int? { if case .waiting(let n) = job.state, !job.untilAway { n } else { nil } }

    private var slot: WaitSlot {
        if job.isLeaving { return .asked(MenuText.working(.cancel, isWaiting: false, model.lang)) }
        if let asked = board.asked[job.id] { return .asked(MenuText.working(asked.what, isWaiting: asked.inLineOnly, model.lang)) }
        switch job.slot {
        case .starting?: return .starting(model.t("Đang vào", "Starting"))
        case .short(let s)?:
            let amount = MenuText.gb(s.shortGb, model.lang)
            return model.lang == .vi ? .short(word: "Thiếu", amount: amount) : .short(word: amount, amount: "short")
        case .button(let b)?:
            return .button(title: MenuText.button(b.ask, position: position, losesWork: b.losesWork, model.lang), help: MenuText.hint(b.ask, owner: job.owner, position: position, model.lang))
        case .held(let words)?: return .held(words)
        case nil: return .none
        }
    }

    private var detail: some View {
        DetailBox {
            KeyValues(pairs: [job.note.map { .init(key: model.t("Việc", "Task"), value: $0) },
                              .init(key: model.t("Lệnh", "Command"), value: job.command, isCode: true),
                              job.folder.map { .init(key: model.t("Thư mục", "Folder"), value: $0) },
                              job.rootPid.map { .init(key: "PID", value: "\($0)" + (job.owner.map { " · " + MenuText.owner($0, model.lang) } ?? "")) }].compactMap { $0 })
            ForEach(Array(job.explain.enumerated()), id: \.offset) { _, p in Rich(p.rich) }
            if !job.notes.isEmpty { Rich(job.notes.joined(separator: " ")) }
            if !job.buttons.isEmpty {
                HStack(spacing: Theme.s2) {
                    ForEach(job.buttons, id: \.ask) { b in
                        LineButton(title: MenuText.button(b.ask, position: position, losesWork: b.losesWork, model.lang),
                                   help: MenuText.hint(b.ask, owner: job.owner, position: position, losesWork: b.losesWork, model.lang), of: job.title) { model.press(b, job.id) }
                    }
                    Spacer()
                }
                .disabled(board.rests(job.id) || board.asked[job.id] != nil)
                .padding(.top, 2)
            }
        }
    }
}

// MARK: Nên dọn

struct CleanModule: View {
    @EnvironmentObject var model: HogModel
    let m: MenuModel

    var body: some View {
        let lang = model.lang
        VStack(alignment: .leading, spacing: 0) {
            ModuleHead(title: model.t("Nên dọn", "Clean up")) {
                // Its buttons rest until the scan is back; here is why.
                if model.scanning, !m.cleanups.isEmpty { Text(MenuText.label(model.scanLate ? .scanStuck : .looking, lang)) } else if let bytes = m.reclaimableBytes, !m.cleanups.isEmpty { Text(MenuText.holds(bytes, lang)) }
            }
            if m.isPending {
                EmptyLine(text: MenuText.label(model.scanLate ? .scanStuck : .lookingAtMachine, lang))
            } else if m.cleanups.isEmpty && m.notices.isEmpty {
                EmptyLine(text: model.t("Không có orphan process hay thứ nào để không.", "No orphan or idle processes."))
            }
            ForEach(m.cleanups) { c in
                let open = model.openClean == c.id
                CleanLine(name: c.title ?? c.name, tag: .init(text: c.tagText, kind: c.tag == .idle || c.unsure != nil ? .plain : .warn), detail: c.detail, amount: c.bytes.map { Format.bytes($0, lang) } ?? "–",
                          working: model.cleaning == c.id ? MenuText.label(.cleaning, lang) : nil, id: c.id, isManual: c.manual, unsure: c.unsure, isOpen: open, spoken: MenuText.spoken(c, lang), open: { toggle(c.id) })
                    .track("clean:" + c.id)
                if open {
                    DetailBox {
                        Rich(c.what.rich)
                        if !(c.loses.lead ?? "").isEmpty || !c.loses.text.isEmpty { Rich(c.loses.rich) }
                        if !c.isSmall, let bytes = c.bytes, let gain = c.gainBytes { Rich(MenuText.gain(bytes: bytes, gainBytes: gain, isUnsure: c.unsure != nil, lang).rich) }
                        if !c.pids.isEmpty { Text("PID " + c.pids.map(String.init).joined(separator: ", ")).foregroundStyle(Theme.quietText).monospacedDigit() }
                        // hog does not offer to stop it: the page of the process does, for whoever knows better.
                        if c.unsure != nil, let at = m.usage?.place(of: c) {
                            HStack {
                                Spacer()
                                LineButton(title: MenuText.label(.showProcess, lang), of: c.name) { model.page = .entry(group: at.row, entry: at.line) }
                            }
                        }
                    }
                }
            }
            ForEach(m.notices) { n in
                let open = model.openClean == n.id
                NoticeLine(symbol: "magnifyingglass", name: n.name, tag: .init(text: n.tagText, kind: .plain), detail: n.detail, measure: n.measure, isOpen: open, spoken: MenuText.spoken(n, lang)) { toggle(n.id) }
                    .track("clean:" + n.id)
                if open {
                    DetailBox {
                        Rich(n.what.rich)
                        Rich(n.whyNot.rich)
                        if let tip = n.tip { Rich(tip.rich) }
                        if let url = n.settingsURL.flatMap(URL.init(string:)) {
                            HStack {
                                Spacer()
                                LineButton(title: model.t("Mở Settings", "Open Settings"), isProminent: true) { NSWorkspace.shared.open(url) }
                            }
                        }
                    }
                }
            }
        }
        .padding(.horizontal, Theme.s2).padding(.top, Theme.s2).padding(.bottom, 4)
        .module()
    }

    private func toggle(_ id: String) { withAnimation(.easeOut(duration: 0.15)) { model.openClean = model.openClean == id ? nil : id } }
}

// MARK: where every line stands

/// The frame of every line and every button, by name, for the tests that press them and for the check that nothing moves when only numbers change (`HogBar --steady`). Costs nothing otherwise.
struct LineFrames: PreferenceKey {
    static let defaultValue: [String: CGRect] = [:]
    static func reduce(value: inout [String: CGRect], nextValue: () -> [String: CGRect]) { value.merge(nextValue()) { a, _ in a } }
}

extension View {
    @MainActor @ViewBuilder func track(_ name: String) -> some View {
        if Theme.measures {
            background(GeometryReader { g in Color.clear.preference(key: LineFrames.self, value: [name: g.frame(in: .named("menu"))]) })
        } else {
            self
        }
    }
}

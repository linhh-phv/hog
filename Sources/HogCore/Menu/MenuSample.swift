import Foundation

extension MenuModel {
    /// The six moments the menu was designed around (docs/design), with made-up projects. For drawing the menu without a machine in that state, and for tests of what is drawn.
    public enum Scene: String, Sendable, CaseIterable, Codable {
        /// Nothing queued, nothing to do.
        case idle
        /// Ten jobs of sessions that work on their own, CPU at 100 %.
        case busy
        /// The person's own job is first in line and 600 MB short; one thing to clean up would be enough.
        case yoursFirst
        /// Four of the person's jobs wait, a small one behind three big ones.
        case yoursFourth
        /// The machine is fine, two things could be cleaned up, and Spotlight uses the CPU.
        case cleanup
        /// Below the safety floor: hog has paused a job.
        case tight
    }

    public static func sample(_ scene: Scene, at now: Date = Date(), lang: Lang = .vi) -> MenuModel { SampleScene(scene, lang).model(at: now) }
}

/// One scene in a few numbers, and the model that follows from them. The sums are the queue's own, in small: what is left is what is available minus what is kept minus what running
/// jobs reserved.
private struct SampleScene {
    struct Group { var kind: MenuUsage.Row.Kind, name: String, ram: Double?, cpu: Double, summary: String, advice: MenuPoint?, lines: [(String, Double?, Double)], flag: MenuUsage.Flag? = nil, cleanupId: String? = nil }
    struct Job { var pid: Int32, tool: String, project: String, note: String, ram: Double, sec: Double, used: Double? = nil, folder: String, command: String, yours = false, calm = false, overLimit = false }

    let scene: MenuModel.Scene, lang: Lang
    var pressure = Pressure.normal, usedGb = 0.0, availableGb = 0.0, keptGb = 4.8, pressureHigh = false, swapGb = 0.0, tempC = 0.0, fanPct = 0.0, processes = 0
    var groups: [Group] = [], system = (ram: 0.0, cpu: 0.0), unassigned = 0.0, sessions = 1
    var running: [Job] = [], paused: [Job] = [], waiting: [Job] = [], cleanups: [MenuCleanup] = [], notices: [MenuNotice] = []
    /// The first in line waits for what all wait for, and says so above the list.
    var saysWhy = false

    static let totalGb = 16.0, floorGb = 3.2, cores = 8

    func t(_ vi: String, _ en: String) -> String { lang == .vi ? vi : en }
    static func bytes(_ gb: Double) -> Int64 { Int64((gb * 1_073_741_824).rounded()) }

    // MARK: the scenes

    init(_ scene: MenuModel.Scene, _ lang: Lang) {
        self.scene = scene; self.lang = lang
        let photoJest = Job(pid: 34910, tool: "Jest", project: "photo-app", note: "templates, editor, render-plan", ram: 2.4, sec: 134, used: 1.1, folder: "worktrees/photo-app/release-1-0-2",
                            command: "bash check.sh test src/features/templates src/features/editor src/core/render-plan src/core")
        let kitChecks = Job(pid: 38867, tool: "ESLint + Jest", project: "design-kit", note: t("kiểu, lint, Jest trọn bộ", "types, lint, all of Jest"), ram: 2.6, sec: 68, used: 1.1, folder: "repos/design-kit",
                            command: "eslint . --max-warnings 0 && tsc --noEmit && jest")
        let backup = Job(pid: 39259, tool: "Deno", project: "shop", note: t("sao lưu", "backup"), ram: 1, sec: 57, folder: "worktrees/shop/backup/shop-backend", command: "deno run -A --cached-only --config scripts/backup/deno.json scripts/backup/run.ts")
        let roundCheck = Job(pid: 6467, tool: "swift test", project: "photo-app", note: "RoundCheck", ram: 3, sec: 1068, folder: "copies/imaging", command: "swift test --filter RoundCheck")
        let sky = Job(pid: 26522, tool: "swift test", project: "photo-app", note: t("Sky + đo ảnh", "Sky + image metrics"), ram: 3, sec: 333, folder: "worktrees/photo-app/horizon", command: "swift test --filter Sky")
        let sampling = Job(pid: 39226, tool: "swift test", project: "photo-app", note: "CentredSampling", ram: 2.6, sec: 60, folder: "worktrees/photo-app/corners", command: "swift test --filter CentredSampling")
        let lanczos = Job(pid: 39936, tool: "swiftc", project: "photo-app", note: t("đo Lanczos", "Lanczos benchmark"), ram: 1, sec: 37, folder: "copies/imaging", command: "swiftc -O bench-lanczos.swift")
        let goTest = Job(pid: 40122, tool: "Go test", project: "api", note: "./... -race", ram: 1.5, sec: 492, folder: "api", command: "go test ./... -race", yours: true)
        func with(_ job: Job, _ change: (inout Job) -> Void) -> Job { var j = job; change(&j); return j }

        switch scene {
        case .idle:
            (pressure, usedGb, availableGb, swapGb, tempC, fanPct, processes) = (.normal, 8.9, 9.6, 0, 48, 0, 188)
            groups = [code(3.1, 1), chrome(2.1, 1), workspace(1.2, 0), sessions(1, 0.4, 1), discord(), xcode(), warp()]
            (system, unassigned, sessions) = ((2.1, 5), 1, 2)
        case .busy:
            (pressure, usedGb, availableGb, swapGb, tempC, fanPct, processes, saysWhy) = (.warn, 13.3, 6.2, 2.6, 94, 61, 213, true)
            groups = [project("photo-app", 2.7, 24, [("Jest · node + worker", 1.1, 14), (t("Simulator · máy ảo iOS", "Simulator · iOS virtual machine"), 1.6, 10)]),
                      project("design-kit", 1.1, 17, [("ESLint · node", 0.6, 9), ("Jest · node + worker", 0.5, 8)]),
                      code(4.0, 2), chrome(2.1, 1), workspace(1.8, 1), sessions(4, 0.84, 1), api(1.2, 1), discord(), xcode(), warp()]
            (system, unassigned, sessions) = ((2.1, 46), 7, 5)
            running = [photoJest, kitChecks,
                       Job(pid: 39504, tool: "Simulator", project: "photo-app", note: t("E2E luồng đăng nhập", "E2E login flow"), ram: 1.8, sec: 48, used: 1.6, folder: "worktrees/photo-app/release-1-0-2", command: "maestro test e2e/login.yaml", calm: true)]
            waiting = [backup, Job(pid: 39399, tool: "swift test", project: "hog", note: t("trọn bộ test", "all tests"), ram: 1.5, sec: 53, folder: "worktrees/hog/menu/hog", command: "swift test"), roundCheck,
                       Job(pid: 25899, tool: "xcodebuild", project: "photo-app", note: t("bản simulator", "simulator build"), ram: 5, sec: 348, folder: "worktrees/photo-app/release-1-0-2",
                           command: "xcodebuild -scheme PhotoApp -sdk iphonesimulator", overLimit: true),
                       sky, sampling, lanczos]
            cleanups = [small()]
        case .yoursFirst:
            (pressure, usedGb, availableGb, keptGb, pressureHigh, swapGb, tempC, fanPct, processes) = (.warn, 15.1, 4.9, 4.0, true, 3.1, 91, 58, 209)
            groups = [project("photo-app", 1.4, 22, [("Jest · node + worker", 1.4, 22)]), project("design-kit", 1.5, 19, [("ESLint · node", 0.8, 10), ("Jest · node + worker", 0.7, 9)]),
                      code(4.0, 2), chrome(2.1, 1), watchmanRow(), workspace(1.8, 1), sessions(4, 0.84, 1), api(1.2, 1), discord(), xcode(), warp()]
            (system, unassigned, sessions) = ((2.2, 31), 10, 5)
            running = [with(photoJest) { $0.sec = 402; $0.used = 1.4 }, with(kitChecks) { $0.sec = 336; $0.used = 1.5 }]
            waiting = [goTest, roundCheck, sky, lanczos]
            cleanups = [watchman()]
        case .yoursFourth:
            (pressure, usedGb, availableGb, swapGb, tempC, fanPct, processes) = (.warn, 12.8, 6.9, 1.2, 86, 44, 207)
            groups = [project("photo-app", 1.3, 21, [("Jest · node + worker", 1.3, 21)]), api(2.3, 18, [("Go test · go + compiler", 1.1, 18)]),
                      code(4.0, 2), chrome(2.1, 1), workspace(1.8, 1), sessions(4, 0.84, 1), discord(), xcode(), warp()]
            (system, unassigned, sessions) = ((2.1, 22), 8, 5)
            running = [with(photoJest) { $0.sec = 95; $0.used = 1.3 }, with(goTest) { $0.ram = 2.0; $0.sec = 41; $0.used = 1.1 }]
            waiting = [Job(pid: 40188, tool: "Gradle", project: "mobile-app", note: "assembleDebug", ram: 5, sec: 48, folder: "mobile-app", command: "./gradlew assembleDebug", yours: true),
                       Job(pid: 40231, tool: "Jest", project: "mobile-app", note: t("trọn bộ", "everything"), ram: 3.5, sec: 41, folder: "mobile-app", command: "jest --ci", yours: true),
                       Job(pid: 40310, tool: "Vite", project: "web-admin", note: "build", ram: 2.5, sec: 33, folder: "web-admin", command: "vite build", yours: true),
                       Job(pid: 40377, tool: "tsc", project: "web-admin", note: t("kiểm kiểu", "type check"), ram: 1, sec: 20, folder: "web-admin", command: "tsc --noEmit", yours: true),
                       with(sky) { $0.sec = 33 }, with(sampling) { $0.sec = 21 }, with(backup) { $0.sec = 12 }]
        case .cleanup:
            (pressure, usedGb, availableGb, swapGb, tempC, fanPct, processes) = (.normal, 11.6, 7.4, 0.4, 71, 22, 201)
            groups = [code(4.0, 2), chrome(2.1, 1), watchmanRow(), project("photo-app", 0.7, 6, [("Jest · node + worker", 0.7, 6)]), workspace(1.8, 1), sessions(3, 0.6, 1), spotlightRow(0.3, 18),
                      devServerRow(), discord()]
            (system, unassigned, sessions) = ((2.3, 2), 0, 4)
            running = [Job(pid: 41877, tool: "Jest", project: "photo-app", note: "editor", ram: 1.2, sec: 26, used: 0.7, folder: "worktrees/photo-app/release-1-0-2", command: "jest src/features/editor")]
            cleanups = [watchman(), devServer(), somebodysServer()]
            notices = [spotlight()]
        case .tight:
            (pressure, usedGb, availableGb, swapGb, tempC, fanPct, processes, saysWhy) = (.critical, 15.7, 2.9, 5.2, 97, 83, 216, true)
            groups = [project("photo-app", 3.1, 0, [(t("swift build · đang nghỉ", "swift build · paused"), 3.1, 0)], flag: .ramHigh), project("shop", 1.2, 38, [("Jest · node + worker", 1.2, 38)]),
                      code(4.0, 2), chrome(2.1, 1), watchmanRow(), workspace(1.8, 1), sessions(4, 0.84, 1), api(1.2, 1), discord()]
            (system, unassigned, sessions) = ((2.4, 38), 14, 5)
            running = [Job(pid: 40310, tool: "Jest", project: "shop", note: t("trọn bộ", "everything"), ram: 1.5, sec: 187, used: 1.2, folder: "repos/shop/shop-app", command: "jest --ci")]
            paused = [Job(pid: 38112, tool: "swift build", project: "photo-app", note: t("bản release", "release build"), ram: 3.5, sec: 80, used: 3.1, folder: "worktrees/photo-app/horizon", command: "swift build -c release")]
            waiting = [with(goTest) { $0.sec = 145 }, sky]
            cleanups = [watchman()]
        }
    }

    // MARK: what runs

    func project(_ name: String, _ ram: Double, _ cpu: Double, _ lines: [(String, Double?, Double)], flag: MenuUsage.Flag? = nil) -> Group {
        Group(kind: .project, name: name, ram: ram, cpu: cpu, summary: t("job đang chạy của dự án này", "jobs of this project that run"),
              advice: MenuPoint(t("Job trong queue của dự án.", "The project's jobs in the queue."), t("Gồm cả process con của job (compiler, worker test, máy ảo). Xong là trả RAM.", "With everything they started (compilers, test workers, virtual machines). They free their RAM when done.")),
              lines: lines, flag: flag)
    }
    func code(_ ram: Double, _ cpu: Double) -> Group {
        Group(kind: .app, name: "Visual Studio Code", ram: ram, cpu: cpu, summary: t("2 cửa sổ · 15 process", "2 windows · 15 processes"),
              advice: MenuPoint(t("Mức thường thấy", "The usual"), t("với 2 cửa sổ. Mỗi cửa sổ giữ khoảng 1–1,2 GB: đóng cửa sổ không dùng là cách lấy lại RAM nhanh nhất.", "for 2 windows. Each holds about 1–1.2 GB: closing one you do not use is the quickest way to get RAM back.")),
              lines: [(t("Cửa sổ 1 · renderer", "Window 1 · renderer"), 1.2, 0.6), (t("Cửa sổ 2 · renderer", "Window 2 · renderer"), 1.1, 0.3), ("GPU process", 0.55, 0.5), ("Code Helper ×12", 1.15, 0.3)])
    }
    func chrome(_ ram: Double, _ cpu: Double) -> Group {
        Group(kind: .app, name: "Google Chrome", ram: ram, cpu: cpu, summary: t("6 tab · 25 process", "6 tabs · 25 processes"),
              advice: MenuPoint(t("Bình thường.", "Normal."), t("Mỗi tab là một process riêng, 150–400 MB một tab.", "Every tab is a process of its own, 150–400 MB each.")),
              lines: [("Tab · renderer ×6", 1.4, 0.5), ("Google Chrome", 0.26, 0.2), (t("GPU + tiện ích", "GPU + extensions"), 0.44, 0.1)])
    }
    func workspace(_ ram: Double, _ cpu: Double) -> Group {
        Group(kind: .project, name: "workspace", ram: ram, cpu: cpu, summary: t("TypeScript server + extension host của cửa sổ này", "TypeScript server + extension host of this window"),
              advice: MenuPoint(t("Phần VS Code chạy cho cửa sổ này,", "What VS Code runs for this window,"), t("không phải job. Muốn bớt: trong VS Code chạy \"TypeScript: Restart TS Server\".", "not a job. To bring it down: run \"TypeScript: Restart TS Server\" in VS Code.")),
              lines: [("TypeScript server", (ram * 72).rounded() / 100, cpu), ("VS Code extension host", (ram * 28).rounded() / 100, 0)])
    }
    func sessions(_ n: Int, _ ram: Double, _ cpu: Double) -> Group {
        Group(kind: .sessions, name: "Claude Code ×\(n)", ram: ram, cpu: cpu, summary: t("\(n) session tự chạy", "\(n) unattended session\(n == 1 ? "" : "s")"),
              advice: MenuPoint(t("Chính các session Claude.", "The Claude sessions themselves."), t("Job nặng chúng chạy nằm ở dòng của từng dự án.", "The heavy jobs they run are on each project's line.")),
              lines: [("Claude session ×\(n)", ram, cpu)])
    }
    func api(_ ram: Double, _ cpu: Double, _ lines: [(String, Double?, Double)] = []) -> Group {
        Group(kind: .project, name: "api", ram: ram, cpu: cpu, summary: t("project bạn tự ngồi gõ", "the project you work in yourself"),
              advice: MenuPoint(t("Project bạn tự ngồi gõ.", "The project you work in yourself."), t("Cửa sổ VS Code thứ hai, 1 Claude session của bạn. Job từ đây mang nhãn Của bạn.", "The second VS Code window, and 1 Claude session of yours. Jobs from here are marked Yours.")),
              lines: lines + [("TypeScript server", 0.56, 0), ("VS Code extension host", 0.35, 0), (t("Claude session · của bạn", "Claude session · yours"), 0.29, 0)])
    }
    func light(_ name: String, _ ram: Double, _ summary: String, _ advice: String, _ lines: [(String, Double?, Double)]? = nil) -> Group {
        Group(kind: .app, name: name, ram: ram, cpu: 0, summary: summary, advice: MenuPoint(t("Nhẹ.", "Light."), advice), lines: lines ?? [(name, ram, 0)])
    }
    func discord() -> Group { light("Discord", 0.62, t("7 process", "7 processes"), t("Không cần làm gì.", "Nothing to do."), [("Discord Helper (Renderer)", 0.35, 0.1), ("Discord", 0.27, 0)]) }
    func xcode() -> Group { light("Xcode", 0.22, t("1 process", "1 process"), t("Đang mở nhưng không build.", "Open, and not building.")) }
    func warp() -> Group { light("Cloudflare WARP", 0.1, t("2 process", "2 processes"), "") }
    func spotlightRow(_ ram: Double, _ cpu: Double) -> Group {
        Group(kind: .system, name: "Spotlight", ram: ram, cpu: cpu, summary: t("đang index · của macOS", "indexing · part of macOS"),
              advice: MenuPoint(t("macOS đang lập index", "macOS is indexing"), t("cho file mới. Tự xong; xem mục Nên dọn để biết cách bớt.", "new files. It ends by itself; Clean up says how to have less of it.")),
              lines: [("mds_stores", 0.21, 14), ("mds", 0.09, 3.5)], flag: .cpuHigh)
    }
    func watchmanRow() -> Group {
        let c = watchman()
        return Group(kind: .tool, name: c.name, ram: 1.8, cpu: 0, summary: t("file watcher · 0 client", "file watcher · 0 clients"), advice: c.what, lines: [("watchman", 1.8, 0)], flag: .cleanable, cleanupId: c.id)
    }
    func devServerRow() -> Group {
        let c = devServer()
        return Group(kind: .tool, name: c.name, ram: 0.41, cpu: 0, summary: c.detail, advice: c.what, lines: [("node · vite", 0.41, 0)], flag: .cleanable, cleanupId: c.id)
    }

    // MARK: what to clean up

    func watchman() -> MenuCleanup {
        MenuCleanup(id: "watchman", name: "watchman", tag: .noClients, tagText: MenuText.tag(.noClients, lang), detail: t("file watcher · rảnh 3 giờ", "file watcher · idle for 3 hours"), bytes: Self.bytes(1.8), pids: [33182],
                    what: MenuPoint("watchman", t("là file watcher dùng chung của Jest và Metro. Một lượt Jest đã đăng ký nhầm cả thư mục gốc nên footprint (RAM process thật sự chiếm) phình lên 1,8 GB.",
                                                  "is the file watcher that Jest and Metro share. One run of Jest has made it watch the whole root folder, so its footprint (the RAM it really takes) has grown to 1.8 GB.")),
                    loses: MenuPoint(MenuText.losesNothing(lang), t("Tự bật lại khi có tool cần.", "It starts again when a tool needs it.")), losesNothing: true)
    }
    func devServer() -> MenuCleanup {
        MenuCleanup(id: "dev-server", name: "Vite · design-kit", tag: .orphan(count: 1), tagText: MenuText.tag(.orphan(count: 1), lang), detail: t("dev server port 5173 · bỏ 15 giờ", "dev server on port 5173 · left for 15 hours"),
                    bytes: Self.bytes(0.41), pids: [71204],
                    what: MenuPoint("Orphan process", t("· process cha (terminal đã mở nó) đã thoát, không còn ai điều khiển. 0 kết nối tới port 5173 suốt 15 giờ.",
                                                        "· its parent (the terminal that started it) exited; nothing controls it. No connection to port 5173 for 15 hours.")),
                    loses: MenuPoint(MenuText.losesLead(lang), t("trang xem thử ở localhost:5173. Code không mất.", "the preview at localhost:5173. No code is lost.")), losesNothing: false,
                    sheet: MenuSheet(title: t("Dừng Vite dev server?", "Stop the Vite dev server?"),
                                     points: [MenuPoint(t("Mất:", "Lost:"), t("trang xem thử ở localhost:5173 ngắt kết nối.", "the preview at localhost:5173 goes away.")),
                                              MenuPoint(t("Không mất:", "Kept:"), t("code và file đã lưu.", "code and saved files.")),
                                              MenuPoint(nil, t("Cần lại thì chạy yarn dev trong design-kit.", "To get it back, run yarn dev in design-kit."))],
                                     confirm: t("Dừng", "Stop")))
    }
    func somebodysServer() -> MenuCleanup {
        MenuCleanup(id: "unknown-server", name: "node · api", tag: .orphan(count: 1), tagText: MenuText.tag(.orphan(count: 1), lang), detail: t("rảnh 5 giờ", "idle for 5 hours"), bytes: Self.bytes(0.6), pids: [66120],
                    what: MenuPoint("node", t("Thứ đã mở nó (terminal, editor) đã tắt, và 5 giờ qua không thấy ai dùng nó. hog chưa biết nó là gì, nên không chắc là bỏ quên.",
                                              "Whatever started it (terminal, editor) has closed, and in 5 hours nothing was seen using it. hog does not know what it is, so it cannot say that it is forgotten.")),
                    loses: MenuText.unsure(lang), losesNothing: false, unsure: MenuText.label(.unsure, lang))
    }
    func small() -> MenuCleanup {
        MenuCleanup(id: "small-orphans", name: "adb + Python", tag: .orphan(count: 2), tagText: MenuText.tag(.orphan(count: 2), lang), detail: t("rảnh 15 giờ · rất nhẹ", "idle for 15 hours · very light"), bytes: Self.bytes(0.024),
                    pids: [84521, 34381],
                    what: MenuPoint(t("2 orphan process", "2 orphan processes"), t("· process cha đã thoát, không ai kết nối, gần như không dùng CPU.", "· their parents exited, nothing connects to them, and they use next to no CPU.")),
                    loses: MenuPoint(MenuText.losesNothing(lang), t("adb tự bật lại khi bạn gọi lệnh adb.", "adb starts again when you call adb.")), losesNothing: true, isSmall: true)
    }
    func spotlight() -> MenuNotice {
        MenuNotice(id: "spotlight", name: "Spotlight", tagText: MenuText.flag(.cpuHigh, lang), measure: t("1,4 / 8 core", "1.4 / 8 cores"), detail: t("đang index · tự xong", "indexing · ends by itself"),
                   what: MenuPoint("mds_stores", t("là process lập index tìm kiếm của macOS. Nó đang đọc file mới trong các worktree nên ăn CPU kéo dài.",
                                                   "is the process that builds macOS's search index. It is reading new files in the worktrees, so it uses the CPU for a long time.")),
                   whyNot: MenuPoint(MenuText.cannotLead(lang), t("kill thì macOS bật lại và index từ đầu.", "when it is killed macOS starts it again, and it indexes from the beginning.")),
                   tip: MenuPoint(MenuText.tipLead(lang), t("thêm thư mục làm việc vào System Settings › Spotlight › Search Privacy. Làm một lần.", "add your working folder in System Settings › Spotlight › Search Privacy. Once is enough.")),
                   settingsURL: "x-apple.systempreferences:com.apple.Spotlight-Settings.extension", processes: ["mds_stores", "mds"])
    }

    // MARK: the queue

    func claimedGb(yoursOnly: Bool) -> Double { running.filter { !yoursOnly || $0.yours }.reduce(0) { $0 + max(0, $1.ram - ($1.used ?? 0)) } }
    /// What the queue would work out for this job: a person's own job counts only the person's own claims, and one of a session that works alone keeps more back under pressure.
    func room(for j: Job) -> MenuRoom {
        MenuRoom(availableGb: availableGb, keptGb: keptGb + (pressureHigh && !j.yours ? 1.6 : 0), claimedGb: claimedGb(yoursOnly: j.yours), floorGb: Self.floorGb)
    }
    func title(_ j: Job) -> String { "\(j.tool) · \(j.project)" }

    func model(at now: Date) -> MenuModel {
        let reservedGb = (running + paused).reduce(0) { $0 + $1.ram }
        func job(_ j: Job, _ state: QueueOverview.Command.State) -> MenuQueue.Job {
            let owner: JobOwner = j.yours ? .you : .unattended
            var m = MenuQueue.Job(id: j.pid, title: title(j), tool: j.tool, project: j.project, note: j.note, owner: owner, state: state, askedGb: j.ram, usedGb: j.used, since: now.addingTimeInterval(-j.sec),
                                  command: j.command, folder: j.folder, rootPid: j.pid)
            switch state {
            case .running, .paused:
                m.buttons = [QueueButton(ask: .cancel, losesWork: true)]
                m.stop = MenuText.stopJob(title: m.title, ranFor: j.sec, usedGb: j.used, owner: owner, lang)
                if state == .paused {
                    m.slot = .button(QueueButton(ask: .resume, losesWork: false))
                    m.explain = [MenuText.isPaused(usedGb: j.used, floorGb: Self.floorGb, lang)]
                } else {
                    m.explain = [MenuText.runs(usedGb: j.used, askedGb: j.ram, lang)]
                    if j.calm { m.notes = [MenuText.needsCalm(lang)] }
                }
            case .waiting(let position):
                let room = room(for: j), first = QueueButton(ask: .first, losesWork: false)
                m.buttons = [QueueButton(ask: .cancel, losesWork: false)]
                if j.overLimit {
                    m.wait = .budget(held: reservedGb, asked: j.ram, budget: 8, busy: true)
                    m.overLimit = MenuText.overLimitShort(budget: 8, lang)
                    m.explain = MenuText.overLimit(held: reservedGb, asked: j.ram, budget: 8, busy: true, button: MenuText.button(.first, position: position, losesWork: false, lang), lang)
                    m.slot = .button(first)
                    return m
                }
                let short = room.shortGb(asked: j.ram)
                m.wait = short > 0 ? .room(asked: j.ram, free: room.availableGb, kept: room.keptGb, claimed: room.claimedGb) : position > 1 ? .behind(position - 1) : nil
                m.explain = MenuText.waitsForRoom(room, asked: j.ram, yoursOnly: j.yours, lang)
                if keptGb < 4.8 { m.notes.append(MenuText.keptLess(now: keptGb, usual: 4.8, lang)) }
                if pressureHigh, !j.yours { m.notes.append(MenuText.keptMore(1.6, lang)) }
                if j.yours { m.notes.append(MenuText.yoursOnly(lang)) }
                if position > 1 { m.notes.append(MenuText.behind(position - 1, lang)) }
                // The person's own job at the head of the line gets in by itself as soon as the memory is there: no button would change that.
                guard j.yours, position == 1 else { m.slot = .button(first); return m }
                guard short > 0 else { m.slot = .starting; return m }
                var card = MenuQueue.Short(shortGb: short, roomGb: room.roomGb, askedGb: j.ram, text: MenuText.shortCard(room, asked: j.ram, lang))
                card.fix = MenuAdvice.fix(room, asked: j.ram, cleanups: cleanups, lang)
                if card.fix == nil, let holder = running.max(by: { ($0.used ?? 0) < ($1.used ?? 0) }), let used = holder.used {
                    card.holder = MenuText.holder(title: title(holder), usedGb: used, lang)
                }
                m.slot = .short(card)
            }
            return m
        }

        let front = waiting.first.map(room(for:)), all = MenuRoom(availableGb: availableGb, keptGb: keptGb, claimedGb: claimedGb(yoursOnly: false), floorGb: Self.floorGb)
        var queue = MenuQueue(running: running.map { job($0, .running) }, paused: paused.map { job($0, .paused) }, waiting: waiting.enumerated().map { job($1, .waiting(position: $0 + 1)) },
                              summary: MenuText.queueSummary(running: running.count, paused: paused.count, waiting: waiting.count, isOff: false, lang))
        let mine = (running: (running + paused).filter(\.yours).count, waiting: waiting.filter(\.yours).count)
        queue.yours = MenuQueue.Yours(running: mine.running, waiting: mine.waiting, text: MenuText.yours(running: mine.running, waiting: mine.waiting, lang))
        if queue.isEmpty { queue.emptyText = MenuText.queueEmpty(sessions: sessions, unattended: sessions - 1, lang) }
        if !running.isEmpty { queue.runningHeldGb = running.reduce(0) { $0 + ($1.used ?? 0) } }
        if !paused.isEmpty { queue.pausedHeldGb = paused.reduce(0) { $0 + ($1.used ?? 0) } }
        queue.roomGb = front?.roomGb
        if saysWhy, let front, front.roomGb <= 0 { queue.commonReason = MenuText.commonReason(front, paused: paused.count, lang) }

        func row(_ g: Group) -> MenuUsage.Row {
            MenuUsage.Row(id: (g.kind == .project ? "project:" : "") + g.name, kind: g.kind, name: g.name, bytes: g.ram.map(Self.bytes), cpuPct: g.cpu, flag: g.flag, summary: g.summary,
                          lines: g.lines.map { MenuUsage.Line(id: $0.0, name: $0.0, bytes: $0.1.map(Self.bytes), cpuPct: $0.2) }, advice: g.advice, cleanupId: g.cleanupId)
        }
        let usage = MenuUsage(rows: groups.map(row),
                              system: MenuUsage.Row(id: "system", kind: .system, name: MenuText.systemName(lang), bytes: Self.bytes(system.ram), cpuPct: system.cpu),
                              unassigned: unassigned > 0 ? MenuUsage.Row(id: "unassigned", kind: .unassigned, name: MenuText.unassignedName(lang), bytes: nil, cpuPct: unassigned, hint: MenuText.unassignedHint(lang)) : nil)

        let cpu = usage.cpuPct, swapBytes = Self.bytes(swapGb), swapLevel = MenuMeters.swapLevel(swapBytes)
        let meters = MenuMeters(
            totalGb: Self.totalGb, availableGb: all.availableGb, keptGb: all.keptGb, claimedGb: all.claimedGb, roomGb: all.roomGb, safeFloorGb: Self.floorGb, memoryUsedBytes: Self.bytes(usedGb),
            pressure: pressure, cpuBusyPct: cpu, swapBytes: swapBytes,
            ram: .init(level: all.isBelowFloor ? .critical : all.availableGb - all.keptGb < 1 ? .warn : .ok, fill: all.availableGb / Self.totalGb,
                       points: MenuText.ramPoints(all, totalGb: Self.totalGb, memoryUsedBytes: Self.bytes(usedGb), lang)),
            cpu: .init(level: cpu >= MenuMeters.busyCPUPct ? .mid : .ok, word: MenuText.cpuWord(busyPct: cpu, lang), fill: cpu / 100,
                       points: MenuText.cpuPoints(busyPct: cpu, cores: Self.cores, tempC: tempC, fanPct: fanPct, isThrottled: false, lang)),
            swap: .init(level: swapLevel == .critical && scene != .tight ? .mid : swapLevel, word: MenuText.swapWord(swapLevel, lang), fill: min(1, swapGb / 6), points: MenuText.swapPoints(bytes: swapBytes, lang)))

        let reclaimable = cleanups.offered.reduce(Int64(0)) { $0 + ($1.bytes ?? 0) }
        let status = MenuStatus.make(availableGb: all.availableGb, floorGb: Self.floorGb, pressure: pressure, cpuBusyPct: cpu, usage: usage, queue: queue, cleanups: cleanups, notices: notices, lang: lang)
        return MenuModel(status: status, meters: meters, usage: usage, queue: queue, cleanups: cleanups, notices: notices,
                         reclaimableBytes: cleanups.offered.isEmpty ? nil : reclaimable, processCount: processes, selfBytes: 22 << 20, takenAt: now)
    }
}

extension StopPlan {
    /// A question of a gate, for the pictures (`HogBar --render`, `ask:stop`). Of nothing that is there: it is expired from the start.
    public static func sample(_ lang: Lang) -> StopPlan {
        func t(_ vi: String, _ en: String) -> String { MenuText.t(lang, vi, en) }
        let then = Date(timeIntervalSince1970: 0)
        return StopPlan(planId: "sample", createdAt: then, expiresAt: then, identity: .process(48_213, startSec: 1, startUsec: 0), action: .sigterm, label: "Vite", ownerLabel: "web-app", itemId: nil, rules: [],
                        reason: t("Vite đã rảnh 3 giờ, không trang nào kết nối.", "Vite has been idle for 3 hours and no page is connected."), evidence: [:], unmeasured: [],
                        effect: t("Trang đang mở mất kết nối.\nChạy lại lệnh dev là có lại.", "Open pages lose their connection.\nRun the dev command again to get it back."), steps: [],
                        gates: [GateCheck(gate: "G1", result: .pass, reason: ""), GateCheck(gate: "G2", result: .confirm, reason: t("Thuộc một cửa sổ VS Code.", "It belongs to a VS Code window."))])
    }
}

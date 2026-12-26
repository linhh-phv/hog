import Foundation

/// The sum the queue does for one job, in the numbers as the menu shows them: whoever reads it adds them up, so what is left and what is missing are counted with the
/// rounded numbers and not with the measured ones (as `WaitReason.text` does). One of these is behind the RAM tile, the line above the waiting jobs and every job's own sum.
public struct MenuRoom: Sendable, Equatable, Codable {
    public var availableGb: Double
    /// Kept back for macOS and the apps.
    public var keptGb: Double
    /// What running jobs have asked for and not taken yet.
    public var claimedGb: Double
    /// Below this nothing gets in, whatever the sum says (`QueueLimits.brakePct`).
    public var floorGb: Double

    public init(availableGb: Double, keptGb: Double, claimedGb: Double, floorGb: Double) {
        self.availableGb = Self.shown(availableGb); self.keptGb = Self.shown(keptGb); self.claimedGb = Self.shown(claimedGb); self.floorGb = Self.shown(floorGb)
    }

    /// A tenth of a GB is all the menu shows.
    public static func shown(_ v: Double) -> Double { v.isFinite ? (v * 10).rounded() / 10 : 0 }

    public var isBelowFloor: Bool { availableGb < floorGb }
    /// What the sum leaves, which may be less than nothing.
    public var leftGb: Double { Self.shown(availableGb - keptGb - claimedGb) }
    public var roomGb: Double { isBelowFloor ? 0 : max(0, leftGb) }
    /// What has to come free before it gets in: the sum may be further below nothing than the job is big, and below the floor nothing gets in at all.
    public func shortGb(asked: Double) -> Double { max(0, Self.shown(Self.shown(asked) - leftGb), Self.shown(floorGb - availableGb)) }
}

/// The menu's words. A sentence with numbers in it is put together here, once for each language: the plural and the decimal sign differ, and the app only draws.
public enum MenuText {
    static func t(_ lang: Lang, _ vi: String, _ en: String) -> String { lang == .vi ? vi : en }

    /// What the queue adds up and compares: tenths of a GB, always GB, so that the numbers on the page add up as they are read (1,5 needed, 0,9 left, 0,6 short). What a process or a job holds is
    /// measured, and written like every other size (`Format.gb`).
    public static func gb(_ v: Double, _ lang: Lang) -> String { v.isFinite ? Format.tenths(min(max(v, 0), 1e6), lang) + " GB" : "–" }

    /// A sentence the menu did not write itself (a ticket's, the queue's own words) with its amounts written as the menu writes them: "8,0 GB" is "8 GB".
    static func asWritten(_ text: String) -> String { text.replacing(/(\d)[.,]0 GB\b/) { "\($0.1) GB" } }

    /// The sentence with its numbers as wide as they get. A sentence that breaks into lines is given the height of this one: its numbers change every second, and whether "900 MB" has
    /// become "1,2 GB" must not push what stands under it. (Digits are all equally wide in the menu.)
    public static func widest(_ text: String) -> String {
        func wider(_ word: Substring, _ least: String) -> String { word.count > least.count ? String(word) : least }
        return text.replacing(/(\d+(?:[.,]\d+)?) (GB|MB|KB)\b/) { wider($0.1, "88,8") + " GB" }
            .replacing(/(<?\d+(?:[.,]\d+)?) (%|°C)/) { wider($0.1, "888") + " \($0.2)" }
            .replacing(/\b(\d+:\d\d|\d+h\d\d)\b/) { wider($0.1, "88:88") }
    }

    /// "8:12", for how long a job has run or waited. From an hour on "1h40": its place on the line holds five characters.
    public static func clock(_ seconds: TimeInterval) -> String {
        let s = seconds.isFinite ? Int(min(max(seconds, 0), 359_999)) : 0
        if s >= 3600 { return "\(s / 3600)h" + String(format: "%02d", s / 60 % 60) }
        return "\(s / 60):" + String(format: "%02d", s % 60)
    }

    /// A whole number: a column of them does not change its width from one look to the next. What is there but rounds to nothing is "<1 %", so that only what uses nothing reads 0.
    public static func percent(_ p: Double, _ lang: Lang) -> String {
        guard p.isFinite else { return "–" }
        if p < 0.05 { return "0 %" }
        return p < 1 ? "<1 %" : "\(QueueText.whole(p)) %"
    }

    static func jobs(_ n: Int, _ lang: Lang) -> String { lang == .vi ? "\(n) job" : "\(n) job\(n == 1 ? "" : "s")" }

    // MARK: the three numbers

    /// How much is in use, in the words of the tile next to it. Not "rảnh": "66 % rảnh" says the opposite of what is meant.
    public static func cpuWord(busyPct: Double, _ lang: Lang) -> String {
        busyPct >= MenuMeters.busyCPUPct ? t(lang, "cao", "high") : busyPct >= 40 ? t(lang, "vừa", "medium") : t(lang, "thấp", "low")
    }

    public static func swapWord(_ level: MenuMeters.Level, _ lang: Lang) -> String {
        switch level {
        case .ok: t(lang, "ít", "low")
        case .mid, .warn: t(lang, "vừa", "medium")
        case .critical: t(lang, "cao", "high")
        }
    }

    /// `memoryUsedBytes` is told only where the two do add up to more than the machine has.
    public static func ramPoints(_ room: MenuRoom, totalGb: Double, memoryUsedBytes: Int64?, _ lang: Lang) -> [MenuPoint] {
        let vi = lang == .vi, total = Format.number(totalGb, 0, lang)
        func g(_ v: Double) -> String { gb(v, lang) }
        let claims = room.claimedGb > 0 ? (vi ? ", \(g(room.claimedGb)) job đang chạy đặt trước" : ", \(g(room.claimedGb)) reserved by running jobs") : ""
        var points = [
            vi ? MenuPoint("Khả dụng \(g(room.availableGb))", "· RAM trống, file cache, và RAM app đang giữ mà macOS nén lại được khi cần.")
                : MenuPoint("\(g(room.availableGb)) available", "· free memory, file cache, and memory of apps that macOS can compress when it has to."),
            vi ? MenuPoint("hog quyết theo số này:", "trừ \(g(room.keptGb)) chừa cho máy\(claims), còn nhận được \(g(room.roomGb)).")
                : MenuPoint("hog decides on this number:", "minus \(g(room.keptGb)) kept for the machine\(claims), \(g(room.roomGb)) left to give."),
        ]
        if let used = memoryUsedBytes, Double(used) / 1_073_741_824 + room.availableGb > totalGb {
            points.append(vi ? MenuPoint("Memory Used \(Format.bytes(used, lang))", "ở Activity Monitor cũng tính RAM app đang giữ, nên hai số cộng lại hơn \(total) GB.")
                : MenuPoint("Memory Used \(Format.bytes(used, lang))", "in Activity Monitor counts the memory of apps too, so the two add up to more than \(total) GB."))
        }
        points.append(vi ? MenuPoint("Cột RAM", "là footprint: tính cả phần đã nén và phần đẩy xuống swap, nên cộng các dòng có thể hơn \(total) GB.")
            : MenuPoint("The RAM column", "is footprint: compressed and swapped memory included, so the lines may add up to more than \(total) GB."))
        return points
    }

    /// `isThrottled`: `nil` = macOS does not say.
    public static func cpuPoints(busyPct: Double, cores: Int, tempC: Double?, fanPct: Double?, isThrottled: Bool?, _ lang: Lang) -> [MenuPoint] {
        let vi = lang == .vi, idle = percent(max(0, 100 - busyPct), lang)
        var text = vi ? "· phần sức của \(cores) core còn rảnh. " : "· the share of \(cores) cores still free. "
        text += busyPct >= 85
            ? (vi ? "Gần 0 là cả máy đang bận: bình thường khi chạy test, build. Kéo dài mà không có job nào thì xem process ăn CPU ở dưới."
                : "Near 0 means the whole machine is busy: normal while tests and builds run. If it lasts with no job running, look at what uses the CPU below.")
            : (vi ? "Còn nhiều: máy đáp ứng nhanh." : "Plenty left: the machine answers quickly.")
        var heat = [tempC.map { vi ? "Nhiệt \(QueueText.whole($0)) °C" : "\(QueueText.whole($0)) °C" }, fanPct.map { vi ? "quạt \(QueueText.whole($0)) %" : "fans \(QueueText.whole($0)) %" }].compactMap { $0 }
        if isThrottled == false, (tempC ?? 0) >= 90 { heat.append(vi ? "macOS chưa phải giảm tốc" : "macOS has not slowed it down") }
        if !heat.isEmpty { text += " " + heat.joined(separator: " · ") + "." }
        return [MenuPoint("CPU idle \(idle)", text)]
    }

    public static func swapPoints(bytes: Int64, _ lang: Lang) -> [MenuPoint] {
        let vi = lang == .vi
        guard bytes >= 50 << 20 else { return [MenuPoint("Swap 0 GB", vi ? "· macOS chưa phải đẩy RAM xuống ổ đĩa." : "· macOS has not had to move memory to disk.")] }
        return [MenuPoint("Swap \(Format.bytes(bytes, lang))", vi
            ? "· phần RAM macOS đã đẩy xuống ổ đĩa. App bị đẩy thì lúc mở lại chậm hơn. Dưới 1 GB là bình thường. Số này giảm chậm, nên cao chưa chắc là đang thiếu: xem kèm RAM khả dụng."
            : "· memory macOS has moved to disk; those apps come back more slowly. Below 1 GB is normal. It goes down slowly, so a high number does not mean that memory is short now: look at RAM available, too.")]
    }

    // MARK: what runs

    public static func flag(_ flag: MenuUsage.Flag, _ lang: Lang) -> String {
        switch flag {
        case .cleanable: t(lang, "nên tắt", "unused")
        case .ramHigh: t(lang, "RAM cao", "High RAM")
        case .cpuHigh: t(lang, "CPU cao", "High CPU")
        }
    }

    static func processes(_ n: Int, _ lang: Lang) -> String { lang == .vi ? "\(n) process" : "\(n) process\(n == 1 ? "" : "es")" }

    /// Under "Claude Code ×N". `unattended`: `nil` = nobody tells them apart here.
    public static func sessions(_ n: Int, unattended: Int?, _ lang: Lang) -> String {
        let all = lang == .vi ? "\(n) session" : "\(n) session\(n == 1 ? "" : "s")"
        guard let unattended, unattended > 0 else { return all }
        return all + (lang == .vi ? " · \(unattended) tự chạy" : " · \(unattended) unattended")
    }
    public static func sessionsAdvice(_ lang: Lang) -> MenuPoint {
        MenuPoint(t(lang, "Chính các session Claude.", "The Claude sessions themselves."), t(lang, "Job nặng chúng chạy nằm ở dòng của từng dự án.", "The heavy jobs they run are on each project's line."))
    }
    public static func jobsAdvice(_ lang: Lang) -> MenuPoint {
        MenuPoint(t(lang, "Job trong queue của dự án.", "The project's jobs in the queue."),
                  t(lang, "Gồm cả process con của job (compiler, worker test). Xong là trả RAM.", "With everything they started (compilers, test workers). They free their RAM when done."))
    }
    public static func otherLine(_ lang: Lang) -> String { t(lang, "Khác", "Other") }
    public static func systemHint(_ lang: Lang) -> String {
        t(lang, "Process chạy bằng tài khoản của macOS (WindowServer, mds…): hog đọc được CPU, không đọc được RAM của từng cái.", "Processes that run as macOS's own users (WindowServer, mds…): hog can read their CPU, not the RAM of each.")
    }

    public static func systemName(_ lang: Lang) -> String { t(lang, "macOS và hệ thống", "macOS and system") }
    public static func unassignedName(_ lang: Lang) -> String { t(lang, "Chưa gán được", "Unassigned") }
    public static func unassignedHint(_ lang: Lang) -> String {
        t(lang, "Nhân macOS (kernel_task, hog không được đọc) và process xong trước khi hog kịp nhìn.", "The macOS kernel (kernel_task, hog may not read it) and processes that were over before hog could look.")
    }

    // MARK: the queue

    /// "3 đang chạy · 7 chờ". `later`: those that wait until nobody is at the machine. They are in no line, and the cat does not count them as waiting. While something runs, that nothing waits is worth
    /// saying: "1 đang chạy · 0 chờ".
    public static func queueSummary(running: Int, paused: Int, waiting: Int, later: Int = 0, isOff: Bool, _ lang: Lang) -> String {
        if isOff { return t(lang, "đang tắt", "off") }
        guard running + paused + waiting + later > 0 else { return t(lang, "trống", "empty") }
        let parts = [(running, t(lang, "đang chạy", "running")), (paused, t(lang, "đang nghỉ", "paused")), (waiting, t(lang, "chờ", "waiting")), (later, t(lang, "chờ lúc vắng", "for later"))]
        return parts.enumerated().filter { $1.0 > 0 || $0 == 2 && later == 0 }.map { "\($1.0) \($1.1)" }.joined(separator: " · ")
    }

    /// `sessions`: all Claude sessions hog sees, the person's own among them; `nil` = not known.
    public static func queueEmpty(sessions: Int?, unattended: Int?, _ lang: Lang) -> String {
        let vi = lang == .vi, none = vi ? "Không có job nặng nào." : "No heavy jobs."
        guard let sessions, sessions > 0 else { return none }
        let watching = vi ? " hog đang theo dõi \(sessions) Claude session" : " hog is watching \(sessions) Claude session\(sessions == 1 ? "" : "s")"
        guard let unattended, unattended > 0, unattended < sessions else { return none + watching + "." }
        return none + watching + (vi ? ": bạn và \(unattended) session tự chạy." : ": yours and \(unattended) unattended.")
    }

    /// Above the waiting jobs, when the first of them waits for what all of them wait for.
    public static func commonReason(_ room: MenuRoom, paused: Int, _ lang: Lang) -> MenuPoint {
        let vi = lang == .vi
        func g(_ v: Double) -> String { gb(v, lang) }
        if room.isBelowFloor {
            // The memory may be somebody else's: then there is no job to pause, and only the new ones have to wait.
            return vi ? MenuPoint("RAM khả dụng \(g(room.availableGb)), dưới mức an toàn \(g(room.floorGb))", paused > 0 ? "· hog cho \(paused) job nghỉ, chưa nhận thêm job." : "· hog chưa nhận thêm job.")
                : MenuPoint("\(g(room.availableGb)) available, below the \(g(room.floorGb)) safety floor", paused > 0 ? "· hog paused \(jobs(paused, lang)) and takes no new ones." : "· hog takes no new jobs.")
        }
        let claims = room.claimedGb > 0 ? (vi ? " − job đang chạy đặt trước \(g(room.claimedGb))" : " − \(g(room.claimedGb)) reserved by running jobs") : ""
        return vi ? MenuPoint("Chưa còn chỗ", "· khả dụng \(g(room.availableGb)) − chừa cho máy \(g(room.keptGb))\(claims).")
            : MenuPoint("No room yet", "· \(g(room.availableGb)) available − \(g(room.keptGb)) kept for the machine\(claims).")
    }

    /// Above the waiting jobs, when it is not memory that keeps the first of them out and would keep any other out as well. `nil` for what is its own affair.
    public static func commonReason(_ reason: WaitReason, _ lang: Lang) -> MenuPoint? {
        let vi = lang == .vi
        switch reason {
        case .cpu(let idle): return vi ? MenuPoint("CPU đang kín", "· còn rảnh \(percent(idle, lang)), job nặng chờ.") : MenuPoint("CPU is busy", "· \(percent(idle, lang)) idle, heavy jobs wait.")
        case .calm(let name, _, _): return vi ? MenuPoint("Có job cần máy yên", "· \(CommandWords.short(name)): job khác vào chậm hơn.") : MenuPoint("A job needs a calm machine", "· \(CommandWords.short(name)): others get in more slowly.")
        case .ports(let taken, let of, _):
            let numbers = PortUse(taken: taken, of: of).numbers(lang)
            return vi ? MenuPoint("Cổng mạng gần hết", "· \(numbers), chờ khoảng nửa phút.") : MenuPoint("Network ports nearly gone", "· \(numbers), back within half a minute.")
        case .disk(let free, let needed): return vi ? MenuPoint("Ổ đĩa sắp đầy", "· còn \(gb(free, lang)), cần \(gb(needed, lang)).") : MenuPoint("Disk nearly full", "· \(gb(free, lang)) free, \(gb(needed, lang)) needed.")
        default: return nil
        }
    }

    /// The whole sum, for the opened line of a job. `yoursOnly`: it is the person's job, and only the person's own jobs count against it.
    public static func roomSum(_ room: MenuRoom, yoursOnly: Bool, _ lang: Lang) -> String {
        let vi = lang == .vi
        func g(_ v: Double) -> String { gb(v, lang) }
        let claims = room.claimedGb <= 0 ? "" : vi ? " − \(g(room.claimedGb)) \(yoursOnly ? "job của bạn" : "job") đang chạy đã đặt trước"
            : " − \(g(room.claimedGb)) reserved by \(yoursOnly ? "your" : "") running jobs".replacingOccurrences(of: "  ", with: " ")
        // Below nothing it says by how much: what the job is short of is that and its own size, and has to add up on the page.
        let left = room.leftGb > 0 ? (vi ? "còn nhận được \(g(room.leftGb))" : "room for \(g(room.leftGb))") : (room.leftGb < 0 ? "−\(g(-room.leftGb)), " : "") + (vi ? "chưa còn chỗ" : "no room yet")
        return (vi ? "khả dụng \(g(room.availableGb)) − chừa \(g(room.keptGb)) cho macOS và app" : "\(g(room.availableGb)) available − \(g(room.keptGb)) kept for macOS and apps") + claims + " = " + left
    }

    /// The two lines of a job that waits: the sum, and whether that is enough for it. With enough memory it waits for something else, and its notes say for what.
    public static func waitsForRoom(_ room: MenuRoom, asked: Double, yoursOnly: Bool, _ lang: Lang) -> [MenuPoint] {
        let vi = lang == .vi, short = room.shortGb(asked: asked)
        return [MenuPoint(short > 0 ? (vi ? "Chờ RAM:" : "Waiting for RAM:") : (vi ? "RAM đủ:" : "Enough RAM:"), roomSum(room, yoursOnly: yoursOnly, lang)),
                MenuPoint(vi ? "Cần \(gb(asked, lang))" : "Needs \(gb(asked, lang))", short > 0 ? (vi ? "· thiếu \(gb(short, lang))." : "· \(gb(short, lang)) short.") : (vi ? "· đủ." : "· enough."))]
    }

    /// By the sum there would be room.
    public static func pressureAlone(_ lang: Lang) -> MenuPoint {
        MenuPoint(t(lang, "macOS báo memory pressure cao:", "macOS reports high memory pressure:"), t(lang, "tới khi hết báo thì hog chưa nhận job nào, dù tính ra còn chỗ.", "until it no longer does, hog takes no jobs, even though the numbers leave room."))
    }

    /// `button`: what pressing it is called on this job's line.
    public static func overLimit(held: Double, asked: Double, budget: Double, busy: Bool, button: String, _ lang: Lang) -> [MenuPoint] {
        let vi = lang == .vi
        func g(_ v: Double) -> String { gb(v, lang) }
        let sum = vi ? "job đang chạy xin \(g(held)) + job này \(g(asked)) = \(g(held + asked)) > \(g(budget))" : "running jobs asked for \(g(held)) + \(g(asked)) for this one = \(g(held + asked)) > \(g(budget))"
        let when = busy ? (vi ? "lúc có người ngồi máy" : "while someone is at the machine") : (vi ? "lúc máy rảnh" : "while the machine is free")
        return [MenuPoint(vi ? "Vượt hạn mức job nặng:" : "Over the heavy-job limit:", sum),
                MenuPoint(nil, vi ? "\(g(budget)) là phần hog dành cho job nặng \(when). Bấm \(button) thì bỏ hạn mức này." : "\(g(budget)) is what hog gives to heavy jobs \(when). \(button) skips this limit.")]
    }

    /// A job of 5 GB is not over a limit of 8 GB: the ones that run have used it up.
    public static func overLimitShort(asked: Double, budget: Double, _ lang: Lang) -> String {
        asked > budget ? t(lang, "vượt hạn mức \(gb(budget, lang))", "over the \(gb(budget, lang)) limit") : t(lang, "hết hạn mức \(gb(budget, lang))", "\(gb(budget, lang)) limit used up")
    }

    public static func runs(usedGb: Double?, askedGb: Double, _ lang: Lang) -> MenuPoint {
        let vi = lang == .vi
        guard let usedGb else { return MenuPoint(vi ? "Đang chạy" : "Running", vi ? "(xin \(gb(askedGb, lang))). Xong là trả RAM cho queue." : "(asked for \(gb(askedGb, lang))). It frees its RAM for the queue when done.") }
        return vi ? MenuPoint("Đang giữ \(Format.gb(usedGb, lang))", "(xin \(gb(askedGb, lang))). Xong là trả RAM cho queue.")
            : MenuPoint("Holding \(Format.gb(usedGb, lang))", "(asked for \(gb(askedGb, lang))). It frees its RAM for the queue when done.")
    }

    /// `floorGb`: `nil` = RAM is not below that now. It was paused all the same, because it had been, or because the job itself was growing faster than what is left: the ticket does not say which.
    public static func isPaused(usedGb: Double?, floorGb: Double?, _ lang: Lang) -> MenuPoint {
        let vi = lang == .vi, longest = QueueText.whole(JobGuard.maxPauseMinutes), held = usedGb.map { vi ? " RAM nó giữ (\(Format.gb($0, lang))) macOS nén lại được." : " macOS can compress the RAM it holds (\(Format.gb($0, lang)))." } ?? ""
        let why = floorGb.map { vi ? "vì RAM khả dụng xuống dưới mức an toàn \(gb($0, lang))." : "because RAM available fell below the \(gb($0, lang)) safety floor." } ?? (vi ? "để máy không cạn RAM." : "so that the machine does not run out of RAM.")
        return vi ? MenuPoint("hog cho nghỉ (SIGSTOP)", why + " Chưa mất gì: đủ RAM thì tự chạy tiếp từ đúng chỗ dừng. RAM thiếu mãi, hoặc nghỉ quá \(longest) phút, thì hog dừng hẳn và báo bạn." + held)
            : MenuPoint("Paused by hog (SIGSTOP)", why + " Nothing is lost so far: with enough RAM it goes on where it stopped. If RAM stays short, or after \(longest) minutes, hog stops it for good and tells you." + held)
    }

    /// hog is stopping it, for whatever reason, and it is not gone yet.
    public static func isLeaving(_ lang: Lang) -> MenuPoint {
        lang == .vi ? MenuPoint("hog đang dừng job này.", "Vài giây nữa nó mới thoát xong, rồi trả RAM cho queue.") : MenuPoint("hog is stopping this job.", "It takes a few seconds to end, and then gives its RAM back to the queue.")
    }

    /// What a job somebody waits for is waiting for, when that is not an amount of memory: in the place where its button was.
    public static func waitsFor(_ reason: WaitReason, _ lang: Lang) -> String {
        // By kind: a reason this does not know yet is somebody's turn, never a wrong word about memory.
        switch reason.kind {
        case "cpu", "calm": t(lang, "Chờ CPU", "Waiting for CPU")
        case "disk": t(lang, "Chờ ổ đĩa", "Waiting for disk")
        case "room", "pressure", "paused": t(lang, "Chờ RAM", "Waiting for RAM")
        case "budget": t(lang, "Chờ hạn mức", "Waiting for the limit")
        default: t(lang, "Chờ lượt", "Waiting its turn")
        }
    }

    public static func usesMore(_ lang: Lang) -> String {
        t(lang, "Job này dùng nhiều RAM hơn dự tính. Máy còn chỗ thì cứ chạy, thiếu RAM thì nó nghỉ trước.", "It uses more RAM than planned. That is fine while there is room; if RAM runs short it is paused first.")
    }
    public static func isOutside(_ lang: Lang) -> String {
        t(lang, "Job này đang thay đổi thứ ở ngoài máy (database, server), nên thiếu RAM thì nó nhường sau cùng.", "It is changing something outside this machine (a database, a server), so when RAM runs short it is the last one to give way.")
    }
    public static func isRescued(keeperDown: Bool, _ lang: Lang) -> String {
        keeperDown ? t(lang, "Job này do hog keeper canh, mà keeper đang tắt nên không dừng được từ đây.", "hog keeper looks after it, and the keeper is off, so it cannot be stopped from here.")
            : t(lang, "hog canh hộ job này vì không ai canh nó. Máy thiếu RAM thì nó nghỉ trước.", "hog looks after it because nobody else does. If RAM runs short it is paused first.")
    }

    public static func needsCalm(_ lang: Lang) -> String { t(lang, "Job này cần máy yên nên hog cho job khác vào chậm hơn.", "This job needs a calm machine, so hog lets other jobs in more slowly.") }
    public static func keptLess(now: Double, usual: Double, _ lang: Lang) -> String {
        t(lang, "Chừa \(gb(now, lang)) thay vì \(gb(usual, lang)) vì job số 1 đã chờ hơn 1 phút.", "\(gb(now, lang)) kept instead of \(gb(usual, lang)): the first job has waited over a minute.")
    }
    public static func keptMore(_ extra: Double, _ lang: Lang) -> String {
        t(lang, "Memory pressure cao: session tự chạy chừa thêm \(gb(extra, lang)).", "High memory pressure: unattended sessions keep \(gb(extra, lang)) more.")
    }
    public static func yoursOnly(_ lang: Lang) -> String { t(lang, "Job của bạn chỉ trừ phần job của chính bạn đã đặt trước.", "Your job only counts what your own running jobs reserved.") }
    public static func wasPressed(_ lang: Lang) -> String { t(lang, "Đã bấm chạy: bỏ hạn mức, CPU và phần đặt trước.", "Asked to run: limit, CPU and reservations are skipped.") }
    public static func goesFirst(_ lang: Lang) -> String {
        let minutes = QueueText.whole(Admission.headStartMs / 60_000)
        return t(lang, "Xếp trước job tới sớm hơn tối đa \(minutes) phút, vì có session đang đứng chờ nó và job loại này thường xong nhanh.", "It goes before jobs that came up to \(minutes) minutes earlier: a session is standing by for it, and such jobs are usually short.")
    }
    public static func behind(_ n: Int, _ lang: Lang) -> String { t(lang, "Đứng sau \(n) job.", "Behind \(jobs(n, lang)).") }

    /// "Có **0,9 GB** / cần **1,5 GB** · đủ là tự chạy."
    public static func shortCard(_ room: MenuRoom, asked: Double, _ lang: Lang) -> [MenuRun] {
        let vi = lang == .vi
        // "0 of 1 GB" would say that 1 GB is enough.
        if room.roomGb <= 0 { return [MenuRun(vi ? "Còn thiếu " : "Still "), MenuRun(gb(room.shortGb(asked: asked), lang), bold: true), MenuRun(vi ? " · đủ là tự chạy." : " short · starts once it fits.")] }
        return [MenuRun(vi ? "Có " : "Has "), MenuRun(gb(room.roomGb, lang), bold: true), MenuRun(vi ? " / cần " : " of "), MenuRun(gb(asked, lang), bold: true),
                MenuRun(vi ? " · đủ là tự chạy." : " · starts once it fits.")]
    }

    /// "Tắt **watchman** là đủ (thêm chừng 0,8 GB)." `gainGb`: how much more is available then, about.
    public static func fix(name: String, gainGb: Double, isEnough: Bool, _ lang: Lang) -> [MenuRun] {
        let vi = lang == .vi, more = gb(gainGb, lang)
        return [MenuRun(vi ? "Tắt " : "Stopping "), MenuRun(name, bold: true),
                MenuRun(isEnough ? (vi ? " là đủ (thêm chừng \(more))." : " is enough (about \(more) more).") : (vi ? " thêm chừng \(more), chưa đủ." : " gives about \(more) more, not enough."))]
    }

    public static func holder(title: String, usedGb: Double, _ lang: Lang) -> MenuPoint {
        MenuPoint(title, t(lang, "đang dùng \(Format.gb(usedGb, lang)), xong là trả.", "is using \(Format.gb(usedGb, lang)) and frees it when done."))
    }

    public static func owner(_ owner: JobOwner, _ lang: Lang) -> String {
        switch owner {
        case .you: t(lang, "session của bạn", "your session")
        case .unattended: t(lang, "session tự chạy", "unattended session")
        }
    }

    public static func button(_ ask: QueueControl.Ask, position: Int?, losesWork: Bool, _ lang: Lang) -> String {
        switch ask {
        case .first, .ahead: position == 1 ? t(lang, "Chạy ngay", "Run now") : t(lang, "Chạy trước", "Run first")
        case .resume: t(lang, "Chạy tiếp", "Resume")
        case .cancel: losesWork ? t(lang, "Dừng…", "Stop…") : t(lang, "Bỏ khỏi queue", "Remove from queue")
        }
    }

    /// The question before a job that has begun is stopped.
    public static func stopJob(title: String, ranFor seconds: TimeInterval, usedGb: Double?, owner: JobOwner?, _ lang: Lang) -> MenuSheet {
        let vi = lang == .vi
        var points = [vi ? MenuPoint("Mất:", "\(clock(seconds)) đã chạy. Phải chạy lại từ đầu.") : MenuPoint("Lost:", "\(clock(seconds)) of work; it starts over.")]
        if let usedGb { points.append(vi ? MenuPoint("Được:", "trả \(Format.gb(usedGb, lang)) RAM cho queue.") : MenuPoint("Gained:", "\(Format.gb(usedGb, lang)) of RAM back to the queue.")) }
        switch owner {
        case .you?: points.append(MenuPoint(nil, vi ? "Đây là job của bạn." : "This is your job."))
        case .unattended?: points.append(MenuPoint(nil, vi ? "Đây là job của một session tự chạy: session đó nhận lỗi và có thể chạy lại." : "This job belongs to an unattended session: it gets an error and may retry."))
        case nil: break
        }
        return MenuSheet(title: vi ? "Dừng \(title)?" : "Stop \(title)?", points: points, confirm: vi ? "Dừng" : "Stop")
    }

    /// One line in the queue's part.
    public static func trouble(_ trouble: QueueTrouble, _ lang: Lang) -> MenuPoint {
        switch trouble {
        case .never: MenuPoint(t(lang, "Chưa đọc được queue", "Queue not read yet"), t(lang, "· hog vẫn đang thử.", "· hog keeps trying."))
        case .old(let at): MenuPoint(t(lang, "Queue đứng từ \(at.formatted(date: .omitted, time: .standard))", "Queue unchanged since \(at.formatted(date: .omitted, time: .standard))"),
                                     t(lang, "· hog chưa đọc lại được.", "· hog cannot read it."))
        case .unreadable: MenuPoint(t(lang, "Không đọc được queue", "Cannot read the queue"), t(lang, "· danh sách có thể thiếu job.", "· jobs may be missing here."))
        case .keeperDown: MenuPoint(t(lang, "hog keeper không chạy", "hog keeper is not running"), t(lang, "· queue vẫn chạy, job ngoài queue không ai canh.", "· the queue goes on; jobs outside it are not watched."))
        }
    }

    // MARK: what is worth stopping

    public static func tag(_ tag: MenuCleanup.Tag, _ lang: Lang) -> String {
        switch tag {
        case .orphan(let n): n > 1 ? "orphan ×\(n)" : "orphan"
        case .noClients: t(lang, "0 client", "0 clients")
        case .idle: t(lang, "để không", "idle")
        case .heavy: t(lang, "nặng", "heavy")
        case .broken: t(lang, "lỗi", "failing")
        }
    }

    /// Under something that hog will not offer to stop: where a person who knows better can. A container is on no page of the menu.
    public static func stopYourself(container: String? = nil, isManual: Bool = false, _ lang: Lang) -> MenuPoint {
        let lead = t(lang, "Nếu bạn chắc không cần nữa:", "If you are sure you do not need it:")
        if let container { return MenuPoint(lead, t(lang, "chạy docker stop \(container).", "run docker stop \(container).")) }
        return MenuPoint(lead, isManual ? t(lang, "bấm Xem process, ở đó có cách đóng nó.", "press Show process: that page says how to close it.") : t(lang, "bấm Xem process, rồi Tắt… ở trang đó.", "press Show process, then Stop… on that page."))
    }
    public static func losesNothing(_ lang: Lang) -> String { t(lang, "Tắt: không mất gì.", "Stopping it loses nothing.") }
    public static func losesLead(_ lang: Lang) -> String { t(lang, "Tắt thì mất:", "Stopping it loses:") }
    public static func cannotLead(_ lang: Lang) -> String { t(lang, "Không tắt được:", "Cannot be stopped:") }
    public static func tipLead(_ lang: Lang) -> String { t(lang, "Cách bớt hẳn:", "To stop it for good:") }
    /// What the tag "orphan" means, and what the rules saw of it.
    public static func orphan(_ reason: String?, _ lang: Lang) -> MenuPoint {
        MenuPoint("Orphan process", "· " + (reason.flatMap { $0.isEmpty ? nil : $0.uncapitalizedFirst } ?? t(lang, "process cha đã thoát, không còn ai điều khiển.", "its parent exited; nothing controls it.")))
    }
    public static func smallOrphans(_ n: Int, _ lang: Lang) -> MenuPoint {
        MenuPoint(t(lang, "\(n) orphan process", "\(n) orphan processes"), t(lang, "· process cha đã thoát, không có kết nối mạng, gần như không dùng CPU.", "· their parents exited, they have no network connections and use next to no CPU."))
    }
    public static func smallLoss(_ lang: Lang) -> MenuPoint { MenuPoint(nil, t(lang, "Việc chúng đang làm dở, nếu có, sẽ dừng.", "Whatever they are in the middle of, if anything, stops.")) }
    public static func veryLight(_ lang: Lang) -> String { t(lang, "rất nhẹ", "very light") }
    /// What a family of the catalog is called in a line: a term a developer knows, not a translation of it.
    public static func family(_ family: String?) -> String? {
        ["file-watcher": "file watcher", "dev-server": "dev server", "bundler": "bundler", "language-server": "language server", "build-daemon": "build daemon", "test-runner": "test runner",
         "container": "container", "compiler": "compiler", "ai-session": "Claude session", "package-manager": "package manager", "terminal-multiplexer": "terminal multiplexer"][family ?? ""]
    }
    /// The question before something is stopped that may lose work. `loses`, `keeps`: what its catalog entry says; where it says nothing, what stopping does stands alone.
    public static func stopCleanup(name: String, loses: String?, keeps: String?, effect: [String], _ lang: Lang) -> MenuSheet {
        let vi = lang == .vi
        var points: [MenuPoint] = []
        if let loses {
            points = [MenuPoint(vi ? "Mất:" : "Lost:", loses), MenuPoint(vi ? "Không mất:" : "Kept:", keeps ?? (vi ? "file đã lưu trên ổ đĩa." : "files saved on disk."))] + effect.dropFirst().map { MenuPoint(nil, $0) }
        } else if effect.isEmpty {
            points = [MenuPoint(vi ? "Mất:" : "Lost:", vi ? "việc nó đang làm dở, nếu có." : "whatever it is in the middle of, if anything."), MenuPoint(vi ? "Không mất:" : "Kept:", vi ? "file đã lưu trên ổ đĩa." : "files saved on disk.")]
        } else {
            points = effect.map { MenuPoint(nil, $0) }
        }
        return MenuSheet(title: vi ? "Tắt \(name)?" : "Stop \(name)?", points: points, confirm: vi ? "Tắt" : "Stop")
    }
    /// For what only a person can close: how, and no button that would do it. A command in `steps` (between backticks) gets a line of its own, to be copied.
    public static func closeYourself(name: String, steps: [String] = [], effect: [String], _ lang: Lang) -> MenuSheet {
        var command: String?
        let how = steps.enumerated().map { i, step in
            let parts = step.components(separatedBy: "`")
            if parts.count == 3 { command = parts[1] }
            return MenuPoint(i == 0 ? t(lang, "Cách tắt:", "How:") : nil, parts.count == 3 ? parts[0].trimmingCharacters(in: .whitespaces) : step.replacingOccurrences(of: "`", with: ""))
        }
        // The steps say what starts it again on this machine; the catalog knows only what usually does. What is lost stands first there.
        return MenuSheet(title: t(lang, "Tự đóng \(name)", "Close \(name) yourself"), points: how + (how.isEmpty ? effect : Array(effect.prefix(1))).map { MenuPoint(nil, $0) }, command: command, confirm: "")
    }
    public static func cores(_ used: Double, of cores: Int, _ lang: Lang) -> String { Format.tenths(used, lang) + " / \(cores) " + (lang == .vi || cores == 1 ? "core" : "cores") }

    // MARK: what the menu says after something was done

    /// `gainGb`: what was said before the press that it would give (`MenuCleanup.gainGb`), and not what it held. Next to nothing is not worth a word.
    public static func cleaned(_ name: String, gainGb: Double?, _ lang: Lang) -> String {
        t(lang, "Đã tắt \(name)", "Stopped \(name)") + (gainGb.flatMap { $0 >= 0.1 ? t(lang, " · trả lại chừng \(gb($0, lang)).", " · gave back about \(gb($0, lang)).") : nil } ?? ".")
    }
    public static func cleanedSome(_ done: Int, of all: Int, _ lang: Lang) -> String { t(lang, "Đã tắt \(done) / \(all) process.", "Stopped \(done) of \(processes(all, lang)).") }
    /// Between the look and the press it changed: somebody uses it again, or it is another process by now. `nil`: one of several, and the line does not say which.
    public static func notCleaned(_ name: String?, _ lang: Lang) -> String {
        t(lang, "\(name ?? "Có process") vừa thay đổi, có thể đang được dùng lại, nên hog không tắt.", "\(name ?? "One of them") has just changed and may be in use again, so hog did not stop it.")
    }
    public static func unheard(_ lang: Lang) -> String { t(lang, "Job chưa làm theo yêu cầu vừa bấm. Chờ vài giây rồi thử lại.", "The job has not done what was asked. Try again in a few seconds.") }
    public static func notSent(_ lang: Lang) -> String { t(lang, "Không gửi được yêu cầu tới job này. Thử lại.", "Could not send the request to this job. Try again.") }
    public static func removed(_ title: String, _ lang: Lang) -> String { t(lang, "\(title) không còn trong queue.", "\(title) is no longer in the queue.") }
    public static func gotInFirst(_ title: String, _ lang: Lang) -> String { t(lang, "\(title) vừa vào chạy nên hog không dừng.", "\(title) had just started, so hog did not stop it.") }
    public static func stopped(_ title: String, usedGb: Double?, _ lang: Lang) -> String {
        t(lang, "Đã dừng \(title)", "Stopped \(title)") + (usedGb.map { t(lang, " · trả \(Format.gb($0, lang)).", " · \(Format.gb($0, lang)) back.") } ?? ".")
    }
    public static func isRunning(_ title: String, _ lang: Lang) -> String { t(lang, "\(title) đang chạy.", "\(title) is running.") }
    public static func movedFirst(_ title: String, shortGb: Double?, _ lang: Lang) -> String {
        t(lang, "\(title) lên đầu queue.", "\(title) moved to the front.") + (shortGb.flatMap { $0 > 0 ? t(lang, " Còn thiếu \(gb($0, lang)) RAM.", " Still \(gb($0, lang)) of RAM short.") : nil } ?? "")
    }
    public static func resumed(_ title: String, _ lang: Lang) -> String { t(lang, "\(title) chạy tiếp. Máy có thể khựng vì RAM còn thiếu.", "\(title) resumed. The machine may stall while RAM is short.") }

    public static func holds(_ bytes: Int64, _ lang: Lang) -> String { t(lang, "giữ \(Format.bytes(bytes, lang))", "holding \(Format.bytes(bytes, lang))") }
    /// At the head of "Nên tắt": how many things hog can stop and what they hold, as the line at the top says it, and apart from that what only the person can close: "2 thứ · giữ 1,7 GB RAM · 922 MB bạn
    /// tự đóng". `nil`: there is nothing to speak of. A size that nobody measured is left out.
    public static func holds(_ m: MenuModel, _ lang: Lang) -> String? {
        let n = m.cleanups.stoppable.count
        let parts = [n > 0 ? things(n, lang) : nil, m.reclaimableBytes.map { t(lang, "giữ \(Format.bytes($0, lang)) RAM", "holding \(Format.bytes($0, lang)) of RAM") },
                     m.closableBytes.map { t(lang, "\(Format.bytes($0, lang)) bạn tự đóng", "\(Format.bytes($0, lang)) to close yourself") }].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
    static func things(_ n: Int, _ lang: Lang) -> String { t(lang, "\(n) thứ", "\(n) thing\(n == 1 ? "" : "s")") }
    /// Under its name in "Nên tắt": why it is there, and what tells it from another of its kind. "0 client: không app nào đang dùng", "orphan · design-kit :5173 · chạy 3 giờ". Where hog is not sure, no
    /// connection right now is all that was measured, and that nobody uses it is more than that: a container is only told by its project.
    public static func why(_ c: MenuCleanup, _ lang: Lang) -> String {
        c.tag == .noClients && c.unsure == nil ? c.tagText + t(lang, ": không app nào đang dùng", ": no app uses it") : [c.tagText, c.detail].filter { !$0.isEmpty }.joined(separator: " · ")
    }
    /// The last line of what opens under it: its processes, and in full what `why` may have had no room for. `nil`: neither is known.
    public static func identity(_ c: MenuCleanup) -> String? {
        let parts = [c.pids.isEmpty ? "" : pids(c.pids), c.detail].filter { !$0.isEmpty }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
    /// What stopping it does to "RAM khả dụng". What still lies in RAM does not count there: macOS could compress it, so it is available as it is.
    public static func gain(bytes: Int64, gainGb: Double, _ lang: Lang) -> MenuPoint {
        let vi = lang == .vi, size = Format.bytes(bytes, lang), more = gb(gainGb, lang), stop = vi ? "tắt" : "stopping"
        guard gainGb >= 0.1 else {
            return MenuPoint(vi ? "Giữ \(size)" : "Holds \(size)", vi ? "mà macOS vốn nén lại được khi cần, nên \(stop) nó thì RAM khả dụng gần như không đổi." : "that macOS could compress anyway, so \(stop) it hardly changes RAM available.")
        }
        return MenuPoint(vi ? "Giữ \(size)" : "Holds \(size)", vi ? "tính cả phần đã nén hoặc ở swap. \(stop.capitalizedFirst) nó thì RAM khả dụng thêm chừng \(more)." : "with what is compressed or swapped out. \(stop.capitalizedFirst) it makes about \(more) more available.")
    }
    /// Under a row of several things of a kind.
    public static func severalToStop(_ lang: Lang) -> MenuPoint { MenuPoint(nil, t(lang, "Mỗi cái có nút riêng ở mục Nên tắt.", "Each of them has its own button under Worth stopping.")) }

    // MARK: the line at the top

    public static func nothingToDo(_ lang: Lang) -> String { t(lang, "Không cần làm gì.", "Nothing to do.") }
    public static func scanning(_ lang: Lang) -> MenuStatus { MenuStatus(tone: .working, title: t(lang, "Đang quét máy", "Scanning"), detail: t(lang, "Queue vẫn chạy bình thường.", "The queue goes on as usual.")) }
    public static func belowFloor(availableGb: Double?, floorGb: Double, _ lang: Lang) -> String {
        guard let availableGb else { return t(lang, "macOS báo memory pressure cao.", "macOS reports high memory pressure.") }
        return availableGb < floorGb ? t(lang, "RAM khả dụng \(gb(availableGb, lang)), dưới mức an toàn \(gb(floorGb, lang)).", "\(gb(availableGb, lang)) available, below the \(gb(floorGb, lang)) safety floor.")
            : t(lang, "macOS báo memory pressure cao.", "macOS reports high memory pressure.")
    }

    public static func idle(_ lang: Lang) -> MenuStatus { MenuStatus(tone: .ok, title: t(lang, "Máy rảnh", "Machine is idle"), detail: t(lang, "Không cần làm gì.", "Nothing to do.")) }
    public static func fullCapacity(_ lang: Lang) -> String { t(lang, "Máy chạy hết công suất", "Running at full capacity") }
    public static func jobsRunning(_ lang: Lang) -> String { t(lang, "Máy đang chạy job", "Jobs are running") }
    public static func queueWaitsForRAM(_ lang: Lang) -> String { t(lang, "Queue chờ RAM. Không cần làm gì.", "Queue is waiting for RAM. Nothing to do.") }
    public static func queueWaits(_ lang: Lang) -> String { t(lang, "Queue chờ RAM", "Queue is waiting for RAM") }
    /// The heavy jobs' share is used up, whatever the machine has left. `limit`: `overLimitShort`.
    public static func queueWaitsItsTurn(_ limit: String, _ lang: Lang) -> String { sentence([t(lang, "Queue chờ lượt", "Queue is waiting"), limit]) }
    public static func goesOnByItself(_ lang: Lang) -> String { t(lang, "đủ RAM là tự chạy tiếp", "goes on when RAM allows") }
    public static func diskNearlyFull(_ lang: Lang) -> String { t(lang, "Ổ đĩa sắp đầy", "Disk nearly full") }
    public static func queueWaitsForDisk(_ lang: Lang) -> String { t(lang, "Queue chờ tới khi có thêm chỗ trống.", "The queue waits until there is more free space.") }
    public static func fine(_ lang: Lang) -> String { t(lang, "Máy ổn", "Machine is fine") }
    public static func outOfRAM(_ lang: Lang) -> String { t(lang, "Máy thiếu RAM", "Out of RAM") }
    public static func yourJobWaits(_ lang: Lang) -> String { t(lang, "Job của bạn chờ RAM", "Your job is waiting for RAM") }
    /// What hog could stop, for the line at the top. It says what that is and what it holds, and never that this comes back: less does (`gain`).
    struct ToStop {
        /// "nên tắt Watchman, đang giữ 968 MB RAM": nothing else is said on that line.
        var alone: String
        /// "nên tắt Watchman, giữ 968 MB": next to something else.
        var next: String
        /// "nên tắt Watchman": where there is no room for the amount.
        var name: String
    }
    /// One thing is called by its name; more than one are counted. `nil`: nothing, or not worth a word.
    static func toStop(_ all: [MenuCleanup], _ lang: Lang) -> ToStop? {
        guard let first = all.first, let held = all.heldBytes, held >= MenuAdvice.leastBytes else { return nil }
        let vi = lang == .vi, what = all.count == 1 ? first.title ?? first.name : things(all.count, lang), size = Format.bytes(held, lang)
        return ToStop(alone: vi ? "nên tắt \(what), đang giữ \(size) RAM" : all.count == 1 ? "worth stopping: \(what), \(size) of RAM" : "\(what) worth stopping, \(size) of RAM",
                      next: vi ? "nên tắt \(what), giữ \(size)" : "stop \(what), \(size)", name: vi ? "nên tắt \(what)" : "stop \(what)")
    }
    public static func usesCPU(_ name: String, _ lang: Lang) -> String { t(lang, "\(name) đang ăn CPU", "\(name) is using CPU") }
    public static func pausedByHog(_ n: Int, _ lang: Lang) -> String { t(lang, "hog đang cho \(n) job nghỉ", "hog paused \(jobs(n, lang))") }
    public static func shortAndFix(shortGb: Double, name: String, _ lang: Lang) -> String {
        t(lang, "Thiếu \(gb(shortGb, lang)) RAM · tắt \(name) là đủ.", "\(gb(shortGb, lang)) of RAM short · stopping \(name) is enough.")
    }
    public static func yourJobShort(_ shortGb: Double, _ lang: Lang) -> String { t(lang, "Job của bạn chờ RAM · thiếu \(gb(shortGb, lang)).", "Your job is waiting for RAM · \(gb(shortGb, lang)) short.") }
    public static func yoursWaiting(_ waiting: Int, running: Int, _ lang: Lang) -> String {
        let tail = running > 0 ? t(lang, " · \(running) đang chạy", " · \(running) running") : ""
        return t(lang, "\(waiting) job của bạn đang chờ", "\(waiting) of your jobs waiting") + tail + "."
    }
    public static func yourJobRuns(_ lang: Lang) -> String { t(lang, "Job của bạn đang chạy.", "Your job is running.") }

    /// A sentence that begins a line. hog's own name stays as it is written.
    static func sentence(_ parts: [String]) -> String {
        let line = parts.joined(separator: " · ")
        return (line.hasPrefix("hog ") ? line : line.capitalizedFirst) + "."
    }
}

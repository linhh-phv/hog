import Foundation

extension MenuText {
    /// The question before something is stopped that a gate, or the page of a process, asks about: whose it is, what keeps hog from it or needs a look, why it is suggested, and what
    /// stopping it does. Gates that passed are not listed: there is nothing to decide about them. `confirm` is empty where there is nothing to agree to.
    public static func stop(_ p: StopPlan, _ lang: Lang) -> MenuSheet {
        let isManual = p.action == .manual, isBlocked = p.blocked != nil
        // One point a line, the first of them with the word that says what they are about.
        func points(_ lead: String, _ text: String) -> [MenuPoint] { Format.points(text).enumerated().map { MenuPoint($0 == 0 ? lead : nil, $1) } }
        // "A person has to agree" is what this question is; it is said only when hog has nothing measured to go by.
        let isRoutine = p.reason != nil && p.unmeasured.isEmpty && p.isUnsure != true
        let held = p.gates.filter { $0.result == .block }.map { MenuPoint(t(lang, "Vì sao:", "Why:"), $0.reason) }
        let looks = p.gates.filter { $0.result == .confirm && !($0.gate == "G7" && isRoutine) }.map { MenuPoint(t(lang, "Để ý:", "Note:"), $0.reason) }

        var all = [MenuPoint(t(lang, "Thuộc:", "Part of:"), ([p.ownerLabel ?? t(lang, "không session hay cửa sổ nào", "no session or window")] + (p.identity.pid.map { ["PID \($0)"] } ?? [])).joined(separator: " · "))]
        if isBlocked {
            all += held
        } else {
            if !isManual { all += looks }
            if let reason = p.reason { all += points(t(lang, "hog thấy:", "hog noticed:"), reason) }
            all += points(t(lang, "Nếu dừng:", "If stopped:"), p.effect)
            if p.action == .sigkill { all.append(MenuPoint(t(lang, "Có thể mất:", "May be lost:"), t(lang, "dữ liệu nó chưa kịp lưu.", "whatever it has not saved yet."))) }
            if isManual { all += p.steps.enumerated().map { MenuPoint($0 == 0 ? t(lang, "Cách tắt:", "How:") : nil, $1.replacingOccurrences(of: "`", with: "")) } }
        }

        let isUnsure = p.isUnsure == true || p.gates.contains { $0.result == .confirm && ($0.gate == "G2" || $0.gate == "G4") }
        return switch (isBlocked, p.action) {
        case (true, _): MenuSheet(title: t(lang, "Không dừng được \(p.label)", "hog cannot stop \(p.label)"), points: all, confirm: "")
        case (_, .manual): MenuSheet(title: t(lang, "Cách tắt \(p.label)", "How to stop \(p.label)"), points: all, confirm: "")
        case (_, .sigkill): MenuSheet(title: t(lang, "Buộc tắt \(p.label)?", "Force \(p.label) to stop?"), points: all, confirm: t(lang, "Buộc tắt", "Force stop"))
        default: MenuSheet(title: t(lang, "Dừng \(p.label)?", "Stop \(p.label)?"), points: all, confirm: isUnsure ? t(lang, "Vẫn dừng", "Stop anyway") : t(lang, "Dừng", "Stop"))
        }
    }
}

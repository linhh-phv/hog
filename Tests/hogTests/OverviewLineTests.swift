import Foundation
import Testing
@testable import hog
@testable import HogCore

/// "Nên dọn" in a terminal: what stands behind each line is what the menu offers for it.
@Suite struct OverviewLineTests {
    func line(_ verdict: Verdict, _ strategy: StopStrategy, lang: Lang = .vi) -> String {
        let item = Item(id: "proc:8:1", kind: .process, label: "Tool", pids: [8], footprintBytes: Measured(700 << 20), facts: ["age_s": .int(9000), "orphan": .bool(false)])
        let s = Snapshot(lang: lang, takenAt: Date(), hog: HogInfo(pid: 1, ancestors: [], ancestorsComplete: true, selfFootprintBytes: nil),
                         host: HostInfo(arch: "arm64", ncpu: 8, memTotalBytes: 16 << 30, uptimeS: nil), memory: MemoryInfo(), cpu: CPUInfo(), headline: Headline(level: .ok, text: "", glossaryIds: []),
                         processes: [ProcessRecord(pid: 8, exe: Measured("Tool"), footprintBytes: Measured(700 << 20), itemId: Measured("proc:8:1"))], items: [item],
                         findings: [Finding(itemId: "proc:8:1", verdict: verdict, confidence: .low, rules: ["dormant-large"], reason: "r", evidence: [:], unmeasured: [],
                                            stop: StopAdvice(strategy: strategy, respawns: .never, effect: "e"))])
        let all = Render(lang: lang, noColor: true).overview(Overview.make(s, catalog: Catalog(entries: [])), all: false)
        return all.split(separator: "\n").first { $0.contains("proc:8:1") }.map(String.init) ?? all
    }

    /// An app that is open and has little of it in RAM was listed as something to close.
    @Test func whatHogIsNotSureOfIsNeverSomethingToClose() {
        #expect(line(.watch, .manual).contains("chưa chắc: hog explain proc:8:1") && line(.watch, .signal, lang: .en).contains("not sure: hog explain"), "\(line(.watch, .manual))")
        #expect(line(.mayStop, .manual).contains("cách đóng: hog stop proc:8:1"))
        #expect(line(.mayStop, .signal).hasSuffix("  hog stop proc:8:1"))
    }
}

import Foundation
import Testing
@testable import hog
import HogCore

/// Task orphan-stop-effect: `hog explain` says what stopping costs for this process, not only for its catalog entry.
@Suite struct ExplainTests {
    let catalog = Catalog.load(DataSource(bundledDirectory: DataSource.standard("catalog").bundledDirectory, localDirectory: nil))

    /// `partner`: whether somebody is at the other end of its pipes; `nil` = nobody has looked.
    func explain(orphan: FactValue, partner: Bool? = nil, rules: [String] = [], lang: Lang) -> String {
        let item = Item(id: "proc:8:1", kind: .process, label: "tsserver", catalogId: "tsserver", pids: [8],
                        facts: ["orphan": orphan, "tree.partner": partner.map(FactValue.bool) ?? .null, "tree.sessions": .int(0), "tree.established": .int(0), "queue.job": .bool(false)])
        let s = Snapshot(lang: lang, takenAt: Date(), hog: HogInfo(pid: 1, ancestors: [], ancestorsComplete: true, selfFootprintBytes: nil),
                         host: HostInfo(arch: "arm64", ncpu: 8, memTotalBytes: 16 << 30, uptimeS: nil), memory: MemoryInfo(), cpu: CPUInfo(),
                         headline: Headline(level: .ok, text: "", glossaryIds: []), items: [item],
                         findings: rules.isEmpty ? [] : [Finding(itemId: item.id, verdict: .mayStop, confidence: .high, rules: rules, reason: "r", evidence: [:], unmeasured: [], stop: StopAdvice(strategy: .signal, respawns: .never, effect: ""))])
        return Render(lang: lang, noColor: true).explainItem(item, s, catalog: catalog, plan: nil)
    }

    @Test func orphanSaysNothingStartsItAgain() {
        let en = explain(orphan: .bool(true), partner: false, lang: .en)
        #expect(en.contains("so nothing starts it again") && !en.contains("VS Code starts it again") && !en.contains("Restart TS Server") && !en.contains("Nothing is lost"), "\(en)")
        #expect(explain(orphan: .bool(true), partner: false, lang: .vi).contains("nên không có gì bật lại nó"))
        // That nothing is lost is said only once a rule has come to that; and where somebody uses it, or nobody has looked, that is what is said.
        #expect(explain(orphan: .bool(true), partner: false, rules: ["orphan-quiet"], lang: .en).contains("Nothing is lost: the window or app that started it has closed"))
        #expect(explain(orphan: .bool(true), partner: true, lang: .en).contains("something else is connected to it") && explain(orphan: .bool(true), lang: .en).contains("could not see whether anybody still uses it"))
        // Still under VS Code, or not measured: the catalog's own advice.
        for fact in [FactValue.bool(false), .null] {
            let text = explain(orphan: fact, lang: .en)
            #expect(text.contains("VS Code starts it again") && !text.contains("nothing starts it again"), "\(fact): \(text)")
        }
    }
}

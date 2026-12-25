import Foundation
import Testing
@testable import HogCore

/// The data shipped with hog must load cleanly, in both languages.
@Suite struct BundledDataTests {
    let catalog = Catalog.load(DataSource(bundledDirectory: Bundle.module.resourceURL.flatMap { _ in DataSource.standard("catalog").bundledDirectory }, localDirectory: nil))
    let rules = RuleSet.load(DataSource(bundledDirectory: DataSource.standard("rules").bundledDirectory, localDirectory: nil))
    let explain = Explanations.load(DataSource(bundledDirectory: DataSource.standard("explain").bundledDirectory, localDirectory: nil))

    @Test func catalogLoadsWithoutWarnings() {
        #expect(catalog.warnings.isEmpty, "\(catalog.warnings)")
        #expect(catalog.entries.count == 32)
        #expect(catalog.entries.values.filter { $0.detachedByDesign == true }.map(\.id).sorted() == ["adb-server", "gradle-daemon", "mongod", "mysqld", "postgres", "redis-server", "screen", "tmux-server"])
    }

    /// These are the ones hog offers to stop: a word in somebody's command line must never be enough to be taken for one.
    @Test func whatMayBeOfferedIsKnownByItsProgram() {
        for e in catalog.entries.values where ["language-server", "editor"].contains(e.family) {
            // The editor's own helpers run no file: their program is nobody else's, and what tells them apart are options.
            #expect(e.match.allSatisfy { m in m.vscodeRole != nil || m.exe != nil && (m.scriptContains != nil || e.family == "editor" && m.exe?.hasPrefix("Code Helper") == true && m.argsContains?.hasPrefix("--") != false) }, "\(e.id)")
        }
    }

    @Test func theFileThatAProgramRuns() {
        func script(_ words: String...) -> String? { MatchSubject(argv: ["node"] + words).script }
        #expect(script("/a/b.js", "--c") == "/a/b.js" && script("--max-old-space-size=3072", "--inspect", "/a/b.js", "/c/d.js") == "/a/b.js" && script("--", "-a.js") == "-a.js")
        #expect(script("-r", "/a/hook.js", "--require", "x", "--import", "y", "/a/b.js") == "/a/b.js", "loaded first, and not what it runs")
        for code in [["-e", "run()", "/a/b.js"], ["--eval=run()", "/a/b.js"], ["-p", "1", "/a/b.js"], ["--print", "1"], ["-c", "/a/b.js"], ["-"], ["--version"], []] {
            #expect(MatchSubject(argv: ["node"] + code).script == nil, "\(code)")
        }
        #expect(MatchSubject(argv: nil).script == nil && MatchSubject(args: "node /a/b.js").script == nil && MatchSubject(argv: ["node", "/a/b.js", "-x"]).args == "node /a/b.js -x")
    }

    @Test func servicesEverySessionUsesBelongToNoCommand() {
        #expect(catalog.isShared(MatchSubject(exeName: "watchman")) && catalog.isShared(MatchSubject(exeName: "tmux")) && catalog.isShared(MatchSubject(exeName: "adb", args: "adb -L tcp:5037 fork-server server --reply-fd 4")))
        #expect(!catalog.isShared(MatchSubject(exeName: "java", args: "java -Xmx4g org.gradle.launcher.daemon.bootstrap.GradleDaemon 8.10")), "it does the work of the build that called it")
        #expect(!catalog.isShared(MatchSubject(exeName: "node", args: "node node_modules/vite/bin/vite.js")) && !catalog.isShared(MatchSubject(exeName: "perl")))
    }

    @Test func rulesLoadWithoutWarnings() {
        #expect(rules.warnings.isEmpty, "\(rules.warnings)")
        let ids = Set(rules.rules.map(\.id))
        for id in ["protect-self", "protect-foreign", "protect-busy-owner", "protect-busy-session", "orphan-quiet", "orphan-tool", "orphan-unknown", "orphan-busy", "protect-queue-job",
                   "dormant-large", "claude-session-abandoned", "container-crash-loop", "container-restart-high",
                   "container-no-clients", "watchman-no-subscribers", "launchd-restarts", "duplicate-language-server",
                   "memory-heavy"] {
            #expect(ids.contains(id), "missing rule \(id)")
        }
        #expect(rules.rules.filter { $0.level == .hard }.map(\.id).sorted() == ["protect-foreign", "protect-self"])
    }

    /// Only what was measured: little of it in RAM means that macOS has moved the rest away, not since when; connections are those over the network; and a session is called that in both languages.
    @Test func theWordsSayNoMoreThanWasMeasured() {
        for r in rules.rules {
            for (lang, text) in [(Lang.vi, r.reason.vi ?? ""), (.en, r.reason.en ?? "")] {
                for word in ["lâu rồi", "không ai đụng", "untouched", "không ai kết nối", "nobody is connected"] where r.appliesTo != [.container] { #expect(!text.localizedCaseInsensitiveContains(word), "\(r.id) \(lang): \(word)") }
            }
        }
        let ratio = explain.glossary["resident-ratio"]
        for text in [ratio?.plain, ratio?.howToRead, ratio?.act].compactMap({ $0 }).flatMap({ [$0.vi ?? "", $0.en ?? ""] }) {
            for word in ["đụng tới", "để ý", "untouched", "touched", "unnoticed"] { #expect(!text.contains(word), "\(word): \(text)") }
        }
        for text in rules.rules.map({ $0.reason.vi ?? "" }) + catalog.entries.values.flatMap({ [$0.name.vi, $0.summary.vi, $0.stopEffect.vi, $0.loses?.vi, $0.keeps?.vi].map { $0 ?? "" } }) {
            #expect(!text.localizedCaseInsensitiveContains("phiên"), "\(text)")
        }
    }

    @Test func reasonPlaceholdersAreRealFacts() throws {
        let placeholder = try Regex(#"\{([a-z_.]+)\}"#)
        for r in rules.rules {
            for text in [r.reason.vi, r.reason.en].compactMap({ $0 }) {
                for m in text.matches(of: placeholder) {
                    let name = String(text[m.range].dropFirst().dropLast())
                    #expect(FactNames.all.union(FactNames.derived).contains(name), "rule \(r.id) uses unknown placeholder {\(name)}")
                }
            }
        }
    }

    @Test func explanationsLoadAndHeadlinesReferenceRealGlossary() throws {
        #expect(explain.warnings.isEmpty, "\(explain.warnings)")
        #expect(explain.glossary.count == 31)
        let h = try #require(explain.headlines)
        for t in [h.okClean, h.okSuggest, h.warn, h.critical, h.unknown, h.hot, h.busy] {
            #expect(t.text.missingLanguages.isEmpty)
            for id in t.glossaryIds { #expect(explain.glossary[id] != nil, "headline uses unknown glossary id \(id)") }
        }
    }

    @Test func everyCatalogEntryHasBothLanguages() {
        for e in catalog.entries.values {
            #expect((e.name.missingLanguages + e.summary.missingLanguages + e.stopEffect.missingLanguages).isEmpty, "\(e.id)")
        }
    }

    @Test func realVSCodeHelpersAreRecognized() {
        // Argument shapes measured on a real machine (2026-10-26), with fake paths.
        #expect(catalog.match(MatchSubject(exeName: "Code Helper (Plugin)", argv: ["Code Helper (Plugin)", "--max-old-space-size=3072", "/x/typescript/lib/tsserver.js", "--useNodeIpc"])) == "tsserver")
        #expect(catalog.match(MatchSubject(exeName: "Code Helper (Plugin)", argv: ["Code Helper (Plugin)", "/x/typescript/lib/typingsInstaller.js", "--typesMapLocation", "/x/typesMap.json"])) == "typings-installer")
        #expect(catalog.match(MatchSubject(exeName: "node", argv: ["node", "/x/.vscode/extensions/ms-python.vscode-pylance-2026.1.1/dist/server.bundle.js", "--stdio"])) == "pylance")
        #expect(catalog.match(MatchSubject(exeName: "node", argv: ["node", "node_modules/typescript/lib/tsserver.js"])) == "tsserver" && catalog.match(MatchSubject(exeName: "node", argv: ["node", "/x/typescript/lib/tsserver.js-old/a.js"])) == nil)
        // From a pasted `hog.share/1` (2026-10-27): a Jest worker started by a test run of a Claude session.
        #expect(catalog.match(MatchSubject(exeName: "node", args: "node /x/web-app/node_modules/jest-worker/build/workers/processChild.js")) == "jest-worker")
        #expect(catalog.match(MatchSubject(exeName: "node", args: "node /x/web-app/server.js")) == nil, "not every node program")
        #expect(catalog.match(MatchSubject(exeName: "python3", args: "python3 /x/jest-worker/run.py")) == nil, "node only")
        // From a pasted `hog.share/1` (2026-10-27): an orphaned `pnpm dev` and the Storybook it started.
        #expect(catalog.match(MatchSubject(exeName: "node", args: "node /x/.nvm/versions/node/v22.13.0/bin/pnpm dev")) == "pnpm")
        #expect(catalog.match(MatchSubject(exeName: "node", args: "node /x/web-app/node_modules/.bin/../storybook/dist/bin/dispatcher.js dev -p 6009")) == "storybook-dev")
        #expect(catalog.match(MatchSubject(exeName: "node", args: "node /x/web-app/node_modules/.pnpm/vite@5/node_modules/vite/bin/vite.js")) != "pnpm",
                "a package inside pnpm's store is not pnpm")
        // From a pasted `hog.share/1` (2026-10-27): a type check a Claude session ran.
        #expect(catalog.match(MatchSubject(exeName: "node", args: "node node_modules/.bin/tsc --noEmit -p tsconfig.json")) == "tsc")
        #expect(catalog.match(MatchSubject(exeName: "node", args: "node /x/node_modules/typescript/bin/tsc --watch")) == "tsc")
        #expect(catalog.match(MatchSubject(exeName: "node", args: "node /x/node_modules/typescript/lib/tsserver.js --useNodeIpc")) != "tsc",
                "the language server is not tsc")
        // Word boundaries (QA 2026-10-28): other tools named like these are not them.
        for args in ["node /x/node_modules/.bin/tsc-alias -p tsconfig.json", "node /x/node_modules/.bin/tsc-watch --onSuccess x",
                     "node /x/mybin/tscheck.js run"] {
            #expect(catalog.match(MatchSubject(exeName: "node", args: args)) != "tsc", "\(args)")
        }
        for args in ["node /x/bin/pnpmfile.js x", "node /x/bin/pnpm-x.js y"] {
            #expect(catalog.match(MatchSubject(exeName: "node", args: args)) != "pnpm", "\(args)")
        }
        #expect(catalog.match(MatchSubject(exeName: "node", args: "node /x/corepack/pnpm/bin/pnpm.cjs dev")) == "pnpm")
        // The bare command has no space after it (review + QA round 2): still matched.
        #expect(catalog.match(MatchSubject(exeName: "node", args: "node /x/node_modules/typescript/bin/tsc")) == "tsc")
        #expect(catalog.match(MatchSubject(exeName: "node", args: "node /x/node_modules/.bin/tsc")) == "tsc")
        #expect(catalog.match(MatchSubject(exeName: "node", args: "node /x/bin/pnpm")) == "pnpm")
        #expect(catalog.match(MatchSubject(exeName: "node", args: "node /x/pnpm/bin/pnpm.cjs")) == "pnpm")
        // jest-worker does not start a stopped worker again (its source, read in review): "never", unverified.
        #expect(catalog.entries["jest-worker"]?.respawns == .never && catalog.entries["jest-worker"]?.provenance.verified == false)
        #expect(catalog.match(MatchSubject(exeName: "node", args: "node /x/storybook/dist/bin/dispatcher.js build -o out")) != "storybook-dev",
                "a Storybook build is not the dev server")
        #expect(catalog.match(MatchSubject(exeName: "Code Helper (Plugin)", args: "Code Helper (Plugin) --type=utility --utility-sub-type=node.mojom.NodeService --inspect-port=0")) == "vscode-extension-host")
        #expect(catalog.match(MatchSubject(exeName: "Code Helper", args: "Code Helper --type=utility --utility-sub-type=node.mojom.NodeService", vscodeRole: "file-watcher")) == "vscode-file-watcher")
        #expect(catalog.match(MatchSubject(exeName: "Code Helper", args: "Code Helper --type=gpu-process")) == "vscode-gpu")
        #expect(catalog.match(MatchSubject(exeName: "claude", exePath: "/Users/me/.vscode/extensions/anthropic.claude-code-2.1.300-darwin-arm64/resources/native-binary/claude")) == "claude-code-session")
        #expect(catalog.match(MatchSubject(exeName: "2.1.300", exePath: "/Users/me/.local/share/claude/versions/2.1.300")) == "claude-code-session", "installed by itself, its program is called like its version")
        #expect(catalog.match(MatchSubject(exeName: "watchman", exePath: "/opt/homebrew/bin/watchman")) == "watchman")
        #expect(catalog.match(MatchSubject(containerImage: "mongo:7")) == "docker-container")
        #expect(catalog.match(MatchSubject(exeName: "node", args: "node server.js")) == nil)
    }

    @Test func reactNativeBundleIsNotTakenByMetro() {
        // Measured 2026-10-27; `metro` also matches as soon as the path or a flag says "metro".
        let args = "node node_modules/react-native/cli.js webpack-bundle --platform ios --dev false --entry-file index.js"
        #expect(catalog.match(MatchSubject(exeName: "node", args: args)) == "react-native-bundle")
        #expect(catalog.match(MatchSubject(exeName: "node", args: args + " --config metro.config.js")) == "react-native-bundle")
        #expect(catalog.match(MatchSubject(exeName: "node", args: "node node_modules/.bin/react-native start")) == "metro")
    }
}

@Suite struct ProtectForeignTests {
    let rules = RuleSet.load(DataSource(bundledDirectory: DataSource.standard("rules").bundledDirectory, localDirectory: nil)).rules

    func level(_ facts: [String: FactValue]) -> ProtectionLevel? {
        var f: [String: FactValue] = ["own": .bool(true), "exe.macos": .bool(false), "exe.system": .bool(false),
                                      "exe.name": .string("x"), "launchd.label": .null, "launchd.job": .bool(false),
                                      "self.ancestor": .bool(false), "self.window": .bool(false),
                                      "owner.kind": .string("none"), "owner.busy": .bool(false), "queue.job": .bool(false)]
        for (k, v) in facts { f[k] = v }
        return RuleEngine.run(rules, kind: .process, facts: f).protection?.level
    }

    @Test func usersOwnCommandsFromUsrBinAreNotHardProtected() {
        // e.g. a forgotten `ssh -N -L` tunnel or `/bin/sleep` started from a shell
        #expect(level(["exe.system": .bool(true), "exe.name": .string("ssh")]) == nil)
        #expect(level(["queue.job": .bool(true)]) == .soft && level(["queue.job": .null]) == .soft, "part of a job, or nobody knows: ask first")
    }

    @Test func macOSItselfAndLaunchdManagedSystemToolsAreProtected() {
        #expect(level(["exe.macos": .bool(true), "exe.name": .string("Dock")]) == .hard)
        #expect(level(["exe.system": .bool(true), "launchd.job": .bool(true), "launchd.label": .string("com.apple.cfprefsd.xpc.agent")]) == .hard)
        #expect(level(["exe.system": .bool(true), "launchd.job": .null]) == .hard, "launchd sensor failed → unknown → protect")
        #expect(level(["self.window": .bool(true)]) == .hard, "the VS Code window running hog")
        #expect(level(["own": .bool(false)]) == .hard)
        #expect(level(["own": .null]) == .hard, "unknown owner → protect")
    }
}

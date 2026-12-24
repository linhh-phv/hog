import Foundation
import Testing
@testable import HogCore

/// The heavy command scanner. The two lists come from another tool that shares the queue and was tuned on thousands of real lines.
@Suite struct HeavyScanTests {
    static let tools = HeavyTools.load(DataSource(bundledDirectory: DataSource.standard("queue").bundledDirectory, localDirectory: nil))

    func scan(files: [String: String] = [:]) -> HeavyScan {
        HeavyScan(tools: Self.tools, home: "/Users/me") { files[$0] }
    }

    func hits(_ c: String, cwd: String = "/nowhere", files: [String: String] = [:]) -> [HeavyHit] { scan(files: files).hits(in: c, cwd: cwd) }

    static let heavy: [String] = [
        "yarn jest src/ui", "cd x && nice -n 15 node_modules/.bin/jest --maxWorkers=2 a b", "(cd x && corepack yarn lint) 2>&1 | tail", "npm t", "pnpm -C app run build", "npx tsc --noEmit",
        "node node_modules/typescript/bin/tsc -p .", "yarn workspace app test", "yarn eslint .", "yarn eslint src/ui", "swift test --filter X", "xcrun swift build -c release", "xcodebuild -scheme A build",
        "./gradlew assembleRelease", "go test ./...", "make -C repo fn-test", "for i in 1 2; do make backup-fuzz N=1; done", "deno test -A", "deno run -A missing.ts", "deno run -A $LA",
        "perl -e 'alarm shift; exec @ARGV' 600 yarn jest", "timeout 600 yarn test", "sleep 1 & yarn test", "bash -lc 'cd x; yarn check'", "x=$(yarn test 2>&1)", "node --max-old-space-size=8192 x.js",
        "eas build --local -p ios", "yarn expo export", "python3 - <<'E'\nimport torch\nE", "python3 -m pytest", "./box heavy --list && yarn test",
        // The shape that helped to bring a machine down: a script written by a here-document, file names as arguments, in the background.
        "Q=/tmp/qa-x; mkdir -p $Q/kb; cat > $Q/kb/run.sh <<'E'\n#!/bin/bash\ncd /tmp/qa-x/kb && exec nice -n 15 deno run -A --cached-only \"$@\"\nE\nchmod +x $Q/kb/run.sh; nohup $Q/kb/run.sh 19-tests.ts > $Q/log 2>&1 &",
        "cat > /tmp/missing/a.ts <<'E'\nimport { mo } from \"./b.ts\";\nE\ncat > /tmp/missing/b.ts <<'E'\nimport { PGlite } from \"npm:@electric-sql/pglite@0.3\";\nE\ncd /tmp/missing && deno run -A a.ts",
    ]

    static let light: [String] = [
        "git commit -m \"run yarn test\"", "grep -rn \"yarn test\" docs", "echo \"swift test\"", "yarn eslint src/a.ts src/b.tsx --max-warnings 0", "node_modules/.bin/eslint --max-warnings 0 $F",
        "F=($(git diff --name-only)); npx eslint $F", "npm ci", "yarn install", "yarn prettier --check .", "make status", "swift --version", "xcodebuild -version", "jest --version", "./box check",
        "bash -n scripts/run-tests.sh", "node tmp/eslint.mjs", "python3 - <<'E'\nimport json\nE", "cat > /tmp/missing/c.ts <<'E'\nconsole.log(1)\nE\ndeno run /tmp/missing/c.ts", "deno check a.ts", "deno fmt",
        "cat <<'E'\nyarn test\nE", "./box heavy --ram 2 -- yarn test", "H=/h; $H/box heavy --ram 2 'cd x && yarn test | tail'", "cd x && nice -n 5 ../box heavy yarn check", "node tools/cli.mjs heavy yarn check",
        "hog run --ram 2 -- yarn test", "/opt/x/hog run 'cd x && yarn test | tail'", "hog queue", "hog enter --for $$ --ram 2",
    ]

    @Test(arguments: heavy) func finds(_ c: String) { #expect(!hits(c).isEmpty, "\(c)") }
    @Test(arguments: light) func letsPass(_ c: String) { #expect(hits(c).isEmpty, "\(c): \(hits(c))") }

    /// Little memory, but minutes of several cores: in line, so that others see it.
    @Test(arguments: ["find / -name x 2>/dev/null", "find ~ -type f -name '*.p8' | head", "cd /tmp && find \"$HOME\" -iname '*x*'", "grep -rln token / --include=*.json", "rg foo ~ | wc -l", "du -sh ~ 2>/dev/null"])
    func aSearchOfTheWholeDiskCounts(_ c: String) { #expect(hits(c).first?.family == "whole-disk-search", "\(c): \(hits(c))") }

    @Test(arguments: ["find . -name x", "find ~ -maxdepth 2 -name x", "find ~/code/web-app -name x", "find . -path / -prune", "grep -rn / src", "grep -rn foo src", "grep foo /etc/hosts", "rg foo", "du -sh node_modules", "ls ~"])
    func aSearchOfOneFolderDoesNot(_ c: String) { #expect(hits(c).isEmpty, "\(c): \(hits(c))") }

    /// `(cd tools && node --run check)`: a runner of package scripts hog does not count, like the other tool.
    @Test func nodeRunIsNotCounted() { #expect(hits("(cd tools && node --run check)").isEmpty) }

    @Test func readsTheScriptThatIsCalled() {
        let files = [
            "/w/heavy.sh": "#!/bin/bash\nset -e\nT=$1\ncd \"$T\"\nyarn jest --silent\n",
            "/w/call.sh": "#!/bin/bash\nbash ./heavy.sh x\n",
            "/w/self.sh": "[ -n \"${IN:-}\" ] || exec ./box heavy --ram 3 -- bash \"$0\" \"$@\"\nyarn jest\n",
            "/w/self-hog.sh": "[ -n \"${IN:-}\" ] || exec hog run --ram 3 -- bash \"$0\" \"$@\"\nyarn jest\n",
            "/w/lock.sh": "lockf -k /tmp/x.lock \"$@\"\n",
            "/w/wrap.sh": "H=\"$(cd \"$(dirname \"$0\")\" && pwd)/box\"\nexec \"$H\" heavy --ram 4 -- \"$@\"\n",
            "/w/vars.sh": "export K=\"$T/missing\"\n",
        ]
        let direct = hits("bash heavy.sh x", cwd: "/w", files: files)
        #expect(direct.first?.what.hasPrefix("jest") == true && direct.first?.script == "heavy.sh" && direct.first?.family == "jest", "\(direct)")
        #expect(hits("./call.sh", cwd: "/w", files: files).first?.script == "call.sh")
        for c in ["./self.sh", "./self-hog.sh", "./wrap.sh yarn test"] { #expect(hits(c, cwd: "/w", files: files).isEmpty, "\(c)") }
        #expect(hits("./lock.sh yarn test", cwd: "/w", files: files).first?.what == "yarn test", "a lock of one project is not the queue")
        #expect(hits("T=/t; . ./vars.sh; deno run $K/a.ts", cwd: "/w", files: files).first?.what == "deno run a.ts")
    }

    @Test func everyCheckLooksAtTheRealCommandInside() {
        #expect(HeavyScan.queued(["hog", "run", "--ram", "2", "--", "git", "commit", "-m", "a'b c"]) == #"git commit -m 'a'\''b c'"#)
        #expect(HeavyScan.queued(["./box", "heavy", "--ram=2", "yarn", "test"]) == "yarn test")
        #expect(HeavyScan.queued(["./box", "heavy", "--list"]) == "" && HeavyScan.queued(["hog", "queue", "cancel", "12"]) == "")
        #expect(HeavyScan.queued(["./box", "check"]) == nil && HeavyScan.queued(["hog", "--json"]) == nil && HeavyScan.queued([]) == nil)
    }

    @Test func thingsThatStayAreNotCommandsToQueue() {
        for (c, family) in [("xcrun simctl boot ABC", "ios-simulator"), ("open -a Simulator", "ios-simulator"), ("emulator -avd Pixel", "android-emulator"), ("supabase start", "supabase-local"), ("docker compose up -d", "containers")] {
            let h = hits(c)
            #expect(h.count == 1 && h[0].stays && h[0].family == family, "\(c): \(h)")
        }
        for c in ["xcrun simctl list", "open report.html", "docker ps", "supabase status"] { #expect(hits(c).isEmpty, "\(c)") }
    }

    @Test func theReasonForBeingLightIsCarried() {
        #expect(hits(#"HOG_LIGHT="runs in the cloud" make test"#).first?.light == "runs in the cloud")
        #expect(hits(#"OTHER_LIGHT="runs in the cloud" make test"#).first?.light == "runs in the cloud", "another tool's word for it")
        #expect(hits("HOG_LIGHT=ok make test").first?.light == nil, "a reason is a sentence")
    }

    @Test func familyOfAScriptName() {
        for (name, family) in [("test:unit", "jest"), ("lint", "eslint"), ("typecheck", "typescript"), ("build_ios", "web-build"), ("fn-test", "jest"), ("backup-fuzz", "script")] {
            #expect(Self.tools.family(ofScript: name) == family, "\(name)")
        }
        for name in ["start", "latest", "testing", "contest", ""] { #expect(Self.tools.family(ofScript: name) == nil, "\(name)") }
    }

    /// Odd input must never trap or hang: whatever a session types goes through here.
    @Test func neverTrapsOnOddInput() {
        let odd = ["", " ", "&", "&&", "'", "\"", "\\", "$(", "`", "$(yarn test", "))))((((", "cat <<E", "cat <<E\nx", "bash -c", "bash", "perl 5", "node", "python3 -m", "deno", "$@", "$*", "${", "\u{0}yarn test", "xargs", "nice -n",
                   "timeout", "yarn", "npx", "npx -p", "make -C", ">", "> ", "cd", ". ", "source", "eval", "hog", "hog run", "x heavy", String(repeating: "(", count: 3000), String(repeating: "a ) ", count: 2000)]
        for c in odd { _ = hits(c); _ = KillRules.check(c) }
        #expect(!hits("yarn test '").isEmpty)
    }

    @Test func aScriptThatCallsItselfEnds() { #expect(hits("./a.sh", cwd: "/w", files: ["/w/a.sh": "./a.sh; ./a.sh; yarn test"]).first?.what == "yarn test") }

    @Test func quotingAndWords() {
        #expect(ShellText.segments(#"echo 'a'\''b;c'; ls"#).count == 2)
        #expect(ShellText.words("yarn jest \\\n  --silent") == ["yarn", "jest", "--silent"])
        #expect(ShellText.words(#"a "b c" '' "d\"e""#) == ["a", "b c", "", #"d"e"#])
        for s in ["plain", "with space", "it's", "", "a\nb", "$x", "é"] { #expect(ShellText.words(ShellText.quote(s)) == [s], "\(s)") }
        #expect(ShellText.resolve("/a/b", "../c/./d", home: "/h") == "/a/c/d" && ShellText.resolve("/a", "~/x", home: "/h") == "/h/x" && ShellText.resolve("/a", "../../..", home: "/h") == "/")
    }

    @Test func everyBundledFamilyIsValid() {
        #expect(Self.tools.warnings.isEmpty, "\(Self.tools.warnings)")
        #expect(Self.tools.families.count >= 20)
        for (id, f) in Self.tools.families {
            #expect(f.id == id && f.ramGb < 13, "\(id): more than a 16 GB machine ever gives out")
            #expect(f.stays != true || f.what?.missingLanguages.isEmpty == true, "\(id) needs a name in both languages")
        }
    }

    @Test func aLocalFileReplacesOrAddsAFamily() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("hog-queue-data-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        try Data(#"{"id":"mytool","ram_gb":7,"programs":[{"name":"mytool","first":["crunch"]}]}"#.utf8).write(to: dir.appendingPathComponent("mytool.json"))
        try Data(#"{"id":"bad","ram_gb":2,"command":"rm"}"#.utf8).write(to: dir.appendingPathComponent("bad.json"))
        let tools = HeavyTools.load(DataSource(bundledDirectory: DataSource.standard("queue").bundledDirectory, localDirectory: dir))
        #expect(tools.ramGb("mytool", or: 1) == 7 && tools.warnings.count == 1)
        let s = HeavyScan(tools: tools, home: "/h") { _ in nil }
        #expect(s.hits(in: "mytool crunch x", cwd: "/").count == 1 && s.hits(in: "mytool list", cwd: "/").isEmpty)
    }
}

/// Commands that stop too much.
@Suite struct KillRulesTests {
    @Test(arguments: [
        // The very line that closed an editor.
        "cd x && for p in $(pgrep -f 'tn1.sh main'); do pkill -P $p 2>/dev/null; kill $p 2>/dev/null; done; sleep 1; pkill -f 'queue.sh nice -n 5 swift test.*' -u $(id -u) 2>/dev/null",
        "pkill -f a-b-c -9", "pkill -f node", "/usr/bin/pkill -9 node", "killall -9 Code", "killall \"Google Chrome\"", "if true; then sudo pkill -f claude; fi",
        "kill $(pgrep -f 'my-work' -u 501)", "pgrep -f node | xargs kill",
        "kill -9 -1", "kill -- -1", "kill -TERM -1", "sudo reboot", "shutdown -h now", "osascript -e 'quit app \"Code\"'", "osascript -e 'tell application \"Safari\" to quit'",
        "osascript -e 'tell app \"System Events\" to shut down'", "killall HogBar", "pkill hog", "launchctl bootout gui/501/io.example.hog.daemon", "bash -c 'pkill -f node'", "hog run -- pkill -f node", "./box heavy -- killall Code",
    ]) func refused(_ c: String) { #expect(!KillRules.check(c).isEmpty, "\(c)") }

    @Test(arguments: [
        "pkill -u \"$(id -u)\" -f 'tmp/work/x.sh' 2>/dev/null", "pkill -P $pid", "kill \"$pid\"", "pgrep -fl 'pattern' -u 501", "for p in $(pgrep -f 'tmp/work/do.sh'); do kill $p; done",
        "grep -rn \"pkill -f node\" docs", "git commit -m \"docs: never pkill -f node -9\"", "cat <<'EOF'\npkill -f node\nEOF",
        "kill 123", "kill -9 123 456", "kill -1 123", "kill -0 123", "kill -l", "xcrun simctl shutdown X", "osascript -e 'display notification \"x\"'", "launchctl list", "./box heavy --cancel 123", "hog queue cancel 123",
        "echo shutdown", "git log --grep reboot",
    ]) func allowed(_ c: String) { #expect(KillRules.check(c).isEmpty, "\(c): \(KillRules.check(c))") }

    @Test func saysWhyAndWhatToDo() {
        #expect(KillRules.check("pkill -f a-b-c -9") == [.lateFlag("pkill", "a-b-c", "-9")])
        #expect(KillRules.check("pkill -f a-b-c -9").first?.text(.en).contains("one more pattern") == true)
        #expect(KillRules.check("killall Code").first?.text(.vi).contains("mẫu quá rộng") == true)
        #expect(KillRules.hint(.vi).contains("TRƯỚC mẫu") && KillRules.hint(.en).contains("BEFORE"))
    }
}

/// Compares this scanner with another tool's answers on real lines, which stay out of the repository. Off unless both are set:
/// `HOG_SCAN_IN` (JSON lines with `id`, `command`, `cwd`) and `HOG_SCAN_OUT`.
@Suite struct ScanComparison {
    static let input = ProcessInfo.processInfo.environment["HOG_SCAN_IN"], output = ProcessInfo.processInfo.environment["HOG_SCAN_OUT"]

    @Test(.enabled(if: input != nil && output != nil)) func answersForAFile() throws {
        struct Line: Decodable { var id: String; var command: String; var cwd: String }
        struct Answer: Encodable { var id: String; var heavy: [String]; var stays: Int; var kills: Int; var ms: Double }
        let scan = HeavyScan(tools: HeavyScanTests.tools), encoder = JSONEncoder()
        var out = Data()
        for l in try String(contentsOfFile: #require(Self.input), encoding: .utf8).split(separator: "\n") {
            guard let line = try? JSONDecoder().decode(Line.self, from: Data(l.utf8)) else { continue }
            let start = DispatchTime.now().uptimeNanoseconds
            let hits = scan.hits(in: line.command, cwd: line.cwd), kills = KillRules.check(line.command)
            let ms = Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6
            out += try encoder.encode(Answer(id: line.id, heavy: hits.filter { !$0.stays }.map(\.what), stays: hits.count { $0.stays }, kills: kills.count, ms: ms)) + Data("\n".utf8)
        }
        try out.write(to: URL(fileURLWithPath: #require(Self.output)))
    }
}

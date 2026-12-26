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
        "bash -euo pipefail <<'E'\nyarn test\nE", "bash -euo pipefail -c 'yarn test'", "zsh -o errexit -c 'yarn test'", "bash -ce 'yarn test'", "bash -cx 'yarn test'", "bash -ceo pipefail 'yarn test'", "bash -c -e 'yarn test'", "bash --norc -lc 'yarn test'", "bash -s -- -n 5 <<'E'\nyarn jest\nE", "bash -s -- a <<'E'\nyarn test\nE", "bash /dev/stdin a <<'E'\nyarn test\nE",
        "t() { yarn jest \"$@\"; }; hog run --ram 3 -- bash <<'E'\nt a\nE\nt a", "run() { \"$@\"; }; hog run -- bash <<'E'\nrun() { echo; }\nE\nrun yarn jest",
        // The shape that helped to bring a machine down: a script written by a here-document, file names as arguments, in the background.
        "Q=/tmp/qa-x; mkdir -p $Q/kb; cat > $Q/kb/run.sh <<'E'\n#!/bin/bash\ncd /tmp/qa-x/kb && exec nice -n 15 deno run -A --cached-only \"$@\"\nE\nchmod +x $Q/kb/run.sh; nohup $Q/kb/run.sh 19-tests.ts > $Q/log 2>&1 &",
        "cat > /tmp/missing/a.ts <<'E'\nimport { mo } from \"./b.ts\";\nE\ncat > /tmp/missing/b.ts <<'E'\nimport { PGlite } from \"npm:@electric-sql/pglite@0.3\";\nE\ncd /tmp/missing && deno run -A a.ts",
    ]

    static let light: [String] = [
        "git commit -m \"run yarn test\"", "grep -rn \"yarn test\" docs", "echo \"swift test\"", "yarn eslint src/a.ts src/b.tsx --max-warnings 0", "node_modules/.bin/eslint --max-warnings 0 $F",
        "F=($(git diff --name-only)); npx eslint $F", "npm ci", "yarn install", "yarn prettier --check .", "make status", "swift --version", "xcodebuild -version", "jest --version", "./box check",
        "bash -n scripts/run-tests.sh", "node tmp/eslint.mjs", "python3 - <<'E'\nimport json\nE", "cat > /tmp/missing/c.ts <<'E'\nconsole.log(1)\nE\ndeno run /tmp/missing/c.ts", "deno check a.ts", "deno fmt",
        "cat <<'E'\nyarn test\nE", "./box heavy --ram 2 -- yarn test", "H=/h; $H/box heavy --ram 2 'cd x && yarn test | tail'", "cd x && nice -n 5 ../box heavy yarn check", "node tools/cli.mjs heavy yarn check",
        "hog run --ram 2 -- yarn test", "hog run --project web-app --asked 'run it now' --when-away yarn test", "/opt/x/hog run 'cd x && yarn test | tail'", "hog queue", "hog enter --for $$ --ram 2", "hog run --ram 2 -- bash <<'E'\nyarn test\nE", "bash -n <<'E'\nyarn test\nE", "bash -euo pipefail scripts/none.sh", "hog run --ram 2 -- bash -euo pipefail <<'E'\nyarn test\nE", "t() { yarn jest; }; hog run --ram 3 -- bash <<'E'\nt\nE",
    ]

    @Test(arguments: heavy) func finds(_ c: String) { #expect(!hits(c).isEmpty, "\(c)") }
    @Test(arguments: light) func letsPass(_ c: String) { #expect(hits(c).isEmpty, "\(c): \(hits(c))") }

    /// Named one by one they are read. A folder, a pattern and a word that may be either are not, and what cannot be read is taken for heavy.
    @Test func testFilesForDenoAreReadLikeItsScripts() {
        let files = ["/w/a_test.ts": "import { sum } from './sum.ts'\n", "/w/sum.ts": "export const sum = 1\n", "/w/db_test.ts": "import { open } from './db.ts'\n", "/w/db.ts": "import { PGlite } from 'npm:@electric-sql/pglite@0.3'\n"]
        func family(_ c: String) -> String? { hits(c, cwd: "/w", files: files).first.map { "\($0.family):\($0.extent?.rawValue ?? "")" } }
        for c in ["deno test a_test.ts", "deno test -A --no-check --config deno.json a_test.ts sum.ts", "deno test --filter sum --allow-read=../x a_test.ts -- --only x", "deno bench a_test.ts"] { #expect(family(c) == nil, "\(c): \(family(c) ?? "")") }
        for c in ["deno test db_test.ts", "deno test -A a_test.ts db_test.ts"] { #expect(family(c) == "js-in-memory:files", "\(c): \(family(c) ?? "light")") }
        for c in ["deno test missing_test.ts", "deno test a_test.ts missing_test.ts", "deno test tests a_test.ts", "deno test *_test.ts", "deno test $DIR/a_test.ts", "deno test --whatever tests a_test.ts", "deno test --watch a_test.ts"] { #expect(family(c) == "deno:files", "\(c): \(family(c) ?? "light")") }
        for c in ["deno test", "deno test -A", "deno test tests", "deno test --config deno.json ../tests"] { #expect(family(c) == "deno:all", "\(c): \(family(c) ?? "light")") }
    }

    /// Little memory, but minutes of several cores: in line, so that others see it.
    @Test(arguments: ["find / -name x 2>/dev/null", "find ~ -type f -name '*.p8' | head", "cd /tmp && find \"$HOME\" -iname '*x*'", "grep -rln token / --include=*.json", "rg foo ~ | wc -l", "du -sh ~ 2>/dev/null"])
    func aSearchOfTheWholeDiskCounts(_ c: String) { #expect(hits(c).first?.family == "whole-disk-search", "\(c): \(hits(c))") }

    @Test(arguments: ["find . -name x", "find ~ -maxdepth 2 -name x", "find ~/code/web-app -name x", "find . -path / -prune", "grep -rn / src", "grep -rn foo src", "grep foo /etc/hosts", "rg foo", "du -sh node_modules", "ls ~"])
    func aSearchOfOneFolderDoesNot(_ c: String) { #expect(hits(c).isEmpty, "\(c): \(hits(c))") }

    /// What an independent look at the gate found it blind to, as it was typed there.
    static let onceMissed: [String] = [
        #"cat > package.json <<'E'\#n{"scripts":{"ci":"tsc && jest","check":"tsc","dev":"next dev","x":"jest"}}\#nE\#nnpm run ci"#,
        #"cat > package.json <<'E'\#n{"scripts":{"ci":"tsc && jest","check":"tsc","dev":"next dev","x":"jest"}}\#nE\#nyarn ci"#,
        #"cat > package.json <<'E'\#n{"scripts":{"ci":"tsc && jest","check":"tsc","dev":"next dev","x":"jest"}}\#nE\#nyarn run ci"#,
        #"cat > package.json <<'E'\#n{"scripts":{"ci":"tsc && jest","check":"tsc","dev":"next dev","x":"jest"}}\#nE\#npnpm run ci"#,
        #"cat > package.json <<'E'\#n{"scripts":{"ci":"tsc && jest","check":"tsc","dev":"next dev","x":"jest"}}\#nE\#nbun run ci"#,
        #"cat > package.json <<'E'\#n{"scripts":{"ci":"tsc && jest","check":"tsc","dev":"next dev","x":"jest"}}\#nE\#nnode --run ci"#,
        #"mkdir -p app; cat > app/package.json <<'E'\#n{"scripts":{"ci":"tsc && jest"}}\#nE\#ncd app && npm run ci"#, "(cd tools && node --run check)", "node --run test",
        "node --test", "node --test test/", "yarn node node_modules/.bin/jest", "NODE_OPTIONS=--max-old-space-size=8192 node x.js",
        "NODE_OPTIONS='--max-old-space-size=8192' yarn foo", "export NODE_OPTIONS=--max-old-space-size=8192; node x.js", "env NODE_OPTIONS=--max-old-space-size=8192 node x.js",
        #"cat > run-all <<'E'\#n#!/bin/bash\#nyarn jest\#nE\#nchmod +x run-all; ./run-all"#,
        #"cat > run.sh <<'EOF'\#n#!/bin/bash\#n# don't edit\#nyarn jest\#nEOF\#nbash run.sh"#, "poetry run pytest", "pipenv run pytest -v", "pytest -v", "cargo +nightly build",
        "flutter build ios", "flutter test", "pod install", "bundle exec pod install", "npx nx test app", #"find . -name package.json -execdir yarn test \;"#,
        "diff <(yarn test) old.txt", "case x in x) yarn test;; esac", "yarn test&", "sleep 1&yarn test", "yarn test 2>&1&", "/usr/bin/time -l yarn test",
        #"# Let's run the checks\#ncd app\#nyarn test"#, #"cd app\#n# don't stop on errors\#nyarn tsc --noEmit\#nyarn jest\#necho done"#,
        #"echo a\#n# don't\#nxcodebuild -scheme X build"#, #"rm -f x # say "hi\#nyarn jest"#, "echo a#b'c'; yarn jest", "echo ${#x} ${x#y}; yarn jest",
        #"echo "ran `yarn test`""#, #"git commit -m "fix $(yarn test)""#, #"cat > x.md <<EOF\#n`yarn test`\#nEOF"#, #"cat > x.md <<'END-1'\#ntext\#nEND-1\#nyarn test"#,
        #"cat <<A <<B\#nx\#nA\#ny\#nB\#nyarn test"#, #"echo $((1 << 3))\#nyarn test"#, "docker exec app yarn build", "docker compose exec web npm run build",
        "x() { yarn test; }; x", "run() { yarn \"$@\"; }; run test", "for t in type-check lint; do yarn $t; done", "echo 'yarn test' | bash", "bash <(echo 'yarn test')", "bash <<< 'yarn test'", "cmd=(yarn test); \"${cmd[@]}\"",
        "ls src |\n  xargs -I{} yarn test {}", "trap 'yarn test' EXIT", "RUN='nice -n 15 yarn'; $RUN test", "yarn --cwd app lint", "if ! (cd x && yarn test); then echo no; fi", "yarn test |& tail", "vitest run src/a.test.ts", "echo x | xargs -I{} yarn test {}",
    ]

    /// Names of heavy tools where nothing runs.
    static let onceTakenForHeavy: [String] = [
        "git commit -m 'fix `yarn test`'", "gh pr create --title x --body 'Ran `yarn lint`.'", "rg -n '`yarn jest`' docs", "git commit -m 'see $(yarn test)'",
        #"echo "\`yarn test\`""#, #"echo "\$(yarn test)""#, "# yarn test", "ls # then yarn test", #"cat > x.md <<\EOF\#nyarn test\#nEOF"#,
        #"cat > x.md <<'END-OF-FILE'\#nyarn test\#nEND-OF-FILE"#, #"cat > x.md <<"A.md"\#nyarn test\#nA.md"#, #"cat <<A <<B\#nyarn test\#nA\#nyarn jest\#nB"#,
        #"cat <<-EOF\#n\#tyarn test\#n\#tEOF"#, #"cat > package.json <<'E'\#n{"scripts":{"ci":"tsc && jest","check":"tsc","dev":"next dev","x":"jest"}}\#nE\#nnpm ci"#,
        #"cat > package.json <<'E'\#n{"scripts":{"ci":"tsc && jest","check":"tsc","dev":"next dev","x":"jest"}}\#nE\#nnpm run dev"#,
        #"cat > package.json <<'E'\#n{"scripts":{"ci":"tsc && jest","check":"tsc","dev":"next dev","x":"jest"}}\#nE\#nnpm install"#, "node --run dev",
        "node --test test/a.test.mjs", "node x.js", "NODE_OPTIONS=--enable-source-maps node x.js", "NODE_OPTIONS=--max-old-space-size=2048 node x.js", "command -v jest",
        "cargo +nightly fmt", "flutter doctor", "pod --version", "npx nx graph", "case x in jest|tsc) echo y;; esac", "find . -name jest -exec ls {} +",
        #"curl "http://localhost:3000/?a=1&b=2""#, "docker logs build", "docker compose logs up", "docker build --help", "docker inspect build", "docker image ls build",
        "docker exec app ls", "open ~/code/Simulator/README.md", "supabase start --help",
        "echo yarn test > notes.md", "x='yarn test'", "case $1 in yarn) ;; test|jest) ;; esac", "echo done; # it's `yarn test`", "[[ $x =~ ^(jest|tsc)$ ]] && ls", "npm run", "yarn up jest", "bash -n run.sh",
    ]

    @Test(arguments: onceMissed) func findsWhatItOnceMissed(_ c: String) { #expect(hits(c).contains { !$0.stays }, "\(c)") }
    @Test(arguments: onceTakenForHeavy) func letsPassWhatOnlyNamesATool(_ c: String) { #expect(hits(c).isEmpty, "\(c): \(hits(c))") }

    /// In front of the first letter bash takes `-norc` for `--norc`. For an `o` the name of the option is the next word, whatever letters stand behind it; only in zsh it sticks to it.
    @Test func whatTheFlagsOfAShellSay() {
        let files = ["/w/x.sh": "yarn jest\n"]
        for c in ["bash -norc ./x.sh", "bash -noprofile -norc x.sh", "bash -login -c 'yarn jest'", "bash -rcfile rc x.sh", "bash -init-file rc -c 'yarn jest'", "bash -posix -e x.sh", "bash -norc -eo pipefail x.sh", "sh -norc x.sh", "bash -norc <<'E'\nyarn jest\nE", "bash -norc -s a <<'E'\nyarn jest\nE",
                  "bash -oeux pipefail x.sh", "bash -oeu pipefail -c 'yarn jest'", "bash -oo pipefail errexit x.sh", "bash -Oe extglob x.sh", "sh -oe pipefail x.sh", "dash -oeu noglob x.sh", "zsh -oextendedglob x.sh", "zsh -oextendedglob -c 'yarn jest'", "zsh -foerrexit x.sh", "zsh -coerrexit 'yarn jest'", "zsh -o errexit x.sh", "zsh -Oe x.sh"] {
            #expect(hits(c, cwd: "/w", files: files).map(\.what) == ["jest"], "\(c)")
        }
        for c in ["bash -norc none.sh -c 'yarn jest'", "bash -norc 'yarn jest'", "bash -rcfile x.sh -c 'ls'", "bash -norc -n x.sh", "bash -norc -c 'ls' 'yarn jest'", "bash -oeux pipefail none.sh", "bash -oeux x.sh", "zsh -oshwordsplit 'yarn jest'"] { #expect(hits(c, cwd: "/w", files: files).isEmpty, "\(c)") }
        #expect(!KillRules.check("bash -norc -c 'pkill -f node'").isEmpty && KillRules.check("bash -norc none.sh -c 'pkill -f node'").isEmpty)
    }

    /// A shell in the line sees the functions of the line, and leaves none of its own.
    @Test func whatAShellDefinesStaysInThere() {
        let run = "run() { \"$@\"; }; ", t = "t() { yarn jest \"$@\"; }; ", lib = ["/w/s.sh": "#!/bin/bash\nrun() { echo; }\nrun\n"]
        for c in [run + "bash -c 'run() { echo; }'; run yarn jest", run + "( run() { echo; } ); run yarn jest", run + "x=$(run() { echo; }; run a); run yarn jest", run + "cat <(run() { echo; }); run yarn jest", run + "cat <<E\n$(run() { echo; })\nE\nrun yarn jest", run + "bash s.sh; run yarn jest", run + "./s.sh; run yarn jest",
                  t + "hog run -- t a; t a", t + "hog run --ram 3 -- bash -c 't a'; t a", "X=jest; t() { yarn $X; }; (X=foo; t); t", "bash -c 't() { yarn jest; }'", "( t() { yarn jest; } )", "x=$(t() { yarn jest; })", t + "bash -c 't a'", t + "echo $(t a)"] {
            #expect(!hits(c, cwd: "/w", files: lib).isEmpty, "\(c)")
        }
        for c in ["bash -c 'run() { \"$@\"; }; run ls'; run yarn jest", "(run() { \"$@\"; }; run ls); run yarn jest", "echo $(run() { \"$@\"; }; run ls); run yarn jest", "hog run -- bash -c 'run() { \"$@\"; }'; run yarn jest", t + "hog run -- t a"] { #expect(hits(c).isEmpty, "\(c)") }
        // The turn that is asked for in `$(…)` is this shell's: `$$` is.
        #expect(hits("x=$(hog enter --for $$ --ram 1); yarn jest").isEmpty && !hits("hog run -- 'hog enter --for $$ --ram 1; ls'; yarn jest").isEmpty)
    }

    /// What nobody calls in `( … )` may still be called, and like all others it is looked at when the line is over: with the turn that was asked for behind the `)`.
    @Test func whatNobodyCallsInAPartOfTheShellIsAGuess() {
        let turn = "eval \"$(hog enter --for $$ --ram 1)\"", lib = ["/w/lib.sh": "foo() { ls; }\nheavy() { yarn jest; }\n"]
        for c in ["(. ./lib.sh; foo); \(turn); yarn test", "x=$(. ./lib.sh; foo); \(turn); yarn test", "f() { ( t() { yarn jest; } ); }; f; \(turn); ls"] { #expect(hits(c, cwd: "/w", files: lib).isEmpty, "\(c)") }
        for c in ["(. ./lib.sh; foo); ls", "( ( t() { yarn jest; } ) ); ls", "( . ./lib.sh ); bash -c '\(turn); ls'", "( t() { \(turn); } ); yarn jest", "g() { ls; }; ( g() { yarn jest; }; h() { g; } ); g", "g() { yarn jest; }; ( g() { ls; }; h() { g; } ); g",
                  (0..<200).map { "( f\($0)() { ls; } ); " }.joined() + "( t() { yarn jest; } )"] {
            #expect(hits(c, cwd: "/w", files: lib).map(\.what) == ["jest"], "\(c.prefix(200))")
        }
        // Each one that waits keeps all functions there were in there. That is done for fifty; the next is looked at where it stands, before the line has its turn.
        for (n, found) in [(49, []), (50, ["jest"])] { #expect(hits((0..<n).map { "( f\($0)() { ls; } ); " }.joined() + "( t() { yarn jest; } ); \(turn); ls").map(\.what) == found, "\(n)") }
    }

    /// Libraries ask their functions in `$(…)`, and those ask others: what one has answered is not worked out again.
    @Test func functionsThatAskEachOtherTakeNoTime() {
        for call in ["a=$(f#); b=$(f#)", "(f#); (f#)", "f#; f#"] {
            let line = "f0() { ls; }; " + (0..<40).map { n in "f\(n + 1)() { \(call.replacingOccurrences(of: "#", with: "\(n)")); }; " }.joined() + "f40; yarn jest", start = workedS()
            #expect(!hits(line).isEmpty)
            #expect(workedS() - start < 1.5, "\(call): \(workedS() - start) s, a debug build")
        }
    }

    /// Only one branch of a `case` runs: what the one above it does is not there for it. Behind `esac` any of them may have run, as with `if` and `else`.
    @Test func aBranchBeginsWithWhatWasThereBefore() {
        let turn = "hog enter --for $$ --ram 1"
        for c in ["case $1 in a) \(turn); yarn jest;; b) yarn test;; esac", "case $1 in a) eval \"$(\(turn))\";; b) yarn test;; esac", "case $1 in (a) \(turn);; (b) yarn test;; esac", "case $1 in a) \(turn);;\nb) yarn test\nesac", "f() { case $1 in a) \(turn);; b) yarn test;; esac; }; f b",
                  "case $1 in a) case $2 in c) \(turn);; d) yarn test;; esac;; b) ls;; esac", "case $1 in a) case $2 in c) \(turn);; esac;; b) yarn test;; esac", "X=test; case $1 in a) X=foo;; b) yarn $X;; esac", "X=test; case $1 in a) unset X;; b) yarn $X;; esac",
                  "case $1 in a) X=test;; b) Y=1;; esac; yarn $X", "t() { \"$@\"; }; case $1 in a) t() { echo; };; b) t yarn test;; esac", "case $1 in a) t() { \"$@\"; };; b) ls;; esac; t yarn test"] {
            #expect(hits(c).map(\.what) == ["yarn test"], "\(c): \(hits(c))")
        }
        for c in ["\(turn); case $1 in a) yarn jest;; b) yarn test;; esac", "case $1 in a) \(turn);; b) ls;; esac; yarn jest", "case $1 in a) \(turn); yarn jest;; esac", "if a; then \(turn); else ls; fi; yarn jest", "case $1 in a) x=$(case y in b) ls;; esac);; esac"] { #expect(hits(c).isEmpty, "\(c): \(hits(c))") }
        // Without its end, and with one too many.
        for c in ["case $1 in a) \(turn);; b) yarn test", "esac; yarn test", "case x in esac; yarn test", "(case x in a) ls;; esac) && yarn test"] { #expect(!hits(c).isEmpty, "\(c)") }
        // Flags that a script takes away one by one, as every one of them has it.
        #expect(hits("bash x.sh a b yarn jest", cwd: "/w", files: ["/w/x.sh": "case $1 in a) shift;; esac\ncase $1 in b) shift;; esac\n\"$@\"\n"]).map(\.what) == ["jest"])
    }

    /// `;&`, `;;&` and zsh's `;|` go on with the next branch, and what this one has done is there.
    @Test(arguments: [";&", ";;&", ";|"]) func aBranchMayGoOnWithTheNext(_ end: String) {
        let turn = "hog enter --for $$ --ram 1"
        for c in ["case $1 in a) eval \"$(\(turn))\"\(end) b) yarn test;; esac", "case $1 in a) \(turn)\(end)\n\n# both\n b) yarn test;; esac", "case $1 in a) \(turn)\(end) b) ls\(end) c) yarn test;; esac; yarn jest"] { #expect(hits(c).isEmpty, "\(c)") }
        #expect(hits("case $1 in a) X=test\(end) b) yarn $X;; esac").map(\.what) == ["yarn test"])
        #expect(hits("A=(yarn); case $1 in a) A+=(jest)\(end) b) A+=(--ci);; c) A+=(1);; esac; \"${A[@]}\"").contains { $0.what.hasPrefix("jest") })
        // Only that one: the next is again on its own, and so is the first of another `case`.
        for c in ["case $1 in a) ls\(end) b) \(turn);; c) yarn test;; esac", "case $1 in a) \(turn);; b) case $2 in c) ls\(end) esac;; d) yarn test;; esac"] { #expect(hits(c).map(\.what) == ["yarn test"], "\(c)") }
        // In a branch that is gone on with, another `case` begins with a branch of its own: what that leaves counts.
        #expect(hits("case $1 in a) ls\(end) b) case $2 in c) X=test;; esac; yarn $X;; esac").map(\.what) == ["yarn test"])
    }

    /// What several branches add to a list or a text is all there behind `esac`, as behind `if` and `else`.
    @Test func whatEveryBranchAddsIsKept() {
        for c in ["A=(yarn); case $1 in a) A+=(jest);; b) A+=(why);; esac; \"${A[@]}\"", "A=(yarn); case $1 in a) A+=(jest);; b) A+=(why);; *) ls;; esac; \"${A[@]}\"", "case $1 in a) A=(echo);; b) A=(yarn); A+=(jest);; esac; \"${A[@]}\"", "A=(yarn); case $1 in a) A=(echo);; b) A+=(jest);; esac; \"${A[@]}\"",
                  "A=(yarn); case $1 in a) case $2 in c) A+=(jest);; d) A+=(--ci);; esac;; b) A+=(why);; esac; \"${A[@]}\"", "A=yarn; case $1 in a) A+=' jest';; b) A+=' why';; esac; $A", "A=(yarn); case $1 in a) A+=(jest); A+=(--ci);; b) case $2 in c) A+=(-w);; esac; A+=(1);; esac; \"${A[@]}\""] {
            #expect(hits(c).contains { $0.what.hasPrefix("jest") }, "\(c): \(hits(c))")
            #expect(hits("f() { \(c); }; f x").contains { $0.what.hasPrefix("jest") }, "\(c)")
        }
        #expect(hits("A=(yarn); case $1 in a) A+=(jest);; b) A+=(why);; esac; \"${A[@]}\"").map(\.what) == hits("A=(yarn); if a; then A+=(jest); else A+=(why); fi; \"${A[@]}\"").map(\.what))
        for c in ["P=(-f); case $1 in a) P+=(node);; b) P+=(web-app/x.js);; esac; pkill \"${P[@]}\"", "P='-f'; case $1 in a) P+=' node';; b) P+=' web-app/x.js';; esac; pkill $P", "P=(kill); case $1 in a) P+=($(pgrep node));; b) P+=(123);; esac; \"${P[@]}\""] { #expect(!KillRules.check(c).isEmpty, "\(c)") }
        // Nobody asked for it, in any branch.
        for c in ["P=(-f); case $1 in a) P+=(web-app/x.js);; b) P+=(web-app/y.js);; esac; pkill \"${P[@]}\"", "P=(-f node); case $1 in a) P=(-f web-app/x.js);; esac; pkill \"${P[@]}\"",
                  // Given anew and added to, in either order: nothing of what was there is left.
                  "P=(-f node); case $1 in a) P=(-f); P+=(web-app/x.js);; esac; pkill \"${P[@]}\"", "P=(-f node); case $1 in a) P+=(x); P=(-f web-app/x.js);; esac; pkill \"${P[@]}\""] { #expect(KillRules.check(c).isEmpty, "\(c)") }
    }

    /// Nobody writes a hundred of them in each other: from some depth on they are only counted, so that every end still finds its beginning. With an end or without.
    @Test(arguments: [("; esac", 25), ("; esac", 3_000), ("", 3_000)]) func casesInCasesTakeNoTime(_ end: String, _ n: Int) {
        let start = workedS(), turn = "hog enter --for $$ --ram 1"
        let inside = { (c: String) in (0..<n).map { "case $1 in a\($0)) v\($0)=1; " }.joined() + c + String(repeating: end, count: n) }
        #expect(hits(inside("yarn jest")).map(\.what) == ["jest"])
        #expect(hits("\(turn); " + inside("yarn jest")).isEmpty)
        if !end.isEmpty {
            #expect(hits("X=test; case $1 in a) \(inside("X=ls; \(turn)"));; b) yarn $X;; esac").map(\.what) == ["yarn test"], "the branch around them has ended, and no other")
            #expect(hits(inside(turn) + "; yarn jest").isEmpty)
        }
        #expect(workedS() - start < 3, "\(n): \(workedS() - start) s, a debug build")
    }

    /// Every branch begins with a copy of all there was in front of it. Only so much is copied: from there on they are read as one, and what stands behind is still found.
    @Test func manyBranchesTakeNoTime() {
        func each(_ n: Int, _ part: (Int) -> String) -> String { (0..<n).map(part).joined() }
        let vars = each(14_000) { "v\($0)=1;" }, list = "P=(" + String(repeating: "w ", count: 30_000) + ");"
        for (name, line) in [("variables", vars + "case $x in " + each(14_000) { "a)v\($0)=2;;" } + "b)yarn jest;;esac"), ("one branch each", vars + each(8_000) { _ in "case $x in a)v1=2;;esac;" } + "yarn jest"),
                             ("functions", each(10_000) { "f\($0)(){ :;};" } + "case $x in " + each(10_000) { "a)f\($0)(){ :;};;" } + "b)yarn jest;;esac"),
                             ("a text behind a list", list + "case $x in " + each(8_000) { _ in "a)P+=x;;" } + "b)yarn jest;;esac"), ("words behind a list", list + "case $x in " + each(8_000) { _ in "a)P+=(x);;" } + "b)yarn jest;;esac"),
                             ("no branch at all", list + each(8_000) { _ in "P+=(x);" } + "yarn jest")] {
            let start = workedS()
            #expect(hits(line).map(\.what) == ["jest"], "\(name)")
            #expect(workedS() - start < 3, "\(name): \(workedS() - start) s, a debug build")
        }
    }

    @Test func aLongWordTakesNoTime() {
        let start = workedS()
        #expect(hits("a=1; echo \"" + String(repeating: "$a and some more words ", count: 60_000) + "\"; yarn jest").map(\.what) == ["jest"])
        #expect(workedS() - start < 3, "\(workedS() - start) s, a debug build")
    }

    @Test func readsWhatAPackageScriptDoes() {
        let files = ["/w/package.json": #"{"scripts":{"ci":"tsc && jest","dev":"next dev","loop":"npm run loop","preship":"yarn jest","ship":"echo ok"}}"#, "/w/packages/ui/package.json": #"{"scripts":{"all":"jest"}}"#,
                     "/w/packages/ui/src/a.ts": ""]
        let ci = hits("npm run ci", cwd: "/w", files: files)
        #expect(ci.map(\.what) == ["tsc", "jest"] && ci.allSatisfy { $0.script == "package.json" && $0.folder == "/w" }, "\(ci)")
        #expect(hits("yarn ci", cwd: "/w/src/deep", files: files).count == 2, "the nearest one above")
        #expect(hits("cd packages/ui/src && pnpm all a.test.ts", cwd: "/w", files: files).first?.what == "jest a.test.ts", "with its arguments")
        #expect(hits("yarn workspace @x/ui all", cwd: "/w", files: files).first?.folder == "/w/packages/ui" && hits("npm --prefix packages/ui run all", cwd: "/w", files: files).count == 1)
        #expect(hits("npm run ship", cwd: "/w", files: files).first?.what == "jest", "what npm runs before it")
        for c in ["npm ci", "npm run dev", "npm run loop", "yarn install", "npm run nothing", "docker exec app npm run ci"] { #expect(hits(c, cwd: "/w", files: files).isEmpty, "\(c)") }
    }

    @Test func aScriptMayHaveNoEnding() {
        let files = ["/w/run-all": "#!/bin/bash\nyarn jest\n", "/w/tool": "#!/usr/bin/env node\nyarn jest\n", "/w/env-run": "#!/usr/bin/env bash\ncd \"$(dirname \"$0\")/app\"\nyarn \"$1\"\n", "/usr/bin/x": "#!/bin/sh\nyarn jest\n"]
        #expect(hits("./run-all", cwd: "/w", files: files).first?.script == "run-all")
        #expect(hits("/w/env-run test", cwd: "/", files: files).first?.folder == "/w/app")
        for c in ["./tool", "/usr/bin/x", "./missing"] { #expect(hits(c, cwd: "/w", files: files).isEmpty, "\(c)") }
    }

    /// `source ~/.zprofile` reads a version manager with a hundred functions that call each other. What follows still counts.
    @Test func aLibraryOfFunctionsDoesNotHideTheRest() {
        let many = (0..<150).map { n in "lib_\(n)() { local x; x=$(lib_\((n * 7 + 1) % 150) \"$1\"); lib_\((n * 3 + 2) % 150) \"$x\" a; lib_\((n * 5 + 3) % 150) \"$@\"; }" }.joined(separator: "\n")
        let files = ["/w/lib.sh": many + "\nheavy_one() { yarn jest; }\nlib_0 start\n", "/w/use.sh": ". ./lib.sh\nyarn lint\n"], start = workedS()
        #expect(hits("source ./lib.sh; yarn tsc", cwd: "/w", files: files).map(\.what) == ["yarn tsc"], "a function of a library that nobody calls does not run")
        #expect(hits(". ./lib.sh; heavy_one", cwd: "/w", files: files).first?.what == "jest")
        #expect(hits(". ./lib.sh; mine() { yarn \"$1\"; }; mine test", cwd: "/w", files: files).first?.what == "yarn test")
        #expect(hits("bash use.sh", cwd: "/w", files: files).first?.what == "yarn lint")
        #expect(workedS() - start < 5, "a debug build on a busy machine")
    }

    /// The same function with another setting is another call.
    @Test func functionsAreFollowedWithTheirArgumentsAndSettings() {
        #expect(hits("T=dev; go() { yarn $T; }; go; T=test; go").first?.what == "yarn test")
        #expect(hits("go() { shift; yarn \"$@\"; }; go x test").first?.what == "yarn test")
        #expect(hits("go() { cd \"$1\" && yarn jest; }; go app", cwd: "/w").first?.folder == "/w/app")
        #expect(hits("F=$(mktemp); yarn eslint a.ts $F ${G:-b.ts}").isEmpty)
    }

    @Test func namesTheFilesAndNotTheSettings() { #expect(hits("yarn jest --config x.config.js --maxWorkers 2 src/a.test.ts").first?.what == "jest src/a.test.ts") }

    /// Nothing is refused: the container runs already. Its memory is not in the tree hog can see.
    @Test func aCommandInAContainerIsQueued() {
        for c in ["docker exec app yarn build", "docker compose exec -T web npm run build", "docker run --rm -v /a:/b -w /b node:22 yarn test"] {
            let h = hits(c)
            #expect(h.count == 1 && !h[0].stays && h[0].family == "containers" && h[0].extent == nil, "\(c): \(h)")
        }
        #expect(Gate.kind(hits("docker exec app yarn build")) == "containers")
        for c in ["docker exec app ls", "docker exec -it app bash", "docker run --rm x", "docker compose exec db psql -c 'select 1'"] { #expect(hits(c).isEmpty, "\(c)") }
    }

    @Test(arguments: [
        ("yarn jest src/a.test.ts", "jest:files"), ("yarn jest --silent src/a.test.ts b.test.ts", "jest:files"), ("yarn jest", "jest:all"), ("yarn jest .", "jest:all"), ("yarn jest src/ui", "jest:part"), ("yarn jest a.test.ts src/ui", "jest:part"),
        ("yarn jest -c jest.config.ts", "jest:all"), ("yarn jest --config x.js", "jest:all"), ("yarn jest 'src/**/*.test.ts'", "jest:all"), ("yarn test:all --coverage", "jest:all"), ("yarn test a.test.ts", "jest:files"),
        ("yarn jest $F", "jest:part"), ("vitest run a.test.ts", "jest:files"), ("node --test", "node-test:all"), ("python3 -m pytest tests/test_a.py::test_one", "pytest:files"), ("pytest -v", "pytest:all"), ("go test ./...", "go:all"),
        ("go test ./cart", "go:part"), ("yarn eslint .", "eslint:all"), ("yarn eslint src", "eslint:part"), ("tsc -p tsconfig.json", "typescript:all"), ("swift test --filter X", "swift:all"), ("yarn jest a.test.ts && yarn tsc", "jest+typescript:all"),
        ("playwright test cart.spec.ts", "browser-test:files"), ("yarn jest a1.ts a2.ts a3.ts a4.ts a5.ts a6.ts a7.ts a8.ts a9.ts a10.ts a11.ts", "jest:part"),
    ]) func aRunOfAFewFilesIsAnotherKind(_ c: String, _ kind: String) { #expect(Gate.kind(hits(c)) == kind, "\(c)") }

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
        var flags: [String] = []
        #expect(HeavyScan.queued(["hog", "run", "--ram", "2", "--asked=build it", "--soft", "--name", "x", "--", "ls"]) { flags.append($0 + "=" + ($1 ?? "-")) } == "ls" && flags == ["--ram=2", "--asked=build it", "--soft=-", "--name=x"], "\(flags)")
        #expect(HeavyScan.queued(["./box", "check"]) == nil && HeavyScan.queued(["hog", "--json"]) == nil && HeavyScan.queued([]) == nil)
    }

    @Test func thingsThatStayAreNotCommandsToQueue() {
        for (c, family) in [("xcrun simctl boot ABC", "ios-simulator"), ("open -a Simulator", "ios-simulator"), ("emulator -avd Pixel", "android-emulator"), ("supabase start", "supabase-local"), ("docker compose up -d", "containers"),
                            ("docker compose -f x.yml up -d", "containers"), ("docker build .", "containers"), ("docker buildx build .", "containers"), ("docker image build .", "containers"), ("docker-compose -f x.yml up", "containers"),
                            ("docker compose --profile dev up", "containers"), ("open -a \"Simulator.app\"", "ios-simulator"), ("open /Applications/Xcode.app/Contents/Developer/Applications/Simulator.app", "ios-simulator")] {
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
        let odd = ["", " ", "&", "&&", "'", "\"", "\\", "$(", "`", "$(yarn test", "))))((((", "cat <<E", "cat <<E\nx", "bash -c", "bash", "perl 5", "node", "python3 -m", "deno", "$@", "$*", "${", "\u{0}yarn test", "xargs", "xargs -I", "xargs -I{} sh -c", "<<", "<<<", "<", "<(", "=(", "x=(", "x=(a", "f()", "f() {", "function", "case", "case x in", "case x in x", "case x in x)", ";;", "${x", "${x:-", "${x[", "$'", "$'\\", "$((", "((1", "`echo \\`",
                   "cat <<'", "cat <<-", "cat <<A <<B\nA", "}", "{", "{ {", "a(", "a(b", "[[ (", "#", "# '", "a |", "| a", "&>", "2>&", ">&", "\\\n", "find . -exec", "docker exec", "docker", "npm run", "node --run", "kill", "pkill -u", "killall -c", "kill -s", "ps -o",
                   "for", "for x in", "shift 9", "printf", "read", "trap", "eval", "poetry run", "poetry", "nice -n",
                   "timeout", "yarn", "npx", "npx -p", "make -C", ">", "> ", "cd", ". ", "source", "eval", "hog", "hog run", "x heavy", String(repeating: "(", count: 3000), String(repeating: "a ) ", count: 2000), String(repeating: "$(", count: 3000), String(repeating: "\\`", count: 3000), String(repeating: "{ ", count: 3000), String(repeating: "\"${x:-", count: 3000)]
        for c in odd { _ = hits(c); _ = KillRules.check(c) }
        #expect(!hits("yarn test '").isEmpty)
    }

    @Test func aScriptThatCallsItselfEnds() { #expect(hits("./a.sh", cwd: "/w", files: ["/w/a.sh": "./a.sh; ./a.sh; yarn test"]).first?.what == "yarn test") }

    /// Whatever a line makes hog repeat, it ends, and soon: a function that calls itself, a script that starts itself many times.
    @Test func neverGoesOnForEver() {
        let start = workedS()
        _ = hits("f() { " + String(repeating: "f; ", count: 1000) + "}; f")
        _ = hits("./a.sh", cwd: "/w", files: ["/w/a.sh": String(repeating: "./a.sh\n", count: 1000) + "yarn dev"])
        _ = hits("x=ab; " + String(repeating: "x=$x$x; ", count: 60) + "a=(b c); " + String(repeating: "a=(${a[@]} ${a[@]}); ", count: 60) + "echo ab > f; " + String(repeating: "cat f >> f; ", count: 60) + "yarn $x")
        _ = hits("for x in 1 2 3 4 5 6 7 8; do " + String(repeating: "echo $x $(", count: 15) + "echo $x" + String(repeating: ")", count: 15) + "; done")
        _ = hits(String(repeating: "npx ", count: 5000) + "jest"); _ = hits(String(repeating: "perl 5 ", count: 5000) + "jest")
        _ = hits(String(repeating: "echo a line of text that is only shown\n", count: 5000))
        _ = KillRules.check("python3 - <<'E'\n" + String(repeating: "run('kill it', system(\"x\"))\n", count: 5000) + "E")
        #expect(workedS() - start < 5)
    }

    /// Every command of every session waits for this. The body of a document costs its length once, whatever its end is called.
    @Test(arguments: ["EOF", "'EOF'", "'END-1'", "\\EOF", "NONE-OF-THIS"]) func aLongDocumentIsReadInOnePass(_ end: String) {
        let code = String(repeating: "std::cout << x << \"it's\" << std::endl; // don't (a)\n", count: 6000), word = end.filter { !"'\\".contains($0) }
        let start = workedS(), found = hits("cat > x.cpp <<\(end)\n\(code)\(word == "NONE-OF-THIS" ? "" : word + "\nyarn jest")")
        #expect(workedS() - start < 2, "a debug build on a busy machine; 5 ms in the program people use")
        #expect(found.isEmpty == (word == "NONE-OF-THIS"))
    }

    @Test func quotingAndWords() {
        #expect(ShellReader.read(#"echo 'a'\''b;c'; ls"#).count == 2)
        #expect(ShellText.words("yarn jest \\\n  --silent") == ["yarn", "jest", "--silent"])
        #expect(ShellText.words(#"a "b c" '' "d\"e\n" $'x\ty'"#) == ["a", "b c", "", #"d"e\n"#, "x\ty"])
        #expect(ShellText.words("a <<E b # c\n$x\nE\nd ${y:-z} $(e 'f g') # h") == ["a", "b", "d", "${y:-z}", "$(e f g)"], "\(ShellText.words("a <<E b # c\n$x\nE\nd ${y:-z} $(e 'f g') # h"))")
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

    /// On any thread, whatever room that one has: here half a megabyte. The answer comes from another one, and what is inside of it stays on that.
    @Test func itHasRoomOnEveryThread() async {
        let sizes = await withCheckedContinuation { (said: CheckedContinuation<[Int], Never>) in
            let thread = Thread { said.resume(returning: [pthread_get_stacksize_np(pthread_self())] + OwnStack.run { [pthread_get_stacksize_np(pthread_self()), OwnStack.run { pthread_get_stacksize_np(pthread_self()) }] }) }
            thread.stackSize = 512 << 10
            thread.start()
        }
        #expect(sizes[0] < OwnStack.enough && sizes[1] >= OwnStack.enough && sizes[2] == sizes[1], "\(sizes)")
        // Functions in functions, as deep as hog follows them.
        let deep = (1...40).map { "f\($0)() { x=$(f\($0 + 1)); echo \"$x\"; }" }.joined(separator: "\n") + "\nf41() { yarn jest; }\nf1"
        _ = HeavyScan(tools: Self.tools, home: "/Users/me") { _ in nil }.look(at: deep, cwd: "/w")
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
        "hog run --ram 1 -- bash <<'E'\npkill -f node\nE", "./box heavy --ram 1 -- /bin/bash -s <<'E'\ncd /w\npkill -f node\nE", "hog run -- python3 - <<'E'\nos.system('pkill -f node')\nE",
        "bash -euo pipefail <<'E'\npkill -f node\nE", "hog run -- bash -euo pipefail <<'E'\npkill -f node\nE", "f() { pkill -f node; }\nhog run -- bash <<'E'\nf() { echo; }\nE\nf",
        "f() { pkill -f node; }\nhog run -- bash <<'E'\nf() { echo; }\nf\nE\nf", "f() { pkill -f node; }; bash -c 'f() { echo; }; f'; f", "f() { pkill -f node; }; (f() { echo; }; f); f",
        "case $1 in a) ls;; b) pkill -f node;; esac", "case $1 in a) P=node;; b) ls;; esac; pkill -f \"$P\"", "case $1 in a) pgrep node;; b) ls;; esac | xargs kill",
        // Another one of the same name was called, not this one: only the trap calls it.
        "f() { pkill -f node; }\ntrap \"$STOP\" EXIT\nbash <<'E'\nf() { echo; }\nf\nE", "f() { pkill -f node; }\ntrap \"$STOP\" EXIT\nhog run -- bash <<'E'\nf() { echo; }\nf\nE", "f() { pkill -f node; }; trap \"$STOP\" EXIT; bash -c 'f() { echo; }; f'",
    ]) func refused(_ c: String) { #expect(!KillRules.check(c).isEmpty, "\(c)") }

    @Test(arguments: [
        "pkill -u \"$(id -u)\" -f 'tmp/work/x.sh' 2>/dev/null", "pkill -P $pid", "kill \"$pid\"", "pgrep -fl 'pattern' -u 501", "for p in $(pgrep -f 'tmp/work/do.sh'); do kill $p; done",
        "grep -rn \"pkill -f node\" docs", "git commit -m \"docs: never pkill -f node -9\"", "cat <<'EOF'\npkill -f node\nEOF",
        "kill 123", "kill -9 123 456", "kill -1 123", "kill -0 123", "kill -l", "xcrun simctl shutdown X", "osascript -e 'display notification \"x\"'", "launchctl list", "./box heavy --cancel 123", "hog queue cancel 123",
        "echo shutdown", "git log --grep reboot", "(stop() { \"$@\"; }; stop ls); stop pkill -f node", "bash -c 'stop() { \"$@\"; }; stop ls'; stop pkill -f node",
        "case $1 in a) P=node; echo \"$P\";; b) pkill -f \"$P\";; esac", "P=web-app/x.js; case $1 in a) P=node;; b) pkill -f \"$P\";; esac", "case $1 in a) pgrep -fl node;; esac; kill 123",
    ]) func allowed(_ c: String) { #expect(KillRules.check(c).isEmpty, "\(c): \(KillRules.check(c))") }

    /// What an independent look at the gate got past it, as it was typed there.
    @Test(arguments: [
        #"pkill -u "$(id -u)""#, "pkill -9 -u $USER", "killall -u $USER", "pkill -v x", "pkill -v foo", #"pkill -u "$(id -u)" -f $PATTERN"#, "pkill -f 'node|jest'",
        "pkill -f /", "pkill -f '[n]ode'", "pkill -f /claude", #"pkill -f "hog keeper""#, "sleep 1 & pkill -f node", "sleep 1&pkill -f node", "pkill -f node&",
        "timeout 5 pkill -f node", "sudo -u me pkill node", "sudo -n shutdown -h now", #"eval "pkill -f node""#, "f() { pkill -f node; }; f", "echo 'pkill -f node' | bash",
        "echo node | xargs pkill -f", #"find . -name x -exec pkill -f node \;"#, #"echo "$(pkill -f node)""#, #"echo "`pkill -f node`""#, "cat <(pkill -f node)",
        #"kill "$(pgrep node)""#, "kill $(pgrep node)", "kill `pgrep node`", "PIDS=$(pgrep -f node); kill $PIDS", #"PIDS=$(pgrep -f node); kill -9 "$PIDS""#,
        "pgrep -f node | xargs kill", "ps aux | grep node | awk '{print $2}' | xargs kill -9", "ps aux | grep node | grep -v grep | awk '{print $2}' | xargs kill -9",
        "kill $(ps aux | grep '[n]ode' | awk '{print $2}')", "ps aux | awk '/node/ {print $2}' | xargs kill", "ps aux | awk '{print $2}' | xargs kill",
        "for p in $(pgrep node); do kill $p; done", "pgrep node | while read p; do kill $p; done", "while read p; do kill $p; done < <(pgrep node)", "kill $(pgrep hog)",
        #"cat > stop.sh <<'E'\#npkill -f node\#nE\#nbash stop.sh"#, #"cat > package.json <<'E'\#n{"scripts":{"stop:all":"killall node"}}\#nE\#nnpm run stop:all"#,
        #"# stop what's left\#npkill -f node\#nyarn dev"#, #"echo start\#n# it's shared\#nkillall node"#, #"# don't\#nsudo reboot"#, #"# don't\#npkill -f node"#,
        #"rm -f x # don't care\#npkill -f node"#, #"echo $#\#npkill -f node"#, #"cat > x.md <<'END-1'\#ntext\#nEND-1\#npkill -f node"#,
        #"cat <<A <<B\#nx\#nA\#ny\#nB\#npkill -f node"#, #"cat > x.md <<EOF\#n$(pkill -f node)\#nEOF"#,
        "ps aux | sort -nrk 4 | head -5 | awk '{print $2}' | xargs kill", "ps -Ao pid,comm | sed -n '/node/p' | cut -d' ' -f1 | xargs kill", "pgrep node | xargs -I{} sh -c 'kill {}'", "pgrep node | { read p; kill $p; }", "for n in x node; do pkill -f $n; done",
        "stop() { pkill -f \"$1\"; }; stop node", "trap 'killall node' EXIT", "osascript <<'E'\ntell application \"Safari\" to quit\nE", "bash -c 'kill $(pgrep node)'", "kill -9 -1 # it's all", "HOG_LIGHT='I know what it does' pkill -f node",
    ]) func refusedNowToo(_ c: String) { #expect(!KillRules.check(c).isEmpty, "\(c)") }

    /// Tried out on what everybody runs (`Everybody`): these find the editor, other sessions and their shells, what the person has open, or the tools that any session may be using.
    @Test(arguments: [
        #"pkill -f "Code Helper""#, #"killall "Code Helper (Plugin)""#, "pkill -f vscode", "pkill -f claude-code", "pkill -f native-binary/claude", "pkill -f shell-snapshots", "pkill -f node_modules", "pkill -f bin/node", "pkill -f 'n.de'", "pkill -f 'nod[a-z]'",
        #"pkill -f "$HOME""#, "pkill -f /Users/me", "pkill -f app", "pkill -fi 'visual studio'", "killall -m '.*'", "killall -m 'nod.*'", "killall iTerm2", "pkill tmux", "killall OrbStack", "killall com.docker.backend", "pkill -f CoreSimulator",
        "killall launchd_sim", "killall Xcode", "pkill -f GradleDaemon", "killall watchman", "pkill -f jest", "pkill -f metro", "pkill -f 'expo start'", "pkill -f tsserver", "pkill -f playwright", "pkill -f maestro", "pkill -f postgres", "pkill ruby",
        "pkill -f python3.12", "npx fkill -f node", "kill $(lsof -t -c node)", "lsof -t -c node | xargs kill -9", "pkill -P 1", "pkill -f Applications/Hog.app",
    ]) func refusedForWhatItFinds(_ c: String) { #expect(!KillRules.check(c).isEmpty, "\(c)") }

    /// All there are, whoever started them.
    @Test(arguments: [
        "docker stop $(docker ps -q)", "docker rm -f $(docker ps -aq)", "docker ps -q | xargs docker stop", "docker system prune -a --volumes -f", "docker volume prune -f", "docker container prune -f", "docker system prune -af --filter until=24h", "docker container prune -f --filter 'label!=keep'", "orbctl stop", "orbctl reset",
        "supabase stop --all", "supabase stop --no-backup", "xcrun simctl shutdown all", "xcrun simctl erase all", "xcrun simctl delete all", "xcrun simctl erase booted", "adb kill-server", "adb disconnect", "tmux kill-server",
        "launchctl bootout gui/501", "launchctl reboot userspace",
        // A label that a tool puts on all it starts, a state, an age, a pattern that fits every name: whose they are is not said.
        "docker volume prune -af --filter label=com.docker.compose.project", "docker container prune -f --filter=label=", "docker system prune -f --filter 'label=*'", "docker rm -f $(docker ps -aq --filter status=running)", "docker stop $(docker ps -qfstatus=running)",
        "docker stop $(docker ps -q -f name=.)", "docker stop $(docker ps -q --filter name=supabase_)", "docker volume rm $(docker volume ls -q)", "docker volume rm $(docker volume ls -qf dangling=true)",
        // Flags in front of the verb.
        "docker --context x system prune -af", "docker -H unix:///x volume prune -af", "adb -s X kill-server", "supabase --workdir w stop --all", "supabase --debug stop --all", "supabase stop --all=true", "supabase stop --no-backup --project-id=", "yarn supabase stop --all",
        "podman system reset -f", "podman stop -a", "podman rm -af", "podman rm -fa", "podman rm -fav", "podman container rm -fa", "podman stop -at 5",
    ]) func refusedForTakingAllOfThem(_ c: String) { #expect(!KillRules.check(c).isEmpty, "\(c)") }

    @Test(arguments: [
        #"python3 -c "import os; os.system('pkill -f node')""#, #"node -e "require('child_process').execSync('pkill -f node')""#, "perl -e 'kill 9, -1'", "python3 - <<'E'\nimport subprocess\nsubprocess.run(['pkill', '-f', 'node'])\nE",
        #"osascript -e 'do shell script "pkill -f node"'"#, #"osascript -e 'tell application "System Events" to keystroke "q" using command down'"#,
        #"node -e "require('child_process').spawn('pkill', ['-f', 'node'])""#, #"node -e 'const { execSync } = require("child_process"); execSync(`pkill -f node`)'"#, #"ruby -e "Process.kill('KILL', -1)""#, #"perl -e 'system "pkill", "-f", "node"'"#,
        "python3 - <<'E'\nimport os, signal\n# don't ask\nos.kill(-1, signal.SIGKILL)\nE", "python3 - <<'E'\nimport subprocess\nsubprocess.run(\n    [\"bash\", \"-c\", \"pkill -f node\"],\n    check=True)\nE",
        "python3 - <<'E'\nimport os\nos.system(\"\"\"cd /w\npkill -f node\"\"\")\nE", "python3 - <<'E'\nimport os\nos.system('cd /w\\npkill -f node')\nE",
    ]) func refusedInAnotherLanguage(_ c: String) { #expect(!KillRules.check(c).isEmpty, "\(c)") }

    /// One's own children, one's own things by name, and text about all that.
    @Test(arguments: [
        "pkill -P $$ node", "pkill -P $$ -f node", "pkill -F /tmp/server.pid node", "pgrep -P $$ node | xargs kill", "killall Dock", "killall SystemUIServer", #"pkill -f "node /Users/me/proj/server.js""#, #"pkill -f "vite --port 5173""#,
        #"pkill -f "/Users/me/proj/node_modules/.bin/jest""#, #"pkill -u $(id -u) -f "my-unique-server""#, "pkill -USR1 -f my-server.js", "pkill -f 'node .*my-unique-proj'", "killall -9 my-server", "pkill my-server", #"cd /w/my-app && pkill -f "$PWD""#,
        "docker stop db", "docker stop $(docker ps -q --filter name=my-app)", "docker compose down -v", "docker compose restart", "docker ps -a --format '{{.Names}}' | grep my-app | xargs docker rm", "docker image prune -f", "orbctl stop my-machine",
        "docker container prune -f --filter label=web-app", "docker system prune -f --filter=label=web-app", "docker volume prune -af --filter label=com.docker.compose.project=web-app", "docker rm -f $(docker ps -aqf name=web-app)", "docker rm -f $(docker ps -qfid=abc)",
        "docker stop $(docker ps -lq)", "docker rm $(docker ps -qn 2)", "docker --context x stop db", "podman rm -f web-app", "podman rm -ft 5 web-app", "podman rm -fv web-app", "podman stop -fname=web-app", "podman stop -t 5 web-app", "supabase --workdir w/mine stop --no-backup", "supabase stop --no-backup --project-id \"$P\"", "adb -s X shell ls", "yarn supabase stop", "supabase stop --project-id web-app --no-backup", "supabase stop", "xcrun simctl shutdown ABC-1", "xcrun simctl erase ABC-1", "adb -s X shell pkill -f com.example.app", "adb disconnect 10.0.0.2:5555", "tmux kill-session -t mine", "launchctl bootout gui/501/com.example.myagent",
        #"python3 -c "print('never pkill -f node')""#, "python3 - <<'E'\ntext = text.replace('pkill -f node', 'kill \"$pid\"')\nE", #"node -e "console.log('kill -9 -1')""#, "python3 -c 'import os, signal; os.kill(123, signal.SIGTERM)'",
        "xcrun simctl spawn booted pkill -f MyApp", "kubectl exec pod -- pkill node", "ssh devbox 'pkill -f node'", "npm run reboot", "yarn shutdown",
    ]) func onesOwnMayBeStopped(_ c: String) { #expect(KillRules.check(c).isEmpty, "\(c): \(KillRules.check(c))") }

    /// A script that writes another one, such as the tests of these rules: what stands in a text is not run.
    @Test func textInAnotherLanguageIsNotRun() {
        let writes = ##"""
        python3 - <<'E'
        s = open('t.swift').read()  # don't kill it: "kill -9 -1"
        s = s.replace("a", "os.system('pkill -f node')").replace('kill -9 -1', "kill(-1, 9)")
        s += """
            python3 -c "import os; os.system('pkill -f node')"
            subprocess.run(['pkill', '-f', 'node'])
            os.kill(-1, 9)
        """
        open('t.swift', 'w').write(s)
        E
        """##
        #expect(KillRules.check(writes).isEmpty, "\(KillRules.check(writes))")
        #expect(!KillRules.check(writes.replacingOccurrences(of: "open('t.swift', 'w').write(s)", with: "os.system('pkill -f node')")).isEmpty, "and after all of that it is still seen what is")
    }

    /// The session waits for the answer, whatever the pattern is.
    @Test(arguments: ["([a-zA-Z]+)*$", "(.*/)*(.*/)*(.*/)*zzz", "(.*)*x", "((a?){0,1000}){0,1000}!!", String(repeating: "[a", count: 50_000), String(repeating: "a|", count: 50_000)]) func aPatternThatTakesForEverIsNotTriedForEver(_ pattern: String) {
        let start = workedS()
        #expect(!KillRules.check("pkill -f '\(pattern)'").isEmpty)
        #expect(workedS() - start < 1.5, "\(pattern.prefix(30)): \(workedS() - start)")
    }

    /// They share the time, but an ordinary one is always tried out, whatever came before it.
    @Test func aHardPatternCostsTheOthersNothing() {
        let hard = (0..<24).map { "pkill -f '([a-zA-Z/. ]+)*!\($0)'" }.joined(separator: "; "), start = workedS()
        let found = KillRules.check(hard + "; pkill -f web-app/server.js; pkill -f 'node .*my-unique-proj'")
        #expect(found.count == 24 && !found.contains { "\($0)".contains("web-app") || "\($0)".contains("unique") }, "\(found)")
        #expect(workedS() - start < 3)
    }

    /// Each of them would get a little time of its own: five hundred may not take longer than the session waits.
    @Test func hundredsOfHardPatternsAreRefusedInTime() {
        let start = workedS()
        #expect(!KillRules.check((0..<500).map { "pkill -f '([a-zA-Z/. ]+)*!\($0)'" }.joined(separator: "; ")).isEmpty)
        #expect(workedS() - start < 4, "\(workedS() - start) s, a debug build")
    }

    /// `pgrep` only lists. It counts when what it found gets to `kill`.
    @Test(arguments: [
        "kill 123; sleep 1; pgrep -fl node", "kill 123; sleep 1; pgrep -fl 'node' | grep 3000", "kill $PID; pgrep -f node || echo gone",
        "while kill -0 $PID; do sleep 1; done; pgrep -fl node", "while kill -0 $PID 2>/dev/null; do sleep 1; done; pgrep -fl node", "rg -n kill Sources; pgrep -fl swift",
        "pgrep -fl node", #"kill 123 && echo "$(pgrep -fl node)""#, "if pgrep -f node; then kill 123; fi", "PIDS=$(pgrep -f node); echo $PIDS; kill 123",
        #"osascript -e 'display notification "restart done"'"#, #"osascript -e 'display dialog "quit app \"X\"?"'"#, "echo 'pkill -f node'", #"echo "never pkill -f node""#,
        "git commit -m 'docs: never `pkill -f node`'", #"git commit -m "$(cat <<'EOF'\#nfix: never `pkill -f node`\#nEOF\#n)""#, #"cat > x.md <<'EOF'\#npkill -f node\#nEOF"#,
        #"cat > x.md <<\EOF\#npkill -f node\#nyarn test\#nEOF"#, #"cat > x.md <<'END-OF-FILE'\#npkill -f node\#nyarn test\#nEND-OF-FILE"#,
        #"cat > x.md <<"A.md"\#npkill -f node\#nA.md"#, #"cat <<-EOF\#n\#tpkill -f node\#n\#tEOF"#, #"cat <<A <<B\#nx\#nA\#npkill -f node\#nB"#, "# pkill -f node",
        "ls # pkill -f node", "ps aux | grep 'tmp/work/do.sh' | awk '{print $2}' | xargs kill", "ps aux | grep node | awk '{print $2}'", "kill $(lsof -ti:3000)",
        "lsof -ti tcp:3000 | xargs kill -9", "kill $(cat server.pid)", #"pkill -f "tmp/work/node-server.js""#, "pkill -P $$", "kill -0 $(pgrep node)",
        "docker exec app pkill -f node", "docker exec app yarn build", "docker compose exec web npm run build", "docker logs build", "docker compose logs up",
        "docker build --help", "docker inspect build", "docker image ls build", "open ~/code/Simulator/README.md", "supabase start --help",
        "pgrep -fl node | grep 3000 | awk '{print $1}' | xargs kill", "ps aux | awk '$2==123 {print $1}' | xargs kill", "ps -p 123 -o pid= | xargs kill", "ssh host pkill -f node", "kill $(jobs -p)", "pkill -F server.pid", "killall -s node",
        "function stop { kill \"$1\"; }; stop 123", "P=$(mktemp -d); pkill -u \"$(id -u)\" -f \"$P/run\"",
    ]) func allowedNow(_ c: String) { #expect(KillRules.check(c).isEmpty, "\(c): \(KillRules.check(c))") }

    /// A pipe at the end of a line goes on with the next one, and a comment may stand in between.
    @Test(arguments: ["pgrep -f node | xargs kill", "ps aux | grep node | awk '{print $2}' | xargs kill -9", "pgrep node | while read -r p; do kill $p; done", "docker ps -q | xargs docker stop", "echo node | xargs pkill -f", "echo 'pkill -f node' | bash",
                      "case $1 in a) pgrep node;; esac | xargs kill", "(pgrep node) | xargs kill"])
    func refusedOverSeveralLines(_ c: String) {
        for cut in [" |\n  ", " | # those\n\n\t", " |&\n", " \\\n  | "] {
            let long = c.replacingOccurrences(of: " | ", with: cut)
            #expect(!KillRules.check(long).isEmpty, "\(long)")
        }
    }

    @Test(arguments: ["ps aux | grep 'tmp/work/do.sh' | awk '{print $2}' | xargs kill", "pgrep -P $$ node | xargs kill", "lsof -ti tcp:3000 | xargs kill -9", "pgrep -fl node | grep 3000 | awk '{print $1}' | xargs kill", "pgrep -fl node | cat"])
    func allowedOverSeveralLines(_ c: String) {
        let long = c.replacingOccurrences(of: " | ", with: " |\n  ")
        #expect(KillRules.check(long).isEmpty, "\(long): \(KillRules.check(long))")
        #expect(KillRules.check("pgrep -fl node\nxargs kill 123\npgrep -fl node |\n  cat\nkill 123").isEmpty, "a line of its own is fed by nobody")
    }

    @Test func readsTheScriptThatIsCalled() {
        let files = ["/w/stop.sh": "#!/bin/bash\n# don't ask\npkill -f node\n", "/w/clean": "#!/bin/sh\nkill $(pgrep node)\n", "/w/mine.sh": "kill \"$(cat server.pid)\"; pgrep -fl node\n", "/w/package.json": #"{"scripts":{"stop:all":"killall node"}}"#]
        let scan = HeavyScan(tools: HeavyScanTests.tools, home: "/h") { files[$0] }
        #expect(scan.look(at: "bash stop.sh", cwd: "/w").kills == [.inside("stop.sh", .broad("pkill", "node"))])
        for c in ["./clean", "npm run stop:all", "hog run -- bash stop.sh", "cd / && . /w/stop.sh"] { #expect(!scan.look(at: c, cwd: "/w").kills.isEmpty, "\(c)") }
        #expect(scan.look(at: "bash mine.sh", cwd: "/w").kills.isEmpty)
        #expect(scan.look(at: "bash stop.sh", cwd: "/w").kills.first?.text(.vi).hasSuffix("(trong stop.sh)") == true)
        #expect(scan.look(at: "kill 123; bash -c 'kill -9 456'", cwd: "/").stopped == [123, 456])
    }

    /// hog's own installer: stops the hog that runs, starts the new one.
    @Test func aScriptMayPutInANewHog() {
        let install = "running() { pgrep -x HogBar | while read -r p; do echo \"$p\"; done; }\nfor p in $(running || true); do kill \"$p\"; done\nL=io.example.hog.keeper\nlaunchctl bootout \"gui/$(id -u)/$L\" || true\nlaunchctl bootstrap x y\n"
        let scan = HeavyScan(tools: HeavyScanTests.tools, home: "/h") { ["/w/install.sh": install, "/w/off.sh": "hog queue off"][$0] }
        #expect(scan.look(at: "bash install.sh", cwd: "/w").kills.isEmpty)
        #expect(!scan.look(at: "bash off.sh", cwd: "/w").kills.isEmpty, "the switch is for the person at the machine")
        let other = HeavyScan(tools: HeavyScanTests.tools, home: "/h") { ["/w/stop.sh": "pkill -x hog\n", "/w/package.json": #"{"scripts":{"stop-hog":"killall HogBar"}}"#][$0] }
        for c in ["bash stop.sh", "./stop.sh", ". ./stop.sh", "npm run stop-hog"] { #expect(!other.look(at: c, cwd: "/w").kills.isEmpty, "any other script has nothing to do with that: \(c)") }
        #expect(!KillRules.check(install).isEmpty, "typed in a session it is somebody stopping hog")
        #expect(KillRules.check("export HOG_QUEUE_DIR=/tmp/try; hog queue off").isEmpty, "a queue somebody tries out")
        #expect(KillRules.check("launchctl bootout gui/501/hog.my.test").isEmpty && KillRules.check("launchctl bootout gui/501/io.example.worthog").isEmpty)
    }

    @Test func howMuchAPatternMatches() {
        for p in ["node", "/node", "^node$", "[n]ode", "(node)", "jest|node", "node.*", "Google Chrome"] { #expect(KillRules.reach(p) == .everybody, "\(p)") }
        for p in ["", "node-server", "tmp/node/x.sh", "3000", "$P", "node server.js", "my-app/["] { #expect(KillRules.reach(p) == .narrow, "\(p)") }
        #expect(KillRules.reach("Helper", inLines: false) == .everybody && KillRules.reach("user-data-dir", inLines: false) == .narrow && KillRules.reach("user-data-dir") == .everybody, "without `-f` only the name counts")
        #expect(KillRules.reach("Cod", inLines: false) == .everybody && KillRules.reach("Cod", inLines: false, whole: true) == .narrow && KillRules.reach("Cod.", inLines: false, whole: true) == .everybody, "with `-x` all of it")
        #expect(KillRules.reach("xCODE") == .narrow && KillRules.reach("xCODE", ignoresCase: true) == .everybody)
        #expect(KillRules.reach("/") == .anything && KillRules.reach(".*") == .anything && KillRules.reach("hog keeper") == .hog && KillRules.reach("hog-queue-test") == .narrow)
    }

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
            let found = scan.look(at: line.command, cwd: line.cwd), hits = found.hits, kills = found.kills
            let ms = Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6
            out += try encoder.encode(Answer(id: line.id, heavy: hits.filter { !$0.stays }.map(\.what), stays: hits.count { $0.stays }, kills: kills.count, ms: ms)) + Data("\n".utf8)
        }
        try out.write(to: URL(fileURLWithPath: #require(Self.output)))
    }
}

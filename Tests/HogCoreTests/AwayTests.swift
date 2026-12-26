import Foundation
import Testing
@testable import HogCore

/// Building an app, or starting a simulator, is felt by whoever sits at the machine. A session that works on its own leaves that for when nobody is there, and hears so at once.
@Suite struct AwayTests {
    static let utc: Calendar = { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(secondsFromGMT: 0)!; return c }()
    /// Monday, 7 January 2030, and so many days later.
    static func at(_ hhmm: String, day: Int = 0) -> Date {
        let p = hhmm.split(separator: ":").compactMap { Double($0) }
        return Date(timeIntervalSince1970: 1_893_974_400 + (Double(day) * 24 + p[0] + p[1] / 60) * 3600)
    }
    /// Monday to Friday, at noon and from a quarter past seven until the morning.
    static let policy: QueuePolicy = { var p = QueuePolicy(); p.awayHours = .init(days: [1, 2, 3, 4, 5], ranges: [["11:20", "12:25"], ["19:15", "07:45"]], idleMinutes: 5); return p }()

    private func said(_ hhmm: String, day: Int = 0, untouched: Double? = 9999, _ lang: Lang = .en) -> String? { Self.policy.presence(at: Self.at(hhmm, day: day), untouchedS: untouched, calendar: Self.utc)?.text(lang) }

    @Test func theClockAndTheKeyboardSayWhetherSomebodyIsThere() {
        #expect(Self.utc.component(.weekday, from: Self.at("00:00")) == 2, "a Monday")
        for (hhmm, day, isAway) in [("11:19", 0, false), ("11:20", 0, true), ("12:24", 0, true), ("12:25", 0, false), ("19:14", 0, false), ("19:15", 0, true), ("23:59", 0, true), ("00:00", 0, true), ("07:44", 0, true), ("07:45", 0, false),
                                    ("03:00", 5, true), ("15:00", 5, true), ("15:00", 6, true), ("15:00", 7, false)] {
            #expect((said(hhmm, day: day) == nil) == isAway, "\(hhmm), \(day) days later: \(said(hhmm, day: day) ?? "nobody")")
        }
        #expect(said("20:00", untouched: 299) != nil && said("20:00", untouched: 300) == nil && said("15:00", day: 5, untouched: 1) != nil, "at any hour not while somebody works at it")
        #expect(said("20:00", untouched: nil) == nil && said("14:00", untouched: nil) != nil, "where that cannot be measured, the clock decides")
        #expect(QueuePolicy().presence(at: Self.at("14:00"), untouchedS: 0) == nil, "nobody has said when that is: then nothing waits for it")
    }

    @Test func itSaysWhenItIsGoingToStart() {
        #expect(said("09:30") == "kept for when nobody is at the machine: it starts by itself from 11:20, once keyboard and mouse have been still for 5 min")
        #expect(said("14:00", .vi) == "để lúc không ai ngồi máy: tự chạy từ 19:15, khi bàn phím và chuột im 5 phút")
        #expect(said("20:00", untouched: 3, .vi) == "để lúc không ai ngồi máy: tự chạy khi bàn phím và chuột im 5 phút")
        var p = Self.policy
        p.awayHours?.ranges = [["11:20", "12:25"]]
        func from(_ hhmm: String, _ day: Int) -> WaitReason? { p.presence(at: Self.at(hhmm, day: day), untouchedS: 0, calendar: Self.utc) }
        #expect(from("14:00", 0) == .present(from: "11:20", inDays: 1, idleMinutes: 5) && from("14:00", 0)?.text(.vi).contains("từ 11:20 ngày mai") == true)
        #expect(from("14:00", 4) == .present(from: "00:00", inDays: 1, idleMinutes: 5), "a Saturday has no such hours: it is one from its beginning")
        p.awayHours = .init(days: Array(0...6), ranges: [])
        #expect(from("14:00", 0) == .present(from: nil, inDays: nil, idleMinutes: 5) && from("14:00", 0)?.text(.en) == "kept for when nobody is at the machine, and the settings have no such hour (awayHours)", "never, by the clock: and says so")
        #expect(from("14:00", 0)?.text(.vi).contains("không có giờ nào như vậy") == true)
    }

    @Test func theSettingsMayLeaveMostOfItOut() throws {
        let p = QueuePolicy.load(environment: ["HOG_QUEUE_POLICY": #"{"awayHours":{"days":[1],"ranges":[["19:15","07:45"]]}}"#])
        #expect(p.warning == nil && p.policy.awayHours == .init(days: [1], ranges: [["19:15", "07:45"]], idleMinutes: 5))
        #expect(QueuePolicy.load(environment: ["HOG_QUEUE_POLICY": "{}"]).policy.awayHours == nil)
        for (written, read) in [("7:45", "07:45"), ("09:05", "09:05"), ("0:00", "00:00"), ("24:00", "24:00")] {
            let p = QueuePolicy.load(environment: ["HOG_QUEUE_POLICY": #"{"awayHours":{"ranges":[["\#(written)","23:00"]]},"busyHours":{"days":[1],"ranges":[["\#(written)","23:00"]]}}"#])
            #expect(p.warning == nil && p.policy.awayHours?.ranges == [[read, "23:00"]] && p.policy.busyHours.ranges == [[read, "23:00"]], "\(written): they are compared as text")
        }
        for bad in [#"["19:15"]"#, #"["7h45","23:00"]"#, #"["7:5","23:00"]"#, #"["24:01","23:00"]"#, #"["-1:00","23:00"]"#, #"["19:60","23:00"]"#, "[]"] {
            let p = QueuePolicy.load(environment: ["HOG_QUEUE_POLICY": #"{"awayHours":{"ranges":[\#(bad)]}}"#])
            #expect(p.policy.awayHours == nil && p.warning?.contains("not a pair of times") == true, "\(bad): \(p.warning ?? "")")
        }
        for bad in [[["x", "y"]], [["19:15"]], [[]]] { #expect({ var p = Self.policy; p.awayHours?.ranges = bad; return p.presence(at: Self.at("14:00"), untouchedS: 9999, calendar: Self.utc) }() != nil) }
    }

    /// It stands in no line: it keeps nobody back, and takes nobody's turn.
    @Test func whoWaitsForThatIsInNobodysWay() {
        let now = 1e9, limits = { var l = QueuePolicy().busy; l.othersFirst = true; return l }()
        func t(_ id: Int32, ago: Double, rank: Int, _ later: Bool = false) -> Ticket { var t = Ticket(id: id, rank: rank, at: now - ago * 1000, ram: 1, name: "c\(id)", beat: now, by: "hog"); t.untilAway = later ? true : nil; return t }
        let later = t(1, ago: 9000, rank: 4, true), other = t(2, ago: 100, rank: 4), all = [later, other]
        #expect(Admission.waiting(all).map(\.id) == [2] && Admission.untilAway(all).map(\.id) == [1])
        let machine = MachineState(totalGb: 16, freePct: 80, pressure: 1, cpuIdlePct: 100)
        #expect(Admission.decide(other, among: all, machine: machine, policy: QueuePolicy(), mode: .busy, limits: limits, now: now) == nil)
        #expect(Admission.first(all, machine: machine, limits: limits, now: now)?.id == 2)
        var courtesy = Courtesy(), head: Courtesy.Head? = .init(since: now - Courtesy.turnMs, beat: now)
        #expect(courtesy.rank(1, me: 2, isBehind: true, among: all, head: &head, now: now) == 1, "the turn is that of one that can use it")
        let seen = QueueOverview.make(tickets: all, machine: machine, policy: QueuePolicy(), at: Date(timeIntervalSince1970: now / 1000), lang: .en)
        #expect(seen.waiting.map(\.id) == [2, 1] && seen.waiting.map(\.state) == [.waiting(position: 1), .waiting(position: 2)], "but whoever looks at the queue sees it")
    }

    // MARK: which commands

    static let felt = ["xcodebuild -workspace a.xcworkspace -scheme A build", "xcodebuild", "xcodebuild clean build", "xcodebuild -scheme A clean test", "xcrun simctl boot 'iPhone 17'", "xcrun simctl bootstatus ABC -b", "open -a Simulator",
                       "osascript -e 'tell application \"Simulator\" to activate'", "emulator -avd Pixel", "maestro start-device --platform ios", "maestro start-device --platform=android", "./gradlew assembleRelease",
                       "cd android && ./gradlew :app:bundleRelease", "gradle build", "npx expo run:ios --device", "yarn expo start --ios", "npx expo start -c -a", "npx expo --ios", "yarn react-native run-android", "npx react-native build-ios --mode Release",
                       "npx detox build -c ios.sim", "bundle exec fastlane beta", "eas build -p ios --local", "npx --yes eas-cli@latest build --local -p ios", "node /x/node_modules/eas-cli/bin/run build --local",
                       "node node_modules/expo/bin/cli run:ios", "node node_modules/@expo/cli/build/bin/cli run:android", "node node_modules/react-native/cli.js run-ios", "flutter build ios", "flutter -d x run",
                       "cat > b.sh <<'E'\nboot() { xcrun simctl boot \"$1\"; }\nboot x\nE\nbash b.sh"]
    static let notFelt = ["yarn jest", "swift build", "swift test", "npx expo export", "npx expo export --platform ios", "npx expo start", "npx expo start -c", "npx react-native bundle", "flutter test", "./gradlew lint", "./gradlew clean", "gradle test",
                          "xcrun simctl list", "xcrun simctl bootstatus ABC", "xcrun simctl shutdown all", "xcodebuild -version", "xcodebuild clean", "xcodebuild -scheme A clean", "xcodebuild -resolvePackageDependencies -scheme A",
                          "xcodebuild -exportArchive -archivePath a.xcarchive", "xcrun --find xcodebuild", "xcrun -f xcodebuild", "eas build -p ios", "npx eas-cli update --branch preview", "fastlane match", "maestro --device X test a.yaml",
                          "osascript -e 'display notification \"Simulator\"'", "yarn tsc"]

    /// What whoever sits at the machine would feel of a line, by family.
    private func feels(_ c: String, files: [String: String] = [:], isOn: Bool = false) -> [String] { HeavyScanTests().scan(files: files).look(at: c, cwd: "/w").felt { isOn }.map(\.family) }

    @Test(arguments: felt) func anAppThatIsBuiltAndASimulatorAreFelt(_ c: String) { #expect(!feels(c).isEmpty, "\(c)") }
    @Test(arguments: notFelt) func testsAndBundlesAreNot(_ c: String) { #expect(feels(c).isEmpty, "\(c): \(feels(c))") }

    /// `build:ios` counts as a build of web pages by its name, and once. What it does is still what decides here.
    @Test(arguments: ["yarn build:ios", "npm run build:ios", "node --run build:ios", "yarn e2e:ios", "yarn ios", "yarn check"]) func aPackageScriptIsWhatItDoes(_ c: String) {
        let files = ["/w/package.json": #"{"scripts":{"build:ios":"xcodebuild -scheme A","e2e:ios":"xcrun simctl boot x && maestro test e2e","ios":"expo start --ios","check":"tsc && yarn build:ios","build":"vite build"}}"#]
        #expect(!feels(c, files: files).isEmpty, "\(c)")
        #expect(feels("yarn build", files: files).isEmpty && HeavyScanTests().hits("yarn build:ios", cwd: "/w", files: files).map(\.what) == ["yarn build:ios"], "one command, counted once")
        #expect(feels("yarn e2e:ios", files: files, isOn: true).isEmpty, "it is on already: nothing starts")
    }

    /// A library of functions, one of which starts a simulator, is read by many that never call that one. They need a turn at the most; nobody is refused, or sent away for hours, on a guess.
    @Test func aFunctionThatNobodyCallsIsNoReasonToWait() {
        let files = ["/w/lib.sh": "boot() { xcrun simctl boot x; }\nmake_app() { xcodebuild build; }\ntidy() { ls films; }\n"]
        for c in [". ./lib.sh; tidy", "source ./lib.sh && ls", "bash lib.sh"] {
            let found = HeavyScanTests().scan(files: files).look(at: c, cwd: "/w")
            #expect(found.felt { false }.isEmpty && !found.hits.contains(where: \.stays), "\(c): \(found.hits)")
        }
        #expect(feels(". ./lib.sh; boot", files: files) == ["ios-simulator"] && feels(". ./lib.sh; make_app", files: files) == ["xcode"])
        // Nor is what one of them leaves for later.
        let nightly = ["/w/lib.sh": "nightly() { hog run --when-away -- yarn e2e; }\nls films\n"]
        func later(_ c: String) -> String? { HeavyScanTests().scan(files: nightly).look(at: c, cwd: "/w").later }
        #expect(later("bash lib.sh") == nil && later(". ./lib.sh; ls") == nil && later(". ./lib.sh; nightly") == "yarn e2e")
    }

    /// Scripts that pass on whatever they are given, and leave it for later only when they are told to.
    static let toldTo = ["co=(--ram \"${R:-4}\")\n[ -n \"${LATER:-}\" ] && co+=(--when-away)\nexec ./box heavy \"${co[@]}\" -- \"$@\"\n",
                         "co=(--ram 4)\nif [ -n \"$LATER\" ]; then\n  co+=(--when-away)\nfi\n./box heavy \"${co[@]}\" -- \"$@\"\n",
                         "case \"${LATER:-}\" in 1) co+=(--when-away) ;; esac\n./box heavy \"${co[@]}\" -- \"$@\"\n",
                         "while :; do\n  case \"$1\" in\n    --alone) co+=(--alone); shift ;;\n    --later) co+=(--when-away); shift ;;\n    *) break ;;\n  esac\ndone\n./box heavy \"${co[@]}\" -- \"$@\"\n",
                         "[[ $LATER ]] && f=--when-away\n./box heavy --ram 3 $f -- \"$@\"\n", "(( LATER )) &&\n  # tonight\n  f=\"--ram 3 --when-away\"\n./box heavy $f -- \"$@\"\n",
                         "[ \"$1\" = --later ] && { l=1; shift; }\n./box heavy ${l:+--when-away} -- \"$@\"\n", "f=\"--ram 3\"\n[ -n \"$LATER\" ] && f=\"$f --when-away\"\nall=\"$f --alone\"\n./box heavy $all -- \"$@\"\n",
                         "if grep -q later mode; then exec ./box heavy --when-away -- \"$@\"; else exec ./box heavy -- \"$@\"; fi\n",
                         "test -n \"$LATER\" && exec ./box heavy --when-away -- \"$@\"\nexec ./box heavy -- \"$@\"\n", "[ -z \"$LATER\" ] || exec hog run --when-away -- \"$@\"\nexec hog run -- \"$@\"\n",
                         "later() { ./box heavy --when-away -- \"$@\"; }\nif command -v away; then later \"$@\"; else ./box heavy -- \"$@\"; fi\n", "[ -e tonight ] && bash later.sh \"$@\"\n./box heavy -- \"$@\"\n",
                         "ls | while read -r x; do ./box heavy --when-away -- yarn e2e \"$x\"; done\n./box heavy -- \"$@\"\n",
                         // What asks may look like many things.
                         "LC_ALL=C /usr/bin/grep -q later mode && f=--when-away\n./box heavy $f -- \"$@\"\n", "git diff --quiet && f=--when-away\n./box heavy $f -- \"$@\"\n", "{ [ -n \"$LATER\" ]; } && f=--when-away\n./box heavy $f -- \"$@\"\n",
                         "[[ $1 =~ (a|b) ]] && f=--when-away\n./box heavy $f -- \"$@\"\n", "[[ $A || $B ]] && f=--when-away\n./box heavy $f -- \"$@\"\n", "[ -n \"$A\" ] || [ -n \"$B\" ] && f=--when-away\n./box heavy $f -- \"$@\"\n",
                         "[ -n \"$A\" ] && cd app && f=--when-away\n./box heavy $f -- \"$@\"\n", "[ -n \"$LATER\" ] && for n in 1 2; do ./box heavy --when-away -- \"$@\" $n; done\n./box heavy -- \"$@\"\n",
                         "[ -n \"$A\" ] && if [ -d out ]; then ls; fi && f=--when-away\n./box heavy $f -- \"$@\"\n", "[ -n \"$A\" ] || [[ $B && $C ]] && f=--when-away\n./box heavy $f -- \"$@\"\n"]
    /// Scripts that leave something for later whatever happens.
    static let always = ["exec ./box heavy --when-away -- \"$@\"\n", "cd app && mkdir -p out && ./box heavy --when-away -- \"$@\"\n", "cd app || exit 1; ./box heavy --when-away -- \"$@\"\n", "for n in 1 2; do ./box heavy --when-away -- \"$@\" $n; done\n",
                         "[ -d out ] || mkdir out\n./box heavy --when-away -- \"$@\" || exit 1\n", "if [ ! -d out ]; then mkdir out; else rm -r out/*; fi\n./box heavy --when-away -- \"$@\"\n",
                         "while [ ! -e go ]; do sleep 1; done; ./box heavy --when-away -- \"$@\"\n", "case $R in 1) r=3 ;; *) r=4 ;; esac\n./box heavy --ram $r --when-away -- \"$@\"\n",
                         "case $R in\n1) r=3 ;;\nesac && ./box heavy --when-away -- \"$@\"\n", "if ./box heavy --when-away -- \"$@\"; then echo done; fi\n", "f=x; [ -n \"$F\" ] && f=$F\nf=--when-away\n./box heavy $f -- \"$@\"\n",
                         "r=3\n[ -n \"$R\" ] && r=$R\n./box heavy --ram \"$r\" --when-away -- \"$@\"\n", "later() { ./box heavy --when-away -- \"$@\"; }\nlater \"$@\"\n", "(cd app && ./box heavy --when-away -- \"$@\")\n", "bash later.sh \"$@\"\n",
                         // Something else in the same list hangs on a condition, and this does not.
                         "co=(--when-away)\n[ -n \"$Y\" ] && co+=(--yield)\n./box heavy \"${co[@]}\" -- \"$@\"\n", "co=(--ram 3)\n[ -n \"$Y\" ] && co+=(--yield)\nco+=(--when-away)\n./box heavy \"${co[@]}\" -- \"$@\"\n",
                         "[ -n \"$Y\" ] && f=--yield\nf=\"$f --when-away\"\n./box heavy $f -- \"$@\"\n", "f=--when-away\n[ -n \"$Y\" ] && f=\"$f --yield\"\n./box heavy $f -- \"$@\"\n", "l=1\n[ -n \"$Y\" ] && l=2\n./box heavy ${l:+--when-away} -- \"$@\"\n",
                         // One of the two always comes true.
                         "[ -d out ] || mkdir out && ./box heavy --when-away -- \"$@\"\n", "rm x || true && ./box heavy --when-away -- \"$@\"\n", "[ -d a ] && cd a || cd b && ./box heavy --when-away -- \"$@\"\n",
                         "later() { ./box heavy --when-away -- \"$@\"; }\n[ -n \"$A\" ] && later \"$@\"\nlater \"$@\"\n", "if for x in a b; do [ -e $x ]; done; then ls; fi\n./box heavy --when-away -- \"$@\"\n",
                         "for x in a b; do [ -e $x ] && continue; done && ./box heavy --when-away -- \"$@\"\n", "git fetch --quiet && ./box heavy --when-away -- \"$@\"\n", "cd app || [[ $A && $B ]] && ./box heavy --when-away -- \"$@\"\n",
                         "[ -n \"$A\" ] && f=--when-away\n./box heavy $f --when-away -- \"$@\"\n", "[ -d a ] && for x in 1 2; do ls $x; done\ntime for x in 1 2; do ./box heavy --when-away -- \"$@\"; done\n",
                         "t() { ./box heavy \"$@\"; }\n[ -n \"$A\" ] && f=--when-away\nt $f -- \"$@\"\nt --when-away -- \"$@\"\n"]

    /// hog works out no condition. A build it sees behind one is a build (`whatBuildsNothingThisTimeSaysSo`); but nobody's tests are kept until the evening because the script around them could do that too.
    @Test func aFlagBehindAConditionKeepsNobodyWaiting() throws {
        let later = ["/w/later.sh": "hog run --when-away -- \"$@\"\n"]
        func about(_ command: [String], _ files: [String: String]) -> Gate.About { Gate.about(command, cwd: "/w", scan: HeavyScanTests().scan(files: files), simulatorIsOn: { false }) }
        for script in Self.toldTo {
            let files = later.merging(["/w/turn.sh": script]) { a, _ in a }, call = "bash turn.sh yarn jest src/a.test.ts"
            #expect(HeavyScanTests().scan(files: files).look(at: call, cwd: "/w").later == nil, "\(script)")
            #expect(try answer(call, files: files) == .silent && answer(call, agent: "a1", files: files) == .silent, "\(script)")
            #expect(!about(["bash", "turn.sh", "yarn", "jest"], files).isForLater, "\(script)")
            // What would be felt is felt all the same.
            if !script.contains("shift") { #expect(feels("bash turn.sh xcodebuild build", files: files).first == "xcode", "\(script)") }
        }
        for script in Self.always {
            let files = later.merging(["/w/turn.sh": script]) { a, _ in a }
            #expect(HeavyScanTests().scan(files: files).look(at: "bash turn.sh yarn e2e", cwd: "/w").later?.hasPrefix("yarn e2e") == true, "\(script)")
            #expect(about(["bash", "turn.sh", "yarn", "e2e"], files).isForLater, "\(script)")
        }
        // Said here, for the script: then it is no question any more.
        #expect(HeavyScanTests().scan(files: ["/w/turn.sh": "co=(--ram 4)\n[ -n \"$Y\" ] && co+=(--yield)\nco+=(${LATER:+--when-away})\n./box heavy \"${co[@]}\" -- \"$@\"\n"]).look(at: "export LATER=1; bash turn.sh yarn e2e", cwd: "/w").later == "yarn e2e")
    }

    /// Functions that call each other, and leave something for later behind a condition: each is looked at twice at the most, or nothing would be left for what stands at the end.
    @Test func whatStandsBehindManySuchFunctionsIsStillSeen() {
        let names = (1...9).map { "f\($0)" }, web = names.map { "\($0)() { [ -n \"$A\" ] && hog run --when-away -- yarn e2e; \(names.joined(separator: "; ")); }\n" }.joined()
        let turn = "heavy() { if [ -n \"$L\" ]; then hog run --when-away -- \"$@\"; else hog run -- \"$@\"; fi; }\n" + (1...40).map { "g\($0)() { \(Array(repeating: "heavy yarn jest a\($0)", count: 6).joined(separator: "; ")); }\n" }.joined()
        let many = turn + "case $1 in\n" + (1...12).map { "\($0)) \((1...40).map { "g\($0)" }.joined(separator: "; ")) ;;\n" }.joined() + "esac\n"
        for script in [web + "[ -n \"$B\" ] && f1\nf1\n", many] {
            let found = HeavyScanTests().scan(files: ["/w/all.sh": script + "xcodebuild build\npkill -f node\n"]).look(at: "bash all.sh", cwd: "/w")
            #expect(!found.kills.isEmpty && found.felt { false }.map(\.family) == ["xcode"], "\(script.prefix(80))")
        }
    }

    /// Whoever types it in the line itself means this very command, behind a condition or not. Next to a heavy one the whole line waits: else that one would run, and this one hear in the middle that it may not.
    @Test func whatIsTypedInTheLineIsMeant() throws {
        for line in ["[ -d tools ] && ./box heavy --when-away -- yarn e2e", "if [ -f a ]; then hog run --when-away -- yarn e2e; fi", "command -v yarn && hog run --when-away -- yarn e2e", "yarn lint || hog run --when-away -- yarn e2e",
                     "yarn build\n[ -f dist/a ] && hog run --when-away -- yarn e2e", "later() { hog run --when-away -- \"$@\"; }; [ -n \"$X\" ] && later yarn e2e"] {
            #expect(HeavyScanTests().scan().look(at: line, cwd: "/w").later == "yarn e2e", "\(line)")
            guard case .enter(let e) = try answer(line) else { Issue.record("not held: \(line)"); continue }
            #expect(e.background && e.context?.contains("(yarn e2e)") == true && e.command.contains(" --when-away ") && e.command.hasSuffix(line), "\(e.command)")
        }
        // Not when it is only in a variable that a condition has set.
        #expect(HeavyScanTests().scan().look(at: "[ -n \"$LATER\" ] && f=--when-away; ./box heavy $f -- yarn e2e", cwd: "/w").later == nil)
    }

    @Test func whatIsInTheQueueAlreadyIsFoundToo() {
        #expect(feels("./box heavy --ram 3 -- xcodebuild build") == ["xcode"] && feels("hog run --ram 3 -- yarn jest").isEmpty)
        #expect(feels("cd app && nice ./box heavy --name 'a b' 'cd x && xcrun simctl boot y && yarn e2e'") == ["ios-simulator"])
        let found = HeavyScanTests().scan().look(at: "yarn jest; hog run -- xcodebuild build", cwd: "/w")
        #expect(found.hits.map(\.isQueued) == [false] && found.disturbing.map(\.isQueued) == [true])
    }

    /// Said in front of any command of the line, it goes for the rest of it.
    @Test func whatWasSaidIsHeard() {
        let now = Leave.asked("build it now")
        for said in ["./box heavy --asked 'build it now' -- xcodebuild build", "./box heavy --asked='build it now' -- xcodebuild build", "HOG_ASKED='build it now' hog run -- xcodebuild build", "export HOG_ASKED='build it now'\nhog run -- xcodebuild build",
                     "HOG_ASKED='build it now' xcodebuild build", "HOG_ASKED='build it now' cd ios && xcodebuild build", "export HOG_ASKED='build it now'; xcodebuild build", "env HUB_ASKED='build it now' xcodebuild build",
                     // Next to something else that was said, and next to what hog does not see: it goes for all of the line.
                     "HOG_NO_BUILD='only lists the films' ls && HOG_ASKED='build it now' xcodebuild build", "export HOG_ASKED='build it now'; yarn jest && perl build.pl", "HOG_ASKED='build it now' yarn jest && perl build.pl"] {
            let found = HeavyScanTests().scan().look(at: said, cwd: "/w")
            #expect(found.felt { false }.isEmpty && found.leave == now, "\(said): \(String(describing: found.leave))")
        }
        for short in ["chạy đi", "ok chạy", "go on", "build it > now"] { #expect(feels("HOG_ASKED='\(short)' xcodebuild build").isEmpty, "\(short): people do not say more than that") }
        for nothing in ["HOG_ASKED=yes xcodebuild build", "HOG_ASKED=12345678 xcodebuild build", "HOG_ASKED=' yes ' xcodebuild build", "HOG_ASKED='<what they said>' xcodebuild build", "HOG_ASKED=\"$THEIR_WORDS\" xcodebuild build", "HOG_ASKED=\"$A ${B}\" xcodebuild build", "HOG_ASKED='user: <what they said>' xcodebuild build", "(HOG_ASKED='build it now' cd ios) && xcodebuild build"] {
            #expect(feels(nothing) == ["xcode"], "\(nothing)")
        }
    }

    /// A script that could build, but does not this time. Not for a build that the line itself names.
    @Test func whatBuildsNothingThisTimeSaysSo() {
        let files = ["/w/app.sh": "if [ \"$1\" = build ]; then xcodebuild build; fi\nls films\n"]
        #expect(feels("bash app.sh films", files: files) == ["xcode"], "hog cannot tell")
        for c in ["HOG_NO_BUILD='only lists the films' bash app.sh films", "export HOG_NO_BUILD='only lists the films'; ./box heavy -- bash app.sh films", "./box heavy --no-build 'only lists the films' -- bash app.sh films"] {
            let found = HeavyScanTests().scan(files: files).look(at: c, cwd: "/w")
            #expect(found.felt { false }.isEmpty && found.leave == .noBuild("only lists the films"), "\(c)")
        }
        #expect(feels("HOG_NO_BUILD='only lists the films' xcodebuild build") == ["xcode"])
        // What the person asked for goes first, in whichever order it is said.
        for c in ["export HOG_ASKED='build it now'; export HOG_NO_BUILD='only lists the films'; xcodebuild build", "export HOG_NO_BUILD='only lists the films'; export HOG_ASKED='build it now'; xcodebuild build"] {
            #expect(feels(c).isEmpty && HeavyScanTests().scan().look(at: c, cwd: "/w").leave == .asked("build it now"), "\(c)")
        }
        // It does not say when the rest may run.
        #expect(HeavyScanTests().scan().look(at: "HOG_NO_BUILD='only lists the films' hog run --when-away -- yarn e2e", cwd: "/w").later == "yarn e2e")
        #expect(HeavyScanTests().scan().look(at: "HOG_ASKED='run it now' hog run --when-away -- yarn e2e", cwd: "/w").later == nil)
    }

    /// Scripts have variables of their own.
    @Test(arguments: ["LAST_ASKED='2026-01-01 10:00'", "QUESTIONS_ASKED=3", "CI_NO_BUILD=1", "x_ASKED='build it now'", "HOG_ASKED_AT='build it now'"]) func anotherVariableSaysNothingAboutIt(_ set: String) {
        let found = HeavyScanTests().scan().look(at: set + "; xcodebuild build", cwd: "/w")
        #expect(found.felt { false }.count == 1 && found.leave == nil && found.mumbled == nil)
    }

    /// The turn that a script or a function asks for is its own.
    @Test func whatHasNoTurnNeedsOne() {
        let asks = "hog enter --for $$ --ram 1; yarn jest"
        for (c, files) in [("bash q.sh; yarn e2e", ["/w/q.sh": "work() { \(asks); }\nls\n"]), ("bash q.sh; yarn e2e", ["/w/q.sh": asks + "\n"]), (". ./q.sh; yarn e2e", ["/w/q.sh": "work() { \(asks); }\n"])] {
            #expect(HeavyScanTests().scan(files: files).look(at: c, cwd: "/w").hits.map(\.what).contains("yarn e2e"), "\(files)")
        }
        #expect(HeavyScanTests().scan().look(at: asks + "; yarn e2e", cwd: "/w").hits.isEmpty)
        let lib = ["/w/q.sh": "work() { hog enter --for $$ --ram 1; }\n", "/w/x.sh": ". ./q.sh\nwork\nyarn jest\n"]
        for c in ["bash -c 'hog enter --for $$ --ram 1; yarn jest'; yarn e2e", "bash <<'E'\nhog enter --for $$ --ram 1\nyarn jest\nE\nyarn e2e"] { #expect(HeavyScanTests().scan().look(at: c, cwd: "/w").hits.map(\.what) == ["yarn e2e"], "\(c)") }
        for c in [". ./q.sh; work; yarn e2e", ". ./q.sh; bash x.sh; work; yarn e2e"] { #expect(HeavyScanTests().scan(files: lib).look(at: c, cwd: "/w").hits.isEmpty, "\(c)") }
        #expect(!HeavyScanTests().scan(files: lib).look(at: ". ./q.sh; bash x.sh; yarn e2e", cwd: "/w").hits.isEmpty)
    }

    @Test func whatHogRunIsGiven() {
        func about(_ c: [String], files: [String: String] = [:], isOn: Bool = false) -> [String] {
            let a = Gate.about(c, cwd: "/w", scan: HeavyScanTests().scan(files: files), simulatorIsOn: { isOn })
            return [a.kind ?? "-", a.disturbs ? "felt" : "-"] + (a.isForLater ? ["later"] : [])
        }
        #expect(about(["xcodebuild", "build"]) == ["xcode:all", "felt"] && about(["yarn", "jest"]) == ["jest:all", "-"])
        #expect(about(["xcrun simctl boot x && yarn jest"]) == ["jest:all", "felt"] && about(["xcrun simctl boot x"]) == ["-", "felt"], "a simulator has no share of its own in the queue, but it is one of these")
        #expect(about(["xcrun simctl boot x && yarn jest"], isOn: true) == ["jest:all", "-"] && about(["xcrun simctl boot x && xcodebuild test"], isOn: true) == ["xcode:all", "felt"], "it is on already: nothing starts")
        // That nothing is built can be said of a script, and not of what is named right here.
        let script = ["/w/app.sh": "xcodebuild build\n"], named = { (c: [String]) in Gate.about(c, cwd: "/w", scan: HeavyScanTests().scan(files: script), simulatorIsOn: { false }).isNamed }
        #expect(named(["xcodebuild", "build"]) && named(["bash", "-c", "xcodebuild build"]) && named(["cd ios && xcodebuild build"]) && !named(["bash", "app.sh"]) && !named(["yarn", "jest"]) && named(["bash app.sh; xcodebuild build"]))
        // What asks for its turn itself gets none in there: the whole command has one, and runs through.
        let files = ["/w/all.sh": "yarn jest\n./box heavy --ram 6 -- xcodebuild build\n", "/w/later.sh": "yarn jest\nhog run --when-away -- yarn e2e\n"]
        #expect(about(["bash", "all.sh"], files: files) == ["jest:all", "felt"] && about(["bash", "later.sh"], files: files) == ["jest:all", "-", "later"])
    }

    // MARK: what a session hears

    /// At an hour when somebody is there (`isAway`: when nobody is), to a session opened in `folder`.
    private func answer(_ command: String, from folder: String = "/work/box/a", isAway: Bool = false, agent: String? = nil, input: [String: Any] = [:], isOn: Bool = false, box: GateTests.Box? = nil, files: [String: String] = [:]) throws -> GateAnswer {
        var gate = try (box ?? GateTests.Box()).gate(files: files)
        gate.policy.awayHours = .init(days: Array(0...6), ranges: isAway ? [["00:00", "24:00"]] : [], idleMinutes: 5)
        gate.policy.unattended = ["/work/box"]
        (gate.folders, gate.simulatorIsOn) = ({ [folder] }, { isOn })
        gate.probe = MachineProbe(["HOG_QUEUE_TEST": #"{"freePct":80,"cpuIdle":100,"untouchedS":400}"#])
        return gate.answer(GateCall(command: command, cwd: "/w", agent: agent, input: input.merging(["command": command]) { a, _ in a }))
    }

    @Test func inTheBackgroundItWaitsAndTheSessionGoesOn() throws {
        for input in [[:], ["run_in_background": true]] as [[String: Any]] {
            guard case .enter(let e) = try answer("cd x && xcodebuild build", input: input) else { Issue.record("not held"); continue }
            #expect(e.background && e.command.contains(" --when-away ") && e.command.hasSuffix("\ncd x && xcodebuild build") && e.command.contains("--ram 6 "), "\(e.command)")
            #expect(e.context?.contains("kept for when nobody is at the machine") == true && e.context?.contains("HOG_ASKED=") == true, "\(e.context ?? "")")
        }
        guard case .enter(let queued) = try answer("./box heavy --ram 3 -- xcodebuild build") else { Issue.record("not held"); return }
        #expect(queued.background && queued.command == "./box heavy --ram 3 -- xcodebuild build" && queued.context?.contains("do not sit and wait") == true, "it is in the queue already, and waits there by itself")
        #expect(queued.context?.contains("or it runs twice. If that changes, stop this background task first") == true)
    }

    /// One turn is for the whole line, and nothing in it asks again: with the tests let in at once, the build next to them would run at once as well, whatever it says itself.
    @Test func aBuildNextToAnotherCommandTakesTheWholeLineWithIt() throws {
        let files = ["/w/package.json": #"{"scripts":{"build:ios":"xcodebuild -scheme A"}}"#]
        for (command, folder) in [("yarn jest && ./box heavy --ram 1 -- xcodebuild build", "/work/box/a"), ("yarn jest; hog run --when-away -- xcodebuild build", "/work/box/a"), ("yarn jest; hog run --when-away -- yarn e2e", "/work/app"),
                                  ("yarn build:ios", "/work/box/a")] {
            guard case .enter(let e) = try answer(command, from: folder, files: files) else { Issue.record("not held: \(command)"); continue }
            #expect(e.background && e.command.contains(" --when-away ") && e.command.hasSuffix("\n" + command) && e.context != nil, "\(e.command)")
        }
    }

    /// Whoever leaves something for later hears when that is, and does not sit in front of it, whoever it is.
    @Test func whatIsLeftForLaterWaitsInTheBackground() throws {
        guard case .enter(let e) = try answer("hog run --when-away -- yarn e2e", from: "/work/app") else { Issue.record("not held"); return }
        #expect(e.background && e.command == "hog run --when-away -- yarn e2e" && e.context?.contains("(yarn e2e)") == true, "\(e)")
        #expect(try answer("hog run --when-away -- yarn e2e", from: "/work/app", isAway: true) == .silent)
    }

    /// `cd` does not pass it on, so the gate does.
    @Test func whatWasSaidReachesACommandThatAsksItself() throws {
        guard case .enter(let e) = try answer("HOG_ASKED='build it now' cd ios && ./box heavy -- xcodebuild build") else { Issue.record("not passed on"); return }
        #expect(!e.background && e.context == nil && e.command == "export HOG_ASKED='build it now'\nHOG_ASKED='build it now' cd ios && ./box heavy -- xcodebuild build", "\(e.command)")
        #expect(try answer("HOG_ASKED='build it now' ./box heavy -- xcodebuild build") == .silent && answer("export HOG_ASKED='build it now'; ./box heavy -- xcodebuild build") == .silent, "these hear it themselves")
        #expect(try answer("HOG_ASKED='build it now' cd ios && ./box heavy -- yarn jest") == .silent, "nobody would feel that")
    }

    /// Called again in the same words, it would only be refused in the same words.
    @Test func whatSaysNothingIsPointedOut() throws {
        for (command, name) in [("HOG_ASKED=yes xcodebuild build", "HOG_ASKED"), ("export HOG_NO_BUILD=1; bash -c 'xcodebuild build'", "HOG_NO_BUILD"), ("HOG_ASKED='<what they said>' xcodebuild build", "HOG_ASKED")] {
            guard case .enter(let e) = try answer(command) else { Issue.record("not held: \(command)"); continue }
            #expect(e.context?.contains("\(name) says nothing yet in this command") == true, "\(e.context ?? "")")
        }
        guard case .enter(let e) = try answer("xcodebuild build"), case .enter(let other) = try answer("HOG_NO_BUILD='only lists the films' xcodebuild build") else { Issue.record("not held"); return }
        #expect(e.context?.contains("says nothing yet") == false && e.context?.contains("does not count for this command") == false)
        #expect(other.context?.contains("HOG_NO_BUILD does not count for this command: the line itself calls it") == true, "\(other.context ?? "")")
    }

    /// The only way around the rule leaves a trace that the person at the machine reads.
    @Test func whatWasSaidIsWrittenDown() throws {
        guard case .enter(let e) = try answer("cd ios && HOG_ASKED='build it now' xcodebuild build") else { Issue.record("held"); return }
        #expect(e.command.contains(" --asked 'build it now' ") && !e.command.contains("--when-away"), "\(e.command)")
        guard case .enter(let unseen) = try answer("HOG_ASKED='build it now' yarn jest && perl build.pl") else { Issue.record("held"); return }
        #expect(unseen.command.contains(" --asked 'build it now' "), "whatever that program does, they said so: \(unseen.command)")
        let box = try GateTests.Box()
        func lines() -> [Substring] { ((try? String(contentsOfFile: box.log.file, encoding: .utf8)) ?? "").split(separator: "\n") }
        #expect(try answer("HOG_ASKED='show it to me' xcrun simctl boot x", box: box) == .silent, "a simulator that starts has no ticket")
        #expect(lines().count == 1 && lines()[0].contains(#""event":"leave""#) && lines()[0].contains(#""note":"asked: show it to me""#) && lines()[0].contains(#""why":"leave""#), "\(lines())")
        #expect(try answer("HOG_ASKED='show it to me' xcrun simctl boot x", isAway: true, box: box) == .silent && lines().count == 1, "nobody there: it would have started anyway")
    }

    @Test func whereItWouldKeepTheSessionWaitingItIsRefused() throws {
        for (command, agent) in [("xcodebuild build", "a1"), ("./box heavy --ram 3 -- xcodebuild build", "a1"), ("hog run --when-away -- yarn e2e", "a1"), ("xcrun simctl boot x", nil), ("bash -c 'xcrun simctl boot x; sleep 1'", nil),
                                 ("xcrun simctl boot x; ./box heavy -- xcodebuild build", nil)] as [(String, String?)] {
            guard case .deny(let why) = try answer(command, agent: agent) else { Issue.record("not refused: \(command)"); continue }
            #expect(why.contains("NOTHING was run") && why.contains("run --when-away -- <command>") && why.contains("export HOG_ASKED=") && why.contains("export HOG_NO_BUILD="), "\(why)")
            #expect(why.contains("tell the main session") == (agent != nil), "\(why)")
        }
        guard case .enter(let e) = try answer("xcodebuild build", agent: "a1", input: ["run_in_background": true]) else { Issue.record("not held"); return }
        #expect(e.background && e.command.contains(" --when-away "))
    }

    @Test func otherwiseNothingChanges() throws {
        let same: [(String, String, Bool, Bool)] = [("xcodebuild build", "/work/app", false, false), ("HOG_ASKED='build it now' xcodebuild build", "/work/box/a", false, false), ("xcodebuild build", "/work/box/a", true, false),
                                                    ("yarn jest", "/work/box/a", false, false), ("xcrun simctl boot x && yarn jest", "/work/box/a", false, true)]
        for (command, folder, isAway, isOn) in same {
            guard case .enter(let e) = try answer(command, from: folder, isAway: isAway, isOn: isOn) else { Issue.record("held back: \(command)"); continue }
            #expect(!e.command.contains("--when-away") && !e.background && e.context == nil, "\(command) in \(folder)")
        }
        #expect(try answer("xcrun simctl boot x", isOn: true) == .silent)
        #expect(try answer("./box heavy --ram 3 -- xcodebuild build", from: "/work/app") == .silent)
        #expect(try answer("ls") == .silent)
    }
}

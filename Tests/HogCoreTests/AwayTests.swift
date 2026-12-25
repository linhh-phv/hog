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
        #expect(from("14:00", 0) == .present(from: nil, inDays: 0, idleMinutes: 5), "never, by the clock")
    }

    @Test func theSettingsMayLeaveMostOfItOut() throws {
        let p = QueuePolicy.load(environment: ["HOG_QUEUE_POLICY": #"{"awayHours":{"days":[1],"ranges":[["19:15","07:45"]]}}"#])
        #expect(p.warning == nil && p.policy.awayHours == .init(days: [1], ranges: [["19:15", "07:45"]], idleMinutes: 5))
        #expect(QueuePolicy.load(environment: ["HOG_QUEUE_POLICY": "{}"]).policy.awayHours == nil)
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

    static let felt = ["xcodebuild -workspace a.xcworkspace -scheme A build", "xcodebuild", "xcrun simctl boot 'iPhone 17'", "open -a Simulator", "emulator -avd Pixel", "./gradlew assembleRelease", "cd android && ./gradlew :app:bundleRelease",
                       "gradle build", "npx expo run:ios --device", "yarn react-native run-android", "eas build -p ios --local", "flutter build ios", "flutter -d x run",
                       "cat > b.sh <<'E'\nboot() { xcrun simctl boot \"$1\"; }\nboot x\nE\nbash b.sh"]
    static let notFelt = ["yarn jest", "swift build", "swift test", "npx expo export", "npx react-native bundle", "flutter test", "./gradlew lint", "gradle test", "xcrun simctl list", "xcodebuild -version", "eas build -p ios", "yarn tsc"]

    @Test(arguments: felt) func anAppThatIsBuiltAndASimulatorAreFelt(_ c: String) { #expect(HeavyScanTests().hits(c).contains { $0.disturbs }, "\(c)") }
    @Test(arguments: notFelt) func testsAndBundlesAreNot(_ c: String) { #expect(!HeavyScanTests().hits(c).contains { $0.disturbs }, "\(c)") }

    @Test func whatIsInTheQueueAlreadyIsFoundToo() {
        func felt(_ c: String) -> [String] { HeavyScanTests().scan().look(at: c, cwd: "/").disturbing.map(\.family) }
        #expect(felt("./box heavy --ram 3 -- xcodebuild build") == ["xcode"] && felt("hog run --ram 3 -- yarn jest").isEmpty)
        #expect(felt("cd app && nice ./box heavy --name 'a b' 'cd x && xcrun simctl boot y && yarn e2e'") == ["ios-simulator"])
        for said in ["./box heavy --asked 'build it now, please' -- xcodebuild build", "hog run --when-away -- xcodebuild build", "HOG_ASKED='build it now' hog run -- xcodebuild build", "export HOG_ASKED='build it now'\nhog run -- xcodebuild build"] {
            #expect(felt(said).isEmpty, "\(said)")
        }
        #expect(felt("HOG_ASKED=yes hog run -- xcodebuild build") == ["xcode"], "a word like that says nothing")
        #expect(HeavyScanTests().hits("HOG_ASKED='build it now' xcodebuild build").first?.asked == "build it now")
    }

    @Test func whatHogRunIsGiven() {
        func about(_ c: [String], isOn: Bool = false) -> [String] { let a = Gate.about(c, cwd: "/", scan: HeavyScanTests().scan(), simulatorIsOn: { isOn }); return [a.kind ?? "-", a.disturbs ? "felt" : "-"] }
        #expect(about(["xcodebuild", "build"]) == ["xcode:all", "felt"] && about(["yarn", "jest"]) == ["jest:all", "-"])
        #expect(about(["xcrun simctl boot x && yarn jest"]) == ["jest:all", "felt"] && about(["xcrun simctl boot x"]) == ["-", "felt"], "a simulator has no share of its own in the queue, but it is one of these")
        #expect(about(["xcrun simctl boot x && yarn jest"], isOn: true) == ["jest:all", "-"] && about(["xcrun simctl boot x && xcodebuild test"], isOn: true) == ["xcode:all", "felt"], "it is on already: nothing starts")
    }

    // MARK: what a session hears

    /// At an hour when somebody is there (`isAway`: when nobody is), to a session opened in `folder`.
    private func answer(_ command: String, from folder: String = "/work/box/a", isAway: Bool = false, agent: String? = nil, input: [String: Any] = [:], isOn: Bool = false) throws -> GateAnswer {
        var gate = try GateTests.Box().gate()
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
    }

    @Test func whereItWouldKeepTheSessionWaitingItIsRefused() throws {
        for (command, agent) in [("xcodebuild build", "a1"), ("./box heavy --ram 3 -- xcodebuild build", "a1"), ("xcrun simctl boot x", nil), ("bash -c 'xcrun simctl boot x; sleep 1'", nil)] as [(String, String?)] {
            guard case .deny(let why) = try answer(command, agent: agent) else { Issue.record("not refused: \(command)"); continue }
            #expect(why.contains("NOTHING was run") && why.contains("run --when-away -- <command>") && why.contains("HOG_ASKED="), "\(why)")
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

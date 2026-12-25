import Foundation
import Testing
@testable import HogCore

/// What a press in the menu leads to and what is said about it; and the line that says that the queue on show is not the queue as it is.
@Suite struct MenuPressTests {
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    func at(_ s: Double) -> Date { now.addingTimeInterval(s) }

    // MARK: the queue cannot be seen

    @Test func whatIsWrongWithTheQueueIsSaidOnceThereWasTimeForIt() {
        func find(last: Double?, unreadable: Bool = false, keeper: Bool = false) -> QueueTrouble? { .find(lastLook: last.map(at), since: now, unreadable: unreadable, keeperDown: keeper, at: at(10)) }
        #expect(find(last: 9) == nil && find(last: 5) == .old(at(5)) && find(last: nil) == .never)
        #expect(find(last: 9, unreadable: true, keeper: true) == .unreadable && find(last: 9, keeper: true) == .keeperDown && find(last: 5, keeper: true) == .old(at(5)), "the worst of them")
        #expect(QueueTrouble.find(lastLook: nil, since: now, unreadable: false, keeperDown: false, at: at(4)) == nil)
        #expect(QueueTrouble.find(lastLook: at(-3600), since: now, unreadable: false, keeperDown: false, at: at(0.1)) == nil, "the machine slept: the look that begins now is not late")
    }

    @Test func aQueueNobodyCanReadIsNotAnEmptyOne() throws {
        func menu(_ trouble: QueueTrouble?, _ lang: Lang = .vi) -> MenuQueue { MenuModel.make(scan: nil, queue: QueueOverview(), trouble: trouble, at: now, lang: lang).queue }
        #expect(menu(nil).trouble == nil && menu(nil).emptyText == "Không có job nặng nào.")
        for trouble in [QueueTrouble.never, .old(now), .unreadable] {
            for lang in Lang.allCases { #expect(menu(trouble, lang).emptyText == nil && menu(trouble, lang).trouble?.lead?.isEmpty == false, "\(trouble)") }
        }
        #expect(menu(.keeperDown).trouble?.lead == "hog keeper không chạy" && menu(.keeperDown).emptyText != nil, "the queue goes on without it")
    }

    @Test func aFolderThatCannotBeReadIsNoticed() async throws {
        let dir = NSTemporaryDirectory() + "hog-unreadable-\(UUID().uuidString)"
        defer { chmod(dir, 0o700); try? FileManager.default.removeItem(atPath: dir) }
        let watch = QueueWatch(environment: ["HOG_QUEUE_DIR": dir, "HOG_QUEUE_LOG": dir + "-log", "HOG_QUEUE_POLICY": "{}", "HOG_QUEUE_TEST": #"{"freePct":50,"cpuIdle":90}"#])
        #expect(await !watch.look(lang: .vi).unreadable, "not there: nobody has queued anything yet")
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        #expect(await !watch.look(lang: .vi).unreadable)
        chmod(dir, 0)
        #expect(await watch.look(lang: .vi).unreadable)
    }

    // MARK: a job

    func command(_ state: QueueOverview.Command.State, wanted: Bool = false) -> QueueOverview.Command {
        var c = QueueOverview.Command(id: 7, name: "jest", place: "web-app", state: state, askedGb: 2, usedGb: state == .running ? 1.2 : nil, since: now)
        (c.isWanted, c.tool) = (wanted, "Jest")
        return c
    }
    func queue(_ c: QueueOverview.Command?) -> QueueOverview {
        var q = QueueOverview()
        guard let c else { return q }
        switch c.state { case .running: q.running = [c]; case .paused: q.paused = [c]; case .waiting: q.waiting = [c] }
        return q
    }
    func answer(_ what: QueueControl.Ask, from: QueueOverview.Command.State, to c: QueueOverview.Command?, after s: Double = 1) -> JobRequest.Answer {
        let job = MenuQueue.job(command(from), in: queue(command(from)), cleanups: [], running: [], keeperDown: false, now: now, .vi)
        // As the menu asks it: what waits is taken out of the line, what runs is stopped.
        let waits = if case .waiting = from { true } else { false }
        return JobRequest(what, job, inLineOnly: what == .cancel && waits, at: now).answer(queue(c), at: at(s), .vi)
    }

    @Test func onceTheJobDidWhatWasAskedTheMenuSaysSo() {
        let waits = QueueOverview.Command.State.waiting(position: 2)
        #expect(answer(.cancel, from: waits, to: nil) == .done("Jest · web-app không còn trong queue."))
        #expect(answer(.cancel, from: .running, to: nil) == .done("Đã dừng Jest · web-app · trả 1,2 GB."))
        #expect(answer(.first, from: waits, to: command(.running)) == .done("Jest · web-app đang chạy.") && answer(.first, from: waits, to: nil) == .done(nil), "over already: nothing to say")
        var short = command(.waiting(position: 1), wanted: true)
        short.reason = .room(asked: 2, free: 6, kept: 4.8, claimed: 0)
        #expect(answer(.first, from: waits, to: short) == .done("Jest · web-app lên đầu queue. Còn thiếu 0,8 GB RAM."))
        #expect(answer(.resume, from: .paused, to: command(.running)) == .done("Jest · web-app chạy tiếp. Máy có thể khựng vì RAM còn thiếu."))
    }

    @Test func untilThenItIsOnItsWayAndAfterAWhileNobodyHeard() {
        let waits = QueueOverview.Command.State.waiting(position: 2)
        for (what, state) in [(QueueControl.Ask.cancel, QueueOverview.Command.State.running), (.cancel, waits), (.first, waits), (.resume, .paused)] {
            #expect(answer(what, from: state, to: command(state), after: 14) == .pending && answer(what, from: state, to: command(state), after: 15) == .unheard, "\(what)")
        }
    }

    /// Some need a while to end well, a server to take back what was half done for example. hog is at it: nobody has to press again.
    @Test func whileHogIsStoppingItNothingIsMissing() {
        var out = command(.running)
        out.isLeaving = true
        #expect(answer(.cancel, from: .running, to: out, after: 60) == .pending && answer(.resume, from: .paused, to: out) == .done(nil) && answer(.first, from: .waiting(position: 2), to: out) == .done(nil))
    }

    @Test func whetherTheJobIsStillThere() {
        let dir = NSTemporaryDirectory() + "hog-knows-\(UUID().uuidString)", store = TicketStore(directory: dir), control = QueueControl(store: store)
        defer { try? FileManager.default.removeItem(atPath: dir) }
        #expect(store.prepare() && !control.knows(getpid()) && !control.ask(.first, getpid()))
        #expect(store.save(Ticket(id: getpid(), at: 1, ram: 1, name: "x")) && control.knows(getpid()) && control.ask(.first, getpid()))
    }

    // MARK: "Dọn"

    func cleanup(_ ids: [String], manual: Bool = false) -> MenuCleanup {
        MenuCleanup(id: ids.count > 1 ? "small-orphans" : ids[0], itemIds: ids, name: ids.joined(separator: " + "), tag: .orphan(count: ids.count), tagText: "orphan", detail: "", bytes: 24 << 20, pids: [], what: MenuPoint(nil, ""),
                    loses: MenuPoint(nil, ""), losesNothing: true, manual: manual)
    }
    func plan(_ item: String, _ gate: (String, GateResult)? = nil, action: StopAction = .sigterm) -> StopPlan {
        StopPlan(planId: item, createdAt: now, expiresAt: at(600), identity: .process(500, startSec: 1, startUsec: 0), action: action, label: item, itemId: item, rules: [], reason: "nobody uses it", evidence: [:], unmeasured: [],
                 effect: "", steps: [], gates: [GateCheck(gate: "G7", result: .confirm, reason: "agreed")] + (gate.map { [GateCheck(gate: $0.0, result: $0.1, reason: "why")] } ?? []))
    }

    @Test func everyPartOfALineGoesThroughTheGatesByItself() {
        let c = cleanup(["adb", "python3", "node"]), all = [plan("adb"), plan("python3", ("G6", .block)), plan("node", ("G2", .confirm))], plans = CleanPlans(c, all)
        #expect(plans.ready.map(\.label) == ["adb"] && plans.held.map(\.label) == ["python3", "node"], "one that is held keeps the others from nothing, and is not stopped with them")
        #expect(CleanPlans(c, [plan("adb", action: .manual)]).ready.isEmpty && CleanPlans(c, []) == CleanPlans(c, []) && CleanPlans(c, []).held.isEmpty)
        #expect(CleanPlans(cleanup(["claude"], manual: true), [plan("claude")]) == CleanPlans(c, []), "what only a person can close is never stopped, whatever its plan says")
    }

    @Test func oneLineAboutAllOfThem() {
        let c = cleanup(["adb", "python3"])
        var both = CleanTally()
        both.add(plan("adb"), .done("a")); both.add(plan("python3"), .done("b"))
        #expect(both.words(c, .vi)?.text == "Đã dọn adb + python3." && both.words(c, .vi)?.failed == false && both.next == nil && both.done == 2)
        // One number before the press, in the opened line and on the card of the job that waits, and the same one after it: never what it held.
        var big = cleanup(["watchman"]), went = CleanTally()
        (big.bytes, big.gainBytes) = (1229 << 20, 400 << 20)
        went.add(plan("watchman"), .done("a"))
        let card = MenuAdvice.fix(MenuRoom(availableGb: 4.9, keptGb: 4.0, claimedGb: 0, floorGb: 3.2), asked: 1.1, cleanups: [big], .vi), line = MenuText.gain(bytes: 1229 << 20, gainGb: big.gainGb ?? -1, isUnsure: false, .vi)
        #expect(big.gainGb == 0.3 && went.words(big, .vi)?.text == "Đã dọn watchman · trả lại chừng 0,3 GB." && card?.text.plain == "Dọn watchman là đủ (thêm chừng 0,3 GB)." && line.text.hasSuffix("thêm chừng 0,3 GB."), "\(card?.text.plain ?? "-") \(line.text)")
        var one = CleanTally()
        one.add(plan("adb"), .done("a")); one.add(plan("python3"), .needsNewPlan(plan("kill python3", action: .sigkill)))
        #expect(one.words(c, .vi)?.text == "Đã dọn 1 / 2 process." && one.next?.action == .sigkill, "forcing it is a question of its own")
        var failed = CleanTally()
        failed.add(plan("adb"), .done("a")); failed.add(plan("python3"), .blocked(GateCheck(gate: "G3", result: .block, reason: "It changed.")))
        #expect(failed.words(c, .en)?.text == "Cleaned 1 of 2 processes. It changed." && failed.words(c, .en)?.failed == true)
        var kept = CleanTally(), alone = CleanTally()
        kept.add(plan("adb"), .success(.done("a"))); kept.add(plan("python3"), .failure(.changed)); alone.add(plan("adb"), .failure(.changed))
        #expect(kept.hasChanged && kept.done == 1 && kept.words(c, .vi)?.failed == true && kept.words(c, .vi)?.text == "Đã dọn 1 / 2 process. Có process vừa thay đổi, có thể đang được dùng lại, nên hog không dừng.")
        #expect(alone.words(cleanup(["adb"]), .en)?.text == "adb has just changed and may be in use again, so hog did not stop it.")
        alone.add(plan("adb"), .failure(.blocked(GateCheck(gate: "G6", result: .block, reason: "It is protected."))))
        #expect(alone.words(cleanup(["adb"]), .en)?.text == "It is protected." && !both.hasChanged, "no letters and numbers that only hog's own papers explain")
        var held = CleanTally()
        held.hold([plan("node", ("G2", .confirm))])
        #expect(held.words(c, .vi) == nil && held.next?.label == "node", "its sheet says the rest")
    }

    /// Between the scan the menu shows and the press, somebody has opened the window again. The program is the test's own; what the scan says of it is made up.
    @Test func whoeverCameBackToItKeepsIt() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("hog-look-\(UUID().uuidString)"), bundled = { (k: String) in DataSource(bundledDirectory: DataSource.standard(k).bundledDirectory, localDirectory: nil) }
        defer { try? FileManager.default.removeItem(at: dir) }
        var analyzer = Analyzer(catalog: .load(bundled("catalog")), rules: .load(bundled("rules")), explain: .load(bundled("explain")), lang: .en)
        (analyzer.lastWrite, analyzer.partner) = ({ _ in nil }, { _ in false })
        let child = try Child("/bin/sleep", ["30"]), stopper = Stopper(catalog: analyzer.catalog, plans: PlanStore(directory: dir), log: ActionLog(file: dir.appendingPathComponent("a.jsonl")), lang: .en, dockerSocket: { nil })
        func look(_ connections: Int, after: TimeInterval = 7200, session: Bool = false, partner: Bool? = false) -> FreshLook {
            var analyzer = analyzer
            analyzer.partner = { _ in partner }
            var p = ProcessReader.read(child.pid), hog = RawProcess(pid: 20), root = RawProcess(pid: 1), claude = RawProcess(pid: 21)
            (p.ppid, p.exePath, p.args, p.cwd, p.footprintBytes) = (1, "/opt/homebrew/bin/node", ["node", "/x/node_modules/typescript/lib/tsserver.js", "--useNodeIpc"], "/Users/me/code/web-app", 300 << 20)
            (hog.ppid, hog.exePath, hog.uid) = (1, "/usr/local/bin/hog", getuid())
            (root.ppid, root.exePath, root.uid) = (0, "/sbin/launchd", 0)
            (claude.ppid, claude.exePath, claude.uid) = (session ? child.pid : 1, "/Users/me/.vscode/extensions/anthropic.claude-code/resources/native-binary/claude", getuid())
            return FreshLook(Scan(takenAt: Date().addingTimeInterval(after), home: "/Users/me", selfPid: 20, selfUid: getuid(), system: RawSystem(memTotalBytes: 17_179_869_184, ncpu: 8, pageSize: 16384),
                                  processes: [1: root, 20: hog, 21: claude, child.pid: p], cpuNowPct: [child.pid: 0], launchd: [:],
                                  network: .init(listening: [:], connections: (0..<connections).map { .init(pid: child.pid, localPort: 5432, remotePort: 50_000 + $0) }), sessions: [:]), analyzer)
        }
        // A minute old, hog has nothing to say about it, and stops it for whoever asks for that on its page: but not once somebody uses it.
        let new = look(0, after: 60), (its, asked) = try stopper.resolve("\(child.pid)", in: new.snapshot, scan: new.scan), yes = stopper.plan(its, item: asked, snapshot: new.snapshot, scan: new.scan)
        #expect(yes.rules.isEmpty && yes.action == .sigterm && yes.blocked == nil, "\(yes)")
        #expect(look(1, after: 70).carryOut(yes, stopper) == .failure(.changed) && kill(child.pid, 0) == 0, "somebody has connected to it since the question")
        #expect(look(0, after: 70, session: true).carryOut(yes, stopper) == .failure(.changed) && kill(child.pid, 0) == 0, "a session has begun under it: that hog does not stop at all")
        for partner in [true, nil] { #expect(look(0, after: 70, partner: partner).carryOut(yes, stopper) == .failure(.changed), "\(partner == nil ? "nobody can look any more" : "an editor has it"): nobody has answered that") }
        // It was asked to end and did not. Before it is made to, somebody asks once more; and a session that has begun under it since then was in neither question.
        var force = yes
        (force.action, force.planId) = (.sigkill, StopPlan.makeId(yes.identity, .sigkill))
        force.gates = yes.gates.filter { $0.result != .confirm } + [GateCheck(gate: "G4", result: .confirm, reason: "still there")]
        force.agreed = yes.gates.filter { $0.result == .confirm }.flatMap(\.questions)
        #expect(look(0, after: 80, session: true).carryOut(force, stopper) == .failure(.changed) && kill(child.pid, 0) == 0)

        let shown = look(0), (identity, item) = try stopper.resolve("\(child.pid)", in: shown.snapshot, scan: shown.scan), agreed = stopper.plan(identity, item: item, snapshot: shown.snapshot, scan: shown.scan)
        #expect(agreed.rules == ["orphan-quiet"] && agreed.blocked == nil && agreed.askFirst == nil, "\(agreed.gates)")
        #expect(look(1).carryOut(agreed, stopper) == .failure(.changed) && kill(child.pid, 0) == 0, "somebody is connected to it by now")
        guard case .success(.done) = look(0).carryOut(agreed, stopper) else { Issue.record("still nobody: it goes"); return }
        child.process.waitUntilExit()
    }

    @Test func whatOnlyAPersonCanCloseIsNoAdviceForAJobThatIsShort() {
        let room = MenuRoom(availableGb: 4.9, keptGb: 4.0, claimedGb: 0, floorGb: 3.2)
        var session = cleanup(["claude"], manual: true), watchman = cleanup(["watchman"])
        (session.gainBytes, watchman.gainBytes) = (3 << 30, 1 << 30)
        #expect(MenuAdvice.fix(room, asked: 1.5, cleanups: [session, watchman], .vi)?.cleanupId == "watchman" && MenuAdvice.fix(room, asked: 1.5, cleanups: [session], .vi) == nil)
    }

    // MARK: words

    @Test func whatIsWrittenWhereThereIsLittleRoom() {
        #expect(MenuText.swap(nil, .vi) == "–" && MenuText.swap(0, .vi) == "0 GB" && MenuText.swap(49 << 20, .vi) == "0 GB" && MenuText.swap(700 << 20, .vi) == "700 MB" && MenuText.swap(3 << 30, .en) == "3 GB")
        #expect(MenuText.clock(3599) == "59:59" && MenuText.clock(3600) == "1h00" && MenuText.clock(6000) == "1h40" && MenuText.clock(7500) == "2h05" && MenuText.clock(1e9) == "99h59", "five characters fit")
    }

    // MARK: out of the line, and in already

    @Test func outOfTheLineStopsNothingThatRuns() throws {
        let dir = NSTemporaryDirectory() + "hog-line-\(UUID().uuidString)", store = TicketStore(directory: dir), control = QueueControl(store: store), me = getpid()
        defer { try? FileManager.default.removeItem(atPath: dir) }
        #expect(store.prepare() && store.save(Ticket(id: me, at: 1, ram: 1, name: "x")) && store.cancelAskedOfRunning(me) == (false, false))
        #expect(control.ask(.cancel, me, inLineOnly: true) && store.cancelAsked(me), "while it waits, and for a hog that does not read what the file says, it is a request like any other")
        #expect(store.cancelAskedOfRunning(me) == (false, true), "it got in meanwhile: it stays")
        #expect(control.ask(.cancel, me) && store.cancelAskedOfRunning(me) == (true, false), "\"Dừng\", from here or the command line: it goes")
        #expect(control.ask(.cancel, me, inLineOnly: true) && store.askCancel(me) && store.cancelAskedOfRunning(me) == (true, false), "and so with the file another tool writes")
        for text in ["", "stop", #"{"seen":"running"}"#, #"{"seen":"asleep"}"#, "{}"] {
            try Data(text.utf8).write(to: URL(fileURLWithPath: dir + "/\(me).cancel"))
            #expect(store.cancelAskedOfRunning(me) == (true, false), "\(text)")
        }
        try Data(#"{"seen":"waiting","later":1}"#.utf8).write(to: URL(fileURLWithPath: dir + "/\(me).cancel"))
        #expect(store.cancelAskedOfRunning(me) == (false, true), "with something a later hog adds")
        chmod(dir + "/\(me).cancel", 0)
        #expect(store.cancelAskedOfRunning(me) == (false, false), "it cannot be read right now: asked again at the next look")
        store.drop(me)
        let left = try FileManager.default.contentsOfDirectory(atPath: dir)
        #expect(!store.cancelAsked(me) && left.isEmpty && !control.ask(.cancel, me, inLineOnly: true))
    }

    @Test func theMenuSaysThatItGotInFirst() {
        func answer(_ change: (inout QueueOverview.Command) -> Void, inLineOnly: Bool = true) -> JobRequest.Answer {
            let from = command(.waiting(position: 1)), job = MenuQueue.job(from, in: queue(from), cleanups: [], running: [], keeperDown: false, now: now, .vi)
            var c = command(.running)
            change(&c)
            return JobRequest(.cancel, job, inLineOnly: inLineOnly, at: now).answer(queue(c), at: at(1), .vi)
        }
        #expect(answer { $0.stays = true } == .done("Jest · web-app vừa vào chạy nên hog không dừng."))
        #expect(answer { _ in } == .pending, "its own hog has not said yet whether it goes on")
        #expect(answer { $0.isLeaving = true } == .pending, "an older hog stops it all the same")
        #expect(answer({ $0.stays = true }, inLineOnly: false) == .pending, "it stayed once, and now it is to stop")
        #expect(MenuText.gotInFirst("Jest", .en) == "Jest had just started, so hog did not stop it.")
    }

    /// The ticket is a contract: what is new in it is optional, both ways.
    @Test func aTicketSaysThatItStaysOnlyWhenItDoes() throws {
        var t = Ticket(id: 7, state: .running, at: 1, ram: 1, name: "x")
        #expect(!String(decoding: try JSONEncoder().encode(t), as: UTF8.self).contains("stays"))
        t.stays = 5
        #expect(try JSONDecoder().decode(Ticket.self, from: JSONEncoder().encode(t)).stays == 5)
    }

    // MARK: the sheet of one plan

    @Test func theSheetSaysWhatThereIsToDecideAndNoMore() {
        func sheet(_ change: (inout StopPlan) -> Void, _ lang: Lang = .vi) -> MenuSheet {
            var p = plan("vite", ("G1", .pass))
            (p.reason, p.effect, p.ownerLabel) = ("Vite chạy đã 3 giờ.", "Trang đang mở mất kết nối.\nChạy lại là có.", "web-app")
            change(&p)
            return MenuText.stop(p, lang)
        }
        let usual = sheet { _ in }
        #expect(usual == MenuSheet(title: "Dừng vite?", points: [MenuPoint("Thuộc:", "web-app · PID 500"), MenuPoint("hog thấy:", "Vite chạy đã 3 giờ."), MenuPoint("Nếu dừng:", "Trang đang mở mất kết nối."), MenuPoint(nil, "Chạy lại là có.")], confirm: "Dừng"))
        let theirs = sheet { $0.gates.append(GateCheck(gate: "G2", result: .confirm, reason: "Của session khác.")) }
        #expect(theirs.confirm == "Vẫn dừng" && theirs.points.contains(MenuPoint("Để ý:", "Của session khác.")))
        #expect(sheet { $0.reason = nil }.points.contains(MenuPoint("Để ý:", "agreed")), "nothing measured: said plainly")
        let unsure = sheet { $0.isUnsure = true }
        #expect(unsure.confirm == "Vẫn dừng" && unsure.points.contains(MenuPoint("Để ý:", "agreed")), "only signs: said before the button")
        let blocked = sheet { $0.gates.append(GateCheck(gate: "G6", result: .block, reason: "Được bảo vệ cứng.")) }
        #expect(blocked == MenuSheet(title: "Không dừng được vite", points: [MenuPoint("Thuộc:", "web-app · PID 500"), MenuPoint("Vì sao:", "Được bảo vệ cứng.")], confirm: ""), "nothing to agree to")
        let forced = sheet { $0.action = .sigkill; $0.gates = [GateCheck(gate: "G4", result: .confirm, reason: "Còn sống sau 10 giây SIGTERM.")] }
        #expect(forced.title == "Buộc tắt vite?" && forced.confirm == "Buộc tắt" && forced.points.contains { $0.lead == "Có thể mất:" })
        let manual = sheet({ $0.action = .manual; $0.steps = ["Run `brew services stop x`."]; $0.ownerLabel = nil }, .en)
        #expect(manual.confirm == "" && manual.points.last == MenuPoint("How:", "Run brew services stop x.") && manual.points.first == MenuPoint("Part of:", "no session or window · PID 500"))
    }

    // MARK: read out

    @Test func aLineIsReadAsOneSentence() {
        #expect(MenuText.spoken(name: "web-app", flag: "RAM cao", bytes: 8 << 30, cpuPct: 3, .vi) == "web-app, RAM cao, RAM 8 GB, CPU 3 %.")
        #expect(MenuText.spoken(name: "macOS", bytes: nil, cpuPct: nil, .en) == "macOS, RAM not measured, CPU not measured.")
        let run = command(.running), job = MenuQueue.job(run, in: queue(run), cleanups: [], running: [], keeperDown: false, now: now, .vi)
        #expect(MenuText.spoken(job, at: at(492), .vi) == "Jest · web-app, đang chạy 8 phút, đang dùng 1,2 GB RAM." && MenuText.spoken(job, at: at(492), .vi) == MenuText.spoken(job, at: at(493), .vi), "no seconds: it is not begun anew")
        var wait = MenuQueue.job(command(.waiting(position: 2)), in: queue(command(.waiting(position: 2))), cleanups: [], running: [], keeperDown: false, now: now, .vi)
        (wait.owner, wait.slot) = (.you, .short(.init(shortGb: 0.6, roomGb: 1.4, askedGb: 2, text: [])))
        #expect(MenuText.spoken(wait, at: at(5), .vi) == "Jest · web-app, của bạn, đứng thứ 2, cần 2 GB, chờ chưa tới 1 phút, thiếu 0,6 GB.")
        #expect(MenuText.spoken(wait, at: at(180), .en) == "Jest · web-app, yours, number 2 in line, needs 2 GB, waiting for 3 minutes, 0.6 GB short.")
        wait.untilAway = true
        #expect(!MenuText.spoken(wait, at: at(5), .vi).contains("đứng thứ"))
        #expect(MenuText.spoken(cleanup(["adb", "python3"]), .vi) == "adb + python3, orphan, giữ 24 MB.")
    }

    @Test func aButtonSaysWhatItIsFor() {
        #expect(MenuText.spoken(button: "Chạy trước", of: "Jest · web-app") == "Chạy trước: Jest · web-app" && MenuText.spoken(button: "Dừng…", of: "Jest") == "Dừng: Jest")
        #expect(MenuText.hint(.cancel, owner: nil, position: nil, losesWork: false, .vi).hasPrefix("Bỏ job khỏi queue") && MenuText.hint(.cancel, owner: nil, position: nil, losesWork: true, .vi).hasPrefix("Dừng job này"))
        #expect(MenuText.cleanHint(cleanup(["adb"]), .vi) == "Dọn: không mất gì." && MenuText.cleanHint(cleanup(["claude"], manual: true), .vi).hasPrefix("Chỉ bạn"))
        #expect(MenuText.spokenJump(queue: 1, .en) == "Queue, 1 job waiting" && MenuText.spokenJump(cleanups: 3, .vi) == "Nên dọn, 3 thứ" && MenuText.spoken(isOpen: true, .vi) == "đang mở")
    }

    @Test func whatOthersWroteIsWrittenTheSameWay() {
        #expect(MenuText.asWritten("cần 9,0 GB, còn 10.0 GB, chừa 4,8 GB") == "cần 9 GB, còn 10 GB, chừa 4,8 GB" && MenuText.asWritten("v2.0 build") == "v2.0 build")
    }
}

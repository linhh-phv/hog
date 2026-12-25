import Foundation
import Testing
@testable import HogCore

/// What a job is called on the menu. The disk is made up: a folder that keeps checkouts (`/hub`), one of them a linked worktree, and a project on its own (`/w/shop`).
@Suite struct JobLabelTests {
    static let gits: [String: String] = [
        "/w/shop": "", "/hub": "", "/hub/repos/web-app/web-app": "",
        "/hub/worktrees/web-app/fix-login/web-app": "gitdir: /hub/repos/web-app/web-app/.git/worktrees/fix-login\n",
    ]
    let disk = JobLabel.Disk(git: { JobLabelTests.gits[$0] }, isFolder: { ["/hub/worktrees", "/hub/repos"].contains($0) })

    func project(_ command: [String], name: String? = nil, cwd: String, place: String? = nil) -> String? {
        JobLabel.make(command: command, name: name, kind: nil, cwd: cwd, place: place, disk: disk).project
    }

    @Test func aToolIsCalledWhatAPersonCallsIt() {
        #expect(CommandWords.tool("nice -n 15 node node_modules/jest/bin/jest.js --shard=1/3") == "Jest")
        #expect(CommandWords.tool("swift test --filter Sky") == "swift test" && CommandWords.tool("swift package resolve") == nil)
        #expect(CommandWords.tool("go test ./... -race") == "Go test" && CommandWords.tool("./gradlew assembleDebug") == "Gradle" && CommandWords.tool("xcrun xcodebuild -scheme App") == "xcodebuild")
        #expect(CommandWords.tool("yarn jest --ci") == "Jest" && CommandWords.tool("npx vitest run") == "Vitest" && CommandWords.tool("CI=1 pnpm exec tsc --noEmit") == "tsc")
        #expect(CommandWords.tool("eslint . --max-warnings 0 && tsc --noEmit && jest") == "ESLint + tsc", "two say enough")
        #expect(CommandWords.tool("cd app && jest; jest --ci") == "Jest", "each tool once")
        #expect(CommandWords.tool("bash check.sh test src") == nil && CommandWords.tool("yarn workspace app test") == nil && CommandWords.tool("") == nil)
        #expect(CommandWords.tool("Run the jest tests") == nil, "somebody's words are not a command line")
    }

    @Test func aFamilyOfHeavyToolsNamesTheToolWhereTheCommandDoesNot() {
        #expect(CommandWords.tool(family: "eslint+jest:few") == "ESLint + Jest" && CommandWords.tool(family: "typescript") == "tsc")
        #expect(CommandWords.tool(family: "script") == nil && CommandWords.tool(family: nil) == nil)
        #expect(JobLabel.make(command: ["bash", "check.sh"], name: "web-app: everything", kind: "jest:all", cwd: "/w/shop", place: nil, disk: disk).tool == "Jest")
        #expect(JobLabel.make(command: ["swift", "test"], name: nil, kind: "swift", cwd: "/w/shop", place: nil, disk: disk).tool == "swift test", "the command says more than its family")
        #expect(JobLabel.make(command: [], name: "jest src/cart", kind: "jest:few", cwd: "/w/shop", place: nil, disk: disk).tool == "Jest", "a shell the gate sent: its name is the command")
    }

    @Test func theNameBeforeAColonIsWhatItIsFor() {
        #expect(CommandWords.subject("web-app: all tests")?.subject == "web-app" && CommandWords.subject("web-app: all tests")?.rest == "all tests")
        #expect(CommandWords.subject("all tests") == nil && CommandWords.subject("web-app:") == nil && CommandWords.subject("12:30 nightly run") == nil)
        #expect(CommandWords.subject("build the app: step two") == nil, "a sentence with a colon in it names nothing")
    }

    @Test func theProjectIsTheCheckoutItWorksIn() {
        #expect(project(["jest"], cwd: "/w/shop/src/cart") == "shop")
        #expect(project(["jest"], cwd: "/hub/worktrees/web-app/fix-login/web-app/src") == "web-app", "a linked worktree is called what its main checkout is called")
        #expect(project(["jest"], name: "nightly: all tests", cwd: "/w/shop") == "shop", "where it runs says more than what somebody called it")
        #expect(project(["bash", "/hub/tmp/check.sh", "test", "src/cart"], cwd: "/w/shop") == "shop", "a script kept elsewhere is not what it works on")
    }

    @Test func aCommandCalledWhereCheckoutsAreKeptBelongsToTheOneItNames() {
        #expect(project(["cd worktrees/web-app/fix-login/web-app && yarn test"], cwd: "/hub") == "web-app")
        #expect(project(["deno", "run", "--config", "worktrees/web-app/fix-login/web-app/deno.json", "tmp/run.ts"], cwd: "/hub") == "web-app")
        #expect(project(["deno", "run", "--config=repos/web-app/web-app/deno.json"], cwd: "/hub") == "web-app")
        #expect(project(["bash", "tmp/run.sh"], name: "api: all tests", cwd: "/hub") == "api", "nothing in the command says so: the caller's word does")
        #expect(project(["bash", "tmp/run.sh"], name: "Run everything", cwd: "/hub", place: "web-app/fix-login") == "web-app")
        #expect(project(["bash", "tmp/run.sh"], cwd: "/hub", place: "hub") == "hub", "and without any of that it is the folder itself")
        #expect(project(["jest", "$ROOT/worktrees/web-app/fix-login/web-app", "src/*/cart"], cwd: "/hub") == "hub", "a variable or a pattern is no path to follow")
    }

    @Test func outsideAnyCheckoutThePlaceOrTheCallersWordIsAllThereIs() {
        #expect(project(["make"], cwd: "/tmp/scratch", place: "scratch") == "scratch")
        #expect(project(["make"], name: "api: all tests", cwd: "/tmp/scratch") == "api")
        #expect(project(["make"], cwd: "/tmp/scratch") == nil && project(["make"], name: "Build it all", cwd: "/tmp/scratch") == nil)
    }

    @Test func aShellTheGateSentIsWhereItsHeavyPartRuns() {
        #expect(project([], name: "go test ./...", cwd: "/w/shop", place: "api") == "api", "the gate read the line; the folder the shell was in knows less")
        #expect(project([], name: "Run the tests", cwd: "/hub", place: "web-app/fix-login") == "web-app")
        #expect(project([], name: "api: the tests", cwd: "/hub", place: "hub") == "api")
        #expect(project([], name: "jest", cwd: "/w/shop") == "shop")
    }

    // MARK: the ticket

    @Test func aTicketWithoutTheNewFieldsIsReadAsBefore() throws {
        let old = #"{"id":41,"state":"waiting","rank":1,"at":1800000000000,"ram":2,"alone":false,"name":"swift test","where":"web-app","beat":1800000000000,"by":"other-tool"}"#
        let t = try JSONDecoder().decode(Ticket.self, from: Data(old.utf8))
        #expect(t.project == nil && t.tool == nil && t.unattended == nil && t.place == "web-app")
        var new = t
        (new.project, new.tool, new.unattended) = ("web-app", "swift test", false)
        let written = try JSONSerialization.jsonObject(with: JSONEncoder().encode(new)) as? [String: Any]
        #expect(written?["project"] as? String == "web-app" && written?["tool"] as? String == "swift test" && written?["unattended"] as? Bool == false)
        #expect(try JSONDecoder().decode(Ticket.self, from: JSONEncoder().encode(new)) == new)
        let plain = try JSONSerialization.jsonObject(with: JSONEncoder().encode(t)) as? [String: Any]
        #expect(plain?["project"] == nil && plain?["unattended"] == nil, "what nobody said is not written")
    }

    @Test func hogRunWritesThemOnceWhenTheTicketIsMade() throws {
        let dir = NSTemporaryDirectory() + "hog-label-test-\(UUID().uuidString)"
        defer { try? FileManager.default.removeItem(atPath: dir) }
        func runner(unattended: [String]) -> QueueRunner {
            var policy = QueuePolicy()
            policy.unattended = unattended
            return QueueRunner(store: TicketStore(directory: dir), policy: policy, probe: MachineProbe(["HOG_QUEUE_TEST": #"{"freePct":80,"tickMs":20}"#]), log: QueueLog(file: dir + "/log.jsonl"), lang: .en,
                               environment: ["PATH": "/usr/bin:/bin"], say: { _ in })
        }
        var request = RunRequest(command: ["swift", "test", "--filter", "Cart"])
        request.project = "web-app"
        func ticket(_ unattended: [String], folders: [String]) -> Ticket? { let r = runner(unattended: unattended); return r.ticket(request, .init(request, folders, r)) }
        let plain = try #require(ticket([], folders: []))
        #expect(plain.tool == "swift test" && plain.project == "web-app" && plain.unattended == nil, "nobody works alone here: there is nothing to tell apart")
        let alone = try #require(ticket(["/work/agents"], folders: ["/work/agents/web-app"]))
        let typed = try #require(ticket(["/work/agents"], folders: []))
        #expect(alone.unattended == true && typed.unattended == false)
    }
}

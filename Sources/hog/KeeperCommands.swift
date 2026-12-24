import Darwin
import Foundation
import HogCore

/// Somebody wants the keeper to go: hog is updated or removed, or the person logs out.
nonisolated(unsafe) private var leaving: sig_atomic_t = 0

/// `hog keeper`: what launchd keeps running. `hog keeper status`: is it?
enum KeeperCommands {
    static func handles(_ argv: [String]) -> Bool { argv.first == "keeper" }

    static func main(_ argv: [String], environment: [String: String] = ProcessInfo.processInfo.environment) -> Int32 {
        switch argv.dropFirst().first {
        case nil: return run(environment)
        case "status": return status(environment)
        default:
            FileHandle.standardError.write(Data("hog keeper | hog keeper status\n".utf8))
            return Exit.usage.rawValue
        }
    }

    static func status(_ env: [String: String]) -> Int32 {
        let vi = Args.defaultLang(env) == .vi, lang: Lang = vi ? .vi : .en
        guard let p = KeeperPulse.living(env["HOG_KEEPER_FILE"] ?? KeeperPulse.file()) else {
            print(vi ? "Phần nền của hog không chạy. Lệnh vẫn xếp hàng và được canh; chỉ mất phần cứu lệnh lọt lưới." : "The keeper is not running. Commands still queue and are watched; only what falls through is missed.")
            return Exit.error.rawValue
        }
        let up = QueueText.span(ms: TicketStore.nowMs() - p.since, lang)
        print(vi ? "Phần nền của hog đang chạy (số \(p.pid), bản \(p.version), \(up)), đang canh hộ \(p.watching) lệnh." : "The keeper is running (\(p.pid), version \(p.version), \(up)), watching \(p.watching) command(s) for others.")
        return 0
    }

    static func run(_ env: [String: String]) -> Int32 {
        signal(SIGPIPE, SIG_IGN)
        // Made-up numbers and the real queue do not go together: it would pause real commands for a shortage that is not there.
        let rehearsal = MachineProbe(env).fake != nil
        guard !rehearsal || env["HOG_QUEUE_DIR"]?.isEmpty == false else {
            FileHandle.standardError.write(Data("hog keeper: HOG_QUEUE_TEST needs a HOG_QUEUE_DIR of its own\n".utf8))
            return Exit.usage.rawValue
        }
        for s in [SIGTERM, SIGINT, SIGHUP] { signal(s) { leaving = $0 } }
        let file = env["HOG_KEEPER_FILE"] ?? KeeperPulse.file()
        try? FileManager.default.createDirectory(atPath: (file as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        // One at a time. The lock goes with the process, however it ends.
        let lock = open(file + ".lock", O_RDWR | O_CREAT, 0o600)
        guard lock >= 0, flock(lock, LOCK_EX | LOCK_NB) == 0 else {
            FileHandle.standardError.write(Data("hog keeper: already running\n".utf8))
            return Exit.error.rawValue
        }
        // On a machine without an idle CPU the watcher still has to be heard.
        pthread_set_qos_class_self_np(QOS_CLASS_USER_INTERACTIVE, 0)
        _ = OutsideWork.shared  // read now: an update may replace hog's files while it runs
        // Nor made-up numbers and real sessions: a test names a home of its own, and its own mark.
        let sees = !rehearsal || env["CFFIXED_USER_HOME"] != nil
        var keeper = Keeper(store: .standard(env), policy: QueuePolicy.load(environment: env).policy, probe: MachineProbe(env), log: .standard(env),
                            sessions: { sees ? Keeper.claudeSessions() : [] })
        keeper.commandMark = rehearsal ? env["HOG_KEEPER_MARK"] : Keeper.claudeMark
        let catalog = Catalog.load(.standard("catalog"))
        keeper.isShared = { pid in
            let p = ProcessReader.read(pid)
            return catalog.isShared(MatchSubject(exeName: p.exePath.map { ($0 as NSString).lastPathComponent }, exePath: p.exePath, args: p.args?.joined(separator: " ")))
        }
        if let gb = env["HOG_KEEPER_BIG_GB"].flatMap(Double.init) { keeper.bigGb = gb }
        let since = TicketStore.nowMs()
        var beat = 0.0, reread = since
        while true {
            let wait = autoreleasepool { () -> Double in
                let now = TicketStore.nowMs()
                if now - reread > 30_000 || now < reread { (keeper.policy, reread) = (QueuePolicy.load(environment: env).policy, now) }
                let ms = keeper.look(at: now)
                if now - beat >= 5000 || now < beat {
                    KeeperPulse(pid: getpid(), version: Hog.version, since: since, beat: now, watching: keeper.watching).write(to: file)
                    beat = now
                }
                return ms
            }
            if leaving != 0 {
                keeper.letGo()
                unlink(file)
                return 0
            }
            Keeper.sleep(ms: wait)
        }
    }
}

import Darwin
import Foundation
import HogCore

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
        var keeper = Keeper(store: .standard(env), policy: QueuePolicy.load(environment: env).policy, probe: MachineProbe(env), log: .standard(env),
                            sessions: { Keeper.claudeSessions() })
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
            Keeper.sleep(ms: wait)
        }
    }
}

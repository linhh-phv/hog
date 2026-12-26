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
        if p.isAwake == true { print(vi ? "Máy đang được giữ thức vì còn lệnh, hoặc lệnh cuối vừa xong chưa lâu." : "It keeps the machine awake: commands run or wait, or the last one ended only a while ago.") }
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
        // On a machine without an idle CPU the watcher still has to be heard. It looks at all its wards in one go.
        OnTime.now(everyMs: Keeper.leastMs, needsMs: 10, withinMs: 40)
        QueueRunner.readData()  // now: an update may replace hog's files while it runs
        // Nor made-up numbers and real sessions: a test names a home of its own, and its own mark.
        let sees = !rehearsal || env["CFFIXED_USER_HOME"] != nil
        var keeper = Keeper(store: .standard(env), policy: QueuePolicy.load(environment: env).policy, probe: MachineProbe(env), log: .standard(env),
                            sessions: { sees ? Keeper.claudeSessions() : [] })
        keeper.commandMark = rehearsal ? env["HOG_KEEPER_MARK"] : Keeper.claudeMark
        if let gb = env["HOG_KEEPER_BIG_GB"].flatMap(Double.init) { keeper.bigGb = gb }
        let since = TicketStore.nowMs(), first = keeper.policy
        var beat = 0.0, reread = since
        // Files are for another thread: with the disk choked by swapping one of them may take seconds, and nobody would look at what the keeper watches.
        let settings = Patient<QueuePolicy>(first) { QueuePolicy.load(environment: env).policy }, pulse = Latest(KeeperPulse(pid: getpid(), version: Hog.version, since: since, beat: since, watching: 0))
        let written = Patient(false) { pulse.value.write(to: file); return true }
        // Nor does anybody wait for what macOS says about staying awake.
        let awake = StayAwake(keeper.probe), seen = Latest((tickets: [Ticket](), policy: first)), held = Patient(false) { awake.look(seen.value.tickets, seen.value.policy) }
        // Counting them takes a while: on a thread of its own, and there is none until the kernel's own number is far above what it usually is.
        var counted: Patient<PortUse?>?
        let lang = Args.defaultLang(env), suspicious = env["HOG_KEEPER_PORTS"].flatMap(Int32.init) ?? PortUse.suspicious
        var watch = PortWatch(), ports: PortUse?, measured = 0.0
        while true {
            let wait = autoreleasepool { () -> Double in
                let now = TicketStore.nowMs()
                if now - reread > 30_000 || now < reread {
                    let new = settings.answer(withinMs: 1)
                    (keeper.policy, reread) = (new.value, new.fresh ? now : reread)
                }
                let ms = keeper.look(at: now), before = ports
                seen.value = (keeper.tickets, keeper.policy)
                if sees, PortUse.isAbove(suspicious) {
                    let count = counted ?? Patient(nil) { PortUse.look(among: seen.value.tickets) }
                    counted = count
                    if now - measured >= 2000 || now < measured { (measured, ports) = (now, count.answer(withinMs: 1).value.map { watch.note($0, now: now) } ?? ports) }
                } else if ports != nil { ports = watch.note(nil) }
                if let ports, ports.isShort, before?.isShort != true { keeper.write(ports, lang) }
                if now - beat >= 5000 || now < beat || ports != before {
                    pulse.value = KeeperPulse(pid: getpid(), version: Hog.version, since: since, beat: now, watching: keeper.watching, isAwake: held.answer(withinMs: 1).value, ports: ports)
                    _ = written.answer(withinMs: 1)
                    beat = now
                }
                return ms
            }
            if leaving != 0 {
                keeper.letGo()
                _ = written.answer(withinMs: 1000)  // or the last one would come after the file is gone
                unlink(file)
                return 0
            }
            Keeper.sleep(ms: wait)
        }
    }
}

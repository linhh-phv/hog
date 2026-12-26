import Darwin
import Foundation

/// How many connections the machine can still open. The near end of each takes one of 16,384 numbers, and keeps it for half a minute after the connection has ended (`TIME_WAIT`). A load test that opens a new one for every
/// call takes all of them within a minute, and then no program of the machine can connect to anything, not even to itself. What fails is somewhere else: twice in one day it was the tests of other sessions, with
/// `EADDRNOTAVAIL`, and nothing was wrong with them.
public struct PortUse: Codable, Sendable, Equatable {
    /// `taken` is an estimate.
    public var taken: Int, of: Int
    /// Who opens them: a command of the queue, or else the name of a program.
    public var by: String?, ticket: Int32?
    /// When this was measured, and since when there have been too few.
    public var at: Double, since: Double?

    public init(taken: Int, of: Int = 16_384, by: String? = nil, ticket: Int32? = nil, at: Double = TicketStore.nowMs(), since: Double? = nil) {
        self.taken = taken; self.of = of; self.by = by; self.ticket = ticket; self.at = at; self.since = since
    }

    /// Three quarters: the last quarter is gone within seconds.
    public var isShort: Bool { taken * 4 >= of * 3 }

    /// Whoever wants to begin something waits for them, but not for ever: it may be a program that nobody ends.
    static let longestMs = 180_000.0
    func holdsBack(now: Double) -> Bool { isShort && isFresh(now: now) && now - (since ?? at) < Self.longestMs }
    /// An older number is about another moment.
    func isFresh(now: Double) -> Bool { abs(now - at) < 15_000 }

    // MARK: measuring

    /// One number of the kernel, two microseconds: all connections there are, those that have just ended too. About a thousand on a machine at work; one to the machine itself counts twice. Far above that somebody has to look closer.
    public static let suspicious: Int32 = 9000
    public static var isSuspicious: Bool { isAbove(suspicious) }
    public static func isAbove(_ limit: Int32) -> Bool { (SystemReader.sysctlInt32("net.inet.tcp.pcbcount") ?? 0) > limit }

    /// What the keeper has found out in the last seconds; `nil` on a machine that is nowhere near.
    static func known(_ file: String, now: Double = TicketStore.nowMs()) -> PortUse? {
        guard isSuspicious, let use = KeeperPulse.living(file)?.ports, use.isFresh(now: now) else { return nil }
        return use
    }

    /// The numbers macOS gives to connections.
    static let range = (SystemReader.sysctlInt32("net.inet.ip.portrange.first").flatMap(UInt16.init(exactly:)) ?? 49_152, SystemReader.sysctlInt32("net.inet.ip.portrange.last").flatMap(UInt16.init(exactly:)) ?? 65_535)

    /// One that is taken cannot be had, also when its connection has ended. Asking for it and giving it back takes microseconds. Asked for both kinds of addresses at once: what goes to `localhost` may go by either. `nil` = macOS says
    /// something else.
    static func isTaken(_ port: UInt16) -> Bool? {
        let both = socket(AF_INET6, SOCK_STREAM, 0)
        // Without the newer kind on this machine there is only the older one to ask for.
        guard both >= 0 else { return isTakenByOlder(port) }
        defer { close(both) }
        var no: Int32 = 0
        guard setsockopt(both, IPPROTO_IPV6, IPV6_V6ONLY, &no, socklen_t(MemoryLayout<Int32>.size)) == 0 else { return isTakenByOlder(port) }
        var a = sockaddr_in6()
        (a.sin6_len, a.sin6_family, a.sin6_port, a.sin6_addr) = (UInt8(MemoryLayout<sockaddr_in6>.size), sa_family_t(AF_INET6), port.bigEndian, in6addr_any)
        return said(withUnsafePointer(to: &a) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(both, $0, socklen_t(MemoryLayout<sockaddr_in6>.size)) } })
    }

    private static func isTakenByOlder(_ port: UInt16) -> Bool? {
        let s = socket(AF_INET, SOCK_STREAM, 0)
        guard s >= 0 else { return nil }
        defer { close(s) }
        var a = sockaddr_in(sin_len: UInt8(MemoryLayout<sockaddr_in>.size), sin_family: sa_family_t(AF_INET), sin_port: port.bigEndian, sin_addr: in_addr(s_addr: INADDR_ANY), sin_zero: (0, 0, 0, 0, 0, 0, 0, 0))
        return said(withUnsafePointer(to: &a) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(s, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } })
    }

    private static func said(_ bound: Int32) -> Bool? { bound == 0 ? false : errno == EADDRINUSE ? true : nil }

    /// Tries some of the numbers, wherever they lie. Nobody shows the list of connections: macOS keeps it to itself, and even its own `netstat` prints nothing when a program like this one has started it. With 2,673 taken this said 2,496.
    static func measure(tries: Int = 256) -> (taken: Int, of: Int)? {
        guard range.0 < range.1 else { return nil }
        let of = Int(range.1 - range.0) + 1, said = (0..<tries).compactMap { _ in isTaken(.random(in: range.0...range.1)) }
        return said.count * 2 < tries ? nil : (said.count { $0 } * of / said.count, of)
    }

    /// Somebody who opens connections: a command of the queue with all that it runs, or else a program by its name. A loop around `curl` is hundreds of processes with one each.
    enum Opener: Hashable, Sendable { case command(Int32), program(String) }

    /// Who opens them: whoever has most new ones, each from another number, over a fifth of a second. Whoever they lead to has as many, all of them at one. Looked at many times: one that opens and closes them one by one never has more
    /// than a single one. To have so many taken it takes hundreds in a second, so what an honest program opens at once, a handful, is always less.
    static func opener(among tickets: [Ticket] = [], looks: Int = 10, _ wait: () -> Void = { usleep(20_000) }) -> Opener? {
        func now() -> [Int32: Set<UInt16>] { Dictionary(uniqueKeysWithValues: Set(ProcessReader.allPids()).map { ($0, ProcessReader.connections($0).filter { range.0...range.1 ~= $0 }) }) }
        let before = now()
        var fresh: [Opener: Set<UInt16>] = [:]
        for _ in 0..<looks {
            wait()
            // Whose it is has to be asked at once: it may be over in a moment.
            for (pid, all) in now() {
                let new = all.subtracting(before[pid] ?? [])
                if !new.isEmpty, let who = whose(pid, tickets) { fresh[who, default: []].formUnion(new) }
            }
        }
        return fresh.max { $0.value.count < $1.value.count }.flatMap { $0.value.count >= leastNew ? $0.key : nil }
    }
    static let leastNew = 6

    private static func whose(_ pid: Int32, _ tickets: [Ticket]) -> Opener? {
        var at = pid
        for _ in 0..<32 {
            if let t = tickets.first(where: { $0.state == .running && ($0.id == at || $0.root?.pid == at) }) { return .command(t.id) }
            guard at > 1, let b = ProcessReader.bsdInfo(at) ?? ProcessReader.kinfoProc(at) else { break }
            at = b.ppid
        }
        return ProcessReader.pidPath(pid).map { .program(ShellText.base($0)) }
    }

    /// Everything of the above, and which of these commands it is. Only for a thread that nobody waits for.
    public static func look(among tickets: [Ticket], now: Double = TicketStore.nowMs()) -> PortUse? {
        guard let m = measure() else { return nil }
        var use = PortUse(taken: m.taken, of: m.of, at: now)
        guard use.isShort else { return use }
        switch opener(among: tickets) {
        case .command(let id)?: (use.by, use.ticket) = (tickets.first { $0.id == id }?.name, id)
        case .program(let name)?: use.by = name
        case nil: break
        }
        return use
    }

    // MARK: words

    static func number(_ n: Int, _ lang: Lang) -> String {
        let s = String(n)
        return s.count < 5 ? s : s.dropLast(3) + (lang == .vi ? "." : ",") + s.suffix(3)
    }
    /// The first one is only known to within a few hundred.
    func numbers(_ lang: Lang) -> String { (lang == .vi ? "khoảng " : "about ") + Self.number(min((taken + 50) / 100 * 100, of), lang) + (lang == .vi ? " trên " : " of ") + Self.number(of, lang) }

    /// To the one that does it.
    func advice(_ lang: Lang) -> String {
        lang == .vi ? "lệnh này mở kết nối mới quá nhanh: \(numbers(lang)) cổng mạng tạm của máy đã bị giữ, mỗi cổng còn bị giữ thêm nửa phút sau khi đóng. Hết cổng thì không chương trình nào của máy nối mạng được, và lỗi nối của chính lệnh này không còn nói lên điều gì. Mỗi luồng giữ một kết nối rồi dùng lại (keep-alive)."
            : "this command opens new connections too fast: \(numbers(lang)) of the machine's network ports are taken, and each stays so for half a minute after it is closed. With none left no program can connect to anything, and the errors this one gets say nothing any more. Keep one connection for each worker and use it again (keep-alive)."
    }
}

/// Tells a command, once, that it is the one. What the keeper has found out is in a file: nobody who watches a command waits for that.
struct PortAdvice {
    private var asked: Patient<PortUse?>?, isGiven = false

    mutating func due(_ id: Int32, _ probe: MachineProbe) -> PortUse? {
        guard !isGiven, probe.fake.map({ $0.portsTaken != nil }) ?? PortUse.isSuspicious else { return nil }
        let asked = asked ?? Patient(nil) { probe.ports() }
        self.asked = asked
        guard let use = asked.answer(withinMs: 1).value, use.isShort, use.ticket == id else { return nil }
        isGiven = true
        return use
    }
}

/// Since when there have been too few, over many looks.
public struct PortWatch: Sendable {
    private var since: Double?
    public init() {}

    /// `nil` = there is no reason to look. A number that is hours old, the last one of another time, says nothing about this one.
    public mutating func note(_ use: PortUse?, now: Double = TicketStore.nowMs()) -> PortUse? {
        guard var use, use.isFresh(now: now) else { since = nil; return nil }
        // Once it was short it goes on until half of them are free: it hovers around the line as long as somebody opens them.
        if use.isShort { since = since ?? use.at } else if use.taken * 2 < use.of { since = nil }
        use.since = since
        return use
    }
}

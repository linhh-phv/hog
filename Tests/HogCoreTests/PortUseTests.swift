import Foundation
import Testing
@testable import HogCore

/// The machine's network ports, and who has taken them all.
@Suite struct PortUseTests {
    @Test func thereAreTooFewLongBeforeTheLastIsGone() {
        #expect(!PortUse(taken: 12_287, at: 0).isShort && PortUse(taken: 12_288, at: 0).isShort)
        var watch = PortWatch()
        func since(_ taken: Int, at: Double, now: Double? = nil) -> Double? { watch.note(PortUse(taken: taken, at: at), now: now ?? at + 500)?.since }
        #expect(since(13_000, at: 1000) == 1000 && since(11_000, at: 3000) == 1000 && since(13_000, at: 5000) == 1000, "it hovers around the line")
        #expect(since(8000, at: 7000) == nil && since(13_000, at: 9000) == 9000 && watch.note(nil) == nil && since(13_000, at: 11_000) == 11_000)
        #expect(watch.note(PortUse(taken: 13_000, at: 11_000), now: 9_000_000) == nil && since(13_000, at: 9_002_000) == 9_002_000, "the last number of hours ago is not this time's first")
        let use = PortUse(taken: 13_000, at: 100_000, since: 0)
        #expect(use.holdsBack(now: 101_000) && !use.holdsBack(now: 116_000), "that is an old number")
        #expect(!PortUse(taken: 13_000, at: 200_000, since: 0).holdsBack(now: 201_000), "nobody ends it: then the others do not wait for that either")
    }

    /// What connects now would fail, though nothing is wrong with it. So nobody begins, whoever that is; what runs already runs on.
    @Test func whoeverWantsToBeginWaitsForThem() {
        var machine = MachineState(totalGb: 16, freePct: 80, pressure: 1)
        var me = Ticket(id: 7, at: 1, ram: 1, name: "x")
        let now = 1_000_000.0
        func reason() -> WaitReason? { Admission.decide(me, among: [me], machine: machine, policy: QueuePolicy(), mode: .idle, limits: QueuePolicy().idle, now: now) }
        #expect(reason() == nil)
        machine.ports = PortUse(taken: 15_786, by: "load test", at: now - 1000, since: now - 5000)
        #expect(reason() == .ports(taken: 15_786, of: 16_384, by: "load test") && reason()?.kind == "ports")
        #expect(reason()?.text(.vi) == "cổng mạng tạm của máy gần hết (khoảng 15.800 trên 16.384), lệnh nào nối mạng lúc này cũng lỗi oan; \"load test\" đang mở quá nhiều kết nối mới. Chờ khoảng nửa phút")
        #expect(MenuText.commonReason(.ports(taken: 15_786, of: 16_384, by: nil), .en)?.text.contains("about 15,800 of 16,384") == true)
        let page = QueueOverview.make(tickets: [], machine: machine, policy: QueuePolicy(), at: Date(timeIntervalSince1970: now / 1000), lang: .vi)
        #expect(page.full == .ports && page.headline(.vi) == "Cổng mạng gần hết, job nặng chờ")
        // A person says that this one goes now. One that a session put first waits like the others.
        me.rank = -5
        #expect(reason() == nil)
        me.lineOnly = true
        #expect(reason()?.kind == "ports")
        me.rank = 1
        me.lineOnly = nil
        machine.ports?.taken = 9000
        #expect(reason() == nil)
    }

    /// Connections of the test's own, to itself, by the older kind of address and by the newer. The near end of one stays taken when it has ended, and whoever opens many of them in a moment is found.
    @Test(arguments: [AF_INET, AF_INET6]) func whatIsTakenIsFoundWithoutAList(_ kind: Int32) throws {
        #expect(PortUse.known("/no/such/file") == nil && PortUse.range == (49_152, 65_535))
        let itself = try #require(Itself(kind))
        let one = itself.connected()
        #expect(PortUse.isTaken(one.port) == true && PortUse.isTaken(itself.port) == true)
        close(one.socket)
        #expect(PortUse.isTaken(one.port) == true, "for half a minute more")
        #expect((1...50).contains { _ in PortUse.isTaken(.random(in: 49_152...65_535)) == false }, "most are free")
        let m = try #require(PortUse.measure())
        #expect(m.of == 16_384 && (0...m.of).contains(m.taken), "\(m)")
        // One after the other: there is never more than a single one.
        let opened = PortUse.opener { for _ in 0..<4 { close(itself.connected().socket) }; _ = itself.keep() }
        let name = try #require(ProcessReader.pidPath(getpid()).map(ShellText.base))
        #expect(opened == .program(name))
        #expect(PortUse.opener(among: [Ticket(id: getpid(), state: .running, at: 1, ram: 1, name: "load test")]) { _ = itself.keep() } == .command(getpid()), "a command of the queue, by what stands above")
    }

    /// Waits for connections, and makes some.
    private final class Itself {
        let server: Int32, kind: Int32
        var port: UInt16 = 0, open: [Int32] = []

        init?(_ kind: Int32) {
            (self.kind, server) = (kind, socket(kind, SOCK_STREAM, 0))
            open = [server]
            guard Self.with(kind, 0, { bind(server, $0, $1) }) == 0, listen(server, 64) == 0, let port = Self.port(of: server) else { return nil }
            self.port = port
        }
        deinit { open.forEach { close($0) } }

        func connected() -> (socket: Int32, port: UInt16) {
            let s = socket(kind, SOCK_STREAM, 0)
            #expect(Self.with(kind, port) { connect(s, $0, $1) } == 0)
            return (s, Self.port(of: s) ?? 0)
        }
        func keep() -> UInt16 { let c = connected(); open.append(c.socket); return c.port }

        private static func with(_ kind: Int32, _ port: UInt16, _ body: (UnsafePointer<sockaddr>, socklen_t) -> Int32) -> Int32 {
            if kind == AF_INET {
                var a = sockaddr_in()
                (a.sin_len, a.sin_family, a.sin_port, a.sin_addr.s_addr) = (UInt8(MemoryLayout<sockaddr_in>.size), sa_family_t(kind), port.bigEndian, inet_addr("127.0.0.1"))
                return withUnsafePointer(to: &a) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { body($0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
            }
            var a = sockaddr_in6()
            (a.sin6_len, a.sin6_family, a.sin6_port, a.sin6_addr) = (UInt8(MemoryLayout<sockaddr_in6>.size), sa_family_t(kind), port.bigEndian, in6addr_loopback)
            return withUnsafePointer(to: &a) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { body($0, socklen_t(MemoryLayout<sockaddr_in6>.size)) } }
        }
        /// The port stands at the same place in both kinds.
        private static func port(of s: Int32) -> UInt16? {
            var a = sockaddr_in6(), size = socklen_t(MemoryLayout<sockaddr_in6>.size)
            return withUnsafeMutablePointer(to: &a) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(s, $0, &size) } } == 0 ? a.sin6_port.byteSwapped : nil
        }
    }
}

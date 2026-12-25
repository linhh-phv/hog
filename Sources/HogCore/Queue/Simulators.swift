import Foundation

/// iOS simulators. macOS starts each under a `launchd_sim` of its own, whose parent is launchd, whoever asked for one: so its two hundred processes are in nobody's tree, and the command that works it
/// seems to use next to nothing of what it asked for. What they hold is missing in the free level already, and must not be kept for the command a second time (`Ticket.elsewhere`).
enum Simulators {
    /// Is one on? Then whoever starts it again starts nothing.
    @Sendable static func isOn() -> Bool { ProcessTree.table().contains { $0.ppid == 1 && ProcessTree.name($0.id.pid) == "launchd_sim" } }

    /// What those hold that were started since then (milliseconds since 1970).
    static func heldGb(since: Double, rows: [ProcessTree.Row] = ProcessTree.table(), name: (Int32) -> String = ProcessTree.name,
                       footprint: (Int32) -> Double = { Double(ProcessReader.rusage($0)?.ri_phys_footprint ?? 0) / MachineProbe.gib }) -> Double {
        var found = rows.filter { $0.ppid == 1 && Double($0.id.sec + 1) * 1000 >= since && name($0.id.pid) == "launchd_sim" }.map(\.id.pid)
        guard !found.isEmpty else { return 0 }
        let children = Dictionary(grouping: rows, by: \.ppid)
        var at = 0
        while at < found.count {
            found += (children[found[at]] ?? []).map(\.id.pid)
            at += 1
        }
        return found.reduce(0) { $0 + footprint($1) }
    }
}

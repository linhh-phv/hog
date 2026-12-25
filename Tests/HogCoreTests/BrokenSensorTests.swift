import Foundation
import Testing
@testable import HogCore

/// A command that broke down has measured nothing: "no connections" makes a thing look forgotten.
@Suite struct BrokenSensorTests {
    @Test(arguments: [("kill -9 $$", false), ("echo p1; echo n127.0.0.1:1; kill -9 $$", false), ("exit 2", false), ("echo 'lsof: no memory' >&2; exit 1", false),
                      ("exit 1", true), ("echo p7; echo 'n127.0.0.1:5432->127.0.0.1:50000'", true), ("echo p7; echo 'n127.0.0.1:5432->127.0.0.1:50000'; echo 'lsof: a warning' >&2; exit 1", true)])
    func lsofIsBelievedOnlyWhenItCameToItsEnd(script: String, isMeasured: Bool) throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("hog-lsof-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let fake = dir.appendingPathComponent("lsof")
        try Data("#!/bin/sh\n\(script)\n".utf8).write(to: fake)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fake.path)
        let network = ExternalSensors(locator: CommandLocator(home: dir.path, overrides: ["lsof": [fake.path]]), home: dir.path).network()
        #expect((network.value != nil) == isMeasured && (network.status.status == .ok) == isMeasured, "\(network.status)")
    }

    /// Without Claude Code there is no folder, and that is an answer. One that cannot be read is none.
    @Test func noFolderMeansNoSessions() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("hog-none-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: home.appendingPathComponent(".claude"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }
        let none = ExternalSensors(locator: CommandLocator(home: home.path, overrides: [:]), home: home.path).claudeSessions()
        #expect(none.value?.isEmpty == true && none.status.status == .unavailable)
        try Data().write(to: home.appendingPathComponent(".claude/sessions"))
        #expect(ExternalSensors(locator: CommandLocator(home: home.path, overrides: [:]), home: home.path).claudeSessions().value == nil)
    }
}

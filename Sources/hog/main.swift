import Foundation
import HogCore

let argv = Array(CommandLine.arguments.dropFirst())
// Before anything else: `hog run` handles signals itself, because it has a whole tree of processes to clean up.
if QueueCommands.handles(argv) { exit(QueueCommands.main(argv)) }
if KeeperCommands.handles(argv) { exit(KeeperCommands.main(argv)) }

Command.forwardSignals()

do {
    let args = try Args(argv)
    exit(CLI(args).run().rawValue)
} catch {
    FileHandle.standardError.write(Data("hog: \(error)\nhog help\n".utf8))
    exit(Exit.usage.rawValue)
}

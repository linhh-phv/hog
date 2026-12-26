import Darwin
import Foundation

/// What a command is called on the menu: the tool it runs and the project it works for. Worked out once, when its ticket is written: finding the project asks the disk, and whoever
/// draws the queue every second must not (`QueueWatch`).
public enum JobLabel {
    /// What is asked of the disk. Tests answer themselves.
    public struct Disk: Sendable {
        /// The `.git` of a folder: its text when it is a file (a linked worktree says where the main checkout is), `""` when it is a folder, `nil` when there is none.
        public var git: @Sendable (String) -> String?
        public var isFolder: @Sendable (String) -> Bool
        public init(git: @escaping @Sendable (String) -> String?, isFolder: @escaping @Sendable (String) -> Bool) { self.git = git; self.isFolder = isFolder }

        public static let real = Disk(git: { folder in
            var s = stat()
            let path = folder + "/.git"
            guard stat(path, &s) == 0 else { return nil }
            guard s.st_mode & S_IFMT == S_IFREG, s.st_size < 4096, let data = FileManager.default.contents(atPath: path) else { return "" }
            return String(decoding: data, as: UTF8.self)
        }, isFolder: { path in
            var s = stat()
            return stat(path, &s) == 0 && s.st_mode & S_IFMT == S_IFDIR
        })
    }

    struct Repo: Equatable { var root: String, name: String }

    /// `command`: as it was given to `hog run`; empty for a shell that was running already, then `name` is all there is. `name`: what the caller called it — the command, or a
    /// few words about it. `kind`: the families of heavy tools found in it (`Gate.kind`). `nil` where hog cannot tell: the menu then shows the command and no project.
    public static func make(command: [String], name: String?, kind: String?, cwd: String, place: String?, disk: Disk = .real) -> (tool: String?, project: String?) {
        let said = name.flatMap { CommandWords.isDescription($0) ? $0 : nil }
        let line = command.isEmpty ? (said == nil ? name ?? "" : "") : command.joined(separator: " ")
        let tool = CommandWords.tool(line) ?? CommandWords.tool(family: kind)
        return (tool, project(line: line, said: said, entered: command.isEmpty, cwd: cwd, place: place, disk))
    }

    /// In this order: the checkout the command goes to or names, when that is another one than hog was called in; the checkout hog was called in; the place its caller named; the
    /// name its caller put before a colon ("web-app: all tests"). A folder that only keeps the checkouts of other projects is not a project itself: there the caller's word comes first.
    /// `entered`: a shell that the gate sent here. Its `place` is where the heavy part of its line runs, which the gate has read from the line; the folder it was in before knows less.
    static func project(line: String, said: String?, entered: Bool = false, cwd: String, place: String?, _ disk: Disk) -> String? {
        let subject = said.flatMap(CommandWords.subject)?.subject
        let words = line.split(whereSeparator: \.isWhitespace).map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "\"'();")) }
        let own = repo(above: cwd, disk)
        func chosen(_ r: Repo) -> String {
            guard isShelf(r.root, disk) else { return r.name }
            // "web-app/fix-login": what `Gate.place` calls a checkout kept under `worktrees/`.
            let pair = place.map { $0.split(separator: "/") }.flatMap { $0.count == 2 ? String($0[0]) : nil }
            return subject ?? pair ?? r.name
        }
        if let i = words.firstIndex(of: "cd"), i + 1 < words.count, let to = resolve(words[i + 1], cwd), let r = repo(above: to, disk), r != own { return chosen(r) }
        for word in words.prefix(64) {
            let value = word.hasPrefix("-") ? word.split(separator: "=", maxSplits: 1).dropFirst().first.map(String.init) : word
            guard let value, value.contains("/"), let path = resolve(value, cwd), let r = repo(above: path, disk), r != own else { continue }
            // A script kept somewhere else is not what the command works on; a checkout inside the one hog was called in is.
            if own.map({ r.root.hasPrefix($0.root + "/") }) ?? true { return chosen(r) }
        }
        let named = place?.split(separator: "/").first.map(String.init)
        if entered, let named { return own.map { isShelf($0.root, disk) } == true ? subject ?? named : named }
        if let own { return chosen(own) }
        if let named { return named }
        return subject
    }

    /// `nil` for what is not a path that can be followed: a variable, a pattern, an address.
    static func resolve(_ word: String, _ cwd: String) -> String? {
        guard !word.isEmpty, !word.contains(where: { "$*?{}`".contains($0) }), !word.contains("://") else { return nil }
        let path = word.hasPrefix("/") ? word : word.hasPrefix("~") ? (word as NSString).expandingTildeInPath : cwd + "/" + word
        return path.hasPrefix("/") ? (path as NSString).standardizingPath : nil
    }

    /// The checkout a path is in: the nearest folder above it that has a `.git`. A linked worktree is called what its main checkout is called, whatever its own folder's name.
    static func repo(above path: String, _ disk: Disk) -> Repo? {
        var folder = path
        for _ in 0..<40 where folder.count > 1 {
            if let git = disk.git(folder) { return Repo(root: folder, name: mainName(git) ?? (folder as NSString).lastPathComponent) }
            folder = (folder as NSString).deletingLastPathComponent
        }
        return nil
    }

    /// `gitdir: /somewhere/web-app/.git/worktrees/fix-login` → `web-app`
    static func mainName(_ git: String) -> String? {
        guard git.hasPrefix("gitdir:"), let cut = git.range(of: "/.git/") else { return nil }
        let name = (git[..<cut.lowerBound].trimmingCharacters(in: .whitespaces) as NSString).lastPathComponent
        return name.isEmpty || name.hasPrefix(".") || name.hasPrefix("gitdir") ? nil : name
    }

    /// Does this checkout keep those of other projects (`worktrees/`, `repos/`)?
    static func isShelf(_ root: String, _ disk: Disk) -> Bool { disk.isFolder(root + "/worktrees") || disk.isFolder(root + "/repos") }
}

extension CommandWords {
    /// Tools by the words their command begins with, as a person calls them. The first match of each part of a line counts.
    static let tools: [(words: [String], name: String)] = [
        (["swift", "test"], "swift test"), (["swift", "build"], "swift build"), (["swiftc"], "swiftc"), (["xcodebuild"], "xcodebuild"),
        (["go", "test"], "Go test"), (["go", "build"], "Go build"), (["cargo", "test"], "cargo test"), (["cargo", "build"], "cargo build"),
        (["jest"], "Jest"), (["vitest"], "Vitest"), (["playwright"], "Playwright"), (["cypress"], "Cypress"), (["pytest"], "pytest"), (["maestro"], "Maestro"),
        (["eslint"], "ESLint"), (["tsc"], "tsc"), (["vite"], "Vite"), (["webpack"], "webpack"), (["next", "build"], "Next build"), (["gradle"], "Gradle"), (["gradlew"], "Gradle"),
        (["deno"], "Deno"), (["expo"], "Expo"), (["pod"], "CocoaPods"), (["flutter"], "Flutter"), (["docker"], "Docker"),
    ]
    /// The same for a family of heavy tools (`HeavyFamily`), where its name is all hog has: the command was a script, or somebody described it.
    static let toolFamilies: [String: String] = [
        "jest": "Jest", "node-test": "node --test", "eslint": "ESLint", "typescript": "tsc", "xcode": "xcodebuild", "gradle": "Gradle", "swift": "swift", "go": "Go", "deno": "Deno", "rust": "cargo", "pytest": "pytest",
        "browser-test": "Browser test", "ios-simulator": "Simulator", "android-emulator": "Emulator", "flutter": "Flutter", "cocoapods": "CocoaPods", "containers": "Docker", "react-native": "React Native",
    ]
    /// Words that run a script of the project, and say nothing about which tool that is.
    private static let runners: Set<String> = ["yarn", "npm", "pnpm", "bun", "run", "exec", "dlx"]

    /// "Jest", "swift test", "ESLint + tsc": the tools a command line runs, two at most. `nil` when hog knows none of them.
    static func tool(_ raw: String) -> String? {
        guard !raw.isEmpty, !isDescription(raw) else { return nil }
        var found: [String] = []
        let parts = raw.split(whereSeparator: \.isWhitespace).split { ["&&", "||", ";", "|"].contains($0) }
        for part in parts.prefix(16) {
            var words = short(part.joined(separator: " ")).split(whereSeparator: \.isWhitespace).map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "\"'();")) }
            while let first = words.first, runners.contains(first) || first.hasPrefix("-") { words.removeFirst() }
            guard let program = words.first.map({ ($0 as NSString).lastPathComponent.lowercased() }) else { continue }
            let next = words.dropFirst().first { !$0.hasPrefix("-") }
            if let hit = tools.first(where: { $0.words[0] == program && ($0.words.count == 1 || $0.words[1] == next) }), !found.contains(hit.name) { found.append(hit.name) }
        }
        return found.isEmpty ? nil : found.prefix(2).joined(separator: " + ")
    }

    /// `kind` as the log has it: families joined by `+`, and perhaps how much of the project (`jest+eslint:few`).
    static func tool(family kind: String?) -> String? {
        let names = (kind?.split(separator: ":").first ?? "").split(separator: "+").compactMap { toolFamilies[String($0)] }
        return names.isEmpty ? nil : names.prefix(2).joined(separator: " + ")
    }

    /// "web-app: all tests" → ("web-app", "all tests"): what a caller names before a colon is what the command is for. `nil` without such a name.
    static func subject(_ said: String) -> (subject: String, rest: String)? {
        guard let colon = said.firstIndex(of: ":") else { return nil }
        let subject = said[..<colon], rest = said[said.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        guard (2...40).contains(subject.count), subject.first?.isLetter == true, !rest.isEmpty, subject.allSatisfy({ $0.isLetter || $0.isNumber || "-_.".contains($0) }) else { return nil }
        return (String(subject), rest)
    }
}

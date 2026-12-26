import Foundation

/// What everybody else runs on a machine like this one, as `ps` shows it: the editor and what is in it, sessions and their shells, what the person has open, and the tools any session may be using right now. A
/// pattern that finds one of these finds theirs too. Trying it out here says more than a list of forbidden words: `n.de`, `Code Helper` and `shell-snapshots` need no rule of their own.
enum Everybody {
    struct Program: Sendable {
        /// What `killall` and `pkill` without `-f` look at.
        var name: String
        /// What `-f` looks at.
        var line: String
        var isHog = false
        /// Of one that runs right now: the number of its parent, and of its group.
        var parent: Int32 = 0, group: Int32 = 0
        /// Its folder and its ports. Asked only when a line goes by those.
        var opened: @Sendable () -> ProcessReader.Opened = { .init() }
    }

    static let programs: [Program] = {
        let home = NSHomeDirectory(), code = "/Applications/Visual Studio Code.app/Contents", helper = code + "/Frameworks/Code Helper"
        let data = " --user-data-dir=\(home)/Library/Application Support/Code", simulator = "\(home)/Library/Developer/CoreSimulator/Devices/0"
        func app(_ name: String, _ folder: String = "/Applications") -> Program { Program(name: name, line: "\(folder)/\(name).app/Contents/MacOS/\(name)") }
        /// A tool of a project: which project is just what a pattern has to say.
        func tool(_ name: String, _ rest: String = "") -> [Program] { [Program(name: "node", line: "node /-/node_modules/.bin/\(name)\(rest)"), Program(name: name, line: "npm exec \(name)\(rest)")] }
        func plain(_ line: String) -> Program { Program(name: (line.prefix { $0 != " " } as Substring).split(separator: "/").last.map(String.init) ?? line, line: line) }
        return [
            Program(name: "Code", line: code + "/MacOS/Code"),
            Program(name: "Code Helper", line: helper + ".app/Contents/MacOS/Code Helper --type=gpu-process" + data),
            Program(name: "Code Helper (Plugin)", line: helper + " (Plugin).app/Contents/MacOS/Code Helper (Plugin) --type=utility" + data),
            Program(name: "Code Helper (Renderer)", line: helper + " (Renderer).app/Contents/MacOS/Code Helper (Renderer) --type=renderer" + data),
            Program(name: "Code Helper (GPU)", line: helper + " (GPU).app/Contents/MacOS/Code Helper (GPU)" + data),
            Program(name: "claude", line: "\(home)/.vscode/extensions/anthropic.claude-code-2.1.0-darwin-arm64/resources/native-binary/claude --output-format stream-json --verbose"),
            Program(name: "claude", line: "\(home)/.local/share/claude/versions/2.1.0 --resume"),
            Program(name: "zsh", line: "/bin/zsh -c source \(home)/.claude/shell-snapshots/snapshot-zsh-1.sh && eval"), plain("/bin/bash -l"), plain("/bin/sh -c"),
            plain("/opt/homebrew/bin/node " + code + "/Resources/app/extensions/node_modules/typescript/lib/tsserver.js --useInferredProjectPerProjectRoot"),
            app("Google Chrome"), app("Safari"), app("Cursor"), app("Electron"), app("Xcode"), app("Docker"), app("OrbStack"), app("Slack"), app("Terminal", "/System/Applications/Utilities"),
            app("Finder", "/System/Library/CoreServices"), app("Simulator", "/Applications/Xcode.app/Contents/Developer/Applications"), Program(name: "iTerm2", line: "/Applications/iTerm.app/Contents/MacOS/iTerm2"),
            Program(name: "OrbStack Helper", line: "/Applications/OrbStack.app/Contents/Frameworks/OrbStack Helper.app/Contents/MacOS/OrbStack Helper vmgr"), plain("/Applications/Docker.app/Contents/MacOS/com.docker.backend run"),
            Program(name: "launchd_sim", line: "launchd_sim \(simulator)/data/var/run/launchd_bootstrap.plist"),
            plain("/Library/Developer/PrivateFrameworks/CoreSimulator.framework/XPCServices/com.apple.CoreSimulator.CoreSimulatorService.xpc/Contents/MacOS/com.apple.CoreSimulator.CoreSimulatorService"),
            plain("tmux new -s main"), plain("screen -S main"), plain("ssh me@host"), plain("git status"), plain("watchman --foreground"), plain("adb -L tcp:5037 fork-server server --reply-fd 4"),
            plain("java -cp gradle-launcher.jar org.gradle.launcher.daemon.bootstrap.GradleDaemon 8.0"), plain("java -classpath maestro.jar maestro.cli.AppKt test"),
            plain("postgres -D /opt/homebrew/var/postgres"), plain("redis-server *:6379"), plain("mysqld --basedir=/opt"), plain("mongod --config x.conf"), plain("supabase start"), plain("ollama serve"),
            plain("ruby /opt/homebrew/bin/pod install"), plain("python3.12 -m pytest"), plain("Python -m http.server"), plain("deno run -A"), plain("bun run dev"), plain("npm run dev"), plain("yarn start"), plain("pnpm dev"),
            plain("swift-build -c debug"), plain("swift-frontend -frontend -c"), plain("swiftpm-testing-helper"), plain("/Applications/Xcode.app/Contents/Developer/usr/bin/xcodebuild build"), plain("cargo build"), plain("rustc --crate-name"), plain("go test ./..."),
            Program(name: "hog", line: "\(home)/Applications/Hog.app/Contents/MacOS/hog keeper", isHog: true), Program(name: "HogBar", line: "\(home)/Applications/Hog.app/Contents/MacOS/HogBar", isHog: true),
        ] + [("jest", " --maxWorkers=2"), ("vitest", ""), ("metro", ""), ("tsc", " --noEmit"), ("eslint", " ."), ("vite", ""), ("next", " dev"), ("next-server", ""), ("webpack", " serve"), ("esbuild", " --service"), ("turbo", " run dev"),
             ("playwright", " test"), ("expo", " start"), ("react-native", " start"), ("storybook", " dev")].flatMap { tool($0.0, $0.1) }
    }()

    /// `running`: nothing that everybody has, but these run right now and are not the caller's (`RunningPrograms`).
    enum Whose: Equatable { case others, hog, running([String]) }

    /// What the patterns of the line at hand may still take. Counted is what this thread really works on them: on a busy machine nothing takes longer by that.
    private final class Budget: @unchecked Sendable {
        var leftMs: Double
        private let find: () -> [Program]
        /// Only a line that stops something by a pattern needs to know: then hog asks, once.
        lazy var running = find()
        init(_ ms: Double, _ find: @escaping () -> [Program]) { leftMs = ms; self.find = find }
    }
    @TaskLocal private static var budget: Budget?

    /// Everything that `body` tries out has to be done in this time together: a line may stop things a hundred times.
    static func within<T>(ms: Double, running: @escaping () -> [Program] = { [] }, _ body: () -> T) -> T {
        guard budget == nil else { return body() }
        return $budget.withValue(Budget(ms, running)) { body() }
    }

    /// Whose programs the pattern finds, `nil` = nobody's of these. `whole`: it has to fit all of the name or line (`-x`). What is no pattern at all is looked for as it stands. One that would take for ever
    /// to try out, `([a-z]+)*$`, counts as finding them: the session waits for the answer.
    /// `isListed`: it is tried on the lines of `ps` and `pgrep -l`, which have the number, or the user and nine columns more, in front.
    static func finds(_ pattern: String, inLines: Bool, whole: Bool = false, ignoresCase: Bool = false, isListed: Bool = false, withinMs: Double = 200) -> Whose? {
        let pattern = translated(pattern), front = isListed && pattern.contains(where: { "^\\[".contains($0) }) ? ["", "12345 ", NSUserName() + " 12345 0.0 0.1 412345678 12345 ?? S 1:00PM 0:01.23 "] : [""]
        let options: NSRegularExpression.Options = ignoresCase ? .caseInsensitive : []
        let rx = Rx(whole ? "^(?:\(pattern))$" : pattern, options), literal = rx.re == nil ? Rx(NSRegularExpression.escapedPattern(for: pattern), options) : rx
        // An ordinary pattern needs a fifth of a millisecond, at worst one on a slow core, and gets that whatever those before it took: until dozens of hard ones have used that up as well.
        if let budget, budget.leftMs < -600 { return .others }
        let start = Rx.workedNs(), end = start + UInt64(min(withinMs, max(budget?.leftMs ?? withinMs, 12)) * 1e6)
        defer { budget?.leftMs -= Double(Rx.workedNs() - start) / 1e6 }
        var found: [Program] = []
        /// `nil` = there is no answer in the time there is.
        func isFound(_ p: Program) -> Bool? {
            for f in front {
                guard let yes = literal.test(f + (inLines ? p.line : p.name), before: end) else { return nil }
                if yes { return true }
            }
            return false
        }
        for p in programs {
            guard let yes = isFound(p) else { return .others }
            if yes { found.append(p) }
        }
        guard found.isEmpty else { return found.allSatisfy(\.isHog) ? .hog : .others }
        for p in budget?.running ?? [] {
            guard let yes = isFound(p) else { return .others }
            if yes { found.append(p) }
        }
        return found.isEmpty ? nil : .running(found.map(\.name))
    }

    /// As macOS reads a pattern (`regcomp`), written for `NSRegularExpression`: in `[…]` a `[`, `&` or `\` is nothing but itself, `[[.-.]]` is a `-`, and `[[:<:]]`, `\<` stand where a word begins.
    static func translated(_ pattern: String) -> String {
        guard pattern.contains("[") || pattern.contains(#"\<"#) || pattern.contains(#"\>"#) else { return pattern }
        let plain = pattern.replacingOccurrences(of: "[[:<:]]", with: #"\b(?=\w)"#).replacingOccurrences(of: "[[:>:]]", with: #"\b(?<=\w)"#)
        return brackets.replace(plain) { g in
            guard let all = g[0] else { return "" }
            if all == #"\<"# || all == #"\>"# { return #"\b"# }
            guard all.hasPrefix("["), let inner = g[2] else { return all }
            return "[" + (g[1] ?? "") + insides.replace(inner) { i in i[1] ?? i[2].map { NSRegularExpression.escapedPattern(for: $0) } ?? "\\" + (i[0] ?? "") } + "]"
        }
    }
    private static let brackets = Rx(#"\\.|\[(\^?)(\]?(?:\[:\w+:\]|\[\.[^\]]+\.\]|\[=[^\]]+=\]|[^\]])*)\]"#)
    private static let insides = Rx(#"(\[:\w+:\])|\[[.=]([^\]]+)[.=]\]|[\[\]&\\]"#)

    /// Those that run right now, are not the caller's and are meant by it, by name.
    static func running(_ isMeant: (Program) -> Bool) -> [String] { (budget?.running ?? []).filter(isMeant).map(\.name) }

    static func named(_ name: String) -> Whose? {
        if let p = programs.first(where: { $0.name.lowercased() == name }) { return p.isHog ? .hog : .others }
        let found = (budget?.running ?? []).filter { $0.name.lowercased() == name }
        return found.isEmpty ? nil : .running(found.map(\.name))
    }
}

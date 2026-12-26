import Foundation

/// Which processes a piece of text names, as far as the refusal rules care: `pgrep`, `ps` and what filters their lines.
struct PidList: Sendable, Equatable {
    /// Every process there is, or nearly.
    var everything = false
    /// Found by something that matches too much.
    var reasons: [KillRules.Reason] = []
    /// Read by a `while read x` whose input is only named after its `done`.
    var readLater = false
    /// Its lines are connections, `lsof -i`: each says a port. `listensOnly`: of those only whoever waits for one.
    var listsPorts = false, listensOnly = false
    /// Its lines are commands that stop them, `… | awk '{print "kill " $2}'`: a shell that reads them does.
    var areKills = false

    var isEmpty: Bool { !everything && reasons.isEmpty }

    static func + (a: PidList, b: PidList) -> PidList {
        PidList(everything: a.everything || b.everything, reasons: a.reasons + b.reasons.filter { !a.reasons.contains($0) }, readLater: a.readLater || b.readLater,
                listsPorts: a.listsPorts || b.listsPorts, listensOnly: a.isEmpty ? b.listensOnly : b.isEmpty ? a.listensOnly : a.listensOnly && b.listensOnly, areKills: a.areKills || b.areKills)
    }
}

/// One argument once the shell has worked it out. What hog cannot know stays as typed (`$x`), a substitution becomes `$_`.
struct ShellArg: Sendable {
    var text: String
    var pids = PidList()
    /// Nothing but a variable or a substitution hog does not know, not in quotes: when it is empty the argument is not there at all.
    var maybeNothing = false
    /// It says `--when-away` only if a condition came true (`ShellNode.isMaybe`).
    var isLaterMaybe = false

    /// One variable or substitution, and nothing else.
    static let lone = Rx(#"^\$(\w+|\{[^}]*\})$"#)
}

/// What a command writes, or gets to read.
struct ShellStream: Sendable {
    /// `nil` = not known.
    var text: String?
    var pids = PidList()

    static let unknown = ShellStream(text: nil)
    static let nothing = ShellStream(text: "")

    /// One after the other. In place: a loop may write thousands of lines.
    static func += (a: inout ShellStream, b: ShellStream) {
        if let more = b.text { a.text?.append(more) } else { a.text = nil }
        if !b.pids.isEmpty || b.pids.readLater { a.pids = a.pids + b.pids }
    }
}

/// Follows a line through everything it starts: `cd`, variables, arguments, functions, `eval`, `bash -c`, scripts and package scripts,
/// files the line itself writes. One walk collects both what is heavy and what stops too much, so both see the same line.
///
/// Nothing is executed and only small files are read. How far it goes is bounded; what it did not reach counts as not found.
final class ShellWalk {
    struct Value {
        /// `nil` = not known.
        var words: [String]?
        /// The words of a `for`: one of them at a time.
        var choices = false
        var pids = PidList()
        /// There is something in it only if a condition came true: `[ … ] && x=1`.
        var isMaybe = false
        /// See `ShellArg.isLaterMaybe`.
        var isLaterMaybe = false

        /// Of a long list hog does not ask every word.
        private var isEmpty: Bool { words.map { $0.count < 9 && $0.allSatisfy(\.isEmpty) } ?? true }

        /// This is said behind a condition, in the place of `before` or on top of it. What was there before is there either way.
        mutating func depend(on before: Value?) {
            isMaybe = before.map { $0.isEmpty || $0.isMaybe } ?? true
            if HeavyScan.saysLater(words) { isLaterMaybe = before.map { $0.isLaterMaybe || !HeavyScan.saysLater($0.words) } ?? true }
        }

        /// What another branch has put behind `old`, put behind this one too.
        mutating func add(_ longer: Value, behind old: [String], _ change: Change) {
            (choices, pids, isMaybe, isLaterMaybe) = (false, pids + longer.pids, longer.isMaybe, isLaterMaybe || longer.isLaterMaybe)
            if change == .words {
                // In place: a `case` may have thousands of branches.
                if words == nil { words = [] }
                words?.append(contentsOf: (longer.words ?? []).dropFirst(old.count))
                return
            }
            if words?.count != 1 { words = [words?.joined() ?? ""] }
            words?[0] += Substring((longer.words?.first ?? "").utf8.dropFirst(old.reduce(0) { $0 + $1.utf8.count }))
        }
    }

    /// What was done to a variable: only `x+=(…)`, only `x+=…`, or anything else.
    enum Change { case words, text, any }

    struct Shell {
        var cwd: String
        private(set) var vars: [String: Value]
        /// Set or unset since the branch of a `case` began. `nil` = in none.
        private(set) var touched: [String: Change]?
        /// `nil` = a function nobody called.
        var args: [ShellArg]?
        /// `$0`
        var name: String?
        /// Scripts, `eval`, `bash -c` around this one.
        var depth = 0
        var calls = 0
        /// Programs that start another one with their own arguments: `npx npx npx x`.
        var nest = 0
        /// Which word of a `for` is looked at, and whether a command around this one goes through them already.
        var choice = 0
        var isChoosing = false
        /// It has its turn already: only what stops too much still counts, and what whoever sits at the machine would feel.
        var queued = false
        /// In a package script that counts by its name: what is in it is not counted again.
        var counted = false
        /// Said once, it goes for the rest of the line (`HOG_ASKED="…" cd ios && xcodebuild`). `isExported`: every command after it hears of it as well.
        var leave: Leave?
        var isExported = false
        /// In a function that nobody calls, as far as hog sees.
        var isGuess = false
        /// Behind a condition, here or where this was called from (`ShellNode.isMaybe`).
        var isMaybe = false
        /// In a file that was read with `source`, or in a function from one.
        var library = false
        /// In a container: its files are not the ones here.
        var elsewhere = false

        /// `( … )`, `$(…)`, `bash x.sh`: sees everything, and what it changes stays inside.
        func inside() -> Shell { self }

        init(cwd: String, vars: [String: Value], args: [ShellArg]?) { (self.cwd, self.vars, self.args) = (cwd, vars, args) }

        mutating func set(_ name: String, _ value: Value?, _ change: Change = .any) {
            vars[name] = value
            touch(name, change)
        }

        /// `x+=…`, `x+=(…)`. In place: a list may have thousands of words, and a line may add to it as often.
        mutating func add(_ name: String, _ value: Value, _ change: Change) {
            vars[name, default: Value(words: [])].add(value, behind: [], change)
            touch(name, change)
        }

        private mutating func touch(_ name: String, _ change: Change) {
            guard touched != nil else { return }
            let before = touched?[name] ?? change
            touched?[name] = before == change ? change : .any
        }

        /// The same shell where a branch begins.
        func atBranch() -> Shell {
            var s = self
            s.touched = [:]
            return s
        }

        /// What a branch that began as `start` has left counts from here on. `replaced`: what the ones before it have given another value.
        mutating func take(_ branch: Shell, since start: Shell, _ replaced: inout Set<String>) {
            for (name, change) in branch.touched ?? [:] {
                if change == .any { replaced.insert(name) }
                // `x+=(…)` in several of them: what each has added, one after the other.
                guard change != .any, !replaced.contains(name), let value = branch.vars[name] else {
                    set(name, branch.vars[name])
                    continue
                }
                vars[name, default: Value(words: [])].add(value, behind: start.vars[name]?.words ?? [], change)
                touch(name, change)
            }
            if branch.cwd != start.cwd { cwd = branch.cwd }
            // What a `shift` took away. Of `if` and `else` both take, too.
            if let before = start.args, let left = branch.args, left.count < before.count { args = args.map { Array($0.dropFirst(before.count - left.count)) } }
            if branch.leave != start.leave || branch.isExported != start.isExported { (leave, isExported) = (.first([branch.leave, leave].compactMap { $0 }), branch.isExported) }
        }

        func inside(args: [ShellArg], name: String?) -> Shell {
            var s = self
            (s.args, s.name, s.depth) = (args, name, depth + 1)
            return s
        }
    }

    /// `id`: another one of the same name is another function.
    struct Function { var id: Int; var body: [ShellNode]; var shell: Shell }

    /// A `case` that is open: what there was before it, and what its branches have left so far.
    private struct Fork {
        let shell: Shell, turn: (Bool, Bool), functions: [String: Function], answers: [String: ShellStream], settings: Int, definitions: Int
        var isInBranch = false, mark: Int, replaced: Set<String> = []
        var after: (shell: Shell, turn: (Bool, Bool), functions: [String: Function])
    }
    /// `deeper`: how many more are open in there than anybody writes. These are only counted: each one that is remembered keeps all there is a second time.
    private struct Forks { var open: [Fork] = [], deeper = 0 }

    let scan: HeavyScan
    private(set) var hits: [HeavyHit] = []
    /// See `HeavyScan.Findings`.
    private(set) var disturbing: [HeavyHit] = []
    private(set) var later: String?
    private(set) var unheard: Leave?
    private(set) var mumbled: String?
    private(set) var contradictsItself = false
    private(set) var asked: Leave?
    private(set) var kills: [KillRules.Reason] = []
    /// Numbers given to `kill`.
    private(set) var stopped: [Int32] = []
    /// Heavy things met so far, counted even when they already have a turn.
    private(set) var met = 0

    /// What the line itself writes, and which processes that names.
    var files: [String: String] = [:]
    private var lists: [String: PidList] = [:]
    /// What is on disk, read once.
    private var disk: [String: Script?] = [:]
    struct Script { var text: String; var nodes: [ShellNode]? }
    /// Scripts that put their own work in the queue.
    var queueing: [String: Bool] = [:]
    /// How many scripts around the command at hand.
    private var scripts = 0
    /// Files looked into for heavy libraries, and how many imports deep.
    var searched: [String: Int] = [:]
    var packages: [String: [String: String]] = [:]
    private var functions: [String: Function] = [:]
    /// What a function wrote when it was called with the same arguments in the same folder. A library of functions that call each
    /// other would take for ever otherwise, and one that calls itself too.
    private var answers: [String: ShellStream] = [:]
    /// How often `--when-away` did not count because of a condition around it.
    private var doubts = 0
    /// Goes up with every variable set outside a function: the same call may do something else now.
    private var settings = 0
    /// How many functions were defined so far, and those that somebody called.
    private var definitions = 0, called: Set<Int> = []
    /// `known`: it was defined in `( … )`, and these are the functions there were in there.
    private var defined: [(name: String, id: Int, known: [String: Function]?)] = []
    private var kept = 0
    /// What the branches so far had to copy: each begins with everything there was in front of its `case`.
    private var copied = 0
    /// The line has asked for its turn (`hog enter`); `isSettled`: and when it may run has been said there.
    var hasTurn = false, isSettled = false
    private var killsWhatIsRead = false
    private var pipes = 0

    /// Enough for any script people write; one made to be endless stops here. The line itself is always read to its end. Libraries
    /// have a share of their own: a version manager that `~/.zprofile` loads must not use up what comes after it needs.
    private var steps = 0, librarySteps = 0, bytes = 0, filled = 0
    private static let maxSteps = 12_000, maxLibrarySteps = 3_000, maxBytes = 4_000_000, maxDepth = 5, maxCalls = 12, maxChoices = 8, maxForks = 20, maxKept = 50, maxCopied = 2_000_000, maxHits = 200
    static let maxNest = 8, maxSearched = 400

    init(_ scan: HeavyScan) { self.scan = scan }

    // MARK: - Findings

    func add(_ hit: HeavyHit, _ sh: Shell) {
        met += 1
        var h = hit
        (h.isQueued, h.folder) = (sh.queued || hasTurn, h.folder ?? sh.cwd)
        // What may be called in a way hog does not see needs a turn. Nobody is refused, or sent away for hours, on a guess.
        if sh.isGuess {
            guard !h.stays else { return }
            h.disturbs = false
        }
        if h.disturbs {
            (h.leave, h.isNamed) = (sh.leave, scripts == 0)
            if case .noBuild? = h.leave, h.isNamed { (h.leave, contradictsItself) = (nil, true) }
        }
        if h.isQueued || sh.counted {
            if h.disturbs, !isSettled, disturbing.count < Self.maxHits { disturbing.append(h) }
        } else if hits.count < Self.maxHits, !hits.contains(h) { hits.append(h) }
    }

    private func add(_ reasons: [KillRules.Reason]) { for r in reasons where kills.count < Self.maxHits && !kills.contains(r) { kills.append(r) } }

    /// Room for text that takes the place of something shorter: `x=$x$x`, `cat f >> f` double it every time.
    private func hasRoom(for text: some StringProtocol) -> Bool {
        filled += text.utf8.count + 1
        return filled <= Self.maxBytes
    }

    /// hog's own installer stops the hog that runs and starts the new one, and the other one removes it for good. Nobody else's script has to do with either.
    func refuse(_ reasons: [KillRules.Reason]) {
        add(installers == 0 ? reasons : reasons.filter { if case .hogItself = $0 { false } else { true } })
    }
    private var installers = 0, installs: [String: Bool] = [:]
    /// Asked once for each file: a script may be started a thousand times. Only what is on disk can be one.
    func isInstaller(_ file: String, _ script: String) -> Bool {
        if let known = installs[file] { return known }
        let `is` = files[file] == nil && script.contains("HogBar") && script.contains("launchctl")
        installs[file] = `is`
        return `is`
    }

    /// `bash -c '…'`, `( … )`, `$(…)`: sees what there is out here, and leaves nothing: no function it defined, and no answer of one, which was for in there. `isShell`: it is a program of its own, and so is the turn
    /// that it asks for; the others are parts of this shell, `$$` too.
    @discardableResult
    func apart<T>(isShell: Bool = true, _ body: () -> T) -> T {
        let known = (functions, answers), turn = (hasTurn, isSettled), before = (settings, definitions), mark = defined.count
        let out = body()
        if defined.count > mark {
            if isShell || kept >= Self.maxKept {
                guess(from: mark)
                defined.removeLast(defined.count - mark)
            } else {
                // What nobody has called in a part of this shell is guessed with all others, at the end: by then the line may have asked for its turn.
                kept += 1
                for n in mark..<defined.count where defined[n].known == nil { defined[n].known = functions }
            }
        }
        // When nothing was set or defined in there, what the functions answered is as true out here. A library that asks its functions in `$(…)` would take for ever otherwise.
        if isShell || before != (settings, definitions) || turn != (hasTurn, isSettled) { ((functions, answers), settings) = (known, before.0) }
        if isShell { (hasTurn, isSettled) = turn }
        return out
    }

    /// `( … )`, `$(…)`, `<(…)`. A function of its own: these stand in each other, and a stack has an end.
    private func aside(_ nodes: [ShellNode], _ sh: Shell, _ input: ShellStream) -> ShellStream {
        var inner = sh.inside()
        return apart(isShell: false) { run(nodes, &inner, input) }
    }

    /// A function nobody called may still be called in a way hog does not see.
    private func guess(from mark: Int) {
        guard defined.count > mark else { return }
        let known = answers, turn = (hasTurn, isSettled)
        for (name, id, inside) in defined[mark...] {
            guard let f = (inside ?? functions)[name], f.id == id, called.insert(id).inserted else { continue }
            let outside = functions
            if let inside { (functions, answers) = (inside, [:]) }
            defer { if inside != nil { (functions, answers) = (outside, [:]) } }
            var inner = f.shell
            (inner.args, inner.isGuess) = (nil, true)
            _ = run(f.body, &inner, .unknown)
            // Nor has the line a turn because of it.
            if turn != (hasTurn, isSettled) { ((hasTurn, isSettled), answers) = (turn, [:]) }
        }
        answers = known
    }

    /// A file on disk.
    func onDisk(_ path: String) -> Script? {
        if let known = disk[path] { return known }
        let found = scan.readFile(path).map { Script(text: $0) }
        disk[path] = .some(found)
        return found
    }

    /// A script taken apart, once however often it is called.
    private func nodes(_ path: String?, _ line: String) -> [ShellNode] {
        guard let path, files[path] == nil, let script = onDisk(path) else { return ShellReader.read(line) }
        if let known = script.nodes { return known }
        let fresh = ShellReader.read(line)
        disk[path]??.nodes = fresh
        return fresh
    }

    /// Runs `body` and says in which file what it found is.
    func naming(_ script: String, isInstaller: Bool = false, _ body: () -> Void) {
        let (h, k) = (hits.count, kills.count)
        scripts += 1
        if isInstaller { installers += 1 }
        body()
        if isInstaller { installers -= 1 }
        scripts -= 1
        for n in h..<hits.count { hits[n].script = script }
        for n in k..<kills.count { kills[n] = .inside(script, kills[n].bare) }
    }

    /// The caller says why what `body` finds is light.
    func believing(_ light: String?, _ body: () -> Void) {
        let h = hits.count
        body()
        if let light { for n in h..<hits.count { hits[n].light = light } }
    }

    // MARK: - Lines

    /// `path`: the file these lines are. `isLibrary`: read into the running shell (`source`), mostly for its functions.
    @discardableResult
    func text(_ line: String, _ sh: inout Shell, _ input: ShellStream = .unknown, path: String? = nil, isLibrary: Bool = false) -> ShellStream {
        if sh.depth > 0 {
            guard sh.depth <= Self.maxDepth, bytes + line.utf8.count <= Self.maxBytes else { return .unknown }
            bytes += line.utf8.count
        }
        let mark = defined.count, outer = sh.library
        sh.library = outer || isLibrary
        let out = run(nodes(path, line), &sh, input)
        sh.library = outer
        if !isLibrary { guess(from: mark) }
        return out
    }

    private func run(_ nodes: [ShellNode], _ sh: inout Shell, _ input: ShellStream) -> ShellStream {
        var out = ShellStream.nothing, last = ShellStream.nothing, forks = Forks()
        let around = sh.isMaybe
        defer {
            forks.deeper = 0
            while !forks.open.isEmpty { follow(.end, &forks, &sh) }
            sh.isMaybe = around
        }
        for (n, node) in nodes.enumerated() {
            sh.isMaybe = around || node.isMaybe
            if sh.library {
                librarySteps += 1
                guard librarySteps <= Self.maxLibrarySteps else { return .unknown }
            } else if sh.depth > 0 || sh.calls > 0 {
                steps += 1
                guard steps <= Self.maxSteps else { return .unknown }
            }
            let fed = node.piped ? last : input, feeds = n + 1 < nodes.count && nodes[n + 1].piped
            switch node {
            case .group(let g):
                if case .function(let name) = g.kind {
                    definitions += 1
                    functions[name] = Function(id: definitions, body: g.body, shell: sh)
                    answers = [:]
                    defined.append((name, definitions, nil))
                    last = .nothing
                    continue
                }
                let (stdin, target) = redirects(g.redirects, &sh, fed)
                if g.kind == .subshell {
                    last = aside(g.body, sh, stdin)
                } else { last = run(g.body, &sh, stdin) }
                last = write(last, to: target, sh)
            case .command(let c) where c.words.isEmpty:
                let (stdin, _) = redirects(c.redirects, &sh, .nothing)
                // `while read p; do kill $p; done < <(pgrep x)`
                if killsWhatIsRead, !stdin.pids.isEmpty { refuse(KillRules.reasons(stdin.pids)) }
                if killsWhatIsRead, let text = stdin.text { stop(text) }
                // `done | xargs kill`: everything the loop wrote. `$(<file)`: what is in there.
                last = feeds ? out : nodes.count == 1 ? stdin : .nothing
            case .command(let c): last = command(c, &sh, fed)
            case .fork(let f):
                follow(f, &forks, &sh)
                continue
            }
            if !feeds { out += last }
        }
        return out
    }

    /// `case`: every branch begins with what there was in front of it, whatever the one above has done, a turn it asked for too. Behind `esac` counts what any of them has left, as behind an `if` with its `else`.
    private func follow(_ f: ShellFork, _ forks: inout Forks, _ sh: inout Shell) {
        if f == .begin {
            guard forks.open.count < Self.maxForks, copied <= Self.maxCopied else { forks.deeper += 1; return }
            forks.open.append(Fork(shell: sh, turn: (hasTurn, isSettled), functions: functions, answers: answers, settings: settings, definitions: definitions, mark: defined.count, after: (sh, (hasTurn, isSettled), functions)))
            return
        }
        guard forks.deeper == 0 else {
            if f == .end { forks.deeper -= 1 }
            return
        }
        if f == .branch, let fork = forks.open.last {
            // Too much for the time there is: from here on they are read as one, as if all of them went on with the next.
            if fork.isInBranch, copied > Self.maxCopied { return }
            copied += fork.shell.vars.count + fork.functions.count + fork.answers.count + (fork.shell.args?.count ?? 0) + 1
        }
        guard var fork = forks.open.popLast() else { return }
        if fork.isInBranch {
            fork.after.shell.take(sh, since: fork.shell, &fork.replaced)
            fork.after.turn = (fork.after.turn.0 || hasTurn, fork.after.turn.1 || isSettled)
            for (name, id, _) in defined[min(fork.mark, defined.count)...] { if let f = functions[name], f.id == id { fork.after.functions[name] = f } }
        }
        // What the functions answered in one branch may be something else in the next.
        if (fork.settings, fork.definitions) != (settings, definitions) || fork.turn != (hasTurn, isSettled) { answers = fork.answers }
        if f == .end {
            (sh, (hasTurn, isSettled), functions) = fork.after
            if fork.definitions != definitions { answers = [:] }
            return
        }
        (sh, (hasTurn, isSettled), functions) = (fork.shell.atBranch(), fork.turn, fork.functions)
        (fork.isInBranch, fork.mark) = (true, defined.count)
        forks.open.append(fork)
    }

    // MARK: - One command

    /// `x > file`: which file, and whether it keeps what it had.
    private typealias Target = (path: String, adds: Bool)

    private func redirects(_ all: [ShellRedirect], _ sh: inout Shell, _ fed: ShellStream) -> (stdin: ShellStream, target: Target?) {
        var stdin = fed, target: Target?
        for r in all {
            if case .here(let here) = r.kind {
                for nodes in here.runs { _ = aside(nodes, sh, .nothing) }
                if r.standard { stdin = ShellStream(text: here.text) }
                continue
            }
            let args = evaluate(r.target, &sh, split: false)
            guard r.standard, let arg = args.first else { continue }
            let path = ShellText.resolve(sh.cwd, arg.text, home: scan.home)
            switch r.kind {
            case .read: stdin = ShellStream(text: files[path] ?? numbers(path), pids: arg.pids + (lists[path] ?? PidList()))
            case .text: stdin = ShellStream(text: arg.text + "\n", pids: arg.pids)
            case .write: target = (path, false)
            case .append: target = (path, true)
            case .here: break
            }
        }
        return (stdin, target)
    }

    /// What went into a file is not seen by whoever reads the output, but the file may be the next thing to run.
    private func write(_ out: ShellStream, to target: Target?, _ sh: Shell, or body: String? = nil) -> ShellStream {
        guard let target else { return out }
        if !target.adds { lists[target.path] = nil }
        if !out.pids.isEmpty { lists[target.path] = (lists[target.path] ?? PidList()) + out.pids }
        if let text = out.text ?? body, target.path != "/dev/null", hasRoom(for: text) {
            if target.adds { files[target.path, default: ""] += text } else { files[target.path] = text }
            queueing[target.path] = nil
        }
        return .nothing
    }

    private static let declares: Set<String> = ["export", "local", "readonly", "declare", "typeset"]

    private func command(_ c: ShellCommand, _ sh: inout Shell, _ fed: ShellStream) -> ShellStream {
        let (stdin, target) = redirects(c.redirects, &sh, fed)
        let own = c.words.prefix { $0.assignment != nil }.compactMap(\.assignment), rest = c.words[own.count...]
        guard !rest.isEmpty else {
            for a in own { assign(a, &sh) }
            return .nothing
        }
        if let head = rest.first?.plain, Self.declares.contains(head) {
            for w in rest.dropFirst() { if let a = w.assignment { assign(a, &sh, isExported: head == "export") } else { _ = evaluate(w, &sh) } }
            return .nothing
        }
        var env: [String: String] = [:]
        for a in own { env[a.name] = evaluate(a.value, &sh, split: false).first?.text ?? "" }
        // `for t in lint test; do yarn $t; done`: once for each.
        let turns = sh.isChoosing ? 1 : min(rest.map { choices($0.parts, sh) }.max() ?? 1, Self.maxChoices), before = turns > 1 ? sh : nil
        if turns > 1 { sh.isChoosing = true }
        defer { if turns > 1 { sh.isChoosing = false } }
        var out = call(rest.flatMap { evaluate($0, &sh) }, env: env, stdin: stdin, in: &sh)
        for n in stride(from: 1, to: turns, by: 1) {
            guard var again = before else { break }
            (again.choice, again.isChoosing) = (n, true)
            out += call(rest.flatMap { evaluate($0, &again) }, env: env, stdin: stdin, in: &again)
        }
        let body = c.redirects.lazy.compactMap { r in if case .here(let h) = r.kind, r.standard { h.text } else { nil } }.first
        return write(out, to: target, sh, or: body)
    }

    private func choices(_ parts: [ShellWord.Part], _ sh: Shell) -> Int {
        parts.map { p in
            guard case .variable(let v) = p, let value = sh.vars[v.name], value.choices else { return 1 }
            return value.words?.count ?? 1
        }.max() ?? 1
    }

    private func assign(_ a: (name: String, adds: Bool, value: ShellWord), _ sh: inout Shell, isExported: Bool = false) {
        var value: Value
        if case .array(let items)? = a.value.parts.first {
            let words = items.flatMap { evaluate($0, &sh) }
            value = Value(words: words.map(\.text), pids: words.reduce(PidList()) { $0 + $1.pids }, isLaterMaybe: words.contains(where: \.isLaterMaybe))
        } else {
            let arg = evaluate(a.value, &sh, split: false).first ?? ShellArg(text: "")
            value = Value(words: [arg.text], pids: arg.pids, isLaterMaybe: arg.isLaterMaybe)
        }
        if sh.isMaybe { value.depend(on: sh.vars[a.name]) }
        let joined = a.adds && a.value.parts.contains { if case .array = $0 { true } else { false } }
        let change = !a.adds ? ShellWalk.Change.any : joined ? .words : .text
        if a.adds, sh.vars[a.name] != nil {
            // Every branch begins with the list as it was, and has one of its own once it adds to it.
            if sh.touched != nil { copied += sh.vars[a.name]?.words?.count ?? 0 }
            sh.add(a.name, value, change)
        } else { sh.set(a.name, value, change) }
        if let words = sh.vars[a.name]?.words, words.count == 1 { hear(a.name, words[0], isExported: isExported, &sh) }
        if sh.calls == 0 { settings += 1 }
    }

    /// A variable that says why something may run now goes for the rest of the line.
    @discardableResult
    private func hear(_ name: String, _ value: String, isExported: Bool, _ sh: inout Shell) -> Bool {
        if let said = Leave(variable: name, value) {
            // What the person asked for goes before anything else, in whichever order it is said.
            (sh.leave, sh.isExported) = (.first([said, sh.leave].compactMap { $0 }), isExported)
            if said.isAsked, scripts == 0, !sh.isGuess { asked = asked ?? said }
            return true
        }
        // In the line itself: a script may have variables of its own with such a name.
        if mumbled == nil, scripts == 0, Leave.mumbles(name, value) { mumbled = name }
        return false
    }

    // MARK: - Words

    /// What the shell makes of a word: none, one or several arguments.
    private func evaluate(_ w: ShellWord, _ sh: inout Shell, split: Bool = true) -> [ShellArg] {
        var out: [ShellArg] = [], cur: ShellArg?
        func glue(_ s: String, _ pids: PidList = PidList(), isLaterMaybe: Bool = false) {
            var a = cur ?? ShellArg(text: "")
            // Else all of it is copied for every piece that is added.
            cur = nil
            a.text += s
            a.pids = a.pids + pids
            if isLaterMaybe, HeavyScan.saysLater(s) { a.isLaterMaybe = true }
            cur = a
        }
        /// Several words where one stood: the first goes on, the last can still be added to.
        func glue(words: [String], _ value: Value) {
            for (n, s) in words.enumerated() {
                if n > 0, let done = cur { out.append(done); cur = nil }
                glue(s, value.pids, isLaterMaybe: value.isLaterMaybe)
            }
        }
        func pieces(_ s: String) -> [String] { s.split(whereSeparator: \.isWhitespace).map(String.init) }

        for p in w.parts {
            switch p {
            case .text(let s, let quoted): glue(quoted || cur != nil ? s : atHome(s, isAll: w.parts.count == 1))
            case .variable(let v):
                let value = look(v, &sh)
                guard let words = value.words, words.allSatisfy({ hasRoom(for: $0) }) else {
                    glue(v.raw, value.pids)
                    cur?.maybeNothing = !v.quoted && w.parts.count == 1
                    continue
                }
                if v.all, split { glue(words: words, value) } else if v.quoted || !split { glue(words.joined(separator: " "), value.pids, isLaterMaybe: value.isLaterMaybe) } else {
                    glue(words: words.flatMap(pieces), value)
                    if w.parts.count == 1, words.count == 1, let s = cur?.text, ShellArg.lone.test(s) { cur?.maybeNothing = true }
                }
            case .run(let nodes, let quoted):
                let s = aside(nodes, sh, .unknown)
                if var text = s.text, hasRoom(for: text) {
                    while text.last?.isNewline == true { text.removeLast() }
                    if quoted || !split { glue(text, s.pids) } else { glue(words: pieces(text), Value(pids: s.pids)) }
                } else {
                    glue("$_", s.pids)
                    cur?.maybeNothing = !quoted && w.parts.count == 1
                }
            case .file(let nodes):
                let s = aside(nodes, sh, .unknown), path = "/dev/fd/\(100 + pipes)"
                pipes += 1
                files[path] = s.text
                glue(path, s.pids)
            case .array(let items):
                let words = items.flatMap { evaluate($0, &sh) }
                glue("(" + words.map(\.text).joined(separator: " ") + ")")
            }
        }
        if let cur { out.append(cur) }
        return out
    }

    /// `~/x`, or `~me/x`, is in the folder of the user, when it stands in front and not in quotes.
    private func atHome(_ s: String, isAll: Bool) -> String {
        guard s.hasPrefix("~") else { return s }
        for sign in ["~", "~" + ShellText.base(scan.home)] where s.hasPrefix(sign + "/") || s == sign && isAll { return scan.home + s.dropFirst(sign.count) }
        return s
    }

    private func look(_ v: ShellVariable, _ sh: inout Shell) -> Value {
        let rest = v.rest.isEmpty ? [] : evaluate(ShellWord(parts: v.rest), &sh, split: false)
        let known = value(of: v.name, sh)
        func usable(_ x: Value?) -> Bool { x?.words.map { !v.op.hasPrefix(":") || !$0.joined().isEmpty } ?? false }
        switch v.op {
        case "": return known ?? Value(words: nil)
        case ":-", "-", ":=", "=":
            if let known, usable(known) { return known }
            return Value(words: [rest.first?.text ?? ""], pids: (known?.pids ?? PidList()) + (rest.first?.pids ?? PidList()), isLaterMaybe: rest.first?.isLaterMaybe ?? false)
        case ":+", "+":
            guard let known, usable(known) else { return Value(words: nil) }
            let text = rest.first?.text ?? ""
            // `[ … ] && later=1`, and then `${later:+--when-away}`.
            return Value(words: [text], isLaterMaybe: rest.first?.isLaterMaybe == true || known.isMaybe && HeavyScan.saysLater(text))
        case "#", "##", "%", "%%":
            // Of a long word, or of many, nobody waits for the answer.
            guard let known, let words = known.words, words.count <= 64, let pattern = rest.first?.text, !pattern.contains("$"), words.allSatisfy({ $0.utf8.count <= 1024 }) else { break }
            // `$x/run.ts` is not known at its beginning, `run.ts` is.
            guard ["##", "%"].contains(v.op) || !words.contains(where: { $0.contains("$") }) else { break }
            return Value(words: words.map { ShellText.without(v.op, pattern, $0) }, choices: known.choices, pids: known.pids)
        case "/", "//":
            if let known, let words = ShellText.changed(known.words, rest.first?.text, all: v.op == "//") { return Value(words: words, choices: known.choices, pids: known.pids) }
        default: break
        }
        return Value(words: nil, pids: known?.pids ?? PidList())
    }

    private func value(of name: String, _ sh: Shell) -> Value? {
        switch name {
        case "@", "*": return sh.args.map { a in Value(words: a.map(\.text), pids: a.reduce(PidList()) { $0 + $1.pids }, isLaterMaybe: a.contains(where: \.isLaterMaybe)) }
        case "#": return sh.args.map { Value(words: [String($0.count)]) }
        case "0": return sh.name.map { Value(words: [$0]) }
        case "PWD": return Value(words: [sh.cwd])
        // A script has another one above it.
        case "PPID" where sh.depth > 0: return nil
        default: break
        }
        if let n = Int(name) { return n >= 1 ? sh.args.flatMap { n <= $0.count ? Value(words: [$0[n - 1].text], pids: $0[n - 1].pids, isLaterMaybe: $0[n - 1].isLaterMaybe) : nil } : nil }
        guard var v = sh.vars[name] else { return nil }
        if v.choices, let words = v.words, !words.isEmpty { v.words = [words[min(sh.choice, words.count - 1)]] }
        return v
    }

    // MARK: - What a command does

    /// A command with its arguments worked out: first what it does to the shell, then whether it stops too much or is heavy.
    @discardableResult
    func call(_ all: [ShellArg], env given: [String: String] = [:], stdin: ShellStream = .unknown, in sh: inout Shell) -> ShellStream {
        let t = all.map(\.text), at = HeavyScan.program(t), isFed = t.prefix(at).contains { ShellText.base($0) == "xargs" }
        guard at < t.count else { return isFed ? stdin : .unknown }
        var env = given
        for w in t[..<at] { if let a = ShellText.assignment(w) { env[a.name] = a.value } }
        if isFed, !stdin.pids.isEmpty { sh.set("XARGS", Value(words: nil, pids: stdin.pids)) }
        let a = isFed ? feed(Array(all[at...]), stdin, flags: t[..<at]) : Array(all[at...])
        let words = a.map(\.text), prog = ShellText.base(words[0]), args = Array(a.dropFirst())

        let isSaid = env.sorted { $0.key < $1.key }.contains { hear($0.key, $0.value, isExported: false, &sh) }
        var leave = sh.leave, isHeard = isSaid || sh.isExported, isLater = false
        if let inner = HeavyScan.queued(words, flag: { flag, value in
            if flag == HeavyScan.laterFlag { isLater = isSureOfLater(a, sh) }
            guard let value, Leave.says(value) else { return }
            if flag == "--asked" { (leave, isHeard) = (.asked(value), true) } else if flag == "--no-build" { (leave, isHeard) = (leave?.isAsked == true ? leave : .noBuild(value), true) }
        }) {
            queue(inner, words, env, stdin, leave, isHeard: isHeard, isLater: isLater, sh)
            return .unknown
        }
        // A function named like a tool mostly calls that tool, in a way hog may not see: both count.
        let own = functions[words[0]] != nil ? function(words[0], args, stdin, &sh) : nil
        if let out = builtin(prog, args, stdin, &sh) { return own ?? out }

        whatItStops(prog, args, stdin, sh)
        if prog == "kill" {
            stop(words.dropFirst().joined(separator: " "))
            if args.contains(where: \.pids.readLater) { killsWhatIsRead = true }
        }

        let before = met
        for inner in sh.nest < Self.maxNest ? Self.carried(prog, args) : [] {
            var there = sh.inside()
            there.nest += 1
            call(inner, env: env, in: &there)
        }
        inspect(a, env, stdin, &sh)
        if met == before, HeavyScan.asksForBigHeap(prog, words, env, exported: sh.vars["NODE_OPTIONS"]?.words?.joined(separator: " ")) {
            add(HeavyHit(family: "js-in-memory", what: prog, note: .bigHeap), sh)
        }
        return own ?? output(prog, args, stdin, sh)
    }

    /// What it stops. A function of its own, and so are the others that `call` and `builtin` ask: those stand in themselves many times over, and whatever they keep at hand is there as often. The stack has an end.
    private func whatItStops(_ prog: String, _ args: [ShellArg], _ stdin: ShellStream, _ sh: Shell) {
        let inCode = KillRules.inCode(prog, args, stdin)
        refuse(KillRules.reasons(prog, args, stdin, in: sh.cwd) + inCode.reasons)
        stopped += inCode.stopped
        if !stdin.pids.isEmpty, KillRules.stopsItself(prog, args) { refuse(KillRules.reasons(KillRules.output(prog, args, stdin.pids, in: sh.cwd))) }
        let words = args.map(\.text)
        guard prog == "pkill", let file = words.firstIndex(where: { $0.hasPrefix("-F") }), let name = words[file].count > 2 ? String(words[file].dropFirst(2)) : file + 1 < words.count ? words[file + 1] : nil else { return }
        let path = ShellText.resolve(sh.cwd, name, home: scan.home)
        stop(files[path] ?? numbers(path) ?? "")
        if let its = lists[path] { refuse(KillRules.reasons(its)) }
    }

    /// A shell runs these lines now, or those that went into this file.
    func runs(_ list: PidList) { if list.areKills { refuse(KillRules.reasons(list)) } }
    func runs(file: String) { if let list = lists[file] { runs(list) } }

    /// The numbers in there are given to `kill`.
    private func stop(_ text: String) { stopped += text.split(whereSeparator: \.isWhitespace).prefix(1000).compactMap { Int32($0) }.filter { $0 > 1 } }

    /// `--when-away` is among `a`: does it count whatever comes of the conditions around it? A script that passes on what it is given, and this flag only when it is told to, would send all of that away for hours.
    /// When it is left for later after all, `hog run` waits by itself, and in the middle of a turn that did not know of it, it says so and runs nothing (`QueueRunner.surprise`). Typed in the line itself it is
    /// meant, behind a condition or not.
    private func isSureOfLater(_ a: [ShellArg], _ sh: Shell) -> Bool {
        guard a.contains(where: { $0.text == HeavyScan.laterFlag && !$0.isLaterMaybe }) else { return false }
        guard scripts > 0, sh.isMaybe else { return true }
        doubts += 1
        return false
    }

    /// `hog run …`, `hog enter`, `hog queue`: what is in there has its turn. Apart from `call`, which stands in itself many times over: the stack has an end.
    private func queue(_ inner: String, _ words: [String], _ env: [String: String], _ stdin: ShellStream, _ leave: Leave?, isHeard: Bool, isLater: Bool, _ sh: Shell) {
        if let leave, !isHeard { unheard = leave }
        if HeavyScan.entersQueue(words) { (hasTurn, isSettled) = (true, isSettled || isLater || leave != nil) } else if isLater, leave?.isAsked != true, later == nil, !sh.isGuess { later = String(inner.prefix(60)) }
        // The switch is for the person at the machine, in hog's menu. With a folder of its own it is a queue somebody tries out.
        if inner.isEmpty, words.contains("queue"), words.contains("off"), env["HOG_QUEUE_DIR"] == nil, sh.vars["HOG_QUEUE_DIR"] == nil { add([.hogItself("hog queue off")]) }
        var quiet = sh.inside()
        (quiet.queued, quiet.leave, quiet.depth) = (true, leave, sh.depth + 1)
        apart { text(inner, &quiet) }
        // `hog run -- bash <<'E'`: what it is fed is run too. Only for what that stops: `hog run` has its turn, and does not see itself what it is fed.
        if stdin.text != nil {
            let found = (hits, disturbing, later), said = (asked, mumbled, unheard, contradictsItself), reads = killsWhatIsRead
            apart { text(inner, &quiet, stdin) }
            ((hits, disturbing, later), (asked, mumbled, unheard, contradictsItself), killsWhatIsRead) = (found, said, reads)
        }
    }

    /// Commands given to a program as its arguments: `find … -exec x {} \;`, `perl -e 'alarm shift; exec @ARGV' 600 x`: macOS has no
    /// `timeout`, so that is how it is done.
    private static func carried(_ prog: String, _ args: [ShellArg]) -> [[ShellArg]] {
        if prog == "find" {
            let starts = args.indices.filter { ["-exec", "-execdir", "-ok", "-okdir"].contains(args[$0].text) }
            return starts.map { Array(args[($0 + 1)...].prefix { ![";", "+"].contains($0.text) }) }
        }
        if prog == "perl", let n = args.firstIndex(where: { HeavyScan.isDigits($0.text) }) { return [Array(args[(n + 1)...])] }
        return []
    }

    /// The arguments `xargs` adds from its input, as far as hog knows them.
    private func feed(_ a: [ShellArg], _ stdin: ShellStream, flags: ArraySlice<String>) -> [ShellArg] {
        let known = stdin.text.flatMap { $0.utf8.count <= 4096 ? $0.split(whereSeparator: \.isWhitespace).map { ShellArg(text: String($0), pids: stdin.pids) } : nil }
        let extra = known ?? (stdin.pids.isEmpty ? [] : [ShellArg(text: "$_", pids: stdin.pids)])
        // `-I {}`: in place, not at the end.
        guard let i = flags.firstIndex(where: { $0.hasPrefix("-I") || $0.hasPrefix("-J") }) else { return a + extra }
        let mark = flags[i].count > 2 ? String(flags[i].dropFirst(2)) : flags[(i + 1)...].first ?? ""
        guard !mark.isEmpty, !extra.isEmpty else { return a }
        return a.flatMap { x -> [ShellArg] in
            if x.text == mark { return extra }
            guard x.text.contains(mark) else { return [x] }
            return [ShellArg(text: x.text.replacingOccurrences(of: mark, with: known == nil ? "$XARGS" : extra.map(\.text).joined(separator: " ")), pids: stdin.pids)]
        }
    }

    private func function(_ name: String, _ args: [ShellArg], _ stdin: ShellStream, _ sh: inout Shell) -> ShellStream {
        guard let f = functions[name] else { return .unknown }
        called.insert(f.id)
        guard sh.calls < Self.maxCalls else { return .unknown }
        let key = ([name, sh.cwd, stdin.pids.isEmpty ? "" : "|", "\(settings) \(sh.choice)\(args.contains(where: \.isLaterMaybe) ? "?" : "")"] + args.map(\.text)).joined(separator: "\0"), doubted = key + "\0?"
        if let known = answers[key] { return known }
        if sh.isMaybe, let known = answers[doubted] {
            doubts += 1
            return known
        }
        answers[key] = .unknown
        let outer = (sh.args, sh.library), before = doubts
        (sh.args, sh.calls, sh.library) = (args, sh.calls + 1, sh.library || f.shell.library)
        defer { (sh.args, sh.calls, sh.library) = (outer.0, sh.calls - 1, outer.1) }
        let out = run(f.body, &sh, stdin)
        // Called behind a condition, something in it did not count as left for later. That goes for all calls behind one; the first that is behind none looks again.
        let isDoubted = sh.isMaybe && doubts != before
        (answers[key], answers[doubted]) = (isDoubted ? nil : out, isDoubted ? out : answers[doubted])
        return out
    }

    /// Commands of the shell itself, and small ones whose output says where the next command runs. `nil` = none of them.
    private func builtin(_ prog: String, _ args: [ShellArg], _ stdin: ShellStream, _ sh: inout Shell) -> ShellStream? {
        let t = args.map(\.text), plain = t.filter { !$0.hasPrefix("-") }
        switch prog {
        case "cd", "pushd":
            if let to = plain.first { if !to.isEmpty { sh.cwd = ShellText.resolve(sh.cwd, to, home: scan.home) } } else if t.isEmpty, prog == "cd" { sh.cwd = scan.home }
            return .nothing
        case "for", "select":
            guard let name = t.first, ShellText.isName(name) else { return .nothing }
            let items = t.count > 1 && t[1] == "in" ? Array(args.dropFirst(2)) : sh.args ?? []
            let unknown = items.isEmpty || items.allSatisfy { $0.text == "$_" }
            sh.set(name, Value(words: unknown ? nil : items.map(\.text), choices: true, pids: items.reduce(PidList()) { $0 + $1.pids }, isLaterMaybe: items.contains(where: \.isLaterMaybe)))
            if sh.calls == 0 { settings += 1 }
            return .nothing
        case "read", "mapfile", "readarray":
            read(prog, plain.filter(ShellText.isName), stdin, &sh)
            return .nothing
        case "unset":
            for name in plain { sh.set(name, nil) }
            return .nothing
        case "shift":
            if let a = sh.args { sh.args = Array(a.dropFirst(plain.first.flatMap { Int($0) }.map { max(0, $0) } ?? 1)) }
            return .nothing
        case "eval":
            sh.depth += 1
            defer { sh.depth -= 1 }
            runs(args.reduce(PidList()) { $0 + $1.pids })
            return text(t.joined(separator: " "), &sh, stdin)
        case "trap":
            guard t.count > 1 else { return .nothing }
            var inner = sh.inside()
            inner.depth += 1
            text(t[0], &inner)
            return .nothing
        case "true", ":", "case", "sleep", "wait", "set", "shopt", "setopt", "mkdir", "chmod", "touch", "rm": return .nothing
        case "echo", "print":
            let said = t.drop { ["-n", "-e", "-E", "-r", "-ne", "-en"].contains($0) }
            return ShellStream(text: said.joined(separator: " ") + "\n", pids: KillRules.said(t, args.reduce(PidList()) { $0 + $1.pids }))
        case "printf":
            return ShellStream(text: ShellText.printed(t.first ?? "", Array(t.dropFirst())), pids: KillRules.said(t, args.reduce(PidList()) { $0 + $1.pids }))
        case "pwd": return sh.cwd.contains("$") ? .unknown : ShellStream(text: sh.cwd + "\n")
        case "whoami", "logname": return ShellStream(text: ShellText.base(scan.home) + "\n")
        case "id":
            let flags = t.joined().filter { $0 != "-" }.sorted()
            return flags == ["u"] ? ShellStream(text: "\(getuid())\n") : flags == ["n", "u"] ? ShellStream(text: ShellText.base(scan.home) + "\n") : .unknown
        case "dirname", "basename":
            guard let path = plain.first, !path.contains("$") else { return .unknown }
            if prog == "basename" { return ShellStream(text: ShellText.base(path) + "\n") }
            let folder = (path as NSString).deletingLastPathComponent
            return ShellStream(text: (folder.isEmpty ? "." : folder) + "\n")
        case "git":
            return whereItBegins(t, sh)
        default: return nil
        }
    }

    /// The first line, when it is known: a word for each name, and what is left for the last.
    private func read(_ prog: String, _ names: [String], _ stdin: ShellStream, _ sh: inout Shell) {
        let line = prog == "read" ? stdin.text.flatMap { $0.utf8.count <= 4096 ? $0.split(separator: "\n", omittingEmptySubsequences: false).first : nil } : nil
        let fields = line.map { $0.split(maxSplits: max(0, names.count - 1), whereSeparator: \.isWhitespace).map { $0.trimmingCharacters(in: .whitespaces) } }
        for (n, name) in names.enumerated() {
            var pids = stdin.pids
            pids.readLater = true
            sh.set(name, Value(words: fields.map { [n < $0.count ? $0[n] : ""] }, pids: pids))
        }
    }

    /// `git rev-parse --show-toplevel`: every session of a project has that in its line. Nothing else of `git` is worked out.
    private func whereItBegins(_ t: [String], _ sh: Shell) -> ShellStream? {
        guard t.contains("rev-parse"), t.contains("--show-toplevel") else { return nil }
        return Gate.repository(t.first == "-C" && t.count > 1 ? ShellText.resolve(sh.cwd, t[1], home: scan.home) : sh.cwd).map { ShellStream(text: $0 + "\n") }
    }

    private func output(_ prog: String, _ args: [ShellArg], _ stdin: ShellStream, _ sh: Shell) -> ShellStream {
        var out = ShellStream(text: nil, pids: KillRules.output(prog, args, stdin.pids, in: sh.cwd))
        guard ["cat", "tee", "head", "tail"].contains(prog) else { return out }
        // `head -n 1 file`: the number is not a file.
        let given = args.map(\.text), named = given.indices.filter { !given[$0].hasPrefix("-") && !($0 > 0 && ["-n", "-c"].contains(given[$0 - 1])) }.map { ShellText.resolve(sh.cwd, given[$0], home: scan.home) }
        if prog == "head" || prog == "tail" {
            // Of a file with nothing but numbers, all of them.
            if named.count == 1 { (out.text, out.pids) = (numbers(named[0]), lists[named[0]] ?? PidList()) }
        }
        if prog == "cat" {
            out.text = named.isEmpty ? stdin.text : named.count == 1 ? files[named[0]] ?? numbers(named[0]) : nil
            for path in named { if let its = lists[path] { out.pids = out.pids + its } }
        }
        if prog == "tee" {
            out.text = stdin.text
            for path in named { (files[path], lists[path]) = (stdin.text, stdin.pids.isEmpty ? nil : stdin.pids) }
        }
        return out
    }

    /// What is in a file on disk when that is nothing but numbers: `kill $(cat server.pid)`. The one it was written for may be gone, and its number a session's now.
    private func numbers(_ path: String) -> String? {
        guard let text = onDisk(path)?.text, text.utf8.count <= 4096, !text.isEmpty, text.utf8.allSatisfy({ (0x30...0x39).contains($0) || [0x20, 0x09, 0x0A, 0x0D].contains($0) }) else { return nil }
        return text
    }
}

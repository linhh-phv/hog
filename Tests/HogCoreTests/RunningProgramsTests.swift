import Foundation
import Testing
@testable import HogCore

/// Patterns tried on what runs right now. The machine here: two sessions in an editor, what each of them runs, hog, a terminal of the person, browsers without a window, and what has lost its parent.
@Suite struct RunningProgramsTests {
    static let hub = "/Users/me/hub", hog = "/Users/me/Applications/Hog.app/Contents/MacOS/hog"
    static let claude = "/Users/me/.vscode/extensions/anthropic.claude-code-2.1.0-darwin-arm64/resources/native-binary/claude"
    /// Every session carries all folders that are open.
    static let folders = ["--add-dir=\(hub)/worktrees/shop/search-speed/shop", "--add-dir=\(hub)/worktrees/bank/cart/bank"]
    static func p(_ pid: Int32, _ ppid: Int32, _ path: String, _ args: String...) -> RunningPrograms.Process { .init(pid: pid, ppid: ppid, path: path, argv: [path] + args) }
    static let editor = "/Applications/Visual Studio Code.app/Contents/", browser = "/Applications/Google Chrome.app/Contents/"
    static let machine: [RunningPrograms.Process] = [
        .init(pid: 99, ppid: 1, path: editor + "MacOS/Code", argv: [editor + "MacOS/Code"], group: 99),
        .init(pid: 100, ppid: 99, path: editor + "Frameworks/Code Helper (Plugin).app/Contents/MacOS/Code Helper (Plugin)", argv: ["Code Helper (Plugin)", "--type=utility"], group: 99),
        .init(pid: 200, ppid: 100, path: claude, argv: [claude, "--resume=1"] + folders, group: 99), .init(pid: 201, ppid: 100, path: claude, argv: [claude, "--resume=2"] + folders, group: 99),
        p(300, 200, "/bin/zsh", "-c", "python3 check.py after"), p(301, 300, "/usr/bin/python3", "check.py", "after"), p(302, 300, hog, "run", "--", "node", "\(hub)/worktrees/shop/search-speed/bench.js"),
        p(310, 201, "/bin/zsh", "-c", "node totals.js"), p(311, 310, "/opt/homebrew/bin/node", "\(hub)/worktrees/bank/cart/totals.js"),
        p(312, 310, hog, "run", "--ram", "2", "--", "node", "ledger.js"), p(313, 312, "/opt/homebrew/bin/node", "ledger.js"),
        p(400, 1, hog, "keeper"), p(401, 1, hog, "guard", "--for", "310.5.6", "--name", "count the coins"), p(402, 1, hog, "guard", "--for", "300.5.6", "--name", "measure twice"),
        // Between a terminal and its shell stands a program of root's.
        p(500, 1, "/System/Applications/Utilities/Terminal.app/Contents/MacOS/Terminal"), .init(pid: 503, ppid: 500, path: "/usr/bin/login", argv: [], isForeign: true), p(501, 503, "/bin/zsh", "-l"),
        p(502, 501, "/opt/homebrew/bin/node", "blog/server.js"),
        p(600, 1, "/usr/bin/python3", "left-behind.py"), p(601, 1, "/Applications/Xcode.app/Contents/Developer/Library/Frameworks/Python3.framework/Versions/3.9/Resources/Python.app/Contents/MacOS/Python", "watch-me.py"),
        p(700, 300, claude, "-p", "say hello"), p(701, 700, "/bin/zsh", "-c", "echo hello"),
        p(800, 310, browser + "MacOS/Google Chrome", "--headless", "shot.html"), p(801, 1, "/usr/libexec/pboard"), p(802, 1, "/Library/Developer/PrivateFrameworks/Devices.framework/Support/deviced"),
        // Of the first session: without a window, and with one that its program has opened. Only the browser itself says so, not its helpers.
        p(810, 300, browser + "MacOS/Google Chrome", "--headless=new", "--user-data-dir=/tmp/profile-7"), p(811, 810, browser + "Frameworks/Helpers/Google Chrome Helper.app/Contents/MacOS/Google Chrome Helper", "--type=renderer", "--user-data-dir=/tmp/profile-7"),
        p(820, 300, browser + "MacOS/Google Chrome", "--user-data-dir=/tmp/profile-8"), p(830, 1, browser + "MacOS/Google Chrome", "--user-data-dir=/tmp/profile-9"),
        // Their parents are gone.
        p(900, 1, "/w/pg/bin/postgres", "-D", "tmp/ledger-data"), p(901, 900, "/w/pg/bin/postgres", "writer"), p(910, 1, "/opt/homebrew/bin/node", "old/night-watch.js"), p(911, 1, "/opt/homebrew/bin/node", "own/night-shift.js"),
        p(912, 1, "/opt/homebrew/bin/syncthing", "serve"), p(913, 1, hog, "run", "--", "node", "ledger-night.js"), p(914, 1, "/bin/bash", "quiet-hours.sh"), p(915, 914, "/opt/homebrew/bin/node", "quiet-hours.js"),
    ]
    /// Asked by a shell of the first session. The ids of sessions stay, their numbers do not: 77 was the second one before its window was loaded again.
    static let book = SessionBook([.init(pid: 200, sessionId: "one", name: "shop"), .init(pid: 201, sessionId: "two", name: "bank")])
    static let carried: [Int32: (id: String?, number: String?)] = [900: ("two", "77"), 910: ("three", "78"), 911: ("one", "79"), 912: (nil, nil), 913: ("two", "201"), 915: (nil, "201")]
    static let now = RunningPrograms(machine, me: 300) { pid in carried[pid].map { book.starter(id: $0.id, number: $0.number, among: [200, 201]) } }

    @Test func whoseItIs() {
        func owner(_ pid: Int32) -> RunningPrograms.Owner { Self.now.owner(pid) }
        #expect(owner(301) == .session(200) && owner(302) == .session(200) && owner(311) == .session(201) && owner(313) == .session(201), "hog stands above the commands it runs, and they are the session's")
        #expect(owner(400) == .hog && owner(401) == .session(201) && owner(402) == .session(200), "the one that watches a shell goes with that shell")
        #expect(owner(502) == .person && owner(100) == .person && owner(801) == .person && owner(802) == .person)
        #expect(owner(600) == .nobody && owner(601) == .nobody, "Xcode's Python is no app of the person")
        #expect(owner(800) == .session(201) && owner(811) == .session(200) && owner(820) == .session(200) && owner(830) == .person, "nor is a browser without a window, or one that a program has opened")
        #expect(owner(901) == .session(201) && owner(910) == .nobody && owner(911) == .session(200) && owner(912) == .person && owner(913) == .session(201) && owner(914) == .session(201) && owner(915) == .session(201),
                "what has lost its parent goes by the session that has started it, whatever its number is now")
        let others = Self.machine.map(\.pid).filter(Self.now.isOthers)
        #expect(others == [99, 100, 200, 201, 310, 311, 312, 313, 400, 401, 500, 503, 501, 502, 800, 801, 802, 830, 900, 901, 912, 913, 914, 915], "its own session too, and not one that it has started itself: \(others)")
        #expect(!Self.now.others.contains { $0.name == "login" }, "nobody here can stop what is root's")
        #expect(RunningPrograms(Self.machine, me: 501).isOthers(301), "from a terminal every session is somebody else's")
        #expect(RunningPrograms([], me: 1).others.isEmpty && RunningPrograms([Self.p(5, 5, "/bin/sh")], me: 5).others.isEmpty, "one that is its own parent is no reason to go round for ever")
    }

    /// It may be gone a moment after it was asked: every answer is only there once.
    @Test func oneThatEndsMeanwhileIsNoTrap() {
        final class Asked: @unchecked Sendable { var pids: [Int32] = [] }
        let asked = Asked()
        let now = RunningPrograms(Self.machine, me: 300) { pid in
            defer { asked.pids.append(pid) }
            return pid == 900 && !asked.pids.contains(900) ? .session(201) : nil
        }
        #expect(now.owner(901) == .session(201) && asked.pids == [901, 900])
        #expect(now.owner(901) == .nobody, "gone by now")
    }

    /// What `lsof` would find the others by: both sessions are in the hub's folder, the second one's shell in a project, its server listens at 3000 and a browser looks at that.
    static let opened: [String: ProcessReader.Opened] = ["claude": .init(cwd: hub), "zsh": .init(cwd: hub + "/worktrees/bank/cart"), "node": .init(cwd: "/w", listens: [3000], talks: [3000, 50_123]),
                                                          "Google Chrome": .init(cwd: "/", talks: [3000, 50_124, 8080])]
    static func scan(files: [String: String] = [:]) -> HeavyScan {
        var scan = HeavyScan(tools: HeavyTools(), home: "/Users/me") { files[$0] }
        scan.running = { now.others.map { p in var p = p; let its = opened[p.name] ?? .init(); p.opened = { its }; return p } }
        scan.session = { 200 }
        return scan
    }
    static func kills(_ c: String) -> [KillRules.Reason] { scan().look(at: c, cwd: hub).kills }

    /// The first one is what happened.
    @Test(arguments: [
        #"pkill -f "search|check.py after"; pkill -f "bench.py after"; cd x"#, "pkill -f search-speed", "pkill -f worktrees/bank/cart", "pkill -f totals", "pkill -9 -f 'ledger'", "pkill -f server.js", "pkill -f 'count the coins'",
        "A=/Users/me/hub/worktrees/shop; pkill -f \"$A\"", "kill $(pgrep -f search-speed)", "for p in $(pgrep -f totals); do kill $p; done", "ps aux | grep totals | awk '{print $2}' | xargs kill", "pgrep -f totals | xargs kill -9",
        "bash -c 'pkill -f totals'", "python3 -c 'import os; os.system(\"pkill -f totals\")'",
        // In brackets, in capitals, behind `--`, at the edge of a word.
        #"pkill -f "(search|check.py)""#, "pkill -f 'worktrees/(shop|garden)/'", "pkill -f 'node.*(totals|x)'", "pkill -f '^(nothing|(also-nothing|/bin/zsh -c node totals))'", "pkill -f \"(totals|$X)\"", "pkill -f \"no-such-(a|${X})|totals\"",
        "kill $(pgrep -f '(totals|zzz)')", "ps aux | grep -E '(totals|zzz)' | awk '{print $2}' | xargs kill", "ps aux | grep -i TOTALS | awk '{print $2}' | xargs kill", "ps aux | grep -iE 'zzz|TOTALS' | awk '{print $2}' | xargs kill",
        "ps aux | grep -e zzz -e totals | awk '{print $2}' | xargs kill", #"ps aux | grep 'zzz\|totals' | awk '{print $2}' | xargs kill"#, "ps aux | grep -F totals.js | awk '{print $2}' | xargs kill", "ps aux | grep -f names.txt | awk '{print $2}' | xargs kill",
        "ps aux | awk '/TOTALS/i {print $2}' | xargs kill", "ps aux | awk 'tolower($0) ~ /totals/ {print $2}' | xargs kill", "ps aux | perl -ne 'print if /totals/' | awk '{print $2}' | xargs kill", #"ps aux | sed -n '/zzz\|totals/p' | awk '{print $2}' | xargs kill"#,
        "pkill -fi TOTALS", "pkill -if TOTALS", "pkill -f -- --add-dir", "pkill -f -- -speed", "pkill -f '[[:<:]]totals'", "pkill -f 'totals[[:>:]]'", "pkill -int -f totals", "pkill -fu 501 totals",
        "killall -m laud", "killall -m 'no.e'", "cd /Users/me/hub/worktrees/shop/search-speed && pkill -f \"${PWD##*/}\"", "F=/w/bank/totals.js; pkill -f \"$(basename \"${F%.js}\")\"", "F=$X/totals.js; pkill -f \"${F##*/}\"",
        // The numbers go through a file.
        "pgrep -f totals > /tmp/p; kill $(cat /tmp/p)", "pgrep -f totals > /tmp/p; kill $(</tmp/p)", "pgrep -f totals > /tmp/p; xargs kill < /tmp/p", "pgrep -f totals >> /tmp/p; pgrep -f zzz >> /tmp/p; while read n; do kill $n; done < /tmp/p",
        "pgrep -f totals | tee /tmp/p; kill $(cat /tmp/p)",
        // All that belong to one: the group of the editor has every session in it.
        "kill -- -99", "kill -9 -99", "kill -TERM -- -99", "pkill -g 99", "pkill -P 201", "pkill -P 310 -f totals", "pkill -P 310,300 -f x", "pkill -P201",
        // Started by others, and their parents are gone.
        "pkill -f ledger-data", "pkill -f night-watch\\|ledger-night", "pkill -f syncthing", "pkill -f quiet-hours", "pkill -f quiet-hours.sh", "pkill -f profile-9",
        // As macOS reads a pattern, and what the shell makes of a word before that.
        "pkill -f 'search[^[]speed'", "pkill -f 'search[^][]speed'", "pkill -f 'search[[.-.]]speed'", "pkill -f 'search[[=-=]]speed'", #"pkill -f '\<totals'"#, #"pkill -f 'search[-\]speed'"#, "pkill -f ~/hub/worktrees/shop", "D=~/hub/worktrees/bank; pkill -f \"$D\"",
        "pkill -f \"$USER/hub\"", "f=$(printf %s-%s search speed); pkill -f \"$f\"",
        // The number of the user, or nine columns, stand in front of what `ps` lists.
        #"ps aux | awk '$1=="me" && /totals/ {print $2}' | xargs kill"#, #"ps aux | awk '$1=="me" {print $2}' | xargs kill"#, #"ps -axo pid=,command= | sed -n 's/^ *\([0-9]*\) .*totals.*/\1/p' | xargs kill"#,
        #"ps -axo pid,command | perl -ne 'print "$1\n" if /^\s*(\d+).*totals/' | xargs kill"#, "ps -axo pid=,command= | python3 -c 'import sys; [print(l.split()[0]) for l in sys.stdin if \"totals\" in l]' | xargs kill",
        // Another language asks for the list and goes through it.
        "python3 - <<'E'\nimport os, subprocess\nfor p in subprocess.check_output(['pgrep', '-f', 'totals']).split(): os.kill(int(p), 15)\nE", "node -e 'for (const p of require(\"child_process\").execSync(\"pgrep -f totals\").toString().split(\"\\n\")) if (p) process.kill(+p)'",
        // By what is open.
        "kill $(lsof -ti:3000)", "lsof -ti tcp:3000 | xargs kill -9", "kill $(lsof -t -i :3000)", "kill -9 $(lsof -nP -iTCP:3000 -sTCP:LISTEN -t)", "kill $(lsof -t -i tcp:8080)", "kill $(lsof -ti:3000,3001)", "kill $(lsof -t /Users/me/hub)", "kill $(lsof -t ~/hub/)",
        "lsof -t +D /Users/me/hub/worktrees | xargs kill", "kill $(lsof -t +d ~/hub)", "kill $(lsof -t -c clau)", "kill $(lsof -t -c /no.e/)", "kill $(lsof -t -u me)", "kill $(lsof -ti)",
        "pgrep -f totals > /tmp/p; pkill -F /tmp/p", "pgrep -f totals > /tmp/p; kill $(head -1 /tmp/p)", "pgrep -f totals > /tmp/p; read n < /tmp/p; kill $n",
        // A column that is just that, a state, a number of the user, a piece of text. A change keeps nothing back.
        #"ps aux | awk '$11=="node"{print $2}' | xargs kill"#, #"ps -axo comm=,pid= | awk '$1=="node"{print $2}' | xargs kill"#, #"ps aux | awk '"node"==$11{print $2}' | xargs kill"#, #"ps aux | awk '$8=="S"{print $2}' | xargs kill"#, #"ps aux | awk '$8=="R+"{print $2}' | xargs kill"#,
        "ps -axo uid,pid | awk '$1==\(getuid()){print $2}' | xargs kill", #"ps aux | awk 'index($0,"totals"){print $2}' | xargs kill"#, #"ps aux | awk '{sub(/^ /,""); print $2}' | xargs kill"#, #"ps aux | awk '!index($0,"mine"){print $2}' | xargs kill"#,
        #"ps aux | awk 'index($0,"mine")==0{print $2}' | xargs kill"#, #"ps aux | perl -ne 's/^\S+\s+(\d+).*/$1/; print' | xargs kill"#, #"ps aux | awk '{split($0,a,/ +/); print a[2]}' | xargs kill"#,
        "ps -axo pid,ppid | awk '$2==1{print $1}' | xargs kill", "ps aux | awk 'NR==2{print $2}' | xargs kill", "ps aux | awk '/check.py/{print $2} /totals/{print $2}' | xargs kill", "ps aux | awk '/check.py/ || /totals/ {print $2}' | xargs kill",
        // A rule of its own for each, and what is done with a line keeps none back.
        "ps aux | awk '/check.py/ && $3>5; /totals/ {print $2}' | xargs kill", "ps aux | awk '/check.py/ && $3>5\n/totals/ {print $2}' | xargs kill", "ps aux | awk '/totals/ && NR > 1 { if ($0 ~ /mine/) n=1; print $2 }' | xargs kill",
        "X=$(cat f); ps aux | awk \"/totals/ && /$X/ {print \\$2}\" | xargs kill", "ps aux | awk '/mine/ {next} {print $2}' | xargs kill", "ps aux | awk '{ if (/mine/) next; print $2 }' | xargs kill", "ps aux | awk '{a[$2]=1} END{for (p in a) print p}' | xargs kill",
        "ps aux | awk 'END{print $2}' | xargs kill", "ps aux | awk '$3 == 0 {print $2}' | xargs kill", "ps aux | awk '\"me\" == $1 {print $2}' | xargs kill", "ps aux | awk '{split($11,a,\"/\")} /totals/ {print $2}' | xargs kill",
        "ps aux | awk 'BEGIN{n=0} /totals/ {p=$2} END{print p}' | xargs kill", "lsof -i | awk '$1==\"node\" && /:3000/ {print $2}' | xargs kill", "lsof -i | awk '/LISTEN/ && /:3000/ {print $2}' | xargs kill",
        "ps aux | awk '$7 == \"??\" {print $2}' | xargs kill", "ps aux | awk '$7==\"??\"{print $2}' | xargs kill", "lsof -i | awk '$9 == \"*:3000\" {print $2}' | xargs kill",
        "ps aux | awk '!($11==\"mine\") {print $2}' | xargs kill", "ps aux | awk '!($2 == 4711) {print $2}' | xargs kill", "ps aux | awk '/totals/ && !($11 == \"mine\") {print $2}' | xargs kill", "ps aux | awk '/totals/ && $3 == \"0.5\" {print $2}' | xargs kill", "ps aux | awk '$11 == \"claude\" {print $2}' | xargs kill",
        "ps aux | awk -v u=me '$1 == u && /totals/ {print $2}' | xargs kill", "ps aux | awk -v u=\"$(whoami)\" '$1==u && /totals/ {print $2}' | xargs kill", "ps aux | awk -v u=\"$(id -un)\" '$1==u{print $2}' | xargs kill", "ps aux | awk -v u=\"$X\" '$1 == u && /totals/ {print $2}' | xargs kill",
        "ps -axo uid,pid | awk -v u=$(id -u) '$1==u{print $2}' | xargs kill", "pkill -f \"$(whoami)/hub\"", "ps aux | awk -v n=node '$11 == n {print $2}' | xargs kill", "kill $(lsof -t -c ^claude)",
        // What comes out are commands, and somebody runs them.
        "ps aux | awk '/totals/ {system(\"kill \" $2)}'", "ps aux | awk '/totals/ {c=\"kill \" $2; system(c)}'", "ps aux | awk '/totals/ {print \"kill \" $2 | \"sh\"}'", "ps aux | awk '/totals/ {print \"kill \" $2}' | sh",
        "ps aux | grep totals | awk '{print \"kill -9 \" $2}' | bash", "ps aux | grep totals | awk '{print \"kill \" $2}' | sort -u | bash -s", "ps aux | grep totals | awk '{print \"kill \" $2}' > /tmp/x.sh; sh /tmp/x.sh",
        "ps aux | grep totals | awk '{print \"kill \" $2}' > /tmp/x.sh; . /tmp/x.sh", "eval \"$(ps aux | grep totals | awk '{print \"kill \" $2}')\"", "sh -c \"$(ps aux | grep totals | awk '{print \"kill \" $2}')\"",
        #"ps aux | grep totals | sed 's/^[^ ]* *\([0-9]*\).*/kill \1/' | sh"#, "pgrep -f totals | xargs -I{} echo 'kill {}' | sh", "for p in $(pgrep -f totals); do echo \"kill $p\"; done | sh",
        "ps aux | perl -lane 'kill 9, $F[1] if /totals/'", "ps aux | perl -ne 'system(\"kill $1\") if /^\\S+\\s+(\\d+).*totals/'", "ps aux | python3 -c 'import os, sys\nfor l in sys.stdin:\n  if \"totals\" in l: os.kill(int(l.split()[1]), 9)'",
        // The folder from where the line stands, a port that a later `grep` names, both or either.
        "kill $(lsof -t .)", "cd worktrees && kill $(lsof -t ..)", "lsof -t +D worktrees | xargs kill", "cd worktrees/bank/cart/x; kill $(lsof -t ../)", "lsof -i | grep :3000 | awk '{print $2}' | xargs kill", "lsof -nP -iTCP | grep LISTEN | grep :3000 | awk '{print $2}' | xargs kill",
        "lsof -nP | awk '/:3000/{print $2}' | xargs kill", "lsof -i | awk 'NR>1{print $2}' | xargs kill", "lsof -i | grep node | awk '{print $2}' | xargs kill", "kill $(lsof -nP -iTCP:3000 -s TCP:LISTEN -t)", "kill $(lsof -t -a -c node -i :3000)", "kill $(lsof -t -u me -i :3001)", "kill $(lsof -t -a -c node -i)",
        // Groups, in other languages too.
        "python3 - <<'E'\nimport os, subprocess\nsubprocess.run('pgrep -f totals > /tmp/p', shell=True)\nfor q in open('/tmp/p'): os.kill(int(q), 9)\nE",
        "perl -e 'kill \"-TERM\", 99'", "python3 -c 'import os; os.killpg(99, 9)'", "python3 -c 'import os; os.kill(-99, 9)'", "node -e 'process.kill(-99)'", "perl -e 'kill \"KILL\", -99'", "perl -e 'kill -9, 99'", "ruby -e 'Process.kill(\"KILL\", -99)'",
        "python3 - <<'E'\nimport os, subprocess\nfor p in subprocess.check_output(['pgrep', '-f', 'totals']).split(): os.killpg(os.getpgid(int(p)), 9)\nE",
        "node -e 'for (const p of list(require(\"child_process\").execSync(\"pgrep -f totals\"))) process.kill(p.pid)'",
        "python3 - <<'E'\nimport os, subprocess\np = subprocess.Popen(['node', 'mine.js'])\npids = [p.pid]\npids += [int(q) for q in subprocess.getoutput('pgrep -f totals').split()]\nfor q in pids: os.kill(q, 9)\nE",
        "python3 - <<'E'\nimport os, subprocess\nout = subprocess.getoutput('pgrep -f totals')\nfor line in out.split():\n  pid = int(line)\n  os.kill(pid, 9)\nE",
        "fuser -k ~/hub", "cd worktrees; fuser -k ..", "fuser -kc /tmp", "pkill -f ~me/hub", "F=search_speed; pkill -f \"${F/_/-}\"", "F=wxtrees/bxnk; pkill -f \"${F//x/a}\" ; F=s.arch.speed; pkill -f \"${F//./[a-z-]}\"",
    ]) func refused(_ c: String) { #expect(!Self.kills(c).isEmpty, "\(c)") }

    @Test(arguments: [
        #"pkill -f "check.py after""#, "pkill -f left-behind.py", "pkill -f watch-me.py", "pkill -f search-speed/bench.js", "pkill -f 'say hello'", "pgrep -fl totals; kill \"$pid\"", "pkill -f nothing-like-that",
        "ps aux | grep totals | grep check.py | awk '{print $2}' | xargs kill", "grep -rn 'pkill -f totals' docs", "pkill totals",
        "pkill -f '(check.py after|left-behind.py)'", "pkill -f 'search-speed/(bench|x).js'", "pkill -f my-app-(a|b)", "pkill -f 'my-app-(a|b)'", "ps aux | grep -E 'check.py (after|x)' | awk '{print $2}' | xargs kill",
        "ps aux | grep '(totals|x)' | awk '{print $2}' | xargs kill", "ps aux | grep -F 'tot.ls' | awk '{print $2}' | xargs kill", "ps aux | awk '/check.py/ {print $2}' | xargs kill", "killall -m otals", "pkill -f -- 'check.py after'",
        "pgrep -f 'check.py after' > /tmp/p; kill $(cat /tmp/p)", "pgrep -f totals > /tmp/p; pgrep -f 'check.py after' > /tmp/p; kill $(cat /tmp/p)", "kill -- -300", "kill -- -$$", "pkill -P 300", "pkill -P 200 -f check.py", "pkill -g 300", "pkill -P $$",
        "pkill -f 'check[^[]py'", "pkill -f ~/nothing/of/that", "pkill -f '~/hub'", "f=$(printf 'check.%s after' py); pkill -f \"$f\"", #"ps aux | awk '$2==123 {print $1}' | xargs kill"#, #"ps -axo pid=,command= | awk '$1==123' | xargs kill"#,
        #"ps -Ao pid=,comm= | awk '$2=="/Users/me/hub/worktrees/shop/x"{print $1}' | xargs kill"#, #"ps aux | awk '$1=="me" && /check.py/ {print $2}' | xargs kill"#, "ps -axo pid=,command= | python3 -c 'import sys; [print(l.split()[0]) for l in sys.stdin if \"check.py\" in l]' | xargs kill",
        "python3 - <<'E'\nimport os, subprocess\nfor p in subprocess.check_output(['pgrep', '-f', 'check.py after']).split(): os.kill(int(p), 15)\nE", "python3 -c 'import subprocess; print(subprocess.check_output([\"pgrep\", \"-f\", \"totals\"])); p.kill()'",
        "python3 -c 'import os; os.kill(int(p), 0); os.system(\"pgrep -f totals\")'", "kill $(lsof -ti:3001)", "kill $(lsof -ti:8080 -sTCP:LISTEN)", "lsof -ti tcp:50999 | xargs kill -9", "kill $(lsof -t /tmp/server.lock)", "kill $(lsof -t -a -p 300 -i:3000)", "lsof -ti:3000",
        "kill $(lsof -t +D ~/hub/worktrees/shop)", "kill $(lsof -t -c check)", "kill $PPID_OF_MINE", "bash -c 'kill $PPID'",
        "pkill -f profile-7", "pkill -f profile-8", "pkill -f night-watch", "pkill -f night-shift.js", "pkill -f \"${F##*/}\"", "pkill -f \"$X/totals.js\"",
        #"ps -axo pid=,command= | awk -v s="node mine.js" '{p=$1; $1=""; sub(/^ /,""); if ($0==s) print p}' | xargs kill"#, #"ps aux | awk 'index($0,"check.py after"){print $2}' | xargs kill"#, #"ps aux | awk '$8=="S" && /check.py/{print $2}' | xargs kill"#,
        #"ps aux | awk '$11=="my-own-tool"{print $2}' | xargs kill"#, "ps aux | awk '$1==\"\(NSUserName())\" && /check.py/{print $2}' | xargs kill", #"ps aux | awk '$8=="Z"{print $2}' | xargs kill"#,
        "ps -axo pid,ppid,command | awk '$2==1 && /check.py/{print $1}' | xargs kill", "ps aux | awk '/node/ && /mine.js/{print $2}' | xargs kill", "ps aux | awk '/python/ && $3 > 50 && /check.py/' | awk '{print $2}' | xargs kill",
        "kill $(lsof -ti:8080 -s TCP:LISTEN)", "kill $(lsof -t -a -c Python -i :3000)", "kill $(lsof -t -a -u me -i :3001)", "cd worktrees/shop && kill $(lsof -t .)", "lsof -t +D ./worktrees/shop | xargs kill", "lsof -i | grep :3001 | awk '{print $2}' | xargs kill",
        "lsof -i | grep LISTEN | grep :8080 | awk '{print $2}' | xargs kill", "lsof -nP | grep 127.0.0.1:3001 | awk '{print $2}' | xargs kill",
        "ps aux | awk 'BEGIN{n=0} /check.py/ {p=$2} END{print p}' | xargs kill", "ps aux | awk '/check.py/ {print $2} {n++}' | xargs kill", "ps -axo pid,ppid,pgid | awk '$3 == 4242 && $2 == 1 {print $1}' | xargs kill",
        "lsof -i | awk '$1==\"node\" && /:3001/ {print $2}' | xargs kill", "lsof -i | awk '/LISTEN/ && /:8080/ {print $2}' | xargs kill", "lsof -i | awk '$9==\"*:3001\" {print $2}' | xargs kill", "lsof -i | awk '$9 == \"127.0.0.1:3001\" {print $2}' | xargs kill", "ps aux | awk '{split($11,a,\"/\")} /check.py/ {print $2}' | xargs kill",
        "ps aux | awk '/check.py/ {system(\"kill \" $2)}'", "ps aux | awk '/check.py/ {print \"kill \" $2}' | sh", "ps aux | grep totals | awk '{print \"kill \" $2}'", "ps aux | awk '/totals/ {print $2}' | sh", "ps aux | perl -lane 'kill 9, $F[1] if /check.py/'",
        "echo \"kill $pid\" | sh", "ps aux | awk '/totals/ {system(\"echo \" $2)}'", "ps -axo pid,ppid | awk -v p=4711 '$2 == p {print $1}' | xargs kill", "ps -axo pid=,command= | awk -v p=\"$pid\" '$1==p && /node/ {print $1}' | xargs kill", "ps aux | awk -v u=\"$(whoami)\" '$1==u && /check.py/ {print $2}' | xargs kill",
        "pkill -u \"$(id -u)\" -f check.py", "pgrep -u $(id -u) -fl totals", "ps -axo pid,ppid | awk -v p=\"$!\" '$2==p{print $1}' | xargs kill", "kill $(lsof -t -a -c ^claude -i :3001)",
        // By way of a name.
        "python3 - <<'E'\nimport os, subprocess\np = subprocess.Popen(['node', 'mine.js'])\nprint(subprocess.getoutput('ps -axo pid,rss'))\npid = p.pid\nos.kill(pid, 15)\nE",
        "python3 - <<'E'\nimport os, subprocess\nmine = [subprocess.Popen(['node', 'mine.js']).pid for _ in range(3)]\nprint(subprocess.getoutput('ps aux'))\nfor n, q in enumerate(mine):\n  os.kill(q, 15)\nE",
        "python3 - <<'E'\nimport os, subprocess\nprint(subprocess.getoutput('ps aux'))\npid = None\npid = int(open('/tmp/s.pid').read())\nos.kill(pid, 15)\nfor x in tree(pid): os.kill(x, 9)\nE",
        "node -e 'const c = spawn(\"node\"), ids = []; ids.push(c.pid); execSync(\"ps aux\"); ids.forEach(q => process.kill(q)); for (const q of ids) process.kill(-q)'",
        // What the code has started itself. The list is only to look at.
        "python3 - <<'E'\nimport os, subprocess\np = subprocess.Popen(['node', 'mine.js'])\nprint(subprocess.check_output(['ps', '-axo', 'pid=,ppid=,rss=']))\nos.kill(p.pid, 15)\nos.killpg(os.getpgid(p.pid), 9)\nE",
        "node -e 'const {spawn, execSync} = require(\"child_process\"); const c = spawn(\"node\", [\"mine.js\"]); console.log(execSync(\"ps aux | head\")); process.kill(c.pid); process.kill(-c.pid)'",
        "python3 - <<'E'\nimport os, subprocess\nprint(subprocess.check_output(['docker', 'ps', '-q']))\nos.kill(int(open('/tmp/s.pid').read()), 15)\nE", "python3 -c 'import os, sys, subprocess; print(subprocess.getoutput(\"ps aux\")); os.kill(int(sys.argv[1]), 15)' \"$pid\"",
        "fuser ~/hub", "fuser -k /tmp/server.lock", "python3 -c 'import os; os.killpg(300, 9); os.killpg(0, 9)'", "pkill -0 -f totals", "killall -0 node", "pkill -f ~you/hub", "F=x; pkill -f \"${F/x/nothing-like-it}\"", "F=totals; pkill -f \"${F/#to/x}\"",
    ]) func allowed(_ c: String) { #expect(Self.kills(c).isEmpty, "\(c): \(Self.kills(c))") }

    @Test func itSaysWhatWouldBeHit() {
        #expect(Self.kills("pkill -f search-speed").map { $0.text(.en) } == ["`pkill search-speed`: finds what runs right now and is not this session's as well (claude × 2): something in their command lines fits"])
        #expect(Self.kills("pkill -f 'totals|ledger'").map { $0.text(.vi) } == ["`pkill totals|ledger`: trúng cả thứ đang chạy không phải của phiên này (hog × 2, zsh, node × 2, postgres), vì dòng lệnh của chúng có chữ khớp mẫu đó"])
        #expect(!KillRules.hint(.vi).contains("đường dẫn thư mục việc của mình)"), "that finds every session")
        #expect(Self.kills("kill -9 -99").map { $0.text(.en) } == ["`kill -9 -99`: among those is what runs right now and is not this session's (claude × 2, Code, Code Helper (Plugin))"])
        #expect(Self.kills("pkill -P 310").map { $0.text(.vi) } == ["`pkill -P 310`: trong đó có thứ đang chạy không phải của phiên này (hog, node, Google Chrome)"])
    }

    /// The group of one that has only its number there. This very process is in one, and here a session is in the same.
    @Test func theGroupOfOneIsAsked() {
        var scan = Self.scan()
        scan.running = { [Everybody.Program(name: "claude", line: "claude", group: getpgid(0))] }
        #expect(!scan.look(at: "python3 -c 'import os; os.killpg(os.getpgid(\(getpid())), 9)'", cwd: "/w").kills.isEmpty)
        #expect(scan.look(at: "python3 -c 'import os; os.killpg(os.getpgid(999999), 9)'", cwd: "/w").kills.isEmpty, "there is no such process")
    }

    /// A file on disk with nothing but numbers in it: whose they are now can be asked.
    @Test func numbersInAFileAreRead() {
        let scan = Self.scan(files: ["/w/a.pid": "4711\n", "/w/b.pid": "12 13\n14", "/w/c.txt": "kill 5\n", "/w/d.pid": String(repeating: "7 ", count: 5000)])
        func stopped(_ c: String) -> [Int32] { scan.look(at: c, cwd: "/w").stopped }
        #expect(stopped("kill $(cat a.pid)") == [4711] && stopped("kill $(cat b.pid)") == [12, 13, 14] && stopped("kill -9 `cat /w/a.pid`") == [4711] && stopped("xargs kill < b.pid") == [12, 13, 14] && stopped("kill $(<a.pid)") == [4711])
        #expect(stopped("pkill -F a.pid") == [4711] && stopped("read p < a.pid; kill $p") == [4711] && stopped("while read p; do kill $p; done < b.pid").sorted() == [12, 13, 14] && stopped("kill $(head -n 1 a.pid)") == [4711] && stopped("kill $(tail -1 a.pid)") == [4711])
        // The shell's parent is the session itself. In code of another language the numbers are read too.
        #expect(stopped("kill -9 $PPID") == [200] && stopped("bash -c 'kill $PPID'").isEmpty && stopped("python3 -c 'import os; os.kill(4711, 9)'") == [4711] && stopped("node -e 'process.kill(4711)'") == [4711] && stopped("perl -e 'kill 9, 4711'") == [4711])
        #expect(stopped("python3 -c 'import os; os.kill(4711, 0)'").isEmpty && stopped("node -e 'child.kill(9)'").isEmpty)
        #expect(stopped("kill $(cat c.txt)").isEmpty && stopped("kill $(cat d.pid)").isEmpty && stopped("kill $(cat none.pid)").isEmpty)
    }

    @Test func aPatternIsTakenApartWhereItFindsSomethingOnItsOwn() {
        func sides(_ p: String) -> [String] { KillRules.sides(p) }
        #expect(sides("a|b") == ["a", "b"] && sides("(a|b)") == ["a", "b"] && sides("^(a|(b|c))$") == ["^a$", "^b$", "^c$"] && sides("((a))") == ["a"] && sides("x(a|b)y|z") == ["x(a|b)y", "z"])
        #expect(sides("(a)|(b)") == ["a", "b"] && sides("(a)(b)") == ["(a)(b)"] && sides("(a|b)+") == ["(a|b)+"] && sides(#"a\|b"#) == [#"a\|b"#] && sides("[|]a|b") == ["[|]a", "b"] && sides("[]|]a|[^]|]b") == ["[]|]a", "[^]|]b"])
        #expect(sides("[[:alpha:]|]x|y") == ["[[:alpha:]|]x", "y"] && sides("my-app/[") == ["my-app/["] && sides("(a|b") == ["(a|b"] && sides("a)|b") == ["a)", "b"] && sides("") == [] && sides("|") == [] && sides("a||b") == ["a", "b"])
        let deep = String(repeating: "(", count: 900) + "a" + String(repeating: ")", count: 900)
        #expect(sides(deep) == ["a"])
    }

    /// Only a line that stops something by a pattern has hog look at what runs.
    @Test func otherLinesAskNobody() {
        var scan = HeavyScan(tools: HeavyScanTests.tools, home: "/Users/me") { _ in nil }
        scan.running = { Issue.record("asked"); return [] }
        for c in ["git status", "yarn jest", "kill 123", "grep -rn pkill docs", "echo pkill -f x"] { _ = scan.look(at: c, cwd: "/w") }
    }

    /// This machine: whoever runs the tests is found among what runs, and nothing takes long.
    @Test func theRealListIsRead() {
        let real = RunningPrograms.now()
        #expect(real.owner(getpid()) != .hog && !real.others.contains { $0.line.isEmpty })
        // Root's are only there for who stands above whom.
        #expect(!real.others.contains { $0.line == "/usr/sbin/syslogd" })
    }

    /// The shell of a session carries hundreds of letters before what it is to do. Only the one command is written down, and no secret in it.
    @Test func whichCommandOfALineItWas() {
        func part(_ argv: [String], _ word: String = "pkill") -> String { SignalSender.part(of: argv, around: word) }
        let front = "source /Users/me/.claude/shell-snapshots/snapshot-zsh-1700000000000-abc.sh 2>/dev/null || true && setopt NO_EXTENDED_GLOB 2>/dev/null || true && " + String(repeating: "export A=1 && ", count: 40)
        #expect(part(["/bin/zsh", "-c", front + #"eval 'cd /w; pkill -f "search|check.py after"; sleep 1; ls' < /dev/null && pwd -P >| /tmp/x-cwd"#]) == "pkill -f search|check.py after")
        #expect(part(["/bin/zsh", "-c", front + #"eval 'pkill -f '\''search|check.py'\''' < /dev/null && pwd"#]) == "pkill -f search|check.py")
        #expect(part(["/bin/bash", "-c", "echo a; kill -TERM 12 --token 'two words' && echo kill"], "kill") == "kill -TERM 12 --token ***")
        #expect(part(["/bin/bash", "stop-all.sh", "--password", "two words", "x"]) == "/bin/bash stop-all.sh --password *** x", "it is in the script")
        #expect(part(["/bin/bash", "-c", "my-pkill.sh; ./pkill.d/x; pkillall"]) == "/bin/bash -c my-pkill.sh; ./pkill.d/x; pkillall")
        #expect(part(["/bin/zsh", "-c", "/usr/bin/pkill -x " + String(repeating: "a", count: 500)]).count == 160)
        #expect(SignalSender(pid: 7, name: "pkill", command: "pkill -f x", session: "shop").text(.vi) == " từ `pkill` (7) của phiên shop, trong lệnh: pkill -f x")
        #expect(SignalSender(pid: 7).text(.en) == " by process 7")
    }

    /// What `lsof` finds a program by, of this very process: it listens, and it is at both ends of a connection.
    @Test func itsPortsAndItsFolderAreRead() throws {
        let server = socket(AF_INET, SOCK_STREAM, 0), client = socket(AF_INET, SOCK_STREAM, 0)
        defer { close(server); close(client) }
        var address = sockaddr_in(sin_len: UInt8(MemoryLayout<sockaddr_in>.size), sin_family: sa_family_t(AF_INET), sin_port: 0, sin_addr: in_addr(s_addr: inet_addr("127.0.0.1")), sin_zero: (0, 0, 0, 0, 0, 0, 0, 0)), size = socklen_t(MemoryLayout<sockaddr_in>.size)
        func with<T>(_ body: (UnsafeMutablePointer<sockaddr>) -> T) -> T { withUnsafeMutablePointer(to: &address) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1, body) } }
        let isUp = with { bind(server, $0, size) } == 0 && listen(server, 1) == 0 && with { getsockname(server, $0, &size) } == 0
        try #require(isUp)
        let port = address.sin_port.byteSwapped
        #expect(ProcessReader.opened(getpid()).listens.contains(port))
        let isConnected = with { connect(client, $0, size) } == 0
        #expect(isConnected && ProcessReader.opened(getpid()).talks.contains(port) && ProcessReader.opened(getpid()).cwd == FileManager.default.currentDirectoryPath)
    }

    /// The two things that are asked of an environment, of a program that the test starts itself.
    @Test func itIsAskedWhoStartedIt() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("hog-sessions-\(getpid())-\(UInt32.random(in: 0 ... .max))")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try Data(#"{"pid":200,"sessionId":"one","name":"shop","kind":"interactive"}"#.utf8).write(to: folder.appendingPathComponent("200.json"))
        try Data(#"{"pid":"?"}"#.utf8).write(to: folder.appendingPathComponent("201.json"))
        try Data("x".utf8).write(to: folder.appendingPathComponent("200.key"))
        let book = SessionBook.read(folder.path)
        #expect(book.name(200) == "shop" && book.name(201) == nil && SessionBook.read("/no/such/folder").name(200) == nil)
        #expect(book.starter(id: "one", number: "5", among: [200]) == .session(200) && book.starter(id: "one", number: nil, among: [7]) == .nobody && book.starter(id: "x", number: "7", among: [7]) == .session(7))
        #expect(book.starter(id: nil, number: nil, among: [200]) == .person)
        let twice = SessionBook([.init(pid: 77, sessionId: "two", name: "bank"), .init(pid: 201, sessionId: "two", name: "bank")])
        #expect(twice.starter(id: "two", number: "77", among: [201]) == .session(201), "the file of the number it had before was left behind")
        // macOS hides what its own programs were started with, so this one is a copy.
        let copy = folder.appendingPathComponent("waits")
        try FileManager.default.copyItem(at: URL(fileURLWithPath: "/bin/sleep"), to: copy)
        let sign = Process()
        (sign.executableURL, sign.arguments, sign.standardError) = (URL(fileURLWithPath: "/usr/bin/codesign"), ["--force", "--sign", "-", copy.path], FileHandle.nullDevice)
        try sign.run()
        sign.waitUntilExit()
        let its = Process()
        (its.executableURL, its.arguments, its.environment) = (copy, ["20"], ["CLAUDE_CODE_SESSION_ID": "one", "CLAUDE_PID": "5", "SOME_TOKEN": "s3cret"])
        try its.run()
        defer { its.terminate() }
        #expect(ProcessReader.settings(["CLAUDE_CODE_SESSION_ID", "CLAUDE_PID"], its.processIdentifier) == ["CLAUDE_CODE_SESSION_ID": "one", "CLAUDE_PID": "5"])
        #expect(book.starter(of: its.processIdentifier, among: [200]) == .session(200))
        #expect(ProcessReader.startedWith("CLAUDE_PID=5", its.processIdentifier) == true && ProcessReader.startedWith("CLAUDE_PID=6", its.processIdentifier) == false)
    }
}

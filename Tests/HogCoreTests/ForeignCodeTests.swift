import Foundation
import Testing
@testable import HogCore

/// `python3 -c`, `node -e`, `perl -e`, `osascript -e`, a here-document: what it starts counts, what it only speaks of does not.
@Suite struct ForeignCodeTests {
    private static func starts(_ prog: String, _ code: String) -> ForeignCode.Starts { ForeignCode(prog, [], stdin: code)!.starts() }

    private static func refused(_ prog: String, _ code: String) -> Bool { !KillRules.check("\(prog) <<'END-OF-CODE'\n\(code)\nEND-OF-CODE").isEmpty }

    // MARK: - What it starts

    private static let longList: String = "subprocess.run([\n" + String(repeating: "  x,\n", count: 100) + "'pkill', '-f', 'node'])"

    /// The program and its arguments one by one, or a whole line; joined, filled in, split, cut into lines.
    static let pythonCases: [(String, String)] = [
        ("os.system('pkill -f node')", "pkill -f node"), ("os.system(r\"pkill -f '\\bnode\\b'\")", "pkill -f '\\bnode\\b'"), ("os.system(\"pkill -f '\\\\bnode\\\\b'\")", "pkill -f '\\bnode\\b'"),
        ("os.system('''cd /w\npkill -f node''')", "cd /w\npkill -f node"), ("os.system('cd /w && \\\npkill -f node')", "cd /w && pkill -f node"), ("os.system('pkill ' + '-f node')", "pkill -f node"),
        ("os.system('pkill '\n  '-f node')", "pkill -f node"), ("os.system('kill -9 ' + str(pid))", "kill -9 $value"), ("os.system('kill -9 %d' % pid)", "kill -9 $value"), ("os.system('pkill -f {}'.format(name))", "pkill -f $value"),
        ("os.system(f'pkill -{sig} -f node')", "pkill -$value -f node"), ("os.system(f\"pkill -f {d[\"k\"]}node{{x}}\")", "pkill -f $valuenode{x}"), ("os.system(cmd + ' -f node')", "$value -f node"),
        ("subprocess.run(['pkill', '-f', 'node'], cwd='/', check=True)", "pkill -f node"), ("subprocess.run([sudo, 'pkill', '-f', name])", "pkill -f $value"), ("subprocess.run(args=['pkill', '-f', 'node'])", "pkill -f node"),
        ("subprocess.run(['pkill'] + ['-f', 'a b'])", "pkill -f 'a b'"), ("subprocess.run('pkill -f node'.split())", "pkill -f node"), ("subprocess.run(shlex.split('pkill -f node'))", "pkill -f node"),
        ("subprocess.run(['pkill', '-f', 'my-app'], executable='/usr/bin/pkill', env={'PATH': '/usr/bin'})", "pkill -f my-app"), ("os.popen('pkill -f node').read()", "pkill -f node"), ("subprocess.getoutput('pkill -f node')", "pkill -f node"),
        ("os.system((\n'pkill -f node'))", "pkill -f node"), (longList, "pkill -f node"), ("os.execvp('pkill', ['pkill', '-f', 'node'])", "pkill -f node"),
        ("await asyncio.create_subprocess_exec('pkill', '-f', 'node')", "pkill -f node"), ("print('ế 漢字 🐗'); os.system('pkill -f node')", "pkill -f node"), ("sh('pkill -f node')", "pkill -f node"),
        ("os.system('pkill -f node' if x else 'ls')", "pkill -f node"), ("print(f\"{os.popen('pkill -f node').read():'>10}\")", "pkill -f node"),
        ("# \"\"\"\nos.system(\"pkill -f node\")", "pkill -f node"), ("p = r'C:\\\\'; os.system('pkill -f node')", "pkill -f node"), ("# don't\nos.system('pkill -f node')  # it's", "pkill -f node"),
    ]
    @Test(arguments: pythonCases) func python(_ code: String, _ line: String) { #expect(Self.starts("python3", code) == .init(lines: [line])) }

    static let javaScriptCases: [(String, String)] = [
        ("execSync('pkill -f node')", "pkill -f node"), ("execSync(`pkill -f node`)", "pkill -f node"), ("execSync(`pkill -f ${name} x`)", "pkill -f $value x"), ("execSync(\"pkill \" + \"-f node\")", "pkill -f node"),
        ("spawn(\"pkill\", [\"-f\", \"node\"], { stdio: \"inherit\" })", "pkill -f node"), ("spawnSync(\"pkill\", [\"-f\", \"my-app\"], { shell: \"/bin/bash\", cwd: \"/Users/me\" })", "pkill -f my-app"), ("spawn(\"pkill -f\", [\"node\"], { shell: true })", "pkill -f node"),
        ("Bun.spawn([\"pkill\", \"-f\", \"node\"])", "pkill -f node"), ("await $`pkill -f node`", "pkill -f node"), ("new Deno.Command(\"pkill\", { args: [\"-f\", \"node\"] })", "pkill -f node"), ("Deno.run({ cmd: [\"pkill\", \"-f\", \"node\"] })", "pkill -f node"),
        // A `/` that begins a pattern, with quotes, comments and other slashes in it.
        ("t = s.replace(/\"/g, \"\"); execSync(\"pkill -f node\")", "pkill -f node"), ("t = s.replace(/'/g, ''); execSync('pkill -f node')", "pkill -f node"), ("t = s.replace(/`/g, \"\");\nexecSync(`pkill -f node`)", "pkill -f node"),
        ("u = x.replace(/^https?:\\/\\//, \"\"); execSync(\"pkill -f node\")", "pkill -f node"), ("if (/[/\"]/.test(x)) execSync(\"pkill -f node\")", "pkill -f node"), ("while (x) /\"/.test(y); execSync(\"pkill -f node\")", "pkill -f node"), ("console.log(`${execSync(\"pkill -f node\")} ${`${a}`}`)", "pkill -f node"), ("n = a.with(0, 1) / 2; m = f(1) / 2; execSync(\"pkill -f node\")", "pkill -f node"), ("n = a / b; m = \"x\" / 2; execSync(\"pkill -f node\")", "pkill -f node"),
        ("const a = `x ${b.map(x => `${x}`).join(\"\")} y`;\nexecSync(`pkill -f node`)", "pkill -f node"), ("// it's\n/* don't */ execSync('pkill -f node')", "pkill -f node"), ("const u = \"http://x\"; execSync(\"pkill -f node\")", "pkill -f node"),
        ("exec(\"kill 1\", (e) => { console.log(\"node\") })", "kill 1"), ("exec('kill 1', function (e) { console.log('node') })", "kill 1"),
    ]
    @Test(arguments: javaScriptCases) func javaScript(_ code: String, _ line: String) { #expect(Self.starts("node", code) == .init(lines: [line])) }

    static let theOthersCases: [(String, String, String)] = [
        ("perl", "$x =~ s/\"//g; system(\"pkill -f node\")", "pkill -f node"), ("perl", "$x =~ s#/a#/b#; system(\"pkill -f node\")", "pkill -f node"), ("perl", "while(<>){ next if /^#/; system(\"pkill -f node\") }", "pkill -f node"),
        ("perl", "system(\"cd /w\npkill -f node\")", "cd /w\npkill -f node"), ("perl", "system 'pkill -f \"\\bnode\\b\"';", "pkill -f \"\\bnode\\b\""), ("perl", "system \"pkill\", \"-f\", \"node\"", "pkill -f node"), ("perl", "system(qw(pkill -f node))", "pkill -f node"),
        ("perl", "s/ #.*//; system(\"pkill -f node\")", "pkill -f node"), ("perl", "s/don't/x/; system(\"pkill -f node\"); print 'ok'", "pkill -f node"),
        ("perl", "for (@x) {s{\"}{'}g; tr/'/\"/} system(\"pkill -f node\")", "pkill -f node"), ("perl", "s/x/system(\"pkill -f node\")/e", "pkill -f node"), ("ruby", "a.gsub(/\"/, ''); n = a / 2; system('pkill -f node')", "pkill -f node"), ("perl", "exec \"pkill -f \" . $x", "pkill -f $value"), ("perl", "my $o = `pkill -f node`;", "pkill -f node"), ("perl", "qx{pkill -f node}", "pkill -f node"), ("perl", "qx(pkill -f node)", "pkill -f node"),
        ("ruby", "exit if s =~ /#/; system(\"pkill -f node\")", "pkill -f node"), ("ruby", "system(*%w[pkill -f node])", "pkill -f node"), ("ruby", "%x(pkill -f node)", "pkill -f node"), ("ruby", "`pkill -f #{name}`", "pkill -f $value"),
        ("ruby", "system('\npkill -f node\n')", "\npkill -f node\n"), ("ruby", "system('pkill', '-f', 'my-app', chdir: '/')", "pkill -f my-app"), ("ruby", "system({ 'A' => 'b' }, 'pkill -f node')", "pkill -f node"), ("ruby", "Open3.capture2e(\"pkill -f node\")", "pkill -f node"),
        // Marks that mean many things: a division, a variable, a text of its own.
        ("perl", "$y = $x / 2; system(\"pkill -f node\"); print $z / 3;", "pkill -f node"), ("perl", "$/ = undef; system(\"pkill -f node\"); print 1 / 2;", "pkill -f node"), ("perl", "$n = $h{a} // 5; system(\"pkill -f node\"); $m = shift // 1;", "pkill -f node"),
        ("perl", "print $'; system('pkill -f node'); print 'x';", "pkill -f node"), ("perl", "@a = split /,/, $x; system(\"pkill -f node\") if $a[0] / 2 > 1;", "pkill -f node"), ("perl", "print $$; system('pkill -f node'); print \"$$'\"", "pkill -f node"),
        ("perl", "print <<EOT;\nDon't worry\nEOT\n# it isn't\nsystem('pkill -f node');", "pkill -f node"), ("perl", "system(<<'E');\npkill -f node\nE\nprint 1;", "pkill -f node\n"), ("perl", "print <<A, <<\"B B\";\nit's a\nA\nit's b, isn't it\nB B\nsystem('pkill -f node');", "pkill -f node"),
        ("perl", "=pod\n\nDon't\n\n=cut\nsystem('pkill -f node');", "pkill -f node"), ("ruby", "=begin\nDon't\n=end\nsystem('pkill -f node')", "pkill -f node"),
        ("ruby", "exit if a =~ %r{^/x}; system('pkill -f node'); b = c / 2", "pkill -f node"), ("ruby", "x = ?\"; system(\"pkill -f node\")", "pkill -f node"), ("ruby", "x = ?'; system('pkill -f node')", "pkill -f node"), ("ruby", "x = b ? \"c\" : \"d\"; system(\"pkill -f node\")", "pkill -f node"),
        ("ruby", "puts <<~EOT\n  Don't\n  EOT\n# isn't\nsystem('pkill -f node')", "pkill -f node"), ("ruby", "a = s.scan /'/; system('pkill -f node'); b = s.scan /'/", "pkill -f node"), ("ruby", "a = b.split / 2; system('pkill -f node'); c = d / 2", "pkill -f node"),
        ("ruby", "a <<b; c << d; system(\"pkill -f node\")", "pkill -f node"),
        // `&&` is no part of a name.
        ("perl", "$ok && system(\"pkill -f node\")", "pkill -f node"), ("perl", "$ok&&system(\"pkill -f node\")", "pkill -f node"), ("perl", "fork && exec \"pkill -f node\"", "pkill -f node"), ("ruby", "File.exist?(\"/x\") && system(\"pkill -f node\")", "pkill -f node"),
        ("ruby", "x && `pkill -f node`", "pkill -f node"), ("perl", "&system(\"pkill -f node\")", "pkill -f node"), ("perl", "$a = $n++ / 2; `pkill -f node`; $b = 1/2", "pkill -f node"), ("perl", "my $x\n=shift; system('pkill -f node');", "pkill -f node"),
        ("perl", "local $/; $s=<F>; system(\"pkill -f node\"); if($s=~/^EXIT/){1}", "pkill -f node"), ("ruby", "w = rect.x / 2; system(\"pkill -f node\"); h = rect.y / 2", "pkill -f node"), ("ruby", "puts(x /2); system(\"pkill -f node\"); puts(y /2)", "pkill -f node"),
        ("ruby", "[4, 8].each { |x| puts x / 2 }; puts `pkill -f node`; puts 9 / 3", "pkill -f node"), ("ruby", "a = b.inject(:/); system('pkill -f node'); c = d / 2", "pkill -f node"), ("ruby", "puts %(#{`pkill -f node`})", "pkill -f node"),
        ("perl", "print \"@{[system(\"pkill -f node\")]}\"", "pkill -f node"), ("perl", "print \"-\" x 9; system(\"pkill -f node\")", "pkill -f node"),
        ("perl", "open(P, \"pkill -f node |\");", "pkill -f node"), ("perl", "open P, 'pkill -f node|' or die;", "pkill -f node"), ("perl", "open(my $p, \"| pkill -f node\");", "pkill -f node"), ("perl", "my $c = 'pkill -f node |'; open(P, $c);", "pkill -f node"),
        ("perl", "exec {'pkill'} 'x', '-f', 'node';", "pkill -f node"), ("perl", "system({'pkill'} 'x', '-f', 'node');", "pkill -f node"), ("perl", "exec {'/usr/bin/pkill'} qw(x -f node);", "/usr/bin/pkill -f node"), ("perl", "exec {'echo'} 'pkill', '-f', 'node';", "echo -f node"),
        ("ruby", "h = {re:/\"/}; ok && system(\"pkill -f node\"); g = {re:/\"/}", "pkill -f node"),
        ("osascript", "do shell script \"pkill -f node\"", "pkill -f node"), ("osascript", "-- 5\" high\ndo shell script \"pkill -f node\"", "pkill -f node"), ("osascript", "(* it's 5\" *) do shell script \"pkill -f \\\"node\\\"\" with administrator privileges", "pkill -f \"node\""),
        ("osascript", "do shell script \"kill -9 \" & pid & \" 2>&1\"", "kill -9 $value 2>&1"), ("osascript", "tell application \"Terminal\" to do script \"pkill -f node\"", "pkill -f node"),
    ]
    @Test(arguments: theOthersCases) func theOthers(_ prog: String, _ code: String, _ line: String) { #expect(Self.starts(prog, code) == .init(lines: [line])) }

    /// A name that is given a text or a list of texts, and then run. Whichever of them it has by then.
    static let namedCases: [(String, String, [String])] = [
        ("python3", "c = 'pkill -f node'\nos.system(c)", ["pkill -f node"]), ("python3", "cmd = ['pkill', '-f', 'node']\nsubprocess.run(cmd, check=True)", ["pkill -f node"]), ("python3", "cmd = [\n  'pkill',  # it's\n  '-f',\n  'node',\n]\nsubprocess.run(\n  cmd,\n)", ["pkill -f node"]),
        ("python3", "def f():\n  os.system(C)\nC = 'pkill -f node'", ["pkill -f node"]), ("python3", "c = 'ls'\nif x:\n  c = 'pkill -f node'\nos.system(c)", ["ls", "pkill -f node"]), ("python3", "c = ('pkill '\n  '-f node')\nos.system(c)", ["pkill -f node"]), ("python3", "c = ('pkill', '-f', 'node')\nsubprocess.run(args=c)", ["pkill -f node"]),
        ("python3", "c = 'pkill -f node'\nprint(f\"{os.popen(c).read()}\")", ["pkill -f node"]),
        ("node", "const c = 'pkill -f node'; execSync(c, { stdio: 'inherit' })", ["pkill -f node"]), ("node", "const cmd = 'pkill', args = ['-f', 'node']\nspawn(cmd, args, { detached: true })", ["pkill -f node"]), ("node", "go(() => { const c = `pkill -f node`; cp.exec(c, (e) => {}) })", ["pkill -f node"]),
        ("node", "let c; if (x) { c = 'ls' } else { c = 'pkill -f node' }\nrequire('child_process').exec(c)", ["ls", "pkill -f node"]),
        ("python3", "c = 'pkill -f node'\nsp.run(c, shell=True)", ["pkill -f node"]), ("node", "const c = 'pkill -f node'; run(c); cp.run(c); stmt.run('pkill -f x')", ["pkill -f node", "pkill -f node", "pkill -f x"]),
        ("perl", "my $c = 'pkill -f node'; system($c);", ["pkill -f node"]), ("perl", "my $c = 'pkill -f node';\nsystem $c or die 'x';", ["pkill -f node"]), ("perl", "my @c = qw(pkill -f node); exec @c;", ["pkill -f node"]), ("perl", "my @c = ('pkill', '-f', 'node'); system(@c) == 0 or die;", ["pkill -f node"]),
        ("perl", "my $c = 'pkill -f node'; my @c = ('ls'); system(@c);", ["ls"]),
        ("ruby", "c = 'pkill -f node'\nsystem c", ["pkill -f node"]), ("ruby", "CMD = %w[pkill -f node]\nsystem(*CMD)", ["pkill -f node"]), ("ruby", "$c = 'pkill -f node' if x\nspawn($c)", ["pkill -f node"]), ("ruby", "c = <<~E\n  pkill -f node\nE\nsystem(c)", ["  pkill -f node\n"]),
    ]
    @Test(arguments: namedCases) func aNameForIt(_ prog: String, _ code: String, _ lines: [String]) { #expect(Self.starts(prog, code) == .init(lines: lines)) }

    /// It is never run, belongs to something else, or has to be worked out.
    @Test(arguments: [
        ("python3", "c = 'pkill -f node'\nd = 'ls'\nos.system(d)"), ("python3", "c = 'pkill -f node'\nsubprocess.run(['rg', c])"), ("python3", "c = 'pkill -f node'\nos.system('echo ' + c)"), ("python3", "c = 'pkill -f node'\nsubprocess.run(['hog', 'gate'], input=c)"), ("python3", "o.c = 'pkill -f node'\nos.system(c)"),
        ("python3", "d['c'] = 'pkill -f node'\nos.system(c)"), ("python3", "show(\n  c='pkill -f node'\n)\nos.system(c)"), ("python3", "if c == 'pkill -f node':\n  os.system(c)"), ("python3", "c = 'pkill -f node'.replace('node', 'web-app/x.js')\nos.system(c)"), ("python3", "c = ['git', 'commit', '-m', 'never pkill -f node']\nsubprocess.run(c)"),
        ("python3", "c = 'pkill -f web-app/server.js'\nos.system(c)"), ("node", "const s = 'pkill -f node', p = /kill/; console.log(p.exec(s))"), ("node", "const s = 'pkill -f node'; new RegExp('kill').exec(s)"), ("node", "const s = 'pkill -f node'; stmt.run(s); db.prepare(q).run(s)"), ("node", "const c = 'pkill -f node'; execFile('rg', [c])"), ("node", "function f(c = 'pkill -f node') {}\nexecSync(c)"),
        ("perl", "my $c = 'pkill -f node'; print $c; system $d;"), ("ruby", "c = 'pkill -f node'\nsystem 'echo', c"), ("ruby", "system = 'pkill -f node'\nputs system"),
    ]) func aNameForNothing(_ prog: String, _ code: String) { #expect(!Self.refused(prog, code)) }

    /// A function of the code itself with the name of one that starts something. What it does with a text only the function can say.
    @Test(arguments: [
        ("python3", "def run(c):\n  return subprocess.run(['hog', 'gate'], input=c)\n", "run(c)"), ("python3", "class T:\n  def run(self, c): self.n = c\n  def go(self):\n    c = 'pkill -f node'\n    self.run(c)\n", ""),
        ("node", "const run = (c) => spawnSync('hog', ['gate'], { input: c });\n", "run(c)"), ("node", "const run = async (c, { x = f(1) } = {}) => check(c);\n", "run(c)"), ("node", "const run = c => check(c);\n", "run(c)"), ("node", "const run = function (c) { check(c) };\n", "run(c)"),
        ("node", "const run = (c: string): boolean => check(c);\n", "run(c)"), ("node", "function run(c) { return check(c) }\n", "run(c)"), ("node", "async function run(c) { return check(c) }\n", "run(c)"), ("ruby", "def system(c)\n  check(c)\nend\n", "system(c)"), ("perl", "sub run { check(@_) }\nmy ", "run($c)"),
    ]) func aFunctionOfItsOwn(_ prog: String, _ function: String, _ call: String) {
        let name = prog == "perl" ? "$c" : "c"
        #expect(!Self.refused(prog, call.isEmpty ? function : "\(function)\(name) = 'pkill -f node';\n\(call)"))
        // What stands right there counts as before.
        if !call.isEmpty, prog != "perl" { #expect(Self.refused(prog, function + call.replacingOccurrences(of: "(c)", with: "('pkill -f node')"))) }
    }

    /// The name is given something else, or it is another one that is called.
    @Test(arguments: [
        ("python3", "def run(c):\n  subprocess.run(c, shell=True)\nc = 'pkill -f node'\nrun(c)"), ("python3", "class T:\n  def run(self): pass\nc = 'pkill -f node'\nsubprocess.run(c, shell=True)"), ("node", "const run = promisify(exec); const c = 'pkill -f node'; run(c)"),
        ("node", "const run = (await import('x')).run; const c = 'pkill -f node'; run(c)"), ("node", "const c = 'pkill -f node'; o.run = (x) => x; run(c)"), ("node", "const run = (c) => check(c); const c = 'pkill -f node'; execSync(c)"), ("perl", "sub system { 1 }\nmy $c = 'pkill -f node'; system($c);"),
    ]) func noFunctionOfItsOwn(_ prog: String, _ code: String) { #expect(Self.refused(prog, code)) }

    /// Something is added to it, or it is changed: what it was given first is not what runs. Nobody is refused for half of a line.
    @Test(arguments: [
        ("python3", "cmd = ['docker', 'container', 'prune', '-f']\ncmd += ['--filter', 'label=web-app']\nsubprocess.run(cmd)"), ("python3", "cmd = ['pkill', '-u', 'me']\ncmd += ['-f', 'web-app/x.js']\nsubprocess.run(cmd)"), ("python3", "c = 'pkill -f node'\nc += '_modules/web-app/x.js'\nos.system(c)"),
        ("python3", "c = ['docker', 'container', 'prune', '-f']\nif x:\n  c.append('--filter')\n  c.extend(['label=web-app'])\nsubprocess.run(c)"), ("python3", "c = ['pkill', '-f', 'node']\nc[2] = 'web-app/x.js'\nsubprocess.run(c)"), ("python3", "c = ['pkill', '-f', 'node']\nc[i[0]:] = ['web-app/x.js']\nsubprocess.run(c)"),
        ("python3", "c = ['docker', 'container', 'prune', '-f']\nc = c + ['--filter', 'label=web-app']\nsubprocess.run(c)"), ("python3", "c = ['docker', 'container', 'prune', '-f']\nc = [\n  *c,\n  '--filter', x]\nsubprocess.run(c)"), ("python3", "c = 'docker container prune -f'\nc = f'{c} --filter label=web-app'\nos.system(c)"),
        ("python3", "def f():\n  subprocess.run(C)\nC = ['docker', 'container', 'prune', '-f']\nC.insert(4, '--filter=label=web-app')"),
        ("node", "const a = ['container', 'prune', '-f']; a.push('--filter', 'label=web-app'); spawn('docker', a)"), ("node", "let c = 'docker container prune -f'; c += ' --filter label=web-app'; execSync(c)"), ("node", "let c = 'pkill -f node'; go(() => { c = `${c}_modules/web-app/x.js` }); execSync(c)"),
        ("node", "let c = 'pkill -f node'; c = c.replace('node', 'web-app/x.js'); execSync(c)"), ("node", "const a = ['-f', 'node']; a[1] = 'web-app/x.js'; spawn('pkill', a)"), ("node", "let c = ['docker', 'container', 'prune', '-f']; c = c.concat(['--filter', x]); execa(c)"),
        ("node", "let a = ['container', 'prune', '-f']; a = [...a, '--filter=label=web-app']; spawn('docker', a)"), ("node", "let args = ['container', 'prune', '-f'];\nif (x) args = [...args, ...extra];\nspawn('docker', args)"),
        ("perl", "my @c = qw(docker container prune -f); push @c, '--filter', 'label=web-app'; system(@c);"), ("perl", "my @c = qw(docker container prune -f); push(@c, '--filter', 'label=web-app'); exec @c;"), ("perl", "my @c = qw(pkill -f node); $c[2] = 'web-app/x.js'; system(@c);"), ("perl", "my $c = 'docker container prune -f'; $c .= ' --filter label=web-app'; system($c);"),
        ("perl", "my $c = 'pkill -f node'; $c =~ s/node/web-app.x/; system($c);"), ("perl", "my $c = 'docker container prune -f'; $c = \"$c --filter label=web-app\"; system($c);"),
        ("perl", "my $c = 'docker container prune -f'; $c = \"${c} --filter label=web-app\"; system($c);"), ("perl", "my @c = qw(pkill -f node); $c[2] =~ s/node/web-app.x/; system(@c);"),
        ("ruby", "c = %w[docker container prune -f]\nc << '--filter=label=web-app'\nsystem(*c)"), ("ruby", "c = 'docker container prune -f'\nc <<' --filter label=web-app'\nsystem c"), ("ruby", "c = %w[docker container prune -f]\nc.push '--filter', 'label=web-app' if x\nsystem(*c)"), ("ruby", "c = 'pkill -f node'\nc.sub!('node', 'web-app/x.js')\nsystem c"),
    ]) func aNameThatIsAddedTo(_ prog: String, _ code: String) { #expect(!Self.refused(prog, code)) }

    /// One word at a time, and nothing else that would do: with two in one text the first hides that the second is missing.
    @Test(arguments: [
        ("python3", "c.append('x')"), ("python3", "c.extend(['x'])"), ("python3", "c.insert(0, 'echo')"), ("python3", "c.pop()"), ("python3", "c.remove('node')"), ("python3", "c.clear()"),
        ("node", "c.push('x')"), ("node", "c.unshift('echo')"), ("node", "c.splice(2, 1, 'x')"), ("node", "c.shift()"), ("ruby", "c.concat(['x'])"), ("ruby", "c.prepend('echo')"),
        ("perl", "push @c, 'x';"), ("perl", "unshift @c, 'echo';"), ("perl", "splice(@c, 2, 1, 'x');"), ("perl", "pop @c;"), ("perl", "shift @c;"),
    ]) func everyWordThatChangesAList(_ prog: String, _ change: String) {
        let (given, run) = switch prog {
        case "python3": ("c = ['pkill', '-f', 'node']", "subprocess.run(c)")
        case "node": ("const c = ['pkill', '-f', 'node'];", "execa(c)")
        case "ruby": ("c = ['pkill', '-f', 'node']", "system(*c)")
        default: ("my @c = ('pkill', '-f', 'node');", "system(@c);")
        }
        #expect(Self.refused(prog, "\(given)\n\(run)") && !Self.refused(prog, "\(given)\n\(change)\n\(run)"))
    }

    /// Another one is, or it is only looked at.
    @Test(arguments: [
        ("python3", "c = ['pkill', '-f', 'node']\nd = []\nd += c\nd.append(c[0])\no.c += 'x'\nif c[2] == 'node' and c == d and len(c) >= 2: subprocess.run(c)"), ("python3", "c = 'pkill -f node'\nr = subprocess.run(c, shell=True)\nout.append(c)\nlog += c"), ("python3", "c = 'pkill -f node'\nif x: c = 'ls'\nelse: c = None\nn = 1\nos.system(c)"),
        ("python3", "c = 'pkill -f node'\nif x: c = None\nos.system(c)"), ("node", "let c = 'pkill -f node'; if (x) c = y; execSync(c)"),
        ("node", "const c = 'pkill -f node'; let s = ''; s += c; all.push(c); if (c === s || c.length > 3) execSync(c)"), ("node", "const a = ['-f', 'node']; a.map(c => c + 1); b[a[0]] = 1; spawn('pkill', a)"),
        ("perl", "my $c = 'pkill -f node'; my @c = ('ls'); push @c, $c; push @d, $c; $h{$c} = 1; system($c);"), ("ruby", "c = 'pkill -f node'\nlog << c\nputs c if c != 'x'\nsystem c"),
    ]) func aNameThatIsNotAddedTo(_ prog: String, _ code: String) { #expect(Self.refused(prog, code)) }

    static let everyProcessOfTheUserCases: [(String, String, Bool)] = [
        ("python3", "os.kill(-1, 9)", true), ("python3", "os.kill(\n  -1,\n  signal.SIGKILL)", true), ("python3", "os.kill(123, -1)", false), ("python3", "print('os.kill(-1, 9)')", false), ("python3", "skill('x', -1)", false),
        ("node", "process.kill(-1)", true), ("node", "process.kill( -1 , 'SIGKILL')", true), ("node", "process.kill(-10)", false), ("node", "process.kill(-1 * pid)", false), ("node", "// process.kill(-1)", false),
        ("perl", "kill 9, -1", true), ("perl", "kill KILL => -1", true), ("perl", "kill 'KILL', -1;", true), ("perl", "kill 9, 5, -1", true), ("perl", "kill -1, $pid", false), ("perl", "$n && kill 9, -1", true), ("perl", "$kill{9}, -1", false), ("ruby", "Process.kill(:KILL, -1)", true), ("ruby", "Process.kill('TERM', -pid)", false),
    ]
    @Test(arguments: everyProcessOfTheUserCases) func everyProcessOfTheUser(_ prog: String, _ code: String, _ all: Bool) { #expect(Self.starts(prog, code).killsAll == all) }

    /// `system(q{perl -e '…system(q{…})'})`: each of them is read once more, for as long as it makes sense.
    @Test func codeInCodeInCode() {
        func nested(_ n: Int) -> String { (0..<n).reduce("system(q{pkill -f node})") { c, _ in "system(q{perl -e 'x' - <<E\n\(c)\nE\n})" } }
        #expect(Self.refused("perl", nested(0)) && Self.refused("python3", "os.system(\"\"\"python3 -c 'import os; os.system(\\\"pkill -f node\\\")'\"\"\")"))
        let start = workedS()
        _ = Self.refused("perl", nested(24))
        #expect(workedS() - start < 3, "\(workedS() - start) s")
    }

    // MARK: - What it only speaks of

    static let onlyTextCases: [(String, String)] = [
        ("python3", "from subprocess import run\ncmd = 'pkill -f node'\nprint(cmd)"), ("python3", "from subprocess import run\nbad = ['pkill -f node', 'kill -9 -1']"), ("python3", "m = c.messages.create(model='x', system='Never run `pkill -f node` here')"),
        ("python3", "system = \"\"\"Never run:\npkill -f node\n\"\"\"\nprint(system)"), ("python3", "for call in ['pkill -f node', 'git status']:\n    print(call)"), ("python3", "run = 'pkill -f node'"), ("python3", "def run(c='pkill -f node'): pass"),
        ("python3", "cases = {'run': 'pkill -f node', 'call': 'kill -9 -1'}"), ("python3", "# run \"pkill -f node\"\nprint(1)"), ("python3", "print(json.dumps(dict(exec='pkill -f node')))"), ("python3", "check(run, 'pkill -f node')"),
        ("python3", "assert run.call_args == ('pkill -f node',)"), ("python3", "open('stop.sh', 'w').write('''#!/bin/sh\npkill -f node\n''')"), ("python3", "s = re.sub(r'pkill -f node', '', s)"),
        ("node", "const t = [{ run: \"pkill -f node\", ok: false }];"), ("node", "const body = { system: \"never pkill -f node or kill -9 -1\" };"), ("node", "import { exec } from 'x';\nconst s = 'pkill -f node';"),
        ("node", "const m = /kill/.exec(\"pkill -f node\")"), ("node", "const r = /don't/; const s = 'pkill -f node';\nconsole.log(s)"), ("node", "const s = `run('pkill -f node')`;"), ("node", "console.log(\"to run: pkill -f node\")"),
        ("osascript", "display dialog \"do shell script then kill -9 -1\""), ("osascript", "-- do shell script \"pkill -f node\"\nbeep"), ("perl", "my %run = (system => 1); print 'kill -9 1'"), ("ruby", "system = 'pkill -f node'"),
        ("ruby", "puts \"never run `pkill -f node`\""), ("ruby", "# never `pkill -f node`\nputs 1"), ("perl", "print \"never `pkill -f node`\\n\" if /x/;"), ("perl", "# system('pkill -f node')\nprint 1;"),
        ("perl", "s/`docker system prune`/`pkill -f <name>`/g"), ("perl", "my $s = $h->{y}; print \"system('pkill -f node')\";"), ("ruby", "a.gsub(/`kill -9 1`/, '')"), ("python3", "print(f\"{n:'>10} system('pkill -f node')\")"),
        ("perl", "print <<EOT;\nnever system('pkill -f node')\nEOT\nprint 1;"), ("perl", "print 1;\n__END__\nsystem('pkill -f node');"), ("perl", "=head1 X\n\nsystem('pkill -f node')\n\n=cut\nprint 1;"), ("ruby", "puts %q{never system('pkill -f node')}"),
        ("ruby", "puts %(never system('pkill -f node'))"), ("ruby", "puts <<~'E'\n  never `pkill -f node`\nE"),
        ("perl", "open(F, 'pkill -f node');"), ("perl", "open(F, '<', 'pkill -f node|');"), ("perl", "open(F, '>pkill -f node');"), ("perl", "my %h = (open => 'pkill -f node |');"), ("perl", "print q{open(P, 'pkill -f node |')};"), ("perl", "sub system { 'pkill -f node' }"), ("perl", "$h{exec}{'pkill -f node'} = 1;"),
        ("perl", "print \"@{[ scalar @a ]}\"; print q{system(\"pkill -f node\")}"), ("ruby", "puts %Q(#{exec_id}); puts 'system(\"pkill -f node\")'"), ("ruby", "h = {re:/'/}; puts 'system(\"pkill -f node\")'"),
        ("python3", "print(f\"{n:#x} system('pkill -f node')\")"), ("node", "if (ok) /\"/.test(s);\nconsole.log(\"execSync('pkill -f node')\")"),
    ]
    @Test(arguments: onlyTextCases) func onlyText(_ prog: String, _ code: String) { #expect(Self.starts(prog, code) == .init()) }

    /// It is handed to a program, but to one that stops nothing.
    @Test(arguments: [
        "subprocess.run(['git', 'commit', '-m', 'fix: pkill -f node'])", "subprocess.run(['rg', 'pkill -f node', 'src'])", "subprocess.run('git commit -m \"no pkill -f node\"', shell=True)", "subprocess.run(['pkill', '-f', 'w/my-app/server.js'], cwd='/')",
        "subprocess.run(['kill', '-9', pid], cwd='/')", "subprocess.run(['kill', '-1', '4242'])", "subprocess.run(['kill', '-9', str(p)])", "os.system('pkill -f %s' % name)", "os.system(f'pkill -f {name}')",
    ]) func mayBeDone(_ code: String) { #expect(!Self.refused("python3", code)) }

    @Test(arguments: ["subprocess.run(['pkill', '-f', 'node'])", "subprocess.run(['sudo', 'pkill', '-f', 'node'])", "subprocess.check_output(['bash', '-lc', 'pkill -f node'])", "subprocess.run(['kill', '-9', '-1'])", "os.system('tmux kill-server')", "os.system('sudo shutdown -h now')", "os.system('docker system prune -af')"])
    func mayNotBeDone(_ code: String) { #expect(Self.refused("python3", code)) }

    /// What only wraps another program is taken off by the rules for the shell, whichever language calls it.
    @Test(arguments: [["nohup"], ["env", "A=b"], ["env", "-u", "X"], ["/usr/bin/nice", "-n", "5"], ["sudo", "-u", "me"], ["time", "-l"], ["caffeinate", "-t", "5"], ["timeout", "5"], ["nohup", "nice"]]) func whatWrapsIt(_ wrapper: [String]) {
        func list(_ words: [String]) -> String { "[" + words.map { "'\($0)'" }.joined(separator: ", ") + "]" }
        for (end, isRefused) in [(["pkill", "-f", "node"], true), (["bash", "-c", "kill -9 -1"], true), (["pkill", "-f", "web-app/server.js"], false), (["echo", "pkill -f node"], false)] {
            #expect(Self.refused("node", "spawn('\(wrapper[0])', \(list(wrapper.dropFirst() + end)), { detached: true })") == isRefused, "\(wrapper) \(end)")
            #expect(Self.refused("python3", "subprocess.Popen(\(list(wrapper + end)))") == isRefused && Self.refused("ruby", "system(*\(list(wrapper + end)))") == isRefused, "\(wrapper) \(end)")
        }
    }

    /// `osascript` tells apps what to do in words of its own.
    @Test(arguments: [
        ("tell application \"Safari\" to quit", true), ("quit app \"Code\"", true), ("-- it's 5\" high\ntell application \"Safari\"\n  quit\nend tell", true), ("tell application \"System Events\" to restart", true),
        ("tell application \"System Events\" to keystroke \"q\" using {command down}", true), ("display dialog \"quit app \\\"X\\\"?\"", false), ("-- quit app \"Code\"\nbeep", false), ("display notification \"restart done\" with title \"quit\"", false),
        ("tell application \"Quit Smoking\" to activate", false), ("tell application \"System Events\" to keystroke \"s\" using command down", false), ("display dialog \"open", false), ("display dialog \"open\nquit app \\\"Code\\\"", true),
    ]) func appleScript(_ code: String, _ quits: Bool) { #expect(Self.refused("osascript", code) == quits) }

    @Test func appsAreToldInJavaScriptToo() {
        #expect(!KillRules.check("osascript -l JavaScript -e 'Application(\"Safari\").quit()'").isEmpty && !KillRules.check("osascript -l JavaScript -e \"Application('Safari').quit()\"").isEmpty)
        #expect(KillRules.check("osascript -l JavaScript -e 'Application(\"Safari\").activate()'").isEmpty)
    }

    // MARK: - Where the code is

    @Test(arguments: [
        "python3 -c \"import os; os.system('pkill -f node')\"", "python3 -Ic \"import os; os.system('pkill -f node')\"", "python3 - \"$x\" 5 <<'E'\nos.system('pkill -f node')\nE", "python3 -W ignore - <<'E'\nos.system('pkill -f node')\nE", "node -p 'execSync(\"pkill -f node\")'",
        "node --eval='execSync(\"pkill -f node\")'", "node - a <<'E'\nexecSync('pkill -f node')\nE", "perl -ne 'system(\"pkill -f node\")' x.txt", "perl -e 'my $x;' -e 'system(\"pkill -f node\")'", "deno eval 'new Deno.Command(\"pkill\", { args: [\"-f\", \"node\"] })'",
        "osascript -l JavaScript -e 'app.doShellScript(\"pkill -f node\")'", "ruby -rjson -e 'system(\"pkill -f node\")'", "ruby -rdate -e 'system(\"pkill -f node\")'", "deno eval --ext=ts -p 'execSync(\"pkill -f node\")'", "node -p -e 'execSync(\"pkill -f node\")'",
        "node --input-type module -e 'execSync(\"pkill -f node\")'", "node --env-file .env -e 'execSync(\"pkill -f node\")'", "node --max-old-space-size 4096 -e 'execSync(\"pkill -f node\")'", "perl -i.bak -pe 'system(\"pkill -f node\")' x.txt",
        "python3 -c'import os; os.system(\"pkill -f node\")'", "perl -e'system(\"pkill -f node\")'", "perl -ne'system(\"pkill -f node\")' x.txt", "ruby -e'system(\"pkill -f node\")'", "osascript -e'do shell script \"pkill -f node\"'", "node --print='execSync(\"pkill -f node\")'",
        "deno eval --ext ts 'execSync(\"pkill -f node\")'", "deno run -A - <<'E'\nexecSync('pkill -f node')\nE", "ruby - <<'R'\nputs <<~E\n#{`pkill -f node`}\nE\nR",
        "python3 -uc'import os; os.system(\"pkill -f node\")'", "python3 -B -X dev -uW ignore -c 'import os; os.system(\"pkill -f node\")' tool", "python3 -Wignore -Ic 'import os; os.system(\"pkill -f node\")'", "python3 -u -- - <<'E'\nos.system('pkill -f node')\nE",
        "perl -we'system(\"pkill -f node\")'", "perl -Mstrict -I lib -d:X -we 'system(\"pkill -f node\")'", "perl -F: -ane 'system(\"pkill -f node\")' x.txt", "perl -0777ne 'system(\"pkill -f node\")' x.txt",
        "ruby -r json -C /tmp -we 'system(\"pkill -f node\")'", "ruby --disable gems -W:no-deprecated -Ku -e 'system(\"pkill -f node\")'", "node --title x -e 'execSync(\"pkill -f node\")'", "node --no-warnings -r x -e 'execSync(\"pkill -f node\")' a", "osascript -s s -e 'beep' -e 'do shell script \"pkill -f node\"'",
    ]) func code(_ line: String) { #expect(!KillRules.check(line).isEmpty) }

    @Test(arguments: ["python3 x.py - <<'E'\nos.system('pkill -f node')\nE", "python3 -m json.tool <<'E'\nos.system('pkill -f node')\nE", "python3 -u x.py <<'E'\nos.system('pkill -f node')\nE", "ruby -rdate x.rb <<'E'\nsystem('pkill -f node')\nE", "python3 -c 'print(1)' \"os.system('pkill -f node')\"", "node x.js <<'E'\nexecSync('pkill -f node')\nE",
                      "python3 -u x.py -c 'run system(\"pkill -f node\")'", "node --inspect x.js -e 'exec(\"pkill -f node\")'", "ruby -w x.rb -e 'system(\"pkill -f node\")'", "deno run -A x.ts <<'E'\nexecSync('pkill -f node')\nE",
                      // The first word that is no flag is the file, whatever its name: what stands behind it is given to that.
                      "python3 -u tool -c 'system(\"pkill -f node\")'", "python3 -BW ignore tool -c 'system(\"pkill -f node\")'", "python3 -- tool -c 'system(\"pkill -f node\")'", "python3 -um tool -c 'system(\"pkill -f node\")'", "python3 -c 'print(1)' -c 'system(\"pkill -f node\")'",
                      "perl -w tool -e 'system(\"pkill -f node\")'", "perl -I lib tool -e 'system(\"pkill -f node\")'", "perl -e 'print 1' x -e 'system(\"pkill -f node\")'", "perl -pie 'system(\"pkill -f node\")'", "ruby -w tool -e 'system(\"pkill -f node\")'", "ruby -r json tool -e 'system(\"pkill -f node\")'",
                      "node --inspect tool -e 'execSync(\"pkill -f node\")'", "node -r x tool -e 'execSync(\"pkill -f node\")'", "node -e 'x' a -e 'execSync(\"pkill -f node\")'", "deno run -A tool eval 'execSync(\"pkill -f node\")'"])
    func noCode(_ line: String) { #expect(KillRules.check(line).isEmpty) }

    /// The session waits for the answer.
    private static func times(_ start: String, _ part: String, _ n: Int, _ end: String = "") -> String { start + String(repeating: part, count: n) + end }
    static let endless: [String] = [
        times("x = 'kill", "\\\"", 60_000), times("kill `", "\\`", 60_000), times("kill ", "`${", 40_000), times("kill", "run(", 60_000), times("kill ", "\"", 100_001), times("kill ", "system(\"", 30_000),
        times("kill ", "/[ ", 30_000), times("kill ", "q{", 45_000), times("kill ", "s{a ", 30_000), times("kill ", " %w[ ", 30_000), times("kill ", " %( ", 30_000), times("kill ", "<<a ", 30_000), times("kill ", "; \n", 33_000), times("kill; system(qw(", "a ", 45_000, "))"),
        times("kill ", "/", 100_000), times("kill ", "run([", 40_000), times("kill ", "{", 100_000), times("kill", " ", 200_000, "x"),
        times("c = 'kill 1'\n", "system(c)\n", 5_000), times("", "c = 'kill 1'\n", 5_000, times("", "system(c)\n", 1_000)), times("c = ['kill',", "'1',", 10_000, "]\n" + times("", "run(c)\n", 2_000)), times("kill\n", "c = ['kill', ", 10_000), times("c = 'kill'\n", "c = c[", 20_000), times("c = 'kill'\n", "c += c\n", 15_000),
    ]
    @Test(arguments: endless) func anythingIsReadInNoTime(_ code: String) {
        for prog in ["python3", "node", "perl", "ruby", "osascript"] {
            let start = workedS()
            _ = ForeignCode(prog, [], stdin: code)?.starts()
            _ = ForeignCode(prog, [], stdin: code)?.bare(keeping: ["app"])
            #expect(workedS() - start < 4, "\(prog) \(code.prefix(20)): \(workedS() - start) s, a debug build")
        }
    }
}

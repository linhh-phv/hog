import Foundation
import Testing
@testable import HogCore

/// Which programs hold something open outside this machine, and which need it to be calm. The bundled data, made-up command lines.
@Suite struct KnownProgramsTests {
    static func bundled(_ list: String) -> KnownPrograms { .load(DataSource(bundledDirectory: DataSource.standard(list).bundledDirectory, localDirectory: nil)) }
    let work = Self.bundled("outside"), calm = Self.bundled("calm")

    func says(_ name: String, _ line: String) -> Bool? { work.matches(name: name) { line.split(separator: " ").map(String.init) } }
    func isTest(_ name: String, _ line: String) -> Bool? { calm.matches(name: name) { line.split(separator: " ").map(String.init) } }

    @Test func dataLoadsWithoutWarnings() { #expect(work.warnings.isEmpty && calm.warnings.isEmpty, "\(work.warnings) \(calm.warnings)") }

    @Test(arguments: [
        ("java", "/opt/jdk/bin/java -classpath /home/me/.maestro/lib/* maestro.cli.AppKt --device 65EE9AEC test --debug-output /tmp/x e2e/login.yaml"), ("java", "java maestro.cli.AppKt test ."),
        ("xcodebuild", "xcodebuild test-without-building -xctestrun app.xctestrun -destination id=65EE9AEC"), ("xcodebuild", "xcodebuild -scheme App test"),
        ("adb", "adb -s serial shell am instrument -w com.example.test/androidx.test.runner.AndroidJUnitRunner"),
        ("node", "node /home/me/web-app/node_modules/.bin/playwright test --project=chromium"), ("node", "node /home/me/web-app/node_modules/@playwright/test/cli.js test"),
        ("node", "node /home/me/web-app/node_modules/cypress/bin/cypress run"), ("node", "node node_modules/.bin/detox test -c ios"), ("node", "node node_modules/.bin/wdio run wdio.conf.js"),
        ("java", "java -classpath gradle-wrapper.jar org.gradle.wrapper.GradleWrapperMain :app:connectedDebugAndroidTest --info"),
        ("dart", "dart --packages=/opt/flutter/packages.json /opt/flutter/bin/cache/flutter_tools.snapshot test integration_test/login_test.dart"), ("dart", "dart /opt/flutter/bin/cache/flutter_tools.snapshot drive --target=x"),
        ("node", "node node_modules/.bin/wdio wdio.conf.ts"), ("hyperfine", "hyperfine ./app"), ("xctrace", "xctrace record --template Time"), ("cargo", "cargo bench"), ("go", "go test -bench=. ./..."), ("go", "go test -run NONE -bench . ./..."),
        ("node", "node /home/me/web-app/node_modules/vitest/vitest.mjs bench"), ("deno", "deno bench"),
    ]) func theseNeedAMachineThatIsCalm(name: String, line: String) { #expect(isTest(name, line) == true, "\(line)") }

    @Test(arguments: [
        ("java", "java -classpath /home/me/.maestro/lib/* maestro.cli.AppKt hierarchy"), ("java", "java -jar gradle-wrapper.jar test"), ("java", "java org.gradle.launcher.daemon.bootstrap.GradleDaemon 8.10"),
        ("java", "java org.gradle.wrapper.GradleWrapperMain assembleDebug"), ("dart", "dart /opt/flutter/bin/cache/flutter_tools.snapshot test test/a_test.dart"),
        // Somebody sits in front of these, perhaps all day.
        ("node", "node /home/me/web-app/node_modules/.bin/playwright test --ui"), ("node", "node /home/me/web-app/node_modules/cypress/bin/cypress open"), ("java", "java maestro.cli.AppKt studio"),
        ("xcodebuild", "xcodebuild -scheme App build"), ("xcodebuild", "xcodebuild -scheme AppTests build-for-testing"), ("adb", "adb logcat"), ("adb", "adb shell dumpsys meminfo"),
        ("node", "node /home/me/web-app/node_modules/jest/bin/jest.js src"), ("node", "node /home/me/web-app/node_modules/.bin/playwright install"), ("node", "node /home/me/playwright/scripts/build.js test"),
        ("node", "node /home/me/web-app/node_modules/vitest/vitest.mjs run"), ("cargo", "cargo build"), ("go", "go test ./..."), ("deno", "deno test"), ("swift", "swift test"),
    ]) func theseDoTheirWorkOnABusyMachineToo(name: String, line: String) { #expect(isTest(name, line) == false, "\(line)") }

    @Test(arguments: [
        ("psql", "psql postgresql://me@db.example.com:5432/app -f change.sql"), ("psql", "psql -h localhost -p 6543 app"),
        ("supabase", "supabase db push --include-all"), ("supabase", "supabase --workdir app functions deploy hello --use-api"), ("supabase", "supabase db query --linked update t set a=1"),
        ("docker", "docker exec -i db psql -U me app"), ("docker", "docker compose exec -T db mysql app"),
        ("node", "node /opt/node_modules/firebase-tools/lib/bin/firebase.js deploy"), ("node", "node /home/me/web-app/node_modules/.bin/wrangler d1 execute app --remote --file change.sql"),
        ("node", "node /home/me/web-app/node_modules/typeorm/cli.js migration:run -d dist/source.js"), ("node", "node /home/me/web-app/node_modules/.bin/knex migrate:latest"),
        ("node", "node --env-file .env node_modules/.bin/drizzle-kit migrate"), ("node", "node -r fs node_modules/.bin/prisma migrate deploy"),
        ("python3.12", "python3.12 manage.py migrate --noinput"), ("python3.12", "python3.12 /opt/bin/alembic upgrade head"), ("python3.12", "python3.12 -m alembic upgrade head"), ("ruby", "ruby bin/rails db:migrate"),
        ("terraform", "terraform apply -auto-approve"), ("ssh", "ssh me@server.example.com ./migrate.sh"), ("ssh", "ssh -p 22 -o BatchMode=yes me@server.example.com psql -N -c x"), ("scp", "scp dist.tgz me@server.example.com:/srv/web"),
    ]) func theseHoldSomethingOpen(name: String, line: String) { #expect(says(name, line) == true, "\(line)") }

    @Test(arguments: [
        ("supabase", "supabase start"), ("supabase", "supabase functions serve"), ("supabase", "supabase db diff"), ("supabase", "supabase link --project-ref x"),
        // They arrive whole or not at all, and often have a build or all the tests under them.
        ("git", "git push origin main"), ("node", "npm publish"), ("node", "node /opt/lib/node_modules/vercel/dist/index.js deploy --prod"), ("rsync", "rsync -a dist/ me@server.example.com:/srv/web"),
        ("ssh", "ssh git@example.com git-receive-pack 'me/web-app.git'"), ("ssh", "ssh -o SendEnv=GIT_PROTOCOL git@example.com git-upload-pack 'me/web-app.git'"),
        ("ssh", "ssh me@server.example.com rsync --server -logDtpre.iLsfxCIvu . /srv/web"), ("ssh", "ssh -s -- server.example.com sftp"),
        ("ssh", "ssh -N -L 5432:db:5432 me@server.example.com"), ("ssh", "ssh -tt -p 22 me@server.example.com"),
        ("docker", "docker exec -it web sh"), ("docker", "docker build -t web ."),
        ("node", "node /home/me/web-app/node_modules/jest/bin/jest.js src"), ("node", "node"), ("node", "node --version"),
        ("node", "node /home/me/psql/node_modules/jest/bin/jest.js deploy"), ("node", "node scripts/mysql.test.js"), ("node", "node scripts/run.js psql"),
        ("node", "node /home/me/web-app/node_modules/typeorm/cli.js migration:generate src/next"), ("python3.12", "python3.12 manage.py runserver"),
        ("python3.12", "python3.12 manage.py test"), ("ruby", "ruby bin/rails server"), ("tail", "tail -f /var/log/psql/deploy.log"),
    ]) func theseAreOrdinaryCommands(name: String, line: String) { #expect(says(name, line) == false, "\(line)") }

    @Test func aToolThatWritesOverItsOwnArguments() {
        #expect(work.matches(name: "node") { ["prisma migrate deploy"] } == true)
        #expect(work.matches(name: "node") { ["npm run build"] } == false)
    }

    /// The files that come with hog are not there.
    @Test func withoutItsDataTheMostImportantOnesStillCount() {
        let none = DataSource(bundledDirectory: nil, localDirectory: nil), bare = KnownPrograms.load(none, otherwise: ["psql", "supabase"])
        #expect(bare.matches(name: "psql") { ["psql", "app"] } == true && bare.matches(name: "supabase") { ["supabase", "db", "push"] } == true)
        #expect(KnownPrograms.load(none).matches(name: "psql") { ["psql", "app"] } == false)
    }

    @Test func notKnownYetIsNotNo() {
        #expect(work.matches(name: "node") { nil } == nil && work.matches(name: "ssh") { nil } == nil, "just starting: asked again at the next look")
        #expect(work.matches(name: "sleep") { nil } == false)
    }
}

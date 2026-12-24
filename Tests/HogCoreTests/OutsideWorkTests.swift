import Foundation
import Testing
@testable import HogCore

/// Which programs hold something open outside this machine. The bundled data, made-up command lines.
@Suite struct OutsideWorkTests {
    let work = OutsideWork.load(DataSource(bundledDirectory: DataSource.standard("outside").bundledDirectory, localDirectory: nil))

    func says(_ name: String, _ line: String) -> Bool? { work.matches(name: name) { line.split(separator: " ").map(String.init) } }

    @Test func dataLoadsWithoutWarnings() { #expect(work.warnings.isEmpty, "\(work.warnings)") }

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
        let bare = OutsideWork.load(DataSource(bundledDirectory: nil, localDirectory: nil))
        #expect(bare.matches(name: "psql") { ["psql", "app"] } == true && bare.matches(name: "supabase") { ["supabase", "db", "push"] } == true)
    }

    @Test func notKnownYetIsNotNo() {
        #expect(work.matches(name: "node") { nil } == nil && work.matches(name: "ssh") { nil } == nil, "just starting: asked again at the next look")
        #expect(work.matches(name: "sleep") { nil } == false)
    }
}

import Foundation
import Testing
@testable import HogCore

/// Which programs change something outside this machine. The bundled data, made-up command lines.
@Suite struct OutsideWorkTests {
    let work = OutsideWork.load(DataSource(bundledDirectory: DataSource.standard("outside").bundledDirectory, localDirectory: nil))

    func says(_ name: String, _ line: String) -> Bool? { work.matches(name: name) { line.split(separator: " ").map(String.init) } }

    @Test func dataLoadsWithoutWarnings() { #expect(work.warnings.isEmpty, "\(work.warnings)") }

    @Test(arguments: [
        ("psql", "psql postgresql://me@db.example.com:5432/app -f change.sql"), ("psql", "psql -h localhost -p 6543 app"),
        ("supabase", "supabase db push --include-all"), ("supabase", "supabase --workdir app functions deploy hello --use-api"),
        ("git", "git push origin main"), ("git", "git -C repo push"), ("git", "git pack-objects --all-progress-implied --revs --stdout"), ("git-remote-https", "git-remote-https origin https://example.com/me/web-app.git"),
        ("node", "node /opt/lib/node_modules/vercel/dist/index.js deploy --prod"), ("node", "node /home/me/web-app/node_modules/.bin/wrangler deploy"),
        ("node", "node /opt/node_modules/eas-cli/bin/run submit -p ios"), ("node", "node /opt/bin/eas build --profile production"),
        ("python3.12", "python3.12 /opt/bin/twine upload dist/*"), ("terraform", "terraform apply -auto-approve"),
        ("ssh", "ssh me@server.example.com ./migrate.sh"), ("rsync", "rsync -a dist/ me@server.example.com:/srv/web"),
    ]) func theseAreNotInterrupted(name: String, line: String) { #expect(says(name, line) == true, "\(line)") }

    @Test(arguments: [
        ("supabase", "supabase start"), ("supabase", "supabase functions serve"), ("supabase", "supabase db diff"),
        ("git", "git fetch origin"), ("git", "git log --grep push-notifications"),
        ("node", "node /opt/node_modules/vercel/dist/index.js dev"), ("node", "node /opt/node_modules/eas-cli/bin/run build --local --platform ios"),
        ("node", "node /home/me/web-app/node_modules/jest/bin/jest.js src"), ("node", "node"), ("node", "node --version"),
        ("node", "node /home/me/vercel/node_modules/jest/bin/jest.js deploy"), ("node", "node scripts/mysql.test.js"),
        ("ssh", "ssh -N -L 5432:db:5432 me@server.example.com"), ("rsync", "rsync -a src/ /tmp/copy/"), ("tail", "tail -f /var/log/vercel/deploy.log"),
    ]) func theseAreOrdinaryCommands(name: String, line: String) { #expect(says(name, line) == false, "\(line)") }

    @Test func aToolThatWritesOverItsOwnArguments() {
        #expect(work.matches(name: "node") { ["npm publish --access public"] } == true)
        #expect(work.matches(name: "node") { ["npm run build"] } == false)
    }

    /// The files that come with hog are not there.
    @Test func withoutItsDataTheMostImportantOnesStillCount() {
        let bare = OutsideWork.load(DataSource(bundledDirectory: nil, localDirectory: nil))
        #expect(bare.matches(name: "psql") { ["psql", "app"] } == true && bare.matches(name: "supabase") { ["supabase", "db", "push"] } == true)
    }

    @Test func notKnownYetIsNotNo() {
        #expect(work.matches(name: "node") { nil } == nil && work.matches(name: "git") { nil } == nil, "just starting: asked again at the next look")
        #expect(work.matches(name: "sleep") { nil } == false)
    }
}

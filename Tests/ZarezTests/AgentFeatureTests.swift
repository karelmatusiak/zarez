import XCTest
import SwiftUI
import AppKit
@testable import Zarez

/// Vykreslené obrázky k prohlédnutí (ZAREZ_RENDER_DIR, jinak dočasná složka).
private let out = TestEnv.renders("AgentFeatureTests")

@MainActor
private func png<V: View>(_ view: V, _ name: String, scale: CGFloat = 2) throws {
    let r = ImageRenderer(content: view.environment(\.colorScheme, .dark))
    r.scale = scale
    let cg = try XCTUnwrap(r.cgImage)
    try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
    try XCTUnwrap(NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:]))
        .write(to: out.appendingPathComponent("\(name).png"))
}

final class LimitForecastTests: XCTestCase {
    typealias L = UsageMonitor.Limit
    let now = Date(timeIntervalSince1970: 1_800_000_000)

    func testRecentRate() {
        // 5h okno, za posledních 40 minut z 40 % na 60 % → 0,5 %/min → zbývajících 40 % za 80 minut.
        let lim = L(label: "5h", usedPercent: 60, resetsAt: now.addingTimeInterval(3 * 3600))
        let samples = [(now.addingTimeInterval(-40 * 60), 40.0), (now.addingTimeInterval(-20 * 60), 50.0), (now, 60.0)]
            .map { (date: $0.0, used: $0.1) }
        let at = UsageMonitor.forecast(samples: samples, limit: lim, now: now)
        XCTAssertEqual(at?.timeIntervalSince(now) ?? 0, 80 * 60, accuracy: 1)
    }

    func testIdleMeansNoForecast() {
        let lim = L(label: "5h", usedPercent: 60, resetsAt: now.addingTimeInterval(3 * 3600))
        let samples = [(date: now.addingTimeInterval(-50 * 60), used: 60.0), (date: now, used: 60.0)]
        XCTAssertNil(UsageMonitor.forecast(samples: samples, limit: lim, now: now))
    }

    func testResetComesFirst() {
        // Tempo by vystačilo až po obnovení → nic nehlásit.
        let lim = L(label: "5h", usedPercent: 20, resetsAt: now.addingTimeInterval(30 * 60))
        let samples = [(date: now.addingTimeInterval(-30 * 60), used: 10.0), (date: now, used: 20.0)]
        XCTAssertNil(UsageMonitor.forecast(samples: samples, limit: lim, now: now))
    }

    func testWindowAverageFallback() {
        // 7d okno, uplynuly 2 dny (≥ desetina), 40 % → 20 %/den → zbývajících 60 % za 3 dny (obnova až za 5).
        let lim = L(label: "7d", usedPercent: 40, resetsAt: now.addingTimeInterval(5 * 86_400))
        let at = UsageMonitor.forecast(samples: [], limit: lim, now: now)
        XCTAssertEqual(at?.timeIntervalSince(now) ?? 0, 3 * 86_400, accuracy: 60)
        // Brzy po začátku okna se neodhaduje.
        let early = L(label: "7d", usedPercent: 5, resetsAt: now.addingTimeInterval(6.5 * 86_400))
        XCTAssertNil(UsageMonitor.forecast(samples: [], limit: early, now: now))
    }

    func testWindowLength() {
        XCTAssertEqual(UsageMonitor.windowLength("5h"), 5 * 3600)
        XCTAssertEqual(UsageMonitor.windowLength("7d"), 7 * 86_400)
        XCTAssertNil(UsageMonitor.windowLength("x"))
    }
}

final class AgentLauncherTests: XCTestCase {
    func testEncodingMatchesClaudeFolders() {
        XCTAssertEqual(AgentLauncher.encoded("/Users/demo/Documents/zarez"), "-Users-demo-Documents-zarez")
        XCTAssertEqual(AgentLauncher.encoded("/Users/a/My Project.v2"), "-Users-a-My-Project-v2")
        XCTAssertEqual(AgentLauncher.encoded("/Users/a/Žluťoučký"), "-Users-a--lu-ou-k-")
    }

    func testScriptQuotesPath() {
        let s = AgentLauncher.script(for: .init(path: "/Users/a/it's $HOME `x`"))
        XCTAssertTrue(s.hasPrefix("#!/bin/zsh -il\n"))
        XCTAssertTrue(s.contains("cd '/Users/a/it'\\''s $HOME `x`' || exit 1\n"))
        XCTAssertTrue(s.contains("\nclaude\n"))
    }

    func testScriptRunsInShell() throws {
        // Skript skutečně přejde do složky s apostrofem a mezerou (místo `claude` jen pwd, bez interaktivního shellu).
        let dir = try TestEnv.scratch("zarez it's here", for: self)
        let body = AgentLauncher.script(for: .init(path: dir.path))
            .replacingOccurrences(of: "#!/bin/zsh -il\n", with: "")
            .replacingOccurrences(of: "clear\nclaude\nexec \"${SHELL:-/bin/zsh}\" -il\n", with: "pwd\n")
        // Pojistka: kdyby se skript změnil a náhrada nesedla, test by spustil skutečného agenta nebo interaktivní shell.
        let lines = body.components(separatedBy: "\n")
        guard !lines.contains("claude"), !lines.contains(where: { $0.hasPrefix("exec ") }) else {
            return XCTFail("Skript se změnil, test ho nespustí:\n\(body)")
        }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/zsh")
        p.arguments = ["-f", "-c", body]
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardInput = FileHandle.nullDevice
        try p.run(); p.waitUntilExit()
        let printed = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        XCTAssertEqual(printed.trimmingCharacters(in: .newlines), (dir.path as NSString).resolvingSymlinksInPath)
    }

    func testRecentProjectsAreRealFolders() throws {
        // Vymyšlený domov v dočasné složce místo skutečného ~/.claude.json (data vývojáře se nečtou):
        // CFFIXED_USER_HOME přesměruje FileManager.homeDirectoryForCurrentUser.
        let fm = FileManager.default
        var root = try TestEnv.scratch("claude-home", for: self).path
        // Zářez vynechává cesty pod /private/ a /tmp/; /private/var/… je totéž místo jako /var/….
        if root.hasPrefix("/private/var/") { root.removeFirst("/private".count) }
        try XCTSkipIf(root.hasPrefix("/private/") || root.hasPrefix("/tmp/"), "TMPDIR je pod /private nebo /tmp")
        let home = URL(fileURLWithPath: root, isDirectory: true)
        let previousHome = ProcessInfo.processInfo.environment["CFFIXED_USER_HOME"]
        setenv("CFFIXED_USER_HOME", home.path, 1)
        addTeardownBlock {
            if let previousHome { setenv("CFFIXED_USER_HOME", previousHome, 1) } else { unsetenv("CFFIXED_USER_HOME") }
        }
        guard fm.homeDirectoryForCurrentUser.path == home.path else {
            return XCTFail("Domovskou složku se nepodařilo přesměrovat – skutečný ~/.claude.json test číst nesmí")
        }

        func folder(_ relative: String) throws -> String {
            let url = home.appendingPathComponent(relative, isDirectory: true)
            try fm.createDirectory(at: url, withIntermediateDirectories: true)
            return url.path
        }
        let web = try folder("Projekty/web")
        let api = try folder("Projekty/Moje API")
        let old = try folder("Projekty/starý")
        let worktree = try folder(".claude/worktrees/web-oprava")
        let file = home.appendingPathComponent("Projekty/poznámky.txt")
        try Data("pozn".utf8).write(to: file)
        let listed = [web, api, old, worktree, file.path, "/private" + web, home.path, home.appendingPathComponent("smazaný").path]
        let config: [String: Any] = ["projects": Dictionary(uniqueKeysWithValues: listed.map { ($0, [String: Any]()) })]
        try JSONSerialization.data(withJSONObject: config).write(to: home.appendingPathComponent(".claude.json"))
        // Pořadí podle poslední relace = datum složky projektu v ~/.claude/projects.
        let now = Date()
        for (path, age) in [(web, 3600.0), (api, 600.0)] {
            let url = home.appendingPathComponent(".claude/projects/\(AgentLauncher.encoded(path))", isDirectory: true)
            try fm.createDirectory(at: url, withIntermediateDirectories: true)
            try fm.setAttributes([.modificationDate: now.addingTimeInterval(-age)], ofItemAtPath: url.path)
        }

        let projects = AgentLauncher.recentProjects()
        print("recent projects:", projects.map(\.name))
        XCTAssertEqual(projects.map(\.path), [api, web, old])
        XCTAssertEqual(AgentLauncher.recentProjects(limit: 2).map(\.name), ["Moje API", "web"])
        XCTAssertLessThanOrEqual(projects.count, 8)
        for p in projects {
            var isDir: ObjCBool = false
            XCTAssertTrue(FileManager.default.fileExists(atPath: p.path, isDirectory: &isDir) && isDir.boolValue)
            XCTAssertFalse(p.path.contains("/.claude/worktrees/"))
            XCTAssertFalse(p.path.hasPrefix("/private/"))
        }
    }
}

@MainActor
final class PhonePushTests: XCTestCase {
    override func setUpWithError() throws {
        // Nastavení jen v doméně testovacího procesu, nikdy ve skutečné doméně aplikace.
        try XCTSkipIf(Bundle.main.bundleIdentifier == "cz.zarez.app", "Neběží v testovacím procesu")
        UserDefaults.standard.set(true, forKey: "ntfyEnabled")
        UserDefaults.standard.set("zarez-testtopic123", forKey: "ntfyTopic")
        UserDefaults.standard.removeObject(forKey: "ntfyServer")
        UserDefaults.standard.set(false, forKey: "ntfyOnDone")
    }
    override func tearDown() {
        for k in ["ntfyEnabled", "ntfyTopic", "ntfyServer", "ntfyOnDone"] { UserDefaults.standard.removeObject(forKey: k) }
    }

    /// PhonePush, který nic nepošle ven (výchozí odeslání by šlo na skutečný ntfy server).
    private func offlinePush() -> PhonePush {
        let push = PhonePush()
        push.transport = { _, done in XCTFail("Test nesmí nic posílat na ntfy"); done(false) }
        push.isAway = { false }
        return push
    }

    func testTopicRules() {
        XCTAssertTrue(PhonePush.isValid(topic: "zarez-abc_123"))
        XCTAssertFalse(PhonePush.isValid(topic: ""))
        XCTAssertFalse(PhonePush.isValid(topic: "má diakritiku"))
        XCTAssertFalse(PhonePush.isValid(topic: "a/b"))
        XCTAssertFalse(PhonePush.isValid(topic: String(repeating: "a", count: 65)))
        let t = PhonePush.makeTopic()
        XCTAssertTrue(t.hasPrefix("zarez-") && t.count == 22 && PhonePush.isValid(topic: t))
        XCTAssertNotEqual(t, PhonePush.makeTopic())
    }

    func testRequest() throws {
        let r = try XCTUnwrap(PhonePush.request(server: "https://ntfy.example.org/", topic: "zarez-x", title: "Zářez",
                                                message: "Claude Code na tebe čeká · zarez", priority: 4))
        XCTAssertEqual(r.url?.absoluteString, "https://ntfy.example.org")
        XCTAssertEqual(r.httpMethod, "POST")
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: try XCTUnwrap(r.httpBody)) as? [String: Any])
        XCTAssertEqual(body["topic"] as? String, "zarez-x")
        XCTAssertEqual(body["message"] as? String, "Claude Code na tebe čeká · zarez")
        XCTAssertEqual(body["priority"] as? Int, 4)
        XCTAssertEqual(Set(body.keys), ["topic", "title", "message", "tags", "priority"])
        XCTAssertNil(PhonePush.request(server: "ftp://x", topic: "a", title: "", message: "", priority: 3))
        XCTAssertNil(PhonePush.request(server: "https://ntfy.sh", topic: "bad topic", title: "", message: "", priority: 3))
    }

    private func waitingSession(_ since: Date) -> Session {
        var s = Session(id: "s1")
        s.cwd = "/Users/a/secret-path/zarez"
        s.state = .waiting(message: "Allow rm -rf?")
        s.waitingSince = since
        return s
    }

    func testSendsOnlyWhenAwayAndStillWaiting() throws {
        let push = offlinePush()
        let since = Date()
        var session = waitingSession(since)
        var away = false
        var sent: [URLRequest] = []
        push.lookup = { _ in session }
        push.isAway = { away }
        push.transport = { r, done in sent.append(r); done(true) }

        push.track(.needsAttention(session), now: since)
        push.tick(now: since.addingTimeInterval(10))          // ještě nečeká 20 s
        push.tick(now: since.addingTimeInterval(30))          // je u Macu
        XCTAssertTrue(sent.isEmpty)
        away = true
        push.tick(now: since.addingTimeInterval(40))
        XCTAssertEqual(sent.count, 1)
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: sent[0].httpBody!) as? [String: Any])
        let message = try XCTUnwrap(body["message"] as? String)
        XCTAssertTrue(message.hasSuffix("· zarez"), message)
        XCTAssertFalse(message.contains("secret-path") || message.contains("rm -rf"), message)
        // Totéž čekání podruhé (připomínka) už nic nepošle.
        push.track(.needsAttention(session), now: since.addingTimeInterval(300))
        push.tick(now: since.addingTimeInterval(320))
        XCTAssertEqual(sent.count, 1)
        // Odpověděl jsi → nové čekání se hlídá znovu, ale když mezitím odpovíš, nic nepřijde.
        let since2 = since.addingTimeInterval(400)
        session = waitingSession(since2)
        push.track(.needsAttention(session), now: since2)
        session.state = .thinking; session.waitingSince = nil
        push.tick(now: since2.addingTimeInterval(30))
        XCTAssertEqual(sent.count, 1)
        XCTAssertTrue(push.pending.isEmpty)
    }

    func testDisabledSendsNothing() {
        UserDefaults.standard.set(false, forKey: "ntfyEnabled")
        let push = offlinePush()
        let s = waitingSession(Date())
        push.track(.needsAttention(s))
        XCTAssertTrue(push.pending.isEmpty)
    }

    func testFinishedOnlyWhenEnabled() {
        var s = Session(id: "s2"); s.cwd = "/x/proj"; s.state = .done; s.unseenSince = Date()
        let push = offlinePush()
        push.track(.finished(s))
        XCTAssertTrue(push.pending.isEmpty)
        UserDefaults.standard.set(true, forKey: "ntfyOnDone")
        var sent = 0
        push.lookup = { _ in s }; push.isAway = { true }; push.transport = { _, d in sent += 1; d(true) }
        push.track(.finished(s), now: s.unseenSince!)
        push.tick(now: s.unseenSince!.addingTimeInterval(25))
        XCTAssertEqual(sent, 1)
    }

    func testMessages() {
        let p = PhonePush.Pending(session: "x", kind: .waiting, since: Date(), agent: "Codex", project: "web")
        XCTAssertEqual(PhonePush.message(p, czech: true), "Codex na tebe čeká · web")
        XCTAssertEqual(PhonePush.message(p, czech: false), "Codex is waiting for you · web")
    }

    func testIdleDetectionRuns() {
        _ = PhonePush.userIsAway()   // jen že nespadne (výsledek závisí na tom, jestli se zrovna hýbe myš)
    }
}

@MainActor
final class GitHubTests: XCTestCase {
    let sample = """
    {"data":{"viewer":{"pullRequests":{"nodes":[
      {"number":162,"title":"Fix login","url":"https://github.com/o/dmflow/pull/162","isDraft":false,"updatedAt":"2026-11-17T10:00:00Z",
       "repository":{"nameWithOwner":"o/dmflow"},"commits":{"nodes":[{"commit":{"statusCheckRollup":{"state":"SUCCESS"}}}]}},
      {"number":160,"title":"Refactor","url":"https://github.com/o/dmflow/pull/160","isDraft":true,"updatedAt":"2026-11-16T10:00:00Z",
       "repository":{"nameWithOwner":"o/dmflow"},"commits":{"nodes":[{"commit":{"statusCheckRollup":null}}]}},
      {"number":3,"title":"CI","url":"https://github.com/o/fiopulse/pull/3","isDraft":false,"updatedAt":"2026-11-16T10:00:00Z",
       "repository":{"nameWithOwner":"o/fiopulse"},"commits":{"nodes":[{"commit":{"statusCheckRollup":{"state":"ERROR"}}}]}}
    ]}},
    "search":{"issueCount":1,"nodes":[
      {"number":12,"title":"Add docs","url":"https://github.com/o/web/pull/12","isDraft":false,"updatedAt":"2026-11-17T09:00:00Z",
       "repository":{"nameWithOwner":"o/web"},"author":{"login":"kolega"}}
    ]}}}
    """

    func testParse() throws {
        let p = try GitHubService.parse(Data(sample.utf8))
        XCTAssertEqual(p.mine.map(\.number), [162, 160, 3])
        XCTAssertEqual(p.mine.map(\.checks), [.success, nil, .failure])
        XCTAssertTrue(p.mine[1].isDraft)
        XCTAssertEqual(p.mine[0].shortName, "dmflow #162")
        XCTAssertEqual(p.reviews.first?.author, "kolega")
        XCTAssertEqual(p.reviewCount, 1)
        XCTAssertNotNil(p.mine[0].updatedAt)
    }

    func testChanges() {
        func pr(_ n: Int, _ c: GitHubService.Checks?) -> GitHubService.PullRequest {
            .init(number: n, title: "t", url: URL(string: "https://github.com/o/r/pull/\(n)")!, repo: "o/r", checks: c)
        }
        let old = [pr(1, .pending), pr(2, .pending), pr(3, .success), pr(4, .pending)]
        let new = [pr(1, .success), pr(2, .failure), pr(3, .failure), pr(4, .pending), pr(5, .failure)]
        let changes = GitHubService.changes(oldMine: old, newMine: new, oldReviews: [pr(9, nil)], newReviews: [pr(9, nil), pr(10, nil)])
        XCTAssertEqual(changes, [.passed(pr(1, .success)), .failed(pr(2, .failure)), .reviewRequested(pr(10, nil))])
    }

    func testQueryThroughFakeGh() throws {
        // Jen čtecí dotaz přes gh – místo skutečného gh (síť, účet vývojáře) vymyšlený skript,
        // který si zapíše argumenty a vrátí ukázkovou odpověď.
        let dir = try TestEnv.scratch("fake-gh", for: self)
        let gh = dir.appendingPathComponent("gh")
        try Data(sample.utf8).write(to: dir.appendingPathComponent("odpoved.json"))
        let script = """
        #!/bin/sh
        d=$(dirname "$0")
        printf '%s\\0' "$@" > "$d/argumenty"
        printf '%s' "$GH_PROMPT_DISABLED" > "$d/prompt"
        if [ -f "$d/chyba" ]; then cat "$d/chyba" >&2; exit 1; fi
        cat "$d/odpoved.json"
        """
        XCTAssertTrue(FileManager.default.createFile(atPath: gh.path, contents: Data(script.utf8),
                                                     attributes: [.posixPermissions: 0o755]))
        switch GitHubService.run(gh: gh.path) {
        case .success(let data):
            let p = try GitHubService.parse(data)
            print("gh: mine \(p.mine.count), reviews \(p.reviewCount), checks \(p.mine.map { $0.checks?.rawValue ?? "-" })")
            XCTAssertEqual(p.mine.map(\.number), [162, 160, 3])
            XCTAssertEqual(p.reviewCount, 1)
        case .failure(let e):
            XCTFail("gh failed: \(e)")
        }
        let args = try String(contentsOf: dir.appendingPathComponent("argumenty"), encoding: .utf8)
            .split(separator: "\0").map(String.init)
        XCTAssertEqual(Array(args.prefix(3)), ["api", "graphql", "-f"])
        XCTAssertEqual(args.count, 4)
        let query = try XCTUnwrap(args.last)
        XCTAssertTrue(query.hasPrefix("query=") && query.contains("viewer") && query.contains("review-requested:@me"), query)
        XCTAssertFalse(query.lowercased().contains("mutation"), query)
        XCTAssertEqual(try String(contentsOf: dir.appendingPathComponent("prompt"), encoding: .utf8), "1")

        // Nepřihlášené gh a jiná chyba (první řádek chybového výstupu).
        let error = dir.appendingPathComponent("chyba")
        try Data("To get started with GitHub CLI, please run:  gh auth login\n".utf8).write(to: error)
        XCTAssertEqual(GitHubService.run(gh: gh.path), .failure(.notLoggedIn))
        try Data("HTTP 502: Bad Gateway\ndalší řádek\n".utf8).write(to: error)
        XCTAssertEqual(GitHubService.run(gh: gh.path), .failure(.other("HTTP 502: Bad Gateway")))
    }

    func testRenderSection() throws {
        let gh = GitHubService()
        let p = try GitHubService.parse(Data(sample.utf8))
        var pending = p.mine
        pending.append(.init(number: 82, title: "Nový web s dlouhým názvem, který se nevejde", url: URL(string: "https://github.com/o/promptovna-web/pull/82")!,
                             repo: "o/promptovna-web", checks: .pending))
        gh.setPreview(mine: pending, reviews: p.reviews)
        let view = GitHubSection()
            .environmentObject(gh).environmentObject(L10n.shared)
            .frame(width: 420).padding(10).background(Color.black)
        try png(view, "github-section")
    }
}

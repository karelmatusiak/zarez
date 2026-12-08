import AppKit
import Foundation

/// Stav GitHubu přes nainstalované `gh`: tvoje otevřené pull requesty s výsledkem CI a ty, které čekají na tvou kontrolu.
///
/// Zářez si žádný token neukládá ani nečte – spouští `gh api graphql` a přihlášení řeší `gh` samo (`gh auth login`).
/// Dotaz jen čte; běží každé tři minuty, když je v nastavení zapnutý.
@MainActor
final class GitHubService: ObservableObject {
    enum Checks: String, Equatable {
        case success, failure, pending
    }

    struct PullRequest: Identifiable, Equatable {
        var id: String { url.absoluteString }
        let number: Int
        let title: String
        let url: URL
        let repo: String
        var isDraft = false
        var checks: Checks?
        var author: String?
        var updatedAt: Date?

        /// „dmflow #162“ – jen název repozitáře bez vlastníka.
        var shortName: String { "\(repo.split(separator: "/").last.map(String.init) ?? repo) #\(number)" }
    }

    enum Status: Equatable {
        case off
        case noGh
        case notLoggedIn
        case ok(Date)
        case failed(String)
    }

    /// Co se změnilo od posledního načtení (pro hlášku ve výřezu).
    enum Change: Equatable {
        case passed(PullRequest)
        case failed(PullRequest)
        case reviewRequested(PullRequest)
    }

    static var enabled: Bool { UserDefaults.standard.bool(forKey: "githubEnabled") }
    static let interval: TimeInterval = 180

    @Published private(set) var mine: [PullRequest] = []
    @Published private(set) var reviews: [PullRequest] = []
    @Published private(set) var reviewCount = 0
    @Published private(set) var status: Status = .off
    /// PR, u kterých právě běží `gh run rerun`, a kdy se CI spustilo znovu.
    @Published private(set) var rerunning: Set<String> = []
    @Published private(set) var restarted: [String: Date] = [:]
    var onRerun: (PullRequest, RerunResult) -> Void = { _, _ in }

    var onChange: (Change) -> Void = { _ in }

    private var timer: Timer?
    private var loading = false
    private var loadedOnce = false

    // MARK: - Řízení

    func start() {
        guard timer == nil else { return }
        let t = Timer(timeInterval: Self.interval, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.refresh() } }
        t.tolerance = 20
        RunLoop.main.add(t, forMode: .common)
        timer = t
        refresh()
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        mine = []
        reviews = []
        reviewCount = 0
        status = .off
        restarted = [:]
        loadedOnce = false
    }

    func refresh() {
        guard Self.enabled, !loading else { return }
        guard let gh = Self.ghPath() else { status = .noGh; return }
        loading = true
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let result = Self.run(gh: gh)
            DispatchQueue.main.async { self?.finish(result) }
        }
    }

    private func finish(_ result: Result<Data, RunError>) {
        loading = false
        guard Self.enabled else { return }
        switch result {
        case .success(let data):
            guard let parsed = try? Self.parse(data) else { status = .failed("parse"); return }
            if loadedOnce {
                for change in Self.changes(oldMine: mine, newMine: parsed.mine, oldReviews: reviews, newReviews: parsed.reviews) {
                    onChange(change)
                }
            }
            mine = parsed.mine
            reviews = parsed.reviews
            // Jakmile GitHub ukáže nový stav (nebo uplynou 3 minuty), značka „spouští se znovu“ zmizí.
            restarted = restarted.filter { id, at in
                Date().timeIntervalSince(at) < 180 && parsed.mine.first { $0.id == id }?.checks == .failure
            }
            reviewCount = parsed.reviewCount
            status = .ok(Date())
            loadedOnce = true
        case .failure(.notLoggedIn):
            status = .notLoggedIn
        case .failure(.other(let message)):
            status = .failed(message)
        }
    }

    #if ZAREZ_DEV
    /// Jen pro vývojové testy vykreslení (do vydání se nedostane).
    func setPreview(mine: [PullRequest], reviews: [PullRequest]) {
        self.mine = mine
        self.reviews = reviews
        reviewCount = reviews.count
        status = .ok(Date())
    }
    #endif

    // MARK: - gh

    enum RunError: Error, Equatable {
        case notLoggedIn
        case other(String)
    }

    static func ghPath() -> String? {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return ["/opt/homebrew/bin/gh", "/usr/local/bin/gh", home + "/.local/bin/gh", "/usr/bin/gh"]
            .first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    nonisolated static let query = """
    query {
      viewer {
        pullRequests(first: 10, states: OPEN, orderBy: {field: UPDATED_AT, direction: DESC}) {
          nodes {
            number title url isDraft updatedAt
            repository { nameWithOwner }
            commits(last: 1) { nodes { commit { statusCheckRollup { state } } } }
          }
        }
      }
      search(query: "is:open is:pr review-requested:@me archived:false", type: ISSUE, first: 10) {
        issueCount
        nodes { ... on PullRequest { number title url isDraft updatedAt repository { nameWithOwner } author { login } } }
      }
    }
    """

    nonisolated static func run(gh: String) -> Result<Data, RunError> {
        let r = runGH(gh, ["api", "graphql", "-f", "query=\(query)"])
        guard r.status == 0 else {
            if r.error.contains("gh auth login") || r.error.contains("not logged") { return .failure(.notLoggedIn) }
            let firstLine = r.error.split(separator: "\n").first.map(String.init) ?? "gh \(r.status)"
            return .failure(.other(String(firstLine.prefix(160))))
        }
        return .success(r.output)
    }

    /// Spustí gh s argumenty (bez dotazů na terminál, nejvýš 30 s); vrátí kód, výstup a chybový výstup.
    nonisolated static func runGH(_ gh: String, _ args: [String]) -> (status: Int32, output: Data, error: String) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: gh)
        p.arguments = args
        var env = ProcessInfo.processInfo.environment
        env["GH_PROMPT_DISABLED"] = "1"
        env["NO_COLOR"] = "1"
        env["GH_NO_UPDATE_NOTIFIER"] = "1"
        env["PATH"] = [(gh as NSString).deletingLastPathComponent, "/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin",
                       env["PATH"] ?? ""].joined(separator: ":")
        p.environment = env
        let out = Pipe(), err = Pipe()
        p.standardOutput = out
        p.standardError = err
        p.standardInput = FileHandle.nullDevice
        do { try p.run() } catch { return (-1, Data(), error.localizedDescription) }
        // Pojistka: viset déle než 30 s nemá.
        let killer = DispatchWorkItem { if p.isRunning { p.terminate() } }
        DispatchQueue.global().asyncAfter(deadline: .now() + 30, execute: killer)
        let data = out.fileHandleForReading.readDataToEndOfFile()
        let errData = err.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        killer.cancel()
        return (p.terminationStatus, data, String(decoding: errData, as: UTF8.self))
    }

    // MARK: - Opakování CI

    enum RerunResult: Equatable {
        /// Kolik běhů GitHub Actions se spustilo znovu.
        case started(Int)
        /// Neúspěšné kontroly nejsou z GitHub Actions (externí CI) – znovu je spustit nejde.
        case nothingToRerun
        case failed(String)
    }

    /// Znovu spustit neúspěšné úlohy CI u tvého PR (`gh run rerun --failed`).
    func rerunFailed(_ pr: PullRequest) {
        guard let gh = Self.ghPath(), !rerunning.contains(pr.id) else { return }
        rerunning.insert(pr.id)
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let result = Self.rerun(gh: gh, pr: pr)
            DispatchQueue.main.async {
                guard let self else { return }
                self.rerunning.remove(pr.id)
                if case .started = result {
                    self.restarted[pr.id] = Date()
                    // GitHub přepne stav na „běží“ během pár sekund – načíst dřív než za tři minuty.
                    for delay in [15.0, 60.0] {
                        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in self?.refresh() }
                    }
                }
                self.onRerun(pr, result)
            }
        }
    }

    nonisolated static func rerun(gh: String, pr: PullRequest) -> RerunResult {
        let checks = runGH(gh, ["pr", "checks", String(pr.number), "-R", pr.repo, "--json", "bucket,link"])
        guard let runs = failedRunIDs(checks.output) else {
            let line = checks.error.split(separator: "\n").first.map(String.init) ?? "gh pr checks"
            return .failed(String(line.prefix(160)))
        }
        guard !runs.isEmpty else { return .nothingToRerun }
        var started = 0
        var lastError = ""
        for id in runs {
            let r = runGH(gh, ["run", "rerun", String(id), "--failed", "-R", pr.repo])
            if r.status == 0 { started += 1 } else { lastError = r.error }
        }
        if started == 0 { return .failed(String((lastError.split(separator: "\n").first.map(String.init) ?? "gh run rerun").prefix(160))) }
        return .started(started)
    }

    /// Čísla běhů GitHub Actions s neúspěšnou kontrolou (z odkazů …/actions/runs/123/job/456); nil = nečitelný výstup.
    nonisolated static func failedRunIDs(_ data: Data) -> [Int]? {
        guard let rows = (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]] else { return nil }
        var ids: [Int] = []
        for row in rows where (row["bucket"] as? String) == "fail" {
            guard let link = row["link"] as? String, let range = link.range(of: "/actions/runs/") else { continue }
            let digits = link[range.upperBound...].prefix { $0.isNumber }
            if let id = Int(digits), !ids.contains(id) { ids.append(id) }
        }
        return ids
    }

    /// Byl u PR nedávno (do 3 minut) vyžádán nový běh a GitHub ještě hlásí selhání?
    func isRestarting(_ pr: PullRequest, now: Date = Date()) -> Bool {
        guard let at = restarted[pr.id] else { return false }
        return pr.checks == .failure && now.timeIntervalSince(at) < 180
    }

    // MARK: - Zpracování

    struct Parsed: Equatable {
        var mine: [PullRequest]
        var reviews: [PullRequest]
        var reviewCount: Int
    }

    static func parse(_ data: Data) throws -> Parsed {
        guard let root = (try JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let d = root["data"] as? [String: Any] else { throw RunError.other("data") }
        let viewer = (d["viewer"] as? [String: Any])?["pullRequests"] as? [String: Any]
        let mine = ((viewer?["nodes"] as? [[String: Any]]) ?? []).compactMap(pullRequest)
        let search = d["search"] as? [String: Any]
        let reviews = ((search?["nodes"] as? [[String: Any]]) ?? []).compactMap(pullRequest)
        return Parsed(mine: mine, reviews: reviews, reviewCount: (search?["issueCount"] as? Int) ?? reviews.count)
    }

    private static func pullRequest(_ n: [String: Any]) -> PullRequest? {
        guard let number = n["number"] as? Int, let title = n["title"] as? String,
              let urlString = n["url"] as? String, let url = URL(string: urlString),
              let repo = (n["repository"] as? [String: Any])?["nameWithOwner"] as? String else { return nil }
        let commit = (((n["commits"] as? [String: Any])?["nodes"] as? [[String: Any]])?.last)?["commit"] as? [String: Any]
        let state = (commit?["statusCheckRollup"] as? [String: Any])?["state"] as? String
        return PullRequest(number: number, title: title, url: url, repo: repo,
                           isDraft: (n["isDraft"] as? Bool) ?? false,
                           checks: checks(state),
                           author: (n["author"] as? [String: Any])?["login"] as? String,
                           updatedAt: (n["updatedAt"] as? String).flatMap { ISO8601DateFormatter().date(from: $0) })
    }

    /// GitHub: SUCCESS / FAILURE / ERROR / PENDING / EXPECTED (bez kontrol = nil).
    static func checks(_ state: String?) -> Checks? {
        switch state {
        case "SUCCESS": return .success
        case "FAILURE", "ERROR": return .failure
        case "PENDING", "EXPECTED": return .pending
        default: return nil
        }
    }

    /// Hlásit jen to, co se změnilo: CI tvého PR doběhlo (z „běží“ na výsledek) a nové žádosti o kontrolu.
    static func changes(oldMine: [PullRequest], newMine: [PullRequest], oldReviews: [PullRequest], newReviews: [PullRequest]) -> [Change] {
        var out: [Change] = []
        let before = Dictionary(oldMine.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        for pr in newMine {
            guard let old = before[pr.id], old.checks == .pending, pr.checks != old.checks else { continue }
            if pr.checks == .success { out.append(.passed(pr)) }
            if pr.checks == .failure { out.append(.failed(pr)) }
        }
        let known = Set(oldReviews.map(\.id))
        out += newReviews.filter { !known.contains($0.id) }.map { .reviewRequested($0) }
        return out
    }
}

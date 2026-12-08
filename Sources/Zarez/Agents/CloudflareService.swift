import AppKit
import SwiftUI
import Foundation

/// Stav nasazení na Cloudflare Pages přes nainstalovaný `wrangler` – vedle GitHubu v záložce Agenti.
///
/// Stejně jako u GitHubu si Zářez žádný token neukládá ani nečte: spouští `wrangler pages deployment list --json`
/// a přihlášení řeší wrangler sám (`wrangler login`). Dotaz jen čte; běží každých pět minut, když nasazení
/// právě běží, tak častěji. Telemetrie wrangleru je pro tyhle dotazy vypnutá.
@MainActor
final class CloudflareService: ObservableObject {
    enum Status: Equatable {
        case success, failure, active, canceled
        case other(String)
    }

    struct Deployment: Equatable, Identifiable {
        let id: String
        let project: String
        let environment: String
        let branch: String?
        let commit: String?
        let url: URL?
        let dashboard: URL?
        let status: Status
        /// Přibližně kdy (wrangler vrací „2 hours ago“).
        let finished: Date?
    }

    enum State: Equatable {
        case off
        case noWrangler
        case notLoggedIn
        case ok(Date)
        case failed(String)
    }

    enum Change: Equatable {
        case failed(Deployment)
        case succeeded(Deployment)
    }

    @Published private(set) var latest: [Deployment] = []
    @Published private(set) var state: State = .off
    var onChange: (Change) -> Void = { _ in }

    private var timer: Timer?
    private var interval: TimeInterval = 0
    private var loading = false
    private var loadedOnce = false
    /// Vypnuto v nastavení: dotaz, který ještě doběhne, už nic nezapíše ani nespustí časovač.
    private var stopped = false
    /// Chyby po sobě (výpadek sítě, odhlášený wrangler) – s každou se ptáme řidčeji.
    private var failures = 0
    /// Od kdy vidíme běžící nasazení: rychlé dotazy po 30 s jen omezenou dobu.
    private var activeSince: Date?
    /// Nasazení, která už jsme ohlásili („id:stav“) – každé jen jednou.
    private var announced: Set<String> = []
    var idleSeconds: () -> TimeInterval = { PhonePush.secondsIdle() }

    static let normalInterval: TimeInterval = 300
    static let activeInterval: TimeInterval = 30
    static let activeLimit: TimeInterval = 20 * 60

    static var enabled: Bool { UserDefaults.standard.bool(forKey: "cloudflareEnabled") }
    static var projects: [String] {
        (UserDefaults.standard.string(forKey: "cloudflareProjects") ?? "")
            .split(whereSeparator: { $0 == "," || $0 == " " || $0 == "\n" }).map(String.init).filter { !$0.isEmpty }
    }
    /// Složka projektu s wranglerem v node_modules (když není nainstalovaný globálně).
    static var folder: String? {
        (UserDefaults.standard.string(forKey: "cloudflareFolder")).flatMap { $0.isEmpty ? nil : $0 }
    }

    func start() {
        guard Self.enabled else { return }
        stopped = false
        refresh()
        schedule(Self.normalInterval)
    }

    func stop() {
        stopped = true
        timer?.invalidate()
        timer = nil
        interval = 0
        latest = []
        state = .off
        loadedOnce = false
        failures = 0
        activeSince = nil
        announced = []
    }

    private func schedule(_ seconds: TimeInterval) {
        guard !stopped, seconds != interval || timer == nil else { return }
        interval = seconds
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: seconds, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        timer?.tolerance = seconds / 6
    }

    /// Pravidelný dotaz. Když u Macu nikdo není a žádné nasazení neběží, wrangler (dva procesy Node) se nespouští –
    /// po návratu a po probuzení se stav obnoví sám.
    private func tick() {
        if activeSince == nil, idleSeconds() > 10 * 60 { return }
        refresh()
    }

    /// Za jak dlouho se zeptat znovu: 30 s, dokud nasazení běží (nejdéle 20 min), po chybě čím dál řidčeji (až 30 min).
    static func nextInterval(activeFor: TimeInterval?, failures: Int) -> TimeInterval {
        if let activeFor, activeFor < activeLimit { return activeInterval }
        if failures > 0 { return min(normalInterval * pow(2, Double(min(failures, 6) - 1)), 1800) }
        return normalInterval
    }

    func refresh() {
        guard Self.enabled, !loading else { return }
        let projects = Self.projects
        guard !projects.isEmpty else { latest = []; state = .failed("—"); return }
        guard let wrangler = Self.wranglerPath(folder: Self.folder) else { state = .noWrangler; return }
        loading = true
        let folder = Self.folder
        DispatchQueue.global(qos: .utility).async { [weak self] in
            var found: [Deployment] = []
            var problem: State?
            for project in projects {
                let r = Self.run(wrangler, ["pages", "deployment", "list", "--project-name", project, "--json"], cwd: folder)
                if Self.isLoginError(r.error + r.outputText) { problem = .notLoggedIn; break }
                guard r.status == 0, let list = Self.parse(r.output, project: project) else {
                    let line = Self.firstLine(r.error.isEmpty ? r.outputText : r.error)
                    problem = .failed("\(project): \(line)")
                    continue
                }
                if let newest = list.first { found.append(newest) }
            }
            let result = found, failure = problem
            DispatchQueue.main.async {
                guard let self else { return }
                self.loading = false
                self.finish(result, problem: failure)
            }
        }
    }

    func finish(_ found: [Deployment], problem: State?, now: Date = Date()) {
        guard !stopped else { return }
        if loadedOnce {
            for d in found {
                // Projekt, který jsme ještě neviděli (nebo se minule nenačetl), se neohlašuje – jen skutečná změna.
                guard let old = latest.first(where: { $0.project == d.project }) else { continue }
                guard old.id != d.id || old.status != d.status, announced.insert("\(d.id):\(d.status)").inserted else { continue }
                if d.status == .failure { onChange(.failed(d)) }
                // Úspěch hlásit jen u nasazení, které jsme viděli běžet (u přímého nahrání se nečeká).
                else if d.status == .success, old.status == .active { onChange(.succeeded(d)) }
            }
        }
        // Projekt, který se teď nepodařilo načíst (po probuzení ještě není síť), si nechá poslední známý stav –
        // jinak by z přehledu zmizel a jeho staré selhání by se po obnovení ohlásilo znovu.
        var merged = found
        if problem != nil {
            for old in latest where !merged.contains(where: { $0.project == old.project }) { merged.append(old) }
        }
        latest = merged
        state = problem ?? .ok(now)
        if !found.isEmpty || problem == nil { loadedOnce = true }
        failures = problem == nil ? 0 : failures + 1
        if Self.latestActive(merged) { activeSince = activeSince ?? now } else { activeSince = nil }
        schedule(Self.nextInterval(activeFor: activeSince.map { now.timeIntervalSince($0) }, failures: failures))
    }

    static func latestActive(_ list: [Deployment]) -> Bool { list.contains { $0.status == .active } }

    // MARK: - wrangler

    /// `wrangler` ve složce projektu (node_modules/.bin), nebo nainstalovaný globálně.
    nonisolated static func wranglerPath(folder: String?) -> String? {
        let fm = FileManager.default
        var candidates: [String] = []
        if let folder { candidates.append((folder as NSString).appendingPathComponent("node_modules/.bin/wrangler")) }
        candidates += nodeDirs().map { ($0 as NSString).appendingPathComponent("wrangler") }
        return candidates.first { fm.isExecutableFile(atPath: $0) }
    }

    /// Kde bývá Node (wrangler je skript `#!/usr/bin/env node`).
    nonisolated static func nodeDirs() -> [String] {
        let home = NSHomeDirectory()
        var dirs = ["/opt/homebrew/bin", "/usr/local/bin", "\(home)/.local/node/bin", "\(home)/.volta/bin",
                    "\(home)/.npm-global/bin", "\(home)/Library/pnpm", "\(home)/.bun/bin", "\(home)/.asdf/shims"]
        let nvm = "\(home)/.nvm/versions/node"
        if let versions = try? FileManager.default.contentsOfDirectory(atPath: nvm) {
            dirs += versions.sorted { $0.compare($1, options: .numeric) == .orderedDescending }.map { "\(nvm)/\($0)/bin" }
        }
        return dirs
    }

    nonisolated static func run(_ tool: String, _ args: [String], cwd: String?) -> (status: Int32, output: Data, outputText: String, error: String) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: tool)
        p.arguments = args
        if let cwd { p.currentDirectoryURL = URL(fileURLWithPath: cwd) }
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = ([(tool as NSString).deletingLastPathComponent] + nodeDirs() + ["/usr/bin", "/bin", env["PATH"] ?? ""])
            .joined(separator: ":")
        env["WRANGLER_SEND_METRICS"] = "false"
        // Bez toho wrangler při každém dotazu založí nový soubor s logem (stovky denně).
        env["WRANGLER_WRITE_LOGS"] = "false"
        // Starší verze přepínač neznají: ať aspoň píšou do jednoho souboru v mezipaměti, ne do tisíce nových.
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("Zarez", isDirectory: true)
        try? FileManager.default.createDirectory(at: caches, withIntermediateDirectories: true)
        env["WRANGLER_LOG_PATH"] = caches.appendingPathComponent("wrangler.log").path
        env["NO_COLOR"] = "1"
        env["FORCE_COLOR"] = "0"
        env["WRANGLER_LOG"] = "error"
        p.environment = env
        let out = Pipe(), err = Pipe()
        p.standardOutput = out
        p.standardError = err
        p.standardInput = FileHandle.nullDevice
        do { try p.run() } catch { return (-1, Data(), "", error.localizedDescription) }
        let killer = DispatchWorkItem { if p.isRunning { p.terminate() } }
        DispatchQueue.global().asyncAfter(deadline: .now() + 45, execute: killer)
        let data = out.fileHandleForReading.readDataToEndOfFile()
        let errData = err.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        killer.cancel()
        return (p.terminationStatus, data, String(decoding: data, as: UTF8.self), String(decoding: errData, as: UTF8.self))
    }

    nonisolated static func isLoginError(_ text: String) -> Bool {
        let t = text.lowercased()
        return t.contains("not logged in") || t.contains("cloudflare_api_token") || t.contains("wrangler login")
            || t.contains("authentication error")
    }

    nonisolated static func firstLine(_ text: String) -> String {
        let clean = text.replacingOccurrences(of: #"\x1B\[[0-9;?]*[A-Za-z]"#, with: "", options: .regularExpression)
        let line = clean.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
            .first { !$0.isEmpty && !$0.hasPrefix("⛅️") && !$0.hasPrefix("─") } ?? "wrangler"
        return String(line.replacingOccurrences(of: "✘ [ERROR] ", with: "").prefix(160))
    }

    /// [{"Id":"…","Environment":"Production","Branch":"main","Source":"abc1234","Deployment":"https://…",
    ///   "Status":"2 hours ago" | "Failure" | "Active" | "Canceled","Build":"https://dash.cloudflare.com/…"}]
    nonisolated static func parse(_ data: Data, project: String, now: Date = Date()) -> [Deployment]? {
        // Před JSONem může wrangler vypsat varování – vzít jen pole.
        let text = String(decoding: data, as: UTF8.self)
        guard let start = text.firstIndex(of: "["), let end = text.lastIndex(of: "]"), start < end,
              let rows = (try? JSONSerialization.jsonObject(with: Data(text[start...end].utf8))) as? [[String: Any]] else { return nil }
        return rows.compactMap { row in
            guard let id = row["Id"] as? String else { return nil }
            let raw = (row["Status"] as? String) ?? ""
            let status: Status
            var finished: Date?
            switch raw.lowercased() {
            case "failure": status = .failure
            case "active", "idle": status = .active
            case "canceled", "cancelled", "skipped": status = .canceled
            default:
                if let ago = secondsAgo(raw) {
                    status = .success
                    finished = now.addingTimeInterval(-ago)
                } else {
                    status = .other(raw)
                }
            }
            func s(_ key: String) -> String? { (row[key] as? String).flatMap { $0.isEmpty ? nil : $0 } }
            return Deployment(id: id, project: project, environment: s("Environment") ?? "", branch: s("Branch"),
                              commit: s("Source"), url: s("Deployment").flatMap(URL.init(string:)),
                              dashboard: s("Build").flatMap(URL.init(string:)), status: status, finished: finished)
        }
    }

    /// timeago.js: „just now“, „5 minutes ago“, „1 hour ago“, „3 days ago“ → sekundy.
    nonisolated static func secondsAgo(_ text: String) -> TimeInterval? {
        let t = text.lowercased().trimmingCharacters(in: .whitespaces)
        if t == "just now" || t == "right now" { return 0 }
        guard let m = t.range(of: #"^(\d+|an?)\s+(second|minute|hour|day|week|month|year)s?\s+ago$"#, options: .regularExpression) else { return nil }
        let parts = t[m].split(separator: " ")
        let n = Double(parts[0]) ?? 1
        let unit: Double
        switch parts[1].hasSuffix("s") ? String(parts[1].dropLast()) : String(parts[1]) {
        case "second": unit = 1
        case "minute": unit = 60
        case "hour": unit = 3600
        case "day": unit = 86_400
        case "week": unit = 604_800
        case "month": unit = 2_592_000
        default: unit = 31_536_000
        }
        return n * unit
    }

    /// Najde projekt Pages ve složkách (wrangler.jsonc/json/toml s `pages_build_output_dir`): (složka, jméno).
    nonisolated static func discover(in folders: [String]) -> (folder: String, project: String)? {
        for folder in folders {
            for file in ["wrangler.jsonc", "wrangler.json", "wrangler.toml"] {
                let path = (folder as NSString).appendingPathComponent(file)
                guard let text = try? String(contentsOfFile: path, encoding: .utf8), text.contains("pages_build_output_dir") else { continue }
                let pattern = file.hasSuffix("toml") ? #"(?m)^\s*name\s*=\s*"([^"]+)""# : #""name"\s*:\s*"([^"]+)""#
                guard let r = text.range(of: pattern, options: .regularExpression) else { continue }
                let match = String(text[r])
                if let q1 = match.dropLast().lastIndex(of: "\"") {
                    return (folder, String(match[match.index(after: q1)..<match.index(before: match.endIndex)]))
                }
            }
        }
        return nil
    }
}

// MARK: - Záložka Agenti

/// Poslední nasazení každého projektu: ✓ / ✗ / běží. Klik otevře web (nebo build v Cloudflare, když selhal).
struct CloudflareSection: View {
    @EnvironmentObject var cloudflare: CloudflareService
    @EnvironmentObject var l: L10n

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 5) {
                Image(systemName: "cloud.fill").font(.system(size: 9.5, weight: .semibold))
                Text("Cloudflare").font(.system(size: 10, weight: .semibold))
            }
            .foregroundStyle(.gray).padding(.horizontal, 8).padding(.bottom, 1)
            ForEach(cloudflare.latest) { d in CloudflareRow(deployment: d) }
        }
    }
}

struct CloudflareRow: View {
    let deployment: CloudflareService.Deployment
    @EnvironmentObject var l: L10n
    @State private var hover = false

    private var icon: (String, Color) {
        switch deployment.status {
        case .success: return ("checkmark.circle.fill", Theme.success)
        case .failure: return ("xmark.circle.fill", Theme.danger)
        case .active: return ("clock.fill", Theme.amber)
        case .canceled: return ("minus.circle.fill", .gray)
        case .other: return ("circle.dashed", .gray)
        }
    }

    private var detail: String {
        switch deployment.status {
        case .success:
            guard let at = deployment.finished else { return l.t("cf.success") }
            return l.t("cf.deployedAgo", at.formatted(.relative(presentation: .named, unitsStyle: .abbreviated).locale(l.locale)))
        case .failure: return l.t("cf.failure")
        case .active: return l.t("cf.active")
        case .canceled: return l.t("cf.canceled")
        case .other(let s): return s
        }
    }

    var body: some View {
        HStack(spacing: 7) {
            Image(systemName: icon.0).font(.system(size: 10.5)).foregroundStyle(icon.1).frame(width: 12)
            Text(deployment.project).font(.system(size: 11, weight: .semibold)).lineLimit(1).layoutPriority(1)
            if let branch = deployment.branch {
                Text(branch).font(.system(size: 10.5)).foregroundStyle(.white.opacity(0.75)).lineLimit(1)
            }
            if let commit = deployment.commit {
                Text(commit).font(.system(size: 9.5, design: .monospaced)).foregroundStyle(.gray).lineLimit(1)
            }
            Spacer(minLength: 4)
            Text(detail).font(.system(size: 10)).foregroundStyle(.gray).lineLimit(1)
        }
        .padding(.horizontal, 8).padding(.vertical, 3.5)
        .background(RoundedRectangle(cornerRadius: 8).fill(hover ? Color.white.opacity(0.08) : .clear))
        .contentShape(Rectangle())
        .onHover { hover = $0 }
        .onTapGesture {
            let target = deployment.status == .failure ? (deployment.dashboard ?? deployment.url) : (deployment.url ?? deployment.dashboard)
            if let target { NSWorkspace.shared.open(target) }
        }
        .help([deployment.environment, deployment.url?.host].compactMap { $0 }.joined(separator: " · "))
    }
}

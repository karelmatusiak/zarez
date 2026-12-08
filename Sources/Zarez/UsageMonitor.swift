import Foundation
import Combine

/// Limity Claude Code a Codex (5 h / týden). Volitelné, ve výchozím stavu vypnuté.
/// - Codex: čte poslední záznam `rate_limits` z ~/.codex/sessions (jen lokálně).
/// - Claude Code: použije existující přihlášení z klíčenky a zeptá se API na využití.
///   Token nikdy neobnovuje (to by odhlásilo Claude Code), jen ho čte.
final class UsageMonitor: ObservableObject {
    struct Limit: Identifiable, Equatable {
        var id: String { label }
        let label: String
        let usedPercent: Double
        let resetsAt: Date?
    }

    @Published private(set) var claude: [Limit] = [] {
        didSet { checkReset("Claude", oldValue, claude); record("Claude", claude) }
    }
    @Published private(set) var codex: [Limit] = [] {
        didSet { checkReset("Codex", oldValue, codex); record("Codex", codex) }
    }
    /// Limit při současném tempu dojde do 30 minut (služba, okno, kdy) – jednou za okno.
    var onLimitSoon: ((String, String, Date) -> Void)?

    // MARK: Odhad, kdy limit dojde

    /// Naměřené hodnoty v aktuálním okně: služba|okno → (kdy, kolik procent).
    private var samples: [String: [(date: Date, used: Double)]] = [:]
    private var warned: Set<String> = []

    private func record(_ name: String, _ limits: [Limit]) {
        let now = Date()
        for lim in limits {
            let key = "\(name)|\(lim.label)"
            var list = samples[key] ?? []
            if let last = list.last, lim.usedPercent < last.used - 5 { list = [] }       // okno se obnovilo
            list.append((now, lim.usedPercent))
            list.removeAll { now.timeIntervalSince($0.date) > 3 * 3600 }
            samples[key] = list
            if let at = forecast(name, lim, now: now), at.timeIntervalSince(now) < 30 * 60 {
                let id = "\(key)|\(lim.resetsAt?.timeIntervalSince1970 ?? 0)"
                if warned.insert(id).inserted { onLimitSoon?(name, lim.label, at) }
            }
        }
    }

    /// Kdy limit při současném tempu dojde – jen když to bude dřív, než se obnoví.
    func forecast(_ name: String, _ limit: Limit, now: Date = Date()) -> Date? {
        Self.forecast(samples: samples["\(name)|\(limit.label)"] ?? [], limit: limit, now: now)
    }

    /// Tempo z poslední hodiny (aspoň 20 minut měření), jinak průměr od začátku okna (aspoň desetina okna).
    /// Když agenti poslední hodinu nepracovali, tempo je nula a nic nehrozí.
    static func forecast(samples: [(date: Date, used: Double)], limit: Limit, now: Date) -> Date? {
        guard let resets = limit.resetsAt, resets > now, limit.usedPercent < 100 else { return nil }
        let recent = samples.filter { now.timeIntervalSince($0.date) <= 3600 }
        var rate: Double?                                                     // procenta za sekundu
        if let first = recent.first, let last = recent.last, last.date.timeIntervalSince(first.date) >= 20 * 60 {
            rate = (last.used - first.used) / last.date.timeIntervalSince(first.date)
        } else if let window = windowLength(limit.label) {
            let elapsed = now.timeIntervalSince(resets.addingTimeInterval(-window))
            if elapsed >= window / 10 { rate = limit.usedPercent / elapsed }
        }
        guard let rate, rate > 0 else { return nil }
        let at = now.addingTimeInterval((100 - limit.usedPercent) / rate)
        return at < resets ? at : nil
    }

    /// „14:20“ dnes, jinak i se dnem („čt 14:20“).
    static func shortTime(_ date: Date, locale: Locale) -> String {
        let style: Date.FormatStyle = Calendar.current.isDateInToday(date)
            ? .dateTime.hour().minute() : .dateTime.weekday(.abbreviated).hour().minute()
        return date.formatted(style.locale(locale))
    }

    static func windowLength(_ label: String) -> TimeInterval? {
        if label == "7d" { return 7 * 86_400 }
        guard label.hasSuffix("h"), let hours = Double(label.dropLast()) else { return nil }
        return hours * 3600
    }
    /// Limit, který byl aspoň na 80 %, se obnovil (název služby, okno „5h“/„7d“).
    var onLimitReset: ((String, String) -> Void)?

    private func checkReset(_ name: String, _ old: [Limit], _ new: [Limit]) {
        for o in old where o.usedPercent >= 80 {
            guard let n = new.first(where: { $0.label == o.label }) else { continue }
            let resetPassed = o.resetsAt.map { $0 <= Date() } ?? false
            if n.usedPercent <= o.usedPercent - 30 || (resetPassed && n.usedPercent < 50) { onLimitReset?(name, o.label) }
        }
    }
    @Published private(set) var claudeStatus: String?   // klíč chyby pro L10n
    @Published private(set) var lastUpdate: Date?

    private var timer: Timer?
    private var bag = Set<AnyCancellable>()

    var enabled: Bool { UserDefaults.standard.bool(forKey: "usageEnabled") }

    func start() {
        UserDefaults.standard.publisher(for: \.usageEnabled).removeDuplicates().sink { [weak self] on in
            guard let self else { return }
            self.timer?.invalidate()
            if on {
                self.refresh()
                self.timer = Timer.scheduledTimer(withTimeInterval: 120, repeats: true) { [weak self] _ in self?.refresh() }
            }
        }.store(in: &bag)
    }

    func refresh() {
        guard enabled else { return }
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let codex = Self.readCodex()
            DispatchQueue.main.async { self?.codex = codex; self?.lastUpdate = Date() }
        }
        Task { [weak self] in
            let (limits, status) = await Self.readClaude()
            await MainActor.run { self?.claude = limits; self?.claudeStatus = status }
        }
    }

    static func windowLabel(minutes: Int) -> String {
        switch minutes {
        case ..<600: return "5h"
        case 10_000...: return "7d"
        default: return "\(minutes / 60)h"
        }
    }

    // MARK: Codex

    static func readCodex() -> [Limit] {
        let root = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex/sessions")
        guard let en = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.contentModificationDateKey]) else { return [] }
        var newest: (URL, Date)?
        for case let url as URL in en where url.pathExtension == "jsonl" {
            let d = (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            if newest == nil || d > newest!.1 { newest = (url, d) }
        }
        guard let file = newest?.0, let h = try? FileHandle(forReadingFrom: file) else { return [] }
        defer { try? h.close() }
        let size = (try? h.seekToEnd()) ?? 0
        try? h.seek(toOffset: size > 400_000 ? size - 400_000 : 0)
        guard let data = try? h.readToEnd(), let text = String(data: data, encoding: .utf8) else { return [] }

        for line in text.split(separator: "\n").reversed() where line.contains("\"rate_limits\"") {
            guard let obj = try? JSONSerialization.jsonObject(with: Data(line.utf8)),
                  let rl = findKey("rate_limits", in: obj) as? [String: Any] else { continue }
            var out: [Limit] = []
            for key in ["primary", "secondary"] {
                guard let w = rl[key] as? [String: Any], let used = (w["used_percent"] as? NSNumber)?.doubleValue else { continue }
                let minutes = (w["window_minutes"] as? NSNumber)?.intValue ?? 300
                var reset: Date?
                if let at = (w["resets_at"] as? NSNumber)?.doubleValue { reset = Date(timeIntervalSince1970: at) }
                else if let s = (w["resets_in_seconds"] as? NSNumber)?.doubleValue { reset = Date().addingTimeInterval(s) }
                // Starý záznam: okno už se resetovalo → 0 %
                let value = (reset.map { $0 < Date() } ?? false) ? 0 : used
                out.append(Limit(label: windowLabel(minutes: minutes), usedPercent: value, resetsAt: reset))
            }
            return out.sorted { $0.label < $1.label }
        }
        return []
    }

    private static func findKey(_ key: String, in obj: Any) -> Any? {
        if let d = obj as? [String: Any] {
            if let v = d[key], !(v is NSNull) { return v }
            for v in d.values { if let f = findKey(key, in: v) { return f } }
        } else if let a = obj as? [Any] {
            for v in a { if let f = findKey(key, in: v) { return f } }
        }
        return nil
    }

    // MARK: Claude Code

    static var bridgeURL: URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Zarez")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("claude-usage.json")
    }

    /// Limity, které zapsal `Zarez --statusline` (volaný Claude Code jako stavový řádek).
    static func readBridge() -> [Limit] {
        guard let data = try? Data(contentsOf: bridgeURL),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let rl = json["rate_limits"] as? [String: Any] else { return [] }
        var out: [Limit] = []
        for (key, label) in [("five_hour", "5h"), ("seven_day", "7d")] {
            guard let w = rl[key] as? [String: Any], let used = (w["used_percentage"] as? NSNumber)?.doubleValue else { continue }
            let reset = (w["resets_at"] as? NSNumber).map { Date(timeIntervalSince1970: $0.doubleValue) }
            if let reset, reset < Date() { out.append(Limit(label: label, usedPercent: 0, resetsAt: nil)); continue }
            out.append(Limit(label: label, usedPercent: used, resetsAt: reset))
        }
        return out
    }

    private static func claudeTokenFromFile() -> (token: String?, expired: Bool) {
        let url = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude/.credentials.json")
        guard let data = try? Data(contentsOf: url),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let oauth = json["claudeAiOauth"] as? [String: Any],
              let token = oauth["accessToken"] as? String else { return (nil, false) }
        if let exp = (oauth["expiresAt"] as? NSNumber)?.doubleValue, exp / 1000 < Date().timeIntervalSince1970 { return (nil, true) }
        return (token, false)
    }

    // MARK: Propojení se stavovým řádkem Claude Code

    static var claudeSettingsURL: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude/settings.json")
    }

    static var isBridgeInstalled: Bool {
        guard let data = try? Data(contentsOf: claudeSettingsURL),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let sl = json["statusLine"] as? [String: Any], let cmd = sl["command"] as? String else { return false }
        return cmd.contains("--statusline")
    }

    /// Nastaví Zářez jako stavový řádek Claude Code. Původní stavový řádek zachová a dál ho zobrazuje.
    static func installBridge() throws {
        guard let exe = Bundle.main.executablePath else { return }
        var json: [String: Any] = [:]
        if let data = try? Data(contentsOf: claudeSettingsURL) {
            guard let parsed = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { return }
            json = parsed
            let backup = claudeSettingsURL.appendingPathExtension("zarez-backup")
            try data.write(to: backup)
            // Záloha nese stejná tajemství jako settings.json – jen pro vlastníka.
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: backup.path)
        }
        if let sl = json["statusLine"] as? [String: Any], let cmd = sl["command"] as? String, !cmd.contains("--statusline") {
            UserDefaults.standard.set(cmd, forKey: "previousStatusLine")
        }
        json["statusLine"] = ["type": "command", "command": "'\(exe)' --statusline"]
        try FileManager.default.createDirectory(at: claudeSettingsURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        let out = try JSONSerialization.data(withJSONObject: json, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        try out.write(to: claudeSettingsURL, options: .atomic)
    }

    static func uninstallBridge() throws {
        guard let data = try? Data(contentsOf: claudeSettingsURL),
              var json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { return }
        if let prev = UserDefaults.standard.string(forKey: "previousStatusLine") {
            json["statusLine"] = ["type": "command", "command": prev]
        } else {
            json.removeValue(forKey: "statusLine")
        }
        let out = try JSONSerialization.data(withJSONObject: json, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        try out.write(to: claudeSettingsURL, options: .atomic)
    }

    /// Režim `Zarez --statusline`: přečte JSON od Claude Code, uloží limity a vypíše řádek.
    static func runStatusLine() {
        let input = FileHandle.standardInput.readDataToEndOfFile()
        let json = (try? JSONSerialization.jsonObject(with: input)) as? [String: Any]
        // Zapisuje vždy: i bez limitů je vidět, že se stavový řádek spouští.
        var payload: [String: Any] = ["lastRun": Date().timeIntervalSince1970]
        if let rl = json?["rate_limits"] {
            payload["rate_limits"] = rl
        } else if let old = try? Data(contentsOf: bridgeURL),
                  let prev = try? JSONSerialization.jsonObject(with: old) as? [String: Any], let rl = prev["rate_limits"] {
            payload["rate_limits"] = rl // ponechat poslední známé limity
        }
        if let d = try? JSONSerialization.data(withJSONObject: payload) { try? d.write(to: bridgeURL, options: .atomic) }
        // Zaplnění kontextu relace pošleme běžícímu Zářezu (agenti ve výřezu); když neběží, nic se neděje.
        if json?["context_window"] != nil, UserDefaults.standard.bool(forKey: "agentsEnabled") {
            var req = URLRequest(url: URL(string: "http://127.0.0.1:\(EventServer.defaultPort)/usage")!)
            req.httpMethod = "POST"
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.setValue(HookAuth.value, forHTTPHeaderField: "X-Zarez-Auth")
            req.httpBody = input
            req.timeoutInterval = 0.4
            let done = DispatchSemaphore(value: 0)
            URLSession.shared.dataTask(with: req) { _, _, _ in done.signal() }.resume()
            _ = done.wait(timeout: .now() + 0.5)
        }
        // Původní stavový řádek uživatele má přednost
        if let prev = UserDefaults.standard.string(forKey: "previousStatusLine"), !prev.isEmpty {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/bin/sh")
            p.arguments = ["-c", prev]
            let inPipe = Pipe()
            p.standardInput = inPipe
            if (try? p.run()) != nil {
                inPipe.fileHandleForWriting.write(input)
                try? inPipe.fileHandleForWriting.close()
                p.waitUntilExit()
                return
            }
        }
        let limits = readBridge()
        let model = ((json?["model"] as? [String: Any])?["display_name"] as? String) ?? "Claude"
        let parts = limits.map { "\($0.label) \(Int($0.usedPercent.rounded())) %" }
        print(([model] + parts).joined(separator: " · "))
    }

    private static func claudeToken() -> (token: String?, expired: Bool) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/security")
        p.arguments = ["find-generic-password", "-s", "Claude Code-credentials", "-w"]
        let out = Pipe()
        p.standardOutput = out
        p.standardError = Pipe()
        guard (try? p.run()) != nil else { return (nil, false) }
        p.waitUntilExit()
        let data = out.fileHandleForReading.readDataToEndOfFile()
        guard p.terminationStatus == 0,
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let oauth = json["claudeAiOauth"] as? [String: Any],
              let token = oauth["accessToken"] as? String else { return (nil, false) }
        if let exp = (oauth["expiresAt"] as? NSNumber)?.doubleValue, exp / 1000 < Date().timeIntervalSince1970 {
            return (nil, true)
        }
        return (token, false)
    }

    static func readClaude() async -> ([Limit], String?) {
        // 1) Můstek ze stavového řádku Claude Code (bez přístupu k přihlašovacím údajům)
        let bridged = readBridge()
        if !bridged.isEmpty { return (bridged, nil) }
        // 2) Přihlášení terminálového Claude Code
        var (token, expired) = claudeToken()
        if token == nil, !expired { (token, expired) = claudeTokenFromFile() }
        guard let token else {
            if expired { return ([], "usage.expired") }
            // Diagnostika: běží stavový řádek? Je CLI nainstalované?
            if FileManager.default.fileExists(atPath: bridgeURL.path) { return ([], "usage.waitLimits") }
            if isBridgeInstalled { return ([], "usage.loginCLI") }
            return ([], "usage.noCLI")
        }
        var req = URLRequest(url: URL(string: "https://api.anthropic.com/api/oauth/usage")!)
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        req.setValue("oauth-2025-04-20", forHTTPHeaderField: "anthropic-beta")
        req.timeoutInterval = 15
        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              (resp as? HTTPURLResponse)?.statusCode == 200,
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return ([], "usage.error") }

        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let isoPlain = ISO8601DateFormatter()
        var out: [Limit] = []
        for (key, label) in [("five_hour", "5h"), ("seven_day", "7d")] {
            guard let w = json[key] as? [String: Any], let used = (w["utilization"] as? NSNumber)?.doubleValue else { continue }
            let resetStr = w["resets_at"] as? String
            let reset = resetStr.flatMap { iso.date(from: $0) ?? isoPlain.date(from: $0) }
            out.append(Limit(label: label, usedPercent: used, resetsAt: reset))
        }
        return (out, out.isEmpty ? "usage.error" : nil)
    }
}

extension UserDefaults {
    @objc dynamic var usageEnabled: Bool { bool(forKey: "usageEnabled") }
}

import AppKit

/// Kontrola aktualizací: jednou denně stáhne malý JSON z webu (Info.plist, klíč `ZarezUpdateURL`):
/// { "version": "1.0.1", "url": "https://…/Zarez-1.0.1.dmg", "sha256": "…", "notes_cs": "…", "notes_en": "…" }
///
/// Novou verzi umí i nainstalovat (UpdateInstaller): na klik, nebo sama, když je zapnutá automatická instalace –
/// stáhne a ověří se hned, vymění se až v klidné chvíli (nejsi u Macu, agenti nic nedělají, výřez je zavřený).
@MainActor
final class UpdateChecker: ObservableObject {
    struct Release: Decodable, Equatable {
        let version: String
        let url: String
        let notes_cs: String?
        let notes_en: String?
        let sha256: String?
    }

    enum Install: Equatable {
        case idle
        case downloading
        /// Staženo a ověřeno, čeká na instalaci.
        case ready
        case installing
        case failed(String)
    }

    @Published private(set) var available: Release?
    @Published private(set) var lastCheck: Date?
    @Published private(set) var install: Install = .idle
    private var preparedDMG: URL?
    private var timer: Timer?
    private var quietTimer: Timer?

    /// Je teď vhodná chvíle na restart (nastaví AppDelegate).
    var isQuiet: () -> Bool = { false }

    nonisolated static var currentVersion: String { Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0" }
    nonisolated static var feedURL: URL? {
        (Bundle.main.infoDictionary?["ZarezUpdateURL"] as? String).flatMap { $0.isEmpty ? nil : URL(string: $0) }
    }

    /// Instalovat samo (výchozí zapnuto). Vývojové sestavení se samo nikdy nepřepíše.
    nonisolated static var autoInstall: Bool {
        #if ZAREZ_DEV
        return false
        #else
        return UserDefaults.standard.bool(forKey: "autoUpdate")
        #endif
    }

    /// Umí se tahle kopie vyměnit sama (podpis Developer ID, zapisovatelné umístění, ne z DMG)?
    nonisolated static var canInstall: Bool {
        UpdateInstaller.replaceableBundle() != nil && (try? UpdateInstaller.currentRequirement()) != nil
    }

    func start() {
        guard Self.feedURL != nil else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 20) { [weak self] in self?.check() }
        timer = Timer.scheduledTimer(withTimeInterval: 24 * 3600, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.check() }
        }
    }

    func check() {
        guard let url = Self.feedURL else { return }
        var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData)
        req.setValue("Zarez/\(Self.currentVersion)", forHTTPHeaderField: "User-Agent")
        Task { [weak self] in
            let data = try? await URLSession.shared.data(for: req).0
            self?.received(data.flatMap { try? JSONDecoder().decode(Release.self, from: $0) })
        }
    }

    private func received(_ r: Release?) {
        lastCheck = Date()
        guard let r, Self.isNewer(r.version, than: Self.currentVersion) else {
            available = nil
            return
        }
        if available != r {
            available = r
            preparedDMG = nil
            install = .idle
        }
        // Nepovedená příprava se zkusí znovu při další (denní) kontrole.
        if case .failed = install { install = .idle }
        if Self.autoInstall, Self.canInstall, install == .idle { prepare(thenInstall: false) }
    }

    /// Porovná verze typu 1.2.10 > 1.2.9.
    nonisolated static func isNewer(_ a: String, than b: String) -> Bool {
        let pa = a.split(separator: ".").map { Int($0) ?? 0 }, pb = b.split(separator: ".").map { Int($0) ?? 0 }
        for i in 0..<max(pa.count, pb.count) {
            let x = i < pa.count ? pa[i] : 0, y = i < pb.count ? pb[i] : 0
            if x != y { return x > y }
        }
        return false
    }

    /// Ruční cesta: otevřít DMG v prohlížeči.
    func openDownload() {
        if let s = available?.url, let u = URL(string: s) { NSWorkspace.shared.open(u) }
    }

    /// Klik na „Aktualizovat“: stáhnout (pokud ještě není), ověřit, nainstalovat a restartovat.
    func installNow() {
        guard Self.canInstall else { return openDownload() }
        if install == .ready, let dmg = preparedDMG, FileManager.default.fileExists(atPath: dmg.path) { return finish() }
        prepare(thenInstall: true)
    }

    // MARK: - Příprava a instalace

    private func prepare(thenInstall: Bool) {
        guard let r = available, let url = URL(string: r.url), install != .downloading, install != .installing,
              let bundleID = Bundle.main.bundleIdentifier else { return }
        install = .downloading
        Task { [weak self] in
            do {
                let dmg = try await UpdateInstaller.prepare(url: url, version: r.version, sha256: r.sha256, bundleID: bundleID)
                guard let self, self.available == r else { return }
                self.preparedDMG = dmg
                self.install = .ready
                if thenInstall { self.finish() } else { self.watchForQuietMoment() }
            } catch {
                self?.install = .failed(error.localizedDescription)
            }
        }
    }

    /// Automatická instalace: jednou za minutu se podívat, jestli je klid.
    private func watchForQuietMoment() {
        quietTimer?.invalidate()
        quietTimer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] t in
            MainActor.assumeIsolated {
                guard let self else { return t.invalidate() }
                guard self.install == .ready else { t.invalidate(); self.quietTimer = nil; return }
                if Self.autoInstall, self.isQuiet() { self.finish() }
            }
        }
        quietTimer?.tolerance = 15
    }

    private func finish() {
        guard let r = available, let dmg = preparedDMG, let target = UpdateInstaller.replaceableBundle(),
              let bundleID = Bundle.main.bundleIdentifier else {
            install = .failed(UpdateInstaller.Failure.notReplaceable.localizedDescription)
            return
        }
        quietTimer?.invalidate()
        quietTimer = nil
        install = .installing
        Task { [weak self] in
            do {
                try await UpdateInstaller.installPrepared(dmg: dmg, over: target, bundleID: bundleID, version: r.version)
                // Po restartu se ukáže hláška „Zářez je aktualizovaný“.
                UserDefaults.standard.set(r.version, forKey: "updatedTo")
                UpdateInstaller.relaunch(target)
                NSApp.terminate(nil)
            } catch {
                self?.install = .failed(error.localizedDescription)
            }
        }
    }

    /// Po startu: právě proběhla aktualizace? Vrátí novou verzi (jednou) a uklidí stažený DMG.
    nonisolated static func consumeJustUpdated() -> String? {
        guard let version = UserDefaults.standard.string(forKey: "updatedTo") else { return nil }
        UserDefaults.standard.removeObject(forKey: "updatedTo")
        try? FileManager.default.removeItem(at: UpdateInstaller.cacheDirectory())
        return version == currentVersion ? version : nil
    }
}

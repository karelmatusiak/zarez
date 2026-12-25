import Foundation
import XCTest

/// Společné cesty a přepínače pro testy.
///
/// Nic tu není vázané na konkrétní Mac: kořen projektu se odvozuje z umístění tohoto souboru,
/// pracovní soubory jdou do dočasné složky a testy, které potřebují vydané DMG, nainstalovanou
/// aplikaci nebo internet, se bez nich přeskočí (v GitHub Actions tedy běží všechno ostatní).
enum TestEnv {
    /// Složka s Package.swift.
    static let packageRoot = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()  // ZarezTests
        .deletingLastPathComponent()  // Tests
        .deletingLastPathComponent()

    /// Zdrojáky aplikace (i přes symbolický odkaz).
    static var sources: URL {
        packageRoot.appendingPathComponent("Sources/Zarez").resolvingSymlinksInPath()
    }

    static var environment: [String: String] { ProcessInfo.processInfo.environment }

    /// Testy běží v CI (GitHub Actions nastavuje CI=true).
    static var isCI: Bool { environment["CI"] != nil }

    /// Testy proti skutečným službám na internetu jen na vyžádání: `ZAREZ_LIVE_TESTS=1 swift test`.
    static var liveNetwork: Bool { environment["ZAREZ_LIVE_TESTS"] == "1" }

    static func skipUnlessLiveNetwork(_ what: String) throws {
        try XCTSkipUnless(liveNetwork, "\(what): jen se ZAREZ_LIVE_TESTS=1 (skutečná služba na internetu)")
    }

    /// Verze aplikace v Resources/Info.plist.
    static var appVersion: String {
        let plist = packageRoot.appendingPathComponent("Resources/Info.plist")
        let info = NSDictionary(contentsOf: plist) as? [String: Any]
        return info?["CFBundleShortVersionString"] as? String ?? "0.0.0"
    }

    /// Verze libovolné aplikace (.app) podle jejího Info.plist.
    static func bundleVersion(of app: URL) -> String? {
        let info = NSDictionary(contentsOf: app.appendingPathComponent("Contents/Info.plist")) as? [String: Any]
        return info?["CFBundleShortVersionString"] as? String
    }

    /// Nová prázdná dočasná složka jen pro tento test; po testu se smaže.
    static func scratch(_ name: String, for test: XCTestCase) throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("ZarezTests", isDirectory: true)
            .appendingPathComponent("\(name)-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        test.addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    /// Kam se ukládají vykreslené obrázky k prohlédnutí: `ZAREZ_RENDER_DIR`, jinak dočasná složka.
    /// Obrázky se nemažou, aby šly po testu otevřít.
    static func renders(_ suite: String) -> URL {
        let base = environment["ZAREZ_RENDER_DIR"].map { URL(fileURLWithPath: $0, isDirectory: true) }
            ?? FileManager.default.temporaryDirectory.appendingPathComponent("ZarezTestRenders", isDirectory: true)
        let url = base.appendingPathComponent(suite, isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// Podepsané a notarizované DMG pro testy instalátoru: `ZAREZ_TEST_DMG`, jinak `dist/Zarez-<verze>.dmg`
    /// (vzniká při vydání a v repozitáři není). Bez něj se test přeskočí.
    static func releasedDMG(version: String? = nil) throws -> URL {
        if let path = environment["ZAREZ_TEST_DMG"] { return URL(fileURLWithPath: path) }
        let dmg = packageRoot.appendingPathComponent("dist/Zarez-\(version ?? appVersion).dmg")
        try XCTSkipUnless(FileManager.default.fileExists(atPath: dmg.path),
                          "Chybí \(dmg.lastPathComponent) – vzniká při vydání (./release.sh), v CI se přeskočí")
        return dmg
    }

    /// Zářez nainstalovaný v /Applications (jen na vývojářově Macu). Testy ho jen čtou nebo kopírují do dočasné složky.
    static func installedApp() throws -> URL {
        let app = URL(fileURLWithPath: "/Applications/Zářez.app")
        try XCTSkipIf(isCI, "V CI není Zářez nainstalovaný")
        try XCTSkipUnless(FileManager.default.fileExists(atPath: app.path), "Zářez není nainstalovaný v /Applications")
        return app
    }

    /// Soubor s testovacími daty z Tests/ZarezTests/Fixtures.
    static func fixture(_ name: String) throws -> URL {
        let folder = try XCTUnwrap(Bundle.module.url(forResource: "Fixtures", withExtension: nil),
                                   "Chybí složka Fixtures v prostředcích testů")
        let url = folder.appendingPathComponent(name)
        XCTAssertTrue(FileManager.default.fileExists(atPath: url.path), "Chybí testovací data \(name)")
        return url
    }
}

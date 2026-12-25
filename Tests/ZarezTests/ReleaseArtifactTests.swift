import Foundation
import Security
import XCTest
@testable import Zarez

// Kontrola připraveného vydání aktuální verze (Resources/Info.plist): DMG z dist/ a update.json připravený na webu.
// Nic se nespouští, DMG se připojuje skrytě (bez okna Finderu) a instaluje se jen do dočasné složky.
// Bez DMG (např. v CI) se kontrola DMG přeskočí. update.json se kontroluje jen na vyžádání:
//   ZAREZ_WEB_DOWNLOADS=<složka webu s update.json a DMG> swift test --filter ReleaseArtifactTests

private let bundleID = "cz.zarez.app"
private let teamID = "5B9SH9Y572"

final class ReleaseArtifactTests: XCTestCase {
    /// Složka webu, ze které se stahuje (update.json + DMG). Bez ní se test přeskočí.
    private func webDownloads() throws -> URL {
        guard let path = TestEnv.environment["ZAREZ_WEB_DOWNLOADS"], !path.isEmpty else {
            throw XCTSkip("update.json: jen se ZAREZ_WEB_DOWNLOADS=<složka webu s update.json a DMG>")
        }
        let web = URL(fileURLWithPath: path, isDirectory: true)
        try XCTSkipUnless(FileManager.default.fileExists(atPath: web.appendingPathComponent("update.json").path),
                          "Ve složce ZAREZ_WEB_DOWNLOADS chybí update.json")
        return web
    }

    private func release(in web: URL) throws -> UpdateChecker.Release {
        try JSONDecoder().decode(UpdateChecker.Release.self, from: Data(contentsOf: web.appendingPathComponent("update.json")))
    }

    /// Adresa DMG: na webu leží vedle update.json, jehož adresu má aplikace v Info.plist (ZarezUpdateURL).
    private func downloadURL(version: String) throws -> String {
        let plist = TestEnv.packageRoot.appendingPathComponent("Resources/Info.plist")
        let info = try XCTUnwrap(NSDictionary(contentsOf: plist) as? [String: Any], "Nejde přečíst Resources/Info.plist")
        let feed = try XCTUnwrap((info["ZarezUpdateURL"] as? String).flatMap { URL(string: $0) }, "Info.plist nemá ZarezUpdateURL")
        return feed.deletingLastPathComponent().appendingPathComponent("Zarez-\(version).dmg").absoluteString
    }

    /// Verze starších vydání podle DMG v dist/ a na webu (Zarez-<verze>.dmg, jen číslice a tečky), kromě `current`.
    private func previousVersions(except current: String, in folders: [URL]) -> Set<String> {
        var versions = Set<String>()
        for folder in folders {
            let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
            for name in names where name.hasPrefix("Zarez-") && name.hasSuffix(".dmg") {
                let version = String(name.dropFirst("Zarez-".count).dropLast(".dmg".count))
                guard !version.isEmpty, version.allSatisfy({ $0.isASCII && ($0.isNumber || $0 == ".") }) else { continue }
                if version != current { versions.insert(version) }
            }
        }
        return versions
    }

    /// Jiná verze než `version` (o jedna vyšší poslední číslo): 1.5.0 → 1.5.1.
    private func otherVersion(than version: String) -> String {
        var parts = version.split(separator: ".").map { Int($0) ?? 0 }
        if parts.isEmpty { parts = [0] }
        parts[parts.count - 1] += 1
        return parts.map(String.init).joined(separator: ".")
    }

    func testUpdateJSONMatchesDMG() throws {
        let web = try webDownloads()
        let version = TestEnv.appVersion
        let r = try release(in: web)
        XCTAssertEqual(r.version, version, "update.json ohlašuje verzi z Info.plist")
        XCTAssertEqual(r.url, try downloadURL(version: version))
        // Aplikace porovnává SHA-256 malými písmeny (UpdateInstaller.download).
        let sha256 = try XCTUnwrap(r.sha256, "update.json uvádí SHA-256").lowercased()
        XCTAssertEqual(try UpdateInstaller.sha256(of: web.appendingPathComponent("Zarez-\(version).dmg")), sha256, "na webu je stejné DMG")
        // DMG z dist/ (vzniká při vydání); když chybí, porovná se jen DMG na webu.
        if let dmg = try? TestEnv.releasedDMG() {
            XCTAssertEqual(try UpdateInstaller.sha256(of: dmg), sha256, "v dist/ je stejné DMG jako na webu")
        }
        // Všechna starší vydání musí novou verzi brát jako novější, jinak se jim aktualizace neukáže.
        let dist = TestEnv.packageRoot.appendingPathComponent("dist", isDirectory: true)
        for previous in previousVersions(except: version, in: [dist, web]) {
            XCTAssertTrue(UpdateChecker.isNewer(r.version, than: previous), "\(r.version) není novější než \(previous)")
        }
        XCTAssertFalse((r.notes_cs ?? "").isEmpty); XCTAssertFalse((r.notes_en ?? "").isEmpty)
    }

    func testDMGPassesInstallerChecks() throws {
        let dmg = try TestEnv.releasedDMG()
        let version = TestEnv.appVersion
        let req = try UpdateInstaller.requirement(bundleID: bundleID, teamID: teamID)
        try UpdateInstaller.check(dmg: dmg, requirement: req, bundleID: bundleID, version: version)
        // DMG s jinou verzí, než ohlašuje update.json, se nesmí přijmout.
        XCTAssertThrowsError(try UpdateInstaller.check(dmg: dmg, requirement: req, bundleID: bundleID, version: otherVersion(than: version))) {
            XCTAssertEqual($0 as? UpdateInstaller.Failure, .version)
        }

        let work = try TestEnv.scratch("install", for: self)
        let target = work.appendingPathComponent("Zářez.app")
        try FileManager.default.createDirectory(at: target.appendingPathComponent("Contents"), withIntermediateDirectories: true)
        try UpdateInstaller.install(dmg: dmg, over: target, requirement: req, bundleID: bundleID, version: version)
        try UpdateInstaller.verify(app: target, requirement: req, bundleID: bundleID, version: version)
        XCTAssertEqual(TestEnv.bundleVersion(of: target), version)
        XCTAssertTrue(FileManager.default.fileExists(atPath: target.appendingPathComponent("Contents/Resources/LICENSE.txt").path))
    }
}

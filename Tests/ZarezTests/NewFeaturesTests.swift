import AppKit
import Security
import SwiftUI
import XCTest
@testable import Zarez

// Testy tří novinek: převod měn (ČNB), instalace aktualizace, opakování CI. Nic se nezobrazuje na obrazovce,
// nic se nestahuje z internetu a nic se nespouští na GitHubu.
//
// Testy instalátoru pracují se skutečným podepsaným DMG (TestEnv.releasedDMG) a s nainstalovaným Zářezem
// (TestEnv.installedApp), obojí jen čtou; instaluje se výhradně do dočasné složky. Bez nich (v CI) se přeskočí.

/// Návrhový požadavek vydaného Zářezu (`codesign -d -r-`): Developer ID týmu, kterým podepisuje release.sh.
private let developerID = #"identifier "cz.zarez.app" and anchor apple generic and certificate 1[field.1.2.840.113635.100.6.2.6] /* exists */ and certificate leaf[field.1.2.840.113635.100.6.1.13] /* exists */ and certificate leaf[subject.OU] = "5B9SH9Y572""#

// MARK: - Dotazy na měny

final class CurrencyQueryTests: XCTestCase {
    private func q(_ s: String) -> CurrencyQuery? { CurrencyQuery.parse(s) }

    func testRecognizesCommonForms() {
        XCTAssertEqual(q("250 eur"), CurrencyQuery(amount: 250, from: "EUR", to: []))
        XCTAssertEqual(q("250eur"), CurrencyQuery(amount: 250, from: "EUR", to: []))
        XCTAssertEqual(q("€250"), CurrencyQuery(amount: 250, from: "EUR", to: []))
        XCTAssertEqual(q("eur 250"), CurrencyQuery(amount: 250, from: "EUR", to: []))
        XCTAssertEqual(q("$5"), CurrencyQuery(amount: 5, from: "USD", to: []))
        XCTAssertEqual(q("2k usd"), CurrencyQuery(amount: 2000, from: "USD", to: []))
        XCTAssertEqual(q("1.5k eur"), CurrencyQuery(amount: 1500, from: "EUR", to: []))
        XCTAssertEqual(q("2 kc"), CurrencyQuery(amount: 2, from: "CZK", to: []))
        XCTAssertEqual(q("  300 Kč "), CurrencyQuery(amount: 300, from: "CZK", to: []))
        XCTAssertEqual(q("20 liber"), CurrencyQuery(amount: 20, from: "GBP", to: []))
        XCTAssertEqual(q("5000 forintů"), CurrencyQuery(amount: 5000, from: "HUF", to: []))
    }

    func testTargets() {
        XCTAssertEqual(q("1 000 kč na eur"), CurrencyQuery(amount: 1000, from: "CZK", to: ["EUR"]))
        XCTAssertEqual(q("100 usd to gbp"), CurrencyQuery(amount: 100, from: "USD", to: ["GBP"]))
        XCTAssertEqual(q("100 usd v kč"), CurrencyQuery(amount: 100, from: "USD", to: ["CZK"]))
        XCTAssertEqual(q("50 € → $"), CurrencyQuery(amount: 50, from: "EUR", to: ["USD"]))
        XCTAssertEqual(q("250 eur")?.targets, ["CZK"])
        XCTAssertEqual(q("1000 kč")?.targets, ["EUR", "USD"])
    }

    func testNumbers() {
        XCTAssertEqual(q("12,50 eur")?.amount, 12.5)
        XCTAssertEqual(q("12.5 eur")?.amount, 12.5)
        XCTAssertEqual(q("1.500 eur")?.amount, 1500)
        XCTAssertEqual(q("1,500,000 usd")?.amount, 1_500_000)
        XCTAssertEqual(q("1.234,56 eur")?.amount, 1234.56)
        XCTAssertEqual(q("1 000,50 kč")?.amount, 1000.5)
        XCTAssertEqual(q("1\u{00A0}000 kč")?.amount, 1000)
        XCTAssertNil(CurrencyQuery.number("1.50.0"))
    }

    func testIgnoresOrdinaryText() {
        XCTAssertNil(q("zubař v 16"))
        XCTAssertNil(q("2 kg"))
        XCTAssertNil(q("koupit 2 kg"))
        XCTAssertNil(q("eur 250 usd"), "měna před i za číslem")
        XCTAssertNil(q("0 eur"))
        XCTAssertNil(q("250 eur na eur"))
        XCTAssertNil(q("250"))
        XCTAssertNil(q("eur"))
        XCTAssertNil(q("2 hodiny"))
        XCTAssertNil(q(String(repeating: "1", count: 70) + " eur"))
    }

    @MainActor
    func testUnknownThreeLetterWordsNeedTheRateSheet() {
        // „3 dny“ projde parserem jako kód DNY, ale paleta ho ukáže, jen když ho zná kurzovní lístek.
        XCTAssertEqual(q("3 dny")?.from, "DNY")
        let rates = ExchangeRates(persist: false)
        XCTAssertFalse(rates.knows("DNY"))
        XCTAssertTrue(rates.knows("EUR"))
        XCTAssertTrue(rates.knows("CZK"))
    }
}

// MARK: - Kurzy ČNB

@MainActor
final class ExchangeRatesTests: XCTestCase {
    private let sample = Data(#"""
    {"rates":[
     {"validFor":"2026-12-07","order":234,"country":"EMU","currency":"euro","amount":1,"currencyCode":"EUR","rate":24.315},
     {"validFor":"2026-12-07","order":234,"country":"USA","currency":"dollar","amount":1,"currencyCode":"USD","rate":20.5},
     {"validFor":"2026-12-07","order":234,"country":"United Kingdom","currency":"pound","amount":1,"currencyCode":"GBP","rate":27.6},
     {"validFor":"2026-12-07","order":234,"country":"Hungary","currency":"forint","amount":100,"currencyCode":"HUF","rate":6.2},
     {"validFor":"2026-12-07","order":234,"country":"Japan","currency":"yen","amount":100,"currencyCode":"JPY","rate":13.5},
     {"validFor":"2026-12-07","order":234,"country":"Philippines","currency":"peso","amount":1,"currencyCode":"PHP","rate":0.35}
    ]}
    """#.utf8)

    func testParse() throws {
        let p = try ExchangeRates.parse(sample)
        XCTAssertEqual(p.validFor, "2026-12-07")
        XCTAssertEqual(p.rates.count, 6)
        XCTAssertEqual(p.rates["HUF"]?.perUnit ?? 0, 0.062, accuracy: 1e-12)
        XCTAssertThrowsError(try ExchangeRates.parse(Data(#"{"rates":[]}"#.utf8)))
        XCTAssertThrowsError(try ExchangeRates.parse(Data("<html>".utf8)))
    }

    func testConvert() throws {
        let rates = try ExchangeRates.parse(sample).rates
        let eur = ExchangeRates.convert(CurrencyQuery(amount: 250, from: "EUR", to: []), rates: rates)
        XCTAssertEqual(eur.count, 1)
        XCTAssertEqual(eur[0].to, "CZK")
        XCTAssertEqual(eur[0].result, 6078.75, accuracy: 1e-9)
        XCTAssertEqual(eur[0].shown.code, "EUR")

        let czk = ExchangeRates.convert(CurrencyQuery(amount: 1000, from: "CZK", to: []), rates: rates)
        XCTAssertEqual(czk.map(\.to), ["EUR", "USD"])
        XCTAssertEqual(czk[0].result, 1000 / 24.315, accuracy: 1e-9)
        XCTAssertEqual(czk[1].shown.code, "USD", "u korun se ukazuje kurz cílové měny")

        let huf = ExchangeRates.convert(CurrencyQuery(amount: 10_000, from: "HUF", to: []), rates: rates)
        XCTAssertEqual(huf[0].result, 620, accuracy: 1e-9, "forint je za 100")

        let cross = ExchangeRates.convert(CurrencyQuery(amount: 100, from: "USD", to: ["GBP"]), rates: rates)
        XCTAssertEqual(cross[0].result, 100 * 20.5 / 27.6, accuracy: 1e-9)

        XCTAssertTrue(ExchangeRates.convert(CurrencyQuery(amount: 1, from: "ABC", to: []), rates: rates).isEmpty)
        XCTAssertTrue(ExchangeRates.convert(CurrencyQuery(amount: 1, from: "EUR", to: ["XYZ"]), rates: rates).isEmpty)
    }

    func testRefreshUsesFetchAndCaching() throws {
        let rates = ExchangeRates(persist: false)
        XCTAssertTrue(rates.needsRefresh())
        var calls = 0
        rates.fetch = { [sample] done in calls += 1; done(sample) }

        let fetched = date("2026-12-07T15:00:00+01:00")
        rates.ensureFresh(now: fetched)
        XCTAssertEqual(rates.state, .loading)
        rates.ensureFresh(now: fetched)
        XCTAssertEqual(calls, 1, "během stahování se nestahuje znovu")
        wait { rates.state != .loading }
        XCTAssertEqual(rates.state, .idle)
        XCTAssertEqual(rates.sheet?.validFor, "2026-12-07")
        XCTAssertTrue(rates.knows("PHP"), "měny z lístku se pak poznají i bez aliasu")

        XCTAssertFalse(rates.needsRefresh(now: date("2026-12-07T23:00:00+01:00")), "stejný den")
        XCTAssertTrue(rates.needsRefresh(now: date("2026-12-08T10:00:00+01:00")), "jiný den a přes hodinu")
        // Ráno před 14:30 ČNB vrací ještě včerejší lístek – další pokus nejdřív za hodinu.
        rates.ensureFresh(now: date("2026-12-08T10:00:00+01:00"))
        wait { rates.state != .loading }
        XCTAssertEqual(calls, 2)
        XCTAssertEqual(rates.sheet?.validFor, "2026-12-07")
        XCTAssertFalse(rates.needsRefresh(now: date("2026-12-08T10:30:00+01:00")), "jiný den, ale stažené před chvílí")
        XCTAssertTrue(rates.needsRefresh(now: date("2026-12-08T11:30:00+01:00")))

        let conversions = rates.convert(CurrencyQuery(amount: 250, from: "EUR", to: []))
        XCTAssertEqual(conversions.first?.result ?? 0, 6078.75, accuracy: 1e-9)
    }

    func testFailedFetch() {
        let rates = ExchangeRates(persist: false)
        rates.fetch = { done in done(nil) }
        rates.ensureFresh()
        wait { rates.state != .loading }
        XCTAssertEqual(rates.state, .failed)
        XCTAssertNil(rates.sheet)
        XCTAssertTrue(rates.convert(CurrencyQuery(amount: 1, from: "EUR", to: [])).isEmpty)
    }

    func testDayIsPragueTime() {
        XCTAssertEqual(ExchangeRates.day(date("2026-12-07T23:30:00Z")), "2026-12-08")
        XCTAssertEqual(ExchangeRates.day(date("2026-07-01T21:59:00Z")), "2026-07-01")
    }

    func testText() {
        let cs = Locale(identifier: "cs_CZ"), en = Locale(identifier: "en_US")
        let czk = ExchangeRates.format(6078.75, code: "CZK", locale: cs)
        XCTAssertEqual(czk.replacingOccurrences(of: "\u{00A0}", with: " ").replacingOccurrences(of: "\u{202F}", with: " "),
                       "6 078,75 Kč")
        XCTAssertEqual(ExchangeRates.format(250, code: "EUR", locale: en), "€250.00")
        XCTAssertTrue(ExchangeRates.format(0.0412, code: "EUR", locale: en).hasSuffix("0.0412"))
        XCTAssertEqual(ExchangeRates.plain(6078.75, locale: cs), "6078,75")
        XCTAssertEqual(ExchangeRates.plain(6078.75, locale: en), "6078.75")
        XCTAssertEqual(ExchangeRates.plain(0.0412, locale: cs), "0,0412")
        // Den lístku je pražský a platí v každém časovém pásmu Macu (CI běží v UTC).
        XCTAssertEqual(ExchangeRates.shortDay("2026-12-07", locale: cs).unicodeScalars
            .map { CharacterSet.whitespaces.contains($0) ? " " : String($0) }.joined(), "7. 12.")
        XCTAssertEqual(ExchangeRates.shortDay("2026-12-07", locale: en), "12/7")
    }

    private func date(_ iso: String) -> Date { ISO8601DateFormatter().date(from: iso)! }

    private func wait(_ condition: @escaping () -> Bool) {
        let deadline = Date().addingTimeInterval(3)
        while !condition() && Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
    }
}

// MARK: - Instalace aktualizace (skutečné podepsané DMG a nainstalovaný Zářez, nic se nerestartuje)

final class UpdateInstallerTests: XCTestCase {
    private var work: URL!
    /// Sem se kopíruje vydané DMG – připojuje se jen tahle kopie.
    private var dmgFolder: URL!

    override func setUpWithError() throws {
        work = try TestEnv.scratch("install", for: self)
        dmgFolder = try TestEnv.scratch("install-dmg", for: self)
    }

    private func requirement(_ text: String = developerID) throws -> SecRequirement {
        var r: SecRequirement?
        XCTAssertEqual(SecRequirementCreateWithString(text as CFString, [], &r), errSecSuccess)
        return try XCTUnwrap(r)
    }

    /// Nainstalovaný Zářez a jeho skutečná verze (jen se čte, případně kopíruje do dočasné složky).
    private func installedApp() throws -> (url: URL, version: String) {
        let app = try TestEnv.installedApp()
        return (app, try XCTUnwrap(TestEnv.bundleVersion(of: app), "\(app.lastPathComponent) nemá v Info.plist verzi"))
    }

    /// Vydané DMG zkopírované do dočasné složky testu a verze aplikace, kterou v něm čekáme: z názvu „Zarez-1.5.0.dmg“
    /// (výchozí je dist/Zarez-<verze z Info.plist>.dmg), u jinak pojmenovaného DMG (ZAREZ_TEST_DMG) ta, kterou má aplikace
    /// uvnitř. Připojuje se jen kopie, takže ji kontrola odpojení nesplete s jiným DMG, které je zrovna připojené.
    private func releasedDMG() throws -> (url: URL, version: String) {
        let original = try TestEnv.releasedDMG()
        let copy = dmgFolder.appendingPathComponent(original.lastPathComponent)
        try FileManager.default.copyItem(at: original, to: copy)
        let name = original.deletingPathExtension().lastPathComponent
        if name.hasPrefix("Zarez-") {
            let version = String(name.dropFirst("Zarez-".count))
            if !version.isEmpty, version.allSatisfy({ $0.isNumber || $0 == "." }) { return (copy, version) }
        }
        let point = try UpdateInstaller.mount(copy)
        defer { UpdateInstaller.detach(point) }
        let app = try UpdateInstaller.findApp(in: point, bundleID: "cz.zarez.app")
        return (copy, try XCTUnwrap(TestEnv.bundleVersion(of: app)))
    }

    /// Verze, kterou aplikace určitě nemá: o jednu vyšší (1.4.0 → 1.5.0).
    private func newer(than version: String) -> String {
        let parts = version.split(separator: ".").map { Int($0) ?? 0 }
        return "\(parts.first ?? 0).\((parts.count > 1 ? parts[1] : 0) + 1).0"
    }

    /// SHA-256 vydaného DMG: aplikace ho při samoinstalaci porovnává s update.json, kam ho publish.sh zapisuje
    /// přes `shasum -a 256`. Platí pro jakékoli DMG, nejen pro jednu verzi.
    func testChecksumOfReleasedDMG() throws {
        let dmg = try TestEnv.releasedDMG()
        let sum = try UpdateInstaller.sha256(of: dmg)
        XCTAssertEqual(sum.count, 64)
        XCTAssertTrue(sum.allSatisfy { "0123456789abcdef".contains($0) }, sum)
        XCTAssertEqual(try UpdateInstaller.sha256(of: dmg), sum, "stejný soubor, stejný součet")
        XCTAssertEqual(try shasum(dmg), sum, "stejně jako shasum -a 256 v publish.sh")

        // update.json, který na toto DMG ukazuje, musí uvádět stejný součet: vedle DMG v dist/ (po publish.sh)
        // a ve složce webu, odkud si ho aplikace stahuje (ZAREZ_WEB_DOWNLOADS=…/public/downloads/zarez).
        var feeds = [dmg.deletingLastPathComponent().appendingPathComponent("update.json")]
        if let web = TestEnv.environment["ZAREZ_WEB_DOWNLOADS"] {
            let feed = URL(fileURLWithPath: web, isDirectory: true).appendingPathComponent("update.json")
            XCTAssertTrue(FileManager.default.fileExists(atPath: feed.path), "ZAREZ_WEB_DOWNLOADS: chybí update.json")
            feeds.append(feed)
        }
        for feed in feeds where FileManager.default.fileExists(atPath: feed.path) {
            let release = try JSONDecoder().decode(UpdateChecker.Release.self, from: Data(contentsOf: feed))
            // update.json jiného vydání (nebo z release.sh, ještě bez součtu) se s tímto DMG neporovnává.
            guard URL(string: release.url)?.lastPathComponent == dmg.lastPathComponent, let expected = release.sha256 else { continue }
            XCTAssertEqual(expected.lowercased(), sum, feed.path)
        }
    }

    func testInstalledAppPassesSignatureCheck() throws {
        let installed = try installedApp()
        try UpdateInstaller.verify(app: installed.url, requirement: requirement(), bundleID: "cz.zarez.app", version: installed.version)
        let simple = try UpdateInstaller.requirement(bundleID: "cz.zarez.app", teamID: "5B9SH9Y572")
        try UpdateInstaller.verify(app: installed.url, requirement: simple, bundleID: "cz.zarez.app", version: installed.version)
    }

    func testRejectsWrongTeamBundleOrVersion() throws {
        let installed = try installedApp()
        let otherTeam = try UpdateInstaller.requirement(bundleID: "cz.zarez.app", teamID: "ABCDE12345")
        XCTAssertThrowsError(try UpdateInstaller.verify(app: installed.url, requirement: otherTeam, bundleID: "cz.zarez.app",
                                                        version: installed.version)) {
            guard case UpdateInstaller.Failure.signature = $0 else { return XCTFail("\($0)") }
        }
        let otherID = try UpdateInstaller.requirement(bundleID: "com.example.app", teamID: "5B9SH9Y572")
        XCTAssertThrowsError(try UpdateInstaller.verify(app: installed.url, requirement: otherID, bundleID: "cz.zarez.app",
                                                        version: installed.version))
        XCTAssertThrowsError(try UpdateInstaller.verify(app: installed.url, requirement: requirement(), bundleID: "cz.zarez.app",
                                                        version: newer(than: installed.version))) {
            XCTAssertEqual($0 as? UpdateInstaller.Failure, .version)
        }
    }

    func testRejectsTamperedCopy() throws {
        let installed = try installedApp()
        let copy = work.appendingPathComponent("Zářez.app")
        XCTAssertEqual(UpdateInstaller.run("/usr/bin/ditto", [installed.url.path, copy.path]), 0)
        try UpdateInstaller.verify(app: copy, requirement: requirement(), bundleID: "cz.zarez.app", version: installed.version)
        let resource = try XCTUnwrap(FileManager.default.enumerator(at: copy.appendingPathComponent("Contents/Resources"),
                                                                    includingPropertiesForKeys: nil)?
            .compactMap { $0 as? URL }.first { $0.pathExtension == "png" || $0.pathExtension == "icns" })
        try Data("změněno".utf8).write(to: resource)
        XCTAssertThrowsError(try UpdateInstaller.verify(app: copy, requirement: requirement(), bundleID: "cz.zarez.app",
                                                        version: installed.version)) {
            guard case UpdateInstaller.Failure.signature = $0 else { return XCTFail("\($0)") }
        }
    }

    func testCheckDMG() throws {
        let dmg = try releasedDMG()
        try UpdateInstaller.check(dmg: dmg.url, requirement: requirement(), bundleID: "cz.zarez.app", version: dmg.version)
        XCTAssertThrowsError(try UpdateInstaller.check(dmg: dmg.url, requirement: requirement(), bundleID: "cz.zarez.app",
                                                       version: newer(than: dmg.version)))
        XCTAssertThrowsError(try UpdateInstaller.check(dmg: dmg.url, requirement: requirement(), bundleID: "com.example.app",
                                                       version: dmg.version)) {
            XCTAssertEqual($0 as? UpdateInstaller.Failure, .noApp)
        }
        let junk = work.appendingPathComponent("junk.dmg")
        try Data("not a disk image".utf8).write(to: junk)
        XCTAssertThrowsError(try UpdateInstaller.check(dmg: junk, requirement: requirement(), bundleID: "cz.zarez.app",
                                                       version: dmg.version)) {
            XCTAssertEqual($0 as? UpdateInstaller.Failure, .mount)
        }
        XCTAssertFalse(mountedUpdateVolumes(), "DMG se po kontrole odpojí")
        // Kontrola odpojení musí připojené DMG opravdu poznat.
        let point = try UpdateInstaller.mount(dmg.url)
        XCTAssertTrue(mountedUpdateVolumes())
        UpdateInstaller.detach(point)
        XCTAssertFalse(mountedUpdateVolumes())
    }

    func testInstallReplacesTargetBundle() throws {
        // Stará „aplikace“ v dočasné složce; po instalaci na jejím místě musí být podepsaná verze z DMG.
        let dmg = try releasedDMG()
        let target = work.appendingPathComponent("Zářez.app")
        try FileManager.default.createDirectory(at: target.appendingPathComponent("Contents"), withIntermediateDirectories: true)
        try Data("stará".utf8).write(to: target.appendingPathComponent("Contents/old-marker"))

        try UpdateInstaller.install(dmg: dmg.url, over: target, requirement: requirement(), bundleID: "cz.zarez.app", version: dmg.version)

        XCTAssertFalse(FileManager.default.fileExists(atPath: target.appendingPathComponent("Contents/old-marker").path))
        try UpdateInstaller.verify(app: target, requirement: requirement(), bundleID: "cz.zarez.app", version: dmg.version)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: work.path), ["Zářez.app"], "nic navíc vedle")
        XCTAssertFalse(mountedUpdateVolumes())
    }

    func testInstallKeepsTargetWhenCheckFails() throws {
        let dmg = try releasedDMG()
        let target = work.appendingPathComponent("Zářez.app")
        try FileManager.default.createDirectory(at: target.appendingPathComponent("Contents"), withIntermediateDirectories: true)
        try Data("stará".utf8).write(to: target.appendingPathComponent("Contents/old-marker"))
        XCTAssertThrowsError(try UpdateInstaller.install(dmg: dmg.url, over: target, requirement: requirement(),
                                                         bundleID: "cz.zarez.app", version: "9.9.9"))
        XCTAssertTrue(FileManager.default.fileExists(atPath: target.appendingPathComponent("Contents/old-marker").path))
        XCTAssertFalse(mountedUpdateVolumes(), "DMG se odpojí i po neúspěchu")
    }

    func testReplaceableBundle() throws {
        let app = work.appendingPathComponent("Zářez.app")
        try FileManager.default.createDirectory(at: app, withIntermediateDirectories: true)
        XCTAssertEqual(UpdateInstaller.replaceableBundle(app), app)
        XCTAssertNil(UpdateInstaller.replaceableBundle(work.appendingPathComponent("Zarez")))
        XCTAssertNil(UpdateInstaller.replaceableBundle(URL(fileURLWithPath: "/Volumes/Zářez/Zářez.app")))
        XCTAssertNil(UpdateInstaller.replaceableBundle(
            URL(fileURLWithPath: "/private/var/folders/x/AppTranslocation/ABC/d/Zářez.app")))
        XCTAssertNil(UpdateInstaller.replaceableBundle(URL(fileURLWithPath: "/System/Applications/Calculator.app")))
    }

    func testDownloadRefusesPlainHTTP() async {
        do {
            _ = try await UpdateInstaller.download(URL(string: "http://example.invalid/Zarez.dmg")!, version: "9.9.9", sha256: nil)
            XCTFail("http se nesmí stáhnout")
        } catch {
            XCTAssertEqual(error as? UpdateInstaller.Failure, .download)
        }
    }

    func testVersionComparison() {
        XCTAssertTrue(UpdateChecker.isNewer("1.5.0", than: "1.4.0"))
        XCTAssertTrue(UpdateChecker.isNewer("1.4.10", than: "1.4.9"))
        XCTAssertFalse(UpdateChecker.isNewer("1.4", than: "1.4.0"))
        XCTAssertFalse(UpdateChecker.isNewer("1.3.9", than: "1.4.0"))
    }

    func testReleaseJSONWithAndWithoutChecksum() throws {
        let withSum = try JSONDecoder().decode(UpdateChecker.Release.self, from: Data(
            #"{"version":"1.5.0","url":"https://jinyuhel.cz/zarez/Zarez-1.5.0.dmg","sha256":"abc","notes_cs":"a","notes_en":"b"}"#.utf8))
        XCTAssertEqual(withSum.sha256, "abc")
        let old = try JSONDecoder().decode(UpdateChecker.Release.self, from: Data(
            #"{"version":"1.4.0","url":"https://jinyuhel.cz/zarez/Zarez-1.4.0.dmg"}"#.utf8))
        XCTAssertNil(old.sha256)
        XCTAssertFalse(UpdateChecker.autoInstall, "vývojové sestavení se samo nikdy neaktualizuje")
    }

    /// SHA-256 podle `shasum -a 256` – tak ho do update.json zapisuje publish.sh.
    private func shasum(_ file: URL) throws -> String {
        let p = Process(), out = Pipe()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/shasum")
        p.arguments = ["-a", "256", file.path]
        p.standardOutput = out
        try p.run()
        let text = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        p.waitUntilExit()
        XCTAssertEqual(p.terminationStatus, 0, "shasum")
        return String(text.prefix { !$0.isWhitespace })
    }

    /// Je některá kopie DMG z tohoto testu pořád připojená? Podle `hdiutil info`, takže nevadí DMG,
    /// která má zrovna připojená jiný proces (třeba souběžně běžící testy).
    private func mountedUpdateVolumes() -> Bool {
        let p = Process(), out = Pipe()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil")
        p.arguments = ["info", "-plist"]
        p.standardOutput = out
        try? p.run()
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        let info = (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any]
        let folder = dmgFolder.resolvingSymlinksInPath().path + "/"
        return ((info?["images"] as? [[String: Any]]) ?? []).contains { image in
            (image["image-path"] as? String).map { URL(fileURLWithPath: $0).resolvingSymlinksInPath().path.hasPrefix(folder) } ?? false
        }
    }
}

// MARK: - Opakování CI

@MainActor
final class GitHubRerunTests: XCTestCase {
    func testFailedRunIDs() {
        let json = Data(#"""
        [{"bucket":"fail","link":"https://github.com/o/r/actions/runs/123/job/456"},
         {"bucket":"fail","link":"https://github.com/o/r/actions/runs/123/job/789"},
         {"bucket":"pass","link":"https://github.com/o/r/actions/runs/999/job/1"},
         {"bucket":"pending","link":"https://github.com/o/r/actions/runs/555/job/1"},
         {"bucket":"fail","link":"https://ci.example.com/build/5"},
         {"bucket":"fail"},
         {"bucket":"fail","link":"https://github.com/o/r/actions/runs/124/job/1"}]
        """#.utf8)
        XCTAssertEqual(GitHubService.failedRunIDs(json), [123, 124])
        XCTAssertEqual(GitHubService.failedRunIDs(Data("[]".utf8)), [])
        XCTAssertEqual(GitHubService.failedRunIDs(Data(#"[{"bucket":"fail","link":"https://ci.example.com/1"}]"#.utf8)), [])
        XCTAssertNil(GitHubService.failedRunIDs(Data()))
        XCTAssertNil(GitHubService.failedRunIDs(Data("no checks reported on the 'x' branch".utf8)))
    }

    func testNotRestartingWithoutRerun() {
        let github = GitHubService()
        XCTAssertFalse(github.isRestarting(failedPR))
        XCTAssertTrue(github.rerunning.isEmpty)
    }

    /// Řádek s neúspěšným CI (s tlačítkem) a další stavy – vykreslené mimo obrazovku do PNG.
    func testRenderRows() throws {
        let l = L10n.shared
        let previous = l.language
        defer { l.language = previous }
        l.language = .cs
        let github = GitHubService()
        let passed = GitHubService.PullRequest(number: 161, title: "Kurzy ČNB v paletě", url: URL(string: "https://github.com/x/zarez/pull/161")!,
                                           repo: "x/zarez", checks: .success)
        let pending = GitHubService.PullRequest(number: 160, title: "Samostatná instalace", url: URL(string: "https://github.com/x/zarez/pull/160")!,
                                            repo: "x/zarez", checks: .pending)
        let review = GitHubService.PullRequest(number: 88, title: "Oprava widgetu", url: URL(string: "https://github.com/x/web/pull/88")!,
                                               repo: "x/web", checks: .failure, author: "kolega")
        github.setPreview(mine: [failedPR, passed, pending], reviews: [review])

        let view = VStack(spacing: 2) {
            GitHubRow(pr: failedPR, review: false)
            GitHubRow(pr: passed, review: false)
            GitHubRow(pr: pending, review: false)
            GitHubRow(pr: review, review: true)
        }
        .frame(width: 440)
        .padding(10)
        .background(Color.black)
        .environmentObject(github)
        .environmentObject(l)
        .environment(\.colorScheme, .dark)

        let renderer = ImageRenderer(content: view)
        renderer.scale = 2
        let image = try XCTUnwrap(renderer.nsImage)
        let tiff = try XCTUnwrap(image.tiffRepresentation)
        let png = try XCTUnwrap(NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]))
        try png.write(to: TestEnv.renders("NewFeaturesTests").appendingPathComponent("github-rerun.png"))
    }

    private var failedPR: GitHubService.PullRequest {
        GitHubService.PullRequest(number: 162, title: "Opakování CI z výřezu", url: URL(string: "https://github.com/x/zarez/pull/162")!,
                                  repo: "x/zarez", checks: .failure)
    }
}

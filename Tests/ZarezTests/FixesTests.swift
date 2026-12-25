import AppKit
import SwiftUI
import XCTest
@testable import Zarez

// Testy oprav z VYLEPSENI.md (skupiny A–F). Nic se nestahuje, nic se neukazuje na obrazovce,
// server běží jen na náhradním portu a tajný klíč se nikam nevypisuje.

private func date(_ iso: String) -> Date { ISO8601DateFormatter().date(from: iso)! }

/// Vykreslí pohled mimo obrazovku do PNG ve složce TestEnv.renders("FixesTests").
@MainActor
private func render<V: View>(_ view: V, _ name: String, scale: CGFloat = 2) throws {
    let renderer = ImageRenderer(content: view)
    renderer.scale = scale
    let image = try XCTUnwrap(renderer.nsImage)
    let png = try XCTUnwrap(NSBitmapImageRep(data: try XCTUnwrap(image.tiffRepresentation))?.representation(using: .png, properties: [:]))
    let out = TestEnv.renders("FixesTests").appendingPathComponent("\(name).png")
    try png.write(to: out)
}

// MARK: - A: místní server chce tajný klíč

final class EventServerAuthTests: XCTestCase {
    private func status(_ path: String, method: String = "POST", auth: String?, body: String = "{}",
                        port: UInt16, extra: [String: String] = [:]) async throws -> Int {
        var req = URLRequest(url: URL(string: "http://127.0.0.1:\(port)\(path)")!)
        req.httpMethod = method
        req.timeoutInterval = 5
        if method == "POST" { req.httpBody = Data(body.utf8) }
        if let auth { req.setValue(auth, forHTTPHeaderField: "X-Zarez-Auth") }
        for (k, v) in extra { req.setValue(v, forHTTPHeaderField: k) }
        let config = URLSessionConfiguration.ephemeral
        config.httpAdditionalHeaders = [:]
        let (_, response) = try await URLSession(configuration: config).data(for: req)
        return (response as? HTTPURLResponse)?.statusCode ?? -1
    }

    func testOnlyRequestsWithTheSecretGetIn() async throws {
        let port: UInt16 = 47_841
        let usage = expectation(description: "usage delivered")
        usage.assertForOverFulfill = true
        let server = EventServer(port: port) { _ in }
        server.onUsage = { _ in usage.fulfill() }
        // Ukončení se nesmí stát (obrácené očekávání: splnění = chyba). Server volá onQuit ze své fronty.
        let quit = expectation(description: "aplikace se ukončila")
        quit.isInverted = true
        server.onQuit = { quit.fulfill() }
        // Počkat, až server opravdu naslouchá (onProblem(nil)), místo pevné pauzy.
        let ready = expectation(description: "server naslouchá")
        ready.assertForOverFulfill = false
        server.onProblem = { problem in if problem == nil { ready.fulfill() } }
        try server.start()
        defer { server.stop() }
        await fulfillment(of: [ready], timeout: 5)

        let health = try await status("/health", method: "GET", auth: nil, port: port)
        XCTAssertEqual(health, 200, "kontrola, že Zářez běží, klíč nepotřebuje")

        let noKey = try await status("/usage", auth: nil, port: port)
        XCTAssertEqual(noKey, 403, "bez klíče nic")
        let wrongKey = try await status("/usage", auth: String(repeating: "0", count: 32), port: port)
        XCTAssertEqual(wrongKey, 403, "špatný klíč nic")
        let quitNoKey = try await status("/quit", auth: nil, port: port)
        XCTAssertEqual(quitNoKey, 403, "cizí proces aplikaci neukončí")
        let permissionNoKey = try await status("/permission?agent=claude", auth: nil, port: port)
        XCTAssertEqual(permissionNoKey, 403, "ani nepodstrčí žádost o schválení")

        let ok = try await status("/usage", auth: HookAuth.value, port: port)
        XCTAssertEqual(ok, 200)
        await fulfillment(of: [usage], timeout: 3)

        let gemini = try await status("/permission?agent=gemini", auth: HookAuth.value, port: port)
        XCTAssertEqual(gemini, 403, "Gemini přes Zářez nic neschvaluje")
        await fulfillment(of: [quit], timeout: 0.3)
    }

    func testHookCommandsCarryTheSecret() {
        XCTAssertGreaterThanOrEqual(HookAuth.value.count, 16)
        XCTAssertTrue(HookInstaller.statusLineCommand(port: 47_841).contains("X-Zarez-Auth: "), "stavový řádek posílá klíč")
    }
}

// MARK: - B: paleta, měření času, zásilky, Cloudflare, elektřina, stažené soubory

@MainActor
final class PaletteKeywordTests: XCTestCase {
    func testKeywordIsAWholeWordOrALongPrefix() {
        XCTAssertTrue(PaletteKeyword.match("proud", PaletteKeyword.power).hit)
        XCTAssertTrue(PaletteKeyword.match("elek", PaletteKeyword.power).hit, "čtyři písmena stačí")
        XCTAssertFalse(PaletteKeyword.match("ele", PaletteKeyword.power).hit)
        XCTAssertFalse(PaletteKeyword.match("otevrit", PaletteKeyword.power).hit, "„otevřít“ není „ote“")
        XCTAssertFalse(PaletteKeyword.match("proud zitra v 8", PaletteKeyword.power).hit, "věta je připomínka")
        XCTAssertFalse(PaletteKeyword.match("balik pro mamu", PaletteKeyword.parcels).hit)
        XCTAssertTrue(PaletteKeyword.match("zasilky", PaletteKeyword.parcels).hit)
    }

    func testClockStartTakesTheRest() {
        let start = PaletteKeyword.match("cas novy web", PaletteKeyword.clockStart, rest: true)
        XCTAssertTrue(start.hit)
        XCTAssertEqual(start.rest, "novy web")
        XCTAssertFalse(PaletteKeyword.match("castka 500", PaletteKeyword.clockStart, rest: true).hit, "„částka“ není „čas“")
        XCTAssertFalse(PaletteKeyword.match("stop by the bank", PaletteKeyword.clock).hit)
        XCTAssertTrue(PaletteKeyword.match("stop", PaletteKeyword.clock).hit)
        XCTAssertTrue(PaletteKeyword.match("track zarez", PaletteKeyword.clockStart, rest: true).hit, "anglická nápověda radí „track“")
        XCTAssertFalse(PaletteKeyword.match("time to call mom", PaletteKeyword.clockStart, rest: true).hit)
    }
}

@MainActor
final class ProjectClockRestoreTests: XCTestCase {
    private var url: URL!

    /// Záznamy jen v dočasné složce testu (po testu se smaže), nikdy ve skutečném worklog.json.
    override func setUpWithError() throws {
        url = try TestEnv.scratch("clock", for: self).appendingPathComponent("worklog.json")
    }

    func testClockEndsWhereItWasLastSeen() {
        // Pevná data posunutá o celé týdny do nedávné minulosti (dny v týdnu i odstupy zůstanou):
        // ProjectClock záznamy starší než 400 dní maže, takže s pevným datem by test jednou přestal platit.
        let week: TimeInterval = 7 * 86_400
        let shift = max(0, (Date().timeIntervalSince(date("2026-12-07T08:00:00Z")) / week).rounded(.down)) * week
        let t0 = date("2026-12-04T16:00:00Z").addingTimeInterval(shift)     // pátek odpoledne
        let a = ProjectClock(url: url, now: t0)
        a.idleSeconds = { 0 }                           // u Macu se pracuje (skutečná nečinnost Macu, třeba v CI, se nepočítá)
        a.start("zarez", at: t0)
        for m in 1...30 { a.check(now: t0.addingTimeInterval(Double(m) * 60)) }
        a.noteAlive(now: t0.addingTimeInterval(31 * 60))  // Zářez končí

        // Pondělí ráno: Mac byl celý víkend vypnutý.
        let monday = date("2026-12-07T08:00:00Z").addingTimeInterval(shift)
        let b = ProjectClock(url: url, now: monday)
        var stopped: [(String, Date)] = []
        b.onAutoStop = { stopped.append(($0, $1)) }
        XCTAssertNil(b.running, "měření přes víkend neběží")
        XCTAssertEqual(b.entries.last?.project, "zarez")
        XCTAssertEqual(b.entries.last?.seconds, 31 * 60, "počítá se jen do chvíle, kdy Zářez ještě běžel")
        b.reportRestoredStop()
        b.reportRestoredStop()
        XCTAssertEqual(stopped.count, 1, "ohlásí to jednou")
        XCTAssertEqual(stopped.first?.1, t0.addingTimeInterval(31 * 60))
    }

    func testShortRestartKeepsRunning() {
        let t0 = date("2026-12-08T08:00:00Z")
        let a = ProjectClock(url: url, now: t0)
        a.start("zarez", at: t0)
        a.noteAlive(now: t0.addingTimeInterval(600))
        let b = ProjectClock(url: url, now: t0.addingTimeInterval(600 + 120))    // aktualizace: dvě minuty pauza
        XCTAssertEqual(b.running?.project, "zarez", "krátký restart měření nepřeruší")
        b.stop(at: t0.addingTimeInterval(1800))
    }

    func testCallIsNotIdle() {
        let c = ProjectClock(persist: false)
        var idle: TimeInterval = 0
        var onCall = true
        c.idleSeconds = { idle }
        c.isBusy = { onCall }
        let t0 = date("2026-12-08T08:00:00Z")
        c.start("hovor", at: t0)
        for m in 1...10 { c.check(now: t0.addingTimeInterval(Double(m) * 60)) }
        idle = 20 * 60
        c.check(now: t0.addingTimeInterval(11 * 60))
        XCTAssertNotNil(c.running, "při hovoru (mikrofon, kamera) se na myš nesahá")
        onCall = false
        c.check(now: t0.addingTimeInterval(12 * 60))
        XCTAssertNil(c.running, "po hovoru už nečinnost platí")
    }
}

@MainActor
final class ParcelFixTests: XCTestCase {
    private func cp(_ id: String, _ text: String) -> Data {
        Data(#"[{"id":"RR123456789CZ","attributes":{"ulozeniDo":null},"states":{"state":[{"id":"\#(id)","date":"2026-12-02","text":"\#(text)"}]}}]"#.utf8)
    }

    func testNotDeliveredIsNotDelivered() {
        // Neznámá čísla stavů: rozhoduje text.
        XCTAssertEqual(ParcelTracker.parseCeskaPosta(cp("5X", "Zásilka nedoručena - adresát nezastižen."))?.phase, .transit)
        XCTAssertEqual(ParcelTracker.parseCeskaPosta(cp("5Y", "Příprava zásilky k doručení."))?.phase, .transit)
        XCTAssertEqual(ParcelTracker.parseCeskaPosta(cp("5Z", "Neúspěšný pokus o doručení."))?.phase, .transit)
        XCTAssertEqual(ParcelTracker.parseCeskaPosta(cp("7A", "Unsuccessful delivery attempt."))?.phase, .transit)
        XCTAssertEqual(ParcelTracker.parseCeskaPosta(cp("7B", "Zásilka doručena."))?.phase, .delivered)
        // Známé číslo má přednost před textem.
        XCTAssertEqual(ParcelTracker.parseCeskaPosta(cp("91", "Dodání zásilky."))?.phase, .delivered)
        XCTAssertEqual(ParcelTracker.parseCeskaPosta(cp("82", "Zásilka připravena k doručení na poště."))?.phase, .ready)
    }

    func testEachPhaseIsAnnouncedOnce() {
        let t = ParcelTracker(persist: false)
        t.fetch = { _, _, done in done(nil, 0) }
        var changes: [ParcelTracker.Phase] = []
        t.onChange = { changes.append($0.phase) }
        let t0 = date("2026-12-08T10:00:00Z")
        t.add("Z1234567890", carrier: .packeta, now: t0)
        func status(_ id: String) -> Data { Data(#"{"item":{"packetStatusId":"\#(id)"}}"#.utf8) }
        t.apply("Z1234567890", data: status("2"), status: 200, now: t0)       // k vyzvednutí
        t.apply("Z1234567890", data: nil, status: 404, now: t0)               // přepravce ji chvíli „nezná“
        XCTAssertEqual(t.parcels.first?.phase, .ready, "jednou známý stav výpadek nepřepíše")
        t.apply("Z1234567890", data: status("1"), status: 200, now: t0)       // zpátky „na cestě“
        t.apply("Z1234567890", data: status("2"), status: 200, now: t0)       // a znovu k vyzvednutí
        XCTAssertEqual(changes, [.ready], "totéž se neozve podruhé")
    }

    func testUnknownAutomaticParcelsGoAwayAfterTwoWeeks() {
        let t = ParcelTracker(persist: false)
        t.fetch = { _, _, done in done(nil, 0) }
        let t0 = date("2026-12-08T10:00:00Z")
        t.add("Z9999999999", carrier: .packeta, now: t0)
        t.prune(now: t0.addingTimeInterval(13 * 86_400))
        XCTAssertEqual(t.parcels.count, 1)
        t.prune(now: t0.addingTimeInterval(15 * 86_400))
        XCTAssertTrue(t.parcels.isEmpty, "číslo, které přepravce dva týdny nezná, se přestane sledovat")
    }
}

@MainActor
final class CloudflareFixTests: XCTestCase {
    func testBackOff() {
        XCTAssertEqual(CloudflareService.nextInterval(activeFor: 60, failures: 0), 30, "běžící nasazení po 30 s")
        let idle = CloudflareService.nextInterval(activeFor: nil, failures: 0)
        XCTAssertGreaterThanOrEqual(idle, 120)
        XCTAssertEqual(CloudflareService.nextInterval(activeFor: 21 * 60, failures: 0), idle, "po 20 minutách už ne")
        XCTAssertEqual(CloudflareService.nextInterval(activeFor: nil, failures: 1), idle)
        XCTAssertEqual(CloudflareService.nextInterval(activeFor: nil, failures: 2), min(idle * 2, 1800))
        XCTAssertEqual(CloudflareService.nextInterval(activeFor: nil, failures: 50), 1800, "nejdéle půl hodiny")
    }

    func testFailedLoadKeepsLastKnownStateAndDoesNotRepeat() {
        let cf = CloudflareService()
        var changes: [CloudflareService.Change] = []
        cf.onChange = { changes.append($0) }
        func d(_ id: String, _ project: String, _ s: CloudflareService.Status) -> CloudflareService.Deployment {
            .init(id: id, project: project, environment: "Production", branch: "main", commit: "abc", url: nil,
                  dashboard: nil, status: s, finished: nil)
        }
        cf.finish([d("1", "web", .success), d("9", "blog", .success)], problem: nil)
        cf.finish([d("2", "web", .failure), d("9", "blog", .success)], problem: nil)
        XCTAssertEqual(changes, [.failed(d("2", "web", .failure))])
        // Po probuzení se „web“ nenačte.
        cf.finish([d("9", "blog", .success)], problem: .failed("offline"))
        XCTAssertEqual(Set(cf.latest.map(\.project)), ["web", "blog"], "projekt z přehledu nezmizí")
        cf.finish([d("2", "web", .failure), d("9", "blog", .success)], problem: nil)
        XCTAssertEqual(changes.count, 1, "staré selhání se neohlásí znovu")
        // Nový projekt se při prvním načtení neohlašuje.
        cf.finish([d("2", "web", .failure), d("9", "blog", .success), d("5", "novy", .failure)], problem: nil)
        XCTAssertEqual(changes.count, 1)
        cf.stop()
        cf.finish([d("3", "web", .failure)], problem: nil)
        XCTAssertEqual(changes.count, 1, "po vypnutí už nic")
    }
}

@MainActor
final class ElectricityFixTests: XCTestCase {
    func testTimeIsAlways24Hour() {
        // Čas se ukazuje v pásmu Macu; test počítá s Prahou (runner v CI bývá v UTC). Jen pro tento test.
        let saved = NSTimeZone.default
        NSTimeZone.default = TimeZone(identifier: "Europe/Prague")!
        defer { NSTimeZone.default = saved }
        let d = date("2026-12-08T13:00:00Z")            // 14:00 v Praze
        XCTAssertEqual(ElectricityPrices.time(d), "14:00")
        XCTAssertEqual(ElectricityPrices.time(date("2026-12-08T23:15:00Z")), "00:15")
    }

    func testReminderOnlyAtTheStartOfTheBlock() {
        let start = date("2026-12-08T12:00:00Z")
        let w = ElectricityPrices.Window(start: start, end: start.addingTimeInterval(2 * 3600), average: 80)
        XCTAssertEqual(w.hours, 2)
        XCTAssertTrue(ElectricityPrices.isFresh(w, now: start.addingTimeInterval(30)))
        XCTAssertFalse(ElectricityPrices.isFresh(w, now: start.addingTimeInterval(11 * 60)), "po probuzení uprostřed bloku už ne")
        XCTAssertFalse(ElectricityPrices.isFresh(w, now: start.addingTimeInterval(3 * 3600)))
    }
}

@MainActor
final class DownloadsFixTests: XCTestCase {
    func testQuarantineTimestamp() throws {
        // Vlastní dočasný soubor (ne nic ze skutečných Stažených souborů); složka se po testu smaže.
        let file = try TestEnv.scratch("downloads", for: self).appendingPathComponent("q.bin")
        try Data("x".utf8).write(to: file)
        XCTAssertNil(DownloadsWatcher.quarantineDate(file), "soubor bez značky není stažený")
        let now = date("2026-12-08T12:00:00Z")
        XCTAssertFalse(DownloadsWatcher.looksDownloaded(file, now: now))

        let stamp = String(Int(now.timeIntervalSince1970) - 60, radix: 16)
        let value = "0083;\(stamp);Safari;11111111-2222-3333-4444-555555555555"
        let rc = value.withCString { setxattr(file.path, "com.apple.quarantine", $0, strlen($0), 0, 0) }
        try XCTSkipIf(rc != 0, "značku karantény tady nejde nastavit")
        XCTAssertEqual(DownloadsWatcher.quarantineDate(file), now.addingTimeInterval(-60))
        XCTAssertTrue(DownloadsWatcher.looksDownloaded(file, now: now))
        XCTAssertFalse(DownloadsWatcher.looksDownloaded(file, now: now.addingTimeInterval(3600)),
                       "starý soubor, který se do složky jen přesunul, není nové stažení")
    }
}

// MARK: - C + D: četnost dotazů

@MainActor
final class PollingTests: XCTestCase {
    func testTransit() {
        XCTAssertFalse(TransitService.shouldRefresh(age: 10, visible: true, leaveClose: false, transitous: false))
        XCTAssertTrue(TransitService.shouldRefresh(age: 15, visible: true, leaveClose: false, transitous: false))
        XCTAssertFalse(TransitService.shouldRefresh(age: 30, visible: true, leaveClose: false, transitous: true), "Transitous šetrněji")
        XCTAssertTrue(TransitService.shouldRefresh(age: 56, visible: true, leaveClose: false, transitous: true))
        XCTAssertFalse(TransitService.shouldRefresh(age: 300, visible: false, leaveClose: false, transitous: false), "zavřený výřez")
        XCTAssertTrue(TransitService.shouldRefresh(age: 60, visible: false, leaveClose: true, transitous: false), "blíží se odchod")
        XCTAssertTrue(TransitService.shouldRefresh(age: 600, visible: false, leaveClose: false, transitous: true))
    }

    func testMedia() {
        XCTAssertEqual(MediaController.pollInterval(open: true, playing: true), 1)
        XCTAssertEqual(MediaController.pollInterval(open: false, playing: true), 10)
        XCTAssertEqual(MediaController.pollInterval(open: true, playing: false), 5)
        XCTAssertEqual(MediaController.pollInterval(open: false, playing: false), 30)
    }

    func testCalendarWakesOnlyWhenSomethingChanges() {
        let now = date("2026-12-08T09:00:00Z")
        let endOfDay = date("2026-12-08T23:00:00Z")
        let meeting = date("2026-12-08T10:00:00Z")
        let next = EventService.nextRefresh(starts: [meeting], ends: [meeting.addingTimeInterval(1800)], now: now, lead: 900, endOfDay: endOfDay)
        XCTAssertEqual(next, now.addingTimeInterval(300), "pojistka po pěti minutách")
        let close = EventService.nextRefresh(starts: [meeting], ends: [], now: meeting.addingTimeInterval(-16 * 60), lead: 900, endOfDay: endOfDay)
        XCTAssertEqual(close, meeting.addingTimeInterval(-900), "přesně ve chvíli, kdy má začít odpočet")
        let none = EventService.nextRefresh(starts: [], ends: [], now: now, lead: 900, endOfDay: now.addingTimeInterval(100))
        XCTAssertEqual(none, now.addingTimeInterval(101), "o půlnoci nový den")
    }
}

// MARK: - E + F: texty a rozvržení

@MainActor
final class TextAndLayoutTests: XCTestCase {
    func testWeekdayPhrase() {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "Europe/Prague")!
        let wednesday = date("2026-12-09T11:00:00Z")
        XCTAssertEqual(TodayAgenda.onWeekday(wednesday, czech: true, calendar: cal), "ve středu")
        XCTAssertEqual(TodayAgenda.onWeekday(wednesday.addingTimeInterval(86_400), czech: true, calendar: cal), "ve čtvrtek")
        XCTAssertEqual(TodayAgenda.onWeekday(wednesday.addingTimeInterval(4 * 86_400), czech: true, calendar: cal), "v neděli")
        XCTAssertEqual(TodayAgenda.onWeekday(wednesday, czech: false, calendar: cal), "on Wednesday")
    }

    func testHomeShowsFewerEventsWithMoreInfoLines() {
        XCTAssertEqual(TodayAgenda.eventLimit(extraLines: 0), 4)
        XCTAssertEqual(TodayAgenda.eventLimit(extraLines: 2), 2)
        XCTAssertEqual(TodayAgenda.eventLimit(extraLines: 4), 1, "aspoň jedna událost zůstane")
    }

    func testAllTabsFitBesideTheNotch() {
        for notch in [CGFloat(185), 190, 204] {
            for count in 1...8 {
                let w = ExpandedView.tabWidth(count: count, open: 680, notch: notch)
                let total = 14 + CGFloat(count) * w + CGFloat(count - 1) * 3
                XCTAssertLessThanOrEqual(total, (680 - notch) / 2, "\(count) záložek vedle výřezu \(notch)")
                XCTAssertGreaterThanOrEqual(w, 18)
            }
        }
        XCTAssertEqual(ExpandedView.tabWidth(count: 5, open: 680, notch: 190), 28, "když je místo, ikony se nezmenšují")
    }

    func testShelfNameBreaksBeforeTheExtension() {
        let soft = "\u{200B}"
        XCTAssertEqual(ShelfItemView.displayName("Zarez-1.5.0.dmg"), "Zarez-1.\(soft)5.\(soft)0\(soft).dmg")
        XCTAssertEqual(ShelfItemView.displayName("faktura_2026_12.pdf"), "faktura_\(soft)2026_\(soft)12\(soft).pdf")
        XCTAssertEqual(ShelfItemView.displayName("Makefile"), "Makefile")
        XCTAssertEqual(ShelfItemView.displayName(".gitignore"), ".\(soft)gitignore")
        XCTAssertEqual(ShelfItemView.displayName("Zarez-1.5.0.dmg").replacingOccurrences(of: soft, with: ""), "Zarez-1.5.0.dmg")
    }

    func testWhatsNewAppliesOnlyToItsVersion() {
        let v = WhatsNew.version                         // „1.5“ – verze se nepíše natvrdo, ať test vydrží další vydání
        XCTAssertTrue(WhatsNew.applies(to: v))
        XCTAssertTrue(WhatsNew.applies(to: "\(v).0"))
        XCTAssertTrue(WhatsNew.applies(to: "\(v).2"))
        XCTAssertFalse(WhatsNew.applies(to: "1.4.0"))
        XCTAssertFalse(WhatsNew.applies(to: "\(v)0.0"), "„1.50.0“ není „1.5“")
        XCTAssertFalse(WhatsNew.items.isEmpty)
    }

    /// Každý klíč zapsaný v kódu jako `l.t("…")` musí v překladech existovat (jinak se ve výřezu ukáže klíč).
    func testEveryLiteralKeyHasATranslation() throws {
        let root = TestEnv.sources
        let files = try XCTUnwrap(FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil)?
            .compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" })
        XCTAssertGreaterThan(files.count, 20)
        let pattern = try NSRegularExpression(pattern: #"(?<!AgentText)\.t\("([A-Za-z0-9_.]+)"[,)]"#)      // AgentText.t překládá anglický text, ne klíč
        let titleKeys = try NSRegularExpression(pattern: #"title: "((?:new|shelf|mic|power|parcel|clock|cf)\.[A-Za-z0-9_.]+)""#)
        var missing: Set<String> = []
        var seen = 0
        for file in files {
            let text = try String(contentsOf: file, encoding: .utf8)
            let range = NSRange(text.startIndex..., in: text)
            for regex in [pattern, titleKeys] {
                for m in regex.matches(in: text, range: range) {
                    guard let r = Range(m.range(at: 1), in: text) else { continue }
                    let key = String(text[r])
                    seen += 1
                    if L10n.shared.t(key) == key { missing.insert(key) }
                }
            }
        }
        XCTAssertGreaterThan(seen, 300)
        XCTAssertEqual(missing.sorted(), [], "klíče bez překladu")
        for item in WhatsNew.items {
            XCTAssertNotEqual(L10n.shared.t("new.\(item.id)"), "new.\(item.id)")
        }
    }
}

// MARK: - Obrázky ke kontrole (jen do souboru)

@MainActor
final class FixRenderTests: XCTestCase {
    func testRenderSmallPieces() throws {
        let l = L10n.shared
        let shelf = ShelfStore(persist: false)
        let names = ["Zarez-1.5.0.dmg", "faktura_2026_12_velmi_dlouhy_nazev.pdf", "Snímek obrazovky 2026-12-08 v 10.12.33.png", "Makefile"]
        try render(HStack(spacing: 8) {
            ForEach(names, id: \.self) { ShelfItemView(url: URL(fileURLWithPath: "/tmp/\($0)")) }
        }
        .padding(12).background(Color.black).foregroundStyle(.white)
        .environmentObject(shelf).environmentObject(l), "shelf-names")

        let cal = Calendar.current
        let week = (0..<7).map { i in (date: cal.date(byAdding: .day, value: i - 6, to: Date())!, count: [2, 0, 3, 1, 4, 0, 2][i]) }
        try render(WeekChart(week: week, color: .orange).frame(width: 170, height: 110)
            .padding(12).background(Color.black).environmentObject(l), "week-chart")

        try render(WhatsNewCard().frame(width: 480).padding(16)
            .background(Color(nsColor: .windowBackgroundColor)).environmentObject(l), "whats-new")
    }
}

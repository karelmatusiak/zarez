import AppKit
import SwiftUI
import XCTest
@testable import Zarez

// Testy šesti novinek: police ze Stažených, mikrofon a kamera, elektřina, zásilky, čas na projektech, Cloudflare.
// Nic se nestahuje (stahování je podvržené), mikrofon se jen čte (neztlumí se), nic se neukazuje na obrazovce.
// Pracovní soubory jdou do dočasných složek (TestEnv.scratch), obrázky do TestEnv.renders("MoreFeaturesTests").

private func date(_ iso: String) -> Date { ISO8601DateFormatter().date(from: iso)! }

@MainActor
private func spin(until condition: () -> Bool, timeout: TimeInterval = 3) {
    let deadline = Date().addingTimeInterval(timeout)
    while !condition() && Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
}

@MainActor
private func render<V: View>(_ view: V, _ name: String, scale: CGFloat = 2) throws {
    let renderer = ImageRenderer(content: view)
    renderer.scale = scale
    let image = try XCTUnwrap(renderer.nsImage)
    let png = try XCTUnwrap(NSBitmapImageRep(data: try XCTUnwrap(image.tiffRepresentation))?.representation(using: .png, properties: [:]))
    let out = TestEnv.renders("MoreFeaturesTests").appendingPathComponent("\(name).png")
    try png.write(to: out)
}

// MARK: - Stažené soubory na polici

@MainActor
final class DownloadsTests: XCTestCase {
    private var folder: URL!

    /// Dočasná složka místo skutečných Stažených souborů; po testu se smaže.
    override func setUpWithError() throws {
        folder = try TestEnv.scratch("downloads", for: self)
    }

    private func write(_ name: String, _ text: String = "x") throws {
        try Data(text.utf8).write(to: folder.appendingPathComponent(name))
    }

    func testOnlyNewFinishedFilesAfterTheyStopChanging() throws {
        try write("old.pdf")
        let w = DownloadsWatcher(folder: folder)
        var got: [[String]] = []
        w.onDownload = { got.append($0.map(\.lastPathComponent)) }
        w.isDownload = { _, _ in true }      // značku karantény zkouší zvláštní test
        w.prime()
        let t0 = Date()

        try write("faktura.pdf", "1234")
        try write("film.mp4.crdownload")
        try write("stranka.html.download")
        try write("Unconfirmed 1234.crdownload")
        try write(".DS_Store")
        XCTAssertTrue(w.scan(now: t0), "nový soubor se nejdřív jen zapíše a počká se")
        XCTAssertTrue(got.isEmpty)
        XCTAssertFalse(w.scan(now: t0.addingTimeInterval(2)))
        XCTAssertEqual(got, [["faktura.pdf"]], "starý soubor ani rozpracovaná stažení ne")

        // Soubor, který pořád roste, se nevezme.
        try write("velky.zip", "a")
        w.scan(now: t0.addingTimeInterval(3))
        try write("velky.zip", "aaaa")
        w.scan(now: t0.addingTimeInterval(5))
        XCTAssertEqual(got.count, 1)
        w.scan(now: t0.addingTimeInterval(7))
        XCTAssertEqual(got.last, ["velky.zip"])

        // Smazaný a znovu stažený se stejným jménem je zase novinka.
        try FileManager.default.removeItem(at: folder.appendingPathComponent("faktura.pdf"))
        w.scan(now: t0.addingTimeInterval(8))
        try write("faktura.pdf", "nová")
        w.scan(now: t0.addingTimeInterval(9))
        w.scan(now: t0.addingTimeInterval(11))
        XCTAssertEqual(got.last, ["faktura.pdf"])
    }

    func testShelfKeepsDownloadsForADay() {
        let shelf = ShelfStore(persist: false)
        let a = URL(fileURLWithPath: "/tmp/a.pdf"), b = URL(fileURLWithPath: "/tmp/b.png"), mine = URL(fileURLWithPath: "/tmp/moje.txt")
        let t0 = date("2026-12-08T10:00:00Z")
        shelf.add([mine])
        shelf.addDownloaded([a, b], now: t0)
        XCTAssertEqual(shelf.items, [a, b, mine], "stažené dopředu")
        XCTAssertTrue(shelf.isDownloaded(a))
        XCTAssertFalse(shelf.isDownloaded(mine))

        shelf.add([b])
        XCTAssertFalse(shelf.isDownloaded(b), "ručně přidané už samo nezmizí")
        shelf.prune(now: t0.addingTimeInterval(23 * 3600))
        XCTAssertEqual(shelf.items.count, 3)
        shelf.prune(now: t0.addingTimeInterval(25 * 3600))
        XCTAssertEqual(shelf.items, [b, mine])
    }
}

// MARK: - Elektřina

@MainActor
final class ElectricityTests: XCTestCase {
    /// Den z OTE (8. 12. 2026, 96 čtvrthodin) ve tvaru odpovědi @@chart-data – Fixtures/ote-2026-12-08.json.
    /// Původní stažená odpověď se nedochovala: první a poslední ceny (246,15 a 223,04 €/MWh) a hodinové průměry
    /// na začátku a konci dne jsou skutečné, ostatní čtvrthodiny jsou dopočtené podle obvyklého průběhu dne.
    private var sample = Data()

    override func setUpWithError() throws {
        sample = try Data(contentsOf: TestEnv.fixture("ote-2026-12-08.json"))
    }

    func testParseRealOTEDay() throws {
        let day = try ElectricityPrices.parse(sample, day: "2026-12-08")
        XCTAssertEqual(day.minutes, 15)
        XCTAssertEqual(day.slots.count, 96)
        XCTAssertEqual(day.slots[0].start, date("2026-12-07T23:00:00Z"), "půlnoc v Praze")
        XCTAssertEqual(day.slots[0].price, 246.15, accuracy: 1e-9)
        XCTAssertEqual(day.slots[95].start, date("2026-12-08T22:45:00Z"))
        XCTAssertThrowsError(try ElectricityPrices.parse(Data(#"{"data":{"dataLine":[]}}"#.utf8), day: "2026-12-08"))
        XCTAssertThrowsError(try ElectricityPrices.parse(Data("<html>".utf8), day: "2026-12-08"))
    }

    func testCheapestBlockMatchesBruteForce() throws {
        let day = try ElectricityPrices.parse(sample, day: "2026-12-08")
        let now = date("2026-12-07T23:00:00Z")
        for hours in 1...4 {
            let n = hours * 4
            var best = (i: 0, avg: Double.infinity)
            for i in 0...(day.slots.count - n) {
                let avg = day.slots[i..<(i + n)].map(\.price).reduce(0, +) / Double(n)
                if avg < best.avg - 1e-9 { best = (i, avg) }
            }
            let w = try XCTUnwrap(ElectricityPrices.cheapest(day.slots, hours: hours, now: now, slotLength: 900))
            XCTAssertEqual(w.start, day.slots[best.i].start)
            XCTAssertEqual(w.end, day.slots[best.i].start.addingTimeInterval(Double(n) * 900))
            XCTAssertEqual(w.average, best.avg, accuracy: 1e-9)
        }
        // Blok, který už skončil, se nenabízí.
        let late = date("2026-12-08T21:30:00Z")
        let w = try XCTUnwrap(ElectricityPrices.cheapest(day.slots, hours: 1, now: late, slotLength: 900))
        XCTAssertGreaterThanOrEqual(w.end, late)
        XCTAssertNil(ElectricityPrices.cheapest(day.slots, hours: 4, now: date("2026-12-08T22:00:00Z"), slotLength: 900))
    }

    func testSyntheticDaysAndGaps() {
        let start = date("2026-12-08T00:00:00Z")
        let prices: [Double] = [50, 40, 30, 20, 10, 60, 70, 80]
        let slots = prices.enumerated().map { ElectricityPrices.Slot(start: start.addingTimeInterval(Double($0.offset) * 3600), price: $0.element) }
        let w = ElectricityPrices.cheapest(slots, hours: 2, now: start, slotLength: 3600)
        XCTAssertEqual(w?.start, start.addingTimeInterval(3 * 3600))
        XCTAssertEqual(w?.average, 15)
        // Mezera v datech: blok přes ni neplatí.
        var gap = slots
        gap.remove(at: 4)
        XCTAssertEqual(ElectricityPrices.cheapest(gap, hours: 2, now: start, slotLength: 3600)?.start, start.addingTimeInterval(2 * 3600))
        // Záporné ceny jsou v pořádku.
        let neg = [ElectricityPrices.Slot(start: start, price: -5), ElectricityPrices.Slot(start: start.addingTimeInterval(3600), price: 3)]
        XCTAssertEqual(ElectricityPrices.cheapest(neg, hours: 1, now: start, slotLength: 3600)?.average, -5)
    }

    func testFetchTodayAndTomorrowAfterOne() throws {
        let power = ElectricityPrices(persist: false)
        var asked: [String] = []
        power.fetch = { [sample] day, done in
            asked.append(day)
            done(day == "2026-12-08" ? sample : nil)          // zítřek ještě není zveřejněný
        }
        power.tick(now: date("2026-12-08T09:00:00Z"))              // 10:00 v Praze – zítřek se ještě nestahuje
        spin { power.state != .loading }
        XCTAssertEqual(asked, ["2026-12-08"])
        XCTAssertEqual(power.days["2026-12-08"]?.slots.count, 96)

        power.tick(now: date("2026-12-08T12:30:00Z"))              // 13:30 – zkusit zítřek
        spin { power.state != .loading }
        XCTAssertEqual(asked, ["2026-12-08", "2026-12-09"])
        XCTAssertEqual(power.state, .idle, "nezveřejněný zítřek není chyba")
        power.tick(now: date("2026-12-08T12:40:00Z"))
        XCTAssertEqual(asked.count, 2, "další pokus nejdřív za 20 minut")

        XCTAssertEqual(power.current(now: date("2026-12-07T23:05:00Z")) ?? 0, 246.15, accuracy: 1e-9)
        XCTAssertNotNil(power.cheapest(hours: 2, now: date("2026-12-08T09:00:00Z")))
    }

    func testText() {
        let cs = Locale(identifier: "cs_CZ"), en = Locale(identifier: "en_US")
        XCTAssertEqual(ElectricityPrices.text(100, rate: 24.39, locale: cs), "2,44 Kč/kWh")
        XCTAssertEqual(ElectricityPrices.text(100, rate: 24.39, locale: cs, unit: false), "2,44 Kč")
        XCTAssertEqual(ElectricityPrices.text(100, rate: 24.39, locale: en), "CZK 2.44/kWh")
        XCTAssertEqual(ElectricityPrices.text(-12, rate: 25, locale: cs), "-0,30 Kč/kWh")
        XCTAssertEqual(ElectricityPrices.text(95.4, rate: nil, locale: cs), "95 €/MWh")
    }
}

// MARK: - Zásilky

@MainActor
final class ParcelTests: XCTestCase {
    func testDetectNumbers() {
        XCTAssertEqual(ParcelTracker.detect("Z 123 4567 890")?.carrier, .packeta)
        XCTAssertEqual(ParcelTracker.detect("z1234567890")?.number, "Z1234567890")
        XCTAssertEqual(ParcelTracker.detect("rr123456789cz")?.carrier, .cpost)
        XCTAssertEqual(ParcelTracker.detect("DR 1234 5678 9CZ")?.number, "DR123456789CZ")
        XCTAssertEqual(ParcelTracker.detect("40012345678")?.carrier, .ppl)
        XCTAssertNil(ParcelTracker.detect("12345"))
        XCTAssertNil(ParcelTracker.detect("zubař zítra"))
        XCTAssertNil(ParcelTracker.detect("+420 777 123 456"), "telefonní číslo není zásilka")

        let p = ParcelTracker.parseInput("Z 123 4567 890 nové boty")
        XCTAssertEqual(p?.number, "Z1234567890")
        XCTAssertEqual(p?.label, "nové boty")
        XCTAssertNil(ParcelTracker.parseInput("Z1234567890")?.label)
        XCTAssertNil(ParcelTracker.parseInput("koupit mléko"))
    }

    func testPacketaStatuses() {
        func phase(_ json: String) -> ParcelTracker.Phase? { ParcelTracker.parsePacketa(Data(json.utf8))?.phase }
        XCTAssertEqual(phase(#"{"item":{"packetStatusId":"2","storedUntil":"2026-12-14T23:59:59+01:00"}}"#), .ready)
        XCTAssertEqual(ParcelTracker.parsePacketa(Data(#"{"item":{"packetStatusId":"2","storedUntil":"2026-12-14T23:59:59+01:00"}}"#.utf8))?.storedUntil, "2026-12-14")
        XCTAssertEqual(phase(#"{"item":{"packetStatusId":996}}"#), .ready, "číslo i text")
        XCTAssertEqual(phase(#"{"item":{"packetStatusId":"3"}}"#), .delivered)
        XCTAssertEqual(phase(#"{"item":{"packetStatusId":"1"}}"#), .transit)
        XCTAssertEqual(phase(#"{"item":{"packetStatusId":"31"}}"#), .transit)
        XCTAssertEqual(phase(#"{"item":{"packetStatusId":"20"}}"#), .returned)
        XCTAssertEqual(phase(#"{"item":{"packetStatusId":"21"}}"#), .problem)
        XCTAssertEqual(phase(#"{"error":"notFound","message":{"name":"FetchError"}}"#), .unknown)
        XCTAssertNil(phase("<html>"))
    }

    func testCeskaPostaStatuses() {
        func json(_ id: String, _ text: String, until: String? = nil) -> Data {
            let u = until.map { "\"\($0)\"" } ?? "null"
            return Data(#"[{"id":"RR123456789CZ","attributes":{"ulozeniDo":\#(u)},"states":{"state":[{"id":"-M","date":"2026-12-01","text":"Obdrženy údaje k zásilce."},{"id":"\#(id)","date":"2026-12-02","text":"\#(text)"}]}}]"#.utf8)
        }
        XCTAssertEqual(ParcelTracker.parseCeskaPosta(json("21", "Zásilka převzata do přepravy."))?.phase, .transit)
        XCTAssertEqual(ParcelTracker.parseCeskaPosta(json("53", "Doručování zásilky."))?.phase, .outForDelivery)
        let ready = ParcelTracker.parseCeskaPosta(json("82", "Uložení zásilky - adresát nezastižen.", until: "2026-12-16"))
        XCTAssertEqual(ready?.phase, .ready)
        XCTAssertEqual(ready?.storedUntil, "2026-12-16")
        XCTAssertEqual(ParcelTracker.parseCeskaPosta(json("91", "Dodání zásilky."))?.phase, .delivered)
        XCTAssertEqual(ParcelTracker.parseCeskaPosta(json("9V", "Vrácení zásilky odesílateli."))?.phase, .returned)
        XCTAssertEqual(ParcelTracker.parseCeskaPosta(json("-4", "Česká pošta neeviduje informace o zásilce."))?.phase, .unknown)
        XCTAssertEqual(ParcelTracker.parseCeskaPosta(json("43", "Item delivered to the addressee"))?.phase, .delivered, "anglicky")
        XCTAssertNil(ParcelTracker.parseCeskaPosta(Data("[]".utf8)))
    }

    func testTrackingFlowWithoutNetwork() {
        let l = L10n.shared
        let t = ParcelTracker(persist: false)
        var requests: [String] = []
        t.fetch = { p, _, done in requests.append(p.number); done(nil, 0) }   // síť „nefunguje“
        var changes: [ParcelTracker.Phase] = []
        t.onChange = { changes.append($0.phase) }

        let t0 = date("2026-12-08T10:00:00Z")
        t.add("Z1234567890", carrier: .packeta, label: "boty", now: t0)
        t.add("40012345678", carrier: .ppl, now: t0)
        spin { !t.checking }
        XCTAssertEqual(requests, ["Z1234567890"], "PPL se nedotazuje")
        XCTAssertEqual(t.parcels.first?.phase, .unknown, "výpadek sítě stav nemění")

        t.apply("Z1234567890", data: Data(#"{"item":{"packetStatusId":"1"}}"#.utf8), status: 200, now: t0)
        t.apply("Z1234567890", data: Data(#"{"item":{"packetStatusId":"2","storedUntil":"2026-12-14"}}"#.utf8), status: 200, now: t0)
        t.apply("Z1234567890", data: Data(#"{"item":{"packetStatusId":"2","storedUntil":"2026-12-14"}}"#.utf8), status: 200, now: t0)
        XCTAssertEqual(changes, [.ready], "ozve se jednou, a až u důležité změny")
        XCTAssertEqual(t.visible(now: t0).first?.number, "Z1234567890", "k vyzvednutí je nahoře")
        // „do 14. 12.“ je pražské datum a platí v každém časovém pásmu Macu (CI běží v UTC).
        let readyText = ParcelTracker.describe(t.parcels[0], l: l)
        XCTAssertTrue(readyText.contains("14") && !readyText.contains("13"), readyText)

        t.apply("Z1234567890", data: Data(#"{"item":{"packetStatusId":"3"}}"#.utf8), status: 200, now: t0)
        XCTAssertEqual(changes, [.ready, .delivered])
        t.prune(now: t0.addingTimeInterval(2 * 86_400))
        XCTAssertEqual(t.parcels.count, 2)
        t.prune(now: t0.addingTimeInterval(4 * 86_400))
        XCTAssertEqual(t.parcels.map(\.number), ["40012345678"], "doručená po třech dnech zmizí")

        t.add("40012345678", carrier: .ppl, label: "dárek")
        XCTAssertEqual(t.parcels.count, 1, "stejné číslo podruhé jen přejmenuje")
        XCTAssertEqual(t.parcels[0].label, "dárek")
        t.remove("40012345678")
        XCTAssertTrue(t.parcels.isEmpty)
    }
}

// MARK: - Čas na projektech

@MainActor
final class ProjectClockTests: XCTestCase {
    func testStartStopAndSwitch() {
        let c = ProjectClock(persist: false)
        let t0 = date("2026-12-08T08:00:00Z")
        c.start("zarez", at: t0)
        XCTAssertEqual(c.running?.project, "zarez")
        c.start("jinyuhel", at: t0.addingTimeInterval(3600))
        XCTAssertEqual(c.entries.map(\.project), ["zarez"], "přepnutí zastaví předchozí")
        XCTAssertNil(c.stop(at: t0.addingTimeInterval(3630)), "kratší než minuta se nepočítá")
        XCTAssertEqual(c.entries.count, 1)
        c.start("zarez", at: t0.addingTimeInterval(7200))
        c.stop(at: t0.addingTimeInterval(9000))
        XCTAssertEqual(c.manualSeconds("zarez", from: t0, to: t0.addingTimeInterval(86_400)), 3600 + 1800)
        XCTAssertEqual(c.manualSeconds("zarez", from: t0.addingTimeInterval(1800), to: t0.addingTimeInterval(7500)), 1800 + 300, "ořez na období")
        XCTAssertEqual(c.knownProjects.first, "zarez")
    }

    func testStopsWhenAwayOrAsleep() {
        let c = ProjectClock(persist: false)
        var idle: TimeInterval = 0
        c.idleSeconds = { idle }
        var stopped: [(String, Date)] = []
        c.onAutoStop = { stopped.append(($0, $1)) }
        let t0 = date("2026-12-08T08:00:00Z")
        c.start("zarez", at: t0)
        for m in 1...20 { c.check(now: t0.addingTimeInterval(Double(m) * 60)) }
        XCTAssertNotNil(c.running)
        idle = 16 * 60
        c.check(now: t0.addingTimeInterval(21 * 60))
        XCTAssertNil(c.running)
        XCTAssertEqual(stopped.first?.1, t0.addingTimeInterval(5 * 60), "zastaví se k okamžiku odchodu")
        XCTAssertEqual(c.entries.last?.seconds, 5 * 60)

        // Mac spal: časovač dlouho neběžel.
        idle = 0
        c.start("web", at: t0.addingTimeInterval(3600))
        c.check(now: t0.addingTimeInterval(3660))
        c.check(now: t0.addingTimeInterval(3 * 3600))
        XCTAssertNil(c.running)
        XCTAssertEqual(stopped.last?.1, t0.addingTimeInterval(3660))
    }

    func testSummaryTableAndPeriods() {
        let l = L10n.shared
        let previous = l.language
        defer { l.language = previous }
        l.language = .cs
        let c = ProjectClock(persist: false)
        let now = date("2026-12-10T12:00:00Z")      // čtvrtek
        c.start("zarez", at: date("2026-12-08T08:00:00Z"))
        c.stop(at: date("2026-12-08T10:30:00Z"))
        c.start("Jiný úhel; web", at: date("2026-12-09T08:00:00Z"))
        c.stop(at: date("2026-12-09T09:00:00Z"))
        c.start("zarez", at: date("2026-12-01T08:00:00Z"))   // minulý týden
        c.stop(at: date("2026-12-01T09:00:00Z"))

        let week = ProjectClock.Period.thisWeek.range(now: now)
        XCTAssertEqual(week.from, Calendar.current.date(from: DateComponents(year: 2026, month: 12, day: 7)), "týden od pondělí")
        let rows = c.summary(.thisWeek, agents: ["zarez": 1800, "dmflow": 7200], now: now)
        XCTAssertEqual(rows.map(\.project), ["zarez", "dmflow", "Jiný úhel; web"])
        XCTAssertEqual(rows[0].manual, 9000)
        XCTAssertEqual(rows[0].agents, 1800)
        XCTAssertEqual(c.summary(.lastWeek, agents: [:], now: now).map(\.total), [3600])

        let tsv = ProjectClock.table(rows, l: l, separator: "\t")
        XCTAssertEqual(tsv.split(separator: "\n").first, "Projekt\tTy\tAgenti\tCelkem")
        XCTAssertTrue(tsv.contains("zarez\t2,50\t0,50\t3,00"))
        let csv = ProjectClock.table(rows, l: l, separator: ";")
        XCTAssertTrue(csv.contains("\"Jiný úhel; web\";1,00;0,00;1,00"), "středník v názvu → uvozovky")
        XCTAssertEqual(ProjectClock.clock(3900), "1:05")
        XCTAssertEqual(ProjectClock.hours(5400, locale: Locale(identifier: "en_US")), "1.50")
    }
}

// MARK: - Cloudflare

@MainActor
final class CloudflareTests: XCTestCase {
    private let sample = Data("""
    ⛅️ wrangler 4.152.0
    [
      {"Id": "a1", "Environment": "Production", "Branch": "aplikace", "Source": "6825311", "Deployment": "https://a1.jinyuhel.pages.dev", "Status": "2 hours ago", "Build": "https://dash.cloudflare.com/x/pages/view/jinyuhel/a1"},
      {"Id": "a0", "Environment": "Preview", "Branch": "main", "Source": "1234567", "Deployment": "https://a0.jinyuhel.pages.dev", "Status": "Failure", "Build": "https://dash.cloudflare.com/x/pages/view/jinyuhel/a0"}
    ]
    """.utf8)

    func testParse() throws {
        let now = date("2026-12-08T12:00:00Z")
        let list = try XCTUnwrap(CloudflareService.parse(sample, project: "jinyuhel", now: now))
        XCTAssertEqual(list.count, 2)
        XCTAssertEqual(list[0].status, .success)
        XCTAssertEqual(list[0].finished, date("2026-12-08T10:00:00Z"))
        XCTAssertEqual(list[0].branch, "aplikace")
        XCTAssertEqual(list[0].url?.host, "a1.jinyuhel.pages.dev")
        XCTAssertEqual(list[1].status, .failure)
        XCTAssertNil(CloudflareService.parse(Data("✘ [ERROR] Not logged in.".utf8), project: "x"))

        XCTAssertEqual(CloudflareService.secondsAgo("just now"), 0)
        XCTAssertEqual(CloudflareService.secondsAgo("1 minute ago"), 60)
        XCTAssertEqual(CloudflareService.secondsAgo("3 days ago"), 3 * 86_400)
        XCTAssertNil(CloudflareService.secondsAgo("Active"))
        XCTAssertTrue(CloudflareService.isLoginError("Not logged in. Your auth token has expired and could not be refreshed, and the environment is non-interactive."))
        XCTAssertTrue(CloudflareService.isLoginError("it's necessary to set a CLOUDFLARE_API_TOKEN environment variable"))
        XCTAssertFalse(CloudflareService.isLoginError("Project not found"))
        XCTAssertEqual(CloudflareService.firstLine("\u{1B}[31m✘ [ERROR] Project not found.\u{1B}[0m\nmore"), "Project not found.")
    }

    func testNotifiesOnlyRealChanges() {
        let cf = CloudflareService()
        var changes: [CloudflareService.Change] = []
        cf.onChange = { changes.append($0) }
        func d(_ id: String, _ s: CloudflareService.Status) -> CloudflareService.Deployment {
            .init(id: id, project: "jinyuhel", environment: "Production", branch: "aplikace", commit: "abc", url: nil,
                  dashboard: nil, status: s, finished: nil)
        }
        cf.finish([d("1", .failure)], problem: nil)
        XCTAssertTrue(changes.isEmpty, "první načtení nehlásí staré selhání")
        cf.finish([d("2", .active)], problem: nil)
        cf.finish([d("2", .success)], problem: nil)
        cf.finish([d("3", .success)], problem: nil)
        cf.finish([d("4", .failure)], problem: nil)
        cf.finish([d("4", .failure)], problem: nil)
        XCTAssertEqual(changes, [.succeeded(d("2", .success)), .failed(d("4", .failure))])
        cf.stop()
    }

    func testDiscoverPagesProject() throws {
        let root = try TestEnv.scratch("cf", for: self)
        let worker = root.appendingPathComponent("worker"), site = root.appendingPathComponent("site"), toml = root.appendingPathComponent("toml")
        for f in [worker, site, toml] { try FileManager.default.createDirectory(at: f, withIntermediateDirectories: true) }
        try Data(#"{ "name": "api-worker", "main": "src/index.ts" }"#.utf8).write(to: worker.appendingPathComponent("wrangler.jsonc"))
        try Data("""
        {
          // Pages
          "name": "jinyuhel",
          "pages_build_output_dir": "dist/client"
        }
        """.utf8).write(to: site.appendingPathComponent("wrangler.jsonc"))
        try Data("name = \"muj-web\"\npages_build_output_dir = \"./public\"\n".utf8).write(to: toml.appendingPathComponent("wrangler.toml"))

        let found = CloudflareService.discover(in: [worker.path, site.path])
        XCTAssertEqual(found?.project, "jinyuhel", "worker bez Pages se přeskočí")
        XCTAssertEqual(found?.folder, site.path)
        XCTAssertEqual(CloudflareService.discover(in: [toml.path])?.project, "muj-web")
        XCTAssertNil(CloudflareService.discover(in: [worker.path]))
    }
}

// MARK: - Mikrofon a kamera (jen čtení – nic se neztlumí)

@MainActor
final class MicCameraTests: XCTestCase {
    func testReadsAudioStateWithoutChangingIt() {
        let device = MicCameraMonitor.defaultInputDevice()
        let before = device == 0 ? nil : MicCameraMonitor.volume(device)
        _ = MicCameraMonitor.inputDevices()
        if #available(macOS 14.2, *) { _ = MicCameraMonitor.inputProcesses() }
        _ = MicCameraMonitor.cameraDevices().map(MicCameraMonitor.cameraRunning)
        if device != 0 { _ = MicCameraMonitor.isMuted(device) }
        XCTAssertEqual(device == 0 ? nil : MicCameraMonitor.volume(device), before)
        XCTAssertFalse(MicCameraMonitor.inputDevices().contains { MicCameraMonitor.name(of: $0) == "Zarez Equalizer" })
    }

    func testAppForProcess() throws {
        let running = NSWorkspace.shared.runningApplications.first { $0.bundleIdentifier == "com.apple.finder" }
        try XCTSkipIf(running == nil && TestEnv.isCI, "Finder neběží – CI bez přihlášeného uživatele")
        let finder = try XCTUnwrap(running)
        XCTAssertEqual(MicCameraMonitor.user(for: finder.processIdentifier)?.bundleID, "com.apple.finder")
        XCTAssertNotNil(MicCameraMonitor.user(for: ProcessInfo.processInfo.processIdentifier), "proces bez okna aspoň jménem")
    }
}

// MARK: - Vykreslení mimo obrazovku

@MainActor
final class FeatureRenderTests: XCTestCase {
    private let l = L10n.shared
    private var previous: AppLanguage = .system

    override func setUp() async throws {
        await MainActor.run {
            previous = l.language
            l.language = .cs
        }
    }

    override func tearDown() async throws {
        await MainActor.run { l.language = previous }
    }

    /// Zavřený výřez: vlevo a vpravo od černého výřezu.
    private func notch<A: View, B: View>(_ leading: A, _ trailing: B) -> some View {
        HStack(spacing: 0) {
            leading.frame(width: 56, height: 32)
            Color.black.frame(width: 190, height: 32)
            trailing.frame(width: 56, height: 32)
        }
        .background(Capsule().fill(Color.black))
        .environment(\.colorScheme, .dark)
    }

    func testRenderNotchPieces() throws {
        let mic = MicCameraMonitor()
        // Ikona podle běžícího Finderu, jinak podle bundle ID (bez pádu, když Finder neběží).
        let finder = NSWorkspace.shared.runningApplications.first { $0.bundleIdentifier == "com.apple.finder" }
        mic.setPreview(mic: true, camera: true, users: [.init(pid: finder?.processIdentifier ?? -1, name: "Finder", bundleID: "com.apple.finder")], muted: false)
        let muted = MicCameraMonitor()
        muted.setPreview(mic: true, camera: false, users: [], muted: true)
        let clock = ProjectClock(persist: false)
        clock.start("zarez", at: Date().addingTimeInterval(-3900))
        defer { clock.stop() }

        let view = VStack(spacing: 10) {
            notch(MicLeading(mic: mic), MicTrailing(mic: mic))
            notch(MicLeading(mic: muted), MicTrailing(mic: muted))
            notch(ProjectClockLeading(), ProjectClockTrailing())
            notch(NoticeLeading(notice: .download(names: ["faktura.pdf", "foto.jpg"], path: "/System/Applications/Calculator.app")),
                  NoticeTrailing(notice: .download(names: ["faktura.pdf", "foto.jpg"], path: "/System/Applications/Calculator.app")))
            notch(NoticeLeading(notice: .mic(muted: true)), NoticeTrailing(notice: .mic(muted: true)))
            notch(NoticeLeading(notice: .power(price: "1,05 Kč")), NoticeTrailing(notice: .power(price: "1,05 Kč")))
            notch(NoticeLeading(notice: .parcel(name: "boty", state: "vyzvednout")), NoticeTrailing(notice: .parcel(name: "boty", state: "vyzvednout")))
        }
        .padding(12)
        .background(Color(white: 0.2))
        .environmentObject(l).environmentObject(clock)
        try render(view, "notch-pieces")
    }

    func testRenderHomeLinesAndAgents() throws {
        let rates = ExchangeRates(persist: false)
        rates.fetch = { done in done(Data(#"{"rates":[{"validFor":"2026-12-08","amount":1,"currencyCode":"EUR","rate":24.39}]}"#.utf8)) }
        rates.ensureFresh()
        spin { rates.state != .loading }
        let power = ElectricityPrices(persist: false)
        let sample = try Data(contentsOf: TestEnv.fixture("ote-2026-12-08.json"))
        power.fetch = { _, done in done(sample) }
        let now = date("2026-12-08T08:00:00Z")
        power.ensure("2026-12-08", now: now)
        spin { power.state != .loading }
        let parcels = ParcelTracker(persist: false)
        parcels.fetch = { _, _, done in done(nil, 0) }
        parcels.add("Z1234567890", carrier: .packeta, label: "boty", now: now)
        parcels.add("RR123456785CZ", carrier: .cpost, now: now)
        parcels.apply("Z1234567890", data: Data(#"{"item":{"packetStatusId":"2","storedUntil":"2026-12-14"}}"#.utf8), status: 200, now: now)
        let cf = CloudflareService()
        cf.finish([CloudflareService.Deployment(id: "1", project: "jinyuhel", environment: "Production", branch: "aplikace", commit: "6825311",
                                                url: URL(string: "https://jinyuhel.cz"), dashboard: nil, status: .success,
                                                finished: Date().addingTimeInterval(-7200)),
                   CloudflareService.Deployment(id: "2", project: "dmflow", environment: "Preview", branch: "main", commit: "1a2b3c4",
                                                url: nil, dashboard: nil, status: .failure, finished: nil)], problem: nil)
        defer { cf.stop() }
        let w = try XCTUnwrap(power.cheapest(hours: 2, now: now))

        let view = VStack(alignment: .leading, spacing: 8) {
            PowerLine(window: w, now: now)
            ParcelLine(parcel: parcels.visible(now: now)[0], more: parcels.visible(now: now).count - 1)
            Divider().overlay(Color.white.opacity(0.2))
            CloudflareSection()
        }
        .frame(width: 420, alignment: .leading)
        .padding(12)
        .background(Color.black)
        .foregroundStyle(.white)
        .environment(\.colorScheme, .dark)
        .environmentObject(l).environmentObject(power).environmentObject(rates).environmentObject(parcels).environmentObject(cf)
        try render(view, "home-lines-cloudflare")
    }

    func testRenderProjectTime() throws {
        RecapStore.shared = RecapStore(persist: false)
        let clock = ProjectClock(persist: false)
        let monday = RecapStore.calendar.dateInterval(of: .weekOfYear, for: Date())!.start
        clock.start("zarez", at: monday.addingTimeInterval(9 * 3600))
        clock.stop(at: monday.addingTimeInterval(11.5 * 3600))
        clock.start("Jiný úhel", at: monday.addingTimeInterval(13 * 3600))
        clock.stop(at: monday.addingTimeInterval(14 * 3600 + 20 * 60))

        let card = VStack(alignment: .leading) { ProjectTimeCard() }
            .frame(width: 520)
            .padding(16)
            .background(Color(nsColor: .windowBackgroundColor))
            .environment(\.colorScheme, .light)
            .environmentObject(l).environmentObject(clock)
        try render(card, "project-time-card")

        let row = ProjectClockRow()
            .padding(10).background(Color.black).environment(\.colorScheme, .dark)
            .environmentObject(l).environmentObject(clock)
        try render(row, "project-clock-row")
    }
}

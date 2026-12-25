import AppKit
import EventKit
import ObjectiveC
import SwiftUI
import XCTest
@testable import Zarez

// Vizuální procházka aplikací: všechny stránky Nastavení, otevřený výřez (každá záložka), zavřený výřez
// (živé stavy) a paleta – vykreslené mimo obrazovku do PNG. Nic se neukazuje na obrazovce (okno se nikdy
// nezobrazí, aplikace má politiku .prohibited), nic se nestahuje (všechna stahování jsou podvržená).
// Pojistky: zablokuje se každé spuštění procesu (i `claude auth status`, na který se ptá průvodce a stránka
// Limity) a každý požadavek přes URLSession.shared; test selže, kdyby se o něco jiného pokusilo vykreslení.
// Nastavení se mění jen v paměti (argumentová doména UserDefaults); co aplikace sama zapíše zpět, se po testu vrátí.
// Obrázky jdou do TestEnv.renders("WalkthroughRenders") (ZAREZ_RENDER_DIR, jinak dočasná složka) a zůstávají.

private let walkOut = TestEnv.renders("WalkthroughRenders")

// MARK: - Vykreslování

@MainActor
private func settle(_ seconds: TimeInterval = 0.25) {
    RunLoop.main.run(until: Date().addingTimeInterval(seconds))
}

/// Co aktuální test vykreslil (jméno → velikost v bodech) – testy podle toho ověří, že žádný obrázek nechybí.
@MainActor
private var rendered: [String: CGSize] = [:]

/// Kolik různých barev obrázek má (počítá se jen do `limit`). Prázdný nebo jednobarevný snímek má 0–1.
private func distinctColors(_ rep: NSBitmapImageRep, limit: Int = 3) -> Int {
    var seen = Set<UInt64>()
    if !rep.isPlanar, rep.bitsPerPixel % 8 == 0, let data = rep.bitmapData {
        let bytes = rep.bitsPerPixel / 8
        for y in 0..<rep.pixelsHigh {
            let row = data + y * rep.bytesPerRow
            for x in 0..<rep.pixelsWide {
                var value: UInt64 = 0
                for b in 0..<min(bytes, 8) { value = value << 8 | UInt64(row[x * bytes + b]) }
                if seen.insert(value).inserted, seen.count >= limit { return seen.count }
            }
        }
        return seen.count
    }
    // Neobvyklý formát: jen mřížka vzorků.
    for y in stride(from: 0, to: rep.pixelsHigh, by: max(1, rep.pixelsHigh / 64)) {
        for x in stride(from: 0, to: rep.pixelsWide, by: max(1, rep.pixelsWide / 64)) {
            guard let c = rep.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
            let value = [c.redComponent, c.greenComponent, c.blueComponent, c.alphaComponent]
                .reduce(UInt64(0)) { $0 << 8 | UInt64(min(255, max(0, ($1 * 255).rounded()))) }
            if seen.insert(value).inserted, seen.count >= limit { return seen.count }
        }
    }
    return seen.count
}

@MainActor
private func writePNG(_ rep: NSBitmapImageRep, _ name: String) throws {
    // Levná, ale skutečná kontrola: obrázek má rozměry a není prázdný (jedna barva = nic se nevykreslilo).
    XCTAssertGreaterThan(rep.pixelsWide, 0, name)
    XCTAssertGreaterThan(rep.pixelsHigh, 0, name)
    XCTAssertGreaterThanOrEqual(distinctColors(rep), 3, "\(name): obrázek je prázdný")
    let png = try XCTUnwrap(rep.representation(using: .png, properties: [:]))
    XCTAssertFalse(png.isEmpty, name)
    let out = walkOut.appendingPathComponent("\(name).png")
    try FileManager.default.createDirectory(at: out.deletingLastPathComponent(), withIntermediateDirectories: true)
    try png.write(to: out)
    rendered[name] = rep.size
}

@MainActor
private func snapshot(_ view: NSView, _ name: String) throws {
    view.layoutSubtreeIfNeeded()
    let rep = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
    view.cacheDisplay(in: view.bounds, to: rep)
    // Snímek má přesně velikost pohledu (v bodech) a aspoň jeden pixel na bod.
    XCTAssertEqual(rep.size.width, view.bounds.width, accuracy: 0.5, name)
    XCTAssertEqual(rep.size.height, view.bounds.height, accuracy: 0.5, name)
    XCTAssertGreaterThanOrEqual(CGFloat(rep.pixelsWide), view.bounds.width.rounded(.down), name)
    try writePNG(rep, name)
}

/// Okno, které se nikdy neobjeví na obrazovce (nikdy se neřadí dopředu) – jen hostí pohled pro snímek.
@MainActor
private final class OffscreenHost {
    let window: NSWindow
    let host: NSView

    init<V: View>(_ view: V, size: CGSize, dark: Bool) {
        let host = NSHostingView(rootView: view)
        host.frame = CGRect(origin: .zero, size: size)
        let w = NSWindow(contentRect: CGRect(x: -30000, y: -30000, width: size.width, height: size.height),
                         styleMask: [.borderless], backing: .buffered, defer: true)
        w.isReleasedWhenClosed = false
        w.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        w.contentView = host
        self.window = w
        self.host = host
        host.layoutSubtreeIfNeeded()
        settle()
        host.layoutSubtreeIfNeeded()
        precondition(!w.isVisible, "okno se nesmí ukázat")
    }

    func snap(_ name: String) throws { try snapshot(host, name) }

    /// Všechny posuvné oblasti v pohledu (SwiftUI ScrollView = NSScrollView).
    var scrollViews: [NSScrollView] {
        var out: [NSScrollView] = []
        func walk(_ v: NSView) {
            if let s = v as? NSScrollView { out.append(s) }
            v.subviews.forEach(walk)
        }
        walk(host)
        return out
    }

    func close() {
        XCTAssertFalse(window.isVisible, "okno se nesmí ukázat")
        window.contentView = nil
        window.close()
    }
}

/// Celá délka posuvné oblasti: projede ji po obrazovkách (tak, jak ji vidí uživatel) a dlaždice složí pod sebe.
@MainActor
private func stitchScroll(_ h: OffscreenHost, scroll: NSScrollView, _ name: String) throws {
    let clip = scroll.contentView
    guard let doc = scroll.documentView else { return }
    let total = doc.bounds.height, visible = clip.bounds.height
    let rect = clip.convert(clip.bounds, to: h.host)
    var tiles: [(top: CGFloat, rep: NSBitmapImageRep)] = []
    var top: CGFloat = 0
    while true {
        let originY = doc.isFlipped ? top : total - visible - top
        clip.scroll(to: NSPoint(x: 0, y: originY))
        scroll.reflectScrolledClipView(clip)
        settle(0.2)
        h.host.layoutSubtreeIfNeeded()
        let rep = try XCTUnwrap(h.host.bitmapImageRepForCachingDisplay(in: rect))
        h.host.cacheDisplay(in: rect, to: rep)
        tiles.append((top, rep))
        if top >= total - visible - 0.5 { break }
        top = min(top + visible, total - visible)
    }
    let scale = CGFloat(tiles[0].rep.pixelsWide) / rect.width
    let out = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(rect.width * scale), pixelsHigh: Int(total * scale),
                                             bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                             colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: out)
    for t in tiles {
        let hgt = CGFloat(t.rep.pixelsHigh)
        t.rep.draw(in: CGRect(x: 0, y: total * scale - t.top * scale - hgt, width: CGFloat(t.rep.pixelsWide), height: hgt))
    }
    NSGraphicsContext.restoreGraphicsState()
    clip.scroll(to: NSPoint(x: 0, y: doc.isFlipped ? 0 : total - visible))
    scroll.reflectScrolledClipView(clip)
    // Celá stránka je delší než jedna obrazovka.
    XCTAssertGreaterThan(tiles.count, 1, name)
    XCTAssertGreaterThan(out.pixelsHigh, tiles[0].rep.pixelsHigh, name)
    try writePNG(out, name)
}

/// Snímek má v každém rozměru požadovanou velikost, nebo přirozenou velikost obsahu (NSHostingView se obsahu
/// s pevnou velikostí přizpůsobí sám) – obsah tedy není oříznutý ani doplněný prázdnem.
@MainActor
private func assertCanvas(_ h: OffscreenHost, requested: CGSize, _ name: String) {
    guard let got = rendered[name] else { return XCTFail("\(name): chybí snímek") }
    let natural = h.host.fittingSize
    // Do jednoho bodu: přirozená velikost může být neceločíselná (724,5), pohled se zaokrouhlí na celé body.
    func fits(_ a: CGFloat, _ wanted: CGFloat, _ own: CGFloat) -> Bool { abs(a - wanted) <= 1 || abs(a - own) <= 1 }
    // Výška obsahu se může po snímku ještě o pár bodů změnit (průvodce dočte stav na pozadí), proto u výšky
    // stačí, že snímek není prázdný a není vyšší než plátno ani obsah.
    let heightOK = got.height > 0 && got.height <= max(requested.height, natural.height) + 1
    XCTAssertTrue(fits(got.width, requested.width, natural.width) && heightOK,
                  "\(name): \(got) není požadovaná velikost \(requested) ani velikost obsahu \(natural)")
}

@MainActor
private func hostRender<V: View>(_ view: V, size: CGSize, dark: Bool = true, _ name: String) throws {
    let h = OffscreenHost(view, size: size, dark: dark)
    defer { h.close() }
    try h.snap(name)
    assertCanvas(h, requested: size, name)
}

// MARK: - Pojistka proti spouštění procesů

/// Během testu zablokuje každé spuštění procesu (Process.run → -[NSConcreteTask launchAndReturnError:]).
/// Průvodce i stránka Limity se na pozadí ptají `claude auth status` – skutečného Clauda (cesta
/// `SetupModel.claudePath` je pevná, nejde podvrhnout). Mimo test se volání předá původní implementaci.
private final class ProcessLaunchGuard: @unchecked Sendable {
    static let shared = ProcessLaunchGuard()

    struct NotBlocked: Error, CustomStringConvertible {
        var description: String { "Pojistka proti spouštění procesů nefunguje – test se nespustí" }
    }

    private let lock = NSLock()
    private var armed = false
    private var installed = false
    private var blocked: [String] = []

    /// Nahradí implementaci jednou za běh; vypnutá pojistka jen předá volání dál.
    private func install() {
        guard !installed,
              let cls = NSClassFromString("NSConcreteTask"),
              let method = class_getInstanceMethod(cls, NSSelectorFromString("launchAndReturnError:")) else { return }
        typealias Launch = @convention(c) (AnyObject, Selector, AutoreleasingUnsafeMutablePointer<NSError?>?) -> Bool
        let original = unsafeBitCast(method_getImplementation(method), to: Launch.self)
        let selector = method_getName(method)
        let replacement: @convention(block) (AnyObject, AutoreleasingUnsafeMutablePointer<NSError?>?) -> Bool = { task, error in
            if let path = ProcessLaunchGuard.shared.intercept(task) {
                error?.pointee = NSError(domain: "WalkthroughRenders", code: 1,
                                         userInfo: [NSLocalizedDescriptionKey: "Spuštění zablokováno v testu: \(path)"])
                return false
            }
            return original(task, selector, error)
        }
        method_setImplementation(method, imp_implementationWithBlock(replacement))
        installed = true
    }

    private func intercept(_ task: AnyObject) -> String? {
        lock.lock(); defer { lock.unlock() }
        guard armed else { return nil }
        let path = (task as? Process)?.executableURL?.path ?? "?"
        blocked.append(path)
        return path
    }

    /// Zapnout a hned ověřit neškodným /usr/bin/true, že spuštění opravdu neprojde.
    func arm() throws {
        lock.lock()
        install()
        armed = true
        blocked = []
        lock.unlock()
        let probe = Process()
        probe.executableURL = URL(fileURLWithPath: "/usr/bin/true")
        if (try? probe.run()) != nil {
            probe.waitUntilExit()
            throw NotBlocked()
        }
        lock.lock(); blocked = []; lock.unlock()
    }

    /// Vypnout; vrátí, co se během testu zkoušelo spustit.
    func disarm() -> [String] {
        lock.lock(); defer { lock.unlock() }
        armed = false
        return blocked
    }
}

/// Druhá pojistka: každý požadavek přes URLSession.shared během testu selže a zapíše se (nic se nesmí stahovat).
private final class BlockedNetwork: URLProtocol {
    private static let lock = NSLock()
    private static var attempts: [String] = []

    static func start() {
        lock.lock(); attempts = []; lock.unlock()
        URLProtocol.registerClass(BlockedNetwork.self)
    }

    /// Vypnout; vrátí adresy, na které se během testu něco zkoušelo připojit.
    static func stop() -> [String] {
        URLProtocol.unregisterClass(BlockedNetwork.self)
        lock.lock(); defer { lock.unlock() }
        return attempts
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        Self.lock.lock()
        Self.attempts.append(request.url?.absoluteString ?? "?")
        Self.lock.unlock()
        client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
    }

    override func stopLoading() {}
}

// MARK: - Nastavení jen v paměti

/// Argumentová doména UserDefaults je jen v paměti a má přednost před vším, co v doméně xctestu zůstalo
/// z dřívějších běhů nebo jiných testů. Aplikace ale některé hodnoty sama zapíše zpět (PomodoroTimer historii
/// soustředění už při vytvoření, L10n jazyk, ProjectClock poslední projekt) – proto se uložené hodnoty
/// dotčených klíčů v doméně xctestu po testu vrátí, jak byly (klíč, který tam nebyl, se smaže).
@MainActor
private enum WalkDefaults {
    private static var savedArguments: [String: Any]?
    /// Uložená hodnota před testem (nil = klíč v doméně xctestu nebyl).
    private static var savedPersistent: [String: Any?] = [:]

    private static var persistent: [String: Any] {
        Bundle.main.bundleIdentifier.flatMap { UserDefaults.standard.persistentDomain(forName: $0) } ?? [:]
    }

    static func apply(_ values: [String: Any]) {
        let d = UserDefaults.standard
        let current = d.volatileDomain(forName: UserDefaults.argumentDomain)
        if savedArguments == nil { savedArguments = current }
        remember(Array(values.keys))
        d.removeVolatileDomain(forName: UserDefaults.argumentDomain)
        d.setVolatileDomain(current.merging(values) { _, new in new }, forName: UserDefaults.argumentDomain)
    }

    /// Zapamatovat uloženou hodnotu klíčů, které test může nepřímo přepsat.
    static func remember(_ keys: [String]) {
        let stored = persistent
        for key in keys where savedPersistent.index(forKey: key) == nil {
            savedPersistent.updateValue(stored[key], forKey: key)
        }
    }

    static func restore() {
        let d = UserDefaults.standard
        if let savedArguments {
            d.removeVolatileDomain(forName: UserDefaults.argumentDomain)
            d.setVolatileDomain(savedArguments, forName: UserDefaults.argumentDomain)
        }
        savedArguments = nil
        let stored = persistent
        for (key, old) in savedPersistent {
            if let old {
                if !((stored[key] as? NSObject)?.isEqual(old) ?? false) { d.set(old, forKey: key) }
            } else if stored[key] != nil {
                d.removeObject(forKey: key)
            }
        }
        savedPersistent = [:]
    }
}

/// Den („2026-12-08“) posunutý o `offset` dní od dneška – ukázková data zůstanou čerstvá, ať test běží kdykoli.
private func walkDay(_ offset: Int, calendar: Calendar = .current) -> String {
    let d = calendar.date(byAdding: .day, value: offset, to: Date())!
    let c = calendar.dateComponents([.year, .month, .day], from: d)
    return String(format: "%04d-%02d-%02d", c.year!, c.month!, c.day!)
}

/// Výchozí hodnoty jako v aplikaci, plus zapnuté funkce kvůli obsahu a pojistky.
private func walkDefaults() -> [String: Any] {
    [
        "workMinutes": 25, "breakMinutes": 5, "haptics": true, "showNameDays": true,
        "liveActivity": true, "hoverDelay": 0.12, "hoverTabs": true, "meetingLead": 10,
        "clipboardEnabled": true, "pasteDirectly": true, "showOverdue": true,
        // Bez limitů: jinak by aplikace četla Klíčenku, ~/.claude/.credentials.json a ~/.codex a volala API.
        "usageEnabled": false,
        "hotkeysEnabled": true, "agentsEnabled": true, "agentApprovals": true, "agentInteractions": true, "agentReminders": true,
        "agentCelebrate": true, "agentReplyMode": "type", "agendaDays": 1, "batteryNotices": true, "headphoneNotices": true,
        // Živý ekvalizér sahá na AppDelegate (v testu není).
        "liveEqualizer": false,
        "zarekEnabled": true, "zarekPeek": true, "zarekOutfits": true, "autoUpdate": true,
        "zarekColor": "dusk", "zarekAccessory": "none", "leaveEnabled": true, "walkMinutes": 5, "weatherEnabled": true,
        "chmiEnabled": true, "contactsOccasions": true, "shelfDownloads": true, "micCamera": true, "powerEnabled": true,
        "powerHours": 2, "powerRemind": true, "cloudflareEnabled": true, "githubEnabled": true,
        "cloudflareProjects": "jinyuhel, dmflow-backoffice", "leaveLines": "818, 250",
        "clipExcluded": ["com.apple.keychainaccess", "com.1password.1password"],
        // Soustředění za posledních sedm dní (původně 2.–8. 12. 2026).
        "focusHistory": [walkDay(-6): 3, walkDay(-5): 5, walkDay(-4): 1, walkDay(-3): 6, walkDay(-1): 2, walkDay(0): 4],
        "note": "Zítra: zavolat do servisu kvůli kolu, objednat toner do tiskárny.\nPo obědě projít PR #162 a #88.",
        // Žádná uložená zastávka ani klíč Golemio: záložka MHD nic nestahuje. Zastávka jako řetězec, ne data:
        // TransitService ji pak vůbec nečte (jinak by ji při vytvoření zapsal zpět a hned obnovoval).
        "pidStop": "", "golemioKey": "",
        // Všechny záložky ve výchozím pořadí.
        "tabOrder": [String](), "hiddenTabs": [String](),
    ]
}

// MARK: - Ukázková data

private func iso(_ s: String) -> Date { ISO8601DateFormatter().date(from: s)! }

@MainActor
private func hook(_ json: [String: Any]) -> HookEvent {
    HookEvent(data: try! JSONSerialization.data(withJSONObject: json))!
}

/// Všechny objekty prostředí jako v AppDelegate.inject – s ukázkovými daty, bez sítě.
@MainActor
private final class WalkEnv {
    /// Prostředí vytvořená v aktuálním testu – před vypnutím pojistky musí doběhnout jejich kontroly.
    static var live: [WalkEnv] = []
    /// Kontroly přihlášení Claude už doběhly (a žádná další se nespustí).
    private(set) var checksFinished = false

    let model = NotchModel()
    let media = MediaController()
    let battery = BatteryMonitor()
    let pomodoro: PomodoroTimer
    let shelf = ShelfStore(persist: false)
    let events = EventService()
    let clipboard = ClipboardStore()          // nikdy start()/poll – nic se neuloží ani nepřečte
    let usage = UsageMonitor()
    let palette = PaletteModel()
    let setup = SetupModel()
    let contacts = ContactsService()
    let weather = WeatherService()
    let transit = TransitService()
    let nav = SettingsNav()
    let updates = UpdateChecker()
    var agents = SessionStore()
    var approvals = ApprovalCenter()
    var interactions = InteractionCenter()
    let recap: RecapStore
    let zarek = ZarekBrain()
    let github = GitHubService()
    let rates = ExchangeRates(persist: false)
    let mic = MicCameraMonitor()
    let power = ElectricityPrices(persist: false)
    let parcels = ParcelTracker(persist: false)
    let clock = ProjectClock(persist: false)
    let cloudflare = CloudflareService()
    let l = L10n.shared

    init(files: URL) throws {
        recap = RecapStore.shared
        pomodoro = PomodoroTimer()
        battery.update()
        setup.claudeLoggedIn = true   // ať odpověď `claude auth status` nikdy nesahá na AppDelegate
        Self.live.append(self)

        // Kurzy ČNB (podvržené)
        rates.fetch = { done in
            done(Data(#"{"rates":[{"validFor":"2026-12-08","amount":1,"currencyCode":"EUR","rate":24.315},{"validFor":"2026-12-08","amount":1,"currencyCode":"USD","rate":20.5},{"validFor":"2026-12-08","amount":1,"currencyCode":"GBP","rate":27.6},{"validFor":"2026-12-08","amount":100,"currencyCode":"HUF","rate":6.2}]}"#.utf8))
        }
        rates.ensureFresh()
        spinUntil { self.rates.state != .loading }
        XCTAssertEqual(rates.sheet?.rates["EUR"]?.rate, 24.315, "kurzy se nenačetly")

        // Elektřina: průběh dne ve tvaru odpovědi OTE (testovací data) jako dnešek a zítřek,
        // ať karty i paleta mají co ukázat v kteroukoli denní dobu.
        let ote = try Data(contentsOf: TestEnv.fixture("walkthrough-ote-2026-12-08.json"))
        let now = Date()
        let today = ExchangeRates.day(now), tomorrow = ExchangeRates.day(now.addingTimeInterval(24 * 3600))
        power.fetch = { day, done in done(day == today || day == tomorrow ? ote : nil) }
        for day in [today, tomorrow] {
            power.ensure(day)
            spinUntil { self.power.state != .loading }
        }
        XCTAssertEqual(power.days[today]?.slots.count, 96, "ceny elektřiny se nenačetly")
        XCTAssertNotNil(power.cheapest(hours: 2), "chybí nejlevnější blok")

        // Zásilky
        parcels.fetch = { _, _, done in done(nil, 0) }
        parcels.add("Z1234567890", carrier: .packeta, label: "boty", now: now)
        parcels.add("RR123456785CZ", carrier: .cpost, label: "dárek pro mámu", now: now)
        parcels.add("40012345678", carrier: .ppl, now: now)
        parcels.apply("Z1234567890", data: Data(#"{"item":{"packetStatusId":"2","storedUntil":"\#(walkDay(6))"}}"#.utf8), status: 200, now: now)
        parcels.apply("RR123456785CZ", data: Data(#"[{"id":"RR123456785CZ","attributes":{"ulozeniDo":null},"states":{"state":[{"id":"-M","date":"2026-12-06","text":"Obdrženy údaje k zásilce."},{"id":"21","date":"2026-12-07","text":"Zásilka převzata do přepravy."}]}}]"#.utf8), status: 200, now: now)
        spinUntil { !self.parcels.checking }
        XCTAssertEqual(parcels.parcels.count, 3)
        XCTAssertEqual(parcels.parcels.first { $0.number == "Z1234567890" }?.phase, .ready)

        // Měření času: tento týden + běžící projekt
        let monday = RecapStore.calendar.dateInterval(of: .weekOfYear, for: now)!.start
        clock.start("zarez", at: monday.addingTimeInterval(9 * 3600))
        clock.stop(at: monday.addingTimeInterval(11.5 * 3600))
        clock.start("Jiný úhel – web a rezervační systém", at: monday.addingTimeInterval(13 * 3600))
        clock.stop(at: monday.addingTimeInterval(14 * 3600 + 20 * 60))
        clock.start("dmflow", at: now.addingTimeInterval(-26 * 3600))
        clock.stop(at: now.addingTimeInterval(-24 * 3600))
        clock.start("zarez", at: now.addingTimeInterval(-3900))

        // GitHub a Cloudflare
        github.setPreview(mine: [
            .init(number: 162, title: "Opakování CI z výřezu", url: URL(string: "https://github.com/x/zarez/pull/162")!, repo: "x/zarez", checks: .failure),
            .init(number: 161, title: "Kurzy ČNB v paletě příkazů a převod měn podle aktuálního kurzovního lístku", url: URL(string: "https://github.com/x/zarez/pull/161")!, repo: "x/zarez", checks: .success),
            .init(number: 37, title: "Rezervační formulář", url: URL(string: "https://github.com/x/jinyuhel/pull/37")!, repo: "x/jinyuhel", checks: .pending),
        ], reviews: [
            .init(number: 88, title: "Oprava widgetu počasí", url: URL(string: "https://github.com/x/web/pull/88")!, repo: "x/web", checks: .failure, author: "kolega"),
        ])
        cloudflare.finish([
            .init(id: "1", project: "jinyuhel", environment: "Production", branch: "aplikace", commit: "6825311",
                  url: URL(string: "https://jinyuhel.cz"), dashboard: nil, status: .success, finished: now.addingTimeInterval(-7200)),
            .init(id: "2", project: "dmflow-backoffice", environment: "Preview", branch: "main", commit: "1a2b3c4",
                  url: nil, dashboard: nil, status: .failure, finished: nil),
        ], problem: nil)

        // Mikrofon a kamera (jen náhled, nic se neztlumí)
        let finder = NSWorkspace.shared.runningApplications.first { $0.bundleIdentifier == "com.apple.finder" }
        mic.setPreview(mic: true, camera: true,
                       users: finder.map { [.init(pid: $0.processIdentifier, name: "Finder", bundleID: "com.apple.finder")] } ?? [],
                       muted: false)

        // Police: skutečné (prázdné) soubory v dočasné složce testu (kvůli ikonám)
        try FileManager.default.createDirectory(at: files, withIntermediateDirectories: true)
        let names = ["Faktura-2026-12-08.pdf", "Fotka z dovolené v Chorvatsku – pláž u Splitu.jpg", "prezentace.key",
                     "Zarez-1.5.0.dmg", "poznámky.txt"]
        let urls = names.map { files.appendingPathComponent($0) }
        for u in urls where !FileManager.default.fileExists(atPath: u.path) { try Data("x".utf8).write(to: u) }
        shelf.add(Array(urls[2...]))
        shelf.addDownloaded(Array(urls[..<2]))
        XCTAssertEqual(shelf.items.count, 5)

        // Paleta: nedávné projekty
        palette.projects = [.init(path: "/Users/demo/Projects/zarez"), .init(path: "/Users/demo/Projects/jinyuhel-web"),
                            .init(path: "/Users/demo/Projects/dmflow")]

        // Agenti
        fillAgents()
        fillRecap()
        XCTAssertEqual(agents.sessions.count, 5)

        model.notchSize = CGSize(width: 190, height: 32)
    }

    func spinUntil(timeout: TimeInterval = 3, _ c: () -> Bool) {
        let deadline = Date().addingTimeInterval(timeout)
        while !c() && Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
    }

    func fillAgents() {
        agents = SessionStore()
        let p = "/Users/demo/Projects/"
        // 1) Claude pracuje: spouští testy
        agents.handle(hook(["hook_event_name": "UserPromptSubmit", "session_id": "s1", "cwd": p + "zarez", "transcript_path": "/nonexistent/s1.jsonl", "prompt": "spusť testy"]))
        agents.handle(hook(["hook_event_name": "PreToolUse", "session_id": "s1", "cwd": p + "zarez", "tool_name": "Bash",
                            "tool_input": ["command": "swift test --filter WalkthroughRenders", "description": "Run the walkthrough render tests"]]))
        agents.setContext("s1", percent: 64)
        // 2) Codex hotovo se změnami
        let patch = "*** Begin Patch\n*** Update File: src/components/Header.astro\n@@\n-<nav class=\"menu\">\n+<nav class=\"menu menu--sticky\">\n   <a href=\"/\">Domů</a>\n+  <a href=\"/rezervace\">Rezervace</a>\n*** Update File: src/styles/footer.css\n@@\n-.footer { padding: 12px; }\n+.footer { padding: 16px 24px; }\n*** End Patch"
        agents.handle(hookQ(["hook_event_name": "UserPromptSubmit", "session_id": "s2", "cwd": p + "jinyuhel-web", "transcript_path": "/nonexistent/s2.jsonl"], agent: "codex"))
        agents.handle(hookQ(["hook_event_name": "PostToolUse", "session_id": "s2", "cwd": p + "jinyuhel-web", "tool_name": "apply_patch", "tool_input": ["command": patch]], agent: "codex"))
        agents.handle(hookQ(["hook_event_name": "Stop", "session_id": "s2", "cwd": p + "jinyuhel-web",
                             "last_assistant_message": "Upravil jsem hlavičku webu (lepivé menu, nový odkaz na rezervace) a zvětšil odsazení patičky. Build prochází, nasazení na Pages čeká na schválení."], agent: "codex"))
        // 3) Claude čeká na schválení
        let permission: [String: Any] = ["hook_event_name": "PermissionRequest", "session_id": "s3", "cwd": p + "dmflow", "transcript_path": "/nonexistent/s3.jsonl",
                                         "tool_name": "Bash", "tool_input": ["command": "rm -rf node_modules && npm ci && npm run build -- --mode production", "description": "Clean install and production build"],
                                         "permission_suggestions": [["type": "addRules", "behavior": "allow", "rules": [["toolName": "Bash", "ruleContent": "npm ci:*"]]]]]
        agents.handle(hook(["hook_event_name": "UserPromptSubmit", "session_id": "s3", "cwd": p + "dmflow"]))
        agents.handle(hook(permission))
        // 4) Claude přemýšlí v projektu s dlouhým názvem
        agents.handle(hook(["hook_event_name": "UserPromptSubmit", "session_id": "s4", "cwd": p + "velmi-dlouhy-nazev-projektu-pro-test-orezani"]))
        // 5) Chyba (limit)
        agents.handle(hook(["hook_event_name": "UserPromptSubmit", "session_id": "s5", "cwd": p + "notes"]))
        agents.handle(hook(["hook_event_name": "StopFailure", "session_id": "s5", "cwd": p + "notes", "error": "rate_limit",
                            "error_details": "You have reached your 5-hour limit. Resets at 3pm."]))
        lastPermission = permission
    }

    var lastPermission: [String: Any] = [:]

    func fillRecap() {
        let cal = RecapStore.calendar
        let thisMonday = cal.dateInterval(of: .weekOfYear, for: Date())!.start
        let lastMonday = cal.date(byAdding: .day, value: -7, to: thisMonday)!
        let projects = ["zarez", "jinyuhel-web", "dmflow", "zarez", "zarez", "notes"]
        for (i, project) in projects.enumerated() {
            for monday in [lastMonday, thisMonday] where monday < Date() {
                var s = Session(id: "r\(i)-\(monday.timeIntervalSince1970)", agent: i % 3 == 1 ? .codex : .claude)
                s.cwd = "/Users/demo/Projects/" + project
                let start = monday.addingTimeInterval(Double(i) * 86_400 * 0.8 + 9 * 3600)
                guard start < Date() else { continue }
                s.lastTurnStart = start
                s.lastTurnDuration = Double(1200 + i * 900)
                s.lastTurnWorking = Double(1100 + i * 850)
                s.lastTurnTally = TurnTally(files: 3 + i, added: 120 * (i + 1), removed: 35 * (i + 1), commands: 2 + i)
                recap.record(s, at: Date())
            }
        }
        for _ in 0..<12 { recap.note(.allow, at: lastMonday.addingTimeInterval(3 * 86_400)) }
        recap.note(.deny, at: lastMonday.addingTimeInterval(3 * 86_400))
        recap.note(.question, at: lastMonday.addingTimeInterval(2 * 86_400))
    }

    func addApproval() {
        approvals = ApprovalCenter()
        approvals.add(hook(lastPermission)) { _ in }
    }

    func addQuestion() {
        interactions = InteractionCenter()
        agents.handle(hook(["hook_event_name": "PreToolUse", "session_id": "s1", "cwd": "/Users/demo/Projects/zarez", "tool_name": "AskUserQuestion",
                            "tool_input": questionInput]))
        interactions.add(hook(["hook_event_name": "PreToolUse", "session_id": "s1", "cwd": "/Users/demo/Projects/zarez", "tool_name": "AskUserQuestion",
                               "tool_input": questionInput])) { _ in }
    }

    private var questionInput: [String: Any] {
        ["questions": [
            ["question": "Kam mám uložit vykreslené obrázky z procházky – do scratchpadu, nebo přímo do složky projektu?", "header": "Výstup", "multiSelect": false,
             "options": [["label": "Scratchpad", "description": "Dočasné, smaže se po restartu"],
                         ["label": "Složka projektu", "description": "docs/screenshots, verzované v gitu"],
                         ["label": "Obojí", "description": ""],
                         ["label": "Zeptej se mě u každého souboru zvlášť, než ho uložíš", "description": "Pomalejší, ale máš nad tím plnou kontrolu"]]],
            ["question": "Vykreslit i anglickou verzi?", "header": "Jazyk", "multiSelect": true,
             "options": [["label": "Čeština", "description": ""], ["label": "English", "description": ""]]],
        ]]
    }

    func addPlan() {
        interactions = InteractionCenter()
        let plan = """
        # Plán: vizuální procházka Zářezu

        1. Vykreslit **všechny stránky Nastavení** ve světlém i tmavém režimu
        2. Otevřený výřez – každá záložka s ukázkovými daty
        3. Zavřený výřez – živé stavy (`media`, `timer`, `agent`, `notice` …)

        ## Kontrola
        - oříznuté texty a překrývání
        - kontrast ve světlém i tmavém režimu
        - anglické texty, které rozbijí rozložení

        ```bash
        swift test --filter WalkthroughRenders
        ```
        """
        interactions.add(hook(["hook_event_name": "PreToolUse", "session_id": "s1", "cwd": "/Users/demo/Projects/zarez", "tool_name": "ExitPlanMode",
                               "tool_input": ["plan": plan]])) { _ in }
    }

    func inject<V: View>(_ v: V) -> some View {
        v.environmentObject(model).environmentObject(media).environmentObject(battery)
            .environmentObject(pomodoro).environmentObject(shelf).environmentObject(events)
            .environmentObject(clipboard).environmentObject(usage).environmentObject(palette).environmentObject(setup)
            .environmentObject(contacts).environmentObject(weather).environmentObject(transit).environmentObject(nav).environmentObject(updates)
            .environmentObject(agents).environmentObject(approvals).environmentObject(interactions)
            .environmentObject(recap).environmentObject(zarek).environmentObject(github).environmentObject(rates)
            .environmentObject(mic).environmentObject(power).environmentObject(parcels).environmentObject(clock).environmentObject(cloudflare)
            .environmentObject(l)
    }

    /// Průvodce a stránka Limity spouštějí na pozadí kontrolu přihlášení Claude (pojistka ji zablokuje).
    /// Před vypnutím pojistky musí každá taková kontrola doběhnout: nová ani rozběhnutá pak skončí
    /// s „nepřihlášen“ a další už se nespustí (časovač průvodce stojí).
    func finishSetupChecks() {
        guard !checksFinished else { return }
        setup.stopPolling()
        setup.claudeLoggedIn = true
        setup.refresh()
        spinUntil(timeout: 10) { !self.setup.claudeLoggedIn }
        XCTAssertFalse(setup.claudeLoggedIn, "kontrola přihlášení Claude nedoběhla")
        checksFinished = true
    }

    func tearDown() {
        cloudflare.stop()
        clock.stop()
        finishSetupChecks()
    }
}

@MainActor
private func hookQ(_ json: [String: Any], agent: String) -> HookEvent {
    HookEvent(data: try! JSONSerialization.data(withJSONObject: json), query: ["agent": agent])!
}

// MARK: - Otevřený výřez v rámečku

/// Otevřený výřez tak, jak vypadá pod lištou: černý tvar, obsah a pod ním visící Zářek.
private struct OpenNotchFrame<Content: View>: View {
    let model: NotchModel
    let zarek: ZarekBrain?
    @ViewBuilder var content: Content

    var body: some View {
        let w = model.openSize.width + 2 * NotchModel.openEar, h = model.openSize.height
        let shape = NotchShape(topRadius: NotchModel.openEar, bottomRadius: 28)
        ZStack(alignment: .top) {
            shape.fill(Color.black).shadow(color: .black.opacity(0.5), radius: 14, y: 6)
            content
                .padding(.horizontal, NotchModel.openEar)
                .frame(width: w, height: h, alignment: .top)
                .clipShape(shape)
        }
        .frame(width: w, height: h)
        .overlay(alignment: .topLeading) {
            if let zarek {
                ZarekHanger(brain: zarek, gaze: zarek.gaze, pet: zarek.pet)
                    .frame(width: NotchModel.hangerSize.width, height: NotchModel.hangerSize.height, alignment: .top)
                    .offset(x: NotchModel.hangerInset, y: h - 4)
            }
        }
        .padding(.horizontal, 24).padding(.bottom, 70)
        .background(LinearGradient(colors: [Color(red: 0.32, green: 0.42, blue: 0.58), Color(red: 0.55, green: 0.47, blue: 0.62)],
                                   startPoint: .top, endPoint: .bottom))
        .environment(\.colorScheme, .dark)
    }
}

/// Obsah záložky bez hlavičky (pro složené ukázky s daty, která nejdou podvrhnout přímo do služby).
private struct TabContentFrame<Content: View>: View {
    @ViewBuilder var content: Content
    var body: some View {
        content
            .frame(width: 648, height: 214, alignment: .topLeading)
            .padding(.horizontal, 16).padding(.top, 6).padding(.bottom, 16)
            .background(Color.black)
            .foregroundStyle(.white)
            .environment(\.colorScheme, .dark)
    }
}

// MARK: - Testy

@MainActor
final class WalkthroughRenders: XCTestCase {
    private let l = L10n.shared
    /// Jazyk před testem (nil = setUp se k němu nedostal).
    private var previousLanguage: AppLanguage?
    /// Proměnné prostředí před testem (nil = nebyla nastavená).
    private var previousEnvironment: [String: String?] = [:]
    /// Soubory na polici (dočasná složka testu).
    private var files = FileManager.default.temporaryDirectory

    // Synchronně na hlavním vlákně: v asynchronním tearDown (úloha na hlavní frontě) by čekání na odpověď
    // kontroly přihlášení, která přichází přes DispatchQueue.main, nikdy neskončilo.
    nonisolated override func setUpWithError() throws {
        try MainActor.assumeIsolated { try prepare() }
    }

    nonisolated override func tearDownWithError() throws {
        MainActor.assumeIsolated { cleanUp() }
    }

    private func prepare() throws {
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.prohibited)
        rendered = [:]
        WalkEnv.live = []
        // Nic se nesmí spustit – ani `claude auth status`, na který se ptá průvodce a stránka Limity.
        try ProcessLaunchGuard.shared.arm()
        BlockedNetwork.start()
        // Podprocesy a čtení nastavení agentů: prázdný domov v dočasné složce (po testu se smaže a proměnné se vrátí).
        let fakeHome = try TestEnv.scratch("walk-fakehome", for: self)
        try FileManager.default.createDirectory(at: fakeHome.appendingPathComponent(".claude"), withIntermediateDirectories: true)
        setEnvironment(["HOME": fakeHome.path,
                        "CLAUDE_CONFIG_DIR": fakeHome.appendingPathComponent(".claude").path,
                        "CODEX_HOME": fakeHome.appendingPathComponent(".codex").path])
        files = try TestEnv.scratch("walk-files", for: self)
        RecapStore.shared = RecapStore(persist: false)
        // Výchozí hodnoty jako v aplikaci (jen v paměti), plus zapnuté funkce kvůli obsahu.
        // Mají přednost i před zbytky z dřívějších běhů v doméně xctestu; po testu se všechno vrátí.
        WalkDefaults.apply(walkDefaults())
        // Zapisuje i aplikace sama: jazyk (L10n), poslední projekt (ProjectClock.start), zastávka IDOS (TransitService.init).
        WalkDefaults.remember(["language", "clockLastProject", "idosStop"])
        previousLanguage = l.language
        l.language = .cs
    }

    private func cleanUp() {
        // Prostředí, které test sám neuklidil: kontroly musí doběhnout, než se pojistka vypne.
        for env in WalkEnv.live { env.finishSetupChecks() }
        WalkEnv.live = []
        let blocked = ProcessLaunchGuard.shared.disarm()
        // Vykreslení se smí pokusit spustit jen kontrolu přihlášení Claude – a ta se zablokovala.
        XCTAssertTrue(blocked.allSatisfy { $0 == SetupModel.claudePath }, "Vykreslení zkoušelo spustit: \(blocked)")
        let requests = BlockedNetwork.stop()
        XCTAssertEqual(requests, [], "Vykreslení se zkoušelo připojit k síti")
        XCTAssertFalse(NSApp.windows.contains { $0.isVisible }, "žádné okno se nesmí ukázat")
        XCTAssertFalse(NSApp.isActive, "aplikace se nesmí aktivovat")
        if let previousLanguage { l.language = previousLanguage }
        previousLanguage = nil
        WalkDefaults.restore()
        restoreEnvironment()
    }

    private func setEnvironment(_ values: [String: String]) {
        for (key, value) in values {
            if previousEnvironment.index(forKey: key) == nil {
                previousEnvironment.updateValue(getenv(key).map { String(cString: $0) }, forKey: key)
            }
            setenv(key, value, 1)
        }
    }

    private func restoreEnvironment() {
        for (key, value) in previousEnvironment {
            if let value { setenv(key, value, 1) } else { unsetenv(key) }
        }
        previousEnvironment = [:]
    }

    private func makeEnv() throws -> WalkEnv { try WalkEnv(files: files) }

    // MARK: Nastavení

    private func renderSettings(_ env: WalkEnv, page: SettingsView.Page, dark: Bool, prefix: String) throws {
        env.nav.page = page
        let h = OffscreenHost(env.inject(SettingsView()), size: CGSize(width: 780, height: 560), dark: dark)
        defer { h.close() }
        settle(0.4)
        let mode = dark ? "dark" : "light"
        try h.snap("\(prefix)-\(page.rawValue)-\(mode)")
        assertCanvas(h, requested: CGSize(width: 780, height: 560), "\(prefix)-\(page.rawValue)-\(mode)")
        // Celá délka stránky (obsah posuvné oblasti).
        if let scroll = h.scrollViews.first, let doc = scroll.documentView, doc.bounds.height > scroll.contentView.bounds.height + 4 {
            try stitchScroll(h, scroll: scroll, "\(prefix)-\(page.rawValue)-\(mode)-full")
        }
    }

    /// Průvodce s oddílem „Další funkce“ (česky i anglicky).
    func testSetupWizard() throws {
        for czech in [true, false] {
            if czech { l.language = .cs } else { l.language = .en }
            let env = try makeEnv()
            defer { env.tearDown() }
            let h = OffscreenHost(env.inject(SetupWizardView(onClose: {})), size: CGSize(width: 560, height: 800), dark: false)
            defer { h.close() }
            settle(0.3)
            try h.snap("wizard-\(czech ? "cs" : "en")")
            assertCanvas(h, requested: CGSize(width: 560, height: 800), "wizard-\(czech ? "cs" : "en")")
            env.setup.stopPolling()
        }
        l.language = .cs
        XCTAssertEqual(Set(rendered.keys), ["wizard-cs", "wizard-en"])
    }

    func testSettingsPagesCzech() throws {
        let env = try makeEnv()
        defer { env.tearDown() }
        for page in SettingsView.Page.allCases {
            for dark in [false, true] { try renderSettings(env, page: page, dark: dark, prefix: "settings-cs") }
        }
        for page in SettingsView.Page.allCases {
            for mode in ["light", "dark"] { XCTAssertNotNil(rendered["settings-cs-\(page.rawValue)-\(mode)"], "\(page) \(mode)") }
        }
        // Aspoň jedna stránka je delší než okno a je složená celá.
        XCTAssertTrue(rendered.keys.contains { $0.hasSuffix("-full") }, "žádná stránka se neposouvá")
    }

    func testSettingsPagesEnglish() throws {
        l.language = .en
        let env = try makeEnv()
        defer { env.tearDown() }
        let pages = [SettingsView.Page.limits, .places, .notch, .zarek]
        for page in pages {
            try renderSettings(env, page: page, dark: false, prefix: "settings-en")
        }
        for page in pages { XCTAssertNotNil(rendered["settings-en-\(page.rawValue)-light"], "\(page)") }
    }

    // MARK: Otevřený výřez

    private func renderTab(_ env: WalkEnv, _ tab: NotchModel.Tab, _ name: String, hanger: Bool = true) throws {
        env.model.tab = tab
        env.model.isOpen = true
        let view = env.inject(OpenNotchFrame(model: env.model, zarek: hanger ? env.zarek : nil) {
            ExpandedView()
        })
        try hostRender(view, size: CGSize(width: 704 + 48, height: 268 + 70), dark: true, name)
    }

    func testNotchTabs() throws {
        let env = try makeEnv()
        defer { env.tearDown() }
        for tab in NotchModel.Tab.allCases {
            try renderTab(env, tab, "notch-cs-\(tab.rawValue)", hanger: tab == .home)
        }
        // Agenti: schválení, otázka, plán, změny souborů, vypnuto
        env.addApproval()
        XCTAssertFalse(env.approvals.pending.isEmpty, "schválení se nepřidalo")
        try renderTab(env, .agents, "notch-cs-agents-approval", hanger: false)
        env.approvals = ApprovalCenter()
        env.addQuestion()
        try renderTab(env, .agents, "notch-cs-agents-question", hanger: false)
        env.addPlan()
        try renderTab(env, .agents, "notch-cs-agents-plan", hanger: false)
        env.interactions = InteractionCenter()
        env.fillAgents()
        env.agents.diffID = "s2"
        try renderTab(env, .agents, "notch-cs-agents-changes", hanger: false)
        env.agents.diffID = nil
        // Patička s limity
        env.model.showUsageRow = true
        try renderTab(env, .timer, "notch-cs-timer-usagerow", hanger: false)
        env.model.showUsageRow = false
        // Prázdná police
        env.shelf.clear()
        try renderTab(env, .shelf, "notch-cs-shelf-empty", hanger: false)
        XCTAssertEqual(rendered.count, NotchModel.Tab.allCases.count + 6)
    }

    func testNotchTabsEnglish() throws {
        l.language = .en
        let env = try makeEnv()
        defer { env.tearDown() }
        for tab in [NotchModel.Tab.home, .agents, .timer, .tasks] {
            try renderTab(env, tab, "notch-en-\(tab.rawValue)", hanger: false)
        }
        env.addApproval()
        try renderTab(env, .agents, "notch-en-agents-approval", hanger: false)
        XCTAssertEqual(rendered.count, 5)
    }

    /// Složené ukázky: řádky, které ve skutečné aplikaci plní EventKit / síť (tady nejdou podvrhnout do služby).
    func testNotchTabRowsWithSampleData() throws {
        for lang in [AppLanguage.cs, .en] {
            l.language = lang
            let env = try makeEnv()
            defer { env.tearDown() }
            let code = lang == .cs ? "cs" : "en"
            let store = env.events.store
            let cal = Calendar.current
            let today = cal.startOfDay(for: Date())

            // Úkoly: řádky připomínek ve stejném rozložení jako TasksView
            func reminder(_ title: String, dayOffset: Int, hour: Int?, priority: Int = 0) -> EKReminder {
                let r = EKReminder(eventStore: store)
                r.title = title
                let d = cal.date(byAdding: .day, value: dayOffset, to: today)!
                var c = cal.dateComponents([.year, .month, .day], from: d)
                c.hour = hour; if hour != nil { c.minute = 30 }
                r.dueDateComponents = c
                r.priority = priority
                return r
            }
            let rows = VStack(spacing: 6) {
                QuickAddField()
                VStack(alignment: .leading, spacing: 2) {
                    ReminderRow(reminder: reminder("Zaplatit fakturu za hosting", dayOffset: -2, hour: nil, priority: 1))
                    ReminderRow(reminder: reminder("Zavolat do servisu kvůli kolu a domluvit termín výměny brzdových destiček", dayOffset: 0, hour: 14))
                    ReminderRow(reminder: reminder("Objednat toner", dayOffset: 0, hour: nil))
                    ReminderRow(reminder: reminder("Projít PR #162", dayOffset: 1, hour: 9))
                    ReminderRow(reminder: reminder("Daňové přiznání – podklady pro účetní", dayOffset: 9, hour: nil))
                }
                Spacer(minLength: 0)
            }
            try hostRender(env.inject(TabContentFrame { rows }), size: CGSize(width: 680, height: 236), "notch-\(code)-tasks-rows")

            // Dnešek: řádky událostí v šířce agendy (315 bodů)
            func event(_ title: String, start: Int, end: Int, link: String? = nil, allDay: Bool = false) -> EKEvent {
                let e = EKEvent(eventStore: store)
                e.title = title
                e.startDate = today.addingTimeInterval(Double(start) * 60)
                e.endDate = today.addingTimeInterval(Double(end) * 60)
                e.isAllDay = allDay
                e.location = link
                return e
            }
            let now = today.addingTimeInterval(10 * 3600 + 15 * 60)
            let agenda = VStack(alignment: .leading, spacing: 6) {
                EventRow(event: event("Výročí svatby", start: 0, end: 1440, allDay: true), now: now)
                EventRow(event: event("Standup týmu", start: 600, end: 630, link: "https://meet.google.com/abc-defg-hij"), now: now)
                EventRow(event: event("Oběd s klientem z Jiného úhlu ohledně nového rezervačního systému", start: 720, end: 810), now: now)
                EventRow(event: event("Review designu", start: 900, end: 960, link: "https://us02web.zoom.us/j/123456789"), now: now)
            }
            .frame(width: 315, alignment: .topLeading)
            try hostRender(env.inject(TabContentFrame { HStack(alignment: .top, spacing: 16) {
                NowPlayingView().frame(width: 300)
                Divider().overlay(Color.white.opacity(0.15))
                agenda
            } }), size: CGSize(width: 680, height: 236), "notch-\(code)-home-events")

            // MHD: odjezdy ve stejné mřížce jako TransitView
            let base = Date()
            let deps: [TransitService.Departure] = [
                .init(line: "B", routeType: 1, headsign: "Zličín", time: base.addingTimeInterval(60), delayMinutes: 0, platform: "1", isNight: false),
                .init(line: "22", routeType: 0, headsign: "Nádraží Hostivař", time: base.addingTimeInterval(4 * 60), delayMinutes: 2, platform: "A", isNight: false),
                .init(line: "818", routeType: 3, headsign: "Praha, Černý Most přes Brandýs nad Labem-Stará Boleslav", time: base.addingTimeInterval(9 * 60), delayMinutes: nil, platform: nil, isNight: false, realTime: false),
                .init(line: "S1", routeType: 2, headsign: "Kolín", time: base.addingTimeInterval(16 * 60), delayMinutes: 5, platform: "3", isNight: false),
                .init(line: "250", routeType: 3, headsign: "Sídliště Čimice", time: base.addingTimeInterval(23 * 60), delayMinutes: nil, platform: "D", isNight: false, cancelled: true),
                .init(line: "A", routeType: 1, headsign: "Depo Hostivař", time: base.addingTimeInterval(75 * 60), delayMinutes: nil, platform: "2", isNight: false),
                .init(line: "95", routeType: 0, headsign: "Ústřední dílny DP", time: base.addingTimeInterval(26 * 3600), delayMinutes: nil, platform: nil, isNight: true),
            ]
            let board = VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Image(systemName: "tram.fill").foregroundStyle(.red)
                    Text("Anděl").font(.headline)
                    Spacer()
                }
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 14), GridItem(.flexible())], spacing: 5) {
                    ForEach(deps) { DepartureRow(d: $0, now: base) }
                }
                Spacer(minLength: 0)
            }
            try hostRender(env.inject(TabContentFrame { board }), size: CGSize(width: 680, height: 236), "notch-\(code)-transit-board")

            // Schránka: řádky jako v ClipboardView
            let clips: [Clip] = [
                Clip(kind: .text, text: "Dobrý den, posílám v příloze fakturu za listopad. S pozdravem Jan", appBundleID: "com.apple.mail", date: Date().addingTimeInterval(-90)),
                Clip(kind: .link, text: "https://github.com/x/zarez/pull/162", appBundleID: "com.apple.Safari", date: Date().addingTimeInterval(-600)),
                Clip(kind: .file, filePaths: ["/Users/demo/Desktop/Faktura-2026-12-08.pdf", "/Users/demo/Desktop/foto.jpg"], appBundleID: "com.apple.finder", date: Date().addingTimeInterval(-3600)),
                Clip(kind: .text, text: "swift test --filter WalkthroughRenders\nopen render/walk", appBundleID: "com.apple.Terminal", date: Date().addingTimeInterval(-7200), pinned: true),
                Clip(kind: .image, imageFile: nil, appBundleID: nil, date: Date().addingTimeInterval(-86_400 * 2)),
                Clip(kind: .text, text: "IBAN CZ65 0800 0000 1920 0014 5399", appBundleID: nil, date: Date().addingTimeInterval(-86_400 * 9)),
            ]
            let list = VStack(spacing: 6) {
                ClipboardView()
                    .frame(height: 26, alignment: .top).clipped()
                LazyVStack(spacing: 1) {
                    ForEach(clips) { c in ClipRow(clip: c, selected: c.kind == .link) { _ in } }
                }
                Spacer(minLength: 0)
            }
            try hostRender(env.inject(TabContentFrame { list }), size: CGSize(width: 680, height: 236), "notch-\(code)-clipboard-rows")
        }
        XCTAssertEqual(rendered.count, 8)
    }

    // MARK: Zavřený výřez

    private func pill(_ env: WalkEnv) -> some View {
        env.inject(NotchRootView())
            .frame(width: 560, height: env.model.notchSize.height + 6, alignment: .top)
    }

    func testCollapsedStates() throws {
        for (lang, code) in [(AppLanguage.cs, "cs"), (.en, "en")] {
            l.language = lang
            for height in [CGFloat(32), 24] {
                let env = try makeEnv()
                defer { env.tearDown() }
                env.model.notchSize = CGSize(width: 190, height: height)
                env.model.isOpen = false
                var rows: [(String, AnyView)] = []
                func add(_ label: String, _ live: NotchModel.Live, notice: Notice? = nil) {
                    if let notice { env.model.show(notice: notice) }
                    env.model.live = live
                    // Snímek jednoho stavu do obrázku (stavy se mění na modelu, proto hned).
                    let h = OffscreenHost(pill(env).background(Color(white: 0.85)), size: CGSize(width: 560, height: height + 6), dark: true)
                    defer { h.close() }
                    guard let rep = h.host.bitmapImageRepForCachingDisplay(in: h.host.bounds) else {
                        return XCTFail("\(code) h\(Int(height)) \(label): snímek se nevytvořil")
                    }
                    h.host.cacheDisplay(in: h.host.bounds, to: rep)
                    // Výřez je na šedém pozadí vidět (není prázdný) a snímek má velikost proužku.
                    XCTAssertGreaterThanOrEqual(distinctColors(rep), 3, "\(code) h\(Int(height)) \(label): prázdný snímek")
                    XCTAssertEqual(rep.size.height, height + 6, accuracy: 0.5, label)
                    let img = NSImage(size: h.host.bounds.size)
                    img.addRepresentation(rep)
                    rows.append((label, AnyView(Image(nsImage: img).resizable().frame(width: 560, height: height + 6))))
                }
                add("none", .none)
                add("media", .media)
                add("timer", .timer)
                add("meeting (bez události)", .meeting)
                add("agent + Zářek", .agent)
                WalkDefaults.apply(["zarekEnabled": false])
                add("agent bez Zářka", .agent)
                WalkDefaults.apply(["zarekEnabled": true])
                add("mascot", .mascot)
                add("mic + camera", .mic)
                add("clock", .clock)
                add("notice charging", .notice, notice: .charging(percent: 82))
                add("notice low battery", .notice, notice: .lowBattery(percent: 9))
                add("notice AirPods", .notice, notice: .device(name: "AirPods Pro", symbol: "airpodspro",
                                                               batteries: [.init(label: "L", percent: 85), .init(label: "R", percent: 80), .init(label: "C", percent: 15)]))
                add("notice download", .notice, notice: .download(names: ["faktura.pdf", "foto.jpg"], path: files.appendingPathComponent("Faktura-2026-12-08.pdf").path))
                add("notice mic muted", .notice, notice: .mic(muted: true))
                add("notice mic on", .notice, notice: .mic(muted: false))
                add("notice power", .notice, notice: .power(price: lang == .cs ? "1,05 Kč" : "CZK 1.05"))
                add("notice parcel", .notice, notice: .parcel(name: "boty", state: ParcelTracker.short(.ready, l: l)))
                add("notice parcel delivered", .notice, notice: .parcel(name: "boty", state: ParcelTracker.short(.delivered, l: l)))
                let sheet = VStack(alignment: .leading, spacing: 4) {
                    ForEach(Array(rows.enumerated()), id: \.offset) { _, r in
                        HStack(spacing: 10) {
                            Text(r.0).font(.system(size: 10, design: .monospaced)).foregroundStyle(.black).frame(width: 150, alignment: .trailing)
                            r.1
                        }
                    }
                }
                .padding(10).background(Color(white: 0.85))
                try hostRender(sheet, size: CGSize(width: 740, height: CGFloat(rows.count) * (height + 10) + 20), dark: false,
                               "collapsed-\(code)-h\(Int(height))")
            }
        }
        XCTAssertEqual(Set(rendered.keys), ["collapsed-cs-h32", "collapsed-cs-h24", "collapsed-en-h32", "collapsed-en-h24"])
    }

    // MARK: Paleta

    func testPalette() throws {
        for (lang, code) in [(AppLanguage.cs, "cs"), (.en, "en")] {
            l.language = lang
            let env = try makeEnv()
            defer { env.tearDown() }
            let queries = lang == .cs
                ? [("empty", ""), ("currency", "250 eur"), ("power", "elektřina"), ("time", "čas zarez"),
                   ("parcel", "Z 123 4567 890 nové boty"), ("quickadd", "zubař zítra v 10 @Osobní !")]
                : [("empty", ""), ("currency", "250 eur"), ("power", "electricity"), ("quickadd", "dentist tomorrow at 10")]
            for (name, q) in queries {
                env.palette.query = q
                env.palette.selection = 0
                let view = env.inject(PaletteView())
                    .padding(30)
                    .background(LinearGradient(colors: [Color(red: 0.32, green: 0.42, blue: 0.58), Color(red: 0.55, green: 0.47, blue: 0.62)],
                                               startPoint: .top, endPoint: .bottom))
                for dark in lang == .cs && name == "empty" ? [false, true] : [false] {
                    try hostRender(view, size: CGSize(width: 660, height: 460), dark: dark, "palette-\(code)-\(name)-\(dark ? "dark" : "light")")
                }
            }
        }
        XCTAssertEqual(rendered.count, 7 + 4)
    }

    /// Kontrola: jsou svislé „zoubky“ na koncích NotchButton skutečné, nebo artefakt cacheDisplay?
    func testZButtonArtifactCheck() throws {
        let sample = HStack(spacing: 8) {
            Button("Zamítnout") {}.buttonStyle(NotchButton(color: Theme.danger))
            Button("Vždy povolit") {}.buttonStyle(NotchButton(color: .white))
            Button("Povolit") {}.buttonStyle(NotchButton(color: Theme.success, prominent: true))
        }
        .padding(12).background(Color.black).environment(\.colorScheme, .dark)
        let r = ImageRenderer(content: sample)
        r.scale = 4
        let img = try XCTUnwrap(r.nsImage)
        let tiff = try XCTUnwrap(img.tiffRepresentation)
        let rep = try XCTUnwrap(NSBitmapImageRep(data: tiff))
        // ImageRenderer kreslí ve čtyřnásobném rozlišení.
        XCTAssertEqual(Double(rep.pixelsWide), Double(img.size.width * 4), accuracy: 1)
        XCTAssertEqual(Double(rep.pixelsHigh), Double(img.size.height * 4), accuracy: 1)
        try writePNG(rep, "zz-buttons-imagerenderer")
        try hostRender(sample, size: CGSize(width: 320, height: 52), dark: true, "zz-buttons-host")
        XCTAssertEqual(Set(rendered.keys), ["zz-buttons-imagerenderer", "zz-buttons-host"])
    }
}

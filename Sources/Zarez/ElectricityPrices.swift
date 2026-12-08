import Foundation

/// Spotové ceny elektřiny z denního trhu OTE: kdy je dnes (a zítra) proud nejlevnější – na pračku, myčku, nabíjení.
///
/// OTE zveřejňuje ceny po čtvrthodinách v EUR/MWh, zítřek kolem 13:00. Zářez je přepočítá dnešním kurzem ČNB
/// na Kč/kWh. Je to čistá cena silové elektřiny – bez distribuce, poplatků a DPH (hodí se hlavně ke spotovému tarifu).
/// Stahuje se jen se zapnutou volbou: dnešek jednou, zítřek po zveřejnění.
@MainActor
final class ElectricityPrices: ObservableObject {
    struct Slot: Codable, Equatable {
        let start: Date
        /// EUR/MWh
        let price: Double
    }

    struct Day: Codable, Equatable {
        /// „2026-12-08“ (pražský čas)
        let date: String
        let minutes: Int
        let slots: [Slot]
    }

    /// Souvislý blok s nejnižší průměrnou cenou.
    struct Window: Equatable {
        let start: Date
        let end: Date
        /// EUR/MWh
        let average: Double
        /// Délka bloku v celých hodinách (podle samotného okna, ne podle nastavení).
        var hours: Int { max(1, Int((end.timeIntervalSince(start) / 3600).rounded())) }
    }

    enum State: Equatable { case idle, loading, failed }

    @Published private(set) var days: [String: Day] = [:]
    @Published private(set) var state: State = .idle
    /// Kurz EUR v Kč (nastaví AppDelegate z kurzů ČNB); bez něj se ukazuje €/MWh.
    var eurRate: () -> Double? = { nil }
    var onCheapStarts: (Window) -> Void = { _ in }
    /// Načtení jednoho dne (testy si ho nahradí).
    var fetch: (String, @escaping (Data?) -> Void) -> Void = ElectricityPrices.download

    private var timer: Timer?
    private var remindTimer: Timer?
    private let cacheURL: URL?
    private var lastAttempt: [String: Date] = [:]

    nonisolated static var enabled: Bool { UserDefaults.standard.bool(forKey: "powerEnabled") }
    nonisolated static var blockHours: Int { min(6, max(1, UserDefaults.standard.integer(forKey: "powerHours"))) }
    nonisolated static var remind: Bool { UserDefaults.standard.bool(forKey: "powerRemind") }

    init(persist: Bool = true) {
        cacheURL = persist
            ? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
                .appendingPathComponent("Zarez", isDirectory: true).appendingPathComponent("ote.json")
            : nil
        if let cacheURL, let data = try? Data(contentsOf: cacheURL) {
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            days = (try? decoder.decode([String: Day].self, from: data)) ?? [:]
        }
    }

    /// Vypnuto v nastavení: stahování, které ještě doběhne, už nenaplánuje připomínku.
    private var stopped = false

    func start() {
        guard timer == nil else { return }
        stopped = false
        tick()
        timer = Timer.scheduledTimer(withTimeInterval: 15 * 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        timer?.tolerance = 60
    }

    func stop() {
        stopped = true
        timer?.invalidate()
        timer = nil
        remindTimer?.invalidate()
        remindTimer = nil
    }

    /// Stáhnout, co chybí (dnešek; zítřek po 13:00), uklidit staré dny a naplánovat připomínku.
    func tick(now: Date = Date()) {
        let today = ExchangeRates.day(now)
        let tomorrow = ExchangeRates.day(now.addingTimeInterval(24 * 3600))
        days = days.filter { $0.key >= ExchangeRates.day(now.addingTimeInterval(-24 * 3600)) }
        ensure(today, now: now)
        if Self.pragueHour(now) >= 13 { ensure(tomorrow, now: now) }
        scheduleReminder(now: now)
    }

    /// Den chybí → stáhnout (nejvýš jednou za 20 minut, ať OTE nezatěžujeme, když zítřek ještě není).
    func ensure(_ day: String, now: Date = Date()) {
        guard days[day] == nil, state != .loading else { return }
        if let last = lastAttempt[day], now.timeIntervalSince(last) < 20 * 60 { return }
        lastAttempt[day] = now
        state = .loading
        fetch(day) { [weak self] data in
            DispatchQueue.main.async {
                guard let self else { return }
                if let data, let parsed = try? Self.parse(data, day: day) {
                    self.days[day] = parsed
                    self.state = .idle
                    self.save()
                    self.scheduleReminder(now: Date())
                } else {
                    // Zítřek ještě nemusí být zveřejněný – to není chyba.
                    self.state = day == ExchangeRates.day(now) ? .failed : .idle
                }
            }
        }
    }

    // MARK: - Výpočty

    var allSlots: [Slot] { days.values.sorted { $0.date < $1.date }.flatMap(\.slots) }

    func slotLength(at date: Date) -> TimeInterval {
        TimeInterval((days[ExchangeRates.day(date)]?.minutes ?? 15) * 60)
    }

    /// Cena právě teď (EUR/MWh).
    func current(now: Date = Date()) -> Double? {
        allSlots.last { $0.start <= now && now < $0.start.addingTimeInterval(slotLength(at: $0.start)) }?.price
    }

    /// Nejlevnější blok dané délky, který ještě neskončil (začít může i právě probíhající čtvrthodina).
    func cheapest(hours: Int = ElectricityPrices.blockHours, now: Date = Date(), day: String? = nil) -> Window? {
        var slots = allSlots
        if let day { slots = days[day]?.slots ?? [] }
        return Self.cheapest(slots, hours: hours, now: now, slotLength: slotLength(at: slots.first?.start ?? now))
    }

    static func cheapest(_ slots: [Slot], hours: Int, now: Date, slotLength: TimeInterval) -> Window? {
        let count = max(1, Int((Double(hours) * 3600 / slotLength).rounded()))
        let usable = slots.filter { $0.start.addingTimeInterval(slotLength) > now }
        guard usable.count >= count else { return nil }
        var best: Window?
        for i in 0...(usable.count - count) {
            let block = usable[i..<(i + count)]
            // Jen souvislé bloky (mezi dny nesmí chybět data).
            guard block.last!.start.timeIntervalSince(block.first!.start) <= Double(count - 1) * slotLength + 1 else { continue }
            let average = block.map(\.price).reduce(0, +) / Double(count)
            if best == nil || average < best!.average - 1e-9 {
                best = Window(start: block.first!.start, end: block.last!.start.addingTimeInterval(slotLength), average: average)
            }
        }
        return best
    }

    // MARK: - Připomínka

    private func scheduleReminder(now: Date) {
        remindTimer?.invalidate()
        remindTimer = nil
        guard !stopped, Self.remind, let w = cheapest(now: now), w.start > now else { return }
        let key = w.start.timeIntervalSince1970
        guard UserDefaults.standard.double(forKey: "powerRemindedAt") != key else { return }
        remindTimer = Timer.scheduledTimer(withTimeInterval: w.start.timeIntervalSince(now), repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, Self.enabled, Self.remind, Self.isFresh(w, now: Date()) else { return }
                UserDefaults.standard.set(key, forKey: "powerRemindedAt")
                self.onCheapStarts(w)
            }
        }
        remindTimer?.tolerance = 30
    }

    /// Připomínka má smysl jen na začátku bloku: po probuzení Macu se časovač ozve i za blok, který dávno skončil.
    static func isFresh(_ w: Window, now: Date) -> Bool {
        now < w.end && now.timeIntervalSince(w.start) < 10 * 60
    }

    // MARK: - OTE

    static func url(for day: String) -> URL {
        URL(string: "https://www.ote-cr.cz/cs/kratkodobe-trhy/elektrina/denni-trh/@@chart-data?report_date=\(day)")!
    }

    nonisolated static func download(_ day: String, _ done: @escaping (Data?) -> Void) {
        var request = URLRequest(url: URL(string: "https://www.ote-cr.cz/cs/kratkodobe-trhy/elektrina/denni-trh/@@chart-data?report_date=\(day)")!,
                                 cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        request.setValue("Zarez/\(UpdateChecker.currentVersion)", forHTTPHeaderField: "User-Agent")
        URLSession.shared.dataTask(with: request) { data, response, _ in
            done(((response as? HTTPURLResponse)?.statusCode ?? 0) == 200 ? data : nil)
        }.resume()
    }

    /// {"data":{"dataLine":[{"title":"15min cena (EUR/MWh)","point":[{"x":"1","y":246.15},…]},…]}}
    static func parse(_ data: Data, day: String) throws -> Day {
        struct Point: Decodable {
            let x: String
            let y: Double?
        }
        struct Line: Decodable {
            let title: String?
            let point: [Point]?
        }
        struct Root: Decodable {
            struct D: Decodable { let dataLine: [Line] }
            let data: D
        }
        let lines = try JSONDecoder().decode(Root.self, from: data).data.dataLine
        func price(_ l: Line) -> Bool { (l.title ?? "").lowercased().contains("eur/mwh") }
        let line = lines.first { price($0) && ($0.title ?? "").contains("15") }
            ?? lines.first { price($0) && !($0.title ?? "").lowercased().contains("množ") }
        guard let points = line?.point, points.count >= 20, let midnight = startOfDay(day) else {
            throw CocoaError(.coderValueNotFound)
        }
        let minutes = points.count > 30 ? 15 : 60
        let slots: [Slot] = points.compactMap { p in
            guard let i = Int(p.x), i >= 1, let y = p.y else { return nil }
            return Slot(start: midnight.addingTimeInterval(Double((i - 1) * minutes * 60)), price: y)
        }
        guard slots.count >= 20 else { throw CocoaError(.coderValueNotFound) }
        return Day(date: day, minutes: minutes, slots: slots)
    }

    static var prague: TimeZone { TimeZone(identifier: "Europe/Prague")! }

    static func startOfDay(_ day: String) -> Date? {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        f.timeZone = prague
        f.locale = Locale(identifier: "en_US_POSIX")
        return f.date(from: day)
    }

    static func pragueHour(_ date: Date) -> Int {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = prague
        return c.component(.hour, from: date)
    }

    private func save() {
        guard let cacheURL else { return }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        guard let data = try? encoder.encode(days) else { return }
        try? FileManager.default.createDirectory(at: cacheURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: cacheURL, options: .atomic)
    }

    // MARK: - Text

    /// EUR/MWh → Kč/kWh (s kurzem), jinak zůstane €/MWh.
    static func text(_ eurPerMWh: Double, rate: Double?, locale: Locale, unit: Bool = true) -> String {
        let f = NumberFormatter()
        f.locale = locale
        f.numberStyle = .decimal
        if let rate {
            f.minimumFractionDigits = 2
            f.maximumFractionDigits = 2
            let value = f.string(from: NSNumber(value: eurPerMWh * rate / 1000)) ?? ""
            let czech = locale.identifier.hasPrefix("cs")
            return unit ? (czech ? "\(value) Kč/kWh" : "CZK \(value)/kWh") : (czech ? "\(value) Kč" : "CZK \(value)")
        }
        f.maximumFractionDigits = 0
        let value = f.string(from: NSNumber(value: eurPerMWh)) ?? ""
        return unit ? "\(value) €/MWh" : "\(value) €"
    }

    /// Čas vždy ve 24hodinovém tvaru („21:45“): v angličtině by 12hodinový bez AM/PM z 21:45 udělal „09:45“.
    static func time(_ date: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "HH:mm"
        return f.string(from: date)
    }

    /// „13:00–15:00“, případně „zítra 02:00–04:00“.
    static func span(_ w: Window, now: Date, l: L10n) -> String {
        var text = "\(time(w.start))–\(time(w.end))"
        if ExchangeRates.day(w.start) != ExchangeRates.day(now) { text = "\(l.t("occ.tomorrow")) \(text)" }
        return text
    }
}

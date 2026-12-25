import Foundation

// Převod měn v paletě ⌥⌘K podle kurzů ČNB („250 eur“, „€250“, „1000 kč na usd“).
// Stahuje se jen veřejný kurzovní lístek z api.cnb.cz, a jen když v paletě napíšeš částku s měnou.
// Co do palety píšeš, se nikam neposílá.

/// Co uživatel v paletě napsal: částka, z jaké měny a do kterých.
struct CurrencyQuery: Equatable {
    let amount: Double
    let from: String
    /// Prázdné = výchozí cíl (cizí měna → Kč, koruny → EUR a USD).
    let to: [String]

    var targets: [String] {
        if !to.isEmpty { return to }
        return from == "CZK" ? ["EUR", "USD"] : ["CZK"]
    }

    /// Názvy a značky měn (bez diakritiky, malými písmeny) → kód ISO.
    static let aliases: [String: String] = {
        var map: [String: String] = [:]
        let names: [String: [String]] = [
            "CZK": ["czk", "kc", "korun", "koruna", "koruny", "korunach"],
            "EUR": ["eur", "euro", "eura", "eurech", "euros", "€"],
            "USD": ["usd", "dolar", "dolary", "dolaru", "dolarech", "dollar", "dollars", "$", "us$"],
            "GBP": ["gbp", "libra", "libry", "liber", "pound", "pounds", "£"],
            "CHF": ["chf", "frank", "franky", "franku", "francs"],
            "PLN": ["pln", "zloty", "zlotych", "zł", "zl"],
            "HUF": ["huf", "forint", "forinty", "forintu"],
            "JPY": ["jpy", "jen", "jenu", "yen", "¥"],
        ]
        for (code, list) in names { for n in list { map[n] = code } }
        return map
    }()

    /// Kód měny ze slova: známé jméno nebo značka, jinak tři písmena (kód ISO, ověří se až proti kurzovnímu lístku).
    static func currency(_ word: String) -> String? {
        let w = QuickAddParser.fold(word).trimmingCharacters(in: CharacterSet(charactersIn: ".,"))
        if let code = aliases[w] { return code }
        if w.count == 3, w.unicodeScalars.allSatisfy({ ("a"..."z").contains($0) }) { return w.uppercased() }
        return nil
    }

    /// „1 000“, „1 000,50“, „12,5“, „1.500“ (tisíce) → číslo.
    static func number(_ raw: String) -> Double? {
        var s = raw.replacingOccurrences(of: "\u{00A0}", with: "").replacingOccurrences(of: " ", with: "")
        guard !s.isEmpty, s.allSatisfy({ $0.isNumber || $0 == "," || $0 == "." }), s.first!.isNumber else { return nil }
        let separators = s.filter { $0 == "," || $0 == "." }
        if separators.isEmpty { return Double(s) }
        if Set(separators).count == 2 {
            // „1.234,56“ nebo „1,234.56“: poslední oddělovač je desetinný, ostatní tisíce.
            let decimal = s.last { $0 == "," || $0 == "." }!
            s = s.filter { $0 != (decimal == "," ? "." : ",") }.replacingOccurrences(of: String(decimal), with: ".")
            return Double(s)
        }
        let sep = separators.first!
        let parts = s.split(separator: sep, omittingEmptySubsequences: false)
        // Jeden druh oddělovače: skupiny po třech číslicích jsou tisíce („1.500“, „1,500,000“), jinak desetinná část.
        if parts.count > 2 || (parts.count == 2 && parts[1].count == 3) {
            guard parts.dropFirst().allSatisfy({ $0.count == 3 }) else { return nil }
            return Double(parts.joined())
        }
        return Double(s.replacingOccurrences(of: String(sep), with: "."))
    }

    private static let target = try! NSRegularExpression(
        pattern: #"^(.+?)\s+(?:v|ve|na|do|to|in|into|->|=|→)\s+([^\d\s]+)$"#)
    private static let main = try! NSRegularExpression(
        pattern: #"^(?:([^\d\s.,]+)\s*)?(\d(?:[\d.,]|[ \x{00A0}](?=\d))*)(k(?=\s|$))?\s*([^\d\s]+)?$"#)

    /// Rozpozná celý dotaz, např. „250 eur“, „250eur“, „€250“, „eur 250“, „2k usd“, „1 000 kč na eur“, „100 usd to gbp“.
    static func parse(_ text: String) -> CurrencyQuery? {
        var s = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !s.isEmpty, s.count <= 60, s.contains(where: \.isNumber) else { return nil }
        func group(_ m: NSTextCheckingResult, _ i: Int, in str: String) -> String? {
            Range(m.range(at: i), in: str).map { String(str[$0]) }
        }
        // Cílová měna na konci: „… na eur“, „… to usd“.
        var targets: [String] = []
        if let m = target.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)),
           let word = group(m, 2, in: s), let code = currency(word), let rest = group(m, 1, in: s) {
            targets = [code]
            s = rest
        }
        guard let m = main.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)),
              let digits = group(m, 2, in: s), var amount = number(digits) else { return nil }
        if group(m, 3, in: s) != nil { amount *= 1000 }
        let before = group(m, 1, in: s), after = group(m, 4, in: s)
        // Měna buď před číslem, nebo za ním – ne obojí a ne žádná.
        guard (before == nil) != (after == nil), let code = currency(before ?? after!) else { return nil }
        guard amount > 0, amount < 1e12, !targets.contains(code) else { return nil }
        return CurrencyQuery(amount: amount, from: code, to: targets)
    }
}

@MainActor
final class ExchangeRates: ObservableObject {
    /// Kurz jedné měny: `rate` korun za `amount` jednotek (HUF a JPY jsou za 100).
    struct Rate: Codable, Equatable {
        let code: String
        let amount: Double
        let rate: Double
        var perUnit: Double { rate / amount }
    }

    struct Sheet: Codable, Equatable {
        /// Den, pro který kurzy platí („2026-12-07“).
        let validFor: String
        let fetched: Date
        let rates: [String: Rate]
    }

    struct Conversion: Equatable {
        let from: String
        let to: String
        let amount: Double
        let result: Double
        /// Kurz cizí měny, která se převádí (pro popisek): 1 EUR = 24,315 Kč.
        let shown: Rate
    }

    enum State: Equatable { case idle, loading, failed }

    @Published private(set) var sheet: Sheet?
    @Published private(set) var state: State = .idle

    nonisolated static let endpoint = URL(string: "https://api.cnb.cz/cnbapi/exrates/daily?lang=EN")!
    private let cacheURL: URL?
    /// Načtení lístku (testy si ho nahradí).
    var fetch: (@escaping (Data?) -> Void) -> Void = ExchangeRates.download

    init(persist: Bool = true) {
        cacheURL = persist
            ? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
                .appendingPathComponent("Zarez", isDirectory: true).appendingPathComponent("cnb.json")
            : nil
        if let cacheURL, let data = try? Data(contentsOf: cacheURL) {
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            sheet = try? decoder.decode(Sheet.self, from: data)
        }
    }

    /// Lístek chybí, nebo je z jiného dne a naposledy se stahoval před víc než hodinou (ČNB vyhlašuje ve 14:30).
    func needsRefresh(now: Date = Date()) -> Bool {
        guard let sheet else { return true }
        return sheet.validFor != Self.day(now) && now.timeIntervalSince(sheet.fetched) > 3600
    }

    func ensureFresh(now: Date = Date()) {
        guard state != .loading, needsRefresh(now: now) else { return }
        state = .loading
        fetch { [weak self] data in
            DispatchQueue.main.async {
                guard let self else { return }
                if let data, let rates = try? Self.parse(data) {
                    self.sheet = Sheet(validFor: rates.validFor, fetched: now, rates: rates.rates)
                    self.state = .idle
                    self.save()
                } else {
                    self.state = .failed
                }
            }
        }
    }

    /// Zná měnu (z běžných jmen, nebo už z kurzovního lístku)? Jen pak má smysl lístek stahovat.
    func knows(_ code: String) -> Bool {
        code == "CZK" || CurrencyQuery.aliases.values.contains(code) || sheet?.rates[code] != nil
    }

    /// Převody podle dotazu; měna, kterou ČNB nevyhlašuje, nic nevrátí.
    func convert(_ q: CurrencyQuery) -> [Conversion] {
        guard let sheet else { return [] }
        return Self.convert(q, rates: sheet.rates)
    }

    static func convert(_ q: CurrencyQuery, rates: [String: Rate]) -> [Conversion] {
        func rate(_ code: String) -> Rate? { code == "CZK" ? Rate(code: "CZK", amount: 1, rate: 1) : rates[code] }
        guard let from = rate(q.from) else { return [] }
        return q.targets.compactMap { target in
            guard let to = rate(target) else { return nil }
            let shown = q.from == "CZK" ? to : from
            return Conversion(from: q.from, to: target, amount: q.amount,
                              result: q.amount * from.perUnit / to.perUnit, shown: shown)
        }
    }

    // MARK: - ČNB

    struct Parsed: Equatable {
        let validFor: String
        let rates: [String: Rate]
    }

    /// {"rates":[{"validFor":"2026-12-07","amount":1,"currencyCode":"EUR","rate":24.315}, …]}
    static func parse(_ data: Data) throws -> Parsed {
        struct Row: Decodable { let validFor: String; let amount: Double; let currencyCode: String; let rate: Double }
        struct Root: Decodable { let rates: [Row] }
        let rows = try JSONDecoder().decode(Root.self, from: data).rates
        guard let first = rows.first else { throw CocoaError(.coderValueNotFound) }
        var map: [String: Rate] = [:]
        for r in rows where r.amount > 0 && r.rate > 0 {
            map[r.currencyCode.uppercased()] = Rate(code: r.currencyCode.uppercased(), amount: r.amount, rate: r.rate)
        }
        return Parsed(validFor: first.validFor, rates: map)
    }

    nonisolated static func download(_ done: @escaping (Data?) -> Void) {
        var request = URLRequest(url: endpoint, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 12)
        request.setValue("Zarez/\(UpdateChecker.currentVersion)", forHTTPHeaderField: "User-Agent")
        URLSession.shared.dataTask(with: request) { data, response, _ in
            let ok = ((response as? HTTPURLResponse)?.statusCode ?? 0) == 200
            done(ok ? data : nil)
        }.resume()
    }

    static func day(_ date: Date) -> String {
        let c = Calendar(identifier: .gregorian).dateComponents(in: TimeZone(identifier: "Europe/Prague")!, from: date)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }

    private func save() {
        guard let cacheURL, let sheet else { return }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        guard let data = try? encoder.encode(sheet) else { return }
        try? FileManager.default.createDirectory(at: cacheURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: cacheURL, options: .atomic)
    }

    // MARK: - Text

    /// „6 125,50 Kč“ / „250,00 €“ podle jazyka aplikace.
    static func format(_ value: Double, code: String, locale: Locale) -> String {
        let f = NumberFormatter()
        f.numberStyle = .currency
        f.locale = locale
        f.currencyCode = code
        if code == "CZK" { f.currencySymbol = locale.identifier.hasPrefix("cs") ? "Kč" : "CZK" }
        f.minimumFractionDigits = 2
        f.maximumFractionDigits = value < 1 ? 4 : 2
        return f.string(from: NSNumber(value: value)) ?? String(format: "%.2f %@", value, code)
    }

    /// Číslo do schránky: bez mezer a měny, s desetinnou čárkou (česky) nebo tečkou.
    static func plain(_ value: Double, locale: Locale) -> String {
        let f = NumberFormatter()
        f.numberStyle = .decimal
        f.locale = locale
        f.usesGroupingSeparator = false
        f.minimumFractionDigits = 2
        f.maximumFractionDigits = value < 1 ? 4 : 2
        return f.string(from: NSNumber(value: value)) ?? String(value)
    }

    /// „7. 12.“ / „Dec 7“ z „2026-12-07“.
    static func shortDay(_ validFor: String, locale: Locale) -> String {
        let p = DateFormatter()
        p.dateFormat = "yyyy-MM-dd"
        let prague = TimeZone(identifier: "Europe/Prague")!
        p.timeZone = prague
        guard let date = p.date(from: validFor) else { return validFor }
        // Pražská půlnoc vypsaná v pražském čase, jinak by Mac západně od Prahy ukázal předchozí den.
        return date.formatted(Date.FormatStyle(timeZone: prague).day().month(.defaultDigits).locale(locale))
    }
}

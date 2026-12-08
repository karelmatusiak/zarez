import Foundation
import SwiftUI

/// Počasí (Open-Meteo, bez klíče) a výstrahy ČHMÚ (CAP z opendata.chmi.cz, bez klíče).
final class WeatherService: ObservableObject {
    struct Place: Codable, Equatable, Identifiable {
        var id: String { "\(name)|\(lat)|\(lon)" }
        let name: String
        let admin1: String?
        let admin2: String?
        let lat: Double
        let lon: Double
        var subtitle: String { [admin2, admin1].compactMap { $0 }.filter { $0 != name }.joined(separator: ", ") }
        static let prague = Place(name: "Praha", admin1: "Praha", admin2: nil, lat: 50.08804, lon: 14.42076)
    }

    struct Warning: Identifiable, Equatable {
        let id = UUID()
        let event: String
        let level: Int            // 2 žlutá, 3 oranžová, 4 červená
        let onset: Date?
        let expires: Date?
        let description: String
        let instruction: String
        let area: String
        var color: Color { level >= 4 ? .red : level == 3 ? .orange : .yellow }
        static func == (a: Warning, b: Warning) -> Bool { a.event == b.event && a.onset == b.onset && a.area == b.area }
    }

    @Published var place: Place {
        didSet {
            if let d = try? JSONEncoder().encode(place) { UserDefaults.standard.set(d, forKey: "weatherPlace") }
            refresh()
        }
    }
    @Published private(set) var temperature: Double?
    @Published private(set) var code: Int?
    @Published private(set) var high: Double?
    @Published private(set) var low: Double?
    /// Je venku den (podle slunce v místě).
    @Published private(set) var isDay: Bool?
    /// Prší, nebo bude během příštích 3 hodin pršet (pravděpodobnost srážek aspoň 50 %).
    @Published private(set) var rainSoon = false
    @Published private(set) var warnings: [Warning] = []
    @Published private(set) var lastWarningsUpdate: Date?

    private var timer: Timer?

    init() {
        if let d = UserDefaults.standard.data(forKey: "weatherPlace"), let p = try? JSONDecoder().decode(Place.self, from: d) {
            place = p
        } else {
            place = .prague
        }
    }

    func start() {
        refresh()
        timer = Timer.scheduledTimer(withTimeInterval: 15 * 60, repeats: true) { [weak self] _ in self?.refresh() }
    }

    func refresh() {
        guard UserDefaults.standard.bool(forKey: "weatherEnabled") else {
            temperature = nil; warnings = []; return
        }
        Task { await loadWeather() }
        if UserDefaults.standard.bool(forKey: "chmiEnabled") { Task { await loadWarnings() } } else { warnings = [] }
    }

    // MARK: Open-Meteo

    private struct Forecast: Decodable {
        struct Current: Decodable { let temperature_2m: Double; let weather_code: Int; let is_day: Int? }
        struct Daily: Decodable { let temperature_2m_max: [Double]; let temperature_2m_min: [Double] }
        struct Hourly: Decodable { let precipitation_probability: [Double?]? }
        let current: Current
        let daily: Daily
        let hourly: Hourly?
    }

    @MainActor
    private func loadWeather() async {
        let p = place
        let url = URL(string: "https://api.open-meteo.com/v1/forecast?latitude=\(p.lat)&longitude=\(p.lon)&current=temperature_2m,weather_code,is_day&daily=temperature_2m_max,temperature_2m_min&hourly=precipitation_probability&forecast_hours=3&timezone=auto&forecast_days=1")!
        guard let (data, _) = try? await URLSession.shared.data(from: url),
              let f = try? JSONDecoder().decode(Forecast.self, from: data) else { return }
        temperature = f.current.temperature_2m
        code = f.current.weather_code
        high = f.daily.temperature_2m_max.first
        low = f.daily.temperature_2m_min.first
        isDay = f.current.is_day.map { $0 == 1 }
        let chance = (f.hourly?.precipitation_probability ?? []).compactMap { $0 }.max() ?? 0
        rainSoon = Self.isRain(f.current.weather_code) || chance >= 50
    }

    /// Mrholení, déšť, přeháňky, bouřka (WMO) – ne sníh.
    static func isRain(_ code: Int?) -> Bool {
        guard let code else { return false }
        return (51...67).contains(code) || (80...82).contains(code) || (95...99).contains(code)
    }

    private struct GeoResult: Decodable {
        struct R: Decodable { let name: String; let latitude: Double; let longitude: Double; let admin1: String?; let admin2: String? }
        let results: [R]?
    }

    static func search(_ name: String, czech: Bool) async -> [Place] {
        var c = URLComponents(string: "https://geocoding-api.open-meteo.com/v1/search")!
        c.queryItems = [.init(name: "name", value: name), .init(name: "count", value: "8"),
                        .init(name: "language", value: czech ? "cs" : "en"), .init(name: "format", value: "json")]
        guard let url = c.url, let (data, _) = try? await URLSession.shared.data(from: url),
              let r = try? JSONDecoder().decode(GeoResult.self, from: data) else { return [] }
        return (r.results ?? []).map { Place(name: $0.name, admin1: $0.admin1, admin2: $0.admin2, lat: $0.latitude, lon: $0.longitude) }
    }

    /// WMO kód počasí → SF Symbol
    static func symbol(for code: Int?) -> String {
        switch code ?? -1 {
        case 0: return "sun.max.fill"
        case 1, 2: return "cloud.sun.fill"
        case 3: return "cloud.fill"
        case 45, 48: return "cloud.fog.fill"
        case 51...57: return "cloud.drizzle.fill"
        case 61...67, 80...82: return "cloud.rain.fill"
        case 71...77, 85, 86: return "cloud.snow.fill"
        case 95...99: return "cloud.bolt.rain.fill"
        default: return "thermometer.medium"
        }
    }

    // MARK: ČHMÚ výstrahy (CAP 1.2)

    private static let capIndex = URL(string: "https://opendata.chmi.cz/meteorology/weather/alerts/cap/")!

    @MainActor
    private func loadWarnings() async {
        guard let (data, _) = try? await URLSession.shared.data(from: Self.capIndex),
              let html = String(data: data, encoding: .utf8),
              let latest = Self.newestFile(in: html),
              let (xml, _) = try? await URLSession.shared.data(from: Self.capIndex.appendingPathComponent(latest)) else { return }
        let infos = CAPParser.parse(xml)
        let lang = L10n.shared.isCzech ? "cs" : "en"
        let region = QuickAddParser.fold(place.admin1 ?? place.name)
        let now = Date()
        var seen = Set<String>()
        var out: [Warning] = []
        for info in infos where info.language.hasPrefix(lang) {
            guard let lvl = info.parameters["awareness_level"], let level = Int(lvl.prefix { $0.isNumber }), level >= 2 else { continue }
            if let exp = info.expires, exp < now { continue }
            guard let area = info.areas.first(where: { QuickAddParser.fold($0).contains(region) }) else { continue }
            let key = "\(info.event)|\(info.onset?.timeIntervalSince1970 ?? 0)"
            guard seen.insert(key).inserted else { continue }
            out.append(Warning(event: info.event, level: level, onset: info.onset, expires: info.expires,
                               description: info.description, instruction: info.instruction, area: area))
        }
        warnings = out.sorted { $0.level != $1.level ? $0.level > $1.level : ($0.onset ?? .distantPast) < ($1.onset ?? .distantPast) }
        lastWarningsUpdate = Date()
    }

    /// Z výpisu adresáře vybere nejnovější `alert_cap_50_*.xml` podle data změny.
    static func newestFile(in html: String) -> String? {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "dd-MMM-yyyy HH:mm"
        guard let re = try? Regex(#"href="(alert_cap_50_\d+\.xml)"[^\n]*?(\d{2}-\w{3}-\d{4} \d{2}:\d{2})"#) else { return nil }
        var best: (String, Date)?
        for m in html.matches(of: re) {
            guard let name = m.output[1].substring, let ds = m.output[2].substring, let d = f.date(from: String(ds)) else { continue }
            if best == nil || d > best!.1 { best = (String(name), d) }
        }
        return best?.0
    }
}

/// Jednoduchý parser CAP XML: bloky <info> s parametry a oblastmi.
final class CAPParser: NSObject, XMLParserDelegate {
    struct Info {
        var language = "", event = "", description = "", instruction = ""
        var onset: Date?, expires: Date?
        var parameters: [String: String] = [:]
        var areas: [String] = []
    }

    private var infos: [Info] = []
    private var current: Info?
    private var text = ""
    private var paramName = ""
    private var inParameter = false
    private let iso = ISO8601DateFormatter()

    static func parse(_ data: Data) -> [Info] {
        let p = XMLParser(data: data)
        let d = CAPParser()
        p.delegate = d
        p.parse()
        return d.infos
    }

    func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?, attributes: [String: String] = [:]) {
        text = ""
        if name == "info" { current = Info() }
        if name == "parameter" { inParameter = true }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) { text += string }

    func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard current != nil else { return }
        switch name {
        case "language": current?.language = t
        case "event": current?.event = t
        case "description": current?.description = t
        case "instruction": current?.instruction = t
        case "onset": current?.onset = iso.date(from: t)
        case "expires": current?.expires = iso.date(from: t)
        case "areaDesc": current?.areas.append(t)
        case "valueName": if inParameter { paramName = t }
        case "value": if inParameter { current?.parameters[paramName] = t }
        case "parameter": inParameter = false
        case "info": if let c = current { infos.append(c) }; current = nil
        default: break
        }
        text = ""
    }
}

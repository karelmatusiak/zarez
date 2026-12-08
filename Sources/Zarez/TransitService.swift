import Foundation
import SwiftUI

/// Odjezdy veřejné dopravy.
/// - Celá ČR (výchozí): Transitous (api.transitous.org) – bez klíče, data CIS JŘ + živá zpoždění tam, kde existují.
///   Podmínky: aplikace zdarma a open source, User-Agent s názvem aplikace, odkaz na transitous.org/sources.
/// - PID volitelně přes Golemio (bezplatný klíč), seznam zastávek z data.pid.cz.
final class TransitService: ObservableObject {
    struct StopGroup: Codable, Identifiable, Equatable {
        var id: String { name + "|" + (municipality ?? "") }
        let name: String
        let municipality: String?
        let gtfsIds: [String]
        let lines: [String]
        var transitousId: String? = nil
        var isTransitous: Bool { transitousId != nil }
    }

    struct Departure: Identifiable {
        let id = UUID()
        let line: String
        let routeType: Int
        let headsign: String
        let time: Date
        let delayMinutes: Int?
        let platform: String?
        let isNight: Bool
        var customColor: Color? = nil
        var customTextColor: Color? = nil
        var realTime = true
        var cancelled = false

        var textColor: Color { customTextColor ?? ((routeType == 1 && line == "B") ? .black : .white) }

        var color: Color {
            if let c = customColor { return c }
            if isNight { return Color(white: 0.25) }
            switch routeType {
            case 1: // metro
                switch line { case "A": return Color(red: 0, green: 0.65, blue: 0.38)
                case "B": return Color(red: 0.97, green: 0.70, blue: 0.13)
                default: return Color(red: 0.81, green: 0, blue: 0.24) }
            case 0: return Color(red: 0.48, green: 0.02, blue: 0.01)      // tramvaj
            case 2: return Color(red: 0.15, green: 0.12, blue: 0.38)      // vlak
            case 4: return Color(red: 0, green: 0.70, blue: 0.80)         // přívoz
            default: return Color(red: 0, green: 0.49, blue: 0.66)        // bus, trolejbus
            }
        }
    }

    enum Problem { case noKey, noStop, badKey, network }

    /// Zastávka mimo PID: odjezdy se otevírají na IDOS.cz.
    @Published var idosStop: String? {
        didSet { UserDefaults.standard.set(idosStop, forKey: "idosStop"); refresh() }
    }

    /// Odkaz podle veřejného „API pro odkazy“ CHAPS (IDOS-API.pdf): předvyplní a rovnou odešle formulář Odjezdy.
    /// Jízdní řád se volí podle kraje z nastavení počasí (ODIS, IDS JMK, IDOL…), jinak vlaky + autobusy + MHD.
    static func idosURL(_ stop: String) -> URL? {
        let region = QuickAddParser.fold(AppDelegate.shared?.weather.place.admin1 ?? "")
        let timetable: String
        if region.contains("moravskoslez") { timetable = "odis" }
        else if region.contains("jihomorav") { timetable = "idsjmk" }
        else if region.contains("libereck") { timetable = "idol" }
        else if region.contains("praha") || region.contains("stredocesk") { timetable = "pid" }
        else { timetable = "vlakyautobusymhdvse" }
        var c = URLComponents(string: "https://idos.idnes.cz/\(timetable)/odjezdy/")!
        c.queryItems = [.init(name: "f", value: stop), .init(name: "submit", value: "true"),
                        .init(name: "lng", value: L10n.shared.isCzech ? "C" : "E")]
        return c.url
    }

    @Published var stop: StopGroup? {
        didSet {
            UserDefaults.standard.set(try? JSONEncoder().encode(stop), forKey: "pidStop")
            refresh()
        }
    }
    @Published private(set) var departures: [Departure] = [] { didSet { updateLeave() } }

    // MARK: Kdy vyrazit

    struct Leave: Equatable {
        let line: String, headsign: String, departure: Date, leaveAt: Date
        let color: Color, textColor: Color
    }
    /// Nejbližší spoj, na který ještě stihnu dojít (podle doby chůze a vybraných linek).
    @Published private(set) var leave: Leave?
    /// True, když je čas odchodu do 15 minut → živá aktivita ve výřezu.
    @Published private(set) var leaveSoon = false
    var onLeaveNow: ((Leave) -> Void)?
    private var alerted = Set<String>()

    private var leaveEnabled: Bool { UserDefaults.standard.bool(forKey: "leaveEnabled") }

    func updateLeave() {
        guard leaveEnabled else { leave = nil; leaveSoon = false; return }
        let walk = Double(UserDefaults.standard.integer(forKey: "walkMinutes")) * 60
        let wanted = Set((UserDefaults.standard.string(forKey: "leaveLines") ?? "")
            .split(whereSeparator: { $0 == "," || $0 == " " }).map { $0.lowercased() })
        let now = Date()
        let next = departures.first { d in
            !d.cancelled && d.time.addingTimeInterval(-walk) > now.addingTimeInterval(-20)
                && (wanted.isEmpty || wanted.contains(d.line.lowercased()))
        }
        guard let d = next else { leave = nil; leaveSoon = false; return }
        let l = Leave(line: d.line, headsign: d.headsign, departure: d.time, leaveAt: d.time.addingTimeInterval(-walk),
                      color: d.color, textColor: d.textColor)
        if leave != l { leave = l }
        let left = l.leaveAt.timeIntervalSince(now)
        leaveSoon = left <= 15 * 60
        let key = "\(l.line)|\(Int(l.departure.timeIntervalSince1970))"
        if left <= 60, !alerted.contains(key) {
            alerted.insert(key)
            onLeaveNow?(l)
        }
    }
    @Published private(set) var problem: Problem?
    @Published private(set) var updated: Date?
    @Published private(set) var loadingStops = false

    @Published private(set) var allStops: [StopGroup] = []
    /// Jen pro ladění vzhledu (Zarez --show stop:<dotaz>)
    @Published var debugQuery: String?
    private var timer: Timer?

    var key: String { (UserDefaults.standard.string(forKey: "golemioKey") ?? "").trimmingCharacters(in: .whitespacesAndNewlines) }

    init() {
        if let d = UserDefaults.standard.data(forKey: "pidStop") { stop = try? JSONDecoder().decode(StopGroup.self, from: d) }
        idosStop = UserDefaults.standard.string(forKey: "idosStop")
    }

    func start() {
        refresh()
        timer = Timer.scheduledTimer(withTimeInterval: 15, repeats: true) { [weak self] _ in self?.tick() }
    }

    /// Stahuje se jen tehdy, když to někdo uvidí: při otevřené záložce MHD (PID po 15 s jako živá tabule,
    /// Transitous po minutě), před odchodem po minutě, jinak jednou za 10 minut. Dřív se PID stahoval
    /// každých 15 s celý den, i při zavřeném výřezu a zhasnutém displeji.
    private func tick() {
        updateLeave()
        guard let stop else { return }                              // nic nastaveného – není co obnovovat
        if CGDisplayIsAsleep(CGMainDisplayID()) != 0 { return }      // nikdo se nedívá
        let visible = AppDelegate.shared.map { $0.model.isOpen && $0.model.tab == .transit } ?? false
        // Po chybě (bez sítě) se počítá od posledního pokusu, ne od posledního úspěchu – jinak by se zkoušelo pořád.
        let age = (problem == nil ? updated : lastAttempt).map { Date().timeIntervalSince($0) } ?? .infinity
        // Před odchodem (do 30 min) obnovovat po minutě, ať je čas přesný i se zpožděním.
        let leaveClose = leave.map { $0.leaveAt.timeIntervalSinceNow < 30 * 60 } ?? false
        if Self.shouldRefresh(age: age, visible: visible, leaveClose: leaveClose, transitous: stop.isTransitous) { refresh() }
    }

    nonisolated static func shouldRefresh(age: TimeInterval, visible: Bool, leaveClose: Bool, transitous: Bool) -> Bool {
        if visible && age >= (transitous ? 55 : 14) { return true }
        if leaveClose && age >= 55 { return true }
        return age >= 600
    }

    private var lastAttempt: Date?

    /// Otevřená záložka MHD: načíst hned, když jsou odjezdy starší než čtvrt minuty.
    func refreshIfStale() {
        guard stop != nil else { return }
        let age = lastAttempt.map { Date().timeIntervalSince($0) } ?? .infinity
        if age >= 14 { refresh() }
    }

    func refresh() {
        lastAttempt = Date()
        if let stop, stop.isTransitous { Task { await loadTransitous(stop) }; return }
        if stop == nil, idosStop != nil { problem = nil; departures = []; return }
        guard !key.isEmpty else { problem = .noKey; departures = []; return }
        guard let stop, !stop.gtfsIds.isEmpty else { problem = .noStop; departures = []; return }
        Task { await load(stop) }
    }

    // MARK: Odjezdy

    private struct Board: Decodable {
        struct D: Decodable {
            struct Route: Decodable { let short_name: String?; let type: Int?; let is_night: Bool? }
            struct Trip: Decodable { let headsign: String?; let is_canceled: Bool? }
            struct TS: Decodable { let scheduled: String?; let predicted: String? }
            struct Delay: Decodable { let is_available: Bool?; let minutes: Int? }
            struct Stop: Decodable { let platform_code: String? }
            let route: Route
            let trip: Trip
            let departure_timestamp: TS
            let delay: Delay?
            let stop: Stop?
        }
        let departures: [D]
    }

    @MainActor
    private func load(_ stop: StopGroup) async {
        var c = URLComponents(string: "https://api.golemio.cz/v2/pid/departureboards")!
        c.queryItems = stop.gtfsIds.prefix(100).map { URLQueryItem(name: "ids[]", value: $0) } + [
            .init(name: "limit", value: "8"), .init(name: "minutesAfter", value: "120"),
            .init(name: "order", value: "real"), .init(name: "skip[]", value: "canceled"),
            .init(name: "preferredTimezone", value: "Europe_Prague"),
        ]
        var req = URLRequest(url: c.url!)
        req.setValue(key, forHTTPHeaderField: "X-Access-Token")
        req.timeoutInterval = 15
        guard let (data, resp) = try? await URLSession.shared.data(for: req) else { problem = .network; return }
        let status = (resp as? HTTPURLResponse)?.statusCode ?? 0
        if status == 401 || status == 403 { problem = .badKey; departures = []; return }
        guard status == 200, let board = try? JSONDecoder().decode(Board.self, from: data) else { problem = .network; return }

        let isoFrac = ISO8601DateFormatter(); isoFrac.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let iso = ISO8601DateFormatter()
        func date(_ s: String?) -> Date? { s.flatMap { isoFrac.date(from: $0) ?? iso.date(from: $0) } }

        departures = board.departures.compactMap { d in
            guard let t = date(d.departure_timestamp.predicted) ?? date(d.departure_timestamp.scheduled) else { return nil }
            return Departure(line: d.route.short_name ?? "?", routeType: d.route.type ?? 3,
                             headsign: d.trip.headsign ?? "", time: t,
                             delayMinutes: (d.delay?.is_available ?? false) ? d.delay?.minutes : nil,
                             platform: d.stop?.platform_code, isNight: d.route.is_night ?? false)
        }
        problem = nil
        updated = Date()
    }

    // MARK: Transitous (celá ČR, bez klíče)

    static let userAgent = "Zarez/\(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "dev") (free macOS notch app; +https://jinyuhel.cz/aplikace/zarez)"
    static let sourcesURL = URL(string: "https://transitous.org/sources/")!

    private static func transitousRequest(_ path: String, _ items: [URLQueryItem]) -> URLRequest {
        var c = URLComponents(string: "https://api.transitous.org/api/v1/" + path)!
        c.queryItems = items
        var r = URLRequest(url: c.url!)
        r.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        r.timeoutInterval = 15
        return r
    }

    private struct TGeo: Decodable {
        struct Area: Decodable { let name: String; let adminLevel: Double? }
        let type: String?; let name: String; let id: String; let areas: [Area]?
    }

    /// Vyhledá zastávky v Česku (název bez diakritiky funguje).
    static func searchTransitous(_ q: String) async -> [StopGroup] {
        let text = q.trimmingCharacters(in: .whitespaces)
        guard text.count >= 2 else { return [] }
        let req = transitousRequest("geocode", [.init(name: "text", value: text), .init(name: "type", value: "STOP"),
                                                .init(name: "language", value: "cs")])
        guard let (data, _) = try? await URLSession.shared.data(for: req),
              let list = try? JSONDecoder().decode([TGeo].self, from: data) else { return [] }
        var seen = Set<String>()
        return list.filter { $0.id.hasPrefix("cz-") && seen.insert($0.id).inserted }.prefix(12).map { g in
            let district = g.areas?.first { Int($0.adminLevel ?? 0) == 5 }?.name
            return StopGroup(name: g.name, municipality: district, gtfsIds: [], lines: [], transitousId: g.id)
        }
    }

    private struct TStopTimes: Decodable {
        struct ST: Decodable {
            struct Place: Decodable {
                let departure: String?; let scheduledDeparture: String?; let track: String?
                let departureTimestampReason: String?
            }
            let place: Place
            let mode: String?; let realTime: Bool?; let headsign: String?
            let routeShortName: String?; let displayName: String?
            let routeColor: String?; let routeTextColor: String?
            let cancelled: Bool?; let tripCancelled: Bool?
        }
        let stopTimes: [ST]
    }

    private static func color(hex: String?) -> Color? {
        guard let h = hex, h.count == 6, let v = Int(h, radix: 16) else { return nil }
        return Color(red: Double((v >> 16) & 0xFF) / 255, green: Double((v >> 8) & 0xFF) / 255, blue: Double(v & 0xFF) / 255)
    }

    @MainActor
    private func loadTransitous(_ stop: StopGroup) async {
        guard let id = stop.transitousId else { return }
        let req = Self.transitousRequest("stoptimes", [.init(name: "stopId", value: id), .init(name: "n", value: "10")])
        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              (resp as? HTTPURLResponse)?.statusCode == 200,
              let r = try? JSONDecoder().decode(TStopTimes.self, from: data) else { problem = .network; return }
        let isoFrac = ISO8601DateFormatter(); isoFrac.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let iso = ISO8601DateFormatter()
        func date(_ s: String?) -> Date? { s.flatMap { iso.date(from: $0) ?? isoFrac.date(from: $0) } }
        departures = r.stopTimes.compactMap { st in
            guard let t = date(st.place.departure) ?? date(st.place.scheduledDeparture) else { return nil }
            let sched = date(st.place.scheduledDeparture)
            let rt = (st.realTime ?? false) && st.place.departureTimestampReason != "NO_RT_DATA"
            let delay = rt ? sched.map { Int((t.timeIntervalSince($0) / 60).rounded()) } : nil
            let type: Int
            switch st.mode ?? "" {
            case "TRAM": type = 0
            case "SUBWAY", "METRO": type = 1
            case "RAIL", "REGIONAL_RAIL", "REGIONAL_FAST_RAIL", "HIGHSPEED_RAIL", "LONG_DISTANCE", "NIGHT_RAIL", "SUBURBAN": type = 2
            case "FERRY": type = 4
            default: type = 3
            }
            var d = Departure(line: st.routeShortName ?? st.displayName ?? "?", routeType: type, headsign: st.headsign ?? "",
                              time: t, delayMinutes: delay, platform: st.place.track, isNight: false)
            d.customColor = Self.color(hex: st.routeColor)
            d.customTextColor = Self.color(hex: st.routeTextColor)
            d.realTime = rt
            d.cancelled = (st.cancelled ?? false) || (st.tripCancelled ?? false)
            return d
        }
        problem = nil
        updated = Date()
    }

    // MARK: Zastávky (data.pid.cz, bez klíče)

    private struct StopsFile: Decodable {
        struct G: Decodable {
            struct S: Decodable {
                struct L: Decodable { let name: String }
                let gtfsIds: [String]?
                let lines: [L]?
            }
            let name: String
            let municipality: String?
            let stops: [S]
        }
        let stopGroups: [G]
    }

    private var cacheURL: URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Zarez")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("pid-stops.json")
    }

    @MainActor
    func ensureStops() async {
        guard allStops.isEmpty, !loadingStops else { return }
        loadingStops = true
        defer { loadingStops = false }
        let url = cacheURL
        let fresh = ((try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast) > Date().addingTimeInterval(-7 * 86400)
        if !fresh, let (data, _) = try? await URLSession.shared.data(from: URL(string: "https://data.pid.cz/stops/json/stops.json")!) {
            try? data.write(to: url, options: .atomic)
        }
        let groups: [StopGroup] = await Task.detached {
            guard let data = try? Data(contentsOf: url), let f = try? JSONDecoder().decode(StopsFile.self, from: data) else { return [] }
            var out: [StopGroup] = []
            out.reserveCapacity(f.stopGroups.count)
            for g in f.stopGroups {
                var names = Set<String>()
                var ids: [String] = []
                for s in g.stops {
                    for line in s.lines ?? [] { names.insert(line.name) }
                    ids.append(contentsOf: s.gtfsIds ?? [])
                }
                let lines: [String] = names.sorted { (a: String, b: String) -> Bool in
                    a.count != b.count ? a.count < b.count : a < b
                }
                out.append(StopGroup(name: g.name, municipality: g.municipality, gtfsIds: ids, lines: lines))
            }
            return out
        }.value
        allStops = groups
    }

    func search(_ q: String) -> [StopGroup] {
        let f = QuickAddParser.fold(q.trimmingCharacters(in: .whitespaces))
        guard f.count >= 2 else { return [] }
        let hits = allStops.filter { QuickAddParser.fold($0.name).contains(f) }
        return Array(hits.sorted { a, b in
            let pa = QuickAddParser.fold(a.name).hasPrefix(f), pb = QuickAddParser.fold(b.name).hasPrefix(f)
            if pa != pb { return pa }
            return a.name.count < b.name.count
        }.prefix(12))
    }
}

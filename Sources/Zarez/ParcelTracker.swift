import AppKit
import SwiftUI

/// Sledování zásilek: vložíš číslo (v paletě ⌥⌘K nebo v nastavení) a Zářez se ozve, až bude zásilka
/// k vyzvednutí, na cestě k tobě nebo doručená.
///
/// Číslo se posílá jen přepravci, kterému patří: Zásilkovna (tracking.packeta.com) a Česká pošta
/// (veřejné rozhraní b2c.cpost.cz). PPL veřejné rozhraní bez klíče nemá – u ní Zářez jen otevře stránku zásilky.
/// Doručené zásilky po třech dnech samy zmizí. Seznam je uložený jen v tomhle Macu.
@MainActor
final class ParcelTracker: ObservableObject {
    enum Carrier: String, Codable, CaseIterable {
        case packeta, cpost, ppl

        var name: String {
            switch self {
            case .packeta: return "Zásilkovna"
            case .cpost: return "Česká pošta"
            case .ppl: return "PPL"
            }
        }

        /// Umí Zářez stav zjistit sám?
        var automatic: Bool { self != .ppl }

        func webURL(_ number: String, czech: Bool) -> URL {
            let n = number.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? number
            switch self {
            case .packeta: return URL(string: "https://tracking.packeta.com/\(czech ? "cs" : "en")/?id=\(n)")!
            case .cpost: return URL(string: "https://www.postaonline.cz/trackandtrace/-/zasilka/cislo?parcelNumbers=\(n)")!
            case .ppl: return URL(string: "https://www.ppl.cz/vyhledat-zasilku?shipmentId=\(n)")!
            }
        }
    }

    enum Phase: String, Codable, Comparable {
        case unknown, registered, transit, outForDelivery, ready, delivered, returned, problem

        /// Pořadí v přehledu: co čeká na tebe, je nahoře.
        var rank: Int {
            switch self {
            case .ready: return 0
            case .outForDelivery: return 1
            case .problem: return 2
            case .transit: return 3
            case .registered: return 4
            case .unknown: return 5
            case .returned: return 6
            case .delivered: return 7
            }
        }

        static func < (a: Phase, b: Phase) -> Bool { a.rank < b.rank }

        var finished: Bool { self == .delivered || self == .returned }

        var symbol: String {
            switch self {
            case .ready: return "shippingbox.and.arrow.backward.fill"
            case .outForDelivery: return "box.truck.fill"
            case .delivered: return "checkmark.circle.fill"
            case .returned: return "arrow.uturn.backward.circle.fill"
            case .problem: return "exclamationmark.triangle.fill"
            default: return "shippingbox.fill"
            }
        }
    }

    struct Parcel: Codable, Identifiable, Equatable {
        var id: String { number }
        let number: String
        let carrier: Carrier
        var label: String?
        var phase: Phase = .unknown
        /// Poslední zpráva přepravce (Česká pošta), u Zásilkovny prázdné – text se skládá z fáze.
        var status: String?
        /// Do kdy si ji vyzvednout („2026-12-14“).
        var storedUntil: String?
        var checked: Date?
        var added: Date
        var finishedAt: Date?
        /// Stavy, na které už upozornění přišlo – každý jen jednou, i kdyby přepravce stav vrátil a zopakoval.
        var announced: [Phase]?

        var title: String { label.map { "\($0) · \(carrier.name)" } ?? "\(carrier.name) \(number)" }
    }

    @Published private(set) var parcels: [Parcel] = []
    @Published private(set) var checking = false
    var onChange: (Parcel) -> Void = { _ in }
    /// Stažení stavu (testy si ho nahradí).
    var fetch: (Parcel, Bool, @escaping (Data?, Int) -> Void) -> Void = ParcelTracker.download

    private var timer: Timer?
    private let url: URL?
    static let interval: TimeInterval = 30 * 60
    static let keepFinished: TimeInterval = 3 * 24 * 3600
    /// Zásilka, kterou přepravce ani po dvou týdnech nezná (nejspíš překlep v čísle), se přestane sledovat.
    static let keepUnknown: TimeInterval = 14 * 24 * 3600

    init(persist: Bool = true) {
        url = persist
            ? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
                .appendingPathComponent("Zarez", isDirectory: true).appendingPathComponent("parcels.json")
            : nil
        if let url, let data = try? Data(contentsOf: url) {
            let d = JSONDecoder()
            d.dateDecodingStrategy = .iso8601
            parcels = (try? d.decode([Parcel].self, from: data)) ?? []
        }
    }

    var sorted: [Parcel] {
        parcels.sorted { $0.phase != $1.phase ? $0.phase < $1.phase : $0.added > $1.added }
    }

    /// Zásilky, které stojí za řádek v přehledu (nedoručené, nebo doručené dnes).
    func visible(now: Date = Date()) -> [Parcel] {
        sorted.filter { !$0.phase.finished || Calendar.current.isDate($0.finishedAt ?? .distantPast, inSameDayAs: now) }
    }

    // MARK: - Čísla zásilek

    /// Rozpozná číslo zásilky: Zásilkovna „Z 123 4567 890“, Česká pošta „RR123456789CZ“, PPL 11 číslic.
    static func detect(_ text: String) -> (carrier: Carrier, number: String)? {
        let s = text.uppercased().filter { !$0.isWhitespace && $0 != "-" }
        guard (8...20).contains(s.count) else { return nil }
        if s.range(of: #"^Z\d{10}$"#, options: .regularExpression) != nil { return (.packeta, s) }
        if s.range(of: #"^[A-Z]{2}\d{9}[A-Z]{2}$"#, options: .regularExpression) != nil { return (.cpost, s) }
        if s.range(of: #"^\d{11}$"#, options: .regularExpression) != nil { return (.ppl, s) }
        return nil
    }

    /// „Z1234567890 boty“ → číslo + vlastní pojmenování.
    static func parseInput(_ text: String) -> (carrier: Carrier, number: String, label: String?)? {
        let words = text.trimmingCharacters(in: .whitespaces).split(separator: " ").map(String.init)
        // Číslo může být rozepsané s mezerami („Z 123 4567 890“): zkoušet čím dál delší začátek.
        for n in stride(from: min(words.count, 5), through: 1, by: -1) {
            if let found = detect(words.prefix(n).joined()) {
                let rest = words.dropFirst(n).joined(separator: " ").trimmingCharacters(in: .whitespaces)
                return (found.carrier, found.number, rest.isEmpty ? nil : rest)
            }
        }
        return nil
    }

    // MARK: - Seznam

    @discardableResult
    func add(_ number: String, carrier: Carrier, label: String? = nil, now: Date = Date()) -> Parcel {
        if let i = parcels.firstIndex(where: { $0.number == number }) {
            if let label { parcels[i].label = label }
            save()
            return parcels[i]
        }
        let p = Parcel(number: number, carrier: carrier, label: label, added: now)
        parcels.append(p)
        save()
        refresh(p.number)
        startTimer()
        return p
    }

    func remove(_ number: String) {
        parcels.removeAll { $0.number == number }
        save()
        if parcels.isEmpty { stopTimer() }
    }

    func start() {
        prune()
        if !parcels.isEmpty { startTimer(); refreshAll() }
    }

    private func startTimer() {
        guard timer == nil else { return }
        timer = Timer.scheduledTimer(withTimeInterval: Self.interval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.prune(); self?.refreshAll() }
        }
        timer?.tolerance = 5 * 60
    }

    private func stopTimer() {
        timer?.invalidate()
        timer = nil
    }

    func prune(now: Date = Date()) {
        let before = parcels.count
        parcels.removeAll { $0.phase.finished && now.timeIntervalSince($0.finishedAt ?? now) > Self.keepFinished }
        parcels.removeAll { $0.phase == .unknown && $0.carrier.automatic && now.timeIntervalSince($0.added) > Self.keepUnknown }
        if parcels.count != before { save() }
    }

    func refreshAll() {
        for p in parcels where p.carrier.automatic && !p.phase.finished { refresh(p.number) }
    }

    func refresh(_ number: String) {
        guard let p = parcels.first(where: { $0.number == number }), p.carrier.automatic else { return }
        checking = true
        fetch(p, L10n.shared.isCzech) { [weak self] data, status in
            DispatchQueue.main.async {
                guard let self else { return }
                self.checking = false
                self.apply(number, data: data, status: status)
            }
        }
    }

    func apply(_ number: String, data: Data?, status: Int, now: Date = Date()) {
        guard let i = parcels.firstIndex(where: { $0.number == number }) else { return }
        var p = parcels[i]
        let old = p.phase
        let result: Update?
        switch p.carrier {
        case .packeta: result = status == 404 ? Update(phase: .unknown) : data.flatMap { Self.parsePacketa($0) }
        case .cpost: result = data.flatMap { Self.parseCeskaPosta($0) }
        case .ppl: result = nil
        }
        guard let result else { return }          // chyba sítě: zkusit příště
        // Jednou známý stav už výpadek ani „zásilku neznám“ nepřepíše – jinak by se po obnovení
        // totéž upozornění (i se zvukem) ozvalo podruhé.
        if result.phase == .unknown, old != .unknown {
            parcels[i].checked = now
            save()
            return
        }
        p.phase = result.phase
        p.status = result.status
        p.storedUntil = result.storedUntil
        p.checked = now
        if result.phase.finished, p.finishedAt == nil { p.finishedAt = now }
        let notify = old != p.phase && [.ready, .outForDelivery, .delivered, .returned, .problem].contains(p.phase)
            && !(p.announced ?? []).contains(p.phase)
        if notify { p.announced = (p.announced ?? []) + [p.phase] }
        parcels[i] = p
        save()
        if notify { onChange(p) }
    }

    // MARK: - Přepravci

    struct Update: Equatable {
        var phase: Phase
        var status: String? = nil
        var storedUntil: String? = nil
    }

    nonisolated static func download(_ p: Parcel, czech: Bool, _ done: @escaping (Data?, Int) -> Void) {
        var request: URLRequest
        switch p.carrier {
        case .packeta:
            request = URLRequest(url: URL(string: "https://tracking.packeta.com/api/getPacketById/\(p.number)/\(czech ? "cs" : "en")")!)
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = Data("{}".utf8)
        case .cpost:
            request = URLRequest(url: URL(string: "https://b2c.cpost.cz/services/ParcelHistory/getDataAsJson?idParcel=\(p.number)&language=\(czech ? "cs" : "en")")!)
        case .ppl:
            return done(nil, 0)
        }
        request.timeoutInterval = 15
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue("Zarez/\(UpdateChecker.currentVersion)", forHTTPHeaderField: "User-Agent")
        URLSession.shared.dataTask(with: request) { data, response, _ in
            let code = (response as? HTTPURLResponse)?.statusCode ?? 0
            done(code == 200 ? data : nil, code)
        }.resume()
    }

    /// Zásilkovna: {"item":{"packetStatusId":"2","storedUntil":"2026-12-14",…}}
    static func parsePacketa(_ data: Data) -> Update? {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return nil }
        if root["error"] != nil { return Update(phase: .unknown) }
        guard let item = root["item"] as? [String: Any] else { return nil }
        let id = (item["packetStatusId"] as? String) ?? (item["packetStatusId"] as? NSNumber)?.stringValue ?? ""
        let phase: Phase
        switch id {
        case "2", "996": phase = .ready
        case "3": phase = .delivered
        case "5", "20", "24", "33", "998": phase = .returned
        case "4", "21", "22", "30": phase = .problem
        case "": phase = .unknown
        default: phase = .transit                // 1 na cestě na výdejní místo, 31 na cestě, 23/25 předáno poště…
        }
        let until = (item["storedUntil"] as? String).map { String($0.prefix(10)) }
        return Update(phase: phase, storedUntil: phase == .ready ? until : nil)
    }

    /// Česká pošta: [{"attributes":{"ulozeniDo":"…"},"states":{"state":[{"id":"21","date":"…","text":"…"},…]}}]
    static func parseCeskaPosta(_ data: Data) -> Update? {
        guard let list = (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]], let first = list.first,
              let states = (first["states"] as? [String: Any])?["state"] as? [[String: Any]], let last = states.last else { return nil }
        let id = (last["id"] as? String) ?? ""
        let text = (last["text"] as? String)?.trimmingCharacters(in: .whitespaces) ?? ""
        let t = text.lowercased()
        func has(_ words: String...) -> Bool { words.contains { t.contains($0) } }
        // „Příprava k doručení“, „neúspěšný pokus o doručení“ ani „not delivered“ nejsou doručeno.
        let notDelivered = has("nedoruč", "neúspěš", "pokus o doruč", "k doručení", "not delivered", "unsuccessful", "attempt")
        let phase: Phase
        // Nejdřív čísla stavů (ta jsou spolehlivá), text až u neznámého čísla – od nejkonkrétnějšího.
        if ["-3", "-4", "-5", "-6"].contains(id) {
            phase = .unknown                     // pošta zásilku (zatím) nezná
        } else if ["91", "92", "93", "94", "95"].contains(id) {
            phase = .delivered
        } else if ["9V", "96", "97", "98", "99"].contains(id) {
            phase = .returned
        } else if id.hasPrefix("8") {
            phase = .ready
        } else if id == "53" {
            phase = .outForDelivery
        } else if id == "-M" {
            phase = .registered
        } else if has("uložení", "uložena", "k vyzvednutí", "ready for", "stored", "held at") {
            phase = .ready
        } else if has("doručování", "out for delivery", "being delivered") {
            phase = .outForDelivery
        } else if has("vrácení", "vrácena", "zpět", "return") {
            phase = .returned
        } else if !notDelivered, has("dodání zásilky", "zásilka dodána", "doručena", "doručeno", "item delivered", "delivered to", "delivery of item") {
            phase = .delivered
        } else {
            phase = .transit
        }
        let until = (first["attributes"] as? [String: Any])?["ulozeniDo"] as? String
        return Update(phase: phase, status: phase == .unknown ? nil : text, storedUntil: phase == .ready ? until : nil)
    }

    private func save() {
        guard let url else { return }
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        guard let data = try? e.encode(parcels) else { return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: url, options: .atomic)
    }

    // MARK: - Text

    /// „k vyzvednutí do 14. 12.“, „doručuje se“, „Zásilka převzata do přepravy.“
    static func describe(_ p: Parcel, l: L10n) -> String {
        switch p.phase {
        case .ready:
            if let until = p.storedUntil, let date = ElectricityPrices.startOfDay(String(until.prefix(10))) {
                // Pražské datum vypsané v pražském čase (jinak by západně od Prahy vyšlo o den dřív).
                let style = Date.FormatStyle(timeZone: ElectricityPrices.prague).day().month(.defaultDigits).locale(l.locale)
                return l.t("parcel.readyUntil", date.formatted(style))
            }
            return l.t("parcel.ready")
        case .unknown:
            return p.carrier.automatic ? l.t(p.checked == nil ? "parcel.checking" : "parcel.notYet") : l.t("parcel.manual")
        default:
            return p.status ?? l.t("parcel.\(p.phase.rawValue)")
        }
    }

    /// Krátký stav do zavřeného výřezu.
    static func short(_ phase: Phase, l: L10n) -> String { l.t("parcel.short.\(phase.rawValue)") }
}

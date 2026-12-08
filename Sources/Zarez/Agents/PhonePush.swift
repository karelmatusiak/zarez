import CoreGraphics
import Foundation

/// Upozornění na telefon přes ntfy (https://ntfy.sh, nebo vlastní server), když tě agent potřebuje a ty nejsi u Macu.
///
/// Posílá se jen jméno agenta a název projektu (poslední složka cesty) – žádný text otázky, příkaz ani cesta.
/// „Nejsi u Macu“ = obrazovka je zamčená, nebo jsi aspoň dvě minuty nesáhl na myš ani klávesnici.
/// Agent musí čekat aspoň 20 s (kdybys mezitím odpověděl, nic nepřijde) a každé čekání pošle nejvýš jednu zprávu.
@MainActor
final class PhonePush {
    static let shared = PhonePush()

    enum Prefs {
        static var enabled: Bool { UserDefaults.standard.bool(forKey: "ntfyEnabled") }
        static var topic: String { (UserDefaults.standard.string(forKey: "ntfyTopic") ?? "").trimmingCharacters(in: .whitespaces) }
        static var server: String {
            let s = (UserDefaults.standard.string(forKey: "ntfyServer") ?? "").trimmingCharacters(in: .whitespaces)
            return s.isEmpty ? defaultServer : s
        }
        static var onDone: Bool { UserDefaults.standard.bool(forKey: "ntfyOnDone") }
        static let defaultServer = "https://ntfy.sh"
    }

    /// Jak dlouho bez myši a klávesnice znamená „nejsi u Macu“.
    nonisolated static let awayAfter: TimeInterval = 120
    /// Jak dlouho musí agent čekat, než se zpráva pošle.
    static let delay: TimeInterval = 20
    /// Starší čekání už nehlásit (Mac byl třeba celou noc zamčený).
    static let maxAge: TimeInterval = 3600

    enum Kind: Equatable { case waiting, finished }

    struct Pending: Equatable {
        let session: String
        let kind: Kind
        let since: Date
        let agent: String
        let project: String
    }

    /// Aktuální stav relace (z SessionStore).
    var lookup: (String) -> Session? = { _ in nil }
    /// Je uživatel pryč (testy si ho nahradí).
    var isAway: () -> Bool = PhonePush.userIsAway
    /// Odeslání (testy si ho nahradí, aby nic nešlo ven).
    var transport: (URLRequest, @escaping (Bool) -> Void) -> Void = PhonePush.urlSessionTransport

    private(set) var pending: [String: Pending] = [:]
    /// Už odeslaná čekání (relace + začátek čekání), aby totéž nepřišlo dvakrát.
    private var sent: [String: Date] = [:]
    private var timer: Timer?

    private static func key(_ p: Pending) -> String { "\(p.session)|\(p.kind)|\(p.since.timeIntervalSince1970)" }

    // MARK: - Sledování

    /// Přechod relace: čekání na tebe (a volitelně hotová práce) se začne hlídat.
    func track(_ t: Transition, now: Date = Date()) {
        guard Prefs.enabled, Self.isValid(topic: Prefs.topic) else { return }
        switch t {
        case .needsAttention(let s):
            add(Pending(session: s.id, kind: .waiting, since: s.waitingSince ?? now, agent: s.agent.name, project: s.projectName))
        case .finished(let s) where Prefs.onDone:
            add(Pending(session: s.id, kind: .finished, since: s.unseenSince ?? now, agent: s.agent.name, project: s.projectName))
        default:
            break
        }
    }

    private func add(_ p: Pending) {
        // Stejné čekání podruhé (připomínka po 5 minutách) nic nového nepřidá.
        if let old = pending[p.session], old.kind == p.kind, old.since == p.since { return }
        if sent[Self.key(p)] != nil { return }
        pending[p.session] = p
        guard timer == nil else { return }
        let t = Timer(timeInterval: 10, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.tick() } }
        t.tolerance = 3
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    /// Projít čekající: co už neplatí, zahodit; co čeká dost dlouho a ty jsi pryč, poslat.
    func tick(now: Date = Date()) {
        var away: Bool?
        for (id, p) in pending {
            guard stillRelevant(p, now: now) else { pending[id] = nil; continue }
            guard now.timeIntervalSince(p.since) >= Self.delay else { continue }
            if away == nil { away = isAway() }
            guard away == true else { continue }
            pending[id] = nil
            sent[Self.key(p)] = now
            if let request = Self.request(server: Prefs.server, topic: Prefs.topic, title: "Zářez",
                                          message: Self.message(p, czech: L10n.shared.isCzech),
                                          priority: p.kind == .waiting ? 4 : 3) {
                transport(request) { _ in }
            }
        }
        sent = sent.filter { now.timeIntervalSince($0.value) < Self.maxAge * 2 }
        if pending.isEmpty { timer?.invalidate(); timer = nil }
    }

    private func stillRelevant(_ p: Pending, now: Date) -> Bool {
        guard Prefs.enabled, now.timeIntervalSince(p.since) < Self.maxAge, let s = lookup(p.session) else { return false }
        switch p.kind {
        case .waiting:
            guard case .waiting = s.state, s.waitingSince == p.since else { return false }
            return true
        case .finished:
            return s.state == .done && s.isUnseen
        }
    }

    /// Zkušební zpráva z nastavení.
    func sendTest(completion: @escaping (Bool) -> Void) {
        guard let request = Self.request(server: Prefs.server, topic: Prefs.topic, title: "Zářez",
                                         message: L10n.shared.t("ntfy.testMessage"), priority: 3) else { return completion(false) }
        transport(request) { ok in DispatchQueue.main.async { completion(ok) } }
    }

    // MARK: - Zpráva

    static func message(_ p: Pending, czech: Bool) -> String {
        switch (p.kind, czech) {
        case (.waiting, true): return "\(p.agent) na tebe čeká · \(p.project)"
        case (.waiting, false): return "\(p.agent) is waiting for you · \(p.project)"
        case (.finished, true): return "\(p.agent) dokončil práci · \(p.project)"
        case (.finished, false): return "\(p.agent) finished · \(p.project)"
        }
    }

    /// ntfy přijímá JSON na kořeni serveru: {topic, title, message, tags, priority}.
    static func request(server: String, topic: String, title: String, message: String, priority: Int) -> URLRequest? {
        guard isValid(topic: topic) else { return nil }
        var base = server.trimmingCharacters(in: .whitespaces)
        while base.hasSuffix("/") { base.removeLast() }
        guard let url = URL(string: base), let scheme = url.scheme?.lowercased(), ["https", "http"].contains(scheme),
              url.host?.isEmpty == false else { return nil }
        var r = URLRequest(url: url, timeoutInterval: 10)
        r.httpMethod = "POST"
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let body: [String: Any] = ["topic": topic, "title": title, "message": message, "tags": ["bat"], "priority": priority]
        r.httpBody = try? JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])
        return r
    }

    /// Téma ntfy: 1–64 znaků z písmen, číslic, „-“ a „_“.
    static func isValid(topic: String) -> Bool {
        (1...64).contains(topic.count) && topic.unicodeScalars.allSatisfy {
            $0.isASCII && (CharacterSet.alphanumerics.contains($0) || $0 == "-" || $0 == "_")
        }
    }

    /// Náhodné téma, které nikdo neuhodne (téma na ntfy.sh je zároveň heslo).
    static func makeTopic() -> String {
        let chars = Array("abcdefghijkmnopqrstuvwxyz23456789")
        return "zarez-" + String((0..<16).map { _ in chars.randomElement()! })
    }

    // MARK: - Systém

    nonisolated static func userIsAway() -> Bool {
        screenLocked() || secondsIdle() >= awayAfter
    }

    nonisolated static func screenLocked() -> Bool {
        (CGSessionCopyCurrentDictionary() as? [String: Any])?["CGSSessionScreenIsLocked"] as? Bool == true
    }

    /// Kolik sekund nikdo nesáhl na myš ani klávesnici.
    nonisolated static func secondsIdle() -> TimeInterval {
        CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: CGEventType(rawValue: ~0)!)
    }

    nonisolated static func urlSessionTransport(_ request: URLRequest, _ done: @escaping (Bool) -> Void) {
        let session = URLSession(configuration: .ephemeral)
        session.dataTask(with: request) { _, response, error in
            let code = (response as? HTTPURLResponse)?.statusCode ?? 0
            done(error == nil && (200..<300).contains(code))
            session.finishTasksAndInvalidate()
        }.resume()
    }
}

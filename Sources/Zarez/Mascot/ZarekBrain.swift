// Nálady, spánek a pohled podle Nosy Notch (https://github.com/ddkbs/nosynotch),
// NotchViewModel.nosyMood a Nosy/NosyWing.swift · Copyright (c) 2026 David Kubus · MIT License · upraveno pro Zářez
import AppKit
import SwiftUI
import Combine

/// Kam Zářek kouká: ukazatel vůči němu. Vlastní objekt, ať se při pohybu myši překreslí jen Zářek.
@MainActor
final class ZarekGaze: ObservableObject {
    /// Vodorovně -1…1, svisle -1…1 (záporně = ukazatel je nad Zářkem, kladně = pod ním).
    @Published private(set) var look: CGSize = .zero
    private var lastPublish = Date.distantPast
    private var pending: CGSize?
    private var trailing: DispatchWorkItem?

    /// `origin` = kde Zářek je, `reach` = jak daleko od něj je ukazatel „úplně stranou“.
    func update(mouse: CGPoint, origin: CGPoint, reach: CGSize) {
        let dx = (mouse.x - origin.x) / reach.width
        let dy = (origin.y - mouse.y) / reach.height
        let next = CGSize(width: max(-1, min(1, dx)), height: max(-1, min(1, dy)))
        guard max(abs(next.width - look.width), abs(next.height - look.height)) > 0.03 else {
            pending = nil
            return
        }
        let wait = 0.05 - Date().timeIntervalSince(lastPublish)
        guard wait > 0 else { return publish(next) }
        // Myš posílá i 120 událostí za sekundu: pohled se mění nejvýš 20× za sekundu a poslední poloha vždy dorazí.
        pending = next
        guard trailing == nil else { return }
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.trailing = nil
                if let p = self.pending { self.publish(p) }
            }
        }
        trailing = work
        DispatchQueue.main.asyncAfter(deadline: .now() + wait, execute: work)
    }

    /// Ukazatel je daleko: koukat v klidu před sebe (jednou, pak už nic nepřekreslovat).
    func rest() {
        pending = nil
        if look != .zero { publish(.zero) }
    }

    private func publish(_ next: CGSize) {
        pending = nil
        lastPublish = Date()
        look = next
    }
}

/// Zářkova hlava: z toho, co dělají agenti, hudba, pomodoro, baterie a ty, odvodí náladu a barvu.
/// Nic nepočítá neustále – přepočítá se jen při změně vstupů a jednou za 15 s (spánek, dlouhý běh agenta).
@MainActor
final class ZarekBrain: ObservableObject {
    static var isEnabled: Bool { UserDefaults.standard.bool(forKey: "zarekEnabled") }
    static var peeks: Bool { UserDefaults.standard.bool(forKey: "zarekPeek") }
    /// Teplá zlatá, když žádný agent neběží.
    static let restingTint = Color(red: 1.0, green: 0.78, blue: 0.42)

    @Published private(set) var mood: ZarekMood = .idle
    @Published private(set) var tint: Color = ZarekBrain.restingTint
    @Published private(set) var isAsleep = false
    /// Ukazatel se blíží k zavřenému výřezu → Zářek vykoukne.
    @Published private(set) var peeking = false
    /// Oblečení podle počasí a svátků (navíc k šatníku).
    @Published private(set) var outfit = ZarekOutfit.none
    static var dressesUp: Bool { UserDefaults.standard.bool(forKey: "zarekOutfits") }

    let gaze = ZarekGaze()
    let pet = ZarekPet()

    private weak var app: AppDelegate?
    private var burst: (mood: ZarekMood, until: Date)?
    private var happyUntil = Date.distantPast
    private var shockUntil = Date.distantPast
    private var lastActivity = Date()
    private var pointerNear = false
    private var debugPeekUntil = Date.distantPast
    /// Po spuštění chvíli mává z výřezu.
    private var greetUntil = Date.distantPast
    /// Klepnutí za poslední chvilku – třetí rychle za sebou a zatočí se mu hlava.
    private var taps: [Date] = []
    /// Nad policí se nese soubor – Zářek otevírá pusu.
    private var fileHovering = false
    /// Kterou dokončenou práci už snědl (hák Stop umí přijít dvakrát).
    private var fed: [String: TimeInterval] = [:]
    /// Nová úroveň nebo oblečení, ohlásí se, až se výřez otevře.
    private var pendingToast: String?
    private var timer: Timer?
    private var bag = Set<AnyCancellable>()

    /// Tak dlouho se lekne chyby agenta.
    private static let shockSeconds: TimeInterval = 45
    /// Tak dlouho se raduje z dokončené práce.
    private static let happySeconds: TimeInterval = 8

    func start(app: AppDelegate) {
        self.app = app
        let triggers: [AnyPublisher<Void, Never>] = [
            app.agents.$sessions.map { _ in () }.eraseToAnyPublisher(),
            app.approvals.$pending.map { _ in () }.eraseToAnyPublisher(),
            app.interactions.$pending.map { _ in () }.eraseToAnyPublisher(),
            app.model.$notice.map { _ in () }.eraseToAnyPublisher(),
            app.model.$isOpen.map { _ in () }.eraseToAnyPublisher(),
            app.media.$isPlaying.map { _ in () }.eraseToAnyPublisher(),
            app.pomodoro.$isRunning.map { _ in () }.eraseToAnyPublisher(),
            app.pomodoro.$phase.map { _ in () }.eraseToAnyPublisher(),
            app.usage.$claude.map { _ in () }.eraseToAnyPublisher(),
            app.usage.$codex.map { _ in () }.eraseToAnyPublisher(),
            pet.$state.map { _ in () }.eraseToAnyPublisher(),
            UserDefaults.standard.publisher(for: \.zarekEnabled).map { _ in () }.eraseToAnyPublisher(),
            UserDefaults.standard.publisher(for: \.zarekPeek).map { _ in () }.eraseToAnyPublisher(),
            UserDefaults.standard.publisher(for: \.usageEnabled).map { _ in () }.eraseToAnyPublisher(),
            UserDefaults.standard.publisher(for: \.zarekOutfits).map { _ in () }.eraseToAnyPublisher(),
            app.weather.$code.map { _ in () }.eraseToAnyPublisher(),
            app.weather.$temperature.map { _ in () }.eraseToAnyPublisher(),
            app.weather.$rainSoon.map { _ in () }.eraseToAnyPublisher(),
            app.weather.$isDay.map { _ in () }.eraseToAnyPublisher(),
        ]
        // @Published hlásí změnu ještě před uložením hodnoty – přepočítat až v dalším kole.
        Publishers.MergeMany(triggers)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] in self?.refresh() }
            .store(in: &bag)
        app.model.$isOpen.removeDuplicates().filter { $0 }
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.announceWeekIfDue()
                self?.showPendingToast()
            }
            .store(in: &bag)
        Clock.after(1.6) { [weak self] in self?.greet() }       // ahoj! – až se výřez usadí
    }

    // MARK: - Události

    /// Ukázat náladu na chvilku (pohlazení, probuzení, nová úroveň …).
    func react(_ next: ZarekMood, for seconds: TimeInterval = 1.6) {
        burst = (next, Date().addingTimeInterval(seconds))
        if mood != next { mood = next }
        Clock.after(seconds + 0.05) { [weak self] in self?.refresh() }
    }

    /// Klepnutí na Zářka: lechtá ho to – a po třetím šťouchnutí rychle za sebou se mu zatočí hlava.
    func petTapped() {
        noteActivity()
        let now = Date()
        taps = Self.recentTaps(taps, now: now)
        if taps.count >= 3 {
            taps = []
            react(.dizzy, for: 3.2)
        } else {
            react(.giggle)
        }
    }

    /// Klepnutí za posledních 1,6 s včetně toho teď.
    nonisolated static func recentTaps(_ taps: [Date], now: Date) -> [Date] {
        taps.filter { now.timeIntervalSince($0) < 1.6 } + [now]
    }

    /// Po spuštění aplikace zamává (ze zavřeného výřezu vykoukne, když vykukování nevypneš).
    func greet() {
        guard Self.isEnabled else { return }
        greetUntil = Date().addingTimeInterval(3.6)
        react(.waving, for: 3.6)
        Clock.after(3.65) { [weak self] in self?.refresh() }
        refresh()
    }

    /// Nad policí visí přetahovaný soubor (pusa dokořán), nebo už nevisí.
    func fileHover(_ on: Bool) {
        guard Self.isEnabled, on != fileHovering else { return }
        fileHovering = on
        if on { noteActivity() }
        refresh()
    }

    /// Soubor dopadl na polici: Zářek ho „spolkne“ a spokojeně žvýká.
    func fileSwallowed() {
        guard Self.isEnabled else { return }
        fileHovering = false
        noteActivity()
        react(.munching, for: 1.9)
    }

    /// Agent dokončil práci: radost a krmení – za každý tah jen jednou.
    func agentFinished(_ session: Session) {
        guard Self.isEnabled else { return }
        let turn = session.lastTurnDuration ?? -1
        guard fed[session.id] != turn else { return }
        fed[session.id] = turn
        happyUntil = Date().addingTimeInterval(Self.happySeconds)
        Clock.after(Self.happySeconds + 0.05) { [weak self] in self?.refresh() }
        feed(duration: session.lastTurnDuration)
        refresh()
    }

    /// Agent skončil chybou: chvilku se lekne (a pak už chybu přeskočí, ať neschová ostatní relace).
    func agentFailed() {
        guard Self.isEnabled else { return }
        shockUntil = Date().addingTimeInterval(Self.shockSeconds)
        Clock.after(Self.shockSeconds + 0.05) { [weak self] in self?.refresh() }
        refresh()
    }

    /// Hotová práce (agent, připomínka, pomodoro). Novou úroveň nebo věc v šatníku ohlásí v hlavičce výřezu.
    func feed(duration: TimeInterval?) {
        guard Self.isEnabled, let app else { return }
        let before = Set(ZarekAccessory.allCases.filter(pet.isUnlocked))
        let levelUp = pet.feed(duration: duration)
        let gained = ZarekAccessory.allCases.filter { pet.isUnlocked($0) && !before.contains($0) }
        let l = app.l10n
        let message = gained.last.map { l.t("zarek.unlocked", l.t("zarek.item.\($0.rawValue)")) }
            ?? levelUp.map { l.t("zarek.levelUp", $0) }
        guard let message else { return }
        react(.happy, for: 3)
        announce(message)
    }

    /// Při každém pohybu myši: kam kouká a jestli vykoukne.
    func pointerMoved(_ mouse: CGPoint) {
        guard Self.isEnabled, let model = app?.model, model.screenFrame != .zero else { return }
        let f = model.screenFrame
        let notch = CGPoint(x: f.midX, y: f.maxY - model.notchSize.height / 2)
        let nearness = max(0, min(1, 1 - (hypot(mouse.x - notch.x, mouse.y - notch.y) - 60) / 240))
        if model.isOpen && model.mascotShown {
            gaze.update(mouse: mouse, origin: model.hangerFace, reach: CGSize(width: 240, height: 200))
        } else if nearness > 0.05 {
            gaze.update(mouse: mouse, origin: notch, reach: CGSize(width: 320, height: 260))
        } else {
            // Oči v zavřeném výřezu mohou svítit dlouho (agent pracuje) – za myší po celé obrazovce
            // by se překreslovaly při každém jejím pohybu. Sledují ji, až když se přiblíží.
            gaze.rest()
        }
        // V pruhu nabídek vedle výřezu míří myš na menu, ne za Zářkem – tam nevykukovat.
        let inMenuBar = mouse.y > f.maxY - model.notchSize.height && abs(mouse.x - notch.x) > model.notchSize.width / 2
        let near = pointerNear ? nearness > 0.3 : nearness > 0.55 && !inMenuBar
        guard near != pointerNear else { return }
        pointerNear = near
        refresh()
    }

    /// Ladění: nálada nebo vykouknutí na pár sekund.
    func debugShow(_ next: ZarekMood?, seconds: TimeInterval, peek: Bool) {
        if peek {
            debugPeekUntil = Date().addingTimeInterval(seconds)
            Clock.after(seconds + 0.05) { [weak self] in self?.refresh() }
        }
        if let next { react(next, for: seconds) }
        refresh()
    }

    // MARK: - Ohlášení

    private func announce(_ message: String) {
        guard let model = app?.model else { return }
        guard model.isOpen else { pendingToast = message; return }
        // Ať nepřepíše hlášku, se kterou se výřez právě otevřel (např. „Claude dokončil“).
        if model.toast == nil {
            model.show(toast: message, seconds: 5)
        } else {
            Clock.after(3) { [weak self] in
                if model.isOpen { model.show(toast: message, seconds: 5) } else { self?.pendingToast = message }
            }
        }
    }

    /// V pondělí (při prvním otevření výřezu) shrne minulý týden s agenty – jen když agenti něco dělali.
    private func announceWeekIfDue() {
        guard UserDefaults.standard.bool(forKey: "agentsEnabled"),
              let week = RecapStore.shared.announcementIfDue() else { return }
        if Self.isEnabled { react(.happy, for: 3) }
        announce(RecapText.toast(week))
    }

    private func showPendingToast() {
        guard let message = pendingToast else { return }
        pendingToast = nil
        announce(message)
    }

    // MARK: - Přepočet

    private func refresh() {
        guard let app else { return }
        let enabled = Self.isEnabled
        updateTimer(enabled)
        guard enabled else {
            if peeking { peeking = false }
            if mood != .idle { mood = .idle }
            return
        }
        updateSleep(app)
        let now = Date()
        let peek = !app.model.isOpen && ((Self.peeks && (pointerNear || greetUntil > now)) || debugPeekUntil > now)
        if peek != peeking { peeking = peek }
        let w = app.weather, fresh = w.temperature != nil      // počasí jen to načtené (a zapnuté)
        let nextOutfit = Self.dressesUp
            ? Self.outfit(at: now, temperature: w.temperature, code: fresh ? w.code : nil,
                          isDay: fresh ? w.isDay : nil, rainSoon: fresh && w.rainSoon)
            : .none
        if nextOutfit != outfit { outfit = nextOutfit }
        let nextMood = derive(app)
        if nextMood != mood { mood = nextMood }
        let nextTint = deriveTint(app)
        if nextTint != tint { tint = nextTint }
    }

    /// Kdo má přednost: chvilková reakce > čeká na tebe > upozornění > chyba > agent > radost > limit
    /// > soustředění > hudba > spánek > únava.
    private func derive(_ app: AppDelegate) -> ZarekMood {
        let now = Date()
        if let b = burst {
            if b.until > now { return b.mood }
            burst = nil
        }
        if fileHovering && app.model.isOpen { return .hungry }
        if isWaiting(app) { return .needsYou }
        switch app.model.notice {
        case .charging?: return .charging
        case .lowBattery?: return .sleepy
        case .device?: return .grooving
        case .download?, .parcel?: return .happy
        case .mic?, .power?, nil: break
        }
        if shockUntil > now { return .shocked }
        if let s = moodSession(app) {
            let long = (s.turnStartedAt.map { now.timeIntervalSince($0) } ?? 0) > 180
            switch s.state {
            case .compacting: return .dizzy
            case .thinking: return long ? .sweating : .working
            case .tool: return long ? .sweating : .typing
            default: break
            }
        }
        if happyUntil > now { return .happy }
        if limitUsedUp(app, now) { return .exhausted }
        if app.pomodoro.isRunning && app.pomodoro.phase == .work { return .working }
        if app.media.isPlaying { return .grooving }
        if isAsleep { return .sleeping }
        if pet.isLowOnEnergy { return .sleepy }
        return .idle
    }

    /// Barva očí a odlesků: běžící agent, oranžová při čekání, červená po chybě, jinak teplá zlatá.
    private func deriveTint(_ app: AppDelegate) -> Color {
        let now = Date()
        if !app.approvals.pending.isEmpty || !app.interactions.pending.isEmpty { return Theme.amber }
        if let waiting = app.agents.ordered.first(where: { if case .waiting = $0.state { return true }; return false }) {
            return waiting.accent
        }
        if shockUntil > now { return Theme.danger }
        guard let s = moodSession(app) else { return Self.restingTint }
        switch s.state {
        case .thinking, .tool, .compacting: return s.accent
        case .done where happyUntil > now: return s.accent
        default: return Self.restingTint
        }
    }

    /// Relace, podle které se tváří. Chybu přeskočí (lekne se jí jen chvilku přes `shockUntil`),
    /// jinak by stará chyba hodinu schovávala agenty, kteří zrovna pracují.
    private func moodSession(_ app: AppDelegate) -> Session? {
        app.agents.ordered.first { if case .error = $0.state { return false }; return true }
    }

    private func isWaiting(_ app: AppDelegate) -> Bool {
        !app.approvals.pending.isEmpty || !app.interactions.pending.isEmpty
            || app.agents.sessions.values.contains { if case .waiting = $0.state { return true }; return false }
    }

    /// Vyčerpaný limit – jen když se limity opravdu sledují a ještě se neobnovily.
    private func limitUsedUp(_ app: AppDelegate, _ now: Date) -> Bool {
        guard UserDefaults.standard.bool(forKey: "usageEnabled") else { return false }
        return (app.usage.claude + app.usage.codex).contains { $0.usedPercent >= 100 && ($0.resetsAt.map { $0 > now } ?? true) }
    }

    // MARK: - Oblečení

    /// Svátky: Mikuláš (5.–6. 12.) mitra a berla, Vánoce (24.–26. 12.) vánoční čepice, Silvestr (31. 12. a 1. 1.
    /// dopoledne) klobouček s prskavkou, Velikonoce (neděle a pondělí) pomlázka. Počasí: deštník, když prší nebo bude
    /// (a nesněží), šála v mrazu, brýle za jasného dne. Svátek má přednost – deštník nahradí jen předmět v křídle.
    nonisolated static func outfit(at date: Date, calendar: Calendar = .current, temperature: Double?, code: Int?,
                                   isDay: Bool?, rainSoon: Bool) -> ZarekOutfit {
        var o = ZarekOutfit()
        let c = calendar.dateComponents([.year, .month, .day, .hour], from: date)
        let (month, day, hour) = (c.month ?? 0, c.day ?? 0, c.hour ?? 12)
        if month == 12, day == 5 || day == 6 {
            o.hat = .mitre; o.held = .crozier
        } else if month == 12, (24...26).contains(day) {
            o.hat = .santa
        } else if (month == 12 && day == 31) || (month == 1 && day == 1 && hour < 12) {
            o.hat = .party; o.held = .sparkler
        } else if let easter = CzechCalendar.easterSunday(year: c.year ?? 0, calendar: calendar),
                  let monday = calendar.date(byAdding: .day, value: 1, to: easter),
                  calendar.isDate(date, inSameDayAs: easter) || calendar.isDate(date, inSameDayAs: monday) {
            o.held = .pomlazka
        }
        let snow = code.map { (71...77).contains($0) || $0 == 85 || $0 == 86 } ?? false
        if rainSoon, !snow, o.held == nil { o.held = .umbrella }
        if let temperature, temperature <= 0 { o.scarf = true }
        if isDay == true, let code, code <= 1, !rainSoon { o.sunglasses = true }
        return o
    }

    // MARK: - Spánek

    /// Po 10 minutách klidu usne (v noci po 2). Cokoli se stane, probudí ho.
    private func updateSleep(_ app: AppDelegate) {
        let busy = app.model.isOpen || pointerNear || app.media.isPlaying || app.pomodoro.isRunning || isWaiting(app)
            || app.agents.sessions.values.contains { $0.state.isActive }
        if busy { noteActivity() }
        let hour = Calendar.current.component(.hour, from: Date())
        let limit: TimeInterval = hour >= 23 || hour < 6 ? 120 : 600
        let asleep = Date().timeIntervalSince(lastActivity) > limit
        if asleep != isAsleep { isAsleep = asleep }
    }

    private func noteActivity() {
        lastActivity = Date()
        guard isAsleep else { return }
        isAsleep = false
        react(.waking, for: 1.4)
    }

    private func updateTimer(_ enabled: Bool) {
        if enabled, timer == nil {
            let t = Timer(timeInterval: 15, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.refresh() }
            }
            t.tolerance = 5
            RunLoop.main.add(t, forMode: .common)
            timer = t
        } else if !enabled, let t = timer {
            t.invalidate()
            timer = nil
        }
    }
}

import AppKit
import SwiftUI
import Combine
import Carbon

final class NotchPanel: NSPanel {
    init(contentRect: NSRect) {
        super.init(contentRect: contentRect,
                   styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered, defer: false)
        isFloatingPanel = true
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        isMovable = false
        level = NSWindow.Level(rawValue: NSWindow.Level.mainMenu.rawValue + 3)
        collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        ignoresMouseEvents = true
    }
    // Umožní psaní do polí bez aktivace celé aplikace.
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    nonisolated(unsafe) static private(set) var shared: AppDelegate!

    let model = NotchModel()
    let media = MediaController()
    let battery = BatteryMonitor()
    let headphones = HeadphoneMonitor()
    let spectrum = AudioSpectrum()
    let pomodoro = PomodoroTimer()
    let shelf = ShelfStore()
    let events = EventService()
    let clipboard = ClipboardStore()
    let usage = UsageMonitor()
    let palette = PaletteModel()
    let setup = SetupModel()
    let contacts = ContactsService()
    let weather = WeatherService()
    let transit = TransitService()
    let updates = UpdateChecker()
    let agents = SessionStore()
    let approvals = ApprovalCenter()
    let interactions = InteractionCenter()
    let zarek = ZarekBrain()
    let github = GitHubService()
    let rates = ExchangeRates()
    let downloads = DownloadsWatcher()
    let mic = MicCameraMonitor()
    let power = ElectricityPrices()
    let parcels = ParcelTracker()
    let clock = ProjectClock()
    let cloudflare = CloudflareService()
    private var agentServer: EventServer?
    let l10n = L10n.shared

    private var panel: NotchPanel!
    private var palettePanel: PalettePanel!
    private var statusItem: NSStatusItem!
    private var settingsWindow: NSWindow?
    private var settingsCloser: ReleaseOnClose?
    private var setupWindow: NSWindow?
    private var bag = Set<AnyCancellable>()
    /// Hláška pro návrat k Macu (měření času se zastavilo, když jsi odešel).
    private var pendingClockNote: String?

    func inject<V: View>(_ v: V) -> some View {
        v.environmentObject(model).environmentObject(media).environmentObject(battery)
            .environmentObject(pomodoro).environmentObject(shelf).environmentObject(events)
            .environmentObject(clipboard).environmentObject(usage).environmentObject(palette).environmentObject(setup)
            .environmentObject(contacts).environmentObject(weather).environmentObject(transit).environmentObject(settingsNav).environmentObject(updates)
            .environmentObject(agents).environmentObject(approvals).environmentObject(interactions)
            .environmentObject(RecapStore.shared).environmentObject(zarek).environmentObject(github).environmentObject(rates)
            .environmentObject(mic).environmentObject(power).environmentObject(parcels).environmentObject(clock).environmentObject(cloudflare)
            .environmentObject(l10n)
    }

    /// Kolik ekvalizérů je právě v okně (zavřený výřez s hudbou) – bez diváka se zvuk neanalyzuje.
    let equalizerViewers = CurrentValueSubject<Int, Never>(0)
    private let screensAsleep = CurrentValueSubject<Bool, Never>(false)

    func applicationWillTerminate(_ notification: Notification) {
        // Běžící měření času: zapsat, že až do teď aplikace běžela (po příštím startu se podle toho pozná pauza).
        clock.noteAlive()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        Self.shared = self
        // Zálohy nastavení háčků ze starších verzí byly čitelné i pro jiné účty na Macu.
        DispatchQueue.global(qos: .utility).async { HookInstaller.tightenPermissions() }
        UserDefaults.standard.register(defaults: [
            "workMinutes": 25, "breakMinutes": 5, "haptics": true, "showNameDays": true,
            "liveActivity": true, "hoverDelay": 0.12, "hoverTabs": true, "meetingLead": 10,
            "clipboardEnabled": true, "pasteDirectly": true, "showOverdue": true, "usageEnabled": false,
            "hotkeysEnabled": true, "agentsEnabled": false, "agentApprovals": true, "agentInteractions": true, "agentReminders": true, "agentCelebrate": true, "agentReplyMode": "type", "agendaDays": 1, "batteryNotices": true, "headphoneNotices": true, "liveEqualizer": false, "zarekEnabled": true, "zarekPeek": true, "zarekOutfits": true, "autoUpdate": true, "zarekColor": "dusk", "zarekAccessory": "none", "leaveEnabled": false, "walkMinutes": 5, "weatherEnabled": true, "chmiEnabled": true, "contactsOccasions": true, "shelfDownloads": false, "micCamera": true, "powerEnabled": false, "powerHours": 2, "powerRemind": true, "cloudflareEnabled": false,
        ])

        // Výřez
        panel = NotchPanel(contentRect: .zero)
        let host = NSHostingView(rootView: inject(NotchRootView()))
        host.sizingOptions = []
        panel.contentView = host
        layoutPanel()
        panel.orderFrontRegardless()

        // Režim „kde je myš“: výřez přeskočí na displej, na který uživatel přejede.
        model.onMouseScreenCheck = { [weak self] in
            guard let self, UserDefaults.standard.string(forKey: "displayChoice") == "mouse", !self.model.isOpen,
                  let s = self.targetScreen, s.frame != self.model.screenFrame else { return }
            self.layoutPanel()
        }
        UserDefaults.standard.publisher(for: \.displayChoice).dropFirst().removeDuplicates()
            .sink { [weak self] _ in DispatchQueue.main.async { self?.layoutPanel() } }.store(in: &bag)
        model.onPointer = { [weak self] p in
            self?.pointerMoved(p)
            if let self, let note = self.pendingClockNote, PhonePush.secondsIdle() < 5 {
                self.pendingClockNote = nil
                self.model.peek(tab: .timer, message: note, seconds: 6)
            }
        }
        UserDefaults.standard.publisher(for: \.zarekEnabled).removeDuplicates()
            .sink { [weak self] on in
                guard let self else { return }
                self.model.mascotShown = on
                self.layoutPanel()        // místo pod výřezem jen pro Zářka
            }.store(in: &bag)
        model.shouldStayOpen = { [weak self] in
            guard let p = self?.panel, p.isKeyWindow else { return false }
            return p.firstResponder is NSTextView
        }
        model.$isOpen.sink { [weak self] open in
            guard let self else { return }
            self.panel.ignoresMouseEvents = !open
            if !open { self.panel.makeFirstResponder(nil); self.panel.resignKey() }
        }.store(in: &bag)

        // Esc zavře výřez, klik mimo něj také.
        NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] e in
            guard let self, e.keyCode == UInt16(kVK_Escape), e.window === self.panel, self.model.isOpen else { return e }
            self.model.close(); return nil
        }
        NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            guard let self, self.model.isOpen, !self.model.inOpenArea(NSEvent.mouseLocation) else { return }
            self.model.close()
        }

        // Živá aktivita: schůzka > časovač > hudba
        let urgent = events.$soonEvent.map { $0 != nil }.combineLatest(transit.$leaveSoon)
        // Agenti: 0 nic · 1 nepřečtené dokončení · 2 pracuje · 3 čeká na tebe
        let agentLevel = agents.$sessions.combineLatest(approvals.$pending, interactions.$pending).map { sessions, pending, asks -> Int in
            if !pending.isEmpty || !asks.isEmpty
                || sessions.values.contains(where: { if case .waiting = $0.state { return true }; return false }) { return 3 }
            if sessions.values.contains(where: { $0.state.isActive }) { return 2 }
            if sessions.values.contains(where: \.isUnseen) { return 1 }
            return 0
        }
        Publishers.CombineLatest4(media.$isPlaying, pomodoro.$isRunning, urgent.combineLatest(agentLevel, model.$notice.map { $0 != nil }),
                                  UserDefaults.standard.publisher(for: \.liveActivity))
            .combineLatest(zarek.$peeking, mic.$micInUse.combineLatest(mic.$cameraInUse).map { $0 || $1 },
                           clock.$running.map { $0 != nil })
            .map { values, peeking, listening, tracking -> NotchModel.Live in
                let (playing, timer, urgentAgents, enabled) = values
                let (urgent, agent, notice) = urgentAgents
                if agent == 3 { return .agent }          // žádost o povolení má vždy přednost
                if notice { return .notice }             // pár sekund: nabíječka, sluchátka
                guard enabled else { return peeking ? .mascot : .none }
                if urgent.0 { return .meeting }
                if listening { return .mic }             // mikrofon nebo kamera běží (hovor)
                if agent > 0 { return .agent }
                if urgent.1 { return .leave }
                if timer { return .timer }
                if playing { return .media }
                if tracking { return .clock }            // měří se čas na projektu
                return peeking ? .mascot : .none     // Zářek vykoukne, když se blíží myš
            }
            .removeDuplicates()
            .sink { [weak self] in self?.model.live = $0 }
            .store(in: &bag)

        UserDefaults.standard.publisher(for: \.usageEnabled).removeDuplicates()
            .sink { [weak self] in self?.model.showUsageRow = $0 }.store(in: &bag)

        github.onChange = { [weak self] change in
            guard let self else { return }
            let message: String
            switch change {
            case .passed(let pr): message = self.l10n.t("github.passed", pr.shortName)
            case .failed(let pr): message = self.l10n.t("github.failed", pr.shortName)
            case .reviewRequested(let pr): message = self.l10n.t("github.review", pr.shortName)
            }
            if case .failed = change { NSSound(named: "Basso")?.play() }
            self.model.peek(tab: .agents, message: message, seconds: 6)
        }
        github.onRerun = { [weak self] pr, result in
            guard let self else { return }
            let message: String
            switch result {
            case .started: message = self.l10n.t("github.rerunStarted", pr.shortName)
            case .nothingToRerun: message = self.l10n.t("github.rerunNone", pr.shortName)
            case .failed: message = self.l10n.t("github.rerunFailed", pr.shortName)
            }
            self.model.peek(tab: .agents, message: message, seconds: 4)
        }
        UserDefaults.standard.publisher(for: \.githubEnabled).removeDuplicates()
            .sink { [weak self] on in on ? self?.github.start() : self?.github.stop() }.store(in: &bag)
        // Cloudflare Pages přes wrangler: neúspěšné nasazení ohlásit stejně jako selhané CI.
        cloudflare.onChange = { [weak self] change in
            guard let self else { return }
            switch change {
            case .failed(let d):
                NSSound(named: "Basso")?.play()
                self.model.peek(tab: .agents, message: self.l10n.t("cf.failedNotice", d.project), seconds: 6)
            case .succeeded(let d):
                self.model.peek(tab: .agents, message: self.l10n.t("cf.succeededNotice", d.project), seconds: 4)
            }
        }
        UserDefaults.standard.publisher(for: \.cloudflareEnabled).removeDuplicates()
            .sink { [weak self] on in on ? self?.cloudflare.start() : self?.cloudflare.stop() }.store(in: &bag)
        NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didWakeNotification)
            .delay(for: .seconds(8), scheduler: RunLoop.main)
            .sink { [weak self] _ in self?.github.refresh(); self?.cloudflare.refresh() }.store(in: &bag)

        transit.onLeaveNow = { [weak self] l in
            guard let self else { return }
            NSSound(named: "Hero")?.play()
            let at = l.departure.formatted(.dateTime.hour().minute().locale(self.l10n.locale))
            self.model.peek(tab: .transit, message: self.l10n.t("leave.now", l.line, at), seconds: 8)
        }
        pomodoro.onFinish = { [weak self] ended in
            guard let self else { return }
            self.model.peek(tab: .timer, message: self.l10n.t(ended == .work ? "timer.doneWork" : "timer.doneRest"))
            if ended == .work { self.zarek.feed(duration: Double(UserDefaults.standard.integer(forKey: "workMinutes")) * 60) }
        }
        events.onComplete = { [weak self] in self?.zarek.feed(duration: nil) }

        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification,
                                               object: nil, queue: .main) { [weak self] _ in self?.layoutPanel() }

        // Paleta příkazů
        palettePanel = PalettePanel()
        palettePanel.contentView = NSHostingView(rootView: inject(PaletteView()))
        palette.close = { [weak self] in self?.palettePanel.orderOut(nil) }
        palette.launchClaude = { [weak self] project in
            guard let self else { return }
            if !AgentLauncher.launch(project, preferred: self.preferredTerminal()) {
                self.model.peek(tab: self.model.tab, message: self.l10n.t("palette.claudeFailed"), seconds: 3)
            }
        }

        // Globální zkratky: ⌥⌘K paleta, ⌥⌘V schránka
        if UserDefaults.standard.bool(forKey: "hotkeysEnabled") {
            HotKeys.shared.register(id: 1, keyCode: kVK_ANSI_K, modifiers: cmdKey | optionKey) { [weak self] in self?.showPalette() }
            HotKeys.shared.register(id: 2, keyCode: kVK_ANSI_V, modifiers: cmdKey | optionKey) { [weak self] in
                self?.model.peek(tab: .clipboard, message: nil, seconds: 6)
            }
            HotKeys.shared.register(id: 3, keyCode: kVK_ANSI_M, modifiers: controlKey | cmdKey | optionKey) { [weak self] in
                self?.toggleMicMute()
            }
        }

        setupStatusItem()
        l10n.$language.dropFirst().receive(on: RunLoop.main).sink { [weak self] _ in self?.buildMenu() }.store(in: &bag)

        media.start()
        battery.onNotice = { [weak self] n in self?.model.show(notice: n) }
        battery.start()
        headphones.onNotice = { [weak self] n in self?.model.show(notice: n) }
        headphones.start()
        // Stažené soubory na polici: složku hlídat jen se zapnutou volbou (macOS se poprvé zeptá na přístup).
        downloads.onDownload = { [weak self] urls in
            guard let self, let first = urls.first else { return }
            self.shelf.addDownloaded(urls)
            self.model.show(notice: .download(names: urls.map(\.lastPathComponent), path: first.path))
        }
        UserDefaults.standard.publisher(for: \.shelfDownloads).removeDuplicates()
            .sink { [weak self] on in if on { self?.downloads.start() } else { self?.downloads.stop() } }.store(in: &bag)
        // Ceny elektřiny z OTE (přepočet kurzem ČNB) a upozornění na začátek nejlevnějšího bloku.
        power.eurRate = { [weak self] in self?.rates.sheet?.rates["EUR"]?.perUnit }
        power.onCheapStarts = { [weak self] w in
            guard let self else { return }
            self.rates.ensureFresh()
            let price = ElectricityPrices.text(w.average, rate: self.power.eurRate(), locale: self.l10n.locale, unit: false)
            self.model.show(notice: .power(price: price))
        }
        UserDefaults.standard.publisher(for: \.powerEnabled).removeDuplicates()
            .sink { [weak self] on in
                guard let self else { return }
                if on { self.rates.ensureFresh(); self.power.start() } else { self.power.stop() }
            }.store(in: &bag)
        // Čas na projektech: projekty agentů do nabídky; když jsi odešel, měření se zastaví a po návratu to řekne.
        clock.agentProjects = { RecapStore.shared.recentProjects() }
        clock.onAutoStop = { [weak self] project, at in
            guard let self else { return }
            let time = at.formatted(.dateTime.hour().minute().locale(self.l10n.locale))
            self.pendingClockNote = self.l10n.t("clock.autoStopped", project, time)
        }
        clock.isBusy = { [weak self] in self?.mic.micInUse == true || self?.mic.cameraInUse == true }
        clock.reportRestoredStop()
        // Zásilky: ozvat se, když je k vyzvednutí, doručuje se nebo je doručená.
        parcels.onChange = { [weak self] p in
            guard let self else { return }
            if p.phase == .ready || p.phase == .outForDelivery { NSSound(named: "Glass")?.play() }
            self.model.show(notice: .parcel(name: p.label ?? p.carrier.name, state: ParcelTracker.short(p.phase, l: self.l10n)))
        }
        parcels.start()
        NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didWakeNotification)
            .delay(for: .seconds(15), scheduler: RunLoop.main)
            .sink { [weak self] _ in
                self?.parcels.refreshAll()
                // Ceny elektřiny: po probuzení přepočítat blok a připomínku (časovače přes spánek neplatí).
                if ElectricityPrices.enabled { self?.power.tick() }
            }.store(in: &bag)
        // Mikrofon a kamera: kdo poslouchá; ⌃⌥⌘M ztlumí mikrofon.
        UserDefaults.standard.publisher(for: \.micCamera).removeDuplicates()
            .sink { [weak self] on in if on { self?.mic.start() } else { self?.mic.stop() } }.store(in: &bag)
        UserDefaults.standard.publisher(for: \.headphoneNotices).dropFirst().removeDuplicates()
            .sink { [weak self] on in if on { self?.headphones.start() } else { self?.headphones.stop() } }.store(in: &bag)
        // Ekvalizér podle hudby: odposlech zvuku jen přehrávače a jen když hraje.
        // …a jen když je ekvalizér opravdu vidět: při otevřeném výřezu, když má přednost agent nebo časovač,
        // a při zhasnutém displeji by se zvuk analyzoval zbytečně. Vypíná se s malým zpožděním, ať se odposlech
        // nezakládá znovu při každém krátkém otevření výřezu.
        let center = NSWorkspace.shared.notificationCenter
        center.publisher(for: NSWorkspace.screensDidSleepNotification).sink { [weak self] _ in self?.screensAsleep.value = true }.store(in: &bag)
        center.publisher(for: NSWorkspace.screensDidWakeNotification).sink { [weak self] _ in self?.screensAsleep.value = false }.store(in: &bag)
        let equalizerShown = equalizerViewers.map { $0 > 0 }.combineLatest(screensAsleep).map { $0 && !$1 }
            .removeDuplicates()
            .map { shown -> AnyPublisher<Bool, Never> in
                shown ? Just(true).eraseToAnyPublisher()
                      : Just(false).delay(for: .seconds(6), scheduler: RunLoop.main).eraseToAnyPublisher()
            }
            .switchToLatest().removeDuplicates()
        media.$isPlaying.combineLatest(media.$source, UserDefaults.standard.publisher(for: \.liveEqualizer), equalizerShown)
            .removeDuplicates { $0 == $1 }
            .sink { [weak self] playing, source, on, shown in
                let live = playing && on && shown
                self?.spectrum.follow(bundleID: live ? source?.bundleID : nil)
                if live { self?.spectrum.reattachIfSilent() }
            }.store(in: &bag)
        events.start()
        clipboard.start()
        usage.start()
        contacts.start()
        weather.start()
        transit.start()
        updates.start()
        setupAgents()
        zarek.start(app: self)
        usage.onLimitReset = { [weak self] name, window in
            guard let self else { return }
            let w = self.l10n.t(window == "5h" ? "usage.window.5h" : "usage.window.week")
            self.model.peek(tab: self.model.tab, message: self.l10n.t("agents.limitReset", name, w), seconds: 5)
        }
        usage.onLimitSoon = { [weak self] name, _, at in
            guard let self else { return }
            self.model.peek(tab: self.model.tab, message: self.l10n.t("usage.soon", name, UsageMonitor.shortTime(at, locale: self.l10n.locale)), seconds: 6)
        }
        updates.$available.receive(on: RunLoop.main).sink { [weak self] r in
            self?.buildMenu()
            // Při automatické instalaci se neruší: ozve se až po aktualizaci.
            if let r, let self, !(UpdateChecker.autoInstall && UpdateChecker.canInstall) {
                self.model.peek(tab: self.model.tab, message: self.l10n.t("update.available", r.version), seconds: 5)
            }
        }.store(in: &bag)
        updates.$install.removeDuplicates().receive(on: RunLoop.main).sink { [weak self] _ in self?.buildMenu() }.store(in: &bag)
        // Klidná chvíle na restart: výřez zavřený, nic nečeká na odpověď, agenti nepracují, neběží časovač
        // a aspoň 5 minut nikdo nesáhl na Mac (nebo je zamčený).
        updates.isQuiet = { [weak self] in
            guard let self else { return false }
            let agentsBusy = self.agents.sessions.values.contains { s in
                if case .waiting = s.state { return true }
                return s.state.isActive
            }
            return !self.model.isOpen && self.approvals.pending.isEmpty && self.interactions.pending.isEmpty
                && !agentsBusy && !self.pomodoro.isRunning
                && (PhonePush.screenLocked() || PhonePush.secondsIdle() >= 300)
        }
        if let version = UpdateChecker.consumeJustUpdated() {
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
                guard let self else { return }
                self.model.peek(tab: self.model.tab, message: self.l10n.t("update.done", version), seconds: 6)
            }
        }
        model.startTracking()

        #if ZAREZ_DEV
        // Ladicí příkazy (Zarez --show …) jen ve vývojovém sestavení: ve vydání by si jinak cizí proces
        // mohl nechat vyfotit obsah výřezu (kalendář, připomínky) do souboru.
        DistributedNotificationCenter.default().addObserver(forName: .init("cz.zarez.debug.show"), object: nil, queue: .main) { [weak self] n in
            guard let self, let arg = n.object as? String else { return }
            let parts = arg.split(separator: "|").map(String.init)
            guard let what = parts.first else { return }
            let secs = Double(parts.count > 1 ? parts[1] : "8") ?? 8
            if what == "setup" { self.openSetup() }
            else if what == "palette" { self.showPalette() }
            else if what == "snap" {
                // Ladění: vykreslí obsah výřezu do PNG (bez nutnosti nahrávání obrazovky).
                guard let v = self.panel.contentView, let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { return }
                v.cacheDisplay(in: v.bounds, to: rep)
                let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Zarez")
                try? rep.representation(using: .png, properties: [:])?.write(to: dir.appendingPathComponent("debug-snapshot.png"))
            }
            else if what == "snap:settings" {
                guard let v = self.settingsWindow?.contentView, let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { return }
                v.cacheDisplay(in: v.bounds, to: rep)
                let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Zarez")
                try? rep.representation(using: .png, properties: [:])?.write(to: dir.appendingPathComponent("debug-snapshot.png"))
            }
            else if what == "zarek:feed" { self.zarek.feed(duration: 120) }
            else if what == "zarek:peek" { self.zarek.debugShow(nil, seconds: secs, peek: true) }
            else if what.hasPrefix("zarek:eyes:"), let mood = ZarekMood(rawValue: String(what.dropFirst(11))) {
                self.zarek.debugShow(mood, seconds: secs, peek: true)
            }
            else if what.hasPrefix("zarek:"), let mood = ZarekMood(rawValue: String(what.dropFirst(6))) {
                self.zarek.debugShow(mood, seconds: secs, peek: false)
                self.model.peek(tab: self.model.tab, message: nil, seconds: secs)
            }
            else if what == "chat" || what.hasPrefix("chat:") {
                let id = what.hasPrefix("chat:") ? String(what.dropFirst(5)) : nil
                self.agents.chatID = id ?? self.agents.ordered.first(where: { $0.transcriptPath != nil })?.id
                self.model.peek(tab: .agents, message: nil, seconds: secs)
            }
            else if what == "notice:charging" { self.model.show(notice: .charging(percent: self.battery.level)) }
            else if what == "notice:low" { self.model.show(notice: .lowBattery(percent: 18)) }
            else if what == "notice:airpods" {
                self.model.show(notice: .device(name: "AirPods Pro", symbol: "airpodspro",
                                                batteries: [.init(label: "L", percent: 82), .init(label: "R", percent: 79), .init(label: "C", percent: 55)]))
            }
            else if what.hasPrefix("pickstop:") {
                let q = String(what.dropFirst(9))
                Task { @MainActor in
                    if let first = await TransitService.searchTransitous(q).first { self.transit.stop = first }
                    self.model.peek(tab: .transit, message: nil, seconds: secs)
                }
            }
            else if what.hasPrefix("stop:") {
                self.openSettings(page: .places, scrollTo: "pid")
                self.transit.debugQuery = String(what.dropFirst(5))
            }
            else if what.hasPrefix("settings") {
                // settings:<stránka>[:<kotva>]
                let parts = what.split(separator: ":").map(String.init)
                let page = parts.count > 1 ? SettingsView.Page(rawValue: parts[1]) : nil
                self.openSettings(page: page ?? .general, scrollTo: parts.count > 2 ? parts[2] : nil)
            } else if what == "close" { self.model.close(); self.settingsWindow?.close(); self.setupWindow?.close(); self.palettePanel.orderOut(nil) }
            else if let tab = NotchModel.Tab(rawValue: what) { self.model.peek(tab: tab, message: nil, seconds: secs) }
        }
        #endif

        // Při prvním spuštění rovnou ukázat průvodce nastavením.
        if !UserDefaults.standard.bool(forKey: "onboardingDone") {
            // Nová instalace: novinky verze jsou pro ni prostě funkce, průvodce je nabízí sám.
            WhatsNew.markSeen()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in self?.openSetup() }
        } else if WhatsNew.shouldAnnounce {
            // Po aktualizaci jednou nenápadně ve výřezu; okno se samo neotevírá.
            WhatsNew.markAnnounced()
            DispatchQueue.main.asyncAfter(deadline: .now() + 4) { [weak self] in
                guard let self else { return }
                self.model.peek(tab: self.model.tab, message: self.l10n.t("new.toast", WhatsNew.version), seconds: 6)
            }
        }
    }

    @objc func openSetup() {
        model.close()
        if setupWindow == nil {
            let view = inject(SetupWizardView(onClose: { [weak self] in
                UserDefaults.standard.set(true, forKey: "onboardingDone")
                self?.setupWindow?.close()
            }))
            let win = NSWindow(contentViewController: NSHostingController(rootView: view))
            win.styleMask = [.titled, .closable, .fullSizeContentView]
            win.titlebarAppearsTransparent = true
            win.titleVisibility = .hidden
            win.isMovableByWindowBackground = true
            win.isReleasedWhenClosed = false
            setupWindow = win
        }
        setupWindow?.title = l10n.t("setup.title")
        setupWindow?.center()
        NSApp.activate(ignoringOtherApps: true)
        setupWindow?.makeKeyAndOrderFront(nil)
        setup.startPolling()
    }

    /// Volba displeje: auto (s výřezem, jinak hlavní) · main (s řádkem nabídek) · mouse (kde je právě myš).
    private var targetScreen: NSScreen? {
        switch UserDefaults.standard.string(forKey: "displayChoice") ?? "auto" {
        case "main": return NSScreen.screens.first
        case "mouse":
            let m = NSEvent.mouseLocation
            return NSScreen.screens.first { NSMouseInRect(m, $0.frame, false) } ?? NSScreen.screens.first
        default: return NSScreen.screens.first { $0.safeAreaInsets.top > 0 } ?? NSScreen.screens.first
        }
    }

    func layoutPanel() {
        guard let screen = targetScreen else { return }
        model.configure(for: screen)
        let w = model.openSize.width + 2 * NotchModel.openEar + 80
        let h = NotchModel.maxOpenHeight + 40 + (model.mascotShown ? NotchModel.hangerRoom : 0)
        panel.setFrame(NSRect(x: screen.frame.midX - w / 2, y: screen.frame.maxY - h, width: w, height: h), display: true)
    }

    // MARK: Agenti (Claude Code, Codex) – převzato z Nosy Notch

    private func setupAgents() {
        agents.onTransition = { [weak self] t in self?.agentTransition(t) }
        agents.onReminder = { [weak self] t in self?.agentTransition(t, reminder: true) }
        PhonePush.shared.lookup = { [weak self] id in self?.agents.sessions[id] }
        UserDefaults.standard.publisher(for: \.agentsEnabled).removeDuplicates()
            .sink { [weak self] on in on ? self?.startAgentServer() : self?.stopAgentServer() }
            .store(in: &bag)
    }

    private func startAgentServer() {
        guard agentServer == nil else { return }
        let server = EventServer { [weak self] event in
            DispatchQueue.main.async { self?.handleAgentEvent(event) }
        }
        server.onPermission = { [weak self] event, reply, onClose in
            DispatchQueue.main.async {
                // Skrytá záložka Agenti = karta by nebyla vidět a výřez by zůstal otevřený na Domů → rovnou do terminálu.
                guard let self, self.model.visibleTabs.contains(.agents) else { return reply(nil) }
                guard let id = self.approvals.add(event, reply: reply) else { return }
                onClose { [weak self] in DispatchQueue.main.async { self?.approvals.hookGone(id) } }
                self.model.peek(tab: .agents, message: nil, seconds: ApprovalCenter.waitTime(for: event.agent))
            }
        }
        server.onInteract = { [weak self] event, reply, onClose in
            DispatchQueue.main.async {
                // Skrytá záložka Agenti = karta by nebyla vidět a Claude by jen čekal → rovnou do terminálu.
                guard let self, self.model.visibleTabs.contains(.agents) else { return reply(nil) }
                guard let id = self.interactions.add(event, reply: reply) else { return }
                onClose { [weak self] in
                    DispatchQueue.main.async {
                        guard let self, let session = self.interactions.hookGone(id) else { return }
                        self.agents.interrupted(session)   // Esc v terminálu: tah skončil, nikdo nečeká
                    }
                }
                self.model.peek(tab: .agents, message: nil, seconds: InteractionCenter.waitTime)
            }
        }
        server.onUsage = { [weak self] data in
            DispatchQueue.main.async { self?.ingestAgentStatusLine(data) }
        }
        server.onProblem = { [weak self] problem in
            DispatchQueue.main.async { self?.agents.serverProblem = problem }
        }
        do { try server.start(); agentServer = server } catch {
            NSLog("Zarez: agent server \(error)")
            agents.serverProblem = error.localizedDescription
        }
        // Po aktualizaci aplikace (např. nový háček na otázky a plány) jednou obnovit naše háčky – jen když jsou
        // agenti zapnutí a jen v souborech, kde už naše háčky jsou.
        if HookInstaller.needsUpgrade { HookInstaller.upgrade() }
        HookInstaller.upgradeOthers()
    }

    private func stopAgentServer() {
        // Nejdřív čekajícím háčkům odpovědět „nic“, pak zavřít server (i s jejich spojeními).
        for p in approvals.pending { approvals.release(p.id) }
        interactions.releaseAll()
        agentServer?.stop()
        agentServer = nil
        agents.serverProblem = nil
    }

    private func handleAgentEvent(_ event: HookEvent) {
        // Cursor spouští i háčky Claude Code – s našimi háčky Cursoru by to byla každá událost dvakrát.
        if event.isCursorViaClaudeHook && HookInstaller.Cursor.isInstalledCached { return }
        approvals.observe(event)
        interactions.observe(event)
        agents.handle(event)
        // Codex: zaplnění kontextu je v souboru relace.
        if event.agent == .codex, let path = event.transcriptPath,
           ["Stop", "PostToolUse", "UserPromptSubmit"].contains(event.name) {
            let id = event.sessionID
            DispatchQueue.global(qos: .utility).async { [weak self] in
                guard let percent = AgentContext.codex(transcriptPath: path) else { return }
                DispatchQueue.main.async { self?.agents.setContext(id, percent: percent) }
            }
        }
    }

    /// Stavový řádek Claude Code (Zarez --statusline) posílá i zaplnění kontextu relace.
    private func ingestAgentStatusLine(_ data: Data) {
        guard let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let id = json["session_id"] as? String,
              let context = json["context_window"] as? [String: Any],
              let used = (context["used_percentage"] as? NSNumber)?.doubleValue else { return }
        agents.setContext(id, percent: used)
    }

    private func agentTransition(_ t: Transition, reminder: Bool = false) {
        // Hotová práce nakrmí Zářka – i když se zrovna díváš do aplikace relace (až po případné hlášce výřezu).
        let finished: Session? = { if !reminder, case .finished(let s) = t { return s }; return nil }()
        defer { if let finished { zarek.agentFinished(finished) } }
        if !reminder, case .failed = t { zarek.agentFailed() }
        // Týdenní souhrn: každý dokončený (i chybou ukončený) tah.
        if !reminder, case .finished(let s) = t { RecapStore.shared.record(s) }
        if !reminder, case .failed(let s) = t { RecapStore.shared.record(s) }
        // Telefon (ntfy): hlídá si čekání sám, dokud neodpovíš nebo neodejdeš od Macu.
        if !reminder { PhonePush.shared.track(t) }
        // Díváš se zrovna na aplikaci té relace? Pak jen potichu.
        if let s = t.quietCandidate, !reminder,
           let host = AgentText.hostApp(bundleID: s.hostBundleID, termProgram: s.termProgram),
           host.isActive, approvals.pending(for: s.id) == nil, interactions.pending(for: s.id) == nil {
            if case .finished = t { agents.markSeen(s.id) }
            return
        }
        switch t {
        case .finished(let s):
            if AgentPrefs.celebrate { NSSound(named: "Glass")?.play() }
            model.peek(tab: .agents, message: l10n.t("agents.done", s.agent.name), seconds: 6)
        case .needsAttention(let s):
            NSSound(named: "Funk")?.play()
            let wait = interactions.pending(for: s.id) != nil ? InteractionCenter.waitTime
                : approvals.pending(for: s.id) != nil ? ApprovalCenter.waitTime(for: s.agent) : 8
            model.peek(tab: .agents, message: l10n.t("agents.needsYou", s.agent.name), seconds: wait)
        case .failed(let s):
            model.peek(tab: .agents, message: l10n.t("agents.failed", s.agent.name), seconds: 6)
        case .started:
            break
        }
    }

    /// Každý pohyb myši: Zářek se kouká a otevřený výřez bere kliky jen nad sebou (a nad Zářkem),
    /// průhledné okolí okna je propustí do aplikace pod ním – a klik mimo výřez ho pak zavře.
    private func pointerMoved(_ p: CGPoint) {
        zarek.pointerMoved(p)
        guard model.isOpen else { return }
        let passThrough = !model.inOpenArea(p)
        if panel.ignoresMouseEvents != passThrough { panel.ignoresMouseEvents = passThrough }
    }

    /// Udělá z výřezu klíčové okno (psaní odpovědi agentovi), bez aktivace celé aplikace.
    /// Jen když je myš nad výřezem – jinak by výřez sebral klávesnici aplikaci, ve které uživatel píše.
    func makeNotchKey() {
        guard model.isOpen, model.inOpenArea(NSEvent.mouseLocation) else { return }
        panel.makeKey()
    }

    func focusAgentSession(_ s: Session) {
        agents.markSeen(s.id)
        if let app = AgentText.hostApp(bundleID: s.hostBundleID, termProgram: s.termProgram) {
            app.activate()
        } else if s.agent == .cursor {
            NSRunningApplication.runningApplications(withBundleIdentifier: "com.todesktop.230313mzl4w4u92").first?.activate()
        }
    }

    /// Terminál, ve kterém naposledy běžel Claude Code (jinak Terminál).
    func preferredTerminal() -> String? {
        let iTerm = "com.googlecode.iterm2"
        let last = agents.sessions.values.filter { $0.agent == .claude }.max { $0.lastUpdate < $1.lastUpdate }
        return last?.termProgram == "iTerm.app" || last?.hostBundleID == iTerm ? iTerm : nil
    }

    func showPalette(prefill: String = "") {
        guard let screen = NSScreen.main ?? targetScreen else { return }
        model.close()
        palette.query = prefill
        palette.selection = 0
        palette.showID = UUID()
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let projects = AgentLauncher.recentProjects()
            DispatchQueue.main.async { self?.palette.projects = projects }
        }
        let f = screen.visibleFrame
        palettePanel.setFrameOrigin(NSPoint(x: f.midX - 300, y: f.maxY - f.height * 0.22 - 400))
        palettePanel.makeKeyAndOrderFront(nil)
        // Předvyplněný dotaz („čas “): kurzor na konec, jinak by první písmeno přepsalo označený text.
        if !prefill.isEmpty {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
                guard let editor = self?.palettePanel.firstResponder as? NSTextView else { return }
                editor.setSelectedRange(NSRange(location: editor.string.utf16.count, length: 0))
            }
        }
    }

    // MARK: Novinky verze

    @objc func openWhatsNew() {
        WhatsNew.markSeen()
        buildMenu()
        openSettings(page: .about, scrollTo: "new")
    }

    /// Novinky už člověk viděl (stránka O aplikaci) – položka z nabídky zmizí.
    func whatsNewSeen() { buildMenu() }

    // MARK: Menu bar

    private func setupStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        statusItem.button?.image = NSImage(systemSymbolName: "rectangle.topthird.inset.filled", accessibilityDescription: "Zářez")
        buildMenu()
    }

    private func buildMenu() {
        let menu = NSMenu()
        if let r = updates.available {
            switch updates.install {
            case .downloading, .installing:
                menu.addItem(withTitle: l10n.t("update.installing", r.version), action: nil, keyEquivalent: "").isEnabled = false
            default:
                let key = UpdateChecker.canInstall ? "update.menuInstall" : "update.menu"
                menu.addItem(withTitle: l10n.t(key, r.version), action: #selector(downloadUpdate), keyEquivalent: "").target = self
            }
            menu.addItem(.separator())
        }
        if WhatsNew.pending {
            menu.addItem(withTitle: l10n.t("new.menu", WhatsNew.version), action: #selector(openWhatsNew), keyEquivalent: "").target = self
            menu.addItem(.separator())
        }
        menu.addItem(withTitle: l10n.t("menu.open"), action: #selector(toggleNotch), keyEquivalent: "").target = self
        let pal = menu.addItem(withTitle: l10n.t("menu.palette"), action: #selector(paletteAction), keyEquivalent: "k")
        pal.keyEquivalentModifierMask = [.command, .option]; pal.target = self
        menu.addItem(withTitle: l10n.t("menu.settings"), action: #selector(openSettings as () -> Void), keyEquivalent: ",").target = self
        menu.addItem(withTitle: l10n.t("menu.setup"), action: #selector(openSetup), keyEquivalent: "").target = self
        menu.addItem(.separator())
        menu.addItem(withTitle: l10n.t("menu.quit"), action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        statusItem.menu = menu
    }

    @objc func toggleNotch() { model.peek(tab: model.tab, message: nil, seconds: 2) }
    @objc func paletteAction() { showPalette() }
    @objc func downloadUpdate() { updates.installNow() }

    @objc func openSettings() { openSettings(page: nil) }

    /// ⌃⌥⌘M nebo tlačítko v hlavičce výřezu: ztlumit / zapnout mikrofon a krátce to ukázat.
    func toggleMicMute() {
        guard UserDefaults.standard.bool(forKey: "micCamera") else { return }
        if !mic.running { mic.start() }
        if let muted = mic.toggleMute() {
            model.show(notice: .mic(muted: muted))
            NSSound(named: muted ? "Pop" : "Tink")?.play()
        } else {
            model.show(toast: l10n.t("mic.cannotMute"))
        }
    }

    let settingsNav = SettingsNav()

    func openSettings(page: SettingsView.Page?, scrollTo: String? = nil) {
        if let page { settingsNav.page = page }
        settingsNav.scrollTarget = scrollTo
        model.close()
        if settingsWindow == nil {
            let win = NSWindow(contentViewController: NSHostingController(rootView: inject(SettingsView())))
            win.styleMask = [.titled, .closable, .miniaturizable, .fullSizeContentView]
            win.titlebarAppearsTransparent = true
            win.titleVisibility = .hidden
            win.isMovableByWindowBackground = true
            win.isReleasedWhenClosed = false
            win.center()
            // Zavřené Nastavení se celé uvolní, ať v něm nic dál nekreslí (živý Zářek na stránce Zářek).
            let closer = ReleaseOnClose { [weak self] in
                DispatchQueue.main.async { [weak self] in
                    MainActor.assumeIsolated {
                        self?.settingsWindow?.contentViewController = nil
                        self?.settingsWindow = nil
                        self?.settingsCloser = nil
                    }
                }
            }
            win.delegate = closer
            settingsCloser = closer
            settingsWindow = win
        }
        settingsWindow?.title = l10n.t("settings.title")
        NSApp.activate(ignoringOtherApps: true)
        settingsWindow?.makeKeyAndOrderFront(nil)
    }
}

/// Delegát okna, který jen ohlásí zavření.
final class ReleaseOnClose: NSObject, NSWindowDelegate {
    private let onClose: () -> Void
    init(_ onClose: @escaping () -> Void) { self.onClose = onClose }
    func windowWillClose(_ notification: Notification) { onClose() }
}

extension UserDefaults {
    @objc dynamic var agentsEnabled: Bool { bool(forKey: "agentsEnabled") }
    @objc dynamic var displayChoice: String? { string(forKey: "displayChoice") }
    @objc dynamic var liveActivity: Bool { bool(forKey: "liveActivity") }
    @objc dynamic var headphoneNotices: Bool { bool(forKey: "headphoneNotices") }
    @objc dynamic var liveEqualizer: Bool { bool(forKey: "liveEqualizer") }
    @objc dynamic var zarekEnabled: Bool { bool(forKey: "zarekEnabled") }
    @objc dynamic var zarekPeek: Bool { bool(forKey: "zarekPeek") }
    @objc dynamic var zarekOutfits: Bool { bool(forKey: "zarekOutfits") }
    @objc dynamic var githubEnabled: Bool { bool(forKey: "githubEnabled") }
    @objc dynamic var shelfDownloads: Bool { bool(forKey: "shelfDownloads") }
    @objc dynamic var micCamera: Bool { bool(forKey: "micCamera") }
    @objc dynamic var powerEnabled: Bool { bool(forKey: "powerEnabled") }
    @objc dynamic var parcelsEnabled: Bool { bool(forKey: "parcelsEnabled") }
    @objc dynamic var cloudflareEnabled: Bool { bool(forKey: "cloudflareEnabled") }
}

@main
@MainActor
enum ZarezMain {
    static func main() {
        // Ladění parseru: Zarez --parse "zubař příští úterý v 16"
        if CommandLine.arguments.count > 2, CommandLine.arguments[1] == "--parse" {
            let f = DateFormatter(); f.dateFormat = "EEE d.M.yyyy HH:mm"; f.locale = Locale(identifier: "cs_CZ")
            for input in CommandLine.arguments.dropFirst(2) {
                let r = QuickAddParser.parse(input)
                print("\(input)  →  [\(r.kind.rawValue)] \"\(r.title)\" start=\(r.start.map(f.string) ?? "-") end=\(r.end.map(f.string) ?? "-") time=\(r.hasTime) prio=\(r.priority) list=\(r.listName ?? "-")")
            }
            return
        }
        if CommandLine.arguments.dropFirst().first == "--statusline" {
            UsageMonitor.runStatusLine()
            return
        }
        // Ladění českých dat: Zarez --test-czech <cap.xml> <stops.json>
        if CommandLine.arguments.dropFirst().first == "--test-czech" {
            let a = CommandLine.arguments
            let infos = CAPParser.parse((try? Data(contentsOf: URL(fileURLWithPath: a[2]))) ?? Data())
            let active = infos.filter { $0.language == "cs" && $0.parameters["awareness_level"] != nil && $0.areas.contains { QuickAddParser.fold($0).contains("praha") } }
            print("CAP infos: \(infos.count), aktivní cs pro Prahu: \(active.count)")
            for i in active.prefix(3) { print(" •", i.event, "|", i.parameters["awareness_level"] ?? "", "|", i.expires.map { "\($0)" } ?? "-") }
            if let html = try? String(contentsOf: URL(string: "https://opendata.chmi.cz/meteorology/weather/alerts/cap/")!, encoding: .utf8) {
                print("Nejnovější CAP:", WeatherService.newestFile(in: html) ?? "nic")
            }
            let t = TransitService()
            var done = false
            Task { @MainActor in await t.ensureStops(); done = true }
            while !done { RunLoop.main.run(until: Date().addingTimeInterval(0.1)) }
            for q in ["andel", "Hlavní n", "Kladno"] { print("Zastávky '\(q)':", t.search(q).prefix(3).map { "\($0.name) [\($0.gtfsIds.count) ids; \($0.lines.prefix(5).joined(separator: ","))]" }) }
            print("Prac. dny do 20.11.:", CzechCalendar.workdays(until: Calendar.current.date(from: DateComponents(year: 2026, month: 11, day: 20))!))
            return
        }
        #if ZAREZ_DEV
        // Ladění vzhledu: Zarez --show <tab|settings:page|setup|palette> [sekundy]
        if CommandLine.arguments.dropFirst().first == "--show", CommandLine.arguments.count > 2 {
            let secs = CommandLine.arguments.count > 3 ? CommandLine.arguments[3] : "8"
            DistributedNotificationCenter.default().postNotificationName(
                .init("cz.zarez.debug.show"), object: CommandLine.arguments[2] + "|" + secs, userInfo: nil, deliverImmediately: true)
            return
        }
        #endif
        // Připojí háčky Cursoru (totéž jako tlačítko Připojit v Nastavení).
        if CommandLine.arguments.dropFirst().first == "--install-cursor-hooks" {
            do { try HookInstaller.Cursor.install(); print("ok: \(HookInstaller.Cursor.displayPath)"); exit(0) }
            catch { print("chyba: \(error)"); exit(1) }
        }
        if CommandLine.arguments.dropFirst().first == "--hook-command", CommandLine.arguments.count > 2 {
            print(HookInstaller.command(for: CommandLine.arguments[2], port: EventServer.defaultPort))
            return
        }
        if CommandLine.arguments.dropFirst().first == "--codex-usage" {
            for l in UsageMonitor.readCodex() { print(l.label, Int(l.usedPercent), "%", l.resetsAt.map { "\($0)" } ?? "-") }
            return
        }
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        app.run()
    }
}

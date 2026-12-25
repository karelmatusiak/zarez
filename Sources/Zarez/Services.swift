import AppKit
import Combine
import IOKit.ps
import UniformTypeIdentifiers

// MARK: - Přehrávání hudby (Hudba + Spotify přes AppleScript)

/// Spouští AppleScript a drží si přeložené skripty. Používá se jen z jedné sériové fronty
/// (AppleScript smí běžet mimo hlavní vlákno, jedna instance skriptu ale vždy jen v jednom vlákně).
final class AppleScriptRunner {
    private var scripts: [String: NSAppleScript] = [:]

    func run(_ source: String) -> NSAppleEventDescriptor? {
        let script: NSAppleScript
        if let cached = scripts[source] { script = cached } else {
            guard let s = NSAppleScript(source: source) else { return nil }
            var err: NSDictionary?
            s.compileAndReturnError(&err)
            scripts[source] = s
            script = s
        }
        var error: NSDictionary?
        let result = script.executeAndReturnError(&error)
        return error == nil ? result : nil
    }
}

final class MediaController: ObservableObject {
    enum Source: String {
        case music, spotify
        var appName: String { self == .music ? "Music" : "Spotify" }
        var bundleID: String { self == .music ? "com.apple.Music" : "com.spotify.client" }
    }

    /// Spustí AppleScript a vrátí výsledek (nil = chyba). Volá se vždy na frontě přehrávače, nikdy na hlavním vlákně.
    typealias ScriptRunner = (String) -> NSAppleEventDescriptor?

    @Published private(set) var source: Source?
    @Published private(set) var isPlaying = false
    @Published private(set) var title = ""
    @Published private(set) var artist = ""
    @Published private(set) var album = ""
    @Published private(set) var duration: Double = 0
    @Published private(set) var position: Double = 0
    @Published private(set) var artwork: NSImage?

    private var timer: Timer?
    private var lastTrackKey = ""

    /// Všechny dotazy a příkazy pro přehrávač běží postupně na této frontě mimo hlavní vlákno.
    /// Pomalý nebo zaseknutý přehrávač (čeká se až 2 s) tak nezdrží výřez ani jeho animace.
    private let queue = DispatchQueue(label: "cz.zarez.media", qos: .userInitiated)
    private let runScript: ScriptRunner
    private let isRunning: (Source) -> Bool
    /// Stav dotazování (jen hlavní vlákno): běží dotaz / po něm se má zeptat znovu.
    private var polling = false
    private var pollAgain = false
    /// Počítadlo příkazů: výsledek dotazu, který začal před posledním příkazem, je zastaralý a zahodí se.
    private var commandCount = 0

    init(runScript: ScriptRunner? = nil, isRunning: ((Source) -> Bool)? = nil) {
        self.runScript = runScript ?? AppleScriptRunner().run
        self.isRunning = isRunning ?? { !NSRunningApplication.runningApplications(withBundleIdentifier: $0.bundleID).isEmpty }
    }

    func start() {
        poll()
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in self?.pollIfNeeded() }
        timer?.tolerance = 0.2
        // Hudba i Spotify samy ohlásí změnu skladby a přehrávání – není třeba se jich pořád ptát.
        let center = DistributedNotificationCenter.default()
        for name in ["com.apple.Music.playerInfo", "com.spotify.client.PlaybackStateChanged"] {
            center.addObserver(forName: .init(name), object: nil, queue: .main) { [weak self] _ in
                // Chvilku počkat: oznámení přichází dřív, než přehrávač skladbu opravdu přepne.
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { self?.poll() }
            }
        }
    }

    private var lastPoll = Date.distantPast
    /// Jak často se ptát přehrávače. Změny hlásí oznámení, dotaz je jen pro posuvník a jako pojistka:
    /// otevřený výřez a hraje hudba = každou sekundu; hraje při zavřeném = po 10 s; jinak po 30 s (otevřený po 5 s).
    nonisolated static func pollInterval(open: Bool, playing: Bool) -> TimeInterval {
        if playing { return open ? 1 : 10 }
        return open ? 5 : 30
    }

    private func pollIfNeeded() {
        if CGDisplayIsAsleep(CGMainDisplayID()) != 0 { return }      // zhasnutý displej: nikdo se nedívá
        let open = AppDelegate.shared?.model.isOpen ?? true
        if Date().timeIntervalSince(lastPoll) >= Self.pollInterval(open: open, playing: isPlaying) - 0.05 { poll() }
    }

    private struct State {
        let playing: Bool, title: String, artist: String, album: String, duration: Double, position: Double
    }

    /// Skript, který přehrávač nespustí (kdyby mezitím skončil) a nečeká na něj déle než `timeout` sekund
    /// (výchozí limit Apple Events jsou dvě minuty).
    static func guarded(_ s: Source, _ body: String, timeout: Int = 2) -> String {
        """
        if application "\(s.appName)" is running then
            with timeout of \(timeout) seconds
                tell application "\(s.appName)"
                    \(body)
                end tell
            end timeout
        end if
        """
    }

    /// Běží na frontě přehrávače.
    private func query(_ s: Source) -> State? {
        let src = """
        if application "\(s.appName)" is running then
            try
                with timeout of 2 seconds
                    tell application "\(s.appName)"
                        set ps to player state as text
                        if ps is "stopped" then return {ps}
                        set t to current track
                        return {ps, name of t, artist of t, album of t, (duration of t) as real, (player position) as real}
                    end tell
                end timeout
            on error
                return {"stopped"}
            end try
        end if
        return {"stopped"}
        """
        guard let d = runScript(src), d.numberOfItems >= 6 else { return nil }
        var dur = d.atIndex(5)?.doubleValue ?? 0
        if s == .spotify { dur /= 1000 } // Spotify vrací milisekundy
        return State(
            playing: d.atIndex(1)?.stringValue == "playing",
            title: d.atIndex(2)?.stringValue ?? "",
            artist: d.atIndex(3)?.stringValue ?? "",
            album: d.atIndex(4)?.stringValue ?? "",
            duration: dur,
            position: d.atIndex(6)?.doubleValue ?? 0
        )
    }

    /// Zeptat se přehrávačů na stav (volá se z hlavního vlákna). Dotaz běží na pozadí a výsledek se zapíše
    /// na hlavním vlákně. Když předchozí dotaz ještě běží, další se jen poznamená a spustí se po něm,
    /// takže se dotazy u zaseknutého přehrávače nehromadí.
    func poll() {
        assert(Thread.isMainThread)
        if polling { pollAgain = true; return }
        polling = true
        lastPoll = Date()
        let running = [Source.spotify, .music].filter(isRunning)
        let startedAfter = commandCount
        queue.async { [weak self] in
            guard let self else { return }
            var found: [(Source, State)] = []
            for s in running {
                if let st = self.query(s) { found.append((s, st)) }
            }
            DispatchQueue.main.async {
                self.polling = false
                // Mezitím přišel příkaz (play, další skladba…): tenhle stav je starý, platí až další dotaz.
                if startedAfter == self.commandCount { self.apply(found) }
                if self.pollAgain { self.pollAgain = false; self.poll() }
            }
        }
    }

    private func apply(_ found: [(Source, State)]) {
        guard let (src, st) = found.first(where: { $0.1.playing }) ?? found.first else {
            if source != nil { source = nil; isPlaying = false; title = ""; artist = ""; artwork = nil; lastTrackKey = "" }
            return
        }
        // Zapisovat jen změny: každé přiřazení překresluje zavřený výřez.
        if source != src { source = src }
        if isPlaying != st.playing { isPlaying = st.playing }
        if title != st.title { title = st.title }
        if artist != st.artist { artist = st.artist }
        if album != st.album { album = st.album }
        if duration != st.duration { duration = st.duration }
        if position != st.position { position = st.position }

        let key = "\(src.rawValue)|\(st.title)|\(st.artist)|\(st.album)"
        if key != lastTrackKey {
            lastTrackKey = key
            loadArtwork(src, for: key)
        }
    }

    /// Obal načte na pozadí; použije se, jen když mezitím nezačala hrát jiná skladba.
    private func loadArtwork(_ s: Source, for key: String) {
        artwork = nil
        let setIfCurrent: (NSImage?) -> Void = { [weak self] img in
            DispatchQueue.main.async {
                guard let self, self.lastTrackKey == key else { return }
                self.artwork = img
            }
        }
        let runScript = runScript
        queue.async {
            switch s {
            case .music:
                let d = runScript(Self.guarded(.music, "return data of artwork 1 of current track", timeout: 3))
                if let img = d.flatMap({ NSImage(data: $0.data) }) { setIfCurrent(img) }
            case .spotify:
                guard let str = runScript(Self.guarded(.spotify, "return artwork url of current track"))?.stringValue,
                      let url = URL(string: str) else { return }
                URLSession.shared.dataTask(with: url) { data, _, _ in
                    guard let data, let img = NSImage(data: data) else { return }
                    setIfCurrent(img)
                }.resume()
            }
        }
    }

    private func command(_ cmd: String) {
        guard let s = source else { return }
        commandCount += 1
        let script = Self.guarded(s, cmd)
        let runScript = runScript
        queue.async { _ = runScript(script) }
        // Dotaz se zařadí na stejnou frontu až za příkaz, takže už uvidí nový stav.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in self?.poll() }
    }

    func playPause() {
        guard source != nil else { return }
        isPlaying.toggle()          // tlačítko reaguje hned, dotaz pak stav potvrdí
        command("playpause")
    }
    func next() { command("next track") }
    func previous() { command("previous track") }
    func seek(to seconds: Double) {
        guard source != nil else { return }
        position = seconds
        command("set player position to \(Int(seconds))")
    }

    func openPlayer(_ s: Source) {
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: s.bundleID) {
            NSWorkspace.shared.openApplication(at: url, configuration: .init())
        }
    }
}

// MARK: - Baterie

final class BatteryMonitor: ObservableObject {
    @Published private(set) var hasBattery = false
    @Published private(set) var level = 100
    @Published private(set) var isCharging = false
    @Published private(set) var onAC = true
    private var timer: Timer?
    private var source: CFRunLoopSource?
    private var warnedLow = false
    /// Připojení nabíječky / slabá baterie (část převzata z Nosy Notch, PowerMonitor).
    var onNotice: ((Notice) -> Void)?

    func start() {
        update()
        timer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in self?.changed() }
        // Okamžitá zpráva o změně zdroje napájení místo častého dotazování.
        let context = Unmanaged.passUnretained(self).toOpaque()
        if let src = IOPSNotificationCreateRunLoopSource({ context in
            guard let context else { return }
            Unmanaged<BatteryMonitor>.fromOpaque(context).takeUnretainedValue().changed()
        }, context)?.takeRetainedValue() {
            source = src
            CFRunLoopAddSource(CFRunLoopGetMain(), src, .defaultMode)
        }
    }

    private func changed() {
        let wasAC = onAC, hadBattery = hasBattery
        update()
        guard hasBattery, hadBattery, UserDefaults.standard.bool(forKey: "batteryNotices") else { return }
        if onAC && !wasAC {
            warnedLow = false
            onNotice?(.charging(percent: level))
        }
        if !onAC && level <= 20 && !warnedLow {
            warnedLow = true
            onNotice?(.lowBattery(percent: level))
        }
        if onAC { warnedLow = false }
    }

    func update() {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let list = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef] else { hasBattery = false; return }
        for ps in list {
            guard let desc = IOPSGetPowerSourceDescription(info, ps)?.takeUnretainedValue() as? [String: Any],
                  (desc[kIOPSTypeKey] as? String) == kIOPSInternalBatteryType else { continue }
            hasBattery = true
            let cur = desc[kIOPSCurrentCapacityKey] as? Int ?? 0
            let max = desc[kIOPSMaxCapacityKey] as? Int ?? 100
            level = max > 0 ? Int((Double(cur) / Double(max) * 100).rounded()) : cur
            isCharging = desc[kIOPSIsChargingKey] as? Bool ?? false
            onAC = (desc[kIOPSPowerSourceStateKey] as? String) == kIOPSACPowerValue
            return
        }
        hasBattery = false
    }

    var symbol: String {
        if isCharging { return "battery.100percent.bolt" }
        switch level {
        case ..<13: return "battery.0percent"
        case ..<38: return "battery.25percent"
        case ..<63: return "battery.50percent"
        case ..<88: return "battery.75percent"
        default: return "battery.100percent"
        }
    }
}

// MARK: - Pomodoro časovač

final class PomodoroTimer: ObservableObject {
    enum Phase { case work, rest }

    @Published private(set) var phase: Phase = .work
    @Published private(set) var remaining: Int = 25 * 60
    @Published private(set) var isRunning = false
    /// Úkol, na kterém se právě pracuje (název připomínky).
    @Published var task: String?
    /// Počet dokončených bloků soustředění podle dne („yyyy-MM-dd“).
    @Published private(set) var history: [String: Int] = [:] {
        didSet { UserDefaults.standard.set(history, forKey: "focusHistory") }
    }

    var onFinish: ((Phase) -> Void)?
    private var timer: Timer?

    private static func key(_ d: Date) -> String {
        let c = Calendar.current.dateComponents([.year, .month, .day], from: d)
        return String(format: "%04d-%02d-%02d", c.year!, c.month!, c.day!)
    }

    var completedToday: Int { history[Self.key(Date())] ?? 0 }

    /// Posledních 7 dní (nejstarší první).
    var week: [(date: Date, count: Int)] {
        (0..<7).reversed().map { i in
            let d = Calendar.current.date(byAdding: .day, value: -i, to: Date())!
            return (d, history[Self.key(d)] ?? 0)
        }
    }

    /// Spustí zkratku z aplikace Zkratky (např. zapnutí režimu Soustředění v macOS).
    private func runShortcut(_ defaultsKey: String) {
        guard let name = UserDefaults.standard.string(forKey: defaultsKey)?.trimmingCharacters(in: .whitespaces), !name.isEmpty else { return }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/shortcuts")
        p.arguments = ["run", name]
        try? p.run()
    }

    private var workSeconds: Int { max(1, UserDefaults.standard.integer(forKey: "workMinutes")) * 60 }
    private var restSeconds: Int { max(1, UserDefaults.standard.integer(forKey: "breakMinutes")) * 60 }
    var total: Int { phase == .work ? workSeconds : restSeconds }
    var progress: Double { 1 - Double(remaining) / Double(max(total, 1)) }

    init() {
        remaining = max(1, UserDefaults.standard.integer(forKey: "workMinutes")) * 60
        history = (UserDefaults.standard.dictionary(forKey: "focusHistory") as? [String: Int]) ?? [:]
    }

    var display: String { String(format: "%02d:%02d", remaining / 60, remaining % 60) }

    func toggle() { isRunning ? pause() : resume() }

    func resume() {
        if phase == .work { runShortcut("focusShortcutOn") }
        isRunning = true
        timer?.invalidate()
        let t = Timer(timeInterval: 1, repeats: true) { [weak self] _ in self?.tick() }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    func pause() {
        if isRunning && phase == .work { runShortcut("focusShortcutOff") }
        isRunning = false; timer?.invalidate(); timer = nil
    }

    func reset() { pause(); remaining = total }

    func skip() { finishPhase(notify: false) }

    private func tick() {
        guard remaining > 0 else { return }
        remaining -= 1
        if remaining == 0 { finishPhase(notify: true) }
    }

    private func finishPhase(notify: Bool) {
        let ended = phase
        if ended == .work && notify { history[Self.key(Date()), default: 0] += 1 }
        if ended == .work && isRunning { runShortcut("focusShortcutOff") }
        if ended == .rest && isRunning { runShortcut("focusShortcutOn") }
        phase = (ended == .work) ? .rest : .work
        remaining = total
        if notify {
            NSSound(named: "Glass")?.play()
            onFinish?(ended)
        }
    }
}

// MARK: - Police na soubory

final class ShelfStore: ObservableObject {
    @Published private(set) var items: [URL] = [] {
        didSet { if persist { UserDefaults.standard.set(items.map(\.path), forKey: "shelfItems") } }
    }
    /// Co se na polici dostalo samo ze Stažených souborů (cesta → kdy). Samo z ní po dni zase zmizí.
    @Published private(set) var downloaded: [String: Date] = [:] {
        didSet {
            if persist { UserDefaults.standard.set(downloaded.mapValues(\.timeIntervalSince1970), forKey: "shelfDownloaded") }
        }
    }
    static let downloadedKeep: TimeInterval = 24 * 3600
    private let persist: Bool

    init(persist: Bool = true) {
        self.persist = persist
        guard persist else { return }
        let paths = UserDefaults.standard.stringArray(forKey: "shelfItems") ?? []
        items = paths.map { URL(fileURLWithPath: $0) }
            .filter { FileManager.default.fileExists(atPath: $0.path) }
        let saved = UserDefaults.standard.dictionary(forKey: "shelfDownloaded") as? [String: Double] ?? [:]
        downloaded = saved.mapValues { Date(timeIntervalSince1970: $0) }.filter { path, _ in items.contains { $0.path == path } }
        prune()
    }

    func add(_ urls: [URL]) {
        for u in urls where !items.contains(u) { items.append(u) }
        // Ručně přidané už samo nezmizí.
        for u in urls { downloaded[u.path] = nil }
    }

    /// Nově stažené: dopředu, aby byly vidět hned.
    func addDownloaded(_ urls: [URL], now: Date = Date()) {
        prune(now: now)
        for u in urls.reversed() where !items.contains(u) {
            items.insert(u, at: 0)
            downloaded[u.path] = now
        }
    }

    func isDownloaded(_ url: URL) -> Bool { downloaded[url.path] != nil }

    /// Samo přidané starší než den – pryč (soubor zůstává ve Stažených souborech).
    func prune(now: Date = Date()) {
        let old = Set(downloaded.filter { now.timeIntervalSince($0.value) > Self.downloadedKeep }.keys)
        guard !old.isEmpty else { return }
        items.removeAll { old.contains($0.path) }
        downloaded = downloaded.filter { !old.contains($0.key) }
    }

    func remove(_ url: URL) {
        items.removeAll { $0 == url }
        downloaded[url.path] = nil
    }

    func clear() {
        items.removeAll()
        downloaded = [:]
    }

    func handleDrop(_ providers: [NSItemProvider]) -> Bool {
        var accepted = false
        for p in providers where p.canLoadObject(ofClass: URL.self) {
            accepted = true
            _ = p.loadObject(ofClass: URL.self) { [weak self] url, _ in
                guard let url, url.isFileURL else { return }
                DispatchQueue.main.async { self?.add([url]) }
            }
        }
        return accepted
    }
}

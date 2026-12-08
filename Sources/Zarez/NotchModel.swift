import AppKit
import Combine

/// Stav výřezu: otevřeno/zavřeno, záložky, rozměry a detekce najetí myší.
final class NotchModel: ObservableObject {
    enum Tab: String, CaseIterable, Identifiable {
        case home, tasks, agents, transit, clipboard, timer, shelf, note
        var id: String { rawValue }
        var symbol: String {
            switch self {
            case .home: return "house.fill"
            case .tasks: return "checklist"
            case .agents: return "sparkles"
            case .transit: return "tram.fill"
            case .clipboard: return "doc.on.clipboard.fill"
            case .timer: return "timer"
            case .shelf: return "tray.full.fill"
            case .note: return "note.text"
            }
        }
    }

    enum Live: Equatable { case none, media, timer, meeting, leave, agent, notice, mascot, mic, clock }

    @Published var isOpen = false
    @Published var tab: Tab = .home
    @Published var notchSize = CGSize(width: 190, height: 32)
    @Published var hasPhysicalNotch = false
    @Published var live: Live = .none
    @Published var toast: String?
    @Published var showUsageRow = false
    /// Krátké upozornění v zavřeném výřezu (nabíječka, sluchátka).
    @Published private(set) var notice: Notice?
    private var noticeWork: DispatchWorkItem?

    func show(notice n: Notice) {
        notice = n
        noticeWork?.cancel()
        let w = DispatchWorkItem { [weak self] in self?.notice = nil }
        noticeWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + n.seconds, execute: w)
    }

    /// Pořadí a viditelnost záložek (nastavitelné).
    @Published var tabOrder: [Tab] {
        didSet { UserDefaults.standard.set(tabOrder.map(\.rawValue), forKey: "tabOrder") }
    }
    @Published var hiddenTabs: Set<Tab> {
        didSet { UserDefaults.standard.set(hiddenTabs.map(\.rawValue), forKey: "hiddenTabs") }
    }

    var visibleTabs: [Tab] {
        let v = tabOrder.filter { !hiddenTabs.contains($0) }
        return v.isEmpty ? [.home] : v
    }

    var openSize: CGSize { CGSize(width: 680, height: 268 + (showUsageRow ? 22 : 0)) }
    static let maxOpenHeight: CGFloat = 290
    static let collapsedEar: CGFloat = 6
    static let openEar: CGFloat = 12

    /// Vrací true, když se nemá zavírat po odjetí myši (např. píše se do pole).
    var shouldStayOpen: () -> Bool = { false }
    var onMouseScreenCheck: () -> Void = {}
    /// Každý pohyb myši (Zářek se kouká za ukazatelem).
    var onPointer: (CGPoint) -> Void = { _ in }

    /// Zářek visí vlevo pod otevřeným výřezem – i nad ním má výřez zůstat otevřený.
    var mascotShown = false
    static let hangerSize = CGSize(width: 46, height: 58)
    /// Odsazení Zářka od levého okraje otevřeného výřezu.
    static let hangerInset: CGFloat = 48
    /// Kolik místa pod otevřeným výřezem potřebuje okno, aby se Zářek vešel.
    static let hangerRoom: CGFloat = 40
    private var lastScreenCheck = Date.distantPast

    private(set) var screenFrame: CGRect = .zero
    private var hoverSince: Date?
    private var outsideSince: Date?
    private var peekUntil: Date?
    private var toastWork: DispatchWorkItem?
    private var idleDragCount = NSPasteboard(name: .drag).changeCount
    private var wasPressed = false
    private var timer: Timer?

    init() {
        let saved = (UserDefaults.standard.stringArray(forKey: "tabOrder") ?? []).compactMap(Tab.init)
        tabOrder = saved + Tab.allCases.filter { !saved.contains($0) }
        hiddenTabs = Set((UserDefaults.standard.stringArray(forKey: "hiddenTabs") ?? []).compactMap(Tab.init))
    }

    var sideWidth: CGFloat {
        if live == .notice, case .device(_, _, let b) = notice { return notchSize.height + max(10, CGFloat(b.count) * 30 - 6) }
        if live == .notice, case .parcel(_, let state) = notice { return notchSize.height + min(90, CGFloat(state.count) * 6 + 6) }
        // Cena: „1,05 Kč“ se vejde, anglické „CZK 1.05“ potřebuje víc místa.
        if live == .notice, case .power(let price) = notice { return notchSize.height + min(90, max(24, CGFloat(price.count) * 6.5 + 2)) }
        return notchSize.height + (live == .meeting || live == .timer || live == .leave || live == .agent || live == .notice || live == .mascot || live == .mic || live == .clock ? 24 : 10)
    }

    var collapsedWidth: CGFloat {
        notchSize.width + 2 * Self.collapsedEar + (live != .none ? 2 * sideWidth : 0)
    }

    func configure(for screen: NSScreen) {
        screenFrame = screen.frame
        let top = screen.safeAreaInsets.top
        if top > 0, let l = screen.auxiliaryTopLeftArea, let r = screen.auxiliaryTopRightArea {
            hasPhysicalNotch = true
            notchSize = CGSize(width: screen.frame.width - l.width - r.width, height: top)
        } else {
            hasPhysicalNotch = false
            let menuBar = max(24, screen.frame.maxY - screen.visibleFrame.maxY)
            notchSize = CGSize(width: 190, height: menuBar)
        }
    }

    private var monitors: [Any] = []
    private var delayTimer: Timer?

    /// Sledování myši přes systémové události (ne neustálé dotazování → šetří baterii).
    /// Časovač běží jen při otevřeném výřezu (kvůli zavírání) a nikdy v režimu menu/tažení.
    func startTracking() {
        let mask: NSEvent.EventTypeMask = [.mouseMoved, .leftMouseDragged, .leftMouseDown, .leftMouseUp]
        if let g = NSEvent.addGlobalMonitorForEvents(matching: mask, handler: { [weak self] _ in self?.tick() }) { monitors.append(g) }
        if let l = NSEvent.addLocalMonitorForEvents(matching: mask, handler: { [weak self] e in self?.tick(); return e }) { monitors.append(l) }
    }

    private func updateTimer() {
        if isOpen {
            guard timer == nil else { return }
            timer = Timer.scheduledTimer(withTimeInterval: 0.15, repeats: true) { [weak self] _ in self?.tick() }
        } else {
            timer?.invalidate(); timer = nil
        }
    }

    /// Zpoždění otevření: zkontrolovat znovu, i když se myš mezitím nepohne.
    private func scheduleDelayCheck(_ delay: TimeInterval) {
        guard delayTimer == nil else { return }
        delayTimer = Timer.scheduledTimer(withTimeInterval: max(delay, 0.02) + 0.01, repeats: false) { [weak self] _ in
            self?.delayTimer = nil
            self?.tick()
        }
    }

    private var collapsedHotRect: CGRect {
        // Vykukující Zářek výřez jen opticky rozšíří – otevírá se dál jen nad samotným výřezem,
        // jinak by se otevíral i při cestě myši k nabídkám vedle něj.
        let w = (live == .mascot ? notchSize.width + 2 * Self.collapsedEar : collapsedWidth) + 24
        let h = notchSize.height + 6
        return CGRect(x: screenFrame.midX - w / 2, y: screenFrame.maxY - h, width: w, height: h)
    }

    var openHotRect: CGRect {
        let w = openSize.width + 2 * Self.openEar + 20
        let h = openSize.height + 16
        return CGRect(x: screenFrame.midX - w / 2, y: screenFrame.maxY - h, width: w, height: h)
    }

    /// Kde visí Zářek (souřadnice obrazovky), s trochou rezervy pro pohlazení.
    var hangerRect: CGRect {
        let left = screenFrame.midX - (openSize.width + 2 * Self.openEar) / 2 + Self.hangerInset
        let top = screenFrame.maxY - openSize.height + 4
        return CGRect(x: left - 8, y: top - Self.hangerSize.height - 6,
                      width: Self.hangerSize.width + 16, height: Self.hangerSize.height + 6)
    }

    /// Zářkův obličej pod otevřeným výřezem (hlava visí dolů, obličej je zhruba ve dvou třetinách výšky).
    var hangerFace: CGPoint {
        let left = screenFrame.midX - (openSize.width + 2 * Self.openEar) / 2 + Self.hangerInset
        let top = screenFrame.maxY - openSize.height + 4
        return CGPoint(x: left + Self.hangerSize.width / 2, y: top - Self.hangerSize.height * 0.65)
    }

    /// Ukazatel je nad otevřeným výřezem (nebo nad Zářkem, který z něj visí).
    func inOpenArea(_ p: CGPoint) -> Bool {
        openHotRect.contains(p) || (mascotShown && hangerRect.contains(p))
    }

    private func tick() {
        let mouse = NSEvent.mouseLocation
        onPointer(mouse)
        if !isOpen && !screenFrame.contains(mouse), Date().timeIntervalSince(lastScreenCheck) > 0.5 {
            lastScreenCheck = Date()
            onMouseScreenCheck()
        }
        let pressed = NSEvent.pressedMouseButtons & 1 != 0
        // Schránka pro přetahování se čte jen při stisku tlačítka (výchozí stav) a pak až nad výřezem.
        // Dřív se na ni Zářez ptal při každém pohybu myši kdekoli na obrazovce.
        if pressed != wasPressed {
            wasPressed = pressed
            if pressed { idleDragCount = NSPasteboard(name: .drag).changeCount }
        }
        let isFileDrag = pressed && !isOpen && collapsedHotRect.contains(mouse)
            && NSPasteboard(name: .drag).changeCount != idleDragCount

        if !isOpen {
            guard collapsedHotRect.contains(mouse), !pressed || isFileDrag else { hoverSince = nil; return }
            if hoverSince == nil { hoverSince = Date() }
            let delay = UserDefaults.standard.double(forKey: "hoverDelay")
            if Date().timeIntervalSince(hoverSince!) >= delay {
                if isFileDrag { tab = .shelf }
                open()
            } else {
                scheduleDelayCheck(delay)
            }
        } else {
            if let until = peekUntil {
                if Date() < until && !inOpenArea(mouse) { return }
                peekUntil = nil
            }
            if inOpenArea(mouse) || shouldStayOpen() {
                outsideSince = nil
            } else {
                if outsideSince == nil { outsideSince = Date() }
                if Date().timeIntervalSince(outsideSince!) > 0.3 { close() }
            }
        }
    }

    func open(tab newTab: Tab? = nil) {
        if let newTab { tab = newTab }
        if !visibleTabs.contains(tab) { tab = visibleTabs[0] }
        guard !isOpen else { return }
        hoverSince = nil
        outsideSince = nil
        isOpen = true
        updateTimer()
        if UserDefaults.standard.bool(forKey: "haptics") {
            NSHapticFeedbackManager.defaultPerformer.perform(.levelChange, performanceTime: .now)
        }
    }

    func close() {
        guard isOpen else { return }
        isOpen = false
        updateTimer()
        outsideSince = nil
        peekUntil = nil
        toast = nil
    }

    /// Krátce otevře výřez (např. konec pomodora) a sám se zavře.
    func peek(tab: Tab, message: String?, seconds: TimeInterval = 4) {
        open(tab: tab)
        show(toast: message, seconds: seconds)
        peekUntil = Date().addingTimeInterval(seconds)
    }

    /// Hláška v pravé části hlavičky (např. „Uloženo ✓“).
    func show(toast message: String?, seconds: TimeInterval = 2.5) {
        toast = message
        toastWork?.cancel()
        let w = DispatchWorkItem { [weak self] in self?.toast = nil }
        toastWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: w)
    }

    /// Při najetí na záložku ji po chvilce přepne (jako v Cupole).
    private var hoverTabWork: DispatchWorkItem?
    func hoverTab(_ t: Tab, inside: Bool) {
        hoverTabWork?.cancel()
        guard inside, UserDefaults.standard.bool(forKey: "hoverTabs"), t != tab else { return }
        let w = DispatchWorkItem { [weak self] in self?.tab = t }
        hoverTabWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.18, execute: w)
    }
}

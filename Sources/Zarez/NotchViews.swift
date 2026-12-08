import SwiftUI
import AppKit
import EventKit

// MARK: - Tvar výřezu

struct NotchShape: Shape {
    var topRadius: CGFloat
    var bottomRadius: CGFloat

    var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { .init(topRadius, bottomRadius) }
        set { topRadius = newValue.first; bottomRadius = newValue.second }
    }

    func path(in r: CGRect) -> Path {
        var p = Path()
        let t = topRadius, b = bottomRadius
        p.move(to: CGPoint(x: r.minX, y: r.minY))
        p.addQuadCurve(to: CGPoint(x: r.minX + t, y: r.minY + t), control: CGPoint(x: r.minX + t, y: r.minY))
        p.addLine(to: CGPoint(x: r.minX + t, y: r.maxY - b))
        p.addQuadCurve(to: CGPoint(x: r.minX + t + b, y: r.maxY), control: CGPoint(x: r.minX + t, y: r.maxY))
        p.addLine(to: CGPoint(x: r.maxX - t - b, y: r.maxY))
        p.addQuadCurve(to: CGPoint(x: r.maxX - t, y: r.maxY - b), control: CGPoint(x: r.maxX - t, y: r.maxY))
        p.addLine(to: CGPoint(x: r.maxX - t, y: r.minY + t))
        p.addQuadCurve(to: CGPoint(x: r.maxX, y: r.minY), control: CGPoint(x: r.maxX - t, y: r.minY))
        p.closeSubpath()
        return p
    }
}

// MARK: - Kořenový pohled

struct NotchRootView: View {
    @EnvironmentObject var model: NotchModel

    @AppStorage("pillMode") private var pillMode = "always"
    @AppStorage("zarekEnabled") private var zarekEnabled = true

    /// Na displeji bez výřezu: pilulku schovat, když nic neprobíhá (najetí myší ji stále otevře).
    private var hidePill: Bool {
        !model.hasPhysicalNotch && pillMode == "activity" && !model.isOpen && model.live == .none
    }

    private var shape: NotchShape {
        model.isOpen
            ? NotchShape(topRadius: NotchModel.openEar, bottomRadius: 28)
            : NotchShape(topRadius: NotchModel.collapsedEar, bottomRadius: 10)
    }

    private var size: CGSize {
        model.isOpen
            ? CGSize(width: model.openSize.width + 2 * NotchModel.openEar, height: model.openSize.height)
            : CGSize(width: model.collapsedWidth, height: model.notchSize.height)
    }

    var body: some View {
        ZStack(alignment: .top) {
            shape
                .fill(Color.black)
                .shadow(color: .black.opacity(model.isOpen ? 0.5 : 0), radius: 14, y: 6)

            ZStack(alignment: .top) {
                if model.isOpen {
                    ExpandedView()
                        .padding(.horizontal, NotchModel.openEar)
                        .transition(.opacity.combined(with: .scale(scale: 0.92, anchor: .top)))
                } else {
                    CollapsedView()
                        .padding(.horizontal, NotchModel.collapsedEar)
                        .transition(.opacity)
                }
            }
            .frame(width: size.width, height: size.height, alignment: .top)
            .clipShape(shape)
        }
        .frame(width: size.width, height: size.height)
        .overlay(alignment: .topLeading) {
            // Zářek visí z dolního okraje otevřeného výřezu; při zavírání do něj zalétne.
            // Přechod patří Zářkovi v jeho vlastním rámečku (ořez letu je pak na hraně výřezu), posouvá se rámeček.
            ZStack(alignment: .top) {
                if model.isOpen && zarekEnabled {
                    let zarek = AppDelegate.shared.zarek
                    ZarekHanger(brain: zarek, gaze: zarek.gaze, pet: zarek.pet)
                        .transition(.zarekFlight)
                }
            }
            .frame(width: NotchModel.hangerSize.width, height: NotchModel.hangerSize.height, alignment: .top)
            .offset(x: NotchModel.hangerInset, y: size.height - 4)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .opacity(hidePill ? 0 : 1)
        .animation(.easeInOut(duration: 0.25), value: hidePill)
        .animation(.spring(response: 0.4, dampingFraction: 0.8), value: model.isOpen)
        .animation(.spring(response: 0.45, dampingFraction: 0.85), value: model.live)
        .animation(.spring(response: 0.4, dampingFraction: 0.85), value: model.showUsageRow)
        .preferredColorScheme(.dark)
    }
}

// MARK: - Zavřený výřez (živá aktivita)

struct CollapsedView: View {
    @EnvironmentObject var model: NotchModel
    @EnvironmentObject var media: MediaController
    @EnvironmentObject var pomodoro: PomodoroTimer
    @EnvironmentObject var events: EventService
    @EnvironmentObject var transit: TransitService
    @EnvironmentObject var agents: SessionStore
    @EnvironmentObject var approvals: ApprovalCenter
    @EnvironmentObject var zarek: ZarekBrain
    @EnvironmentObject var mic: MicCameraMonitor
    @EnvironmentObject var l: L10n
    @AppStorage("zarekEnabled") private var zarekEnabled = true

    var body: some View {
        HStack(spacing: 0) {
            if model.live != .none {
                leading.frame(width: model.sideWidth, height: model.notchSize.height)
                Color.clear.frame(width: model.notchSize.width)
                trailing.frame(width: model.sideWidth, height: model.notchSize.height)
            }
        }
        .frame(height: model.notchSize.height)
    }

    private var meetingColor: Color {
        events.soonEvent?.calendar.map { Color(nsColor: $0.color) } ?? .blue
    }

    @ViewBuilder private var leading: some View {
        switch model.live {
        case .media:
            ArtworkView(image: media.artwork, size: model.notchSize.height - 10, corner: 5)
        case .timer:
            Image(systemName: pomodoro.phase == .work ? "brain.head.profile" : "cup.and.saucer.fill")
                .foregroundStyle(pomodoro.phase == .work ? .orange : .mint)
        case .meeting:
            Image(systemName: "calendar").foregroundStyle(meetingColor)
        case .leave:
            if let lv = transit.leave {
                Text(lv.line)
                    .font(.system(size: 10, weight: .bold, design: .rounded))
                    .foregroundStyle(lv.textColor)
                    .padding(.horizontal, 4).padding(.vertical, 1)
                    .background(RoundedRectangle(cornerRadius: 4).fill(lv.color))
                    .fixedSize()
            }
        case .agent:
            // Se Zářkem pracují s agentem jeho oči, bez něj klasické ikony.
            if zarekEnabled { ZarekNotchSlot(brain: zarek, gaze: zarek.gaze) } else { AgentLeading() }
        case .notice:
            if let n = model.notice { NoticeLeading(notice: n) }
        case .mascot:
            ZarekNotchSlot(brain: zarek, gaze: zarek.gaze)
        case .mic:
            MicLeading(mic: mic)
        case .clock:
            ProjectClockLeading()
        case .none:
            EmptyView()
        }
    }

    @ViewBuilder private var trailing: some View {
        switch model.live {
        case .media:
            EqualizerView(color: .green).frame(width: 18, height: 12)
        case .timer:
            Text(pomodoro.display)
                .font(.system(size: 11, weight: .semibold, design: .rounded).monospacedDigit())
                .foregroundStyle(pomodoro.phase == .work ? .orange : .mint)
                .fixedSize()
        case .leave:
            TimelineView(.periodic(from: .now, by: 15)) { ctx in
                let min = Int(((transit.leave?.leaveAt.timeIntervalSince(ctx.date) ?? 0) / 60).rounded(.up))
                Text(min <= 0 ? l.t("leave.go") : l.t("meeting.inMin", min))
                    .font(.system(size: 11, weight: .semibold, design: .rounded).monospacedDigit())
                    .foregroundStyle(min <= 2 ? .orange : .white)
                    .fixedSize()
                    .help(transit.leave.map { l.t("leave.help", $0.line, $0.headsign) } ?? "")
            }
        case .agent:
            AgentTrailing()
        case .notice:
            if let n = model.notice { NoticeTrailing(notice: n) }
        case .mascot:
            ZarekPeekBadge(brain: zarek, pet: zarek.pet)
        case .mic:
            MicTrailing(mic: mic)
        case .clock:
            ProjectClockTrailing()
        case .meeting:
            TimelineView(.periodic(from: .now, by: 15)) { ctx in
                Text(Self.countdown(to: events.soonEvent?.startDate, now: ctx.date, l: l))
                    .font(.system(size: 11, weight: .semibold, design: .rounded).monospacedDigit())
                    .foregroundStyle(meetingColor)
                    .fixedSize()
            }
        case .none:
            EmptyView()
        }
    }

    static func countdown(to date: Date?, now: Date, l: L10n) -> String {
        guard let date else { return "" }
        let min = Int((date.timeIntervalSince(now) / 60).rounded(.up))
        return min <= 0 ? l.t("meeting.now") : l.t("meeting.inMin", min)
    }
}

/// Ekvalizér animovaný Core Animation (běží v render serveru, ne v aplikaci → skoro nulová spotřeba CPU).
struct EqualizerView: NSViewRepresentable {
    var color: Color

    func makeNSView(context: Context) -> EqualizerNSView { EqualizerNSView(color: NSColor(color)) }
    func updateNSView(_ nsView: EqualizerNSView, context: Context) {}
}

/// Sloupečky ekvalizéru. Když je zapnutý „ekvalizér podle hudby“ a přichází zvuk, kreslí skutečné úrovně
/// (AudioSpectrum, převzato z Nosy Notch); jinak běží úsporná animace Core Animation.
final class EqualizerNSView: NSView {
    private var bars: [CALayer] = []
    private var timer: Timer?
    private var live = false
    private static let durations: [CFTimeInterval] = [0.42, 0.55, 0.37, 0.61]

    init(color: NSColor) {
        super.init(frame: .zero)
        wantsLayer = true
        for i in 0..<4 {
            let bar = CALayer()
            bar.backgroundColor = color.cgColor
            bar.cornerRadius = 1.25
            bar.anchorPoint = CGPoint(x: 0.5, y: 0.5)
            bar.frame = CGRect(x: CGFloat(i) * 4.5, y: 0, width: 2.5, height: 12)
            layer?.addSublayer(bar)
            bars.append(bar)
        }
        animate()
    }

    required init?(coder: NSCoder) { fatalError() }

    /// Tenhle ekvalizér je započítaný mezi viditelné (viz `AppDelegate.equalizerViewers`).
    private var counted = false

    private func count(_ visible: Bool) {
        guard visible != counted, let app = AppDelegate.shared as AppDelegate? else { return }
        counted = visible
        app.equalizerViewers.value += visible ? 1 : -1
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        timer?.invalidate(); timer = nil
        count(window != nil)
        guard window != nil, UserDefaults.standard.bool(forKey: "liveEqualizer") else { return }
        timer = Timer.scheduledTimer(withTimeInterval: 1.0 / 30, repeats: true) { [weak self] _ in self?.tick() }
    }

    private func animate() {
        for (i, bar) in bars.enumerated() {
            let anim = CABasicAnimation(keyPath: "transform.scale.y")
            anim.fromValue = 0.25
            anim.toValue = 1.0
            anim.duration = Self.durations[i]
            anim.autoreverses = true
            anim.repeatCount = .infinity
            anim.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            anim.beginTime = CACurrentMediaTime() + Double(i) * 0.11
            bar.add(anim, forKey: "eq")
        }
    }

    private func tick() {
        guard let levels = AppDelegate.shared.spectrum.levels, levels.count >= 5 else {
            if live { live = false; resetTransforms(); animate() }
            return
        }
        if !live { live = true; bars.forEach { $0.removeAnimation(forKey: "eq") } }
        let values = [levels[0], levels[1], levels[2], max(levels[3], levels[4])]
        CATransaction.begin()
        CATransaction.setAnimationDuration(1.0 / 30)
        for (bar, v) in zip(bars, values) {
            bar.transform = CATransform3DMakeScale(1, CGFloat(0.18 + 0.82 * min(1, max(0, v))), 1)
        }
        CATransaction.commit()
    }

    private func resetTransforms() {
        CATransaction.begin(); CATransaction.setDisableActions(true)
        bars.forEach { $0.transform = CATransform3DIdentity }
        CATransaction.commit()
    }

    deinit {
        timer?.invalidate()
        // NSView se uvolňuje na hlavním vlákně.
        if counted, let app = AppDelegate.shared as AppDelegate? { app.equalizerViewers.value -= 1 }
    }
}

struct ArtworkView: View {
    var image: NSImage?
    var size: CGFloat
    var corner: CGFloat
    var body: some View {
        Group {
            if let image {
                Image(nsImage: image).resizable().aspectRatio(contentMode: .fill)
            } else {
                ZStack {
                    LinearGradient(colors: [.purple, .blue], startPoint: .topLeading, endPoint: .bottomTrailing)
                    Image(systemName: "music.note").font(.system(size: size * 0.45)).foregroundStyle(.white.opacity(0.8))
                }
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: corner, style: .continuous))
    }
}

// MARK: - Otevřený výřez

struct ExpandedView: View {
    @EnvironmentObject var model: NotchModel
    @EnvironmentObject var battery: BatteryMonitor
    @EnvironmentObject var mic: MicCameraMonitor
    @EnvironmentObject var l: L10n
    @AppStorage("micCamera") private var micCamera = true

    var body: some View {
        VStack(spacing: 0) {
            header.frame(height: max(model.notchSize.height, 30))
            ZStack {
                switch model.tab {
                case .home: HomeView()
                case .tasks: TasksView()
                case .agents: AgentsView()
                case .transit: TransitView()
                case .clipboard: ClipboardView()
                case .timer: TimerView()
                case .shelf: ShelfView()
                case .note: NoteView()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(.horizontal, 16)
            .padding(.top, 6)
            .padding(.bottom, model.showUsageRow ? 4 : 16)

            if model.showUsageRow {
                UsageRow().frame(height: 18).padding(.horizontal, 24).padding(.bottom, 10)
            }
        }
        .foregroundStyle(.white)
    }

    /// Šířka jedné ikony záložky: všechny se musí vejít vlevo od výřezu (jinak by poslední zajela pod kameru).
    nonisolated static func tabWidth(count: Int, open: CGFloat, notch: CGFloat) -> CGFloat {
        let n = CGFloat(max(count, 1))
        let room = (open - notch) / 2 - 14 - 4          // odsazení zleva a malá mezera před výřezem
        return min(28, max(18, ((room - (n - 1) * 3) / n).rounded(.down)))
    }

    private var header: some View {
        HStack(spacing: 0) {
            HStack(spacing: 3) {
                let tabWidth = Self.tabWidth(count: model.visibleTabs.count, open: model.openSize.width, notch: model.notchSize.width)
                ForEach(model.visibleTabs) { tab in
                    Button { withAnimation(.snappy) { model.tab = tab } } label: {
                        Image(systemName: tab.symbol)
                            .font(.system(size: 12, weight: .semibold))
                            .frame(width: tabWidth, height: 22)
                            .background(model.tab == tab ? Color.white.opacity(0.16) : .clear, in: Capsule())
                            .foregroundStyle(model.tab == tab ? .white : .gray)
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .onHover { model.hoverTab(tab, inside: $0) }
                    .help(l.t("tab.\(tab.rawValue)"))
                }
            }
            .padding(.leading, 14)
            .frame(maxWidth: .infinity, alignment: .leading)

            Color.clear.frame(width: model.notchSize.width)

            HStack(spacing: 10) {
                if let toast = model.toast {
                    Text(toast).font(.caption.weight(.semibold)).lineLimit(1).foregroundStyle(.orange)
                        .help(toast)          // delší zpráva se do hlavičky nevejde – celá je v nápovědě
                        .transition(.opacity)
                } else if battery.hasBattery {
                    HStack(spacing: 4) {
                        Text("\(battery.level) %").font(.caption2.monospacedDigit())
                        Image(systemName: battery.symbol)
                            .symbolRenderingMode(.palette)
                            .foregroundStyle(battery.level < 20 && !battery.onAC ? .red : (battery.isCharging ? .green : .white), .gray)
                    }
                    .foregroundStyle(.gray)
                }
                // Když něco poslouchá (nebo je mikrofon ztlumený): ztlumit / zapnout jedním klikem.
                if micCamera && (mic.micInUse || mic.muted) {
                    Button { AppDelegate.shared.toggleMicMute() } label: {
                        Image(systemName: mic.muted ? "mic.slash.fill" : "mic.fill")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(mic.muted ? Theme.danger : Theme.amber)
                    }
                    .buttonStyle(.plain)
                    .help(MicLeading.help(mic, l))
                }
                Button { AppDelegate.shared.showPalette() } label: {
                    Image(systemName: "command").font(.system(size: 11, weight: .semibold)).foregroundStyle(.gray)
                }
                .buttonStyle(.plain)
                .help(l.t("menu.palette") + "  ⌥⌘K")
                Button { AppDelegate.shared.openSettings() } label: {
                    Image(systemName: "gearshape.fill").font(.system(size: 12)).foregroundStyle(.gray)
                }
                .buttonStyle(.plain)
                .help(l.t("menu.settings"))
            }
            .padding(.trailing, 14)
            .frame(maxWidth: .infinity, alignment: .trailing)
        }
    }
}

// MARK: - Patička: limity Claude Code / Codex

struct UsageRow: View {
    @EnvironmentObject var usage: UsageMonitor
    @EnvironmentObject var l: L10n

    var body: some View {
        HStack(spacing: 18) {
            group("Claude", usage.claude, status: usage.claudeStatus)
            group("Codex", usage.codex, status: usage.codex.isEmpty ? "usage.noData" : nil)
            Spacer(minLength: 0)
        }
        .font(.system(size: 10, weight: .medium))
        .foregroundStyle(.gray)
        .contentShape(Rectangle())
        .onTapGesture {
            if usage.claude.isEmpty && usage.claudeStatus != nil && usage.claudeStatus != "usage.waitLimits" {
                AppDelegate.shared.openSetup()
            } else {
                usage.refresh()
            }
        }
        .help(usage.claude.isEmpty ? l.t("usage.clickSetup") : l.t("usage.refresh"))
    }

    private func group(_ name: String, _ limits: [UsageMonitor.Limit], status: String?) -> some View {
        HStack(spacing: 8) {
            Text(name).foregroundStyle(.white.opacity(0.8))
            if limits.isEmpty {
                Text(l.t(status ?? "usage.noData"))
            } else {
                ForEach(limits) { lim in
                    HStack(spacing: 4) {
                        Text(lim.label)
                        ZStack(alignment: .leading) {
                            Capsule().fill(Color.white.opacity(0.15))
                            Capsule().fill(color(lim.usedPercent)).frame(width: 46 * max(0, 100 - min(lim.usedPercent, 100)) / 100)
                        }
                        .frame(width: 46, height: 5)
                        Text(l.t("usage.left", Int(max(0, 100 - lim.usedPercent).rounded())))
                            .monospacedDigit()
                        if let at = usage.forecast(name, lim) {                // při tomhle tempu dojde dřív, než se obnoví
                            HStack(spacing: 2) {
                                Image(systemName: "hourglass")
                                Text(UsageMonitor.shortTime(at, locale: l.locale)).monospacedDigit()
                            }
                            .foregroundStyle(.orange)
                        }
                    }
                    .help([lim.resetsAt.map { l.t("usage.resets", $0.formatted(.dateTime.weekday(.abbreviated).hour().minute().locale(l.locale))) },
                           usage.forecast(name, lim).map { l.t("usage.runsOut", UsageMonitor.shortTime($0, locale: l.locale)) }]
                        .compactMap { $0 }.joined(separator: " · "))
                }
            }
        }
    }

    /// Barva podle zbývající části: hodně = zelená, málo = oranžová/červená.
    private func color(_ used: Double) -> Color { used >= 90 ? .red : used >= 70 ? .orange : .green }
}

// MARK: - Domů: hudba + dnešek

struct HomeView: View {
    var body: some View {
        HStack(spacing: 16) {
            NowPlayingView().frame(width: 300)
            Divider().overlay(Color.white.opacity(0.15))
            TodayAgenda().frame(maxWidth: .infinity)
        }
    }
}

struct NowPlayingView: View {
    @EnvironmentObject var media: MediaController
    @EnvironmentObject var l: L10n

    var body: some View {
        if media.source == nil {
            VStack(spacing: 8) {
                Image(systemName: "music.note.list").font(.system(size: 26)).foregroundStyle(.gray)
                Text(l.t("media.nothing")).font(.headline)
                Text(l.t("media.hint")).font(.caption).foregroundStyle(.gray)
                HStack {
                    Button(l.t("media.openMusic")) { media.openPlayer(.music) }
                    Button(l.t("media.openSpotify")) { media.openPlayer(.spotify) }
                }
                .controlSize(.small)
            }
        } else {
            HStack(spacing: 12) {
                ArtworkView(image: media.artwork, size: 96, corner: 14)
                    .shadow(color: .black.opacity(0.4), radius: 6)
                    .scaleEffect(media.isPlaying ? 1 : 0.92)
                    .animation(.spring, value: media.isPlaying)
                VStack(alignment: .leading, spacing: 5) {
                    Text(media.title).font(.headline).lineLimit(1)
                    Text(media.artist).font(.subheadline).foregroundStyle(.gray).lineLimit(1)
                    ProgressBar(position: media.position, duration: media.duration) { media.seek(to: $0) }
                    HStack(spacing: 16) {
                        controlButton("backward.fill", label: l.t("media.previous")) { media.previous() }
                        controlButton(media.isPlaying ? "pause.fill" : "play.fill", size: 22, label: l.t(media.isPlaying ? "media.pause" : "media.play")) { media.playPause() }
                        controlButton("forward.fill", label: l.t("media.next")) { media.next() }
                    }
                    .frame(maxWidth: .infinity)
                }
            }
        }
    }

    private func controlButton(_ symbol: String, size: CGFloat = 16, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: size)).frame(width: 30, height: 28).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(label).accessibilityLabel(label)
    }
}

struct ProgressBar: View {
    var position: Double
    var duration: Double
    var onSeek: (Double) -> Void

    var body: some View {
        VStack(spacing: 2) {
            GeometryReader { geo in
                let f = duration > 0 ? min(max(position / duration, 0), 1) : 0
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.white.opacity(0.2))
                    Capsule().fill(Color.white).frame(width: geo.size.width * f)
                }
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0).onEnded { v in
                    guard duration > 0 else { return }
                    onSeek(min(max(v.location.x / geo.size.width, 0), 1) * duration)
                })
            }
            .frame(height: 5)
            HStack {
                Text(Self.fmt(position)); Spacer(); Text("-" + Self.fmt(max(duration - position, 0)))
            }
            .font(.caption2.monospacedDigit())
            .foregroundStyle(.gray)
        }
    }

    static func fmt(_ s: Double) -> String {
        let t = Int(s.isFinite ? s : 0)
        return String(format: "%d:%02d", t / 60, t % 60)
    }
}

/// Dnešek: datum, jmeniny, události a počet úkolů.
struct TodayAgenda: View {
    @EnvironmentObject var l: L10n
    @EnvironmentObject var events: EventService
    @EnvironmentObject var model: NotchModel
    @EnvironmentObject var contacts: ContactsService
    @EnvironmentObject var weather: WeatherService
    @EnvironmentObject var power: ElectricityPrices
    @EnvironmentObject var parcels: ParcelTracker
    @AppStorage("powerEnabled") private var powerEnabled = false
    @AppStorage("showNameDays") private var showNameDays = true
    @AppStorage("contactsOccasions") private var contactsOccasions = true
    @AppStorage("agendaDays") private var agendaDays = 1

    /// Kolik dnešních událostí se vejde: každý informační řádek navíc (výročí, výstraha, elektřina, zásilka) jednu ubere.
    nonisolated static func eventLimit(extraLines: Int) -> Int { max(1, 4 - max(0, extraLines)) }

    private func extraLines(_ now: Date) -> Int {
        (contactsOccasions && !contacts.upcoming.isEmpty ? 1 : 0) + (weather.warnings.isEmpty ? 0 : 1)
            + (powerEnabled && power.cheapest(now: now) != nil ? 1 : 0) + (parcels.visible(now: now).isEmpty ? 0 : 1)
    }

    @ViewBuilder private func todayList(_ now: Date) -> some View {
        let all = events.todayEvents
        let list = all.prefix(agendaDays > 1 ? 20 : Self.eventLimit(extraLines: extraLines(now)))
        if list.isEmpty {
            Text(l.t("cal.noEvents")).font(.caption).foregroundStyle(.gray).padding(.top, 4)
        }
        ForEach(Array(list), id: \.calendarItemIdentifier) { e in EventRow(event: e, now: now) }
        if all.count > list.count {
            Text(l.t("cal.moreEvents", all.count - list.count)).font(.system(size: 10)).foregroundStyle(.gray)
        }
    }

    /// Dny (začátky dne) od zítřka, ve kterých je nějaká událost nebo připomínka.
    private func upcomingDays(_ now: Date) -> [Date] {
        let cal = Calendar.current
        let start = cal.startOfDay(for: now)
        return (1..<max(2, agendaDays)).compactMap { cal.date(byAdding: .day, value: $0, to: start) }
            .filter { !eventsOn($0).isEmpty || !remindersOn($0).isEmpty }
    }

    private func eventsOn(_ day: Date) -> [EKEvent] {
        events.upcomingEvents.filter { Calendar.current.isDate($0.startDate, inSameDayAs: day) }
    }

    private func remindersOn(_ day: Date) -> [EKReminder] {
        events.upcoming.filter { EventService.due($0).map { Calendar.current.isDate($0, inSameDayAs: day) } ?? false }
    }

    private func dayGroup(_ day: Date, now: Date) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(Calendar.current.isDateInTomorrow(day) ? l.t("occ.tomorrow").capitalized
                 : day.formatted(.dateTime.weekday(.wide).day().month().locale(l.locale)).capitalized)
                .font(.system(size: 10.5, weight: .semibold)).foregroundStyle(.orange)
                .padding(.top, 2)
            ForEach(eventsOn(day), id: \.calendarItemIdentifier) { e in EventRow(event: e, now: now) }
            ForEach(remindersOn(day), id: \.calendarItemIdentifier) { r in
                HStack(spacing: 8) {
                    Image(systemName: "circle").font(.system(size: 11))
                        .foregroundStyle(Color(nsColor: r.calendar?.color ?? .systemOrange)).frame(width: 3)
                        .padding(.horizontal, 2)
                    Text(r.title ?? "").font(.system(size: 12)).lineLimit(1)
                    if let d = EventService.due(r), r.dueDateComponents?.hour != nil {
                        Text(d.formatted(.dateTime.hour().minute().locale(l.locale))).font(.system(size: 10)).foregroundStyle(.gray)
                    }
                }
            }
        }
    }

    var body: some View {
        TimelineView(.periodic(from: .now, by: 30)) { ctx in
            let now = ctx.date
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(now.formatted(.dateTime.weekday(.wide).locale(l.locale)).capitalized)
                        .font(.headline).foregroundStyle(.orange)
                    Text(now.formatted(.dateTime.day().month(.wide).locale(l.locale)))
                        .font(.headline)
                    Spacer()
                    if let t = weather.temperature {
                        HStack(spacing: 4) {
                            Image(systemName: WeatherService.symbol(for: weather.code)).symbolRenderingMode(.multicolor)
                            Text("\(Int(t.rounded())) °C").monospacedDigit()
                        }
                        .font(.system(size: 13, weight: .medium, design: .rounded))
                        .help("\(weather.place.name): \(Int((weather.low ?? 0).rounded()))–\(Int((weather.high ?? 0).rounded())) °C")
                    }
                    Text(now.formatted(.dateTime.hour().minute().locale(l.locale)))
                        .font(.system(size: 13, weight: .medium, design: .rounded).monospacedDigit()).foregroundStyle(.gray)
                }
                if showNameDays { nameDayLine(now) }
                if contactsOccasions, let o = contacts.upcoming.first { occasionLine(o, more: contacts.upcoming.count - 1) }
                if let w = weather.warnings.first { WarningLine(warning: w, more: weather.warnings.count - 1) }
                if powerEnabled, let w = power.cheapest(now: now) { PowerLine(window: w, now: now) }
                if let first = parcels.visible(now: now).first { ParcelLine(parcel: first, more: parcels.visible(now: now).count - 1) }

                if !events.eventsAccess || !events.remindersAccess {
                    Spacer(minLength: 0)
                    Button(l.t("cal.grant")) { events.requestAccess() }.controlSize(.small)
                    Spacer(minLength: 0)
                } else {
                    if agendaDays > 1 {
                        ScrollView {
                            VStack(alignment: .leading, spacing: 6) {
                                todayList(now)
                                ForEach(upcomingDays(now), id: \.self) { day in dayGroup(day, now: now) }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .scrollIndicators(.never)
                    } else {
                        todayList(now)
                        Spacer(minLength: 0)
                    }
                    let open = events.overdue.count + events.today.count
                    Button { model.tab = .tasks } label: {
                        Label(events.overdue.isEmpty ? l.t("cal.tasksToday", open) : l.t("cal.tasksSplit", events.today.count, events.overdue.count),
                              systemImage: "checklist")
                            .font(.caption).foregroundStyle(events.overdue.isEmpty ? .gray : .orange)
                    }
                    .buttonStyle(.plain)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
    }

    /// „ve středu“ / „on Wednesday“ – samotný název dne by dal „Jana má středa svátek“.
    static func onWeekday(_ date: Date, czech: Bool, calendar: Calendar = .current) -> String {
        if czech {
            let days = ["v neděli", "v pondělí", "v úterý", "ve středu", "ve čtvrtek", "v pátek", "v sobotu"]
            return days[(calendar.component(.weekday, from: date) - 1) % 7]
        }
        return "on " + date.formatted(.dateTime.weekday(.wide).locale(Locale(identifier: "en_US")))
    }

    /// „🎂 Jana Nováková má dnes narozeniny (30)“ / „🎉 Zítra má svátek Petr Svoboda“
    private func occasionLine(_ o: ContactsService.Occasion, more: Int) -> some View {
        let cal = Calendar.current
        let when: String = cal.isDateInToday(o.date) ? l.t("occ.today")
            : cal.isDateInTomorrow(o.date) ? l.t("occ.tomorrow")
            : Self.onWeekday(o.date, czech: l.isCzech, calendar: cal)
        let text: String = o.kind == .birthday
            ? l.t("occ.birthday", o.name, when) + (o.age.map { " (\($0))" } ?? "")
            : l.t("occ.nameday", o.name, when)
        return HStack(spacing: 4) {
            Text(o.kind == .birthday ? "🎂" : "🎉")
            Text(text).foregroundStyle(cal.isDateInToday(o.date) ? .white : .gray)
            if more > 0 { Text("+\(more)").foregroundStyle(.gray) }
        }
        .font(.caption).lineLimit(1)
        .help(contacts.upcoming.map { "\($0.kind == .birthday ? "🎂" : "🎉") \($0.name) – \($0.date.formatted(.dateTime.weekday(.wide).day().month().locale(l.locale)))" }.joined(separator: "\n"))
    }

    @ViewBuilder private func nameDayLine(_ now: Date) -> some View {
        HStack(spacing: 10) {
            if let h = CzechCalendar.holiday(on: now) {
                Label(l.isCzech ? h.cs : h.en, systemImage: "flag.fill").foregroundStyle(.red)
            } else if let name = CzechCalendar.nameDay(for: now) {
                Label(l.t("cal.nameday", name), systemImage: "gift.fill")
            }
            if let next = CzechCalendar.nextHoliday(after: now) {
                let days = Calendar.current.dateComponents([.day], from: Calendar.current.startOfDay(for: now), to: next.date).day ?? 0
                Text(l.t("cal.nextHoliday", next.date.formatted(.dateTime.day().month(.abbreviated).locale(l.locale)), days))
                    .foregroundStyle(.gray)
                    .help(l.isCzech ? next.cs : next.en)
            }
        }
        .font(.caption).lineLimit(1)
    }
}

struct EventRow: View {
    let event: EKEvent
    let now: Date
    @EnvironmentObject var l: L10n

    var body: some View {
        HStack(spacing: 8) {
            Capsule().fill(Color(nsColor: event.calendar?.color ?? .systemBlue)).frame(width: 3, height: 26)
            VStack(alignment: .leading, spacing: 1) {
                Text(event.title ?? "").font(.system(size: 12, weight: .medium)).lineLimit(1)
                Text(timeText).font(.system(size: 10)).foregroundStyle(.gray)
            }
            Spacer(minLength: 4)
            if let link = EventService.meetingLink(event) {
                Button(l.t("meeting.join")) { NSWorkspace.shared.open(link) }
                    .buttonStyle(.borderedProminent).controlSize(.mini).tint(.blue)
            }
        }
    }

    private var timeText: String {
        if event.isAllDay { return l.t("cal.allDay") }
        let s = event.startDate.formatted(.dateTime.hour().minute().locale(l.locale))
        let e = event.endDate.formatted(.dateTime.hour().minute().locale(l.locale))
        if event.startDate <= now && event.endDate > now { return "\(s)–\(e) · " + l.t("meeting.ongoing") }
        return "\(s)–\(e)"
    }
}

/// „⚡ Nejlevnější proud 13:00–15:00 · 1,05 Kč/kWh · teď 2,31“
struct PowerLine: View {
    let window: ElectricityPrices.Window
    let now: Date
    @EnvironmentObject var power: ElectricityPrices
    @EnvironmentObject var rates: ExchangeRates
    @EnvironmentObject var l: L10n

    var body: some View {
        let rate = rates.sheet?.rates["EUR"]?.perUnit
        // Cena „teď“ jen když se vejde – jinak by se zkrátil hlavní údaj. V nápovědě je vždy.
        ViewThatFits(in: .horizontal) {
            line(rate, withNow: true)
            line(rate, withNow: false)
        }
        .font(.caption).lineLimit(1)
        .help(help(rate))
    }

    private func line(_ rate: Double?, withNow: Bool) -> some View {
        HStack(spacing: 4) {
            Image(systemName: "bolt.fill").foregroundStyle(Theme.amber)
            Text(l.t("power.cheapest", window.hours, ElectricityPrices.span(window, now: now, l: l)))
            Text(ElectricityPrices.text(window.average, rate: rate, locale: l.locale)).foregroundStyle(Theme.amber)
            if withNow, let c = power.current(now: now) {
                Text(l.t("power.now", ElectricityPrices.text(c, rate: rate, locale: l.locale, unit: false))).foregroundStyle(.gray)
            }
        }
    }

    private func help(_ rate: Double?) -> String {
        var lines: [String] = []
        if let c = power.current(now: now) {
            lines.append(l.t("power.now", ElectricityPrices.text(c, rate: rate, locale: l.locale)))
        }
        let today = ExchangeRates.day(now), tomorrow = ExchangeRates.day(now.addingTimeInterval(24 * 3600))
        for (day, label) in [(today, l.t("occ.today")), (tomorrow, l.t("occ.tomorrow"))] {
            guard let d = power.days[day], let lo = d.slots.min(by: { $0.price < $1.price }),
                  let hi = d.slots.max(by: { $0.price < $1.price }) else { continue }
            lines.append(l.t("power.range", label.capitalized,
                             ElectricityPrices.text(lo.price, rate: rate, locale: l.locale), ElectricityPrices.time(lo.start),
                             ElectricityPrices.text(hi.price, rate: rate, locale: l.locale), ElectricityPrices.time(hi.start)))
        }
        lines.append(l.t("power.source"))
        return lines.joined(separator: "\n")
    }
}

/// „📦 boty · Zásilkovna: k vyzvednutí do 14. 12. +1“ – klik otevře stránku zásilky.
struct ParcelLine: View {
    let parcel: ParcelTracker.Parcel
    let more: Int
    @EnvironmentObject var parcels: ParcelTracker
    @EnvironmentObject var l: L10n

    var body: some View {
        Button { NSWorkspace.shared.open(parcel.carrier.webURL(parcel.number, czech: l.isCzech)) } label: {
            HStack(spacing: 4) {
                Image(systemName: parcel.phase.symbol)
                    .foregroundStyle(parcel.phase == .ready || parcel.phase == .outForDelivery ? Theme.amber
                                     : parcel.phase == .delivered ? Theme.success : .gray)
                Text(parcel.label ?? parcel.carrier.name)
                Text(ParcelTracker.describe(parcel, l: l)).foregroundStyle(parcel.phase == .ready ? .white : .gray)
                if more > 0 { Text("+\(more)").foregroundStyle(.gray) }
            }
            .font(.caption).lineLimit(1)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(parcels.visible().map { "\($0.title): \(ParcelTracker.describe($0, l: l))" }.joined(separator: "\n"))
    }
}

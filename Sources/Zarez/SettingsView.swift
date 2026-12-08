import SwiftUI
import ServiceManagement
import ApplicationServices
import EventKit

/// Sdílený výběr stránky (aby šlo otevřít nastavení rovnou na konkrétní stránce).
final class SettingsNav: ObservableObject {
    @Published var page: SettingsView.Page = .general
    @Published var scrollTarget: String?
}

/// Nastavení ve stylu Nastavení systému: postranní panel s barevnými ikonami a stránky.
struct SettingsView: View {
    enum Page: String, CaseIterable, Identifiable {
        case general, notch, zarek, calendar, places, clipboard, focus, limits, shortcuts, about
        var id: String { rawValue }
        var icon: String {
            switch self {
            case .general: return "gearshape.fill"
            case .notch: return "rectangle.topthird.inset.filled"
            case .zarek: return "moon.stars.fill"
            case .calendar: return "calendar"
            case .places: return "cloud.sun.fill"
            case .clipboard: return "doc.on.clipboard.fill"
            case .focus: return "timer"
            case .limits: return "gauge.with.dots.needle.67percent"
            case .shortcuts: return "command"
            case .about: return "info.circle.fill"
            }
        }
        var color: Color {
            switch self {
            case .general: return .gray
            case .notch: return .orange
            case .zarek: return Color(red: 0.52, green: 0.4, blue: 0.82)
            case .calendar: return .red
            case .places: return .teal
            case .clipboard: return .blue
            case .focus: return .mint
            case .limits: return .purple
            case .shortcuts: return .indigo
            case .about: return .secondary
            }
        }
    }

    @EnvironmentObject var l: L10n
    @EnvironmentObject var nav: SettingsNav
    private var page: Page { nav.page }

    var body: some View {
        HStack(spacing: 0) {
            sidebar
            Divider()
            VStack(alignment: .leading, spacing: 0) {
                header
                ScrollViewReader { proxy in
                ScrollView {
                    Group {
                        switch page {
                        case .general: GeneralPage()
                        case .notch: NotchPage()
                        case .zarek: ZarekPage()
                        case .calendar: CalendarPage()
                        case .places: PlacesPage()
                        case .clipboard: ClipboardPage()
                        case .focus: FocusPage()
                        case .limits: LimitsPage()
                        case .shortcuts: ShortcutsPage()
                        case .about: AboutPage()
                        }
                    }
                    .padding(.horizontal, 24)
                    .padding(.bottom, 24)
                }
                .onChange(of: nav.scrollTarget) { _, t in scroll(proxy, t) }
                .onAppear { scroll(proxy, nav.scrollTarget) }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(Color(nsColor: .windowBackgroundColor))
        }
        .frame(width: 780, height: 560)
        .toggleStyle(.switch)
        .controlSize(.regular)
    }

    private func scroll(_ proxy: ScrollViewProxy, _ target: String?) {
        guard let target else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
            withAnimation { proxy.scrollTo(target, anchor: .top) }
            nav.scrollTarget = nil
        }
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 8) {
                Image(systemName: "rectangle.topthird.inset.filled")
                    .font(.system(size: 15, weight: .bold)).foregroundStyle(.orange)
                Text("Zářez").font(.system(size: 17, weight: .bold, design: .rounded))
            }
            .padding(.horizontal, 10)
            .padding(.top, 38)
            .padding(.bottom, 14)

            ForEach(Page.allCases) { p in
                Button { withAnimation(.snappy(duration: 0.2)) { nav.page = p } } label: {
                    HStack(spacing: 9) {
                        IconTile(symbol: p.icon, color: p.color, size: 22)
                        Text(l.t("page.\(p.rawValue)")).font(.system(size: 13))
                        Spacer()
                    }
                    .padding(.horizontal, 8).padding(.vertical, 5)
                    .background(RoundedRectangle(cornerRadius: 7).fill(page == p ? Color.accentColor.opacity(0.9) : .clear))
                    .foregroundStyle(page == p ? .white : .primary)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            Spacer()
            Button { AppDelegate.shared.openSetup() } label: {
                Label(l.t("menu.setup"), systemImage: "wand.and.stars").font(.system(size: 12))
            }
            .buttonStyle(.plain).foregroundStyle(.secondary)
            .padding(10)
        }
        .padding(.horizontal, 10)
        .frame(width: 210)
        .background(.thinMaterial)
    }

    private var header: some View {
        HStack(spacing: 14) {
            IconTile(symbol: page.icon, color: page.color, size: 44)
            VStack(alignment: .leading, spacing: 2) {
                Text(l.t("page.\(page.rawValue)")).font(.system(size: 22, weight: .bold))
                Text(l.t("page.\(page.rawValue).sub")).font(.callout).foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 24)
        .padding(.top, 40)
        .padding(.bottom, 14)
    }
}

// MARK: - Stavební prvky

struct IconTile: View {
    let symbol: String
    let color: Color
    let size: CGFloat
    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: size * 0.5, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: size, height: size)
            .background(RoundedRectangle(cornerRadius: size * 0.24, style: .continuous).fill(color.gradient))
    }
}

/// Zaoblená karta se skupinou řádků oddělených čarou.
struct Card<Content: View>: View {
    var title: String?
    @ViewBuilder var content: Content
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let title {
                Text(title.uppercased()).font(.system(size: 10.5, weight: .semibold)).foregroundStyle(.secondary)
                    .padding(.leading, 4)
            }
            VStack(spacing: 0) {
                _VariadicView.Tree(DividedLayout()) { content }
            }
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.primary.opacity(0.045)))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(Color.primary.opacity(0.07)))
        }
        .padding(.top, 10)
    }
}

private struct DividedLayout: _VariadicView_MultiViewRoot {
    func body(children: _VariadicView.Children) -> some View {
        let last = children.last?.id
        ForEach(children) { child in
            child.padding(.horizontal, 14).padding(.vertical, 10)
                .frame(maxWidth: .infinity, alignment: .leading)
            if child.id != last { Divider().padding(.leading, 14) }
        }
    }
}

/// Řádek: nadpis + popisek vlevo, ovládací prvek vpravo.
struct Row<Trailing: View>: View {
    let title: String
    var detail: String?
    /// Široký ovládací prvek (segmenty, textové pole s tlačítky) jde pod text, zarovnaný vpravo –
    /// vedle něj by popis zbyl na úzký sloupec o třech čtyřech řádcích.
    var stacked = false
    @ViewBuilder var trailing: Trailing
    var body: some View {
        if stacked {
            VStack(alignment: .leading, spacing: 8) {
                text
                HStack(spacing: 8) { Spacer(minLength: 0); trailing }
            }
        } else {
            HStack(alignment: .center, spacing: 12) {
                text
                Spacer(minLength: 12)
                trailing
            }
        }
    }

    private var text: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
            if let detail { Text(detail).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
        }
    }
}

struct ToggleRow: View {
    let title: String
    var detail: String?
    @Binding var isOn: Bool
    var body: some View {
        // Název jde i do přepínače (schovaný): VoiceOver ho pak přečte, ne jen „přepínač“.
        Row(title: title, detail: detail) { Toggle(title, isOn: $isOn).labelsHidden() }
    }
}

struct StatusBadge: View {
    let ok: Bool
    let okText: String
    /// Co ukázat, když to v pořádku není (jinak nic – řádek by vypadal nedodělaně).
    var offText: String? = nil
    var body: some View {
        if ok {
            Label(okText, systemImage: "checkmark.circle.fill").foregroundStyle(.green).font(.callout.weight(.medium))
        } else if let offText {
            Label(offText, systemImage: "circle.dashed").foregroundStyle(.secondary).font(.callout)
        }
    }
}

// MARK: - Stránky

private struct GeneralPage: View {
    @EnvironmentObject var l: L10n
    @AppStorage("haptics") private var haptics = true
    @AppStorage("liveActivity") private var liveActivity = true
    @AppStorage("hoverDelay") private var hoverDelay = 0.12
    @State private var launchAtLogin = SMAppService.mainApp.status == .enabled

    var body: some View {
        Card(title: l.t("settings.language")) {
            HStack(spacing: 10) {
                langTile(.system, flag: "🖥️", name: l.t("settings.lang.system"))
                langTile(.cs, flag: "🇨🇿", name: "Čeština")
                langTile(.en, flag: "🇬🇧", name: "English")
            }
        }
        Card {
            ToggleRow(title: l.t("settings.launchAtLogin"), isOn: $launchAtLogin)
                .onChange(of: launchAtLogin) { _, on in
                    do { if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() } }
                    catch { launchAtLogin = SMAppService.mainApp.status == .enabled }
                }
            ToggleRow(title: l.t("settings.haptics"), isOn: $haptics)
            ToggleRow(title: l.t("settings.liveActivity"), detail: l.t("settings.liveActivityDetail"), isOn: $liveActivity)
            Row(title: l.t("settings.hoverDelay")) {
                Slider(value: Binding(get: { hoverDelay }, set: { hoverDelay = ($0 * 20).rounded() / 20 }), in: 0...1).frame(width: 160)
                Text(hoverDelay.formatted(.number.precision(.fractionLength(2)).locale(l.locale)) + " s").monospacedDigit().foregroundStyle(.secondary).frame(width: 50)
            }
        }
    }

    private func langTile(_ lang: AppLanguage, flag: String, name: String) -> some View {
        let selected = l.language == lang
        return Button { l.language = lang } label: {
            VStack(spacing: 6) {
                Text(flag).font(.system(size: 28))
                Text(name).font(.callout.weight(selected ? .semibold : .regular))
            }
            .frame(maxWidth: .infinity).padding(.vertical, 12)
            .background(RoundedRectangle(cornerRadius: 10).fill(selected ? Color.accentColor.opacity(0.15) : Color.primary.opacity(0.03)))
            .overlay(RoundedRectangle(cornerRadius: 10).stroke(selected ? Color.accentColor : Color.primary.opacity(0.08), lineWidth: selected ? 2 : 1))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

private struct NotchPage: View {
    @EnvironmentObject var l: L10n
    @EnvironmentObject var model: NotchModel
    @AppStorage("hoverTabs") private var hoverTabs = true
    @AppStorage("displayChoice") private var displayChoice = "auto"
    @AppStorage("pillMode") private var pillMode = "always"
    @AppStorage("batteryNotices") private var batteryNotices = true
    @AppStorage("headphoneNotices") private var headphoneNotices = true
    @AppStorage("liveEqualizer") private var liveEqualizer = false
    @AppStorage("shelfDownloads") private var shelfDownloads = false
    @AppStorage("micCamera") private var micCamera = true

    var body: some View {
        Card {
            ToggleRow(title: l.t("settings.hoverTabs"), detail: l.t("settings.hoverTabs.detail"), isOn: $hoverTabs)
        }
        Color.clear.frame(height: 0).id("shelf")
        Card(title: l.t("tab.shelf")) {
            ToggleRow(title: l.t("shelf.downloads"), detail: l.t("shelf.downloadsDetail"), isOn: $shelfDownloads)
        }
        Color.clear.frame(height: 0).id("notices")
        Card(title: l.t("notice.title")) {
            ToggleRow(title: l.t("notice.battery"), detail: l.t("notice.battery.detail"), isOn: $batteryNotices)
            ToggleRow(title: l.t("notice.headphones"), detail: l.t("notice.headphones.detail"), isOn: $headphoneNotices)
            ToggleRow(title: l.t("notice.eq"), detail: l.t("notice.eq.detail"), isOn: $liveEqualizer)
            ToggleRow(title: l.t("mic.setting"), detail: l.t("mic.settingDetail"), isOn: $micCamera)
        }
        Card(title: l.t("display.title")) {
            Row(title: l.t("display.which")) {
                Picker(l.t("display.which"), selection: $displayChoice) {
                    Text(l.t("display.auto")).tag("auto")
                    Text(l.t("display.main")).tag("main")
                    Text(l.t("display.mouse")).tag("mouse")
                }
                .labelsHidden().fixedSize()
            }
            Row(title: l.t("display.pill"), detail: l.t("display.pillDetail"), stacked: true) {
                Picker(l.t("display.pill"), selection: $pillMode) {
                    Text(l.t("display.pillAlways")).tag("always")
                    Text(l.t("display.pillActivity")).tag("activity")
                }
                .pickerStyle(.segmented).labelsHidden().frame(width: 230)
            }
        }
        Card(title: l.t("settings.tabs")) {
            ForEach(Array(model.tabOrder.enumerated()), id: \.element) { i, tab in
                HStack(spacing: 10) {
                    IconTile(symbol: tab.symbol, color: model.hiddenTabs.contains(tab) ? .gray : .orange, size: 24)
                    Text(l.t("tab.\(tab.rawValue)"))
                        .foregroundStyle(model.hiddenTabs.contains(tab) ? .secondary : .primary)
                    Spacer()
                    Button { move(i, -1) } label: { Image(systemName: "chevron.up") }
                        .buttonStyle(.borderless).disabled(i == 0)
                        .help(l.t("settings.moveUp")).accessibilityLabel("\(l.t("settings.moveUp")): \(l.t("tab.\(tab.rawValue)"))")
                    Button { move(i, 1) } label: { Image(systemName: "chevron.down") }
                        .buttonStyle(.borderless).disabled(i == model.tabOrder.count - 1)
                        .help(l.t("settings.moveDown")).accessibilityLabel("\(l.t("settings.moveDown")): \(l.t("tab.\(tab.rawValue)"))")
                    Toggle(l.t("tab.\(tab.rawValue)"), isOn: Binding(
                        get: { !model.hiddenTabs.contains(tab) },
                        set: { on in if on { model.hiddenTabs.remove(tab) } else { model.hiddenTabs.insert(tab) } }
                    )).labelsHidden()
                }
            }
        }
    }

    private func move(_ i: Int, _ d: Int) {
        let j = i + d
        guard model.tabOrder.indices.contains(j) else { return }
        withAnimation(.snappy) { model.tabOrder.swapAt(i, j) }
    }
}

private struct CalendarPage: View {
    @EnvironmentObject var l: L10n
    @EnvironmentObject var events: EventService
    @EnvironmentObject var contacts: ContactsService
    @AppStorage("contactsOccasions") private var contactsOccasions = true
    @AppStorage("showNameDays") private var showNameDays = true
    @AppStorage("meetingLead") private var meetingLead = 10
    @AppStorage("agendaDays") private var agendaDays = 1

    var body: some View {
        Card {
            Row(title: l.t("setup.cal.title"), detail: l.t("setup.cal.text")) {
                if events.eventsAccess && events.remindersAccess {
                    StatusBadge(ok: true, okText: l.t("setup.done"))
                } else {
                    Button(l.t("setup.allow")) { events.requestAccess() }.buttonStyle(.borderedProminent)
                }
            }
        }
        Card {
            Row(title: l.t("contacts.title"), detail: l.t("contacts.text")) {
                if contacts.access {
                    Toggle(l.t("contacts.title"), isOn: $contactsOccasions).labelsHidden()
                } else {
                    Button(l.t("setup.allow")) { contacts.requestAccess() }.buttonStyle(.borderedProminent)
                }
            }
        }
        Card {
            ToggleRow(title: l.t("settings.nameDays"), isOn: $showNameDays)
            Row(title: l.t("agenda.days"), detail: l.t("agenda.days.detail"), stacked: true) {
                Picker(l.t("agenda.days"), selection: $agendaDays) {
                    Text(l.t("agenda.today")).tag(1)
                    Text(l.t("agenda.n", 2)).tag(2)
                    Text(l.t("agenda.n", 3)).tag(3)
                    Text(l.t("agenda.week")).tag(7)
                }
                .pickerStyle(.segmented).labelsHidden().frame(width: 260)
                .onChange(of: agendaDays) { _, _ in events.refresh() }
            }
            Row(title: l.t("settings.meetingLead")) {
                Stepper("\(meetingLead) min", value: $meetingLead, in: 1...60).monospacedDigit()
            }
        }
    }
}

private struct ClipboardPage: View {
    @EnvironmentObject var l: L10n
    @EnvironmentObject var clipboard: ClipboardStore
    @AppStorage("clipboardEnabled") private var clipEnabled = true
    @AppStorage("pasteDirectly") private var pasteDirectly = true
    @State private var axTrusted = AXIsProcessTrusted()
    @State private var confirmClear = false

    var body: some View {
        Card {
            ToggleRow(title: l.t("settings.clipEnabled"), detail: l.t("settings.clip.detail"), isOn: $clipEnabled)
            ToggleRow(title: l.t("settings.pasteDirectly"), isOn: $pasteDirectly)
            if pasteDirectly {
                Row(title: l.t("setup.ax.title"), detail: axTrusted ? nil : l.t("setup.ax.text")) {
                    if axTrusted {
                        StatusBadge(ok: true, okText: l.t("settings.axOK"))
                    } else {
                        Button(l.t("setup.openSettings")) {
                            AppDelegate.shared.setup.grantAccessibility()
                            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { axTrusted = AXIsProcessTrusted() }
                        }
                        .buttonStyle(.borderedProminent)
                    }
                }
            }
        }
        Card(title: l.t("settings.excluded")) {
            ForEach(clipboard.excluded, id: \.self) { id in
                HStack(spacing: 10) {
                    appIcon(id).frame(width: 22, height: 22)
                    Text(appName(id))
                    Spacer()
                    Button { clipboard.excluded.removeAll { $0 == id } } label: {
                        Image(systemName: "minus.circle.fill").foregroundStyle(.secondary)
                    }
                    .buttonStyle(.borderless)
                    .help(l.t("settings.remove")).accessibilityLabel("\(l.t("settings.remove")): \(appName(id))")
                }
            }
            Menu {
                ForEach(runningApps, id: \.self) { id in Button(appName(id)) { clipboard.excluded.append(id) } }
            } label: {
                Label(l.t("settings.addApp"), systemImage: "plus")
            }
            .menuStyle(.borderlessButton).fixedSize()
        }
        Card {
            Row(title: l.t("settings.clearClips")) {
                Button(l.t("clip.delete"), role: .destructive) { confirmClear = true }
                    .confirmationDialog(l.t("clip.clearConfirm"), isPresented: $confirmClear) {
                        Button(l.t("clip.clearYes"), role: .destructive) { clipboard.clearUnpinned() }
                    } message: { Text(l.t("clip.clearConfirmDetail")) }
            }
        }
        .onAppear { axTrusted = AXIsProcessTrusted() }
    }

    private var runningApps: [String] {
        NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular }
            .compactMap(\.bundleIdentifier)
            .filter { !clipboard.excluded.contains($0) && $0 != Bundle.main.bundleIdentifier }
            .sorted { appName($0) < appName($1) }
    }

    private func appName(_ id: String) -> String {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: id)
            .map { FileManager.default.displayName(atPath: $0.path).replacingOccurrences(of: ".app", with: "") } ?? id
    }

    @ViewBuilder private func appIcon(_ id: String) -> some View {
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) {
            Image(nsImage: NSWorkspace.shared.icon(forFile: url.path)).resizable()
        } else {
            Image(systemName: "app")
        }
    }
}

private struct FocusPage: View {
    @EnvironmentObject var l: L10n
    @AppStorage("workMinutes") private var workMinutes = 25
    @AppStorage("breakMinutes") private var breakMinutes = 5
    @AppStorage("focusShortcutOn") private var focusOn = ""
    @AppStorage("focusShortcutOff") private var focusOff = ""

    var body: some View {
        Card {
            Row(title: l.t("settings.work")) { Stepper("\(workMinutes) min", value: $workMinutes, in: 1...120).monospacedDigit() }
            Row(title: l.t("settings.rest")) { Stepper("\(breakMinutes) min", value: $breakMinutes, in: 1...60).monospacedDigit() }
        }
        Card(title: l.t("settings.focusShortcuts")) {
            Row(title: l.t("settings.focusOn")) { TextField("", text: $focusOn).textFieldStyle(.roundedBorder).frame(width: 220).accessibilityLabel(l.t("settings.focusOn")) }
            Row(title: l.t("settings.focusOff")) { TextField("", text: $focusOff).textFieldStyle(.roundedBorder).frame(width: 220).accessibilityLabel(l.t("settings.focusOff")) }
            Text(l.t("settings.focusHint")).font(.caption).foregroundStyle(.secondary)
        }
        ProjectTimeCard()
    }
}

private struct LimitsPage: View {
    @EnvironmentObject var l: L10n
    @AppStorage("agentsEnabled") private var agentsOn = false
    @AppStorage("agentApprovals") private var agentApprovals = true
    @AppStorage("agentInteractions") private var agentInteractions = true
    @AppStorage("agentCelebrate") private var agentCelebrate = true
    @AppStorage("agentReminders") private var agentReminders = true
    @AppStorage("agentReplyMode") private var agentReplyMode = "type"
    @AppStorage("ntfyEnabled") private var ntfyEnabled = false
    @AppStorage("ntfyTopic") private var ntfyTopic = ""
    @AppStorage("ntfyServer") private var ntfyServer = ""
    @AppStorage("ntfyOnDone") private var ntfyOnDone = false
    @State private var ntfyTest: Bool?
    @AppStorage("githubEnabled") private var githubOn = false
    @EnvironmentObject var github: GitHubService
    @EnvironmentObject var agents: SessionStore
    @State private var agentError: String?

    /// Zapnutí přidá háčky do ~/.claude/settings.json (a ~/.codex/hooks.json), vypnutí je zase odebere.
    @State private var cursorOn = HookInstaller.Cursor.isInstalled
    @State private var geminiOn = HookInstaller.Gemini.isInstalled

    private func setAgents(_ on: Bool) {
        do {
            if on {
                try HookInstaller.install()
                if HookInstaller.Codex.isAvailable { try HookInstaller.Codex.install() }
                if HookInstaller.Cursor.isAvailable { try HookInstaller.Cursor.install() }
                if HookInstaller.Gemini.isAvailable { try HookInstaller.Gemini.install() }
            } else {
                try HookInstaller.uninstall()
                try HookInstaller.Codex.uninstall()
                try HookInstaller.Cursor.uninstall()
                try HookInstaller.Gemini.uninstall()
            }
            agentError = nil
            agentsOn = on
            cursorOn = HookInstaller.Cursor.isInstalled
            geminiOn = HookInstaller.Gemini.isInstalled
        } catch {
            agentError = error.localizedDescription
        }
    }
    @EnvironmentObject var usage: UsageMonitor
    @EnvironmentObject var setup: SetupModel
    @AppStorage("usageEnabled") private var usageEnabled = false
    @State private var bridgeOn = UsageMonitor.isBridgeInstalled
    @State private var bridgeError: String?

    var body: some View {
        Card {
            ToggleRow(title: l.t("settings.usageEnabled"), isOn: $usageEnabled)
            if usageEnabled {
                Row(title: l.t(bridgeOn ? "settings.bridgeOn" : "settings.bridge"), detail: l.t("settings.bridgeHint"), stacked: true) {
                    Button(l.t(bridgeOn ? "settings.bridgeOff" : "agents.connect")) {
                        do {
                            if bridgeOn { try UsageMonitor.uninstallBridge() } else { try UsageMonitor.installBridge() }
                            bridgeError = nil
                        } catch {
                            bridgeError = error.localizedDescription
                        }
                        bridgeOn = UsageMonitor.isBridgeInstalled
                        usage.refresh()
                    }
                }
                if let bridgeError { Text(bridgeError).font(.caption).foregroundStyle(.red) }
            }
        }
        .onAppear { setup.refresh(); usage.refresh(); bridgeOn = UsageMonitor.isBridgeInstalled }
        // Limity hned pod přepínačem, který je zapíná – ne až pod kartami agentů.
        if usageEnabled {
            HStack(alignment: .top, spacing: 12) {
                service("Claude", color: .orange, limits: usage.claude, status: usage.claudeStatus,
                        how: l.t("limits.claude.how"))
                service("Codex", color: .blue, limits: usage.codex, status: usage.codex.isEmpty ? "usage.noData" : nil,
                        how: l.t("limits.codex.how"))
            }
            .fixedSize(horizontal: false, vertical: true)
            .padding(.top, 12)
            Text(l.t("settings.usageHint")).font(.caption).foregroundStyle(.secondary).padding(.top, 8)
        }

        Color.clear.frame(height: 0).id("agents")
        Card(title: l.t("agents.settingsTitle")) {
            Row(title: l.t("agents.watch"), detail: l.t("agents.watchDetail")) {
                Toggle(l.t("agents.watch"), isOn: Binding(get: { agentsOn }, set: { setAgents($0) })).labelsHidden()
            }
            if agentsOn {
                if let problem = agents.serverProblem {
                    Row(title: l.t("agents.serverDown", Int(AgentPrefs.port)), detail: l.t("agents.serverDownDetail", problem)) {
                        Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                    }
                }
                ToggleRow(title: l.t("agents.approvals"), detail: l.t("agents.approvalsDetail"), isOn: $agentApprovals)
                ToggleRow(title: l.t("agents.interactions"), detail: l.t("agents.interactionsDetail"), isOn: $agentInteractions)
                ToggleRow(title: l.t("agents.celebrate"), isOn: $agentCelebrate)
                ToggleRow(title: l.t("agents.reminders"), isOn: $agentReminders)
                Row(title: l.t("agents.replyMode"), detail: l.t("agents.replyMode.detail")) {
                    Picker(l.t("agents.replyMode"), selection: $agentReplyMode) {
                        Text(l.t("agents.replyType")).tag("type")
                        Text(l.t("agents.replyBackground")).tag("background")
                    }
                    .labelsHidden().fixedSize()
                }
                Row(title: "Claude Code", detail: HookInstaller.settingsSummary) {
                    StatusBadge(ok: HookInstaller.isInstalled, okText: l.t("agents.hooksOk"), offText: l.t("settings.notConnected"))
                }
                if HookInstaller.Codex.isAvailable {
                    Row(title: "Codex", detail: l.t("agents.codexTrust")) {
                        StatusBadge(ok: HookInstaller.Codex.isInstalled, okText: l.t("agents.hooksOk"))
                    }
                }
                if HookInstaller.Cursor.isAvailable {
                    Row(title: "Cursor", detail: l.t("agents.cursorDetail")) {
                        if cursorOn {
                            StatusBadge(ok: true, okText: l.t("agents.hooksOk"))
                        } else {
                            Button(l.t("agents.connect")) {
                                do { try HookInstaller.Cursor.install(); cursorOn = HookInstaller.Cursor.isInstalled }
                                catch { agentError = error.localizedDescription }
                            }
                        }
                    }
                }
                if HookInstaller.Gemini.isAvailable {
                    Row(title: "Gemini", detail: l.t("agents.geminiDetail")) {
                        if geminiOn {
                            StatusBadge(ok: true, okText: l.t("agents.hooksOk"))
                        } else {
                            Button(l.t("agents.connect")) {
                                do { try HookInstaller.Gemini.install(); geminiOn = HookInstaller.Gemini.isInstalled }
                                catch { agentError = error.localizedDescription }
                            }
                        }
                    }
                }
            }
            if let agentError { Text(agentError).font(.caption).foregroundStyle(.red) }
            Text(l.t("agents.credit")).font(.caption).foregroundStyle(.secondary)
        }
        if agentsOn { phoneCard }
        githubCard
        CloudflareCard()
    }

    /// Stav GitHubu přes `gh` (přihlášení si drží gh samo).
    @ViewBuilder private var githubCard: some View {
        Card(title: "GitHub") {
            ToggleRow(title: l.t("github.enable"), detail: l.t("github.detail"), isOn: $githubOn)
            if githubOn {
                switch github.status {
                case .ok(let at):
                    Row(title: l.t("github.loaded", at.formatted(.dateTime.hour().minute().locale(l.locale))),
                        detail: l.t("github.counts", github.mine.count, github.reviewCount)) {
                        Button { github.refresh() } label: { Image(systemName: "arrow.clockwise") }.buttonStyle(.borderless).help(l.t("settings.refresh")).accessibilityLabel(l.t("settings.refresh"))
                    }
                case .noGh:
                    Row(title: l.t("github.noGh"), detail: l.t("github.noGhDetail")) {
                        Button("cli.github.com") { NSWorkspace.shared.open(URL(string: "https://cli.github.com")!) }
                    }
                case .notLoggedIn:
                    Row(title: l.t("github.notLoggedIn"), detail: l.t("github.notLoggedInDetail")) {
                        Button { github.refresh() } label: { Image(systemName: "arrow.clockwise") }.buttonStyle(.borderless).help(l.t("settings.refresh")).accessibilityLabel(l.t("settings.refresh"))
                    }
                case .failed(let message):
                    Row(title: l.t("github.error"), detail: message) {
                        Button { github.refresh() } label: { Image(systemName: "arrow.clockwise") }.buttonStyle(.borderless).help(l.t("settings.refresh")).accessibilityLabel(l.t("settings.refresh"))
                    }
                case .off:
                    Row(title: l.t("github.loading")) { ProgressView().controlSize(.small) }
                }
            }
        }
    }

    /// Upozornění na telefon přes ntfy: vlastní téma (vygenerované), volitelně vlastní server.
    @ViewBuilder private var phoneCard: some View {
        Card(title: l.t("ntfy.title")) {
            Row(title: l.t("ntfy.enable"), detail: l.t("ntfy.detail")) {
                Toggle(l.t("ntfy.enable"), isOn: Binding(get: { ntfyEnabled }, set: { on in
                    if on, !PhonePush.isValid(topic: ntfyTopic.trimmingCharacters(in: .whitespaces)) { ntfyTopic = PhonePush.makeTopic() }
                    ntfyEnabled = on
                })).labelsHidden()
            }
            if ntfyEnabled {
                Row(title: l.t("ntfy.topic"), detail: l.t("ntfy.topicDetail"), stacked: true) {
                    HStack(spacing: 6) {
                        TextField("", text: $ntfyTopic).textFieldStyle(.roundedBorder).frame(width: 200)
                            .font(.system(.callout, design: .monospaced)).accessibilityLabel(l.t("ntfy.topic"))
                        Button { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(ntfyTopic, forType: .string) }
                            label: { Image(systemName: "doc.on.doc") }.buttonStyle(.borderless).help(l.t("palette.copy")).accessibilityLabel(l.t("palette.copy"))
                        Button { ntfyTopic = PhonePush.makeTopic() } label: { Image(systemName: "arrow.triangle.2.circlepath") }
                            .buttonStyle(.borderless).help(l.t("ntfy.newTopic")).accessibilityLabel(l.t("ntfy.newTopic"))
                    }
                }
                if !PhonePush.isValid(topic: ntfyTopic.trimmingCharacters(in: .whitespaces)) {
                    Text(l.t("ntfy.badTopic")).font(.caption).foregroundStyle(.red)
                }
                Row(title: l.t("ntfy.server"), detail: l.t("ntfy.serverDetail")) {
                    TextField(PhonePush.Prefs.defaultServer, text: $ntfyServer).textFieldStyle(.roundedBorder).frame(width: 200)
                }
                ToggleRow(title: l.t("ntfy.onDone"), isOn: $ntfyOnDone)
                Row(title: l.t("ntfy.test")) {
                    HStack(spacing: 8) {
                        if let ntfyTest {
                            Image(systemName: ntfyTest ? "checkmark.circle.fill" : "xmark.octagon.fill")
                                .foregroundStyle(ntfyTest ? .green : .red)
                                .help(l.t(ntfyTest ? "ntfy.testOk" : "ntfy.testFailed"))
                        }
                        Button(l.t("ntfy.send")) { ntfyTest = nil; PhonePush.shared.sendTest { ntfyTest = $0 } }
                    }
                }
            }
        }
    }

    private func service(_ name: String, color: Color, limits: [UsageMonitor.Limit], status: String?, how: String) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(name).font(.headline)
                Spacer()
                Button { usage.refresh() } label: { Image(systemName: "arrow.clockwise") }.buttonStyle(.borderless).help(l.t("settings.refresh")).accessibilityLabel(l.t("settings.refresh"))
            }
            if limits.isEmpty {
                Text(l.t(status ?? "usage.noData")).font(.callout).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 58, alignment: .topLeading)
            } else {
                ForEach(limits) { lim in
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text(lim.label == "5h" ? l.t("limits.5h") : l.t("limits.7d")).font(.callout)
                            Spacer()
                            Text(l.t("usage.left", Int(max(0, 100 - lim.usedPercent).rounded()))).font(.callout.monospacedDigit().weight(.semibold))
                        }
                        ProgressView(value: max(0, 100 - min(lim.usedPercent, 100)), total: 100)
                            .tint(lim.usedPercent >= 90 ? .red : lim.usedPercent >= 70 ? .orange : .green)
                        if let r = lim.resetsAt {
                            Text(l.t("usage.resets", r.formatted(.dateTime.weekday(.wide).hour().minute().locale(l.locale))))
                                .font(.caption2).foregroundStyle(.secondary)
                        }
                        if let at = usage.forecast(name, lim) {
                            Label(l.t("usage.runsOut", UsageMonitor.shortTime(at, locale: l.locale)), systemImage: "hourglass")
                                .font(.caption2).foregroundStyle(.orange)
                        }
                    }
                }
            }
            Divider()
            Text(how).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .padding(14)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(color.opacity(0.08)))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(color.opacity(0.25)))
    }
}

private struct ShortcutsPage: View {
    @EnvironmentObject var l: L10n
    @AppStorage("hotkeysEnabled") private var hotkeysEnabled = true

    var body: some View {
        Card {
            ToggleRow(title: l.t("settings.hotkeysEnabled.short"), detail: l.t("settings.restartHint"), isOn: $hotkeysEnabled)
        }
        Card {
            keyRow("⌥ ⌘ K", l.t("menu.palette"))
            keyRow("⌥ ⌘ V", l.t("tab.clipboard"))
            keyRow("⌃ ⌥ ⌘ M", l.t("mic.shortcut"))
            keyRow("Esc", l.t("keys.close"))
            keyRow(l.t("keys.cmdClick"), l.t("keys.multiselect"))
        }
    }

    private func keyRow(_ keys: String, _ what: String) -> some View {
        HStack {
            Text(what)
            Spacer()
            Text(keys).font(.system(.callout, design: .rounded).weight(.semibold))
                .padding(.horizontal, 8).padding(.vertical, 3)
                .background(RoundedRectangle(cornerRadius: 6).fill(Color.primary.opacity(0.08)))
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.primary.opacity(0.15)))
        }
    }
}

private struct AboutPage: View {
    @EnvironmentObject var l: L10n
    @EnvironmentObject var updates: UpdateChecker
    @AppStorage("autoUpdate") private var autoUpdate = true
    var body: some View {
        VStack(spacing: 10) {
            Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 96, height: 96).padding(.top, 12)
            Text("Zářez").font(.system(size: 26, weight: .bold, design: .rounded))
            Text("\(l.t("about.version")) \(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "–")")
                .foregroundStyle(.secondary)
            Text(l.t("settings.about")).multilineTextAlignment(.center).foregroundStyle(.secondary).frame(maxWidth: 380)
            HStack(spacing: 14) {
                Button(l.t("about.license")) {
                    if let url = Bundle.main.url(forResource: "LICENSE", withExtension: "txt") { NSWorkspace.shared.open(url) }
                }
                Button(l.t("about.notices")) {
                    if let url = Bundle.main.url(forResource: "THIRD_PARTY_NOTICES", withExtension: "md") { NSWorkspace.shared.open(url) }
                }
            }
            .buttonStyle(.link).font(.caption)
            HStack(spacing: 10) {
                Button(l.t("menu.setup")) { AppDelegate.shared.openSetup() }.buttonStyle(.borderedProminent)
                Button(l.t("about.web")) { NSWorkspace.shared.open(URL(string: "https://jinyuhel.cz/aplikace/zarez")!) }
                Button(l.t("about.privacy")) { NSWorkspace.shared.open(URL(string: "https://jinyuhel.cz/aplikace/zarez/soukromi")!) }
            }
            .padding(.top, 8)
            if UpdateChecker.feedURL != nil {
                if let r = updates.available {
                    VStack(spacing: 6) {
                        Text(l.t("update.available", r.version)).font(.headline).foregroundStyle(.orange)
                        if let n = l.isCzech ? r.notes_cs : r.notes_en { Text(n).font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center) }
                        updateControls(r)
                    }
                    .padding(.top, 10)
                } else {
                    Button(l.t("update.check")) { updates.check() }.padding(.top, 4)
                    if let c = updates.lastCheck {
                        Text(l.t("update.upToDate", c.formatted(.dateTime.hour().minute().locale(l.locale)))).font(.caption).foregroundStyle(.secondary)
                    }
                }
                Toggle(isOn: $autoUpdate) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(l.t("update.auto"))
                        Text(l.t("update.autoDetail")).font(.caption).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .toggleStyle(.checkbox).frame(maxWidth: 380, alignment: .leading).padding(.top, 10)
            }
            Color.clear.frame(height: 0).id("new")
            WhatsNewCard().padding(.top, 14)
        }
        .frame(maxWidth: .infinity)
        .onAppear { if WhatsNew.pending { WhatsNew.markSeen(); (AppDelegate.shared as AppDelegate?)?.whatsNewSeen() } }
    }

    /// Aktualizovat jedním klikem (nebo stáhnout ručně, když se tahle kopie sama vyměnit neumí).
    @ViewBuilder private func updateControls(_ r: UpdateChecker.Release) -> some View {
        switch updates.install {
        case .downloading, .installing:
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text(l.t("update.installing", r.version)).font(.callout)
            }
        case .failed(let message):
            Text(l.t("update.failed", message)).font(.caption).foregroundStyle(.red).multilineTextAlignment(.center)
            HStack(spacing: 8) {
                if UpdateChecker.canInstall { Button(l.t("update.retry")) { updates.installNow() } }
                Button(l.t("update.download")) { updates.openDownload() }
            }
        default:
            if UpdateChecker.canInstall {
                Button(l.t("update.install")) { updates.installNow() }.buttonStyle(.borderedProminent).tint(.orange)
                if updates.install == .ready, UpdateChecker.autoInstall {
                    Text(l.t("update.readyAuto")).font(.caption).foregroundStyle(.secondary)
                }
            } else {
                Button(l.t("update.download")) { updates.openDownload() }.buttonStyle(.borderedProminent).tint(.orange)
            }
        }
    }
}


// MARK: - Počasí a doprava

private struct PlacesPage: View {
    @EnvironmentObject var l: L10n
    @EnvironmentObject var weather: WeatherService
    @EnvironmentObject var transit: TransitService
    @AppStorage("weatherEnabled") private var weatherEnabled = true
    @AppStorage("chmiEnabled") private var chmiEnabled = true
    @AppStorage("golemioKey") private var golemioKey = ""
    @State private var placeQuery = ""
    @State private var placeResults: [WeatherService.Place] = []
    @State private var stopQuery = ""
    @State private var results: [TransitService.StopGroup] = []
    @AppStorage("leaveEnabled") private var leaveEnabled = false
    @AppStorage("walkMinutes") private var walkMinutes = 5
    @AppStorage("leaveLines") private var leaveLines = ""
    @State private var searching = false

    var body: some View {
        content
            .onReceive(transit.$debugQuery.compactMap { $0 }) { stopQuery = $0 }
    }

    @ViewBuilder private var content: some View {
        Card(title: l.t("places.weather")) {
            ToggleRow(title: l.t("places.weatherOn"), detail: l.t("places.weatherDetail"), isOn: $weatherEnabled)
                .onChange(of: weatherEnabled) { _, _ in weather.refresh() }
            ToggleRow(title: l.t("places.chmiOn"), detail: l.t("places.chmiDetail"), isOn: $chmiEnabled)
                .onChange(of: chmiEnabled) { _, _ in weather.refresh() }
            Row(title: l.t("places.place"), detail: weather.place.subtitle.isEmpty ? nil : weather.place.subtitle) {
                Text(weather.place.name).font(.headline)
            }
            VStack(alignment: .leading, spacing: 6) {
                TextField(l.t("places.search"), text: $placeQuery)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit { Task { placeResults = await WeatherService.search(placeQuery, czech: l.isCzech) } }
                ForEach(placeResults) { p in
                    Button {
                        weather.place = p; placeResults = []; placeQuery = ""
                    } label: {
                        HStack { Text(p.name).fontWeight(.medium); Text(p.subtitle).foregroundStyle(.secondary); Spacer() }
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            if chmiEnabled {
                if weather.warnings.isEmpty {
                    Label(l.t("chmi.none"), systemImage: "checkmark.shield.fill").foregroundStyle(.green).font(.callout)
                } else {
                    ForEach(weather.warnings) { w in
                        VStack(alignment: .leading, spacing: 2) {
                            Label(w.event, systemImage: "exclamationmark.triangle.fill").foregroundStyle(w.color).font(.callout.weight(.semibold))
                            Text(w.description).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }

        PowerCard()
        ParcelsCard()

        Color.clear.frame(height: 0).id("pid")
        Card(title: l.t("dep.title")) {
            Row(title: l.t("pid.stop"), detail: stopDetail) {
                if let s = transit.stop ?? transit.idosStop.map({ TransitService.StopGroup(name: $0, municipality: nil, gtfsIds: [], lines: []) }) {
                    Text(s.name).font(.headline)
                    Button { transit.stop = nil; transit.idosStop = nil } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }
                        .buttonStyle(.borderless).help(l.t("pid.clear")).accessibilityLabel(l.t("pid.clear"))
                } else {
                    Text(l.t("pid.noStopShort")).foregroundStyle(.secondary)
                }
            }
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    TextField(l.t("dep.search"), text: $stopQuery).textFieldStyle(.roundedBorder)
                    if searching { ProgressView().controlSize(.small) }
                }
                let pid = golemioKey.isEmpty ? [] : transit.search(stopQuery).prefix(4).map { $0 }
                ForEach(pid + results) { g in
                    Button {
                        transit.idosStop = nil; transit.stop = g; stopQuery = ""; results = []
                    } label: {
                        HStack {
                            Text(g.name).fontWeight(.medium)
                            if let m = g.municipality, m != "Praha" { Text(m).foregroundStyle(.secondary) }
                            Spacer()
                            Text(g.isTransitous ? "Transitous" : "PID · Golemio").font(.caption2)
                                .padding(.horizontal, 5).padding(.vertical, 1)
                                .background(Capsule().fill(Color.secondary.opacity(0.15)))
                                .foregroundStyle(.secondary)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
                if stopQuery.count >= 2 && !searching && results.isEmpty && pid.isEmpty {
                    HStack {
                        Text(l.t("dep.noMatch")).font(.caption).foregroundStyle(.secondary)
                        Button(l.t("idos.try")) { if let u = TransitService.idosURL(stopQuery) { NSWorkspace.shared.open(u) } }
                            .controlSize(.small)
                    }
                }
            }
            .task(id: stopQuery) {
                let q = stopQuery
                guard q.count >= 2 else { results = []; return }
                try? await Task.sleep(nanoseconds: 350_000_000)   // počkat, až uživatel dopíše
                guard !Task.isCancelled else { return }
                searching = true
                if !golemioKey.isEmpty { await transit.ensureStops() }
                let r = await TransitService.searchTransitous(q)
                if q == stopQuery { results = r }
                searching = false
            }
            if transit.problem == nil, !transit.departures.isEmpty {
                Label(l.t("pid.ok"), systemImage: "checkmark.circle.fill").foregroundStyle(.green).font(.callout)
            } else if transit.problem == .network {
                Label(l.t("pid.network"), systemImage: "wifi.exclamationmark").foregroundStyle(.orange).font(.callout)
            }
            HStack(spacing: 4) {
                Text(l.t("dep.attribution")).font(.caption).foregroundStyle(.secondary)
                Button(l.t("pid.attribution")) { NSWorkspace.shared.open(TransitService.sourcesURL) }
                    .buttonStyle(.link).font(.caption)
            }
        }

        Card(title: l.t("leave.title")) {
            ToggleRow(title: l.t("leave.enabled"), detail: l.t("leave.detail"), isOn: $leaveEnabled)
                .onChange(of: leaveEnabled) { _, _ in transit.updateLeave() }
            if leaveEnabled {
                Row(title: l.t("leave.walk")) {
                    Stepper("\(walkMinutes) min", value: $walkMinutes, in: 0...60).monospacedDigit()
                        .onChange(of: walkMinutes) { _, _ in transit.updateLeave() }
                }
                Row(title: l.t("leave.lines"), detail: l.t("leave.linesDetail")) {
                    TextField("818, 250", text: $leaveLines).textFieldStyle(.roundedBorder).frame(width: 140)
                        .onChange(of: leaveLines) { _, _ in transit.updateLeave() }
                }
            }
        }

        Card(title: l.t("pid.optional")) {
            Row(title: l.t("pid.key"), detail: l.t("pid.keyDetail2")) {
                Button(l.t("pid.getKey")) { NSWorkspace.shared.open(URL(string: "https://api.golemio.cz/api-keys/")!) }
            }
            SecureField(l.t("pid.keyPlaceholder"), text: $golemioKey)
                .textFieldStyle(.roundedBorder)
                .onSubmit { transit.refresh() }
                .onChange(of: golemioKey) { _, _ in transit.refresh() }
            if transit.problem == .badKey {
                Label(l.t("pid.badKey"), systemImage: "xmark.octagon.fill").foregroundStyle(.red).font(.callout)
            }
        }
    }

    private var stopDetail: String? {
        if let s = transit.stop { return [s.municipality, s.isTransitous ? "Transitous" : "PID · Golemio"].compactMap { $0 }.joined(separator: " · ") }
        if transit.idosStop != nil { return l.t("idos.detail") }
        return nil
    }
}

/// Ceny elektřiny z OTE: zapnout, délka bloku a připomínka.
private struct PowerCard: View {
    @EnvironmentObject var l: L10n
    @EnvironmentObject var power: ElectricityPrices
    @EnvironmentObject var rates: ExchangeRates
    @AppStorage("powerEnabled") private var powerEnabled = false
    @AppStorage("powerHours") private var powerHours = 2
    @AppStorage("powerRemind") private var powerRemind = true

    var body: some View {
        Color.clear.frame(height: 0).id("power")
        Card(title: l.t("power.title")) {
            ToggleRow(title: l.t("power.enable"), detail: l.t("power.detail"), isOn: $powerEnabled)
            if powerEnabled {
                Row(title: l.t("power.block"), detail: l.t("power.blockDetail"), stacked: true) {
                    Picker(l.t("power.block"), selection: $powerHours) {
                        ForEach(1...4, id: \.self) { Text("\($0) h").tag($0) }
                    }
                    .pickerStyle(.segmented).labelsHidden().frame(width: 200)
                }
                ToggleRow(title: l.t("power.remind"), detail: l.t("power.remindDetail"), isOn: $powerRemind)
                    .onChange(of: powerRemind) { _, _ in power.tick() }
                if let w = power.cheapest() {
                    Row(title: l.t("power.cheapest", w.hours, ElectricityPrices.span(w, now: Date(), l: l)),
                        detail: power.current().map { l.t("power.now", ElectricityPrices.text($0, rate: rates.sheet?.rates["EUR"]?.perUnit, locale: l.locale)) }) {
                        Text(ElectricityPrices.text(w.average, rate: rates.sheet?.rates["EUR"]?.perUnit, locale: l.locale)).monospacedDigit()
                    }
                } else if power.state == .loading {
                    Row(title: l.t("power.loading")) { ProgressView().controlSize(.small) }
                } else if power.state == .failed {
                    Row(title: l.t("power.failed")) {
                        Button { power.tick() } label: { Image(systemName: "arrow.clockwise") }.buttonStyle(.borderless).help(l.t("settings.refresh")).accessibilityLabel(l.t("settings.refresh"))
                    }
                }
            }
        }
        .onChange(of: powerHours) { _, _ in power.tick() }
    }
}

/// Sledované zásilky: přidat číslo, odebrat, otevřít u přepravce.
private struct ParcelsCard: View {
    @EnvironmentObject var l: L10n
    @EnvironmentObject var parcels: ParcelTracker
    @State private var input = ""

    private var parsed: (carrier: ParcelTracker.Carrier, number: String, label: String?)? { ParcelTracker.parseInput(input) }

    var body: some View {
        Color.clear.frame(height: 0).id("parcels")
        Card(title: l.t("parcel.title")) {
            Row(title: l.t("parcel.add"), detail: parsed.map { l.t("parcel.detected", $0.carrier.name) } ?? l.t("parcel.addDetail")) {
                TextField("Z 123 4567 890", text: $input).textFieldStyle(.roundedBorder).frame(width: 200)
                    .onSubmit(add)
                Button(l.t("parcel.addButton"), action: add).disabled(parsed == nil)
            }
            ForEach(parcels.sorted) { p in
                Row(title: p.title, detail: ParcelTracker.describe(p, l: l)) {
                    Button { NSWorkspace.shared.open(p.carrier.webURL(p.number, czech: l.isCzech)) } label: {
                        Image(systemName: "safari")
                    }
                    .buttonStyle(.borderless).help(l.t("parcel.open")).accessibilityLabel(l.t("parcel.open"))
                    Button { parcels.remove(p.number) } label: { Image(systemName: "trash") }
                        .buttonStyle(.borderless).help(l.t("parcel.remove")).accessibilityLabel(l.t("parcel.remove"))
                }
            }
            Text(l.t("parcel.privacy")).font(.caption).foregroundStyle(.secondary)
        }
    }

    private func add() {
        guard let p = parsed else { return }
        parcels.add(p.number, carrier: p.carrier, label: p.label)
        input = ""
    }
}

/// Cloudflare Pages přes wrangler: projekty a složka s wranglerem (najde se sama v nedávných projektech).
private struct CloudflareCard: View {
    @EnvironmentObject var l: L10n
    @EnvironmentObject var cloudflare: CloudflareService
    @AppStorage("cloudflareEnabled") private var enabled = false
    @AppStorage("cloudflareProjects") private var projects = ""
    @AppStorage("cloudflareFolder") private var folder = ""
    @State private var searched = false

    var body: some View {
        Color.clear.frame(height: 0).id("cloudflare")
        Card(title: "Cloudflare") {
            ToggleRow(title: l.t("cf.enable"), detail: l.t("cf.detail"), isOn: $enabled)
                .onChange(of: enabled) { _, on in if on && projects.isEmpty { discover() } }
            if enabled {
                Row(title: l.t("cf.projects"), detail: l.t("cf.projectsDetail")) {
                    TextField(l.t("cf.projectsPlaceholder"), text: $projects).textFieldStyle(.roundedBorder).frame(width: 200)
                        .onSubmit { cloudflare.refresh() }
                }
                Row(title: l.t("cf.folder"), detail: folder.isEmpty
                    ? (CloudflareService.wranglerPath(folder: nil) != nil ? l.t("cf.folderGlobal") : l.t("cf.folderNone"))
                    : (folder as NSString).abbreviatingWithTildeInPath) {
                    Button(l.t("cf.find")) { discover() }
                    Button(l.t("cf.choose")) { choose() }
                }
                status
            }
        }
    }

    @ViewBuilder private var status: some View {
        switch cloudflare.state {
        case .ok(let at):
            Row(title: l.t("github.loaded", at.formatted(.dateTime.hour().minute().locale(l.locale))),
                detail: cloudflare.latest.map(\.project).joined(separator: ", ")) {
                Button { cloudflare.refresh() } label: { Image(systemName: "arrow.clockwise") }.buttonStyle(.borderless).help(l.t("settings.refresh")).accessibilityLabel(l.t("settings.refresh"))
            }
        case .noWrangler:
            Row(title: l.t("cf.noWrangler"), detail: l.t("cf.noWranglerDetail")) {
                Button { cloudflare.refresh() } label: { Image(systemName: "arrow.clockwise") }.buttonStyle(.borderless).help(l.t("settings.refresh")).accessibilityLabel(l.t("settings.refresh"))
            }
        case .notLoggedIn:
            Row(title: l.t("cf.notLoggedIn"), detail: l.t("cf.notLoggedInDetail")) {
                Button { cloudflare.refresh() } label: { Image(systemName: "arrow.clockwise") }.buttonStyle(.borderless).help(l.t("settings.refresh")).accessibilityLabel(l.t("settings.refresh"))
            }
        case .failed(let message):
            Row(title: l.t("github.error"), detail: message == "—" ? l.t("cf.noProjects") : message) {
                Button { cloudflare.refresh() } label: { Image(systemName: "arrow.clockwise") }.buttonStyle(.borderless).help(l.t("settings.refresh")).accessibilityLabel(l.t("settings.refresh"))
            }
        case .off:
            Row(title: l.t("github.loading")) { ProgressView().controlSize(.small) }
        }
    }

    /// V nedávných projektech Claude Code najít ten, který se nasazuje na Pages (wrangler.jsonc s pages_build_output_dir).
    private func discover() {
        let folders = AgentLauncher.recentProjects(limit: 30).map(\.path)
        if let found = CloudflareService.discover(in: folders) {
            folder = found.folder
            if !CloudflareService.projects.contains(found.project) {
                projects = (CloudflareService.projects + [found.project]).joined(separator: ", ")
            }
        }
        searched = true
        cloudflare.refresh()
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.message = l.t("cf.chooseMessage")
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            folder = url.path
            if let found = CloudflareService.discover(in: [url.path]), !CloudflareService.projects.contains(found.project) {
                projects = (CloudflareService.projects + [found.project]).joined(separator: ", ")
            }
            cloudflare.refresh()
        }
    }
}

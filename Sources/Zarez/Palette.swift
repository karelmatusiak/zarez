import AppKit
import SwiftUI

/// Paleta příkazů (⌥⌘K): přidat, najít, spustit – odkudkoli.
final class PalettePanel: NSPanel {
    init() {
        super.init(contentRect: NSRect(x: 0, y: 0, width: 600, height: 400),
                   styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isFloatingPanel = true
        level = .modalPanel
        backgroundColor = .clear
        isOpaque = false
        hasShadow = true
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        hidesOnDeactivate = false
    }
    override var canBecomeKey: Bool { true }
    override func resignKey() { super.resignKey(); orderOut(nil) }
    override func cancelOperation(_ sender: Any?) { orderOut(nil) }
}

/// Klíčová slova palety (bez diakritiky, malými písmeny).
enum PaletteKeyword {
    static let parcels = ["zasilka", "zasilky", "zasilku", "zasilek", "balik", "baliky", "balicek", "balicky",
                          "parcel", "parcels", "package", "packages", "posta"]
    static let power = ["elektrina", "elektrinu", "elektriny", "elektrika", "proud", "spot", "power", "electricity", "energie", "ote"]
    /// Přehled měření / zastavení – jen jako jediné slovo dotazu.
    static let clock = ["cas", "time", "timer", "merit", "mereni", "stop", "track"]
    /// „čas název projektu“ – spustí měření.
    static let clockStart = ["cas", "track"]

    /// První slovo dotazu je klíčové slovo: celé, nebo aspoň jeho první čtyři písmena („elek“).
    /// Slovo, které klíčovým jen začíná („otevřít“ × „ote“, „částka“ × „čas“), se nepočítá – jinak by Enter
    /// místo uložení připomínky zapnul funkci. Když `rest` není povolený, musí být dotaz jen to jedno slovo.
    static func match(_ q: String, _ words: [String], rest allowed: Bool = false) -> (hit: Bool, rest: String) {
        let parts = q.split(separator: " ", maxSplits: 1).map(String.init)
        guard let first = parts.first else { return (false, "") }
        let rest = parts.count > 1 ? parts[1].trimmingCharacters(in: .whitespaces) : ""
        guard allowed || rest.isEmpty else { return (false, "") }
        let hit = words.contains { $0 == first || (rest.isEmpty && first.count >= 4 && $0.hasPrefix(first)) }
        return (hit, rest)
    }
}

struct PaletteItem: Identifiable {
    let id = UUID()
    let icon: String
    let title: String
    var subtitle: String = ""
    let action: () -> Void
}

final class PaletteModel: ObservableObject {
    @Published var query = ""
    @Published var selection = 0
    @Published var showID = UUID()
    /// Nedávné projekty Claude Code (načtou se na pozadí při otevření palety).
    @Published var projects: [AgentLauncher.Project] = []
    var close: () -> Void = {}
    var launchClaude: (AgentLauncher.Project) -> Void = { _ in }
}

struct PaletteView: View {
    @EnvironmentObject var p: PaletteModel
    @EnvironmentObject var l: L10n
    @EnvironmentObject var model: NotchModel
    @EnvironmentObject var events: EventService
    @EnvironmentObject var clipboard: ClipboardStore
    @EnvironmentObject var pomodoro: PomodoroTimer
    @EnvironmentObject var media: MediaController
    @EnvironmentObject var rates: ExchangeRates
    @EnvironmentObject var power: ElectricityPrices
    @EnvironmentObject var parcels: ParcelTracker
    @EnvironmentObject var clock: ProjectClock
    @FocusState private var focused: Bool

    private func keyword(_ q: String, _ words: [String], rest: Bool = false) -> (hit: Bool, rest: String) {
        PaletteKeyword.match(q, words, rest: rest)
    }

    /// Zásilky, elektřina a měření času.
    private func featureItems(_ q: String) -> [PaletteItem] {
        var out: [PaletteItem] = []
        // Číslo zásilky → sledovat (nebo otevřít, když už se sleduje).
        if let found = ParcelTracker.parseInput(p.query) {
            if let known = parcels.parcels.first(where: { $0.number == found.number }) {
                out.append(PaletteItem(icon: known.phase.symbol, title: known.title, subtitle: ParcelTracker.describe(known, l: l)) {
                    NSWorkspace.shared.open(known.carrier.webURL(known.number, czech: l.isCzech))
                })
            } else {
                out.append(PaletteItem(icon: "shippingbox", title: l.t("parcel.track", found.number, found.carrier.name),
                                       subtitle: found.label ?? l.t(found.carrier.automatic ? "parcel.trackDetail" : "parcel.manual")) {
                    parcels.add(found.number, carrier: found.carrier, label: found.label)
                    model.peek(tab: .home, message: l.t("parcel.added"), seconds: 3)
                })
            }
        }
        if keyword(q, PaletteKeyword.parcels).hit {
            out += parcels.sorted.map { pc in
                PaletteItem(icon: pc.phase.symbol, title: pc.title, subtitle: ParcelTracker.describe(pc, l: l)) {
                    NSWorkspace.shared.open(pc.carrier.webURL(pc.number, czech: l.isCzech))
                }
            }
            if parcels.parcels.isEmpty {
                out.append(PaletteItem(icon: "shippingbox", title: l.t("parcel.howTo")) {
                    AppDelegate.shared.openSettings(page: .places, scrollTo: "parcels")
                })
            }
        }
        // Ceny elektřiny.
        if keyword(q, PaletteKeyword.power).hit {
            if !ElectricityPrices.enabled {
                out.append(PaletteItem(icon: "bolt", title: l.t("power.turnOn")) {
                    AppDelegate.shared.openSettings(page: .places, scrollTo: "power")
                })
            } else {
                let rate = rates.sheet?.rates["EUR"]?.perUnit
                if let c = power.current() {
                    out.append(PaletteItem(icon: "bolt.fill", title: l.t("power.nowTitle", ElectricityPrices.text(c, rate: rate, locale: l.locale)),
                                           subtitle: l.t("power.source")) { model.peek(tab: .home, message: nil, seconds: 4) })
                }
                for hours in 1...4 {
                    guard let w = power.cheapest(hours: hours) else { continue }
                    out.append(PaletteItem(icon: "bolt.badge.clock", title: l.t("power.cheapest", hours, ElectricityPrices.span(w, now: Date(), l: l)),
                                           subtitle: ElectricityPrices.text(w.average, rate: rate, locale: l.locale)) {
                        model.peek(tab: .home, message: nil, seconds: 4)
                    })
                }
                if out.isEmpty { out.append(PaletteItem(icon: "hourglass", title: l.t("power.loading")) { power.tick() }) }
            }
        }
        // Měření času: „čas“ / „čas nový projekt“ / „stop“.
        // Samotné slovo ukáže přehled; „čas název“ spustí projekt. „Stop by the bank“ nebo „Měřit tlak“ je připomínka.
        let listing = keyword(q, PaletteKeyword.clock)
        let time = keyword(q, PaletteKeyword.clockStart, rest: true)
        if listing.hit || (time.hit && !time.rest.isEmpty) {
            // „čas zarez“, když se zarez právě měří: nabídnout zastavení, ne jen připomínku.
            if let r = clock.running, listing.hit || (!time.rest.isEmpty && QuickAddParser.fold(r.project).contains(time.rest)) {
                out.append(PaletteItem(icon: "stop.fill", title: l.t("clock.stopItem", r.project),
                                       subtitle: ProjectClock.clock(Date().timeIntervalSince(r.start))) {
                    clock.stop()
                    model.peek(tab: .timer, message: nil, seconds: 3)
                })
            }
            let rest = time.rest.trimmingCharacters(in: .whitespaces)
            let known = clock.knownProjects.filter { rest.isEmpty || QuickAddParser.fold($0).contains(rest) }
            out += known.filter { $0 != clock.running?.project }.prefix(6).map { name in
                PaletteItem(icon: "briefcase", title: l.t("clock.startItem", name)) {
                    clock.start(name)
                    model.peek(tab: .timer, message: nil, seconds: 3)
                }
            }
            // Nový projekt: text za „čas“ tak, jak byl napsaný (s diakritikou).
            let typed = p.query.trimmingCharacters(in: .whitespaces).split(separator: " ", maxSplits: 1).dropFirst().first
                .map(String.init)?.trimmingCharacters(in: .whitespaces) ?? ""
            if !typed.isEmpty, !clock.knownProjects.contains(where: { QuickAddParser.fold($0) == QuickAddParser.fold(typed) }) {
                out.append(PaletteItem(icon: "briefcase.fill", title: l.t("clock.startItem", typed), subtitle: l.t("clock.newProject")) {
                    clock.start(typed)
                    model.peek(tab: .timer, message: nil, seconds: 3)
                })
            }
        }
        return out
    }

    /// „250 eur“ → převod podle kurzu ČNB (jen u měn, které Zářez zná).
    private var currencyQuery: CurrencyQuery? {
        guard let q = CurrencyQuery.parse(p.query), rates.knows(q.from), q.targets.allSatisfy(rates.knows) else { return nil }
        return q
    }

    private func currencyItems(_ q: CurrencyQuery) -> [PaletteItem] {
        let conversions = rates.convert(q)
        if conversions.isEmpty {
            if rates.state == .loading { return [PaletteItem(icon: "hourglass", title: l.t("fx.loading")) {}] }
            if rates.state == .failed, rates.sheet == nil { return [PaletteItem(icon: "exclamationmark.triangle", title: l.t("fx.failed")) {}] }
            return []
        }
        let day = rates.sheet.map { ExchangeRates.shortDay($0.validFor, locale: l.locale) } ?? ""
        return conversions.map { c in
            let from = ExchangeRates.format(c.amount, code: c.from, locale: l.locale)
            let result = ExchangeRates.format(c.result, code: c.to, locale: l.locale)
            let unit = c.shown.amount == 1 ? "1" : String(Int(c.shown.amount))
            let rate = "\(unit) \(c.shown.code) = \(ExchangeRates.format(c.shown.rate, code: "CZK", locale: l.locale))"
            return PaletteItem(icon: "arrow.left.arrow.right.circle", title: "\(from) = \(result)", subtitle: l.t("fx.rate", day, rate)) {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(ExchangeRates.plain(c.result, locale: l.locale), forType: .string)
                model.peek(tab: model.tab, message: l.t("fx.copied", result), seconds: 2)
            }
        }
    }

    private var items: [PaletteItem] {
        let q = QuickAddParser.fold(p.query.trimmingCharacters(in: .whitespaces))
        var out: [PaletteItem] = []
        // Převod měn má přednost: Enter zkopíruje výsledek.
        if let cq = currencyQuery { out += currencyItems(cq) }
        if !q.isEmpty { out += featureItems(q) }

        if !q.isEmpty {
            let r = QuickAddParser.parse(p.query)
            out.append(PaletteItem(icon: r.kind == .event ? "calendar.badge.plus" : "plus.circle.fill",
                                   title: l.t(r.kind == .event ? "palette.addEvent" : "palette.addReminder", r.title),
                                   subtitle: QuickAddPreview.describe(r, l: l)) {
                do { try events.add(r); model.peek(tab: .tasks, message: l.t("quick.saved"), seconds: 2) }
                catch { model.peek(tab: .tasks, message: l.t("quick.noAccess"), seconds: 3) }
            })
        }

        var commands: [PaletteItem] = model.visibleTabs.map { tab in
            PaletteItem(icon: tab.symbol, title: l.t("palette.open", l.t("tab.\(tab.rawValue)"))) { model.peek(tab: tab, message: nil, seconds: 3) }
        }
        commands += [
            PaletteItem(icon: pomodoro.isRunning ? "pause.fill" : "play.fill",
                        title: l.t(pomodoro.isRunning ? "palette.pauseTimer" : "palette.startTimer")) { pomodoro.toggle() },
            PaletteItem(icon: "arrow.counterclockwise", title: l.t("palette.resetTimer")) { pomodoro.reset() },
            PaletteItem(icon: "playpause.fill", title: l.t("palette.playPause")) { media.playPause() },
            PaletteItem(icon: "forward.fill", title: l.t("palette.nextTrack")) { media.next() },
            PaletteItem(icon: "globe", title: l.t("palette.language")) { l.language = l.isCzech ? .en : .cs },
            PaletteItem(icon: "gearshape", title: l.t("menu.settings")) { AppDelegate.shared.openSettings() },
            PaletteItem(icon: "power", title: l.t("menu.quit")) { NSApp.terminate(nil) },
        ]
        let projects: [PaletteItem] = p.projects.map { project in
            PaletteItem(icon: "terminal", title: l.t("palette.claude", project.name),
                        subtitle: (project.path as NSString).abbreviatingWithTildeInPath) { p.launchClaude(project) }
        }
        // Bez dotazu jen tři nejnovější projekty na konci, s dotazem všechny, které sedí (název, cesta nebo „claude“).
        if q.isEmpty { return out + commands + projects.prefix(3) }
        out += commands.filter { QuickAddParser.fold($0.title).contains(q) }
        out += projects.filter { QuickAddParser.fold($0.title).contains(q) || QuickAddParser.fold($0.subtitle).contains(q) }

        let reminders = (events.overdue + events.today + events.upcoming).filter { QuickAddParser.fold($0.title ?? "").contains(q) }
        out += reminders.prefix(4).map { r in
            PaletteItem(icon: "checkmark.circle", title: r.title ?? "", subtitle: l.t("palette.complete")) { events.complete(r) }
        }
        out += clipboard.clips.filter { QuickAddParser.fold($0.preview).contains(q) }.prefix(5).map { c in
            PaletteItem(icon: "doc.on.clipboard", title: c.preview, subtitle: l.t("palette.copy")) { clipboard.copy([c]) }
        }
        return out
    }

    var body: some View {
        let list = items
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "sparkle.magnifyingglass").font(.title2).foregroundStyle(.secondary)
                TextField(l.t("palette.placeholder"), text: $p.query)
                    .textFieldStyle(.plain)
                    .font(.system(size: 20))
                    .focused($focused)
                    .onSubmit { run(list) }
                    .onKeyPress(.downArrow) { p.selection = min(p.selection + 1, max(list.count - 1, 0)); return .handled }
                    .onKeyPress(.upArrow) { p.selection = max(p.selection - 1, 0); return .handled }
                    .onKeyPress(.escape) { p.close(); return .handled }
            }
            .padding(16)
            Divider()
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(spacing: 2) {
                        ForEach(Array(list.enumerated()), id: \.element.id) { i, item in
                            HStack(spacing: 10) {
                                Image(systemName: item.icon).frame(width: 22)
                                Text(item.title).lineLimit(1)
                                Spacer()
                                Text(item.subtitle).font(.caption).lineLimit(1)
                                    .foregroundStyle(i == p.selection ? AnyShapeStyle(Color.white.opacity(0.85)) : AnyShapeStyle(.secondary))
                            }
                            .padding(.horizontal, 12).padding(.vertical, 7)
                            .background(RoundedRectangle(cornerRadius: 8).fill(i == p.selection ? Color.accentColor.opacity(0.85) : .clear))
                            .foregroundStyle(i == p.selection ? .white : .primary)
                            .contentShape(Rectangle())
                            .onTapGesture { p.selection = i; run(list) }
                            .id(i)
                        }
                    }
                    .padding(8)
                }
                .onChange(of: p.selection) { _, s in proxy.scrollTo(s) }
            }
        }
        .frame(width: 600, height: 400)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(Color.white.opacity(0.12)))
        .onChange(of: p.query) { _, _ in
            p.selection = 0
            if currencyQuery != nil { rates.ensureFresh() }
        }
        .onChange(of: p.showID) { _, _ in focused = true }
        .onAppear { focused = true }
    }

    private func run(_ list: [PaletteItem]) {
        guard list.indices.contains(p.selection) else { return }
        let item = list[p.selection]
        p.close()
        DispatchQueue.main.async { item.action() }
    }
}

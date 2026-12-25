import AppKit
import SwiftUI

/// Čas na projektech: tvůj ruční čas (start/stop) vedle času, který v projektu strávili agenti.
/// Podklad pro fakturu – souhrn za týden nebo měsíc jde zkopírovat do tabulky nebo uložit jako CSV.
///
/// Když 15 minut nejsi u Macu (nebo Mac spí), měření se samo zastaví k okamžiku, kdy jsi odešel.
/// Záznamy jsou jen v tomhle Macu (~/Library/Application Support/Zarez/worklog.json).
@MainActor
final class ProjectClock: ObservableObject {
    struct Entry: Codable, Equatable, Identifiable {
        var id = UUID()
        var project: String
        var start: Date
        var end: Date
        var seconds: TimeInterval { end.timeIntervalSince(start) }
    }

    struct Running: Codable, Equatable {
        var project: String
        var start: Date
    }

    struct SummaryRow: Equatable, Identifiable {
        let project: String
        let manual: TimeInterval
        let agents: TimeInterval
        var id: String { project }
        var total: TimeInterval { manual + agents }
    }

    enum Period: String, CaseIterable, Identifiable {
        case thisWeek, lastWeek, thisMonth, lastMonth
        var id: String { rawValue }

        func range(now: Date = Date()) -> (from: Date, to: Date) {
            let cal = RecapStore.calendar
            switch self {
            case .thisWeek, .lastWeek:
                let start = cal.dateInterval(of: .weekOfYear, for: now)!.start
                let from = self == .thisWeek ? start : cal.date(byAdding: .weekOfYear, value: -1, to: start)!
                return (from, cal.date(byAdding: .weekOfYear, value: 1, to: from)!)
            case .thisMonth, .lastMonth:
                let start = cal.dateInterval(of: .month, for: now)!.start
                let from = self == .thisMonth ? start : cal.date(byAdding: .month, value: -1, to: start)!
                return (from, cal.date(byAdding: .month, value: 1, to: from)!)
            }
        }
    }

    @Published private(set) var entries: [Entry] = []
    @Published private(set) var running: Running?
    /// Ozvat se, když se měření samo zastavilo (projekt, kdy).
    var onAutoStop: (String, Date) -> Void = { _, _ in }
    var idleSeconds: () -> TimeInterval = { PhonePush.secondsIdle() }
    /// Mikrofon nebo kamera běží (hovor): nesaháš na klávesnici, ale pracuješ – nečinnost se nepočítá.
    var isBusy: () -> Bool = { false }
    /// Projekty agentů (z týdenního souhrnu).
    var agentProjects: () -> [String] = { [] }

    static let idleLimit: TimeInterval = 15 * 60
    static var stopWhenAway: Bool { UserDefaults.standard.object(forKey: "clockIdleStop") as? Bool ?? true }

    private var timer: Timer?
    private var lastTick = Date()
    /// Kdy aplikace naposledy běžela s puštěným měřením (ukládá se) – podle toho se pozná vypnutý Mac.
    private var lastSeen: Date?
    /// Měření zastavené při startu (Mac byl mezitím vypnutý) – ohlásí se, až je komu.
    private var restoredStop: (project: String, at: Date)?
    private let url: URL?

    convenience init(persist: Bool = true) {
        self.init(url: persist
            ? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
                .appendingPathComponent("Zarez", isDirectory: true).appendingPathComponent("worklog.json")
            : nil)
    }

    init(url: URL?, now: Date = Date()) {
        self.url = url
        if let url, let data = try? Data(contentsOf: url) {
            let d = JSONDecoder()
            d.dateDecodingStrategy = .iso8601
            if let s = try? d.decode(Stored.self, from: data) {
                entries = s.entries
                running = s.running
                lastSeen = s.lastSeen
            }
        }
        // Zářez (nebo celý Mac) mezitím neběžel: měření skončilo, když jsme ho viděli naposledy – jinak by se
        // přes víkend vypnutého Macu napočítaly desítky hodin.
        if let r = running, let seen = lastSeen, now.timeIntervalSince(seen) > Self.gapLimit {
            let end = max(seen, r.start)
            stop(at: end)
            restoredStop = (r.project, end)
        }
        if running != nil { startTimer() }
    }

    /// Zavolat po nastavení `onAutoStop`: ohlásí měření, které se zastavilo už při startu aplikace.
    func reportRestoredStop() {
        guard let s = restoredStop else { return }
        restoredStop = nil
        onAutoStop(s.project, s.at)
    }

    /// Aplikace končí: zapsat, že měření ještě teď běželo.
    func noteAlive(now: Date = Date()) {
        guard running != nil else { return }
        lastSeen = now
        save()
    }

    static let gapLimit: TimeInterval = 5 * 60

    private struct Stored: Codable {
        var entries: [Entry]
        var running: Running?
        var lastSeen: Date?
    }

    // MARK: - Start / stop

    func start(_ project: String, at now: Date = Date()) {
        let name = project.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        if running?.project == name { return }
        if running != nil { stop(at: now) }
        running = Running(project: name, start: now)
        UserDefaults.standard.set(name, forKey: "clockLastProject")
        lastTick = now
        lastSeen = now
        startTimer()
        save()
    }

    /// Zastavit; kratší než minuta se nepočítá.
    @discardableResult
    func stop(at end: Date = Date()) -> Entry? {
        guard let r = running else { return nil }
        running = nil
        timer?.invalidate()
        timer = nil
        var added: Entry?
        let finish = max(end, r.start)
        if finish.timeIntervalSince(r.start) >= 60 {
            let e = Entry(project: r.project, start: r.start, end: finish)
            entries.append(e)
            added = e
        }
        prune(now: finish)
        save()
        return added
    }

    func toggle(_ project: String? = nil) {
        if running != nil { stop() } else if let p = project ?? lastProject { start(p) }
    }

    var lastProject: String? { running?.project ?? UserDefaults.standard.string(forKey: "clockLastProject") }

    /// Nabídka projektů: naposledy měřené, pak projekty agentů.
    var knownProjects: [String] {
        var seen = Set<String>(), out: [String] = []
        let mine = entries.sorted { $0.end > $1.end }.map(\.project)
        for p in ([running?.project].compactMap { $0 } + mine + agentProjects()) where seen.insert(p).inserted {
            out.append(p)
            if out.count == 15 { break }
        }
        return out
    }

    func rename(_ old: String, to new: String) {
        let name = new.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        for i in entries.indices where entries[i].project == old { entries[i].project = name }
        if running?.project == old { running?.project = name }
        save()
    }

    // MARK: - Hlídání nepřítomnosti

    private func startTimer() {
        guard timer == nil else { return }
        lastTick = Date()
        timer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.check() }
        }
        timer?.tolerance = 10
    }

    /// Mac spal (časovač dlouho neběžel) nebo nikdo nesáhl na klávesnici ani myš → zastavit k okamžiku odchodu.
    func check(now: Date = Date()) {
        guard let r = running else { return }
        defer {
            lastTick = now
            if running != nil { lastSeen = now; save() }
        }
        guard Self.stopWhenAway else { return }
        if now.timeIntervalSince(lastTick) > Self.gapLimit {
            stop(at: lastTick)
            onAutoStop(r.project, lastTick)
            return
        }
        // Hovor (mikrofon nebo kamera) je práce, i když se nikdo nedotkne klávesnice.
        if isBusy() { return }
        let idle = idleSeconds()
        if idle >= Self.idleLimit {
            let away = max(r.start, now.addingTimeInterval(-idle))
            stop(at: away)
            onAutoStop(r.project, away)
        }
    }

    // MARK: - Součty

    /// Tvůj čas v projektu (nebo ve všech) v období, včetně právě běžícího měření.
    func manualSeconds(_ project: String? = nil, from: Date, to: Date, now: Date = Date()) -> TimeInterval {
        var all = entries
        if let r = running { all.append(Entry(project: r.project, start: r.start, end: now)) }
        return all.filter { project == nil || $0.project == project }.reduce(0) { sum, e in
            sum + max(0, min(e.end, to).timeIntervalSince(max(e.start, from)))
        }
    }

    func today(_ project: String? = nil, now: Date = Date()) -> TimeInterval {
        let start = Calendar.current.startOfDay(for: now)
        return manualSeconds(project, from: start, to: now.addingTimeInterval(1), now: now)
    }

    func summary(_ period: Period, agents: [String: TimeInterval], now: Date = Date()) -> [SummaryRow] {
        let r = period.range(now: now)
        var projects = Set(agents.keys)
        projects.formUnion(entries.filter { $0.end > r.from && $0.start < r.to }.map(\.project))
        if let run = running, run.start < r.to { projects.insert(run.project) }
        return projects.map { p in
            SummaryRow(project: p, manual: manualSeconds(p, from: r.from, to: r.to, now: now), agents: agents[p] ?? 0)
        }
        .filter { $0.total >= 60 }
        .sorted { $0.total > $1.total }
    }

    /// Hodiny s desetinnou čárkou/tečkou podle jazyka („12,50“).
    static func hours(_ seconds: TimeInterval, locale: Locale) -> String {
        let f = NumberFormatter()
        f.locale = locale
        f.numberStyle = .decimal
        f.usesGroupingSeparator = false
        f.minimumFractionDigits = 2
        f.maximumFractionDigits = 2
        return f.string(from: NSNumber(value: seconds / 3600)) ?? String(format: "%.2f", seconds / 3600)
    }

    /// „1:05“ (hodiny:minuty)
    static func clock(_ seconds: TimeInterval) -> String {
        let m = Int(max(0, seconds) / 60)
        return String(format: "%d:%02d", m / 60, m % 60)
    }

    /// Tabulka pro schránku (tabulátory – vloží se do tabulky i faktury) nebo CSV.
    static func table(_ rows: [SummaryRow], l: L10n, separator: String) -> String {
        func cell(_ s: String) -> String {
            separator == "\t" ? s.replacingOccurrences(of: "\t", with: " ")
                : (s.contains(separator) || s.contains("\"") ? "\"\(s.replacingOccurrences(of: "\"", with: "\"\""))\"" : s)
        }
        var lines = [[l.t("clock.col.project"), l.t("clock.col.you"), l.t("clock.col.agents"), l.t("clock.col.total")].map(cell)
            .joined(separator: separator)]
        for r in rows {
            lines.append([cell(r.project), hours(r.manual, locale: l.locale), hours(r.agents, locale: l.locale),
                          hours(r.total, locale: l.locale)].joined(separator: separator))
        }
        return lines.joined(separator: "\n") + "\n"
    }

    private func prune(now: Date = Date()) {
        let cutoff = now.addingTimeInterval(-400 * 86_400)
        entries.removeAll { $0.end < cutoff }
    }

    private func save() {
        guard let url else { return }
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        guard let data = try? e.encode(Stored(entries: entries, running: running, lastSeen: running == nil ? nil : lastSeen)) else { return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: url, options: .atomic)
    }
}

// MARK: - Zavřený výřez

struct ProjectClockLeading: View {
    var body: some View {
        Image(systemName: "briefcase.fill").font(.system(size: 11.5, weight: .semibold)).foregroundStyle(Theme.teal)
    }
}

struct ProjectClockTrailing: View {
    @EnvironmentObject var clock: ProjectClock

    var body: some View {
        TimelineView(.periodic(from: .now, by: 20)) { ctx in
            Text(ProjectClock.clock(clock.running.map { ctx.date.timeIntervalSince($0.start) } ?? 0))
                .font(.system(size: 11, weight: .semibold, design: .rounded).monospacedDigit())
                .foregroundStyle(Theme.teal)
                .fixedSize()
                .help(clock.running?.project ?? "")
        }
    }
}

// MARK: - Záložka Časovač

/// „💼 zarez ▾  ▶  dnes 2:15“
struct ProjectClockRow: View {
    @EnvironmentObject var clock: ProjectClock
    @EnvironmentObject var l: L10n

    var body: some View {
        TimelineView(.periodic(from: .now, by: 20)) { ctx in
            HStack(spacing: 8) {
                Menu {
                    ForEach(clock.knownProjects, id: \.self) { name in
                        Button(name) { clock.start(name) }
                    }
                    if clock.knownProjects.isEmpty { Text(l.t("clock.noProjects")) }
                    Divider()
                    Button(l.t("clock.newProjectItem")) { AppDelegate.shared.showPalette(prefill: l.isCzech ? "čas " : "track ") }
                } label: {
                    Label(clock.lastProject ?? l.t("clock.pick"), systemImage: "briefcase.fill").lineLimit(1)
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .foregroundStyle(clock.running != nil ? Theme.teal : .gray)

                Button { clock.toggle() } label: {
                    Image(systemName: clock.running != nil ? "stop.fill" : "play.fill").font(.system(size: 10, weight: .bold))
                        .frame(width: 22, height: 18)
                        .background(Capsule().fill((clock.running != nil ? Theme.teal : Color.white).opacity(0.16)))
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .disabled(clock.lastProject == nil)
                .help(l.t(clock.running != nil ? "clock.stop" : "clock.start"))

                if let p = clock.lastProject {
                    Text(l.t("clock.today", ProjectClock.clock(clock.today(p, now: ctx.date))))
                        .font(.caption.monospacedDigit()).foregroundStyle(.gray)
                }
            }
        }
    }
}

// MARK: - Nastavení

struct ProjectTimeCard: View {
    @EnvironmentObject var clock: ProjectClock
    @EnvironmentObject var l: L10n
    @ObservedObject var recap = RecapStore.shared
    @State private var period: ProjectClock.Period = .thisWeek
    @State private var copied = false
    @AppStorage("clockIdleStop") private var idleStop = true

    var body: some View {
        let range = period.range()
        let rows = clock.summary(period, agents: recap.secondsByProject(from: range.from, to: range.to))
        Color.clear.frame(height: 0).id("clock")
        Card(title: l.t("clock.title")) {
            Row(title: l.t("clock.period")) {
                Picker(l.t("clock.period"), selection: $period) {
                    ForEach(ProjectClock.Period.allCases) { Text(l.t("clock.period.\($0.rawValue)")).tag($0) }
                }
                .labelsHidden().fixedSize()
            }
            if rows.isEmpty {
                Text(l.t("clock.empty")).font(.callout).foregroundStyle(.secondary)
            } else {
                Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 6) {
                    GridRow {
                        Text(l.t("clock.col.project"))
                        Text(l.t("clock.col.you")).gridColumnAlignment(.trailing)
                        Text(l.t("clock.col.agents")).gridColumnAlignment(.trailing)
                        Text(l.t("clock.col.total")).gridColumnAlignment(.trailing)
                    }
                    .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                    ForEach(rows) { r in
                        GridRow {
                            Text(r.project).lineLimit(1)
                            Text(ProjectClock.clock(r.manual)).monospacedDigit()
                            Text(ProjectClock.clock(r.agents)).monospacedDigit().foregroundStyle(.secondary)
                            Text(ProjectClock.clock(r.total)).monospacedDigit().fontWeight(.semibold)
                        }
                    }
                }
                HStack {
                    Button(copied ? l.t("clock.copied") : l.t("clock.copy")) {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(ProjectClock.table(rows, l: l, separator: "\t"), forType: .string)
                        copied = true
                        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { copied = false }
                    }
                    Button(l.t("clock.saveCSV")) { saveCSV(rows, from: range.from) }
                    Spacer()
                }
            }
            ToggleRow(title: l.t("clock.idleStop"), detail: l.t("clock.idleStopDetail"), isOn: $idleStop)
            Text(l.t("clock.hint")).font(.caption).foregroundStyle(.secondary)
        }
    }

    private func saveCSV(_ rows: [ProjectClock.SummaryRow], from: Date) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.commaSeparatedText]
        let stamp = from.formatted(.iso8601.year().month().day())
        panel.nameFieldStringValue = "zarez-\(l.isCzech ? "cas" : "time")-\(stamp).csv"
        let csv = ProjectClock.table(rows, l: l, separator: l.isCzech ? ";" : ",")
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            // BOM, aby Excel poznal UTF-8 (čeština).
            try? Data(("\u{FEFF}" + csv).utf8).write(to: url, options: .atomic)
        }
    }
}

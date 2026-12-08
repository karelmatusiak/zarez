import Foundation

// Týdenní souhrn práce agentů – Zářkova týdenní karta. Nápad z projektu Coucou (MIT), kód vlastní.
// Ukládá se jen v tomhle Macu (~/Library/Application Support/Zarez/recap.json) a nikam se neposílá.

/// Souhrn jednoho týdne (pondělí–neděle).
struct WeekSummary: Equatable {
    let start: Date
    let end: Date
    /// Součet délek tahů (čas, kdy agenti pracovali).
    let seconds: TimeInterval
    let turns: Int
    let sessions: Int
    let projects: Int
    let files: Int
    let added: Int
    let removed: Int
    let commands: Int
    let allowed: Int
    let denied: Int
    let questions: Int
    let plans: Int
    let topProject: String?
    let topAgent: String?
    let busiestDay: Date?
    let longestTurn: TimeInterval
}

@MainActor
final class RecapStore: ObservableObject {
    /// Sdílený souhrn aplikace (testy si ho nahradí vlastním, který nic neukládá).
    static var shared = RecapStore()

    struct Turn: Codable, Equatable {
        var agent: String
        var project: String
        var session: String
        var start: Date
        var end: Date
        var files: Int
        var added: Int
        var removed: Int
        var commands: Int
        /// Čistý čas práce (bez čekání na odpověď); u starších záznamů chybí.
        var working: Double?

        var seconds: TimeInterval { working ?? end.timeIntervalSince(start) }
    }

    enum Note: String, Codable {
        case allow, always, deny, question, plan
    }

    struct Mark: Codable, Equatable {
        var date: Date
        var note: Note
    }

    private struct Stored: Codable, Equatable {
        var turns: [Turn] = []
        var marks: [Mark] = []
        /// Začátek týdne, jehož souhrn už Zářek ohlásil / jehož kartu jsi zavřel.
        var announcedWeek: Date?
        var dismissedWeek: Date?
    }

    @Published private var stored = Stored()
    private let url: URL?

    /// Týden začíná v pondělí, v místním čase.
    nonisolated static var calendar: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.firstWeekday = 2
        c.minimumDaysInFirstWeek = 4
        return c
    }

    init(persist: Bool = true) {
        url = persist
            ? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
                .appendingPathComponent("Zarez", isDirectory: true).appendingPathComponent("recap.json")
            : nil
        if let url, let data = try? Data(contentsOf: url), let saved = try? JSONDecoder().decode(Stored.self, from: data) {
            stored = saved
        }
    }

    // MARK: - Záznam

    /// Dokončený (nebo chybou ukončený) tah relace – každý jen jednou (hák Stop umí přijít dvakrát).
    func record(_ session: Session, at now: Date = Date()) {
        guard let start = session.lastTurnStart, let duration = session.lastTurnDuration, duration >= 1,
              !stored.turns.contains(where: { $0.session == session.id && abs($0.start.timeIntervalSince(start)) < 1 })
        else { return }
        let tally = session.lastTurnTally
        stored.turns.append(Turn(agent: session.agent.name, project: session.projectName, session: session.id,
                                 start: start, end: start.addingTimeInterval(duration),
                                 files: tally.files, added: tally.added, removed: tally.removed, commands: tally.commands,
                                 working: session.lastTurnWorking))
        prune(now)
        save()
    }

    /// Schválení, zamítnutí, zodpovězená otázka, schválený plán.
    func note(_ note: Note, at now: Date = Date()) {
        stored.marks.append(Mark(date: now, note: note))
        prune(now)
        save()
    }

    // MARK: - Souhrn

    func weekStart(of date: Date) -> Date {
        Self.calendar.dateInterval(of: .weekOfYear, for: date)?.start ?? Self.calendar.startOfDay(for: date)
    }

    /// Souhrn týdne, ve kterém leží `date`; nil, když agenti ten týden nepracovali.
    func summary(weekOf date: Date) -> WeekSummary? {
        let cal = Self.calendar
        guard let week = cal.dateInterval(of: .weekOfYear, for: date) else { return nil }
        let turns = stored.turns.filter { week.contains($0.end) }
        guard !turns.isEmpty else { return nil }
        let marks = stored.marks.filter { week.contains($0.date) }
        func count(_ notes: Set<Note>) -> Int { marks.filter { notes.contains($0.note) }.count }

        var byProject: [String: TimeInterval] = [:], byAgent: [String: TimeInterval] = [:], byDay: [Date: TimeInterval] = [:]
        for t in turns {
            let d = t.seconds
            byProject[t.project, default: 0] += d
            byAgent[t.agent, default: 0] += d
            byDay[cal.startOfDay(for: t.end), default: 0] += d
        }
        func top<K>(_ map: [K: TimeInterval]) -> K? { map.max { $0.value < $1.value }?.key }

        return WeekSummary(
            start: week.start, end: week.end,
            seconds: turns.reduce(0) { $0 + $1.seconds },
            turns: turns.count,
            sessions: Set(turns.map(\.session)).count,
            projects: byProject.count,
            files: turns.reduce(0) { $0 + $1.files },
            added: turns.reduce(0) { $0 + $1.added },
            removed: turns.reduce(0) { $0 + $1.removed },
            commands: turns.reduce(0) { $0 + $1.commands },
            allowed: count([.allow, .always]),
            denied: count([.deny]),
            questions: count([.question]),
            plans: count([.plan]),
            topProject: top(byProject), topAgent: top(byAgent), busiestDay: top(byDay),
            longestTurn: turns.map(\.seconds).max() ?? 0)
    }

    /// Minulý týden (pondělí až neděle před tím dnešním).
    func lastWeek(now: Date = Date()) -> WeekSummary? {
        summary(weekOf: weekStart(of: now).addingTimeInterval(-3 * 86_400))
    }

    func thisWeek(now: Date = Date()) -> WeekSummary? {
        summary(weekOf: now)
    }

    var hasAnyData: Bool { !stored.turns.isEmpty }

    /// Karta minulého týdne v záložce Agenti – dokud ji nezavřeš (nebo nezačne další týden).
    func cardWeek(now: Date = Date()) -> WeekSummary? {
        guard let last = lastWeek(now: now), stored.dismissedWeek != last.start else { return nil }
        return last
    }

    func dismissCard(now: Date = Date()) {
        guard let last = lastWeek(now: now) else { return }
        stored.dismissedWeek = last.start
        save()
    }

    /// Jednou za týden (od pondělního rána) krátká hláška se souhrnem minulého týdne.
    func announcementIfDue(now: Date = Date()) -> WeekSummary? {
        let thisWeek = weekStart(of: now)
        guard stored.announcedWeek != thisWeek, Self.calendar.component(.hour, from: now) >= 6,
              let last = lastWeek(now: now) else { return nil }
        stored.announcedWeek = thisWeek
        save()
        return last
    }

    // MARK: - Čas na projektech

    /// Čistý čas práce agentů po projektech v daném období (tahy, které do něj aspoň zčásti zasahují).
    func secondsByProject(from: Date, to: Date) -> [String: TimeInterval] {
        var map: [String: TimeInterval] = [:]
        for t in stored.turns where t.end > from && t.start < to && !t.project.isEmpty {
            map[t.project, default: 0] += t.seconds
        }
        return map
    }

    /// Projekty, ve kterých agenti naposledy pracovali (nejnovější první).
    func recentProjects(limit: Int = 12) -> [String] {
        var seen = Set<String>(), out: [String] = []
        for t in stored.turns.sorted(by: { $0.end > $1.end }) where !t.project.isEmpty && seen.insert(t.project).inserted {
            out.append(t.project)
            if out.count == limit { break }
        }
        return out
    }

    // MARK: - Uložení

    private func prune(_ now: Date) {
        let cutoff = now.addingTimeInterval(-10 * 7 * 86_400)
        stored.turns.removeAll { $0.end < cutoff }
        stored.marks.removeAll { $0.date < cutoff }
    }

    private static let io = DispatchQueue(label: "cz.zarez.recap", qos: .utility)

    /// Zakódovat tady (malé), zapsat mimo hlavní vlákno.
    private func save() {
        guard let url, let data = try? JSONEncoder().encode(stored) else { return }
        Self.io.async {
            try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? data.write(to: url, options: .atomic)
        }
    }
}

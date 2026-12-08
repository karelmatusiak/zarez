import AppKit
import EventKit
import Combine

/// Kalendář a Připomínky od Applu (EventKit). Synchronizaci řeší iCloud, Zářez nic neukládá.
final class EventService: ObservableObject {
    let store = EKEventStore()

    @Published private(set) var eventsAccess = false
    @Published private(set) var remindersAccess = false
    @Published private(set) var todayEvents: [EKEvent] = []
    /// Události dalších dní podle nastavení „agendaDays“ (1 = jen dnes).
    @Published private(set) var upcomingEvents: [EKEvent] = []
    @Published private(set) var overdue: [EKReminder] = []
    @Published private(set) var today: [EKReminder] = []
    @Published private(set) var upcoming: [EKReminder] = []
    /// Událost, která brzy začíná (pro živou aktivitu ve výřezu).
    @Published private(set) var soonEvent: EKEvent?

    private var timer: Timer?

    func start() {
        updateStatus()
        refresh()
        NotificationCenter.default.addObserver(forName: .EKEventStoreChanged, object: store, queue: .main) { [weak self] _ in
            self?.refresh()
        }
    }

    /// Kalendář i připomínky hlásí změny samy (EKEventStoreChanged). Časovač je jen na okamžiky, kdy se má
    /// změnit, co je vidět: začátek upozornění na schůzku, její konec, půlnoc – a jednou za 5 minut pro jistotu.
    /// Dřív se obojí načítalo znovu každých 30 s po celý den.
    private func scheduleNext(events: [EKEvent], now: Date, lead: TimeInterval, endOfDay: Date) {
        let next = Self.nextRefresh(starts: events.filter { !$0.isAllDay }.map(\.startDate),
                                    ends: events.filter { !$0.isAllDay }.map(\.endDate), now: now, lead: lead, endOfDay: endOfDay)
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: max(1, next.timeIntervalSince(now)), repeats: false) { [weak self] _ in self?.refresh() }
        timer?.tolerance = 2
    }

    static func nextRefresh(starts: [Date], ends: [Date], now: Date, lead: TimeInterval, endOfDay: Date) -> Date {
        var moments = [endOfDay.addingTimeInterval(1), now.addingTimeInterval(300)]
        for start in starts { moments += [start.addingTimeInterval(-lead), start, start.addingTimeInterval(5 * 60 + 1)] }
        moments += ends.map { $0.addingTimeInterval(1) }
        return moments.filter { $0 > now.addingTimeInterval(1) }.min() ?? now.addingTimeInterval(300)
    }

    /// Otisk seznamu: stejný obsah se znovu nepublikuje (každé přiřazení překresluje výřez).
    private static func signature(_ events: [EKEvent]) -> [String] {
        events.map { "\($0.eventIdentifier ?? "")|\($0.startDate.timeIntervalSince1970)|\($0.endDate.timeIntervalSince1970)|\($0.title ?? "")|\($0.location ?? "")|\($0.calendar?.calendarIdentifier ?? "")|\($0.url?.absoluteString ?? "")" }
    }

    private static func signature(_ reminders: [EKReminder]) -> [String] {
        reminders.map { "\($0.calendarItemIdentifier)|\($0.title ?? "")|\(due($0)?.timeIntervalSince1970 ?? 0)|\(hasDueTime($0))|\($0.priority)|\($0.isCompleted)|\($0.calendar?.calendarIdentifier ?? "")" }
    }

    /// Pořadí načtení připomínek: starší odpověď, která dorazí později, novější výsledek nepřepíše.
    private var generation = 0

    private func updateStatus() {
        eventsAccess = EKEventStore.authorizationStatus(for: .event) == .fullAccess
        remindersAccess = EKEventStore.authorizationStatus(for: .reminder) == .fullAccess
    }

    var needsAccess: Bool { !eventsAccess || !remindersAccess }

    func requestAccess() {
        Task { @MainActor in
            _ = try? await store.requestFullAccessToEvents()
            _ = try? await store.requestFullAccessToReminders()
            updateStatus()
            if needsAccess,
               let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Calendars") {
                NSWorkspace.shared.open(url)
            }
            refresh()
        }
    }

    func refresh() {
        updateStatus()
        let cal = Calendar.current
        let now = Date()
        let startOfDay = cal.startOfDay(for: now)
        let endOfDay = cal.date(byAdding: .day, value: 1, to: startOfDay)!

        if eventsAccess {
            let days = Self.agendaDays
            let pred = store.predicateForEvents(withStart: startOfDay, end: cal.date(byAdding: .hour, value: max(36, days * 24), to: startOfDay)!, calendars: nil)
            let events = store.events(matching: pred).sorted { $0.startDate < $1.startDate }
            let newToday = events.filter { $0.startDate < endOfDay && ($0.endDate > now || $0.isAllDay) }
            let agendaEnd = cal.date(byAdding: .day, value: days, to: startOfDay)!
            let newUpcoming = days > 1 ? events.filter { $0.startDate >= endOfDay && $0.startDate < agendaEnd } : []
            let lead = Double(UserDefaults.standard.integer(forKey: "meetingLead")) * 60
            let newSoon = events.first { !$0.isAllDay && $0.startDate > now.addingTimeInterval(-5 * 60) && $0.startDate <= now.addingTimeInterval(lead) }
            if Self.signature(todayEvents) != Self.signature(newToday) { todayEvents = newToday }
            if Self.signature(upcomingEvents) != Self.signature(newUpcoming) { upcomingEvents = newUpcoming }
            if Self.signature([soonEvent].compactMap { $0 }) != Self.signature([newSoon].compactMap { $0 }) { soonEvent = newSoon }
            scheduleNext(events: events, now: now, lead: lead, endOfDay: endOfDay)
        } else {
            if !todayEvents.isEmpty { todayEvents = [] }
            if !upcomingEvents.isEmpty { upcomingEvents = [] }
            if soonEvent != nil { soonEvent = nil }
            scheduleNext(events: [], now: now, lead: 0, endOfDay: endOfDay)
        }

        guard remindersAccess else {
            if !overdue.isEmpty { overdue = [] }
            if !today.isEmpty { today = [] }
            if !upcoming.isEmpty { upcoming = [] }
            return
        }
        let end = cal.date(byAdding: .day, value: 8, to: startOfDay)!
        let pred = store.predicateForIncompleteReminders(withDueDateStarting: nil, ending: end, calendars: nil)
        generation += 1
        let mine = generation
        store.fetchReminders(matching: pred) { [weak self] reminders in
            let list = (reminders ?? []).sorted { (Self.due($0) ?? .distantFuture) < (Self.due($1) ?? .distantFuture) }
            DispatchQueue.main.async {
                guard let self, self.generation == mine else { return }
                let newOverdue = list.filter { (Self.due($0) ?? .distantFuture) < startOfDay }
                let newToday = list.filter { guard let d = Self.due($0) else { return false }; return d >= startOfDay && d < endOfDay }
                let newUpcoming = list.filter { guard let d = Self.due($0) else { return false }; return d >= endOfDay }
                if Self.signature(self.overdue) != Self.signature(newOverdue) { self.overdue = newOverdue }
                if Self.signature(self.today) != Self.signature(newToday) { self.today = newToday }
                if Self.signature(self.upcoming) != Self.signature(newUpcoming) { self.upcoming = newUpcoming }
            }
        }
    }

    /// Kolik dní dopředu ukazovat na domovské záložce (1–7).
    static var agendaDays: Int { min(7, max(1, UserDefaults.standard.integer(forKey: "agendaDays"))) }

    static func due(_ r: EKReminder) -> Date? { r.dueDateComponents.flatMap { Calendar.current.date(from: $0) } }

    static func hasDueTime(_ r: EKReminder) -> Bool { r.dueDateComponents?.hour != nil }

    /// Splněná připomínka (Zářek dostane najíst).
    var onComplete: (() -> Void)?

    func complete(_ r: EKReminder) {
        guard !r.isCompleted else { return }
        r.isCompleted = true
        do {
            try store.save(r, commit: true)
            onComplete?()
        } catch {
            r.isCompleted = false
        }
        refresh()
    }

    var reminderLists: [EKCalendar] { store.calendars(for: .reminder) }
    var eventCalendars: [EKCalendar] { store.calendars(for: .event).filter(\.allowsContentModifications) }

    private func calendar(named name: String?, in list: [EKCalendar]) -> EKCalendar? {
        guard let name, !name.isEmpty else { return nil }
        let f = QuickAddParser.fold(name)
        return list.first { QuickAddParser.fold($0.title) == f } ?? list.first { QuickAddParser.fold($0.title).hasPrefix(f) }
    }

    enum AddError: Error { case noAccess, noCalendar }

    /// Uloží výsledek rychlého přidání do Kalendáře nebo Připomínek.
    func add(_ r: QuickAddResult) throws {
        let cal = Calendar.current
        switch r.kind {
        case .event:
            guard eventsAccess else { throw AddError.noAccess }
            let e = EKEvent(eventStore: store)
            e.title = r.title
            e.calendar = calendar(named: r.listName, in: eventCalendars) ?? store.defaultCalendarForNewEvents
            guard e.calendar != nil else { throw AddError.noCalendar }
            let start = r.start ?? cal.startOfDay(for: Date())
            e.startDate = start
            if r.hasTime {
                e.endDate = r.end ?? start.addingTimeInterval(3600)
                e.addAlarm(EKAlarm(relativeOffset: -10 * 60))
            } else {
                e.isAllDay = true
                e.endDate = start
            }
            try store.save(e, span: .thisEvent, commit: true)
        case .reminder:
            guard remindersAccess else { throw AddError.noAccess }
            let rem = EKReminder(eventStore: store)
            rem.title = r.title
            rem.calendar = calendar(named: r.listName, in: reminderLists) ?? store.defaultCalendarForNewReminders()
            guard rem.calendar != nil else { throw AddError.noCalendar }
            if let s = r.start {
                let comps: Set<Calendar.Component> = r.hasTime ? [.year, .month, .day, .hour, .minute] : [.year, .month, .day]
                rem.dueDateComponents = cal.dateComponents(comps, from: s)
                if r.hasTime { rem.addAlarm(EKAlarm(absoluteDate: s)) }
            }
            if r.priority > 0 { rem.priority = r.priority }
            try store.save(rem, commit: true)
        }
        refresh()
    }

    /// Odkaz na online schůzku (Meet, Teams, Zoom, Webex, Whereby) v události.
    static func meetingLink(_ e: EKEvent) -> URL? {
        let haystack = [e.url?.absoluteString, e.location, e.notes].compactMap { $0 }.joined(separator: " ")
        let pattern = #"https://(?:meet\.google\.com|teams\.microsoft\.com|teams\.live\.com|[\w.-]*zoom\.us|[\w.-]*webex\.com|whereby\.com)/[^\s<>"]+"#
        guard let r = haystack.range(of: pattern, options: .regularExpression) else { return nil }
        return URL(string: String(haystack[r]))
    }
}

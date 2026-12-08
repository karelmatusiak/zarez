import Foundation
import Contacts
import AppKit

/// Jmeniny a narozeniny lidí z Kontaktů (jen čtení, nic se neodesílá).
final class ContactsService: ObservableObject {
    struct Occasion: Identifiable, Equatable {
        enum Kind { case nameDay, birthday }
        let id = UUID()
        let name: String
        let kind: Kind
        let date: Date
        let age: Int?
        static func == (a: Occasion, b: Occasion) -> Bool { a.name == b.name && a.kind == b.kind && a.date == b.date }
    }

    @Published private(set) var access = false
    @Published private(set) var upcoming: [Occasion] = []   // dnes + 7 dní

    private let store = CNContactStore()
    private var lastLoad: Date?

    func start() {
        updateStatus()
        reload()
        NotificationCenter.default.addObserver(forName: .CNContactStoreDidChange, object: nil, queue: .main) { [weak self] _ in
            self?.reload(force: true)
        }
        Timer.scheduledTimer(withTimeInterval: 1800, repeats: true) { [weak self] _ in self?.reload() }
    }

    private func updateStatus() {
        access = CNContactStore.authorizationStatus(for: .contacts) == .authorized
    }

    func requestAccess() {
        store.requestAccess(for: .contacts) { [weak self] _, _ in
            DispatchQueue.main.async {
                self?.updateStatus()
                if self?.access == false,
                   let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Contacts") {
                    NSWorkspace.shared.open(url)
                }
                self?.reload(force: true)
            }
        }
    }

    func reload(force: Bool = false) {
        updateStatus()
        guard access else { upcoming = []; return }
        if !force, let last = lastLoad, Calendar.current.isDateInToday(last) { return }
        lastLoad = Date()
        DispatchQueue.global(qos: .utility).async { [weak self] in
            guard let self else { return }
            let result = self.compute()
            DispatchQueue.main.async { self.upcoming = result }
        }
    }

    private func compute() -> [Occasion] {
        let keys = [CNContactGivenNameKey, CNContactFamilyNameKey, CNContactNicknameKey, CNContactBirthdayKey] as [CNKeyDescriptor]
        var contacts: [CNContact] = []
        try? store.enumerateContacts(with: CNContactFetchRequest(keysToFetch: keys)) { c, _ in contacts.append(c) }

        let cal = Calendar.current
        let today = cal.startOfDay(for: Date())
        var out: [Occasion] = []

        // Jména podle dnů: složené jméno → seznam (bez diakritiky, malá písmena)
        var byDay: [(Date, Set<String>)] = []
        for i in 0...7 {
            let d = cal.date(byAdding: .day, value: i, to: today)!
            let names = (CzechCalendar.nameDay(for: d) ?? "")
                .split(separator: ",").map { QuickAddParser.fold($0.trimmingCharacters(in: .whitespaces)) }
            byDay.append((d, Set(names)))
        }

        for c in contacts {
            let full = [c.givenName, c.familyName].filter { !$0.isEmpty }.joined(separator: " ")
            guard !full.isEmpty else { continue }
            let given = QuickAddParser.fold(c.givenName)
            if !given.isEmpty {
                for (d, names) in byDay where names.contains(given) {
                    out.append(Occasion(name: full, kind: .nameDay, date: d, age: nil))
                }
            }
            if let b = c.birthday, let m = b.month, let day = b.day {
                for (d, _) in byDay {
                    let dc = cal.dateComponents([.month, .day, .year], from: d)
                    if dc.month == m && dc.day == day {
                        let age = b.year.map { dc.year! - $0 }
                        out.append(Occasion(name: full, kind: .birthday, date: d, age: age))
                    }
                }
            }
        }
        // Narozeniny první, pak podle data
        return out.sorted { ($0.date, $0.kind == .birthday ? 0 : 1, $0.name) < ($1.date, $1.kind == .birthday ? 0 : 1, $1.name) }
    }

    var today: [Occasion] { upcoming.filter { Calendar.current.isDateInToday($0.date) } }
}

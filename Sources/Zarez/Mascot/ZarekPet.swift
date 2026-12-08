// Převzato z Nosy Notch (https://github.com/ddkbs/nosynotch), Nosy/NosyPet.swift
// Copyright (c) 2026 David Kubus · MIT License · upraveno pro Zářez
import Foundation

/// Tamagotchi část Zářka: hotová práce ho krmí, dny s prací dělají sérii, zkušenosti zvedají úroveň.
///
/// Schválně bez výčitek: energie nikdy neklesne pod minimum, Zářek nikdy není smutný ani nemocný
/// a vynechaný den jen začne novou sérii (nejlepší zůstane). Všechno zůstává v UserDefaults na tomhle Macu.
@MainActor
final class ZarekPet: ObservableObject {
    struct State: Codable, Equatable {
        var energy: Double = 0.7
        var xp: Double = 0
        var streak = 0
        var bestStreak = 0
        var lastActiveDay: String?
        var today: String?
        var tasksToday = 0
        var totalTasks = 0
        var lastDecay = Date()
    }

    static let energyFloor = 0.12
    static let decayPerHour = 0.02
    private static let defaultsKey = "zarekPet"

    @Published private(set) var state: State
    private let persist: Bool
    private var timer: Timer?

    init(persist: Bool = true) {
        self.persist = persist
        if persist, let data = UserDefaults.standard.data(forKey: Self.defaultsKey),
           let saved = try? JSONDecoder().decode(State.self, from: data) {
            state = saved
        } else {
            state = State()
        }
        decay()
        guard persist else { return }
        timer = Timer.scheduledTimer(withTimeInterval: 600, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.decay() }
        }
    }

    var energy: Double { state.energy }
    var level: Int { Self.level(forXP: state.xp) }
    var isLowOnEnergy: Bool { state.energy < 0.25 }

    /// 0…1 na cestě k další úrovni.
    var levelProgress: Double {
        let lo = Self.xpNeeded(for: level), hi = Self.xpNeeded(for: level + 1)
        return min(1, max(0, (state.xp - lo) / (hi - lo)))
    }

    /// Dnešní počet – po půlnoci nula.
    var tasksToday: Int { state.today == Self.dayString(Date()) ? state.tasksToday : 0 }

    /// Série, jak dnes stojí: žije, pokud byl poslední aktivní den dnes nebo včera.
    var streak: Int {
        guard let last = state.lastActiveDay else { return 0 }
        let now = Date()
        return last == Self.dayString(now) || last == Self.yesterday(of: now) ? state.streak : 0
    }

    /// Série se počítají podle nejlepší, takže vynechaný den nic nevezme.
    func isUnlocked(_ item: ZarekAccessory) -> Bool {
        switch item.unlock {
        case .level(let needed): return level >= needed
        case .streak(let days): return state.bestStreak >= days
        case .tasks(let tasks): return state.totalTasks >= tasks
        }
    }

    /// Co si Zářek z vybrané věci opravdu může obléknout.
    func wearing(_ item: ZarekAccessory) -> ZarekAccessory { isUnlocked(item) ? item : .none }

    /// Hotová práce: energie, zkušenosti, dnešní počet a série. Při nové úrovni vrátí její číslo.
    @discardableResult
    func feed(duration: TimeInterval?) -> Int? {
        decay()
        let before = level
        let seconds = max(0, duration ?? 0)
        let now = Date()
        let day = Self.dayString(now)
        state.lastDecay = now     // úbytek je spočítaný až do teď (i když energie stála na minimu)

        state.energy = min(1, state.energy + 0.06 + min(seconds / 1200, 0.1))
        state.xp += 10 + min(seconds / 30, 30)
        state.totalTasks += 1

        if state.today != day {
            state.today = day
            state.tasksToday = 0
        }
        state.tasksToday += 1

        if state.lastActiveDay != day {
            state.streak = state.lastActiveDay == Self.yesterday(of: now) ? state.streak + 1 : 1
            state.bestStreak = max(state.bestStreak, state.streak)
            state.lastActiveDay = day
        }
        save()
        return level > before ? level : nil
    }

    /// Energie pomalu ubývá – ale nikdy pod minimum. Na minimu se nic nemění, tak se nic neukládá ani nehlásí.
    func decay() {
        let now = Date()
        let hours = max(0, now.timeIntervalSince(state.lastDecay) / 3600)
        guard hours > 0.01, state.energy > Self.energyFloor else { return }
        state.energy = max(Self.energyFloor, state.energy - hours * Self.decayPerHour)
        state.lastDecay = now
        save()
    }

    func reset() {
        state = State()
        save()
    }

    private func save() {
        guard persist, let data = try? JSONEncoder().encode(state) else { return }
        UserDefaults.standard.set(data, forKey: Self.defaultsKey)
    }

    // MARK: - Úrovně

    /// Kolik zkušeností celkem je potřeba na `level` (úroveň 1 nepotřebuje nic).
    nonisolated static func xpNeeded(for level: Int) -> Double {
        level <= 1 ? 0 : 120 * pow(Double(level - 1), 1.7)
    }

    nonisolated static func level(forXP xp: Double) -> Int {
        var level = 1
        while xpNeeded(for: level + 1) <= xp, level < 99 { level += 1 }
        return level
    }

    /// Včerejšek podle kalendáře (ne −24 h, to by se při změně času trefilo do špatného dne).
    nonisolated static func yesterday(of date: Date) -> String {
        dayString(Calendar.current.date(byAdding: .day, value: -1, to: date) ?? date.addingTimeInterval(-86_400))
    }

    nonisolated static func dayString(_ date: Date) -> String {
        let c = Calendar.current.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }
}

extension ZarekAccessory {
    /// Co je potřeba, aby si to Zářek mohl obléknout.
    enum Unlock: Equatable {
        case level(Int)
        case streak(days: Int)
        case tasks(Int)
    }

    var unlock: Unlock {
        switch self {
        case .none: return .level(1)
        case .headphones: return .level(2)
        case .glasses: return .level(3)
        case .bow: return .level(5)
        case .bowTie: return .level(7)
        case .scarf: return .level(9)
        case .beanie: return .streak(days: 3)
        case .partyHat: return .tasks(50)
        case .crown: return .streak(days: 7)
        case .halo: return .streak(days: 30)
        }
    }
}

import SwiftUI

// MARK: - Ve výřezu

/// Zářek visící pod otevřeným výřezem. Klepnutí = pohlazení. Kreslí se jen, když je vidět (≤ 24 snímků/s).
struct ZarekHanger: View {
    @ObservedObject var brain: ZarekBrain
    @ObservedObject var gaze: ZarekGaze
    @ObservedObject var pet: ZarekPet
    @EnvironmentObject var l: L10n
    @AppStorage("zarekColor") private var color = ZarekColor.dusk.rawValue
    @AppStorage("zarekAccessory") private var accessory = ZarekAccessory.none.rawValue

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 24.0)) { ctx in
            ZarekFigure(mood: brain.mood, look: gaze.look,
                        accessory: pet.wearing(ZarekAccessory(rawValue: accessory) ?? .none), outfit: brain.outfit,
                        color: ZarekColor(rawValue: color) ?? .dusk,
                        tint: brain.tint, time: ctx.date.timeIntervalSinceReferenceDate)
        }
        // Kresba přesahuje svůj rámeček (drápky na hraně výřezu) – kliky bere jen rámeček sám,
        // ať Zářek nekrade kliky ovládacím prvkům nad sebou.
        .allowsHitTesting(false)
        .frame(width: NotchModel.hangerSize.width, height: NotchModel.hangerSize.height)
        .overlay {
            Color.clear
                .contentShape(Rectangle())
                .onTapGesture { brain.petTapped() }
                .help(l.t("zarek.help", pet.level))
        }
    }
}

/// Jen oči v zavřeném výřezu – u běžícího agenta, nebo když Zářek vykoukne.
/// Oči mohou svítit dlouho (agent pracuje třeba hodinu) a každý snímek stojí překreslení celého výřezu
/// (~10 ms), proto se dlouhé stavy překreslí jen při mrknutí a pohybu myši; plynule se hýbou jen krátké reakce.
struct ZarekNotchSlot: View {
    @ObservedObject var brain: ZarekBrain
    @ObservedObject var gaze: ZarekGaze

    var body: some View {
        Group {
            if let interval = Self.interval(for: brain.mood) {
                TimelineView(.animation(minimumInterval: interval)) { eyes($0.date) }
            } else {
                TimelineView(ZarekBlinkSchedule()) { eyes($0.date) }
            }
        }
        .frame(width: 30, height: 18)
    }

    /// nil = jen při mrknutí (a když se pohne myš).
    static func interval(for mood: ZarekMood) -> TimeInterval? {
        if mood.isCalmInNotch { return nil }
        switch mood {
        case .happy, .giggle, .waking, .charging, .waving, .hungry, .munching: return 1.0 / 24.0     // pár sekund
        case .shocked, .dizzy: return 1.0 / 12.0                        // chyba (45 s), zhušťování kontextu
        default: return nil       // agent pracuje nebo čeká, spánek, hudba …: stačí mrkat a koukat
        }
    }

    private func eyes(_ date: Date) -> some View {
        ZarekNotchEyes(mood: brain.mood, look: gaze.look, tint: brain.tint, time: date.timeIntervalSinceReferenceDate,
                       sunglasses: brain.outfit.sunglasses)
    }
}

/// Vpravo od vykukujícího Zářka: energie a úroveň, nebo „z“, když spí.
struct ZarekPeekBadge: View {
    @ObservedObject var brain: ZarekBrain
    @ObservedObject var pet: ZarekPet
    @EnvironmentObject var l: L10n

    var body: some View {
        Group {
            if brain.isAsleep {
                Text("z").font(.system(size: 12, weight: .heavy, design: .rounded)).foregroundStyle(.white.opacity(0.55))
            } else {
                ZStack {
                    Circle().stroke(.white.opacity(0.16), lineWidth: 2)
                    Circle().trim(from: 0, to: pet.energy)
                        .stroke(brain.tint, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                    Text("\(pet.level)").font(.system(size: 8, weight: .bold, design: .rounded)).foregroundStyle(.white)
                }
                .frame(width: 15, height: 15)
            }
        }
        .help(l.t("zarek.help", pet.level))
    }
}

// MARK: - Nastavení

struct ZarekPage: View {
    @EnvironmentObject var l: L10n
    @EnvironmentObject var brain: ZarekBrain
    @AppStorage("zarekEnabled") private var enabled = true
    @AppStorage("zarekPeek") private var peek = true
    @AppStorage("zarekOutfits") private var dressesUp = true
    @AppStorage("zarekColor") private var colorRaw = ZarekColor.dusk.rawValue
    @AppStorage("zarekAccessory") private var accessoryRaw = ZarekAccessory.none.rawValue

    private var color: ZarekColor { ZarekColor(rawValue: colorRaw) ?? .dusk }
    private var accessory: ZarekAccessory { ZarekAccessory(rawValue: accessoryRaw) ?? .none }

    var body: some View {
        ZarekHero(pet: brain.pet, color: color, accessory: accessory, outfit: dressesUp ? brain.outfit : .none)
        Card {
            ToggleRow(title: l.t("zarek.enabled"), detail: l.t("zarek.enabled.detail"), isOn: $enabled)
            ToggleRow(title: l.t("zarek.peek"), detail: l.t("zarek.peek.detail"), isOn: $peek)
                .disabled(!enabled)
            ToggleRow(title: l.t("zarek.outfits"), detail: l.t("zarek.outfits.detail"), isOn: $dressesUp)
                .disabled(!enabled)
        }
        Card(title: l.t("zarek.color")) {
            HStack(spacing: 10) {
                ForEach(ZarekColor.allCases) { c in
                    tile(selected: c == color, locked: false, caption: l.t("zarek.color.\(c.rawValue)")) {
                        ZarekFigure(mood: .idle, accessory: brain.pet.wearing(accessory), color: c,
                                    tint: ZarekBrain.restingTint, time: 1000.3)
                    } action: { colorRaw = c.rawValue }
                }
            }
        }
        ZarekWardrobe(pet: brain.pet, color: color, selection: $accessoryRaw)
            .id("wardrobe")
        ZarekWeekCard(color: color, accessory: brain.pet.wearing(accessory))
            .id("recap")
        Card(title: l.t("zarek.howTitle")) {
            Text(l.t("zarek.how")).font(.callout).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            ZarekResetRow(pet: brain.pet)
        }
        Text(l.t("zarek.credit")).font(.caption).foregroundStyle(.tertiary)
            .padding(.top, 12).padding(.leading, 4)
    }

    private func tile<Figure: View>(selected: Bool, locked: Bool, caption: String,
                                    @ViewBuilder figure: () -> Figure, action: @escaping () -> Void) -> some View {
        ZarekTile(selected: selected, locked: locked, caption: caption, figure: figure(), action: action)
    }
}

/// Dlaždice s malým Zářkem (barva nebo kus oblečení).
private struct ZarekTile<Figure: View>: View {
    let selected: Bool
    let locked: Bool
    let caption: String
    var requirement: String? = nil
    let figure: Figure
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 5) {
                ZStack(alignment: .top) {
                    Color(white: 0.12)
                    UnevenRoundedRectangle(bottomLeadingRadius: 5, bottomTrailingRadius: 5).fill(.black).frame(height: 6)
                    figure.allowsHitTesting(false).frame(width: 38, height: 47).padding(.top, 5)
                        .opacity(locked ? 0.6 : 1)
                        .saturation(locked ? 0.45 : 1)
                    if locked {
                        Image(systemName: "lock.fill").font(.system(size: 10, weight: .bold)).foregroundStyle(.white.opacity(0.8))
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing).padding(5)
                    }
                }
                .frame(height: 60)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .stroke(selected ? Color.accentColor : Color.primary.opacity(0.08), lineWidth: selected ? 2 : 1))
                VStack(spacing: 1) {
                    Text(caption).font(.system(size: 10.5)).lineLimit(1).minimumScaleFactor(0.8)
                        .foregroundStyle(locked ? .secondary : .primary)
                    if let requirement {
                        Text(requirement).font(.system(size: 9.5, weight: .medium)).lineLimit(1).minimumScaleFactor(0.8)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(locked)
    }
}

/// Velký živý Zářek se statistikami. Klepnutím přepínáš nálady.
private struct ZarekHero: View {
    @ObservedObject var pet: ZarekPet
    let color: ZarekColor
    let accessory: ZarekAccessory
    var outfit = ZarekOutfit.none
    @EnvironmentObject var l: L10n
    @State private var mood: ZarekMood = .idle

    var body: some View {
        HStack(alignment: .center, spacing: 20) {
            ZStack(alignment: .top) {
                Color(white: 0.1)
                UnevenRoundedRectangle(bottomLeadingRadius: 12, bottomTrailingRadius: 12).fill(.black).frame(height: 14)
                TimelineView(.animation(minimumInterval: 1.0 / 24.0)) { ctx in
                    ZarekFigure(mood: mood, accessory: pet.wearing(accessory), outfit: outfit, color: color,
                                tint: ZarekBrain.restingTint, time: ctx.date.timeIntervalSinceReferenceDate)
                }
                .allowsHitTesting(false)
                .frame(width: 96, height: 117)
                .padding(.top, 12)
                Text(l.t("zarek.mood.\(mood.rawValue)"))
                    .font(.system(size: 10.5, weight: .medium)).foregroundStyle(.white.opacity(0.55))
                    .frame(maxHeight: .infinity, alignment: .bottom).padding(.bottom, 7)
            }
            .frame(width: 156, height: 156)
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(Color.primary.opacity(0.12)))
            .contentShape(Rectangle())
            .onTapGesture {
                let all = ZarekMood.allCases
                mood = all[((all.firstIndex(of: mood) ?? 0) + 1) % all.count]
            }
            .help(l.t("zarek.preview"))

            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text("Zářek").font(.system(size: 22, weight: .bold, design: .rounded))
                    Text(l.t("zarek.level", pet.level))
                        .font(.system(size: 12, weight: .semibold)).foregroundStyle(.secondary)
                }
                meter(l.t("zarek.toLevel", pet.level + 1), value: pet.levelProgress, color: .purple)
                meter(l.t("zarek.energy"), value: pet.energy, color: .orange)
                HStack(spacing: 18) {
                    stat("flame.fill", "\(pet.streak)", l.t("zarek.streak"), .orange)
                    stat("checkmark.circle.fill", "\(pet.tasksToday)", l.t("zarek.today"), .green)
                    stat("sum", "\(pet.state.totalTasks)", l.t("zarek.total"), .secondary)
                }
                .padding(.top, 2)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.top, 6)
    }

    private func meter(_ title: String, value: Double, color: Color) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(title).font(.caption).foregroundStyle(.secondary)
                Spacer()
                Text("\(Int((value * 100).rounded())) %").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            }
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.primary.opacity(0.08))
                    Capsule().fill(color.gradient).frame(width: max(6, geo.size.width * min(1, max(0, value))))
                }
            }
            .frame(height: 6)
        }
    }

    private func stat(_ symbol: String, _ value: String, _ caption: String, _ tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            HStack(spacing: 4) {
                Image(systemName: symbol).font(.system(size: 11, weight: .semibold)).foregroundStyle(tint)
                Text(value).font(.system(size: 15, weight: .bold, design: .rounded).monospacedDigit())
            }
            Text(caption).font(.system(size: 10.5)).foregroundStyle(.secondary)
        }
    }
}

/// Šatník: odemyká se úrovní, sérií a počtem hotových úkolů.
private struct ZarekWardrobe: View {
    @ObservedObject var pet: ZarekPet
    let color: ZarekColor
    @Binding var selection: String
    @EnvironmentObject var l: L10n

    var body: some View {
        Card(title: l.t("zarek.wardrobe")) {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: 5), spacing: 12) {
                ForEach(ZarekAccessory.allCases) { item in
                    let unlocked = pet.isUnlocked(item)
                    ZarekTile(selected: selection == item.rawValue, locked: !unlocked,
                              caption: l.t("zarek.item.\(item.rawValue)"),
                              requirement: unlocked ? nil : lockLabel(item),
                              figure: ZarekFigure(mood: .idle, accessory: item, color: color,
                                                  tint: ZarekBrain.restingTint, time: 1000.3)) {
                        selection = item.rawValue
                    }
                    .help(unlocked ? l.t("zarek.item.\(item.rawValue)") : l.t("zarek.item.\(item.rawValue)") + " · " + lockLabel(item))
                }
            }
        }
    }

    private func lockLabel(_ item: ZarekAccessory) -> String {
        switch item.unlock {
        case .level(let n): return l.t("zarek.lock.level", n)
        case .tasks(let n): return l.t("zarek.lock.tasks", n)
        case .streak(let d):
            guard l.isCzech else { return "\(d)-day streak" }
            return "\(d) \(d == 1 ? "den" : (2...4).contains(d) ? "dny" : "dní") v řadě"
        }
    }
}

private struct ZarekResetRow: View {
    @ObservedObject var pet: ZarekPet
    @EnvironmentObject var l: L10n
    @State private var confirm = false

    var body: some View {
        Row(title: l.t("zarek.reset"), detail: l.t("zarek.reset.detail")) {
            Button(l.t("zarek.reset.button")) { confirm = true }
                .confirmationDialog(l.t("zarek.reset.confirm"), isPresented: $confirm) {
                    Button(l.t("zarek.reset.button"), role: .destructive) { pet.reset() }
                }
        }
    }
}

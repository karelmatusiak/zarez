import SwiftUI

/// Novinky poslední verze: jednou po aktualizaci na ně upozorní výřez a nabídka, natrvalo jsou v Nastavení → O aplikaci.
enum WhatsNew {
    /// Verze, ke které seznam patří (hlavní.vedlejší).
    static let version = "1.5"

    struct Item: Identifiable {
        let id: String
        let symbol: String
        let color: Color
        /// Klíč názvu; text je „new.<id>“.
        let title: String
        var page: SettingsView.Page?
        var anchor: String?
    }

    static let items: [Item] = [
        Item(id: "downloads", symbol: "arrow.down.circle.fill", color: .blue, title: "shelf.downloads", page: .notch, anchor: "shelf"),
        Item(id: "mic", symbol: "mic.fill", color: .orange, title: "mic.setting", page: .notch, anchor: "notices"),
        Item(id: "power", symbol: "bolt.fill", color: .yellow, title: "power.enable", page: .places, anchor: "power"),
        Item(id: "parcels", symbol: "shippingbox.fill", color: .brown, title: "parcel.title", page: .places, anchor: "parcels"),
        Item(id: "clock", symbol: "briefcase.fill", color: .teal, title: "clock.title", page: .focus, anchor: "clock"),
        Item(id: "cf", symbol: "cloud.fill", color: .orange, title: "cf.enable", page: .limits, anchor: "cloudflare"),
        Item(id: "currency", symbol: "banknote.fill", color: .green, title: "new.currency.title"),
        Item(id: "update", symbol: "arrow.down.app.fill", color: .purple, title: "new.update.title"),
    ]

    /// Funkce, které si člověk zapíná sám – nabízí je i průvodce nastavením.
    static var optional: [Item] { items.filter { $0.page != nil } }

    nonisolated static func applies(to appVersion: String) -> Bool {
        appVersion == version || appVersion.hasPrefix(version + ".")
    }

    /// Ještě neviděné novinky téhle verze.
    static var pending: Bool {
        applies(to: UpdateChecker.currentVersion) && UserDefaults.standard.string(forKey: "whatsNewSeen") != version
    }

    /// Výřez na novinky upozorní jen jednou; položka v nabídce zůstane, dokud se na ně člověk nepodívá.
    static var shouldAnnounce: Bool {
        pending && UserDefaults.standard.string(forKey: "whatsNewAnnounced") != version
    }

    static func markAnnounced() { UserDefaults.standard.set(version, forKey: "whatsNewAnnounced") }

    static func markSeen() {
        UserDefaults.standard.set(version, forKey: "whatsNewSeen")
        UserDefaults.standard.set(version, forKey: "whatsNewAnnounced")
    }
}

struct WhatsNewCard: View {
    @EnvironmentObject var l: L10n

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(l.t("new.title", WhatsNew.version)).font(.headline)
            ForEach(WhatsNew.items) { item in
                HStack(alignment: .top, spacing: 10) {
                    IconTile(symbol: item.symbol, color: item.color, size: 26)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(l.t(item.title)).font(.callout.weight(.semibold))
                        Text(l.t("new.\(item.id)")).font(.caption).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 8)
                    if let page = item.page {
                        Button(l.t("new.setUp")) { AppDelegate.shared.openSettings(page: page, scrollTo: item.anchor) }
                            .controlSize(.small)
                            .accessibilityLabel("\(l.t("new.setUp")): \(l.t(item.title))")
                    }
                }
            }
        }
        .padding(14)
        .frame(maxWidth: 460, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.secondary.opacity(0.08)))
    }
}

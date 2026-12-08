import SwiftUI
import AppKit
import UniformTypeIdentifiers

// Zářkova týdenní karta v Nastavení → Zářek: souhrn práce agentů za minulý (nebo tento) týden,
// s možností uložit ji jako obrázek. Bez názvů projektů v obrázku – ty zůstávají jen v aplikaci.

struct ZarekWeekCard: View {
    let color: ZarekColor
    let accessory: ZarekAccessory
    @EnvironmentObject var recap: RecapStore
    @EnvironmentObject var l: L10n
    @AppStorage("agentsEnabled") private var agentsOn = false
    @State private var showLast = true
    @State private var status: String?

    var body: some View {
        Card(title: l.t("recap.cardTitle")) {
            if !agentsOn && !recap.hasAnyData {
                Text(l.t("recap.off")).font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Button(l.t("agents.enable")) { AppDelegate.shared.openSettings(page: .limits, scrollTo: "agents") }
            } else {
                Picker(l.t("recap.cardTitle"), selection: $showLast) {
                    Text(l.t("recap.lastWeek")).tag(true)
                    Text(l.t("recap.thisWeek")).tag(false)
                }
                .pickerStyle(.segmented).labelsHidden().frame(width: 280)
                if let week = showLast ? recap.lastWeek() : recap.thisWeek() {
                    ZarekWeekSummary(week: week, color: color, accessory: accessory)
                    HStack {
                        if let status { Text(status).font(.caption).foregroundStyle(.secondary) }
                        Spacer()
                        Button(l.t("recap.save")) { save(week) }
                    }
                } else {
                    Text(l.t(showLast ? "recap.emptyLast" : "recap.emptyThis")).font(.callout).foregroundStyle(.secondary)
                }
            }
        }
    }

    /// Obrázek 1080 × 1350 (na sdílení), uložený tam, kam si vybereš.
    private func save(_ week: WeekSummary) {
        let renderer = ImageRenderer(content: ZarekWeekShareImage(week: week, color: color, accessory: accessory))
        renderer.scale = 1
        guard let image = renderer.nsImage, let tiff = image.tiffRepresentation,
              let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.png]
        let day = DateFormatter()
        day.dateFormat = "yyyy-MM-dd"
        panel.nameFieldStringValue = "Zarek-\(day.string(from: week.start)).png"
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            do {
                try png.write(to: url)
                status = l.t("recap.saved")
            } catch {
                status = error.localizedDescription
            }
        }
    }
}

/// Souhrn týdne se Zářkem – v Nastavení.
struct ZarekWeekSummary: View {
    let week: WeekSummary
    let color: ZarekColor
    let accessory: ZarekAccessory
    @EnvironmentObject var l: L10n

    var body: some View {
        HStack(alignment: .top, spacing: 16) {
            ZarekFigure(mood: .happy, accessory: accessory, color: color, tint: ZarekBrain.restingTint, time: 1000.3)
                .frame(width: 64, height: 80)
                .allowsHitTesting(false)
                .padding(.top, 6)
            VStack(alignment: .leading, spacing: 10) {
                Text(RecapText.range(week)).font(.system(size: 12, weight: .semibold)).foregroundStyle(.secondary)
                Grid(alignment: .leading, horizontalSpacing: 22, verticalSpacing: 10) {
                    GridRow {
                        RecapStat(value: RecapText.duration(week.seconds), label: l.t("recap.agentTime"))
                        RecapStat(value: RecapText.number(week.turns), label: l.t("recap.tasksLabel"))
                        RecapStat(value: RecapText.number(week.sessions), label: l.t("recap.sessionsLabel"))
                        RecapStat(value: RecapText.number(week.projects), label: l.t("recap.projectsLabel"))
                    }
                    GridRow {
                        RecapStat(value: "+\(RecapText.number(week.added)) −\(RecapText.number(week.removed))",
                                  label: l.t("recap.lines"))
                        RecapStat(value: RecapText.number(week.files), label: l.t("recap.filesLabel"))
                        RecapStat(value: RecapText.number(week.commands), label: l.t("recap.commandsLabel"))
                        RecapStat(value: "\(RecapText.number(week.allowed)) / \(RecapText.number(week.denied))",
                                  label: l.t("recap.decisionsLabel"))
                    }
                }
                VStack(alignment: .leading, spacing: 3) {
                    if let project = week.topProject { line("folder", l.t("recap.topProject", project)) }
                    if let agent = week.topAgent { line("sparkle", l.t("recap.topAgent", agent)) }
                    if let day = week.busiestDay { line("calendar", l.t("recap.busiestDay", RecapText.weekday(day))) }
                    line("timer", l.t("recap.longest", RecapText.duration(week.longestTurn)))
                    if week.questions + week.plans > 0 {
                        line("questionmark.bubble", l.t("recap.answered", week.questions, week.plans))
                    }
                }
            }
        }
    }

    private func line(_ symbol: String, _ text: String) -> some View {
        Label(text, systemImage: symbol).font(.callout).foregroundStyle(.secondary)
    }
}

/// Obrázek ke sdílení: Zářek visí z černého výřezu, pod ním čísla týdne. Žádné názvy projektů.
struct ZarekWeekShareImage: View {
    let week: WeekSummary
    let color: ZarekColor
    let accessory: ZarekAccessory

    private var l: L10n { L10n.shared }

    var body: some View {
        ZStack(alignment: .top) {
            LinearGradient(colors: [Color(red: 0.13, green: 0.11, blue: 0.16), Color(red: 0.07, green: 0.06, blue: 0.09)],
                           startPoint: .top, endPoint: .bottom)
            VStack(spacing: 0) {
                UnevenRoundedRectangle(bottomLeadingRadius: 44, bottomTrailingRadius: 44)
                    .fill(Color.black)
                    .frame(width: 620, height: 96)
                ZarekFigure(mood: .happy, accessory: accessory, color: color, tint: ZarekBrain.restingTint, time: 1000.3)
                    .frame(width: 230, height: 290)
                    .offset(y: -10)
                Text(l.t("recap.shareTitle")).font(.system(size: 64, weight: .heavy, design: .rounded))
                    .foregroundStyle(.white).padding(.top, 10)
                Text(RecapText.range(week)).font(.system(size: 30, weight: .medium)).foregroundStyle(.white.opacity(0.55))
                    .padding(.top, 4)
                Grid(horizontalSpacing: 70, verticalSpacing: 44) {
                    GridRow {
                        big(RecapText.duration(week.seconds), l.t("recap.agentTime"))
                        big(RecapText.number(week.turns), l.t("recap.tasksLabel"))
                    }
                    GridRow {
                        big("+\(RecapText.number(week.added))", l.t("recap.linesAdded"), tint: Theme.success)
                        big("−\(RecapText.number(week.removed))", l.t("recap.linesRemoved"), tint: Theme.danger)
                    }
                    GridRow {
                        big(RecapText.number(week.files), l.t("recap.filesLabel"))
                        big(RecapText.number(week.allowed), l.t("recap.allowedLabel"))
                    }
                    GridRow {
                        big(RecapText.number(week.commands), l.t("recap.commandsLabel"))
                        big(RecapText.duration(week.longestTurn), l.t("recap.longestLabel"))
                    }
                }
                .padding(.top, 50)
                Spacer()
                Text("Zářez · jinyuhel.cz").font(.system(size: 26, weight: .semibold)).foregroundStyle(.white.opacity(0.4))
                    .padding(.bottom, 44)
            }
        }
        .frame(width: 1080, height: 1350)
        .environment(\.colorScheme, .dark)
    }

    private func big(_ value: String, _ label: String, tint: Color = .white) -> some View {
        VStack(spacing: 6) {
            Text(value).font(.system(size: 68, weight: .bold, design: .rounded).monospacedDigit()).foregroundStyle(tint)
                .lineLimit(1).minimumScaleFactor(0.5)
            Text(label).font(.system(size: 26, weight: .medium)).foregroundStyle(.white.opacity(0.6))
        }
        .frame(width: 400)
    }
}

import SwiftUI
import AppKit
import EventKit
import ApplicationServices

/// Průvodce nastavením: všechna oprávnění a limity Claude na jednom místě, s živými stavy.
final class SetupModel: ObservableObject {
    @Published var calendar = false
    @Published var reminders = false
    @Published var accessibility = false
    @Published var claudeInstalled = false
    @Published var claudeLoggedIn = false
    @Published var claudeBusy = false

    private var timer: Timer?
    private var checking = false

    static let claudePath = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".local/bin/claude").path

    var allRequiredDone: Bool { calendar && reminders && accessibility }

    func startPolling() {
        refresh()
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in self?.refresh() }
    }

    func stopPolling() { timer?.invalidate(); timer = nil }

    func refresh() {
        calendar = EKEventStore.authorizationStatus(for: .event) == .fullAccess
        reminders = EKEventStore.authorizationStatus(for: .reminder) == .fullAccess
        accessibility = AXIsProcessTrusted()
        claudeInstalled = FileManager.default.isExecutableFile(atPath: Self.claudePath)
        guard claudeInstalled, !checking else { if !claudeInstalled { claudeLoggedIn = false }; return }
        checking = true
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let logged = Self.isLoggedIn()
            DispatchQueue.main.async {
                guard let self else { return }
                self.checking = false
                if logged && !self.claudeLoggedIn { AppDelegate.shared.usage.refresh() }
                self.claudeLoggedIn = logged
                if logged { self.claudeBusy = false }
            }
        }
    }

    /// `claude auth status` vrací JSON s „loggedIn“ (bez tokenů).
    static func isLoggedIn() -> Bool {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: claudePath)
        p.arguments = ["auth", "status"]
        let out = Pipe()
        p.standardOutput = out
        p.standardError = Pipe()
        guard (try? p.run()) != nil else { return false }
        p.waitUntilExit()
        let data = out.fileHandleForReading.readDataToEndOfFile()
        let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        return json?["loggedIn"] as? Bool ?? false
    }

    // MARK: Akce

    func grantCalendar() { AppDelegate.shared.events.requestAccess() }

    func grantAccessibility() {
        ClipboardStore.requestAccessibility()
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    /// Jedním kliknutím: zapne limity, propojí stavový řádek a v Terminálu nainstaluje + přihlásí Claude Code.
    func setupClaude(czech: Bool) {
        claudeBusy = true
        UserDefaults.standard.set(true, forKey: "usageEnabled")
        try? UsageMonitor.installBridge()

        let install = claudeInstalled ? "" : """
        echo "\(czech ? "1/2  Instaluji Claude Code (oficiální instalátor z claude.ai)…" : "1/2  Installing Claude Code (official installer from claude.ai)…")"
        curl -fsSL https://claude.ai/install.sh | bash || { echo; echo "\(czech ? "Instalace selhala. Zkontroluj připojení k internetu a zkus to znovu." : "Installation failed. Check your internet connection and try again.")"; read; exit 1; }
        echo

        """
        let script = """
        #!/bin/zsh
        clear
        echo "────────────────────────────────────────────"
        echo "  Zářez · \(czech ? "nastavení limitů Claude" : "Claude limits setup")"
        echo "────────────────────────────────────────────"
        echo
        \(install)echo "\(czech ? "2/2  Přihlášení: otevře se prohlížeč, přihlas se svým účtem Claude (Pro/Max)." : "2/2  Sign-in: a browser will open, sign in with your Claude account (Pro/Max).")"
        echo
        "$HOME/.local/bin/claude" auth login --claudeai
        echo
        echo "✅ \(czech ? "Hotovo! Tohle okno můžeš zavřít. Limity se ve Zářezu objeví do pár minut." : "Done! You can close this window. Limits will appear in Zářez within a few minutes.")"
        """
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Zarez")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let file = dir.appendingPathComponent("Nastavit-Claude.command")
        do {
            try script.write(to: file, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.path)
            NSWorkspace.shared.open(file) // otevře se v Terminálu
        } catch {
            claudeBusy = false
        }
    }
}

struct SetupWizardView: View {
    @EnvironmentObject var l: L10n
    @EnvironmentObject var setup: SetupModel
    @AppStorage("usageEnabled") private var usageEnabled = false
    @EnvironmentObject var contacts: ContactsService
    var onClose: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 12) {
                IconTile(symbol: "rectangle.topthird.inset.filled", color: .orange, size: 52)
                VStack(alignment: .leading, spacing: 2) {
                    Text(l.t("setup.title")).font(.title2.bold())
                    Text(l.t("setup.subtitle")).foregroundStyle(.secondary)
                }
            }

            StepCard(icon: "calendar", color: .red, title: l.t("setup.cal.title"), text: l.t("setup.cal.text"),
                     done: setup.calendar && setup.reminders, button: l.t("setup.allow"), action: setup.grantCalendar)

            StepCard(icon: "hand.tap.fill", color: .blue, title: l.t("setup.ax.title"), text: l.t("setup.ax.text"),
                     done: setup.accessibility, button: l.t("setup.openSettings"), action: setup.grantAccessibility)

            StepCard(icon: "person.crop.circle.fill", color: .brown, title: l.t("contacts.title"), text: l.t("contacts.text"),
                     done: contacts.access, button: l.t("setup.allow"), optional: true, action: contacts.requestAccess)

            StepCard(icon: "music.note", color: .pink, title: l.t("setup.music.title"), text: l.t("setup.music.text"),
                     done: nil, button: nil, action: {})

            StepCard(icon: "gauge.with.dots.needle.67percent", color: .orange, title: l.t("setup.claude.title"),
                     text: l.t(setup.claudeLoggedIn ? "setup.claude.done" : setup.claudeBusy ? "setup.claude.busy" : "setup.claude.text"),
                     done: setup.claudeLoggedIn && usageEnabled,
                     button: l.t(setup.claudeInstalled ? "setup.claude.login" : "setup.claude.install"),
                     optional: true,
                     action: { setup.setupClaude(czech: l.isCzech) })

            // Další funkce: jeden řádek s nabídkou – mřížka tlačítek by průvodce natáhla přes výšku menšího displeje.
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: "sparkles").font(.system(size: 18, weight: .semibold)).foregroundStyle(.white)
                    .frame(width: 36, height: 36)
                    .background(RoundedRectangle(cornerRadius: 9).fill(Color.purple.gradient))
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(l.t("setup.more.title")).font(.headline)
                        Text(l.t("setup.optional")).font(.caption2).padding(.horizontal, 5).padding(.vertical, 1)
                            .background(Capsule().fill(Color.secondary.opacity(0.2)))
                    }
                    Text(l.t("setup.more.text")).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 8)
                Menu(l.t("new.setUp")) {
                    Button(l.t("setup.more.agents")) { AppDelegate.shared.openSettings(page: .limits, scrollTo: "agents") }
                    ForEach(WhatsNew.optional) { item in
                        Button(l.t(item.title)) { AppDelegate.shared.openSettings(page: item.page ?? .general, scrollTo: item.anchor) }
                    }
                }
                .fixedSize()
            }
            .padding(12)
            .background(RoundedRectangle(cornerRadius: 12).fill(Color.secondary.opacity(0.08)))

            HStack {
                Text(l.t("setup.footer")).font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button(l.t(setup.allRequiredDone ? "setup.finish" : "setup.later")) { onClose() }
                    .keyboardShortcut(.defaultAction)
                    .controlSize(.large)
            }
        }
        .padding(24)
        .padding(.top, 14)
        .frame(width: 560)
        .onAppear { setup.startPolling() }
        .onDisappear { setup.stopPolling() }
    }
}

private struct StepCard: View {
    let icon: String
    let color: Color
    let title: String
    let text: String
    let done: Bool?          // nil = není potřeba nic dělat
    let button: String?
    var optional = false
    let action: () -> Void
    @EnvironmentObject var l: L10n

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: icon).font(.system(size: 18, weight: .semibold)).foregroundStyle(.white)
                .frame(width: 36, height: 36)
                .background(RoundedRectangle(cornerRadius: 9).fill(color.gradient))
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(title).font(.headline)
                    if optional {
                        Text(l.t("setup.optional")).font(.caption2).padding(.horizontal, 5).padding(.vertical, 1)
                            .background(Capsule().fill(Color.secondary.opacity(0.2)))
                    }
                }
                Text(text).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            if done == true {
                Label(l.t("setup.done"), systemImage: "checkmark.circle.fill").foregroundStyle(.green).labelStyle(.titleAndIcon)
                    .font(.callout.weight(.semibold))
            } else if let button, done == false {
                Button(button, action: action).controlSize(.regular).buttonStyle(.borderedProminent)
            } else if done == nil {
                Image(systemName: "info.circle").foregroundStyle(.secondary)
            }
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 12).fill(Color.secondary.opacity(0.08)))
    }
}

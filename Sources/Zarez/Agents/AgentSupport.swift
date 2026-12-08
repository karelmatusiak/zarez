import Foundation
import AppKit

/// Čas pro převzatý kód Nosy Notch (tam umí i „virtuální“ čas pro nahrávání videí – Zářez to nepotřebuje).
enum Clock {
    static func now() -> Date { Date() }

    static func after(_ seconds: TimeInterval, execute work: DispatchWorkItem) {
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work)
    }

    static func after(_ seconds: TimeInterval, _ block: @escaping @MainActor () -> Void) {
        after(seconds, execute: DispatchWorkItem { MainActor.assumeIsolated(block) })
    }
}

/// Nastavení agentů (UserDefaults).
enum AgentPrefs {
    static let port: UInt16 = EventServer.defaultPort
    static var enabled: Bool { UserDefaults.standard.bool(forKey: "agentsEnabled") }
    static var approvalsInNotch: Bool { UserDefaults.standard.bool(forKey: "agentApprovals") }
    /// Otázky (AskUserQuestion) a plány (ExitPlanMode) Claude Code ve výřezu.
    static var interactionsInNotch: Bool { UserDefaults.standard.bool(forKey: "agentInteractions") }
    static let cursorApprovals = false
    static var remindAfterFiveMinutes: Bool { UserDefaults.standard.bool(forKey: "agentReminders") }
    static var celebrate: Bool { UserDefaults.standard.bool(forKey: "agentCelebrate") }
}

/// Překlady textů převzatého kódu (stav agenta, nástroje).
enum AgentText {
    private static let cs: [String: String] = [
        "Ready": "Připraven", "Thinking": "Přemýšlí", "Waiting for you": "Čeká na tebe",
        "Compacting context": "Zhušťuje kontext", "Done": "Hotovo", "Error": "Chyba",
        "Running": "Spouští", "Editing": "Upravuje", "Reading": "Čte", "Searching": "Hledá",
        "Writing": "Píše", "Fetching": "Stahuje", "Researching": "Zkoumá", "Delegating": "Deleguje",
        "Planning": "Plánuje", "Looking": "Prohlíží", "Browsing": "Prochází web",
    ]

    static func t(_ en: String) -> String {
        guard L10n.shared.isCzech else { return en }
        if en.hasPrefix("Using ") { return "Používá " + en.dropFirst(6) }
        return cs[en] ?? en
    }

    static func mayIUse(_ tool: String, _ target: String) -> String {
        L10n.shared.isCzech ? "Smím použít \(tool)\(target)?" : "May I use \(tool)\(target)?"
    }

    static func needsAttention(_ agent: String) -> String {
        L10n.shared.isCzech ? "\(agent) potřebuje tvou pozornost" : "\(agent) needs your attention"
    }

    static func toolCalls(_ n: Int) -> String {
        guard L10n.shared.isCzech else { return n == 1 ? "1 tool call" : "\(n) tool calls" }
        return "\(n) " + CzechCalendar.plural(n, "nástroj", "nástroje", "nástrojů")
    }

    /// Aplikace, ve které relace běží (podle $__CFBundleIdentifier nebo $TERM_PROGRAM z háčku).
    static func hostApp(bundleID: String?, termProgram: String?) -> NSRunningApplication? {
        let map = ["Apple_Terminal": "com.apple.Terminal", "iTerm.app": "com.googlecode.iterm2",
                   "vscode": "com.microsoft.VSCode", "WarpTerminal": "dev.warp.Warp-Stable", "ghostty": "com.mitchellh.ghostty"]
        for id in [bundleID, termProgram.flatMap { map[$0] }].compactMap({ $0 }) {
            if let app = NSRunningApplication.runningApplications(withBundleIdentifier: id).first { return app }
        }
        return nil
    }
}

/// Zaplnění kontextového okna (převzato z Nosy Notch, Usage.swift).
enum AgentContext {
    /// Codex: poslední událost `token_count` – tokeny posledního požadavku proti velikosti kontextu modelu.
    static func codex(transcriptPath: String) -> Double? {
        guard let h = FileHandle(forReadingAtPath: (transcriptPath as NSString).expandingTildeInPath) else { return nil }
        defer { try? h.close() }
        let size = (try? h.seekToEnd()) ?? 0
        try? h.seek(toOffset: size > 512_000 ? size - 512_000 : 0)
        guard let data = try? h.readToEnd() else { return nil }
        let text = String(decoding: data, as: UTF8.self)
        for line in text.split(separator: "\n").reversed() where line.contains("\"model_context_window\"") {
            guard let json = (try? JSONSerialization.jsonObject(with: Data(line.utf8))) as? [String: Any],
                  let info = find("model_context_window", in: json),
                  let window = (info["model_context_window"] as? NSNumber)?.doubleValue, window > 0,
                  let last = info["last_token_usage"] as? [String: Any],
                  let tokens = (last["input_tokens"] as? NSNumber)?.doubleValue else { continue }
            return min(100, tokens / window * 100)
        }
        return nil
    }

    private static func find(_ key: String, in object: Any) -> [String: Any]? {
        guard let dict = object as? [String: Any] else { return nil }
        if dict[key] != nil { return dict }
        for v in dict.values { if let f = find(key, in: v) { return f } }
        return nil
    }
}

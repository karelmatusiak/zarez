// Převzato z Nosy Notch (https://github.com/ddkbs/nosynotch), Chat.swift
// Copyright (c) 2026 David Kubus · MIT License · upraveno pro Zářez
import AppKit
import ApplicationServices

/// Jeden řádek konverzace načtený z přepisu agenta.
struct ChatMessage: Identifiable, Equatable {
    enum Role { case user, assistant }
    let id: String
    let role: Role
    let text: String
}

/// Načte poslední zprávy z přepisu Claude Code (`~/.claude/projects/…jsonl`) nebo Codexu (`rollout-*.jsonl`).
enum ChatTranscript {
    static func messages(at path: String, limit: Int = 12) -> [ChatMessage] {
        guard let text = tail(of: path) else { return [] }
        var result: [ChatMessage] = []
        for (index, line) in text.split(separator: "\n").enumerated() {
            guard let data = line.data(using: .utf8),
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { continue }
            if let message = claudeMessage(obj, index: index) ?? codexMessage(obj, index: index) {
                // Několik textových bloků asistenta za sebou = jedna odpověď.
                if let last = result.last, last.role == .assistant, message.role == .assistant {
                    result[result.count - 1] = ChatMessage(id: last.id, role: .assistant, text: last.text + "\n\n" + message.text)
                } else {
                    result.append(message)
                }
            }
        }
        return Array(result.suffix(limit))
    }

    private static func claudeMessage(_ obj: [String: Any], index: Int) -> ChatMessage? {
        guard let type = obj["type"] as? String, type == "user" || type == "assistant",
              obj["isMeta"] as? Bool != true, obj["isSidechain"] as? Bool != true,
              let message = obj["message"] as? [String: Any] else { return nil }
        let role: ChatMessage.Role = type == "user" ? .user : .assistant
        var text = ""
        if let content = message["content"] as? String {
            text = content
        } else if let blocks = message["content"] as? [[String: Any]] {
            text = blocks.compactMap { $0["type"] as? String == "text" ? $0["text"] as? String : nil }.joined(separator: "\n")
        }
        return make(role: role, text: text, id: (obj["uuid"] as? String) ?? "c\(index)")
    }

    private static func codexMessage(_ obj: [String: Any], index: Int) -> ChatMessage? {
        guard obj["type"] as? String == "response_item", let payload = obj["payload"] as? [String: Any],
              payload["type"] as? String == "message", let roleName = payload["role"] as? String,
              roleName == "user" || roleName == "assistant",
              let blocks = payload["content"] as? [[String: Any]] else { return nil }
        let text = blocks.compactMap { block -> String? in
            let type = block["type"] as? String
            return type == "input_text" || type == "output_text" ? block["text"] as? String : nil
        }.joined(separator: "\n")
        return make(role: roleName == "user" ? .user : .assistant, text: text, id: "x\(index)")
    }

    private static func make(role: ChatMessage.Role, text: String, id: String) -> ChatMessage? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        // Vložený kontext (příkazy, prostředí, systémové připomínky) – nic, co by kdo psal.
        let hidden = ["<command-", "<local-command", "<environment_context", "<user_instructions", "<system-reminder",
                      "Caveat: The messages below", "[Request interrupted", "<permissions instructions"]
        if role == .user, hidden.contains(where: { trimmed.hasPrefix($0) }) { return nil }
        let short = trimmed.count > 1_500 ? String(trimmed.prefix(1_499)) + "…" : trimmed
        return ChatMessage(id: id, role: role, text: short)
    }

    private static func tail(of path: String, bytes: UInt64 = 384 * 1024) -> String? {
        let expanded = (path as NSString).expandingTildeInPath
        guard let handle = FileHandle(forReadingAtPath: expanded) else { return nil }
        defer { try? handle.close() }
        let size = (try? handle.seekToEnd()) ?? 0
        try? handle.seek(toOffset: size > bytes ? size - bytes : 0)
        guard let data = try? handle.readToEnd() else { return nil }
        var text = String(decoding: data, as: UTF8.self)
        if size > bytes, let newline = text.firstIndex(of: "\n") { text = String(text[text.index(after: newline)...]) }
        return text
    }
}

/// Pošle odpověď z výřezu do relace.
@MainActor
enum ReplySender {
    enum Result: Equatable {
        case typed(app: String)
        case background
        case needsAccessibility
        case noApp
        case failed(String)

        var message: String {
            let cs = L10n.shared.isCzech
            switch self {
            case .typed(let app): return cs ? "Odesláno do \(app)" : "Sent to \(app)"
            case .background: return cs ? "Odesláno – běží na pozadí" : "Sent – running in the background"
            case .needsAccessibility:
                return cs ? "Povol Zářez v Soukromí a zabezpečení → Zpřístupnění a pošli znovu."
                          : "Allow Zářez under Privacy & Security → Accessibility, then send again."
            case .noApp:
                return cs ? "Nenašel jsem okno relace. Zkus režim „na pozadí“ v Nastavení."
                          : "Couldn't find the session's app. Try “background” mode in Settings."
            case .failed(let why): return why
            }
        }
    }

    /// „type“ = vložit do aplikace relace a odeslat Enterem · „background“ = `claude --resume` / `codex exec resume`.
    static var mode: String { UserDefaults.standard.string(forKey: "agentReplyMode") ?? "type" }

    static func send(_ text: String, to session: Session, completion: @escaping @MainActor (Result) -> Void) {
        if mode == "background", session.agent != .cursor {
            return completion(runInBackground(text, session: session))
        }
        typeIntoApp(text, session: session, completion: completion)
    }

    /// Přepne do aplikace relace, vloží text a stiskne Enter. Schránku pak vrátí, jak byla.
    private static func typeIntoApp(_ text: String, session: Session, completion: @escaping @MainActor (Result) -> Void) {
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        guard AXIsProcessTrustedWithOptions(options) else { return completion(.needsAccessibility) }
        guard let app = AgentText.hostApp(bundleID: session.hostBundleID, termProgram: session.termProgram) else {
            return completion(.noApp)
        }
        app.activate()
        let appName = app.localizedName ?? session.agent.name
        let pasteboard = NSPasteboard.general
        let saved = pasteboard.pasteboardItems?.compactMap { item -> NSPasteboardItem? in
            let copy = NSPasteboardItem()
            for type in item.types { if let data = item.data(forType: type) { copy.setData(data, forType: type) } }
            return copy
        } ?? []

        DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) {
            MainActor.assumeIsolated {
                pasteboard.clearContents()
                // Označit jako dočasné, ať se odpověď neuloží do historie schránky.
                pasteboard.setString(text, forType: .string)
                pasteboard.setString("", forType: NSPasteboard.PasteboardType("org.nspasteboard.TransientType"))
                key(9, command: true)          // ⌘V
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.18) {
                    MainActor.assumeIsolated {
                        key(36)                // Enter
                        completion(.typed(app: appName))
                    }
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
                    MainActor.assumeIsolated {
                        pasteboard.clearContents()
                        if !saved.isEmpty { pasteboard.writeObjects(saved) }
                    }
                }
            }
        }
    }

    private static func key(_ code: CGKeyCode, command: Bool = false) {
        let source = CGEventSource(stateID: .combinedSessionState)
        for down in [true, false] {
            let event = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: down)
            if command { event?.flags = .maskCommand }
            event?.post(tap: .cghidEventTap)
        }
    }

    /// `claude --resume <id> -p <text>` / `codex exec resume <id> <text>` ve složce relace.
    /// Odpověď se objeví v přepisu a výřez ji ukáže jako každý jiný běh.
    private static func runInBackground(_ text: String, session: Session) -> Result {
        // Id přišlo z háčku: jen tvar UUID, aby ho CLI nikdy nevyložilo jako přepínač nebo cestu.
        guard UUID(uuidString: session.id) != nil else {
            return .failed(L10n.shared.isCzech ? "Tuhle relaci nejde obnovit na pozadí (neznámé id)."
                                               : "This session can't be resumed in the background (unknown id).")
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/zsh")
        // Id a text jdou jako argumenty ($1, $2), nikdy se nevkládají do příkazu.
        let command = session.agent == .codex ? #"codex exec resume "$1" "$2""# : #"claude --resume="$1" -p "$2""#
        process.arguments = ["-lc", command, "zarez", session.id, text]
        if let cwd = session.cwd { process.currentDirectoryURL = URL(fileURLWithPath: cwd) }
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
            return .background
        } catch {
            let cs = L10n.shared.isCzech
            return .failed((cs ? "Nepodařilo se spustit \(session.agent.name): " : "Couldn't start \(session.agent.name): ")
                           + error.localizedDescription)
        }
    }
}

// Převzato z Nosy Notch (https://github.com/ddkbs/nosynotch) a upraveno pro Zářez.
// Copyright (c) 2026 David Kubus · MIT License (plné znění v THIRD_PARTY_NOTICES.md).

import Foundation
import Security

/// Shared secret between the permission hook and the app. The app prefixes every decision with it and the hook
/// only passes on answers that start with it, so nothing else listening on the port (e.g. another user's process
/// while Nosy Notch isn't running) can approve a command. Stored in `~/.nosynotch/approval-token` (0600) so the
/// `npx nosynotch` CLI writes the exact same hook command.
enum ApprovalToken {
    static var url: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Zarez", isDirectory: true)
            .appendingPathComponent("approval-token.v2")
    }

    static let value: String = {
        // Verze 2: token se jednou vyměnil (starý mohl uniknout přes kartu bez klíče nebo čitelnou zálohu).
        try? FileManager.default.removeItem(at: url.deletingLastPathComponent().appendingPathComponent("approval-token"))
        if let existing = try? String(contentsOf: url, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines),
           existing.count >= 16, existing.allSatisfy({ $0.isHexDigit }) {
            return existing
        }
        var bytes = [UInt8](repeating: 0, count: 16)
        if SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) != errSecSuccess {
            bytes = (0..<16).map { _ in UInt8.random(in: 0...255) }
        }
        let token = bytes.map { String(format: "%02x", $0) }.joined()
        let fm = FileManager.default
        try? fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        fm.createFile(atPath: url.path, contents: Data(token.utf8), attributes: [.posixPermissions: 0o600])
        return token
    }()
}

/// Second secret, in the other direction: every hook we install (Claude Code, Codex, Cursor, Gemini, status line)
/// sends it in `X-Zarez-Auth`, so only they can report events or put a question, plan or approval in the notch. A process that fakes one gets no card – and so can't fish for the user's
/// answer or for `ApprovalToken`. Kept apart from the token: whoever sees the header still can't forge a reply.
enum HookAuth {
    static var url: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Zarez", isDirectory: true)
            .appendingPathComponent("hook-auth.v2")
    }

    static let value: String = {
        try? FileManager.default.removeItem(at: url.deletingLastPathComponent().appendingPathComponent("hook-auth"))
        if let existing = try? String(contentsOf: url, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines),
           existing.count >= 16, existing.allSatisfy({ $0.isHexDigit }) {
            return existing
        }
        var bytes = [UInt8](repeating: 0, count: 16)
        if SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) != errSecSuccess {
            bytes = (0..<16).map { _ in UInt8.random(in: 0...255) }
        }
        let secret = bytes.map { String(format: "%02x", $0) }.joined()
        let fm = FileManager.default
        try? fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        fm.createFile(atPath: url.path, contents: Data(secret.utf8), attributes: [.posixPermissions: 0o600])
        return secret
    }()
}

/// A permission request that waits for an answer in the notch.
struct PendingApproval: Identifiable, Equatable {
    let id = UUID()
    let sessionID: String
    let agent: Agent
    let tool: ToolActivity
    /// Claude Code's "always allow" suggestions we can safely pass back (rules / directories, never mode switches).
    let alwaysRules: [[String: Any]]
    /// Přesně to, co se spustí (příkaz, soubor, adresa) – popis od agenta může být zavádějící.
    var exact: String? = nil
    let createdAt = Clock.now()

    var canAlwaysAllow: Bool { !alwaysRules.isEmpty }

    static func == (a: PendingApproval, b: PendingApproval) -> Bool { a.id == b.id }
}

enum ApprovalDecision {
    case allow, alwaysAllow, deny
}

/// Holds the open permission hooks until the user clicks Allow / Deny in the notch, answers in the terminal,
/// or the request times out (then the hook returns nothing and the agent falls back to its own prompt).
@MainActor
final class ApprovalCenter: ObservableObject {
    @Published private(set) var pending: [PendingApproval] = [] {
        didSet { onChange?() }
    }

    var onChange: (() -> Void)?

    private var replies: [UUID: (String?) -> Void] = [:]
    private var timeouts: [UUID: DispatchWorkItem] = [:]

    /// Claude Code shows its own dialog while the hook waits, so the notch can wait almost as long as the hook
    /// may run (600 s). Codex only shows its prompt once the hook returns – don't keep it hidden for long.
    static func waitTime(for agent: Agent) -> TimeInterval {
        agent == .claude ? 570 : 45   // Codex and Cursor only show their own prompt after the hook returns
    }

    func pending(for sessionID: String) -> PendingApproval? {
        pending.last { $0.sessionID == sessionID }
    }

    /// A `PermissionRequest` hook is waiting. `reply` sends the hook's stdout (nil = no decision).
    /// Returns the card's id, or nil when it was answered right away (nothing to show).
    @discardableResult
    func add(_ event: HookEvent, reply: @escaping (String?) -> Void) -> UUID? {
        guard AgentPrefs.approvalsInNotch, event.name == "PermissionRequest" else { reply(nil); return nil }
        // Otázku a plán nestačí jen „povolit“ (potřebují odpověď) – ty má na starosti InteractionCenter, jinak terminál.
        if InteractionCenter.tools.contains(event.toolName ?? "") { reply(nil); return nil }
        if event.agent == .cursor && !AgentPrefs.cursorApprovals { reply(nil); return nil }

        let rules = event.agent == .claude ? event.permissionSuggestions.filter(Self.isSafeAlwaysRule) : []
        var approval = PendingApproval(sessionID: event.sessionID, agent: event.agent,
                                       tool: ToolActivity(name: event.toolName ?? "Tool", input: event.toolInput),
                                       alwaysRules: rules)
        let input = event.toolInput
        approval.exact = (input["command"] as? String) ?? (input["file_path"] as? String) ?? (input["url"] as? String)
            ?? (input["path"] as? String) ?? (input["pattern"] as? String)
        // Nástroje MCP a jiné bez „příkazu“: ukázat celé argumenty, ať se neschvaluje naslepo.
        if approval.exact == nil, !input.isEmpty,
           let data = try? JSONSerialization.data(withJSONObject: input, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]) {
            let json = String(decoding: data, as: UTF8.self)
            approval.exact = json.count > 6000 ? String(json.prefix(6000)) + "\n…" : json
        }
        replies[approval.id] = reply
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated { self?.finish(approval.id, output: nil) }
        }
        timeouts[approval.id] = work
        Clock.after(Self.waitTime(for: event.agent), execute: work)
        pending.append(approval)
        return approval.id
    }

    /// The waiting hook went away (answered in the terminal, Esc, agent quit) – drop the card.
    func hookGone(_ id: UUID) {
        guard pending.contains(where: { $0.id == id }) else { return }
        finish(id, output: nil)
    }

    func decide(_ id: UUID, _ decision: ApprovalDecision) {
        guard let approval = pending.first(where: { $0.id == id }) else { return }
        if approval.agent == .cursor {
            // Cursor's permission hooks: {"permission": "allow" | "deny"}.
            let output: [String: Any] = decision == .deny
                ? ["permission": "deny", "user_message": "Zamítnuto ve Zářezu.", "agent_message": "The user denied this command."]
                : ["permission": "allow"]
            let json = (try? JSONSerialization.data(withJSONObject: output)).flatMap { String(data: $0, encoding: .utf8) }
            return finish(id, output: json)
        }
        var body: [String: Any]
        switch decision {
        case .allow:
            body = ["behavior": "allow"]
            RecapStore.shared.note(.allow)
        case .alwaysAllow:
            body = ["behavior": "allow"]
            if approval.agent == .claude, approval.canAlwaysAllow { body["updatedPermissions"] = approval.alwaysRules }
            RecapStore.shared.note(.always)
        case .deny:
            body = ["behavior": "deny", "message": "The user denied this in Zářez."]
            RecapStore.shared.note(.deny)
        }
        let output: [String: Any] = ["hookSpecificOutput": ["hookEventName": "PermissionRequest", "decision": body]]
        let json = (try? JSONSerialization.data(withJSONObject: output)).flatMap { String(data: $0, encoding: .utf8) }
        finish(id, output: json)
    }

    /// Give the request back to the agent's own prompt (✕ in the notch).
    func release(_ id: UUID) {
        finish(id, output: nil)
    }

    /// The request was answered elsewhere (terminal, Codex app): the tool ran, or the turn moved on.
    /// Other tools of the same session (Claude runs some in parallel) don't count.
    func observe(_ event: HookEvent) {
        let endsTurn = ["UserPromptSubmit", "Stop", "StopFailure", "Interrupt", "SessionEnd"].contains(event.name)
        let toolDone = ["PostToolUse", "PostToolUseFailure"].contains(event.name)
        guard endsTurn || toolDone else { return }
        let finished = event.toolName.map { ToolActivity(name: $0, input: event.toolInput) }
        for approval in pending where approval.sessionID == event.sessionID {
            if endsTurn || finished == approval.tool { finish(approval.id, output: nil) }
        }
    }

    private func finish(_ id: UUID, output: String?) {
        timeouts.removeValue(forKey: id)?.cancel()
        pending.removeAll { $0.id == id }
        replies.removeValue(forKey: id)?(output.map { "\(ApprovalToken.value) \($0)" })
    }

    /// Only rule and directory suggestions – a `setMode` suggestion would e.g. switch the whole session to
    /// "accept edits", which is more than "always allow this".
    private static func isSafeAlwaysRule(_ suggestion: [String: Any]) -> Bool {
        guard let type = suggestion["type"] as? String else { return false }
        if type == "addRules" { return (suggestion["behavior"] as? String) == "allow" }
        return type == "addDirectories"
    }
}

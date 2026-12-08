// Převzato z Nosy Notch (https://github.com/ddkbs/nosynotch) a upraveno pro Zářez.
// Copyright (c) 2026 David Kubus · MIT License (plné znění v THIRD_PARTY_NOTICES.md).

import Foundation

/// A single event forwarded by a Claude Code or Codex hook (the hook's stdin JSON, posted to our local server).
///
/// See https://docs.claude.com/en/docs/claude-code/hooks for the payload shape. We decode leniently
/// with `JSONSerialization` because fields differ per event and new ones get added over time.
struct HookEvent {
    let name: String
    /// Which agent sent it (`?agent=codex` in the hook URL; Claude Code hooks don't set it).
    let agent: Agent
    /// Cursor also runs the hooks in `~/.claude/settings.json`. Such a duplicate carries `cursor_version` but
    /// arrives through a Claude hook URL.
    let isCursorViaClaudeHook: Bool
    let sessionID: String
    let cwd: String?
    let transcriptPath: String?
    let toolName: String?
    let toolInput: [String: Any]
    /// `PostToolUse`: what the tool returned (Claude Code's Edit / Write carry `structuredPatch`).
    let toolResponse: [String: Any]
    let message: String?
    let notificationType: String?
    let prompt: String?
    let lastAssistantMessage: String?
    /// `StopFailure`: error code (rate_limit, overloaded, …) and optional details.
    let error: String?
    let errorDetails: String?
    /// `PermissionRequest` (Claude Code): the "always allow" options the terminal dialog offers.
    let permissionSuggestions: [[String: Any]]
    /// Context-window fill (0–100) when the event tells it (Cursor's `afterAgentResponse`).
    let contextPercent: Double?

    /// Value of `$TERM_PROGRAM` in the shell that ran the hook (e.g. "iTerm.app", "Apple_Terminal", "vscode").
    let termProgram: String?
    /// Value of `$__CFBundleIdentifier` — the bundle id of the app Claude Code runs in, if macOS set it.
    let hostBundleID: String?
    /// The agent runs in an SSH session (`$SSH_CONNECTION`) – nobody is likely watching this Mac's notch.
    let viaSSH: Bool

    init?(data: Data, headers: [String: String] = [:], query: [String: String] = [:]) {
        guard let object = try? JSONSerialization.jsonObject(with: data),
              let json = object as? [String: Any]
        else { return nil }
        let queried = Agent(query: query["agent"])
        // Gemini (Antigravity) neposílá název události v JSON – háček ho dává do adresy.
        guard let name = (json["hook_event_name"] as? String) ?? (queried == .gemini ? query["event"] : nil)
        else { return nil }

        let fromCursor = json["cursor_version"] != nil
        let agent: Agent = fromCursor ? .cursor : queried
        self.agent = agent
        self.isCursorViaClaudeHook = fromCursor && queried != .cursor
        if agent == .cursor {
            // Cursor names its hooks differently (camelCase) and keys sessions by conversation.
            self.name = Self.cursorEventName(name, status: json["status"] as? String, sandboxed: json["sandbox"] as? Bool == true)
            self.sessionID = (json["conversation_id"] as? String) ?? (json["session_id"] as? String) ?? "cursor"
            self.cwd = (json["cwd"] as? String) ?? (json["workspace_roots"] as? [String])?.first
        } else if agent == .gemini {
            self.name = Self.geminiEventName(name, json: json)
            self.sessionID = (json["conversationId"] as? String) ?? "gemini"
            self.cwd = (json["workspacePaths"] as? [String])?.first
        } else {
            self.name = name
            self.sessionID = (json["session_id"] as? String) ?? "default"
            self.cwd = json["cwd"] as? String
        }
        // Přepis Gemini má jiný formát než Claude Code – konverzace ve výřezu ho neumí číst.
        self.transcriptPath = agent == .gemini ? nil : json["transcript_path"] as? String
        if agent == .gemini {
            let call = (json["toolCall"] as? [String: Any]) ?? [:]
            self.toolName = call["name"] as? String
            self.toolInput = Self.geminiArgs((call["args"] as? [String: Any]) ?? [:])
        } else if agent == .cursor, name == "beforeShellExecution" {
            // Same shape as Cursor's preToolUse / postToolUse for its Shell tool, so they match up.
            self.toolName = "Shell"
            self.toolInput = ["command": (json["command"] as? String) ?? ""]
        } else {
            self.toolName = json["tool_name"] as? String
            self.toolInput = (json["tool_input"] as? [String: Any]) ?? [:]
        }
        self.toolResponse = (json["tool_response"] as? [String: Any]) ?? [:]
        self.contextPercent = agent == .cursor ? Self.cursorContext(json) : nil
        self.message = json["message"] as? String
        self.notificationType = json["notification_type"] as? String
        self.prompt = (json["prompt"] as? String) ?? (agent == .gemini ? json["lastUserInput"] as? String : nil)
        self.lastAssistantMessage = (json["last_assistant_message"] as? String)
            ?? (agent == .cursor ? json["text"] as? String : nil)
        if agent == .gemini {
            // Stop: důvod ukončení jako kód, text chyby jako podrobnosti.
            self.error = (json["terminationReason"] as? String)?.lowercased()
            self.errorDetails = (json["error"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        } else {
            self.error = (json["error"] as? String) ?? (agent == .cursor && json["status"] as? String == "error" ? "error" : nil)
            self.errorDetails = json["error_details"] as? String
        }
        self.permissionSuggestions = (json["permission_suggestions"] as? [[String: Any]]) ?? []
        self.termProgram = headers["x-term-program"].flatMap { $0.isEmpty ? nil : $0 }
        self.hostBundleID = headers["x-bundle-id"].flatMap { $0.isEmpty ? nil : $0 }
        self.viaSSH = headers["x-ssh"] == "1"
    }

    /// Cursor hook → the Claude Code name the store understands.
    static func cursorEventName(_ name: String, status: String?, sandboxed: Bool = false) -> String {
        switch name {
        // A command that leaves Cursor's sandbox is the kind Cursor asks about – that one waits in the notch.
        case "beforeShellExecution": return sandboxed ? "SandboxedShell" : "PermissionRequest"
        case "beforeMCPExecution": return "PermissionRequest"
        case "sessionStart": return "SessionStart"
        case "sessionEnd": return "SessionEnd"
        case "beforeSubmitPrompt": return "UserPromptSubmit"
        case "preToolUse": return "PreToolUse"
        case "postToolUse": return "PostToolUse"
        case "postToolUseFailure": return "PostToolUseFailure"
        case "preCompact": return "PreCompact"
        case "subagentStop": return "SubagentStop"
        case "afterAgentResponse": return "AgentResponse"
        case "stop":
            switch status {
            case "aborted": return "Interrupt"
            case "error": return "StopFailure"
            default: return "Stop"
            }
        default: return name
        }
    }

    /// Gemini (Antigravity) → názvy, kterým rozumí SessionStore. PreInvocation je před každým voláním modelu
    /// (první v tahu ho začíná), PostInvocation po nástrojích, Stop podle `terminationReason`.
    static func geminiEventName(_ name: String, json: [String: Any]) -> String {
        switch name {
        case "PreInvocation": return "TurnStep"
        case "PostInvocation": return "Thinking"
        case "PostToolUse":
            return ((json["error"] as? String) ?? "").isEmpty ? "PostToolUse" : "PostToolUseFailure"
        case "Stop":
            switch json["terminationReason"] as? String ?? "" {
            case "USER_CANCELED": return "Interrupt"
            case "ERROR", "MAX_INVOCATIONS", "MAX_FORCED_INVOCATIONS", "MAX_TOKEN_BUDGET_EXCEEDED": return "StopFailure"
            default: return "Stop"
            }
        default: return name
        }
    }

    /// Argumenty nástrojů Gemini (PascalCase) + klíče, které zná zbytek aplikace (command, file_path …).
    static func geminiArgs(_ args: [String: Any]) -> [String: Any] {
        var flat = args
        func first(_ keys: [String]) -> Any? { keys.lazy.compactMap { args[$0] }.first }
        if flat["command"] == nil, let v = first(["CommandLine"]) { flat["command"] = v }
        if flat["file_path"] == nil, let v = first(["TargetFile", "AbsolutePath", "FilePath", "File"]) { flat["file_path"] = v }
        if flat["path"] == nil, let v = first(["DirectoryPath", "SearchPath", "Path"]) { flat["path"] = v }
        if flat["url"] == nil, let v = first(["Url", "URL"]) { flat["url"] = v }
        if flat["query"] == nil, let v = first(["Query"]) { flat["query"] = v }
        if flat["pattern"] == nil, let v = first(["Pattern"]) { flat["pattern"] = v }
        if flat["content"] == nil, let v = first(["CodeContent"]) { flat["content"] = v }
        return flat
    }

    /// `afterAgentResponse`: input tokens against the context size in `model_params` ("256k", "1m").
    static func cursorContext(_ json: [String: Any]) -> Double? {
        guard let tokens = (json["input_tokens"] as? NSNumber)?.doubleValue, tokens > 0,
              let params = json["model_params"] as? [[String: Any]],
              let raw = params.first(where: { $0["id"] as? String == "context" })?["value"] as? String else { return nil }
        let value = raw.lowercased().trimmingCharacters(in: .whitespaces)
        let factor: Double = value.hasSuffix("m") ? 1_000_000 : (value.hasSuffix("k") ? 1_000 : 1)
        guard let number = Double(value.trimmingCharacters(in: CharacterSet.letters)), number > 0 else { return nil }
        return min(100, tokens / (number * factor) * 100)
    }

    /// Memberwise initializer used by the built-in demo.
    init(name: String, sessionID: String, agent: Agent = .claude, cwd: String? = nil, toolName: String? = nil,
         toolInput: [String: Any] = [:], message: String? = nil, prompt: String? = nil,
         lastAssistantMessage: String? = nil, error: String? = nil, errorDetails: String? = nil) {
        self.name = name
        self.agent = agent
        self.isCursorViaClaudeHook = false
        self.sessionID = sessionID
        self.cwd = cwd
        self.transcriptPath = nil
        self.toolName = toolName
        self.toolInput = toolInput
        self.toolResponse = [:]
        self.message = message
        self.notificationType = nil
        self.prompt = prompt
        self.lastAssistantMessage = lastAssistantMessage
        self.error = error
        self.errorDetails = errorDetails
        self.permissionSuggestions = []
        self.contextPercent = nil
        self.termProgram = nil
        self.hostBundleID = nil
        self.viaSSH = false
    }
}

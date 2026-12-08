// Převzato z Nosy Notch (https://github.com/ddkbs/nosynotch) a upraveno pro Zářez.
// Copyright (c) 2026 David Kubus · MIT License (plné znění v THIRD_PARTY_NOTICES.md).

import CoreServices
import Foundation

/// Adds / removes the Nosy Notch hooks in `settings.json` of every Claude Code config directory:
/// `~/.claude`, `$CLAUDE_CONFIG_DIR` and any `~/.claude-*` folder that looks like one (people who run
/// several accounts side by side point `CLAUDE_CONFIG_DIR` at e.g. `~/.claude-work`).
///
/// Every hook is a one-line `curl` that forwards the hook's stdin JSON to the app. If the app isn't
/// running, curl fails instantly and `|| true` keeps Claude Code happy – hooks never block Claude.
///
/// The `PermissionRequest` hook is the exception: it waits for the answer from the notch (Allow / Deny) and
/// prints it, but only if the answer starts with the shared `ApprovalToken`. No answer = the normal prompt.
enum HookInstaller {
    static let marker = "zarez-agent"
    /// Marker used before the rename – such hooks are replaced on install and removed on uninstall.
    static let legacyMarkers: [String] = []

    /// What a hook does: report the event, wait for Allow / Deny, or wait for the answer to a question or plan.
    enum HookKind { case event, permission, interaction }

    /// Tools that need the user's answer (Claude Code): a second `PreToolUse` hook waits for it in the notch.
    static let interactionMatcher = "AskUserQuestion|ExitPlanMode"

    /// Events we listen to. Tool events get the `*` matcher.
    static let events: [(name: String, matcher: String?, kind: HookKind)] = [
        ("SessionStart", nil, .event),
        ("SessionEnd", nil, .event),
        ("UserPromptSubmit", nil, .event),
        ("PreToolUse", "*", .event),
        ("PreToolUse", interactionMatcher, .interaction),
        ("PostToolUse", "*", .event),
        ("PostToolUseFailure", "*", .event),
        ("PermissionRequest", "*", .permission),
        ("Notification", nil, .event),
        ("Stop", nil, .event),
        ("StopFailure", nil, .event),
        ("SubagentStop", nil, .event),
        ("PreCompact", nil, .event),
    ]

    /// `agent` is added to the URL for every agent but Claude (whose hook command stays unchanged since 0.1.0).
    /// The command for one event: the waiting permission hook for `PermissionRequest`, the plain one otherwise.
    static func command(for event: String, port: UInt16, agent: Agent = .claude) -> String {
        event == "PermissionRequest" ? permissionCommand(port: port, agent: agent) : command(port: port, agent: agent)
    }

    /// Hook timeout for an event (seconds). The permission hook may wait for the user.
    static func timeout(for event: String, default value: Int = 5) -> Int {
        event == "PermissionRequest" ? 600 : value
    }

    static func command(kind: HookKind, port: UInt16) -> String {
        switch kind {
        case .event: return command(port: port)
        case .permission: return permissionCommand(port: port)
        case .interaction: return interactionCommand(port: port)
        }
    }

    static func timeout(kind: HookKind) -> Int {
        switch kind {
        case .event: return 5
        case .permission: return 600
        case .interaction: return Int(InteractionCenter.waitTime) + 30
        }
    }

    /// Waits for the answer to a question / plan from the notch and prints it, only if it carries the token.
    /// Nothing printed = Claude Code asks in the terminal as usual (also when Zářez isn't running).
    static func interactionCommand(port: UInt16) -> String {
        let token = ApprovalToken.value
        return [
            "r=$(curl -s -m \(Int(InteractionCenter.waitTime) + 20) -X POST",
            "-H 'Content-Type: application/json'",
            "-H 'Expect:'",
            "-H 'X-Zarez-Auth: \(HookAuth.value)'",
            "-H \"X-SSH: ${SSH_CONNECTION:+1}\"",
            "-H \"X-Term-Program: ${TERM_PROGRAM:-}\"",
            "-H \"X-Bundle-Id: ${__CFBundleIdentifier:-}\"",
            "--data-binary @-",
            "'http://127.0.0.1:\(port)/interact?src=\(marker)'",
            "2>/dev/null);",
            "case \"$r\" in \"\(token) \"*) printf '%s' \"${r#\(token) }\";; esac; true",
        ].joined(separator: " ")
    }

    static func permissionCommand(port: UInt16, agent: Agent = .claude) -> String {
        let query = agent == .claude ? "src=\(marker)" : "src=\(marker)&agent=\(agent.rawValue)"
        let token = ApprovalToken.value
        return [
            "r=$(curl -s -m 590 -X POST",
            "-H 'Content-Type: application/json'",
            "-H 'Expect:'",
            "-H 'X-Zarez-Auth: \(HookAuth.value)'",
            "-H \"X-Term-Program: ${TERM_PROGRAM:-}\"",
            "-H \"X-Bundle-Id: ${__CFBundleIdentifier:-}\"",
            "--data-binary @-",
            "'http://127.0.0.1:\(port)/permission?\(query)'",
            "2>/dev/null);",
            "case \"$r\" in \"\(token) \"*) printf '%s' \"${r#\(token) }\";; esac; true",
        ].joined(separator: " ")
    }

    static func command(port: UInt16, agent: Agent = .claude) -> String {
        let query = agent == .claude ? "src=\(marker)" : "src=\(marker)&agent=\(agent.rawValue)"
        return [
            "curl -s -m 2 -X POST",
            "-H 'Content-Type: application/json'",
            "-H 'Expect:'",
            "-H 'X-Zarez-Auth: \(HookAuth.value)'",
            "-H \"X-Term-Program: ${TERM_PROGRAM:-}\"",
            "-H \"X-Bundle-Id: ${__CFBundleIdentifier:-}\"",
            "--data-binary @-",
            "'http://127.0.0.1:\(port)/event?\(query)'",
            ">/dev/null 2>&1 || true",
        ].joined(separator: " ")
    }

    /// All Claude Code config directories on this Mac, `~/.claude` first.
    static var configDirectories: [URL] {
        let fm = FileManager.default
        let home = fm.homeDirectoryForCurrentUser
        var dirs = [home.appendingPathComponent(".claude", isDirectory: true)]

        if let env = ProcessInfo.processInfo.environment["CLAUDE_CONFIG_DIR"], !env.isEmpty {
            dirs.append(URL(fileURLWithPath: (env as NSString).expandingTildeInPath, isDirectory: true))
        }
        let names = (try? fm.contentsOfDirectory(atPath: home.path)) ?? []
        for name in names.sorted() where name.hasPrefix(".claude-") || name.hasPrefix(".claude_") {
            guard name != ".claude-notch" else { continue }
            let dir = home.appendingPathComponent(name, isDirectory: true)
            let looksLikeConfig = ["settings.json", "projects", ".credentials.json"].contains {
                fm.fileExists(atPath: dir.appendingPathComponent($0).path)
            }
            if looksLikeConfig { dirs.append(dir) }
        }

        var seen = Set<String>()
        return dirs.filter { seen.insert($0.standardizedFileURL.resolvingSymlinksInPath().path).inserted }
    }

    static var settingsURLs: [URL] {
        configDirectories.map { $0.appendingPathComponent("settings.json") }
    }

    /// The primary settings file (`~/.claude/settings.json`).
    static var settingsURL: URL { settingsURLs[0] }

    /// Human-readable list of the settings files we touch, e.g. "~/.claude, ~/.claude-work".
    static var settingsSummary: String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return settingsURLs
            .map { $0.deletingLastPathComponent().path.replacingOccurrences(of: home, with: "~") }
            .joined(separator: ", ")
    }

    static var isInstalled: Bool {
        settingsURLs.allSatisfy { isInstalled(at: $0) }
    }

    static func isInstalled(at url: URL) -> Bool {
        guard let settings = try? load(url), let hooks = settings["hooks"] as? [String: Any] else { return false }
        // Only the current command counts – hooks from an older version get replaced on install.
        return events.allSatisfy { event in
            let current = command(kind: event.kind, port: AgentPrefs.port)
            return ((hooks[event.name] as? [[String: Any]]) ?? []).contains { group in
                (group["matcher"] as? String) == event.matcher
                    && ((group["hooks"] as? [[String: Any]]) ?? []).contains { ($0["command"] as? String) == current }
            }
        }
    }

    /// Version of our Claude Code hooks – bumped when they change, so an app update re-installs them once
    /// (2 = question / plan hook and the X-Zarez-Auth header; 3 = every agent sends the header, new secrets).
    /// A hook you remove by hand afterwards stays removed.
    static let schema = 3
    private static let schemaKey = "claudeHookSchema"

    /// Our hooks are in a settings file, but from an older version (e.g. before the question / plan hook).
    static var needsUpgrade: Bool {
        guard UserDefaults.standard.integer(forKey: schemaKey) < schema else { return false }
        return settingsURLs.contains(where: needsUpgrade(at:))
    }

    private static func needsUpgrade(at url: URL) -> Bool {
        guard let hooks = (try? load(url))?["hooks"] as? [String: Any] else { return false }
        let hasOurs = hooks.values.contains { (($0 as? [[String: Any]]) ?? []).contains(where: isOurs) }
        return hasOurs && !isInstalled(at: url)
    }

    /// Re-installs our hooks only where an older version of them is – each file on its own, once per schema.
    static func upgrade(port: UInt16 = EventServer.defaultPort) {
        for url in settingsURLs where needsUpgrade(at: url) {
            do { try install(port: port, at: url) } catch { NSLog("Zarez: hook upgrade \(url.path): \(error)") }
        }
        UserDefaults.standard.set(schema, forKey: schemaKey)
    }

    static func install(port: UInt16 = EventServer.defaultPort) throws {
        for url in settingsURLs { try install(port: port, at: url) }
        UserDefaults.standard.set(schema, forKey: schemaKey)
        // Zářez má vlastní propojení se stavovým řádkem (Zarez --statusline), proto se zde nemění.
    }

    // MARK: Status line (usage limits)

    /// Claude Code passes rate limits (Pro/Max) only to its status line command. We add a silent one that
    /// forwards the JSON – but only where you don't have a status line of your own.
    static func statusLineCommand(port: UInt16) -> String {
        "curl -s -m 1 -X POST -H 'Content-Type: application/json' -H 'Expect:' -H 'X-Zarez-Auth: \(HookAuth.value)' --data-binary @- "
            + "'http://127.0.0.1:\(port)/usage?src=\(marker)' >/dev/null 2>&1; true"
    }

    enum StatusLine: Equatable {
        case ours, none, theirs
    }

    static func statusLine(at url: URL) -> StatusLine {
        guard let line = (try? load(url))?["statusLine"] as? [String: Any] else { return .none }
        return ((line["command"] as? String) ?? "").contains(marker) ? .ours : .theirs
    }

    static func installStatusLine(port: UInt16 = EventServer.defaultPort) throws {
        for url in settingsURLs where statusLine(at: url) != .theirs {
            var settings = try load(url)
            settings["statusLine"] = ["type": "command", "command": statusLineCommand(port: port)]
            try save(settings, to: url)
        }
    }

    static func uninstallStatusLine() throws {
        for url in settingsURLs where statusLine(at: url) == .ours {
            var settings = try load(url)
            settings["statusLine"] = nil
            try save(settings, to: url)
        }
    }

    static func uninstall() throws {
        for url in settingsURLs where FileManager.default.fileExists(atPath: url.path) { try uninstall(at: url) }
    }

    static func install(port: UInt16, at url: URL) throws {
        var settings = try load(url)
        var hooks = (settings["hooks"] as? [String: Any]) ?? [:]

        var cleaned = Set<String>()
        for event in events {
            var groups = (hooks[event.name] as? [[String: Any]]) ?? []
            // Our old hooks go once per event – PreToolUse has two groups of ours.
            if cleaned.insert(event.name).inserted { groups = stripOurs(groups) }
            var group: [String: Any] = [
                "hooks": [["type": "command", "command": command(kind: event.kind, port: port),
                           "timeout": timeout(kind: event.kind)]],
            ]
            if let matcher = event.matcher { group["matcher"] = matcher }
            groups.append(group)
            hooks[event.name] = groups
        }

        settings["hooks"] = hooks
        try save(settings, to: url)
    }

    private static func uninstall(at url: URL) throws {
        var settings = try load(url)
        guard var hooks = settings["hooks"] as? [String: Any] else { return }

        for (name, value) in hooks {
            guard let groups = value as? [[String: Any]] else { continue }
            let remaining = stripOurs(groups)
            hooks[name] = remaining.isEmpty ? nil : remaining
        }
        settings["hooks"] = hooks.isEmpty ? nil : hooks
        try save(settings, to: url)
    }

    // MARK: - Helpers

    /// Our hook entries out of the groups. A group stays when it still has hooks of yours in it.
    fileprivate static func stripOurs(_ groups: [[String: Any]]) -> [[String: Any]] {
        groups.compactMap { group in
            guard isOurs(group) else { return group }
            let remaining = ((group["hooks"] as? [[String: Any]]) ?? []).filter { !isOurEntry($0) }
            guard !remaining.isEmpty else { return nil }
            var kept = group
            kept["hooks"] = remaining
            return kept
        }
    }

    fileprivate static func isOurEntry(_ hook: [String: Any]) -> Bool {
        let command = (hook["command"] as? String) ?? ""
        return ([marker] + legacyMarkers).contains { command.contains($0) }
    }

    fileprivate static func isOurs(_ group: [String: Any]) -> Bool {
        ((group["hooks"] as? [[String: Any]]) ?? []).contains(where: isOurEntry)
    }

    fileprivate static func load(_ url: URL) throws -> [String: Any] {
        guard FileManager.default.fileExists(atPath: url.path) else { return [:] }
        let data = try Data(contentsOf: url)
        if data.isEmpty { return [:] }
        guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw NSError(domain: "Zarez", code: 2, userInfo: [
                NSLocalizedDescriptionKey: "\(url.path) is not a JSON object – please check it manually.",
            ])
        }
        return object
    }

    fileprivate static func save(_ settings: [String: Any], to url: URL) throws {
        let fm = FileManager.default
        // A symlinked settings.json (dotfiles) stays a symlink: write to its target.
        let target = url.resolvingSymlinksInPath()
        try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)

        // Keep a backup of whatever was there before we touched it (next to the settings file we were given).
        if fm.fileExists(atPath: target.path) {
            let backup = url.appendingPathExtension("zarez.bak")
            try? fm.removeItem(at: backup)
            // Záloha může nést cizí tajemství (env, klíče MCP) i naše – jen pro vlastníka.
            guard fm.createFile(atPath: backup.path, contents: try Data(contentsOf: target), attributes: [.posixPermissions: 0o600]) else {
                throw NSError(domain: "Zarez", code: 3, userInfo: [NSLocalizedDescriptionKey: "Can't write \(backup.path)"])
            }
        }

        let data = try JSONSerialization.data(withJSONObject: settings, options: [.prettyPrinted, .withoutEscapingSlashes])
        try data.write(to: target, options: .atomic)
        // Naše háčky nesou klíč a schvalovací token – soubor nemá číst jiný účet na tomhle Macu.
        try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: target.path)
    }

    /// Starší verze zapisovaly zálohy a soubory háčků čitelné pro ostatní účty (0644) – zavřít je.
    static func tightenPermissions() {
        let fm = FileManager.default
        var files: [URL] = []
        for url in settingsURLs {
            files += [url.appendingPathExtension("zarez.bak"), url.appendingPathExtension("zarez-backup")]
        }
        for (url, ours) in [(Codex.hooksURL, Codex.hasOurs), (Cursor.hooksURL, Cursor.hasOurs), (Gemini.hooksURL, Gemini.hasOurs)] {
            files.append(url.appendingPathExtension("zarez.bak"))
            if ours { files.append(url) }
        }
        for url in files where fm.fileExists(atPath: url.path) {
            try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        }
    }

    /// Codex, Cursor, Gemini a stavový řádek: kde naše háčky už jsou, ale ve starší podobě (bez klíče,
    /// se starým tokenem), zapsat je znovu. Kde nejsou, nic se nepřidává.
    static func upgradeOthers(port: UInt16 = EventServer.defaultPort) {
        func attempt(_ name: String, _ work: () throws -> Void) {
            do { try work() } catch { NSLog("Zarez: hook upgrade \(name): \(error)") }
        }
        if Codex.hasOurs, !Codex.isInstalled { attempt("codex") { try Codex.install(port: port) } }
        if Cursor.hasOurs, !Cursor.isInstalled { attempt("cursor") { try Cursor.install(port: port) } }
        if Gemini.hasOurs, !Gemini.isInstalled { attempt("gemini") { try Gemini.install(port: port) } }
        let current = statusLineCommand(port: port)
        for url in settingsURLs where statusLine(at: url) == .ours {
            guard var settings = try? load(url),
                  ((settings["statusLine"] as? [String: Any])?["command"] as? String) != current else { continue }
            settings["statusLine"] = ["type": "command", "command": current]
            attempt("status line") { try save(settings, to: url) }
        }
    }
}

// MARK: - Codex

extension HookInstaller {
    /// Codex (CLI and the Codex mode of the ChatGPT desktop app) reads hooks from `~/.codex/hooks.json`
    /// (or `$CODEX_HOME/hooks.json`). The format matches Claude Code's `hooks` block. Codex skips new or
    /// changed hooks until the user trusts them once (`/hooks` in the CLI, Settings → Hooks in the app).
    enum Codex {
        static let events: [(name: String, matcher: String?, timeout: Int)] = [
            ("SessionStart", nil, 5),
            ("SessionEnd", nil, 3),       // Codex caps SessionEnd and Interrupt at 3 s
            ("UserPromptSubmit", nil, 5),
            ("PreToolUse", "*", 5),
            ("PostToolUse", "*", 5),
            ("PermissionRequest", "*", 5),
            ("Stop", nil, 5),
            ("Interrupt", nil, 3),
            ("SubagentStop", nil, 5),
            ("PreCompact", nil, 5),
        ]

        static var home: URL {
            if let env = ProcessInfo.processInfo.environment["CODEX_HOME"], !env.isEmpty {
                return URL(fileURLWithPath: (env as NSString).expandingTildeInPath, isDirectory: true)
            }
            return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex", isDirectory: true)
        }

        static var hooksURL: URL { home.appendingPathComponent("hooks.json") }

        /// Codex has been used on this Mac (its home folder exists).
        static var isAvailable: Bool { FileManager.default.fileExists(atPath: home.path) }

        static var displayPath: String {
            hooksURL.path.replacingOccurrences(of: FileManager.default.homeDirectoryForCurrentUser.path, with: "~")
        }

        static var isInstalled: Bool {
            guard let file = try? load(hooksURL), let hooks = file["hooks"] as? [String: Any] else { return false }
            return events.allSatisfy { event in
                let current = command(for: event.name, port: AgentPrefs.port, agent: .codex)
                return ((hooks[event.name] as? [[String: Any]]) ?? []).contains { group in
                    ((group["hooks"] as? [[String: Any]]) ?? []).contains { ($0["command"] as? String) == current }
                }
            }
        }

        /// V souboru jsou naše háčky (i ve starší podobě).
        static var hasOurs: Bool {
            guard let hooks = (try? load(hooksURL))?["hooks"] as? [String: Any] else { return false }
            return hooks.values.contains { (($0 as? [[String: Any]]) ?? []).contains(where: HookInstaller.isOurs) }
        }

        static func install(port: UInt16 = EventServer.defaultPort) throws {
            var file = try load(hooksURL)
            var hooks = (file["hooks"] as? [String: Any]) ?? [:]
            for event in events {
                var groups = stripOurs((hooks[event.name] as? [[String: Any]]) ?? [])
                var group: [String: Any] = [
                    "hooks": [["type": "command", "command": command(for: event.name, port: port, agent: .codex),
                               "timeout": timeout(for: event.name, default: event.timeout)]],
                ]
                if let matcher = event.matcher { group["matcher"] = matcher }
                groups.append(group)
                hooks[event.name] = groups
            }
            file["hooks"] = hooks
            try save(file, to: hooksURL)
        }

        static func uninstall() throws {
            guard FileManager.default.fileExists(atPath: hooksURL.path) else { return }
            var file = try load(hooksURL)
            guard var hooks = file["hooks"] as? [String: Any] else { return }
            for (name, value) in hooks {
                guard let groups = value as? [[String: Any]] else { continue }
                let remaining = stripOurs(groups)
                hooks[name] = remaining.isEmpty ? nil : remaining
            }
            file["hooks"] = hooks.isEmpty ? nil : hooks
            try save(file, to: hooksURL)
        }
    }
}

// MARK: - Cursor

extension HookInstaller {
    /// Cursor's agent reads `~/.cursor/hooks.json`: `{"version": 1, "hooks": {"stop": [{"command": …}]}}`.
    /// Event names are camelCase; the app maps them (see `HookEvent.cursorEventName`). Cursor expects JSON on
    /// stdout, so our command prints `{}` (or `{"continue": true}` for the prompt hook) and never blocks anything.
    enum Cursor {
        static let events = [
            "sessionStart", "sessionEnd", "beforeSubmitPrompt", "preToolUse", "postToolUse", "postToolUseFailure",
            "afterAgentResponse", "stop", "subagentStop", "preCompact",
            "beforeShellExecution", "beforeMCPExecution",
        ]

        /// Hooks that may wait for Allow / Deny in the notch.
        static let permissionEvents: Set<String> = ["beforeShellExecution", "beforeMCPExecution"]

        static var home: URL {
            FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".cursor", isDirectory: true)
        }

        static var hooksURL: URL { home.appendingPathComponent("hooks.json") }

        static var isAvailable: Bool {
            FileManager.default.fileExists(atPath: home.path)
                || NSWorkspaceProxy.isInstalled("com.todesktop.230313mzl4w4u92")
        }

        static var displayPath: String {
            hooksURL.path.replacingOccurrences(of: FileManager.default.homeDirectoryForCurrentUser.path, with: "~")
        }

        static func command(for event: String, port: UInt16) -> String {
            if permissionEvents.contains(event) {
                // Waits for the notch; prints the decision only if it carries our token, otherwise `{}` (Cursor decides).
                let token = ApprovalToken.value
                return [
                    "r=$(curl -s -m 55 -X POST",
                    "-H 'Content-Type: application/json'",
                    "-H 'Expect:'",
                    "-H 'X-Zarez-Auth: \(HookAuth.value)'",
                    "-H \"X-Term-Program: ${TERM_PROGRAM:-}\"",
                    "-H \"X-Bundle-Id: ${__CFBundleIdentifier:-}\"",
                    "--data-binary @-",
                    "'http://127.0.0.1:\(port)/permission?src=\(marker)&agent=cursor'",
                    "2>/dev/null);",
                    "case \"$r\" in \"\(token) \"*) printf '%s' \"${r#\(token) }\";; *) printf '%s' '{}';; esac",
                ].joined(separator: " ")
            }
            let reply = event == "beforeSubmitPrompt" ? #"{"continue":true}"# : "{}"
            return [
                "curl -s -m 2 -X POST",
                "-H 'Content-Type: application/json'",
                "-H 'Expect:'",
                "-H 'X-Zarez-Auth: \(HookAuth.value)'",
                "-H \"X-Term-Program: ${TERM_PROGRAM:-}\"",
                "-H \"X-Bundle-Id: ${__CFBundleIdentifier:-}\"",
                "--data-binary @-",
                "'http://127.0.0.1:\(port)/event?src=\(marker)&agent=cursor'",
                ">/dev/null 2>&1; printf '%s' '\(reply)'",
            ].joined(separator: " ")
        }

        private static func isOurs(_ entry: [String: Any]) -> Bool {
            ((entry["command"] as? String) ?? "").contains(marker)
        }

        /// `isInstalled`, re-read at most every 30 s (asked for every Cursor event).
        static var isInstalledCached: Bool {
            if Date().timeIntervalSince(cache.date) > 30 { cache = (Date(), isInstalled) }
            return cache.value
        }
        nonisolated(unsafe) private static var cache = (date: Date.distantPast, value: false)

        static var isInstalled: Bool {
            guard let file = try? load(hooksURL), let hooks = file["hooks"] as? [String: Any] else { return false }
            return events.allSatisfy { event in
                let current = command(for: event, port: AgentPrefs.port)
                return ((hooks[event] as? [[String: Any]]) ?? []).contains { ($0["command"] as? String) == current }
            }
        }

        static var hasOurs: Bool {
            guard let hooks = (try? load(hooksURL))?["hooks"] as? [String: Any] else { return false }
            return hooks.values.contains { (($0 as? [[String: Any]]) ?? []).contains(where: isOurs) }
        }

        static func install(port: UInt16 = EventServer.defaultPort) throws {
            var file = try load(hooksURL)
            var hooks = (file["hooks"] as? [String: Any]) ?? [:]
            for event in events {
                var entries = ((hooks[event] as? [[String: Any]]) ?? []).filter { !isOurs($0) }
                entries.append(["command": command(for: event, port: port), "timeout": permissionEvents.contains(event) ? 60 : 5])
                hooks[event] = entries
            }
            file["version"] = file["version"] ?? 1
            file["hooks"] = hooks
            try save(file, to: hooksURL)
        }

        static func uninstall() throws {
            guard FileManager.default.fileExists(atPath: hooksURL.path) else { return }
            var file = try load(hooksURL)
            guard var hooks = file["hooks"] as? [String: Any] else { return }
            for (name, value) in hooks {
                guard let entries = value as? [[String: Any]] else { continue }
                let remaining = entries.filter { !isOurs($0) }
                hooks[name] = remaining.isEmpty ? nil : remaining
            }
            file["hooks"] = hooks
            try save(file, to: hooksURL)
        }
    }
}

// MARK: - Gemini (aplikace Gemini / Antigravity)

extension HookInstaller {
    /// Agent v aplikaci Gemini (pomocník `agy`, tedy Antigravity) čte háčky z `~/.gemini/config/hooks.json`.
    /// Soubor je objekt pojmenovaných háčků; naše jsou pod klíčem `zarez`, cizí zůstávají, jak jsou.
    /// Události nesou camelCase JSON bez názvu události, proto ho posíláme v adrese (`&event=…`).
    /// Háčky běží synchronně a blokují agenta: curl má na místní server 2 s a vždy se vypíše platná odpověď.
    /// PreToolUse musí vrátit rozhodnutí: „ask“ nechá nástroj vlastním pravidlům a dotazům Gemini.
    enum Gemini {
        static let namespace = "zarez"
        static let appBundleID = "com.google.GeminiMacOS"

        /// (událost, s matcherem nástroje, výstup háčku)
        static let events: [(name: String, grouped: Bool, output: String)] = [
            ("SessionStart", false, "{}"),
            ("PreInvocation", false, "{}"),
            ("PreToolUse", true, #"{"decision":"ask"}"#),
            ("PostToolUse", true, "{}"),
            ("PostInvocation", false, "{}"),
            ("Stop", false, "{}"),
        ]

        static var home: URL {
            FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".gemini/config", isDirectory: true)
        }

        static var hooksURL: URL { home.appendingPathComponent("hooks.json") }

        static var isAvailable: Bool {
            FileManager.default.fileExists(atPath: home.path) || NSWorkspaceProxy.isInstalled(appBundleID)
        }

        static var displayPath: String {
            hooksURL.path.replacingOccurrences(of: FileManager.default.homeDirectoryForCurrentUser.path, with: "~")
        }

        static func command(for event: String, output: String, port: UInt16) -> String {
            [
                "curl -s -m 2 -X POST",
                "-H 'Content-Type: application/json'",
                "-H 'Expect:'",
                "-H 'X-Zarez-Auth: \(HookAuth.value)'",
                "--data-binary @-",
                "'http://127.0.0.1:\(port)/event?src=\(marker)&agent=gemini&event=\(event)'",
                ">/dev/null 2>&1;",
                "printf '%s' '\(output)'",
            ].joined(separator: " ")
        }

        /// Náš pojmenovaný háček: SessionStart, PreInvocation, PostInvocation a Stop jako přímý seznam,
        /// PreToolUse a PostToolUse ve skupině s matcherem „*“.
        static func spec(port: UInt16) -> [String: Any] {
            var spec: [String: Any] = [:]
            for event in events {
                let handler: [String: Any] = ["type": "command",
                                              "command": command(for: event.name, output: event.output, port: port),
                                              "timeout": 5]
                spec[event.name] = event.grouped ? [["matcher": "*", "hooks": [handler]]] : [handler]
            }
            return spec
        }

        static var isInstalled: Bool { isInstalled(at: hooksURL) }

        static var hasOurs: Bool { ((try? load(hooksURL))?[namespace]) != nil }

        static func isInstalled(at url: URL) -> Bool {
            guard let file = try? load(url), let ours = file[namespace] as? [String: Any] else { return false }
            return NSDictionary(dictionary: ours).isEqual(to: spec(port: AgentPrefs.port))
        }

        static func install(port: UInt16 = EventServer.defaultPort) throws {
            try install(port: port, at: hooksURL)
        }

        static func install(port: UInt16, at url: URL) throws {
            var file = try load(url)
            file[namespace] = spec(port: port)
            try save(file, to: url)
        }

        static func uninstall() throws {
            try uninstall(at: hooksURL)
        }

        static func uninstall(at url: URL) throws {
            guard FileManager.default.fileExists(atPath: url.path) else { return }
            var file = try load(url)
            guard file[namespace] != nil else { return }
            file[namespace] = nil
            try save(file, to: url)
        }
    }
}

/// Keeps AppKit out of the installer's signature (it also runs from the command line).
enum NSWorkspaceProxy {
    static func isInstalled(_ bundleID: String) -> Bool {
        LSCopyApplicationURLsForBundleIdentifier(bundleID as CFString, nil)?.takeRetainedValue() != nil
    }
}

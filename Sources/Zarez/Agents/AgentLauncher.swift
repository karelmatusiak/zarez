import AppKit
import Foundation

/// Spuštění Claude Code v nedávném projektu z palety (⌥⌘K).
///
/// Projekty bere ze seznamu, který si vede Claude Code (`~/.claude.json`, klíče `projects`), seřazené podle poslední
/// relace (složky v `~/.claude/projects`). Spouští se přes dočasný skript `.command`, který Terminál (nebo iTerm)
/// otevře v novém okně – bez povolení k ovládání jiných aplikací. Po skončení agenta okno zůstane s běžným shellem.
enum AgentLauncher {
    struct Project: Identifiable, Equatable {
        var id: String { path }
        let path: String
        var name: String { (path as NSString).lastPathComponent }
    }

    private static var home: URL { FileManager.default.homeDirectoryForCurrentUser }

    /// Je Claude Code na tomhle Macu (příkaz nebo jeho nastavení).
    static var isAvailable: Bool {
        let fm = FileManager.default
        let candidates = [home.appendingPathComponent(".local/bin/claude").path, "/opt/homebrew/bin/claude",
                          "/usr/local/bin/claude", home.appendingPathComponent(".claude/local/claude").path]
        return candidates.contains { fm.isExecutableFile(atPath: $0) } || fm.fileExists(atPath: home.appendingPathComponent(".claude.json").path)
    }

    /// Nedávné projekty, nejnovější první (bez dočasných složek a pracovních stromů agentů).
    static func recentProjects(limit: Int = 8) -> [Project] {
        let fm = FileManager.default
        guard let data = try? Data(contentsOf: home.appendingPathComponent(".claude.json")),
              let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let projects = json["projects"] as? [String: Any] else { return [] }
        let folders = home.appendingPathComponent(".claude/projects", isDirectory: true)
        var dated: [(Project, Date)] = []
        for path in projects.keys {
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: path, isDirectory: &isDir), isDir.boolValue, path != home.path,
                  !path.contains("/.claude/worktrees/"), !path.hasPrefix("/private/"), !path.hasPrefix("/tmp/") else { continue }
            let folder = folders.appendingPathComponent(encoded(path))
            let date = (try? folder.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            dated.append((Project(path: path), date))
        }
        return dated.sorted { $0.1 > $1.1 }.prefix(limit).map(\.0)
    }

    /// Jak Claude Code pojmenuje složku projektu: každý znak kromě písmen a číslic → „-“.
    static func encoded(_ path: String) -> String {
        String(path.unicodeScalars.map { CharacterSet.alphanumerics.contains($0) && $0.isASCII ? Character($0) : "-" })
    }

    /// Text skriptu: přejít do projektu, spustit `claude` a pak nechat okno s běžným shellem.
    static func script(for project: Project) -> String {
        """
        #!/bin/zsh -il
        cd \(shellQuote(project.path)) || exit 1
        clear
        claude
        exec "${SHELL:-/bin/zsh}" -il

        """
    }

    static func shellQuote(_ s: String) -> String { "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'" }

    /// Otevře nové okno terminálu s Claude Code v projektu. `preferred`: bundle id terminálu (iTerm, jinak Terminál).
    @discardableResult
    static func launch(_ project: Project, preferred: String? = nil) -> Bool {
        let fm = FileManager.default
        let dir = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Zarez/launch", isDirectory: true)
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        // Staré skripty pryč (každé spuštění má vlastní, ať se dva rychle po sobě nepřepíšou).
        for old in (try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? [] { try? fm.removeItem(at: old) }
        let file = dir.appendingPathComponent("claude-\(UUID().uuidString.prefix(8)).command")
        guard fm.createFile(atPath: file.path, contents: Data(script(for: project).utf8),
                            attributes: [.posixPermissions: 0o700]) else { return false }
        let ws = NSWorkspace.shared
        let iTerm = "com.googlecode.iterm2"
        let bundle = preferred == iTerm && ws.urlForApplication(withBundleIdentifier: iTerm) != nil ? iTerm : "com.apple.Terminal"
        guard let app = ws.urlForApplication(withBundleIdentifier: bundle) else { return false }
        ws.open([file], withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration())
        return true
    }
}

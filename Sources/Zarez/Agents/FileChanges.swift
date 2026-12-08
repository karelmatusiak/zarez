import Foundation

// Co agent v tahu změnil: soubory s počtem přidaných a odebraných řádků a samotný rozdíl.
// Claude Code posílá u Edit / MultiEdit / Write v PostToolUse hotový `structuredPatch` (ověřeno na 2.1.319),
// Codex `apply_patch` nese rozdíl přímo v textu záplaty. Nic se nečte z disku.

/// Jeden řádek rozdílu.
struct DiffLine: Equatable {
    enum Kind: Equatable { case context, added, removed, gap }
    let kind: Kind
    let text: String
}

/// Změny jednoho souboru v aktuálním tahu.
struct FileChange: Identifiable, Equatable {
    var id: String { path }
    let path: String
    var added = 0
    var removed = 0
    var created = false
    var deleted = false
    /// Řádky rozdílu (bez přebytku nad `maxLines`, každý nejvýš `maxLineLength` znaků).
    var lines: [DiffLine] = []
    var truncated = false
    /// Nejdelší uložený řádek ve znacích (šířka výpisu se tak nepočítá při každém vykreslení).
    var widest = 0

    static let maxLines = 400
    static let maxLineLength = 400

    var name: String { (path as NSString).lastPathComponent }

    mutating func append(_ line: DiffLine) {
        guard lines.count < Self.maxLines else { truncated = true; return }
        // Tabulátory jako čtyři mezery, extrémně dlouhé řádky (minifikovaný kód) zkrátit.
        var text = line.text.replacingOccurrences(of: "\t", with: "    ")
        if text.count > Self.maxLineLength { text = String(text.prefix(Self.maxLineLength)) + "…" }
        widest = max(widest, text.count)
        lines.append(DiffLine(kind: line.kind, text: text))
    }

    /// Další úprava téhož souboru v tomtéž tahu.
    mutating func merge(_ other: FileChange) {
        added += other.added
        removed += other.removed
        created = created || other.created
        deleted = other.deleted
        if !lines.isEmpty, !other.lines.isEmpty { append(DiffLine(kind: .gap, text: "")) }
        for line in other.lines { append(line) }
        truncated = truncated || other.truncated
    }

    /// Porovnání bez procházení všech řádků (relace se porovnávají při každé události).
    static func == (a: FileChange, b: FileChange) -> Bool {
        a.path == b.path && a.added == b.added && a.removed == b.removed && a.lines.count == b.lines.count
            && a.created == b.created && a.deleted == b.deleted
    }
}

enum FileChanges {
    /// Nejvýš tolik souborů za tah si relace pamatuje.
    static let maxFiles = 60

    /// Změny souborů z jedné události (PostToolUse).
    static func from(_ event: HookEvent) -> [FileChange] {
        guard event.name == "PostToolUse", let tool = event.toolName else { return [] }
        switch tool {
        case "Edit", "MultiEdit", "Write":
            return claude(tool: tool, input: event.toolInput, response: event.toolResponse).map { [$0] } ?? []
        case "write_to_file":
            return geminiWrite(event.toolInput).map { [$0] } ?? []
        case "replace_file_content", "multi_replace_file_content", "code_action", "edit_file":
            return geminiEdit(event.toolInput).map { [$0] } ?? []
        case "apply_patch":
            let input = event.toolInput
            let patch = (input["command"] as? String) ?? (input["input"] as? String) ?? (input["patch"] as? String)
                ?? (input["command"] as? [String])?.last
            return patch.map(codexPatch) ?? []
        default:
            return []
        }
    }

    /// Claude Code: hotový rozdíl (`structuredPatch`), jinak z obsahu nebo z původního a nového textu.
    static func claude(tool: String, input: [String: Any], response: [String: Any]) -> FileChange? {
        guard let path = (response["filePath"] as? String) ?? (input["file_path"] as? String), !path.isEmpty else { return nil }
        var change = FileChange(path: path)

        if let patch = response["structuredPatch"] as? [[String: Any]], !patch.isEmpty {
            for (index, hunk) in patch.enumerated() {
                if index > 0 { change.append(DiffLine(kind: .gap, text: "")) }
                for raw in (hunk["lines"] as? [String]) ?? [] { add(raw, to: &change) }
            }
            return change
        }

        if tool == "Write" {
            // Přepsaný soubor se stejným obsahem: prázdný rozdíl, nic se nezměnilo.
            if (response["type"] as? String) == "update", response["structuredPatch"] is [Any] { return nil }
            // Nový soubor: `structuredPatch` je prázdný a celý obsah je přidaný (spočítat bez dělení celého souboru).
            let content = (input["content"] as? String) ?? (response["content"] as? String) ?? ""
            change.created = (response["type"] as? String) != "update"
            change.added = lineCount(content)
            for line in prefixLines(content, limit: FileChange.maxLines + 1) {
                change.append(DiffLine(kind: .added, text: line))
            }
            return change
        }

        let edits: [(old: String, new: String)]
        if tool == "MultiEdit" {
            edits = ((input["edits"] as? [[String: Any]]) ?? []).map {
                (($0["old_string"] as? String) ?? "", ($0["new_string"] as? String) ?? "")
            }
        } else {
            edits = [((input["old_string"] as? String) ?? "", (input["new_string"] as? String) ?? "")]
        }
        for (index, edit) in edits.enumerated() {
            if index > 0 { change.append(DiffLine(kind: .gap, text: "")) }
            for line in LineDiff.diff(old: splitLines(edit.old), new: splitLines(edit.new)) {
                if line.kind == .added { change.added += 1 } else if line.kind == .removed { change.removed += 1 }
                change.append(line)
            }
        }
        return change
    }

    /// Gemini (Antigravity) `write_to_file`: celý obsah je přidaný (jestli soubor už existoval, háček neříká).
    static func geminiWrite(_ input: [String: Any]) -> FileChange? {
        guard let path = input["file_path"] as? String, !path.isEmpty else { return nil }
        let content = (input["content"] as? String) ?? ""
        var change = FileChange(path: path)
        change.added = lineCount(content)
        for line in prefixLines(content, limit: FileChange.maxLines + 1) {
            change.append(DiffLine(kind: .added, text: line))
        }
        return change
    }

    /// Gemini úpravy souboru: `ReplacementChunks` [{TargetContent, ReplacementContent}] nebo jedna taková dvojice.
    static func geminiEdit(_ input: [String: Any]) -> FileChange? {
        guard let path = input["file_path"] as? String, !path.isEmpty else { return nil }
        var pairs: [(old: String, new: String)] = []
        if let chunks = input["ReplacementChunks"] as? [[String: Any]] {
            pairs = chunks.map { (($0["TargetContent"] as? String) ?? "", ($0["ReplacementContent"] as? String) ?? "") }
        } else if let target = input["TargetContent"] as? String, let replacement = input["ReplacementContent"] as? String {
            pairs = [(target, replacement)]
        }
        guard !pairs.isEmpty else { return nil }
        var change = FileChange(path: path)
        for (index, pair) in pairs.enumerated() {
            if index > 0 { change.append(DiffLine(kind: .gap, text: "")) }
            for line in LineDiff.diff(old: splitLines(pair.old), new: splitLines(pair.new)) {
                if line.kind == .added { change.added += 1 } else if line.kind == .removed { change.removed += 1 }
                change.append(line)
            }
        }
        return change
    }

    /// Codex `apply_patch`: „*** Update File: cesta“, „@@“ a řádky začínající +, - nebo mezerou.
    static func codexPatch(_ patch: String) -> [FileChange] {
        var result: [FileChange] = []
        var current: FileChange?
        let headers: [(prefix: String, created: Bool, deleted: Bool)] = [
            ("*** Update File: ", false, false), ("*** Add File: ", true, false), ("*** Delete File: ", false, true),
        ]
        for line in patch.components(separatedBy: "\n") {
            if let header = headers.first(where: { line.hasPrefix($0.prefix) }) {
                if let current { result.append(current) }
                let path = String(line.dropFirst(header.prefix.count)).trimmingCharacters(in: .whitespaces)
                current = FileChange(path: path, created: header.created, deleted: header.deleted)
                continue
            }
            guard current != nil, !line.hasPrefix("***") else { continue }
            if line.hasPrefix("@@") {
                if !(current?.lines.isEmpty ?? true) { current?.append(DiffLine(kind: .gap, text: "")) }
                continue
            }
            add(line, to: &current!)
        }
        if let current { result.append(current) }
        return result
    }

    /// Řádek se znaménkem na začátku → druh a text (a započítat ho).
    private static func add(_ raw: String, to change: inout FileChange) {
        guard let first = raw.first else { return }
        let text = String(raw.dropFirst())
        switch first {
        case "+":
            change.added += 1
            change.append(DiffLine(kind: .added, text: text))
        case "-":
            change.removed += 1
            change.append(DiffLine(kind: .removed, text: text))
        case " ":
            change.append(DiffLine(kind: .context, text: text))
        default:
            break   // např. „\ No newline at end of file“
        }
    }

    /// Počet řádků (poslední bez \n se počítá taky).
    static func lineCount(_ text: String) -> Int {
        guard !text.isEmpty else { return 0 }
        let newlines = text.utf8.reduce(0) { $1 == 10 ? $0 + 1 : $0 }
        return text.utf8.last == 10 ? newlines : newlines + 1
    }

    /// Jen prvních `limit` řádků – u velkého souboru nemá smysl dělit celý obsah.
    static func prefixLines(_ text: String, limit: Int) -> [String] {
        var result: [String] = []
        var start = text.startIndex
        while start < text.endIndex, result.count < limit {
            let end = text[start...].firstIndex(of: "\n") ?? text.endIndex
            result.append(String(text[start..<end]))
            start = end < text.endIndex ? text.index(after: end) : end
        }
        return result
    }

    static func splitLines(_ text: String) -> [String] {
        guard !text.isEmpty else { return [] }
        var lines = text.components(separatedBy: "\n")
        if lines.last == "" { lines.removeLast() }
        return lines
    }
}

/// Jednoduchý řádkový rozdíl (nejdelší společná posloupnost) – jen pro malé úpravy bez hotového rozdílu.
enum LineDiff {
    static func diff(old: [String], new: [String]) -> [DiffLine] {
        // Společný začátek a konec rovnou, zbytek přes LCS; velké kusy se jen vypíšou jako odebrané a přidané.
        var start = 0
        while start < old.count, start < new.count, old[start] == new[start] { start += 1 }
        var endOld = old.count, endNew = new.count
        while endOld > start, endNew > start, old[endOld - 1] == new[endNew - 1] { endOld -= 1; endNew -= 1 }

        var result = old[..<start].map { DiffLine(kind: .context, text: $0) }
        let a = Array(old[start..<endOld]), b = Array(new[start..<endNew])
        if a.count * b.count > 250_000 {
            result += a.map { DiffLine(kind: .removed, text: $0) } + b.map { DiffLine(kind: .added, text: $0) }
        } else {
            result += lcs(a, b)
        }
        result += old[endOld...].map { DiffLine(kind: .context, text: $0) }
        return result
    }

    private static func lcs(_ a: [String], _ b: [String]) -> [DiffLine] {
        let n = a.count, m = b.count
        guard n > 0 else { return b.map { DiffLine(kind: .added, text: $0) } }
        guard m > 0 else { return a.map { DiffLine(kind: .removed, text: $0) } }
        var table = [[Int]](repeating: [Int](repeating: 0, count: m + 1), count: n + 1)
        for i in stride(from: n - 1, through: 0, by: -1) {
            for j in stride(from: m - 1, through: 0, by: -1) {
                table[i][j] = a[i] == b[j] ? table[i + 1][j + 1] + 1 : max(table[i + 1][j], table[i][j + 1])
            }
        }
        var i = 0, j = 0
        var out: [DiffLine] = []
        while i < n, j < m {
            if a[i] == b[j] {
                out.append(DiffLine(kind: .context, text: a[i])); i += 1; j += 1
            } else if table[i + 1][j] >= table[i][j + 1] {
                out.append(DiffLine(kind: .removed, text: a[i])); i += 1
            } else {
                out.append(DiffLine(kind: .added, text: b[j])); j += 1
            }
        }
        out += a[i...].map { DiffLine(kind: .removed, text: $0) }
        out += b[j...].map { DiffLine(kind: .added, text: $0) }
        return out
    }
}

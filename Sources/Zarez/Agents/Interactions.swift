import Foundation

// Otázky (AskUserQuestion) a plány (ExitPlanMode) z Claude Code, na které se odpovídá přímo ve výřezu.
// Nápad z projektu Coucou (https://github.com/louis-cfm/coucou, MIT); kód je vlastní podle dokumentace háčků:
// háček PreToolUse počká na odpověď a vrátí `permissionDecision: "allow"` s `updatedInput`
// (u otázek původní `questions` + `answers`), u plánu případně `deny` s připomínkou.

/// Jedna otázka z nástroje AskUserQuestion.
struct AgentQuestion: Equatable {
    struct Option: Equatable {
        let label: String
        let detail: String
    }

    /// Text otázky přesně tak, jak přišel – je to klíč odpovědi.
    let question: String
    let header: String
    let options: [Option]
    let multiSelect: Bool

    var text: String { question.trimmingCharacters(in: .whitespacesAndNewlines) }

    /// `tool_input.questions` → otázky. Když některá nedává smysl, vrátí méně položek (pak odpoví terminál).
    static func parse(_ input: [String: Any]) -> [AgentQuestion] {
        let raw = (input["questions"] as? [[String: Any]]) ?? []
        return raw.compactMap { q in
            guard let question = q["question"] as? String,
                  !question.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
            let options = ((q["options"] as? [[String: Any]]) ?? []).compactMap { o -> Option? in
                guard let label = o["label"] as? String,
                      !label.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
                return Option(label: label, detail: (o["description"] as? String) ?? "")
            }
            return AgentQuestion(question: question, header: (q["header"] as? String) ?? "",
                                 options: options, multiSelect: (q["multiSelect"] as? Bool) ?? false)
        }
    }
}

/// Otázka nebo plán, který čeká ve výřezu na odpověď.
struct PendingInteraction: Identifiable, Equatable {
    enum Kind: Equatable {
        case questions([AgentQuestion])
        case plan(String)
    }

    let id = UUID()
    let sessionID: String
    let agent: Agent
    let kind: Kind
    let deadline: Date

    var isPlan: Bool { if case .plan = kind { return true }; return false }

    static func == (a: PendingInteraction, b: PendingInteraction) -> Bool { a.id == b.id }
}

/// Drží čekající háčky otázek a plánů, dokud neodpovíš ve výřezu, nepošleš to do terminálu, nebo nevyprší čas
/// (pak háček nic nevrátí a otázku či plán ukáže terminál jako obvykle).
@MainActor
final class InteractionCenter: ObservableObject {
    @Published private(set) var pending: [PendingInteraction] = [] {
        didSet { onChange?() }
    }

    var onChange: (() -> Void)?

    /// Tak dlouho čeká ve výřezu. Terminál mezitím ukazuje hlášku háčku, že se odpovídá ve výřezu.
    nonisolated static let waitTime: TimeInterval = 300

    nonisolated static let tools: Set<String> = ["AskUserQuestion", "ExitPlanMode"]

    private var replies: [UUID: (String?) -> Void] = [:]
    private var inputs: [UUID: [String: Any]] = [:]
    private var timeouts: [UUID: DispatchWorkItem] = [:]

    func pending(for sessionID: String) -> PendingInteraction? {
        pending.last { $0.sessionID == sessionID }
    }

    /// Háček PreToolUse u AskUserQuestion / ExitPlanMode čeká. `reply` pošle jeho výstup (nil = bez odpovědi).
    /// Vrátí id karty, nebo nil, když se rovnou odpovědělo „nic“ (pak se ptá terminál).
    @discardableResult
    func add(_ event: HookEvent, reply: @escaping (String?) -> Void) -> UUID? {
        // Přes SSH se nejspíš nikdo nedívá na výřez tohohle Macu – otázka by jen 5 minut blokovala.
        guard AgentPrefs.interactionsInNotch, event.agent == .claude, event.name == "PreToolUse", !event.viaSSH else {
            reply(nil); return nil
        }
        let kind: PendingInteraction.Kind
        switch event.toolName {
        case "AskUserQuestion":
            let questions = AgentQuestion.parse(event.toolInput)
            let count = (event.toolInput["questions"] as? [Any])?.count ?? 0
            guard !questions.isEmpty, questions.count == count else { reply(nil); return nil }
            kind = .questions(questions)
        case "ExitPlanMode":
            guard let plan = event.toolInput["plan"] as? String,
                  !plan.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { reply(nil); return nil }
            kind = .plan(plan)
        default:
            reply(nil); return nil
        }
        // Druhá otázka téže relace (nemělo by se stát) nahradí tu starou.
        for old in pending where old.sessionID == event.sessionID { finish(old.id, output: nil) }

        let item = PendingInteraction(sessionID: event.sessionID, agent: event.agent, kind: kind,
                                      deadline: Clock.now().addingTimeInterval(Self.waitTime))
        replies[item.id] = reply
        inputs[item.id] = event.toolInput
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated { self?.finish(item.id, output: nil) }
        }
        timeouts[item.id] = work
        Clock.after(Self.waitTime, execute: work)
        pending.append(item)
        return item.id
    }

    /// Odpovědi: pro každou otázku vybrané možnosti nebo vlastní text (víc možností se spojí čárkou).
    /// True, když odpověď odešla čekajícímu háčku.
    @discardableResult
    func answer(_ id: UUID, picks: [[String]]) -> Bool {
        guard let item = pending.first(where: { $0.id == id }), case .questions(let questions) = item.kind,
              let output = Self.answerOutput(input: inputs[id] ?? [:], questions: questions, picks: picks) else { return false }
        RecapStore.shared.note(.question)
        finish(id, output: output)
        return true
    }

    @discardableResult
    func approvePlan(_ id: UUID) -> Bool {
        guard let item = pending.first(where: { $0.id == id }), item.isPlan else { return false }
        RecapStore.shared.note(.plan)
        finish(id, output: Self.allow(inputs[id] ?? [:]))
        return true
    }

    /// Plán vrátit s připomínkou: Claude zůstane v plánování a předloží upravený plán.
    @discardableResult
    func revisePlan(_ id: UUID, feedback: String) -> Bool {
        guard let item = pending.first(where: { $0.id == id }), item.isPlan,
              let output = Self.reviseOutput(feedback) else { return false }
        finish(id, output: output)
        return true
    }

    /// Čekající háček zmizel (Esc v terminálu, agent skončil): karta pryč. Vrátí relaci, jejíž tah tím skončil.
    @discardableResult
    func hookGone(_ id: UUID) -> String? {
        guard let item = pending.first(where: { $0.id == id }) else { return nil }
        finish(id, output: nil)
        return item.sessionID
    }

    /// ✕ / V terminálu: otázku nebo plán převezme terminál.
    func release(_ id: UUID) {
        finish(id, output: nil)
    }

    func releaseAll() {
        for item in pending { finish(item.id, output: nil) }
    }

    /// Tah skončil (nebo nástroj proběhl jinde) – čekající karta už nemá komu odpovědět.
    func observe(_ event: HookEvent) {
        let endsTurn = ["UserPromptSubmit", "Stop", "StopFailure", "SessionEnd"].contains(event.name)
        let toolDone = ["PostToolUse", "PostToolUseFailure"].contains(event.name) && Self.tools.contains(event.toolName ?? "")
        guard endsTurn || toolDone else { return }
        for item in pending where item.sessionID == event.sessionID { finish(item.id, output: nil) }
    }

    private func finish(_ id: UUID, output: String?) {
        timeouts.removeValue(forKey: id)?.cancel()
        inputs[id] = nil
        pending.removeAll { $0.id == id }
        replies.removeValue(forKey: id)?(output.map { "\(ApprovalToken.value) \($0)" })
    }

    // MARK: - Výstup háčku (podle dokumentace Claude Code)

    /// `updatedInput` nahrazuje celý vstup nástroje, proto se vrací původní vstup + `answers`.
    nonisolated static func answerOutput(input: [String: Any], questions: [AgentQuestion], picks: [[String]]) -> String? {
        let cleaned = picks.map { $0.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty } }
        guard cleaned.count == questions.count, cleaned.allSatisfy({ !$0.isEmpty }) else { return nil }
        var answers: [String: String] = [:]
        for (question, chosen) in zip(questions, cleaned) {
            answers[question.question] = question.multiSelect ? chosen.joined(separator: ", ") : chosen[0]
        }
        var updated = input
        updated["answers"] = answers
        return allow(updated)
    }

    nonisolated static func reviseOutput(_ feedback: String) -> String? {
        let text = feedback.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        return json(["hookSpecificOutput": [
            "hookEventName": "PreToolUse",
            "permissionDecision": "deny",
            "permissionDecisionReason": "The user reviewed the plan in the Zářez notch and wants these changes: \(text)",
        ]])
    }

    nonisolated static func allow(_ input: [String: Any]) -> String? {
        json(["hookSpecificOutput": ["hookEventName": "PreToolUse", "permissionDecision": "allow", "updatedInput": input]])
    }

    nonisolated private static func json(_ object: [String: Any]) -> String? {
        guard JSONSerialization.isValidJSONObject(object),
              let data = try? JSONSerialization.data(withJSONObject: object, options: [.withoutEscapingSlashes]) else { return nil }
        return String(data: data, encoding: .utf8)
    }
}

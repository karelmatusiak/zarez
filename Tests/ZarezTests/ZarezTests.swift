import XCTest
import SwiftUI
import AppKit
@testable import Zarez

/// Testy nesmí psát do skutečného souhrnu v ~/Library/Application Support/Zarez.
@MainActor private let isolateRecap: Void = { RecapStore.shared = RecapStore(persist: false) }()

/// Porty jen pro tyto testy. Skutečný Zářez poslouchá na výchozím portu (EventServer.defaultPort) –
/// na ten se testy nikdy nepřipojují.
private enum TestPorts {
    /// Místní server pro háček otázek a plánů.
    static let interact: UInt16 = 47_850
    /// Místní server pro háčky Gemini.
    static let gemini: UInt16 = 47_851
    /// Tady nikdo neposlouchá – jako když Zářez neběží.
    static let closed: UInt16 = 47_859
}

/// Nastavení agentů (např. „agentInteractions“) jen pro tento proces: dočasná doména argumentů,
/// do předvoleb se nic neukládá. Po testu se vrátí, jak bylo.
private func setAgentPref(_ key: String, _ value: Bool, in test: XCTestCase) {
    let defaults = UserDefaults.standard
    let name = UserDefaults.argumentDomain
    let before = defaults.volatileDomain(forName: name)
    var domain = before
    domain[key] = value
    defaults.removeVolatileDomain(forName: name)
    defaults.setVolatileDomain(domain, forName: name)
    test.addTeardownBlock {
        defaults.removeVolatileDomain(forName: name)
        defaults.setVolatileDomain(before, forName: name)
    }
}

/// Jazyk po testu vrátit, jak byl: L10n si ho ukládá do předvoleb testovacího procesu
/// a další spuštění testů by jinak začínalo v jazyce, který tu zůstal naposledy.
private func keepLanguage(_ test: XCTestCase) {
    let before = L10n.shared.language
    test.addTeardownBlock { L10n.shared.language = before }
}

/// Prostředí pro skutečný příkaz háčku: bez SSH_CONNECTION, jinak by háček hlásil relaci přes SSH
/// a karta by se ve výřezu vůbec neukázala (třeba když testy běží přes SSH).
private func hookEnvironment() -> [String: String] {
    ProcessInfo.processInfo.environment.filter { $0.key != "SSH_CONNECTION" }
}

private func object(_ json: String) throws -> [String: Any] {
    try XCTUnwrap(JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
}

private let questionInput: [String: Any] = ["questions": [
    ["question": "Which color?", "header": "Color", "multiSelect": false,
     "options": [["label": "Red", "description": "warm"], ["label": "Blue", "description": "cool"]]],
    ["question": "Which sizes?", "header": "Size", "multiSelect": true,
     "options": [["label": "S", "description": ""], ["label": "M", "description": ""], ["label": "L", "description": ""]]],
]]

final class InteractionTests: XCTestCase {
    func testAnswerOutputMatchesDocumentedShape() throws {
        let questions = AgentQuestion.parse(questionInput)
        XCTAssertEqual(questions.count, 2)
        let out = try XCTUnwrap(InteractionCenter.answerOutput(input: questionInput, questions: questions,
                                                               picks: [["Blue"], ["S", "L"]]))
        let hso = try XCTUnwrap(try object(out)["hookSpecificOutput"] as? [String: Any])
        XCTAssertEqual(hso["hookEventName"] as? String, "PreToolUse")
        XCTAssertEqual(hso["permissionDecision"] as? String, "allow")
        let updated = try XCTUnwrap(hso["updatedInput"] as? [String: Any])
        XCTAssertEqual((updated["questions"] as? [Any])?.count, 2, "questions must be echoed back")
        XCTAssertEqual(updated["answers"] as? [String: String], ["Which color?": "Blue", "Which sizes?": "S, L"])
    }

    func testCustomAnswerAndMissingPick() throws {
        let questions = AgentQuestion.parse(questionInput)
        XCTAssertNil(InteractionCenter.answerOutput(input: questionInput, questions: questions, picks: [["Blue"], []]))
        XCTAssertNil(InteractionCenter.answerOutput(input: questionInput, questions: questions, picks: [["Blue"]]))
        let out = try XCTUnwrap(InteractionCenter.answerOutput(input: questionInput, questions: questions,
                                                               picks: [["  Green  "], ["M"]]))
        let updated = (try object(out)["hookSpecificOutput"] as? [String: Any])?["updatedInput"] as? [String: Any]
        XCTAssertEqual(updated?["answers"] as? [String: String], ["Which color?": "Green", "Which sizes?": "M"])
    }

    func testPlanOutputs() throws {
        let allow = try XCTUnwrap(InteractionCenter.allow(["plan": "# Plan", "planFilePath": "/tmp/p.md"]))
        let hso = try XCTUnwrap(try object(allow)["hookSpecificOutput"] as? [String: Any])
        XCTAssertEqual(hso["permissionDecision"] as? String, "allow")
        XCTAssertEqual((hso["updatedInput"] as? [String: Any])?["planFilePath"] as? String, "/tmp/p.md")
        let deny = try XCTUnwrap(InteractionCenter.reviseOutput("Name it hello2.txt"))
        let d = try XCTUnwrap(try object(deny)["hookSpecificOutput"] as? [String: Any])
        XCTAssertEqual(d["permissionDecision"] as? String, "deny")
        XCTAssertTrue((d["permissionDecisionReason"] as? String ?? "").contains("Name it hello2.txt"))
        XCTAssertNil(InteractionCenter.reviseOutput("   "))
    }

    @MainActor
    func testCenterTokenAndRelease() throws {
        _ = isolateRecap
        setAgentPref("agentInteractions", true, in: self)
        let center = InteractionCenter()
        let json = try JSONSerialization.data(withJSONObject: ["hook_event_name": "PreToolUse", "session_id": "s1",
                                                               "tool_name": "AskUserQuestion", "tool_input": questionInput])
        let event = try XCTUnwrap(HookEvent(data: json))
        var replies: [String?] = []
        center.add(event) { replies.append($0) }
        XCTAssertEqual(center.pending.count, 1)
        let id = try XCTUnwrap(center.pending.first?.id)
        center.answer(id, picks: [["Red"], ["M"]])
        XCTAssertTrue(center.pending.isEmpty)
        let reply = try XCTUnwrap(replies.first ?? nil)
        XCTAssertTrue(reply.hasPrefix(ApprovalToken.value + " "), "the hook only trusts token-prefixed answers")

        center.add(event) { replies.append($0) }
        center.release(try XCTUnwrap(center.pending.first?.id))
        XCTAssertEqual(replies.count, 2)
        XCTAssertNil(replies[1], "In terminal = no output")

        // Turned off: answer immediately with nothing.
        setAgentPref("agentInteractions", false, in: self)
        center.add(event) { replies.append($0) }
        XCTAssertTrue(center.pending.isEmpty)
        XCTAssertEqual(replies.count, 3)
        XCTAssertNil(replies[2])
    }
}

final class FileChangeTests: XCTestCase {
    private func fixtureEvents() throws -> [HookEvent] {
        let url = try TestEnv.fixture("claude-post-tool-use.jsonl")
        return try String(contentsOf: url, encoding: .utf8).split(separator: "\n").compactMap { HookEvent(data: Data($0.utf8)) }
    }

    func testRealClaudePayloads() throws {
        let events = try fixtureEvents()
        XCTAssertEqual(events.count, 3)
        let changes = events.map(FileChanges.from)
        XCTAssertEqual(changes[0].first?.added, 3)
        XCTAssertEqual(changes[0].first?.removed, 0)
        XCTAssertEqual(changes[0].first?.created, true)
        XCTAssertEqual(changes[1].first?.added, 2)
        XCTAssertEqual(changes[1].first?.removed, 1)
        XCTAssertEqual(changes[1].first?.lines.map(\.kind), [.context, .removed, .added, .added, .context])
        XCTAssertEqual(changes[2].first?.added, 1)
        XCTAssertEqual(changes[2].first?.removed, 4)
        XCTAssertEqual(changes[2].first?.created, false)
    }

    @MainActor
    func testSessionMergesSameFile() throws {
        let store = SessionStore()
        store.handle(HookEvent(name: "UserPromptSubmit", sessionID: "s1", cwd: "/notes"))
        for event in try fixtureEvents() { store.handle(event) }
        let s = try XCTUnwrap(store.sessions["s1"])
        XCTAssertEqual(s.changes.count, 1, "three edits of one file merge")
        XCTAssertEqual(s.linesAdded, 6)
        XCTAssertEqual(s.linesRemoved, 5)
        store.handle(HookEvent(name: "UserPromptSubmit", sessionID: "s1"))
        XCTAssertTrue(store.sessions["s1"]?.changes.isEmpty ?? false, "a new prompt starts a new turn")
    }

    func testCodexPatch() {
        let patch = """
        *** Begin Patch
        *** Update File: Sources/App.swift
        @@ func run()
         let a = 1
        -let b = 2
        +let b = 3
        +let c = 4
        *** Add File: README.md
        +# Hello
        +World
        *** Delete File: old.txt
        *** End Patch
        """
        let files = FileChanges.codexPatch(patch)
        XCTAssertEqual(files.map(\.name), ["App.swift", "README.md", "old.txt"])
        XCTAssertEqual(files[0].added, 2); XCTAssertEqual(files[0].removed, 1)
        XCTAssertEqual(files[1].added, 2); XCTAssertTrue(files[1].created)
        XCTAssertTrue(files[2].deleted)
    }

    func testFallbackDiffWithoutStructuredPatch() throws {
        let change = try XCTUnwrap(FileChanges.claude(tool: "Edit",
            input: ["file_path": "/x/a.txt", "old_string": "a\nb\nc", "new_string": "a\nB1\nB2\nc"], response: [:]))
        XCTAssertEqual(change.added, 2)
        XCTAssertEqual(change.removed, 1)
        let multi = try XCTUnwrap(FileChanges.claude(tool: "MultiEdit", input: ["file_path": "/x/a.txt", "edits": [
            ["old_string": "x", "new_string": "y"], ["old_string": "p\nq", "new_string": "p"],
        ]], response: [:]))
        XCTAssertEqual(multi.added, 1)
        XCTAssertEqual(multi.removed, 2)
    }
}

final class SessionTests: XCTestCase {
    @MainActor
    func testQuestionAndPlanPutSessionInWaiting() throws {
        let store = SessionStore()
        var transitions = 0
        store.onTransition = { if case .needsAttention = $0 { transitions += 1 } }
        store.handle(HookEvent(name: "UserPromptSubmit", sessionID: "s1"))
        store.handle(HookEvent(name: "PreToolUse", sessionID: "s1", toolName: "AskUserQuestion", toolInput: questionInput))
        guard case .waiting(let message) = store.sessions["s1"]?.state else { return XCTFail("not waiting") }
        XCTAssertEqual(message, "Which color?")
        XCTAssertEqual(store.sessions["s1"]?.toolCount, 0)
        store.handle(HookEvent(name: "PostToolUse", sessionID: "s1", toolName: "AskUserQuestion", toolInput: questionInput))
        XCTAssertEqual(store.sessions["s1"]?.state, .thinking)
        store.handle(HookEvent(name: "PreToolUse", sessionID: "s1", toolName: "ExitPlanMode", toolInput: ["plan": "x"]))
        guard case .waiting = store.sessions["s1"]?.state else { return XCTFail("plan not waiting") }
        XCTAssertEqual(transitions, 2)
        store.handle(HookEvent(name: "PreToolUse", sessionID: "s1", toolName: "Bash", toolInput: ["command": "ls"]))
        XCTAssertEqual(store.sessions["s1"]?.turnCommands, 1)
    }
}

final class RecapTests: XCTestCase {
    @MainActor
    func testWeekSummaryAndAnnouncement() throws {
        let recap = RecapStore(persist: false)
        let cal = RecapStore.calendar
        // Středa 11. 11. 2026 → minulý týden je 2.–8. 11.
        let now = try XCTUnwrap(cal.date(from: DateComponents(year: 2026, month: 11, day: 11, hour: 9)))
        let lastWed = now.addingTimeInterval(-7 * 86_400)
        var s = Session(id: "a", agent: .claude, cwd: "/p/zarez")
        s.lastTurnStart = lastWed.addingTimeInterval(-600)
        s.lastTurnDuration = 600
        s.lastTurnWorking = 600
        s.lastTurnTally = TurnTally(files: 1, added: 10, removed: 2, commands: 3)
        recap.record(s, at: lastWed)
        recap.record(s, at: lastWed.addingTimeInterval(5))   // Stop podruhé – nic nového
        var t = Session(id: "b", agent: .codex, cwd: "/p/web")
        t.lastTurnStart = lastWed.addingTimeInterval(3480)
        t.lastTurnDuration = 120
        t.lastTurnWorking = 60                                // minutu čekal na odpověď
        recap.record(t, at: lastWed.addingTimeInterval(3600))
        recap.note(.allow, at: lastWed)
        recap.note(.deny, at: lastWed)
        recap.note(.question, at: lastWed)

        let week = try XCTUnwrap(recap.lastWeek(now: now))
        XCTAssertEqual(week.turns, 2)
        XCTAssertEqual(week.sessions, 2)
        XCTAssertEqual(week.seconds, 660, accuracy: 0.5, "waiting for the user is not work")
        XCTAssertEqual(week.added, 10)
        XCTAssertEqual(week.commands, 3)
        XCTAssertEqual(week.allowed, 1)
        XCTAssertEqual(week.denied, 1)
        XCTAssertEqual(week.questions, 1)
        XCTAssertEqual(week.topProject, "zarez")
        XCTAssertEqual(week.topAgent, "Claude")
        XCTAssertNil(recap.thisWeek(now: now))

        XCTAssertNotNil(recap.announcementIfDue(now: now))
        XCTAssertNil(recap.announcementIfDue(now: now.addingTimeInterval(3600)), "once a week")
        XCTAssertNotNil(recap.cardWeek(now: now))
        recap.dismissCard(now: now)
        XCTAssertNil(recap.cardWeek(now: now))
    }
}

final class HookInstallerTests: XCTestCase {
    func testInstallKeepsForeignHooksAndAddsInteractionHook() throws {
        let dir = try TestEnv.scratch("hooks", for: self)
        let url = dir.appendingPathComponent("settings.json")
        // Výchozí port jen jako text v dočasném souboru (nic se nespouští) – isInstalled(at:) hledá háčky pro něj.
        let port = AgentPrefs.port
        // Cizí háček + náš starý (bez háčku na otázky) – jako po instalaci verze 1.2.0.
        let old: [String: Any] = ["model": "opus", "hooks": [
            "PreToolUse": [
                ["matcher": "Bash", "hooks": [["type": "command", "command": "my-linter"]]],
                ["matcher": "*", "hooks": [["type": "command", "command": HookInstaller.command(port: port)]]],
            ],
        ]]
        try JSONSerialization.data(withJSONObject: old).write(to: url)
        XCTAssertFalse(HookInstaller.isInstalled(at: url))

        try HookInstaller.install(port: port, at: url)
        XCTAssertTrue(HookInstaller.isInstalled(at: url))
        let settings = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        XCTAssertEqual(settings["model"] as? String, "opus")
        let pre = try XCTUnwrap((settings["hooks"] as? [String: Any])?["PreToolUse"] as? [[String: Any]])
        XCTAssertEqual(pre.count, 3, "foreign hook + our * hook + our question/plan hook")
        XCTAssertEqual(pre[0]["matcher"] as? String, "Bash")
        let interaction = try XCTUnwrap(pre.first { $0["matcher"] as? String == HookInstaller.interactionMatcher })
        let hook = try XCTUnwrap((interaction["hooks"] as? [[String: Any]])?.first)
        XCTAssertTrue((hook["command"] as? String ?? "").contains("/interact?src=zarez-agent"))
        // Od verze háčků 2 nese každý náš háček klíč X-Zarez-Auth – bez něj server žádnou kartu neukáže.
        XCTAssertTrue((hook["command"] as? String ?? "").contains("X-Zarez-Auth: "))
        XCTAssertEqual(hook["timeout"] as? Int, 330)

        // Druhá instalace nic nezdvojí.
        try HookInstaller.install(port: port, at: url)
        let again = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        XCTAssertEqual(((again["hooks"] as? [String: Any])?["PreToolUse"] as? [Any])?.count, 3)
    }
}

// MARK: - Vykreslení mimo obrazovku (PNG do složky TestEnv.renders)

final class RenderTests: XCTestCase {
    static let out = TestEnv.renders("ZarezTests")

    @MainActor
    private func render<V: View>(_ view: V, _ name: String, width: CGFloat = 640) throws {
        let interactions = InteractionCenter()
        let content = view
            .frame(width: width)
            .padding(14)
            .background(Color.black)
            .environment(\.colorScheme, .dark)
            .environmentObject(L10n.shared)
            .environmentObject(interactions)
            .environmentObject(SessionStore())
            .environmentObject(ApprovalCenter())
            .environmentObject(RecapStore(persist: false))
        let renderer = ImageRenderer(content: content)
        renderer.scale = 2
        let image = try XCTUnwrap(renderer.cgImage)
        let png = try XCTUnwrap(NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]))
        try FileManager.default.createDirectory(at: Self.out, withIntermediateDirectories: true)
        try png.write(to: Self.out.appendingPathComponent("\(name).png"))
    }

    @MainActor
    func testRenderCards() throws {
        keepLanguage(self)
        for lang in [AppLanguage.cs, .en] {
            L10n.shared.language = lang
            let session = Session(id: "s1", agent: .claude, cwd: "/Users/me/zarez")
            let q = PendingInteraction(sessionID: "s1", agent: .claude, kind: .questions(AgentQuestion.parse([
                "questions": [["question": lang == .cs ? "Kterou databázi mám použít?" : "Which database should I use?",
                               "header": "DB", "multiSelect": false,
                               "options": [["label": "SQLite", "description": lang == .cs ? "Jeden soubor, nic se neinstaluje" : "One file, nothing to install"],
                                           ["label": "PostgreSQL", "description": lang == .cs ? "Server, víc uživatelů" : "Server, many users"],
                                           ["label": "Core Data", "description": lang == .cs ? "Nativně v Applu" : "Native on Apple"]]],
                              ["question": "Testy?", "header": "Tests", "multiSelect": true,
                               "options": [["label": "Unit", "description": ""], ["label": "UI", "description": ""]]]],
            ])), deadline: Date().addingTimeInterval(287))
            if case .questions(let qs) = q.kind {
                try render(QuestionCard(item: q, questions: qs, project: session.projectName), "question-\(lang.rawValue)")
            }
            let plan = """
            # \(lang == .cs ? "Plán: tmavý režim" : "Plan: dark mode")
            1. \(lang == .cs ? "Přidat přepínač **Vzhled** do Nastavení" : "Add an **Appearance** switch to Settings")
            2. \(lang == .cs ? "Převést barvy na systémové" : "Move colours to system colours")
               - `Theme.swift`, `SettingsView.swift`
            3. \(lang == .cs ? "Spustit testy a opravit snímky" : "Run the tests and fix snapshots")

            ```
            swift test
            ```
            """
            let p = PendingInteraction(sessionID: "s1", agent: .claude, kind: .plan(plan), deadline: Date().addingTimeInterval(241))
            try render(PlanCard(item: p, plan: plan, project: session.projectName), "plan-\(lang.rawValue)")

            var withChanges = session
            withChanges.state = .done
            withChanges.lastSummary = lang == .cs ? "Hotovo, přidal jsem přepínač vzhledu." : "Done, I added the appearance switch."
            withChanges.changes = FileChanges.codexPatch("""
            *** Update File: Sources/SettingsView.swift
            @@
             Section("Vzhled") {
            -    Toggle("Tmavý", isOn: $dark)
            +    Picker("Vzhled", selection: $appearance) {
            +        Text("Světlý").tag(0)
            +        Text("Tmavý").tag(1)
            +    }
             }
            *** Add File: Sources/Theme.swift
            +import SwiftUI
            +enum Theme { static let accent = Color.accentColor }
            """)
            try render(VStack { AgentRow(session: withChanges, onReply: {}, onChanges: {}) }, "row-\(lang.rawValue)")
            try render(ChangesView(session: withChanges, onClose: {}).frame(height: 200), "changes-\(lang.rawValue)")

            let week = WeekSummary(start: Date(timeIntervalSince1970: 1_793_660_400), end: Date(timeIntervalSince1970: 1_794_265_200),
                                   seconds: 45_000, turns: 63, sessions: 14, projects: 4, files: 212, added: 4_816, removed: 1_327,
                                   commands: 389, allowed: 57, denied: 3, questions: 9, plans: 4, topProject: "zarez",
                                   topAgent: "Claude", busiestDay: Date(timeIntervalSince1970: 1_793_833_200), longestTurn: 2_860)
            try render(RecapCard(week: week), "recap-card-\(lang.rawValue)")
            try render(ZarekWeekSummary(week: week, color: .dusk, accessory: .none), "recap-settings-\(lang.rawValue)", width: 600)
            let share = ImageRenderer(content: ZarekWeekShareImage(week: week, color: .dusk, accessory: .none))
            share.scale = 1
            let cg = try XCTUnwrap(share.cgImage)
            try XCTUnwrap(NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:]))
                .write(to: Self.out.appendingPathComponent("recap-share-\(lang.rawValue).png"))
        }
    }
}

final class RenderContentTests: XCTestCase {
    /// Obsah, který ve výřezu leží v ScrollView (ImageRenderer ScrollView nevykreslí).
    @MainActor
    func testRenderScrollContents() throws {
        keepLanguage(self)
        L10n.shared.language = .cs
        let plan = """
        # Plán: tmavý režim
        1. Přidat přepínač **Vzhled** do Nastavení
        2. Převést barvy na systémové
           - `Theme.swift`, `SettingsView.swift`
        3. Spustit testy a opravit snímky

        ```
        swift test
        ```
        """
        let changes = FileChanges.codexPatch("""
        *** Update File: Sources/SettingsView.swift
        @@
         Section("Vzhled") {
        -    Toggle("Tmavý", isOn: $dark)
        +    Picker("Vzhled", selection: $appearance) {
        +        Text("Světlý").tag(0)
        +    }
         }
        @@
         // konec
        *** Add File: Sources/Theme.swift
        +import SwiftUI
        """)
        let view = HStack(alignment: .top, spacing: 16) {
            PlanText(markdown: plan).frame(width: 300, alignment: .leading)
            VStack(alignment: .leading, spacing: 2) {
                ForEach(changes) { c in ChangeRow(change: c, selected: c.path == changes.first?.path) {} }
            }
            .frame(width: 190)
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array((changes.first?.lines ?? []).enumerated()), id: \.offset) { _, line in DiffLineRow(line: line, width: 330) }
            }
        }
        .padding(14).frame(width: 900, alignment: .leading).background(Color.black)
        .environment(\.colorScheme, .dark).environmentObject(L10n.shared)
        let r = ImageRenderer(content: view)
        r.scale = 2
        let cg = try XCTUnwrap(r.cgImage)
        try XCTUnwrap(NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:]))
            .write(to: RenderTests.out.appendingPathComponent("scroll-contents-cs.png"))
    }
}

/// Celá cesta: skutečný příkaz háčku (sh + curl) → místní server na testovacím portu → odpověď ve „výřezu“ → výstup háčku.
final class EndToEndTests: XCTestCase {
    @MainActor
    private func runHook(port: UInt16, payload: [String: Any], center: InteractionCenter,
                         act: (UUID) -> Void) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", HookInstaller.interactionCommand(port: port)]
        process.environment = hookEnvironment()
        let stdin = Pipe(), stdout = Pipe()
        process.standardInput = stdin
        process.standardOutput = stdout
        try process.run()
        stdin.fileHandleForWriting.write(try JSONSerialization.data(withJSONObject: payload))
        try stdin.fileHandleForWriting.close()
        let deadline = Date().addingTimeInterval(8)
        while center.pending.isEmpty && Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
        let id = try XCTUnwrap(center.pending.first?.id, "the hook never reached the app")
        act(id)
        while process.isRunning && Date() < deadline.addingTimeInterval(5) { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
        XCTAssertFalse(process.isRunning)
        return String(decoding: stdout.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    }

    @MainActor
    func testHookCommandRoundTrip() throws {
        _ = isolateRecap
        setAgentPref("agentInteractions", true, in: self)
        let port = TestPorts.interact
        let center = InteractionCenter()
        let server = EventServer(port: port) { _ in }
        server.onInteract = { event, reply, onClose in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let id = center.add(event, reply: reply) else { return }
                    onClose { DispatchQueue.main.async { MainActor.assumeIsolated { _ = center.hookGone(id) } } }
                }
            }
        }
        try server.start()
        defer { server.stop() }
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))

        let ask: [String: Any] = ["hook_event_name": "PreToolUse", "session_id": "e2e",
                                  "tool_name": "AskUserQuestion", "tool_input": questionInput]
        let out = try runHook(port: port, payload: ask, center: center) { center.answer($0, picks: [["Blue"], ["S", "M"]]) }
        XCTAssertFalse(out.contains(ApprovalToken.value), "the token must not reach Claude Code")
        let hso = try XCTUnwrap(try object(out)["hookSpecificOutput"] as? [String: Any])
        XCTAssertEqual((hso["updatedInput"] as? [String: Any])?["answers"] as? [String: String],
                       ["Which color?": "Blue", "Which sizes?": "S, M"])

        // „V terminálu“: háček nevypíše nic → Claude Code se zeptá sám.
        let released = try runHook(port: port, payload: ask, center: center) { center.release($0) }
        XCTAssertEqual(released, "")

        // Plán: připomínka → deny s důvodem.
        let plan: [String: Any] = ["hook_event_name": "PreToolUse", "session_id": "e2e",
                                   "tool_name": "ExitPlanMode", "tool_input": ["plan": "# P", "planFilePath": "/tmp/p.md"]]
        let revised = try runHook(port: port, payload: plan, center: center) { center.revisePlan($0, feedback: "use hello2.txt") }
        let d = try XCTUnwrap(try object(revised)["hookSpecificOutput"] as? [String: Any])
        XCTAssertEqual(d["permissionDecision"] as? String, "deny")

        // Bez tajného klíče žádná karta (podvržená otázka od cizího procesu).
        let forged = Process()
        forged.executableURL = URL(fileURLWithPath: "/usr/bin/curl")
        forged.arguments = ["-s", "-o", "/dev/null", "-w", "%{http_code}", "-X", "POST", "-H", "Content-Type: application/json",
                            "--data-binary", String(decoding: try JSONSerialization.data(withJSONObject: ask), as: UTF8.self),
                            "http://127.0.0.1:\(port)/interact?src=zarez-agent"]
        let code = Pipe()
        forged.standardOutput = code
        try forged.run()
        while forged.isRunning { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
        XCTAssertEqual(String(decoding: code.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self), "403")
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        XCTAssertTrue(center.pending.isEmpty)

        // Háček zmizí (Esc v terminálu ukončí curl) → karta zmizí taky.
        let hook = Process()
        hook.executableURL = URL(fileURLWithPath: "/bin/sh")
        hook.arguments = ["-c", HookInstaller.interactionCommand(port: port)]
        hook.environment = hookEnvironment()
        let input = Pipe()
        hook.standardInput = input
        hook.standardOutput = Pipe()
        try hook.run()
        input.fileHandleForWriting.write(try JSONSerialization.data(withJSONObject: ask))
        try input.fileHandleForWriting.close()
        var waited = Date()
        while center.pending.isEmpty && Date().timeIntervalSince(waited) < 8 { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
        XCTAssertEqual(center.pending.count, 1)
        let kill = Process()
        kill.executableURL = URL(fileURLWithPath: "/usr/bin/pkill")
        kill.arguments = ["-f", "127.0.0.1:\(port)/interact"]
        try kill.run()
        kill.waitUntilExit()
        waited = Date()
        while !center.pending.isEmpty && Date().timeIntervalSince(waited) < 5 { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
        XCTAssertTrue(center.pending.isEmpty, "the card must go when its hook goes")
        hook.terminate()
    }
}

final class HookInstallerEdgeTests: XCTestCase {
    func testSymlinkStaysAndUserHookInOurGroupSurvives() throws {
        let fm = FileManager.default
        let dir = try TestEnv.scratch("hooks-symlink", for: self)
        try fm.createDirectory(at: dir.appendingPathComponent("dotfiles"), withIntermediateDirectories: true)
        let real = dir.appendingPathComponent("dotfiles/settings.json")
        let link = dir.appendingPathComponent("settings.json")
        // Výchozí port jen jako text v dočasném souboru (nic se nespouští) – isInstalled(at:) hledá háčky pro něj.
        let port = AgentPrefs.port
        // Uživatel si do naší skupiny přidal vlastní příkaz.
        let old: [String: Any] = ["hooks": ["Stop": [["hooks": [
            ["type": "command", "command": HookInstaller.command(port: port)],
            ["type": "command", "command": "say done"],
        ]]]]]
        try JSONSerialization.data(withJSONObject: old).write(to: real)
        try fm.createSymbolicLink(at: link, withDestinationURL: real)

        try HookInstaller.install(port: port, at: link)
        XCTAssertEqual(try fm.destinationOfSymbolicLink(atPath: link.path), real.path, "still a symlink")
        XCTAssertTrue(HookInstaller.isInstalled(at: link))
        let stop = try XCTUnwrap(((JSONSerialization.jsonObject(with: Data(contentsOf: real)) as? [String: Any])?["hooks"]
            as? [String: Any])?["Stop"] as? [[String: Any]])
        let commands = stop.flatMap { ($0["hooks"] as? [[String: Any]] ?? []).compactMap { $0["command"] as? String } }
        XCTAssertTrue(commands.contains("say done"), "the user's own hook survives")
        XCTAssertEqual(commands.filter { $0.contains("zarez-agent") }.count, 1, "ours exactly once")
    }
}

final class QuestionHeightTests: XCTestCase {
    @MainActor
    func testTallestQuestionFits() throws {
        keepLanguage(self)
        L10n.shared.language = .cs
        let long = "Mám pro přihlašování použít vlastní účty v databázi, nebo raději přihlášení přes Apple a Google, a jak naložit se stávajícími uživateli?"
        let q = PendingInteraction(sessionID: "s1", agent: .claude, kind: .questions(AgentQuestion.parse([
            "questions": [["question": long, "header": "Auth", "multiSelect": false, "options": [
                ["label": "Vlastní účty", "description": "E-mail a heslo v naší databázi, plná kontrola, ale víc práce s bezpečností"],
                ["label": "Přihlášení přes Apple", "description": "Nejjednodušší pro uživatele Maců a iPhonů, bez hesel"],
                ["label": "Google i Apple", "description": "Pokryje skoro všechny, dvě integrace navíc"],
                ["label": "Odložit", "description": "Zatím bez přihlášení, jen místní data"]]]],
        ])), deadline: Date().addingTimeInterval(299))
        guard case .questions(let qs) = q.kind else { return XCTFail() }
        let view = QuestionCard(item: q, questions: qs, project: "zarez")
            .frame(width: 640).background(Color.black)
            .environment(\.colorScheme, .dark).environmentObject(L10n.shared).environmentObject(InteractionCenter())
        let r = ImageRenderer(content: view)
        r.scale = 2
        let cg = try XCTUnwrap(r.cgImage)
        let height = CGFloat(cg.height) / 2
        print("question card height: \(height) pt")
        try XCTUnwrap(NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:]))
            .write(to: RenderTests.out.appendingPathComponent("question-tall-cs.png"))
        XCTAssertLessThanOrEqual(height, 205, "must fit the agents tab (~210 pt)")
    }
}

// MARK: - Gemini (aplikace Gemini / Antigravity)

private func geminiEvent(_ event: String, _ payload: [String: Any]) throws -> HookEvent {
    var json = payload
    json["conversationId"] = json["conversationId"] ?? "c1"
    json["workspacePaths"] = json["workspacePaths"] ?? ["/Users/me/web"]
    return try XCTUnwrap(HookEvent(data: try JSONSerialization.data(withJSONObject: json),
                                   query: ["agent": "gemini", "event": event]))
}

final class GeminiTests: XCTestCase {
    @MainActor
    func testSessionFlow() throws {
        keepLanguage(self)
        L10n.shared.language = .cs
        let store = SessionStore()
        var started = 0, attention = 0, finished = 0
        store.onTransition = {
            switch $0 {
            case .started: started += 1
            case .needsAttention: attention += 1
            case .finished: finished += 1
            default: break
            }
        }
        store.handle(try geminiEvent("PreInvocation", ["lastUserInput": "Oprav testy", "invocationNum": 1]))
        var s = try XCTUnwrap(store.sessions["c1"])
        XCTAssertEqual(s.agent, .gemini)
        XCTAssertEqual(s.projectName, "web")
        XCTAssertEqual(s.state, .thinking)
        XCTAssertEqual(started, 1)

        store.handle(try geminiEvent("PreToolUse", ["toolCall": ["name": "run_command", "args": ["CommandLine": "npm test"]]]))
        s = try XCTUnwrap(store.sessions["c1"])
        XCTAssertEqual(s.statusTitle, "Spouští")
        XCTAssertEqual(s.statusDetail, "npm test")
        XCTAssertEqual(s.turnCommands, 1)

        store.handle(try geminiEvent("PostToolUse", ["toolCall": ["name": "write_to_file",
            "args": ["TargetFile": "/Users/me/web/a.txt", "CodeContent": "x\ny\n"]]]))
        store.handle(try geminiEvent("PostToolUse", ["toolCall": ["name": "replace_file_content",
            "args": ["TargetFile": "/Users/me/web/b.txt",
                     "ReplacementChunks": [["TargetContent": "a\nb", "ReplacementContent": "a\nc"]]]]]))
        s = try XCTUnwrap(store.sessions["c1"])
        XCTAssertEqual(s.changes.map(\.name), ["a.txt", "b.txt"])
        XCTAssertEqual(s.linesAdded, 3)
        XCTAssertEqual(s.linesRemoved, 1)

        store.handle(try geminiEvent("PreInvocation", ["invocationNum": 2]))
        XCTAssertEqual(started, 1, "a model call inside a running turn is not a new turn")

        store.handle(try geminiEvent("PreToolUse", ["toolCall": ["name": "ask_question",
            "args": ["questions": [["question": "Mám použít SQLite?", "options": ["Ano", "Ne"]]]]]]))
        guard case .waiting(let message) = store.sessions["c1"]?.state else { return XCTFail("not waiting") }
        XCTAssertEqual(message, "Mám použít SQLite?")
        XCTAssertEqual(attention, 1)
        store.handle(try geminiEvent("PostToolUse", ["toolCall": ["name": "ask_question", "args": [:]]]))
        store.handle(try geminiEvent("PostInvocation", ["invocationNum": 3]))
        XCTAssertEqual(store.sessions["c1"]?.state, .thinking)

        store.handle(try geminiEvent("Stop", ["terminationReason": "NO_TOOL_CALL", "fullyIdle": true]))
        XCTAssertEqual(store.sessions["c1"]?.state, .done)
        XCTAssertEqual(finished, 1)
        XCTAssertNotNil(store.sessions["c1"]?.lastTurnStart)

        // Další zpráva = nový tah, změny se vynulují.
        store.handle(try geminiEvent("PreInvocation", ["invocationNum": 1]))
        XCTAssertEqual(started, 2)
        XCTAssertTrue(store.sessions["c1"]?.changes.isEmpty ?? false)
        store.handle(try geminiEvent("Stop", ["terminationReason": "USER_CANCELED"]))
        XCTAssertEqual(store.sessions["c1"]?.state, .idle)

        store.handle(try geminiEvent("PreInvocation", [:]))
        store.handle(try geminiEvent("Stop", ["terminationReason": "ERROR", "error": "quota exceeded"]))
        guard case .error(let text) = store.sessions["c1"]?.state else { return XCTFail("no error") }
        XCTAssertEqual(text, "Agent error · quota exceeded")

        // Bez názvu události v adrese se nic nepřečte.
        XCTAssertNil(HookEvent(data: try JSONSerialization.data(withJSONObject: ["conversationId": "x"]), query: ["agent": "gemini"]))
    }

    func testInstallerKeepsOtherNamedHooks() throws {
        let dir = try TestEnv.scratch("gemini-hooks", for: self)
        let url = dir.appendingPathComponent("hooks.json")
        let other: [String: Any] = ["coucou": ["Stop": [["type": "command", "command": "nb-hook --agent antigravity Stop"]]]]
        try JSONSerialization.data(withJSONObject: other).write(to: url)

        // Výchozí port jen jako text v dočasném souboru (nic se nespouští) – isInstalled(at:) hledá háčky pro něj.
        try HookInstaller.Gemini.install(port: AgentPrefs.port, at: url)
        XCTAssertTrue(HookInstaller.Gemini.isInstalled(at: url))
        let file = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        XCTAssertNotNil(file["coucou"], "someone else's named hook stays")
        let ours = try XCTUnwrap(file["zarez"] as? [String: Any])
        let pre = try XCTUnwrap(ours["PreToolUse"] as? [[String: Any]])
        XCTAssertEqual(pre.first?["matcher"] as? String, "*")
        let stop = try XCTUnwrap(ours["Stop"] as? [[String: Any]])
        XCTAssertNil(stop.first?["matcher"], "lifecycle events are a flat list")
        XCTAssertTrue((stop.first?["command"] as? String ?? "").contains("agent=gemini&event=Stop"))

        try HookInstaller.Gemini.uninstall(at: url)
        let after = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        XCTAssertNil(after["zarez"])
        XCTAssertNotNil(after["coucou"])
    }

    /// Skutečný příkaz háčku přes sh: vždy vypíše platnou odpověď (i bez Zářezu) a událost dorazí na server.
    @MainActor
    func testHookCommandsAlwaysAnswer() throws {
        func run(_ event: String, port: UInt16, payload: [String: Any]) throws -> (String, TimeInterval) {
            let entry = try XCTUnwrap(HookInstaller.Gemini.events.first { $0.name == event })
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/bin/sh")
            p.arguments = ["-c", HookInstaller.Gemini.command(for: event, output: entry.output, port: port)]
            let input = Pipe(), output = Pipe()
            p.standardInput = input
            p.standardOutput = output
            let start = Date()
            try p.run()
            input.fileHandleForWriting.write(try JSONSerialization.data(withJSONObject: payload))
            try input.fileHandleForWriting.close()
            while p.isRunning { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
            return (String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self), Date().timeIntervalSince(start))
        }
        let payload: [String: Any] = ["conversationId": "c9", "workspacePaths": ["/tmp/x"],
                                      "toolCall": ["name": "run_command", "args": ["CommandLine": "ls"]]]
        // Zářez neběží (nikdo neposlouchá): odpověď hned.
        let (offline, took) = try run("PreToolUse", port: TestPorts.closed, payload: payload)
        XCTAssertEqual(offline, #"{"decision":"ask"}"#)
        XCTAssertLessThan(took, 1.5)

        let port = TestPorts.gemini
        var received: [HookEvent] = []
        let server = EventServer(port: port) { event in DispatchQueue.main.async { received.append(event) } }
        try server.start()
        defer { server.stop() }
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        let (online, _) = try run("PreToolUse", port: port, payload: payload)
        XCTAssertEqual(online, #"{"decision":"ask"}"#)
        let (stopOut, _) = try run("Stop", port: port, payload: ["conversationId": "c9", "terminationReason": "NO_TOOL_CALL"])
        XCTAssertEqual(stopOut, "{}")
        let deadline = Date().addingTimeInterval(3)
        while received.count < 2 && Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
        XCTAssertEqual(received.map(\.name), ["PreToolUse", "Stop"])
        XCTAssertEqual(received.first?.agent, .gemini)
        XCTAssertEqual(received.first?.toolName, "run_command")
        XCTAssertEqual(received.first?.toolInput["command"] as? String, "ls")
    }
}

final class GeminiRenderTests: XCTestCase {
    @MainActor
    func testRenderRows() throws {
        keepLanguage(self)
        L10n.shared.language = .cs
        var working = Session(id: "g1", agent: .gemini, cwd: "/Users/me/web")
        working.state = .tool(ToolActivity(name: "run_command", input: ["command": "npm test"]))
        var asking = Session(id: "g2", agent: .gemini, cwd: "/Users/me/app")
        asking.state = .waiting(message: "Mám použít SQLite?")
        var done = Session(id: "c1", agent: .claude, cwd: "/Users/me/zarez")
        done.state = .done
        done.lastSummary = "Hotovo, testy prošly."
        let view = VStack(spacing: 4) {
            AgentRow(session: working, onReply: {}, onChanges: {})
            AgentRow(session: asking, onReply: {}, onChanges: {})
            AgentRow(session: done, onReply: {}, onChanges: {})
        }
        .padding(12).frame(width: 640).background(Color.black)
        .environment(\.colorScheme, .dark).environmentObject(L10n.shared)
        let r = ImageRenderer(content: view)
        r.scale = 2
        let cg = try XCTUnwrap(r.cgImage)
        try XCTUnwrap(NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:]))
            .write(to: RenderTests.out.appendingPathComponent("gemini-rows-cs.png"))
    }
}

/// Obsah záložky Agenti s otázkou – pro obrázek na web (měřítko jako snímek 05-agenti: 2,2309 px na bod).
final class WebShotTests: XCTestCase {
    @MainActor
    func testQuestionTabContent() throws {
        keepLanguage(self)
        for lang in [AppLanguage.cs, .en] {
            L10n.shared.language = lang
            let cs = lang == .cs
            let q = PendingInteraction(sessionID: "s1", agent: .claude, kind: .questions(AgentQuestion.parse([
                "questions": [["question": cs ? "Kam mám uložit nastavení vzhledu?" : "Where should I store the appearance setting?",
                               "header": cs ? "Úložiště" : "Storage", "multiSelect": false, "options": [
                    ["label": "UserDefaults", "description": cs ? "Nejjednodušší, přežije restart aplikace" : "Simplest, survives an app restart"],
                    ["label": cs ? "Soubor v Application Support" : "A file in Application Support",
                     "description": cs ? "Dá se zálohovat a přenést" : "Easy to back up and move"],
                    ["label": "iCloud", "description": cs ? "Stejné nastavení na všech Macích" : "Same setting on every Mac"]]]],
            ])), deadline: Date().addingTimeInterval(272))
            guard case .questions(let qs) = q.kind else { return XCTFail() }
            var gemini = Session(id: "g1", agent: .gemini, cwd: "/Users/me/web")
            gemini.state = .tool(ToolActivity(name: "run_command", input: ["command": "npm test"]))
            var claude = Session(id: "s1", agent: .claude, cwd: "/Users/me/moje-appka")
            claude.state = .waiting(message: qs[0].text)
            let view = VStack(alignment: .leading, spacing: 8) {
                QuestionCard(item: q, questions: qs, project: "moje-appka")
                VStack(spacing: 4) {
                    AgentRow(session: claude, onReply: {}, onChanges: {})
                    AgentRow(session: gemini, onReply: {}, onChanges: {})
                }
            }
            .frame(width: 648, alignment: .topLeading)
            .background(Color.black)
            .environment(\.colorScheme, .dark)
            .environmentObject(L10n.shared).environmentObject(InteractionCenter())
            let r = ImageRenderer(content: view)
            r.scale = 2.2309
            let cg = try XCTUnwrap(r.cgImage)
            print("tab content \(lang.rawValue): \(cg.width)x\(cg.height)")
            try XCTUnwrap(NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:]))
                .write(to: RenderTests.out.appendingPathComponent("web-q-\(lang.rawValue).png"))
        }
    }
}

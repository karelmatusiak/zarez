import SwiftUI
import AppKit

// Karty ve výřezu: otázka agenta, plán ke schválení, změny souborů a týdenní souhrn.

// MARK: - Společné

/// Zbývající čas, než otázku nebo plán převezme terminál.
struct InteractionCountdown: View {
    let deadline: Date
    @EnvironmentObject var l: L10n

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { ctx in
            let left = max(0, Int(deadline.timeIntervalSince(ctx.date).rounded()))
            Text(String(format: "%d:%02d", left / 60, left % 60))
                .font(.system(size: 10.5, weight: .medium, design: .rounded).monospacedDigit())
                .foregroundStyle(.gray)
                .help(l.t("agents.countdown"))
        }
    }
}

/// „V terminálu“ – odpovědět v terminálu místo ve výřezu.
struct TerminalButton: View {
    let action: () -> Void
    @EnvironmentObject var l: L10n

    var body: some View {
        Button(action: action) {
            HStack(spacing: 3) {
                Image(systemName: "terminal")
                Text(l.t("agents.inTerminal"))
            }
            .font(.system(size: 10.5, weight: .medium))
        }
        .buttonStyle(.plain).foregroundStyle(.white.opacity(0.6))
        .help(l.t("agents.inTerminal.help"))
    }
}

/// Textové pole pro vlastní odpověď nebo připomínku – výřez se kvůli němu na chvíli stane klíčovým oknem.
private struct NotchTextField: View {
    let placeholder: String
    @Binding var text: String
    var onSubmit: () -> Void
    @FocusState private var focused: Bool

    var body: some View {
        TextField(placeholder, text: $text, axis: .vertical)
            .textFieldStyle(.plain)
            .font(.system(size: 12))
            .lineLimit(1...3)
            .focused($focused)
            .onSubmit(onSubmit)
            .padding(.horizontal, 10).padding(.vertical, 6)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(.white.opacity(0.08)))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(.white.opacity(focused ? 0.2 : 0.06)))
            .onAppear {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                    AppDelegate.shared?.makeNotchKey()
                    focused = true
                }
            }
    }
}

// MARK: - Otázka

/// AskUserQuestion: možnosti jako tlačítka, u více otázek postupně, s vlastní odpovědí.
struct QuestionCard: View {
    let item: PendingInteraction
    let questions: [AgentQuestion]
    let project: String
    /// Odpověď odešla – relace už nečeká (true = pokračuje).
    var onAnswered: (Bool) -> Void = { _ in }
    @EnvironmentObject var interactions: InteractionCenter
    @EnvironmentObject var l: L10n
    @State private var index = 0
    @State private var picks: [[String]] = []
    @State private var typing = false
    @State private var other = ""

    private var question: AgentQuestion { questions[min(index, questions.count - 1)] }
    private var current: [String] { index < picks.count ? picks[index] : [] }
    private var isLast: Bool { index >= questions.count - 1 }

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            header
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                if !question.header.isEmpty {
                    Text(question.header.uppercased())
                        .font(.system(size: 9, weight: .bold)).foregroundStyle(Theme.amber)
                        .padding(.horizontal, 5).padding(.vertical, 2)
                        .background(Capsule().fill(Theme.amber.opacity(0.16)))
                }
                Text(question.text).font(.system(size: 12.5, weight: .medium)).lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                    .help(question.text)
            }
            // Při psaní vlastní odpovědi místo možností pole – karta se tak vejde do výřezu.
            if !typing { options }
            if typing {
                NotchTextField(placeholder: l.t("agents.question.otherPlaceholder"), text: $other) { submitOther() }
            }
            footer
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 12).fill(Theme.amber.opacity(0.10)))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Theme.amber.opacity(0.45)))
        .onAppear { if picks.count != questions.count { picks = Array(repeating: [], count: questions.count) } }
        .onChange(of: item.id) { _, _ in
            index = 0; typing = false; other = ""
            picks = Array(repeating: [], count: questions.count)
        }
    }

    private var header: some View {
        HStack(spacing: 6) {
            Image(systemName: "questionmark.bubble.fill").foregroundStyle(Theme.amber)
            Text(l.t("agents.question.title", item.agent.name, project))
                .font(.system(size: 12, weight: .semibold)).lineLimit(1)
            if questions.count > 1 {
                Text("\(index + 1)/\(questions.count)").font(.system(size: 10.5, weight: .semibold)).foregroundStyle(.gray)
            }
            Spacer()
            InteractionCountdown(deadline: item.deadline)
            TerminalButton { interactions.release(item.id) }
        }
    }

    private var options: some View {
        // Grid (ne LazyVGrid): dlaždice v jednom řádku mají stejnou výšku, i když má popis jen jedna.
        let all = question.options
        return Grid(horizontalSpacing: 6, verticalSpacing: 6) {
            ForEach(Array(stride(from: 0, to: all.count, by: 2)), id: \.self) { i in
                GridRow {
                    optionButton(all[i])
                    if i + 1 < all.count { optionButton(all[i + 1]) } else { Color.clear.frame(height: 1) }
                }
            }
        }
    }

    private func optionButton(_ option: AgentQuestion.Option) -> some View {
        QuestionOptionButton(option: option, selected: current.contains(option.label),
                             multi: question.multiSelect) { choose(option.label) }
    }

    private var footer: some View {
        HStack(spacing: 8) {
            Button(l.t(typing ? "agents.question.options" : "agents.question.other")) {
                withAnimation(.snappy) { typing.toggle() }
            }
            .buttonStyle(NotchButton(color: .white))
            Spacer()
            if index > 0 {
                Button(l.t("agents.question.back")) { withAnimation(.snappy) { index -= 1; typing = false } }
                    .buttonStyle(NotchButton(color: .white))
            }
            if typing {
                Button(l.t(isLast ? "agents.question.send" : "agents.question.next")) { submitOther() }
                    .buttonStyle(NotchButton(color: Theme.success, prominent: true))
                    .disabled(other.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            } else if question.multiSelect {
                Button(l.t(isLast ? "agents.question.send" : "agents.question.next")) { advance() }
                    .buttonStyle(NotchButton(color: Theme.success, prominent: true))
                    .disabled(current.isEmpty)
            }
        }
    }

    private func choose(_ label: String) {
        guard index < picks.count else { return }
        if question.multiSelect {
            if let i = picks[index].firstIndex(of: label) { picks[index].remove(at: i) } else { picks[index].append(label) }
        } else {
            picks[index] = [label]
            advance()
        }
    }

    private func submitOther() {
        let text = other.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, index < picks.count else { return }
        picks[index] = [text]
        other = ""
        typing = false
        advance()
    }

    private func advance() {
        guard index < picks.count, !picks[index].isEmpty else { return }
        if isLast {
            if interactions.answer(item.id, picks: picks) { onAnswered(true) }
        } else {
            withAnimation(.snappy) { index += 1 }
        }
    }
}

private struct QuestionOptionButton: View {
    let option: AgentQuestion.Option
    let selected: Bool
    let multi: Bool
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            HStack(alignment: .top, spacing: 6) {
                if multi {
                    Image(systemName: selected ? "checkmark.square.fill" : "square")
                        .font(.system(size: 11)).foregroundStyle(selected ? Theme.amber : .gray)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(option.label).font(.system(size: 12, weight: .semibold)).lineLimit(2)
                    if !option.detail.isEmpty {
                        Text(option.detail).font(.system(size: 10.5)).foregroundStyle(.gray).lineLimit(1)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 8).padding(.vertical, 6)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(RoundedRectangle(cornerRadius: 8)
                .fill(selected ? Theme.amber.opacity(0.22) : Color.white.opacity(hover ? 0.11 : 0.06)))
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(selected ? Theme.amber.opacity(0.7) : .clear))
            .contentShape(RoundedRectangle(cornerRadius: 8))
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
        .help(option.detail.isEmpty ? option.label : "\(option.label) – \(option.detail)")
    }
}

// MARK: - Plán

/// ExitPlanMode: plán k přečtení, Schválit, nebo Upravit plán (připomínka se pošle Claudovi).
struct PlanCard: View {
    let item: PendingInteraction
    let plan: String
    let project: String
    /// Odpověď odešla – true = schváleno, false = vráceno s připomínkou.
    var onAnswered: (Bool) -> Void = { _ in }
    @EnvironmentObject var interactions: InteractionCenter
    @EnvironmentObject var l: L10n
    @State private var revising = false
    @State private var feedback = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 6) {
                Image(systemName: "list.bullet.clipboard.fill").foregroundStyle(Theme.violet)
                Text(l.t("agents.plan.title", item.agent.name, project))
                    .font(.system(size: 12, weight: .semibold)).lineLimit(1)
                Spacer()
                InteractionCountdown(deadline: item.deadline)
                TerminalButton { interactions.release(item.id) }
            }
            ScrollView {
                PlanText(markdown: plan).frame(maxWidth: .infinity, alignment: .leading)
            }
            .scrollIndicators(.automatic)
            .frame(minHeight: revising ? 44 : 84, maxHeight: revising ? 64 : 118)
            .padding(8)
            .background(RoundedRectangle(cornerRadius: 8).fill(Color.white.opacity(0.05)))
            if revising {
                NotchTextField(placeholder: l.t("agents.plan.revisePlaceholder"), text: $feedback) { sendRevision() }
            }
            HStack(spacing: 8) {
                Button(l.t(revising ? "agents.question.back" : "agents.plan.revise")) {
                    withAnimation(.snappy) { revising.toggle() }
                }
                .buttonStyle(NotchButton(color: .white))
                Spacer()
                if revising {
                    Button(l.t("agents.plan.send")) { sendRevision() }
                        .buttonStyle(NotchButton(color: Theme.violet, prominent: true))
                        .disabled(feedback.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                } else {
                    Button(l.t("agents.plan.approve")) {
                        if interactions.approvePlan(item.id) { onAnswered(true) }
                    }
                    .buttonStyle(NotchButton(color: Theme.success, prominent: true))
                }
            }
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 12).fill(Theme.violet.opacity(0.10)))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Theme.violet.opacity(0.45)))
        .onChange(of: item.id) { _, _ in revising = false; feedback = "" }
    }

    private func sendRevision() {
        guard !feedback.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        if interactions.revisePlan(item.id, feedback: feedback) { onAnswered(false) }
    }
}

/// Markdown plánu po řádcích: nadpisy, odrážky, číslované body a bloky kódu (bez obrázků a tabulek).
struct PlanText: View {
    let markdown: String

    private enum Block: Hashable {
        case heading(AttributedString, Int), bullet(AttributedString, Int), numbered(String, AttributedString)
        case code(String), text(AttributedString), space
    }

    /// Rozebraný plán se pamatuje – karta se překresluje při každé události agenta.
    @MainActor private static var cache: [String: [Block]] = [:]

    @MainActor private var blocks: [Block] {
        if let cached = Self.cache[markdown] { return cached }
        let parsed = Self.parse(markdown)
        if Self.cache.count > 16 { Self.cache.removeAll() }
        Self.cache[markdown] = parsed
        return parsed
    }

    private static func parse(_ markdown: String) -> [Block] {
        var out: [Block] = []
        var inCode = false
        for raw in markdown.components(separatedBy: "\n") {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("```") { inCode.toggle(); continue }
            if inCode { out.append(.code(raw)); continue }
            if line.isEmpty {
                if out.last != .space, !out.isEmpty { out.append(.space) }
                continue
            }
            let indent = raw.prefix { $0 == " " }.count / 2
            if let hashes = line.firstIndex(where: { $0 != "#" }), line.hasPrefix("#") {
                let level = line.distance(from: line.startIndex, to: hashes)
                out.append(.heading(inline(line[hashes...].trimmingCharacters(in: .whitespaces)), level))
            } else if line.hasPrefix("- ") || line.hasPrefix("* ") || line.hasPrefix("+ ") {
                out.append(.bullet(inline(String(line.dropFirst(2))), indent))
            } else if let dot = line.firstIndex(of: "."), line[..<dot].allSatisfy(\.isNumber), !line[..<dot].isEmpty,
                      line[line.index(after: dot)...].hasPrefix(" ") {
                out.append(.numbered(String(line[..<dot]),
                                     inline(line[line.index(after: dot)...].trimmingCharacters(in: .whitespaces))))
            } else {
                out.append(.text(inline(line)))
            }
        }
        if out.last == .space { out.removeLast() }
        return out
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { _, block in
                switch block {
                case .heading(let text, let level):
                    Text(text).font(.system(size: level <= 1 ? 13 : 12, weight: .bold))
                        .padding(.top, 2)
                case .bullet(let text, let indent):
                    HStack(alignment: .firstTextBaseline, spacing: 5) {
                        Text("•").foregroundStyle(Theme.violet)
                        Text(text)
                    }
                    .padding(.leading, CGFloat(indent) * 12)
                case .numbered(let n, let text):
                    HStack(alignment: .firstTextBaseline, spacing: 5) {
                        Text("\(n).").foregroundStyle(Theme.violet).monospacedDigit()
                        Text(text)
                    }
                case .code(let text):
                    Text(text.isEmpty ? " " : text).font(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(.white.opacity(0.75))
                case .text(let text):
                    Text(text)
                case .space:
                    Color.clear.frame(height: 3)
                }
            }
        }
        .font(.system(size: 11.5))
        .foregroundStyle(.white.opacity(0.88))
        .textSelection(.enabled)
        .fixedSize(horizontal: false, vertical: true)
    }

    static func inline(_ text: String) -> AttributedString {
        (try? AttributedString(markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
            ?? AttributedString(text)
    }
}

// MARK: - Změny souborů

/// „3 soubory · +42 −7“ v řádku relace – klepnutím otevře rozdíl.
struct ChangesBadge: View {
    let session: Session
    var onOpen: () -> Void
    @EnvironmentObject var l: L10n

    var body: some View {
        Button(action: onOpen) {
            HStack(spacing: 5) {
                Image(systemName: "doc.text.magnifyingglass").font(.system(size: 9.5))
                Text(RecapText.files(session.changes.count))
                Text("+\(session.linesAdded)").foregroundStyle(Theme.success)
                Text("−\(session.linesRemoved)").foregroundStyle(Theme.danger)
            }
            .font(.system(size: 10.5, weight: .medium).monospacedDigit())
            .foregroundStyle(.white.opacity(0.75))
            .padding(.horizontal, 6).padding(.vertical, 2)
            .background(Capsule().fill(Color.white.opacity(0.07)))
        }
        .buttonStyle(.plain)
        .help(l.t("diff.open"))
    }
}

/// Změny relace ve výřezu: vlevo soubory, vpravo rozdíl vybraného souboru.
struct ChangesView: View {
    let session: Session
    var onClose: () -> Void
    @EnvironmentObject var l: L10n
    @State private var selected: String?

    var body: some View {
        let file = session.changes.first { $0.path == selected } ?? session.changes.first
        VStack(spacing: 6) {
            HStack(spacing: 7) {
                Button(action: onClose) { Image(systemName: "chevron.left") }
                    .buttonStyle(.plain).foregroundStyle(.gray).help(l.t("chat.back"))
                Text(l.t("diff.title", session.projectName)).font(.system(size: 12, weight: .semibold)).lineLimit(1)
                Text(session.agent.name).font(.system(size: 9.5, weight: .medium))
                    .padding(.horizontal, 5).padding(.vertical, 1)
                    .background(Capsule().fill(session.agent.color.opacity(0.22)))
                    .foregroundStyle(session.agent.color)
                Spacer()
                Text("+\(session.linesAdded)").foregroundStyle(Theme.success)
                Text("−\(session.linesRemoved)").foregroundStyle(Theme.danger)
            }
            .font(.system(size: 11, weight: .semibold).monospacedDigit())
            HStack(alignment: .top, spacing: 8) {
                ScrollView {
                    VStack(spacing: 2) {
                        ForEach(session.changes) { change in
                            ChangeRow(change: change, selected: change.path == file?.path) { selected = change.path }
                        }
                    }
                }
                .frame(width: 190)
                if let file {
                    DiffLinesView(change: file)
                } else {
                    Text(l.t("diff.empty")).font(.callout).foregroundStyle(.gray).frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        }
        .onExitCommand(perform: onClose)
    }
}

struct ChangeRow: View {
    let change: FileChange
    let selected: Bool
    let action: () -> Void
    @EnvironmentObject var l: L10n

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: change.created ? "doc.badge.plus" : change.deleted ? "doc.badge.minus" : "doc.text")
                    .font(.system(size: 10)).foregroundStyle(.gray)
                Text(change.name).font(.system(size: 11, weight: selected ? .semibold : .regular)).lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 2)
                Text("+\(change.added)").foregroundStyle(Theme.success)
                Text("−\(change.removed)").foregroundStyle(Theme.danger)
            }
            .font(.system(size: 10, weight: .medium).monospacedDigit())
            .padding(.horizontal, 6).padding(.vertical, 4)
            .background(RoundedRectangle(cornerRadius: 6).fill(selected ? Color.white.opacity(0.12) : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(change.path)
    }
}

private struct DiffLinesView: View {
    let change: FileChange
    @EnvironmentObject var l: L10n

    var body: some View {
        GeometryReader { geo in
            ScrollView([.vertical, .horizontal]) {
                lines(width: rowWidth(viewport: geo.size.width))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.white.opacity(0.04)))
    }

    /// Všechny řádky stejně široké (nejdelší řádek, aspoň šířka okna), ať podbarvení sahá přes celou šířku.
    private func rowWidth(viewport: CGFloat) -> CGFloat {
        max(viewport - 12, CGFloat(change.widest) * 6.35 + 22)
    }

    private func lines(width: CGFloat) -> some View {
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(Array(change.lines.enumerated()), id: \.offset) { _, line in
                    DiffLineRow(line: line, width: width)
                }
                if change.truncated {
                    Text(l.t("diff.truncated")).font(.system(size: 10)).foregroundStyle(.gray).padding(.top, 4)
                }
                if change.lines.isEmpty {
                    Text(l.t(change.deleted ? "diff.deleted" : "diff.noLines")).font(.system(size: 10.5)).foregroundStyle(.gray)
                }
            }
            .padding(6)
    }
}

struct DiffLineRow: View {
    let line: DiffLine
    var width: CGFloat = 0

    /// Prázdný řádek jako mezera, ať má výšku (tabulátory už nahradil FileChange).
    static func display(_ text: String) -> String {
        text.isEmpty ? " " : text
    }

    var body: some View {
        switch line.kind {
        case .gap:
            Text("⋯").font(.system(size: 10)).foregroundStyle(.gray).frame(height: 14)
        default:
            HStack(spacing: 0) {
                Text(sign).foregroundStyle(color).frame(width: 12, alignment: .leading)
                Text(Self.display(line.text)).foregroundStyle(.white.opacity(line.kind == .context ? 0.55 : 0.9))
                    .fixedSize()
            }
            .font(.system(size: 10.5, design: .monospaced))
            .padding(.horizontal, 3)
            .frame(minWidth: width, alignment: .leading)
            .background(background)
        }
    }

    private var sign: String { line.kind == .added ? "+" : line.kind == .removed ? "−" : " " }
    private var color: Color { line.kind == .added ? Theme.success : line.kind == .removed ? Theme.danger : .gray }
    private var background: Color {
        line.kind == .added ? Theme.success.opacity(0.13) : line.kind == .removed ? Theme.danger.opacity(0.13) : .clear
    }
}

// MARK: - Týdenní souhrn

/// Texty souhrnu (čeština s třemi tvary množného čísla).
enum RecapText {
    static func files(_ n: Int) -> String {
        L10n.shared.isCzech ? "\(n) " + CzechCalendar.plural(n, "soubor", "soubory", "souborů") : (n == 1 ? "1 file" : "\(n) files")
    }

    static func turns(_ n: Int) -> String {
        L10n.shared.isCzech ? "\(number(n)) " + CzechCalendar.plural(n, "úkol", "úkoly", "úkolů") : (n == 1 ? "1 task" : "\(number(n)) tasks")
    }

    static func sessions(_ n: Int) -> String {
        L10n.shared.isCzech ? "\(n) " + CzechCalendar.plural(n, "relace", "relace", "relací") : (n == 1 ? "1 session" : "\(n) sessions")
    }

    static func commands(_ n: Int) -> String {
        L10n.shared.isCzech ? "\(number(n)) " + CzechCalendar.plural(n, "příkaz", "příkazy", "příkazů") : (n == 1 ? "1 command" : "\(number(n)) commands")
    }

    // Formátovače jsou drahé na vytvoření – jeden na jazyk.
    nonisolated(unsafe) private static var numbers: [String: NumberFormatter] = [:]
    nonisolated(unsafe) private static var weekdays: [String: DateFormatter] = [:]
    nonisolated(unsafe) private static var ranges: [String: DateIntervalFormatter] = [:]

    static func number(_ n: Int) -> String {
        let locale = L10n.shared.locale
        let f = numbers[locale.identifier] ?? {
            let f = NumberFormatter()
            f.numberStyle = .decimal
            f.locale = locale
            numbers[locale.identifier] = f
            return f
        }()
        return f.string(from: NSNumber(value: n)) ?? "\(n)"
    }

    static func duration(_ seconds: TimeInterval) -> String {
        let minutes = Int((seconds / 60).rounded())
        if minutes < 1 { return L10n.shared.isCzech ? "< 1 min" : "< 1 min" }
        if minutes < 60 { return "\(minutes) min" }
        let h = minutes / 60, m = minutes % 60
        return m == 0 ? "\(h) h" : "\(h) h \(m) min"
    }

    static func weekday(_ date: Date) -> String {
        let locale = L10n.shared.locale
        let f = weekdays[locale.identifier] ?? {
            let f = DateFormatter()
            f.locale = locale
            f.setLocalizedDateFormatFromTemplate("EEEE")
            weekdays[locale.identifier] = f
            return f
        }()
        return f.string(from: date)
    }

    static func range(_ week: WeekSummary) -> String {
        let locale = L10n.shared.locale
        let f = ranges[locale.identifier] ?? {
            let f = DateIntervalFormatter()
            f.locale = locale
            f.dateTemplate = "dMMM"
            ranges[locale.identifier] = f
            return f
        }()
        return f.string(from: week.start, to: week.end.addingTimeInterval(-1))
    }

    /// Jednořádková hláška do výřezu (pondělní ohlášení).
    static func toast(_ week: WeekSummary) -> String {
        L10n.shared.t("recap.toast", duration(week.seconds), turns(week.turns), number(week.added), number(week.removed))
    }
}

/// Karta minulého týdne nahoře v záložce Agenti (dokud ji nezavřeš).
struct RecapCard: View {
    let week: WeekSummary
    /// Nad seznamem relací: bez řádku „nejvíc práce“, ať relace nezmizí pod okrajem.
    var compact = false
    @EnvironmentObject var recap: RecapStore
    @EnvironmentObject var l: L10n

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: "calendar").foregroundStyle(Theme.success)
                Text(l.t("recap.lastWeek")).font(.system(size: 12, weight: .semibold))
                Text(RecapText.range(week)).font(.system(size: 10.5)).foregroundStyle(.gray)
                Spacer()
                Button(l.t("recap.more")) { AppDelegate.shared.openSettings(page: .zarek, scrollTo: "recap") }
                    .buttonStyle(.plain).font(.system(size: 10.5, weight: .medium)).foregroundStyle(.white.opacity(0.7))
                Button { withAnimation(.snappy) { recap.dismissCard() } } label: {
                    Image(systemName: "xmark").frame(width: 18, height: 18).contentShape(Rectangle())
                }
                .buttonStyle(.plain).foregroundStyle(.gray).help(l.t("recap.dismiss")).accessibilityLabel(l.t("recap.dismiss"))
            }
            HStack(spacing: 12) {
                RecapStat(value: RecapText.duration(week.seconds), label: l.t("recap.agentTime"))
                RecapStat(value: RecapText.number(week.turns), label: l.t("recap.tasksLabel"))
                RecapStat(value: "+\(RecapText.number(week.added)) −\(RecapText.number(week.removed))", label: l.t("recap.lines"),
                          styled: Text("+\(RecapText.number(week.added))").foregroundColor(Theme.success)
                              + Text(" −\(RecapText.number(week.removed))").foregroundColor(Theme.danger))
                RecapStat(value: RecapText.number(week.allowed), label: l.t("recap.allowedLabel"))
            }
            if !compact, let project = week.topProject {
                Text(l.t("recap.topLine", project, RecapText.weekday(week.busiestDay ?? week.start)))
                    .font(.system(size: 10.5)).foregroundStyle(.gray).lineLimit(1)
            }
        }
        .padding(compact ? 8 : 10)
        .background(RoundedRectangle(cornerRadius: 12).fill(Theme.success.opacity(0.08)))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Theme.success.opacity(0.3)))
    }
}

struct RecapStat: View {
    let value: String
    let label: String
    var big = false
    /// Obarvená podoba hodnoty (přidané zeleně, smazané červeně); `value` zůstává pro VoiceOver.
    var styled: Text? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            (styled ?? Text(value)).font(.system(size: big ? 22 : 13, weight: .bold, design: .rounded).monospacedDigit())
                .lineLimit(1).minimumScaleFactor(0.6)
            Text(label).font(.system(size: big ? 12 : 9.5, weight: .medium)).foregroundStyle(.gray).lineLimit(1)
        }
    }
}

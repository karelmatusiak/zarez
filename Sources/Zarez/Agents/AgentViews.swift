import SwiftUI
import AppKit

// MARK: - Zavřený výřez

/// Vlevo: jiskra v barvě agenta (pulzuje, když pracuje), ruka při čekání, fajfka po dokončení.
struct AgentLeading: View {
    @EnvironmentObject var agents: SessionStore
    @EnvironmentObject var approvals: ApprovalCenter
    @EnvironmentObject var interactions: InteractionCenter

    var body: some View {
        let s = agents.primary
        Group {
            if let item = interactions.pending.first {
                Image(systemName: item.isPlan ? "list.bullet.clipboard.fill" : "questionmark.bubble.fill")
                    .foregroundStyle(item.isPlan ? Theme.violet : Theme.amber)
                    .repeatingBounce()
            } else if !approvals.pending.isEmpty || { if case .waiting = s?.state { return true }; return false }() {
                Image(systemName: "hand.raised.fill").foregroundStyle(Theme.amber)
                    .repeatingBounce()
            } else if let s, s.state.isActive {
                Image(systemName: "sparkle").foregroundStyle(s.agent.color)
                    .symbolEffect(.pulse, options: .repeating)
            } else {
                Image(systemName: "checkmark.circle.fill").foregroundStyle(Theme.success)
            }
        }
        .font(.system(size: 12, weight: .semibold))
    }
}

/// Vpravo: ikona nástroje, „!“ při čekání, zelená tečka u nepřečteného dokončení.
struct AgentTrailing: View {
    @EnvironmentObject var agents: SessionStore
    @EnvironmentObject var approvals: ApprovalCenter
    @EnvironmentObject var interactions: InteractionCenter

    var body: some View {
        let s = agents.primary
        HStack(spacing: 4) {
            if !approvals.pending.isEmpty || !interactions.pending.isEmpty
                || { if case .waiting = s?.state { return true }; return false }() {
                Text("!").font(.system(size: 13, weight: .heavy, design: .rounded)).foregroundStyle(Theme.amber)
            } else if let s, case .tool(let t) = s.state {
                Image(systemName: t.symbol).foregroundStyle(s.agent.color)
            } else if let s, s.state.isActive {
                Image(systemName: s.state == .compacting ? "arrow.down.right.and.arrow.up.left" : "ellipsis")
                    .foregroundStyle(s.agent.color)
            } else {
                Circle().fill(Theme.success).frame(width: 7, height: 7)
            }
            if agents.sessions.count > 1 {
                Text("\(agents.sessions.count)").font(.system(size: 9, weight: .bold, design: .rounded)).foregroundStyle(.gray)
            }
        }
        .font(.system(size: 11, weight: .semibold))
    }
}

// MARK: - Záložka Agenti

struct AgentsView: View {
    @EnvironmentObject var agents: SessionStore
    @EnvironmentObject var approvals: ApprovalCenter
    @EnvironmentObject var interactions: InteractionCenter
    @EnvironmentObject var recap: RecapStore
    @EnvironmentObject var github: GitHubService
    @EnvironmentObject var l: L10n
    @AppStorage("agentsEnabled") private var enabled = false
    @AppStorage("githubEnabled") private var githubOn = false
    @AppStorage("cloudflareEnabled") private var cloudflareOn = false
    @EnvironmentObject var cloudflare: CloudflareService

    var body: some View {
        let busy = !approvals.pending.isEmpty || !interactions.pending.isEmpty
        if let id = agents.chatID, let s = agents.sessions[id], !busy {
            ChatView(session: s) { withAnimation(.snappy) { agents.chatID = nil } }
                .transition(.move(edge: .trailing).combined(with: .opacity))
        } else if let id = agents.diffID, let s = agents.sessions[id], !s.changes.isEmpty, !busy {
            ChangesView(session: s) { withAnimation(.snappy) { agents.diffID = nil } }
                .transition(.move(edge: .trailing).combined(with: .opacity))
        } else {
            list
        }
    }

    @ViewBuilder private func interactionCard(_ item: PendingInteraction) -> some View {
        let project = agents.sessions[item.sessionID]?.projectName ?? item.agent.name
        switch item.kind {
        case .questions(let questions):
            QuestionCard(item: item, questions: questions, project: project) { _ in
                agents.resume(item.sessionID, allowed: true, tool: ToolActivity(name: "AskUserQuestion", detail: nil))
            }
            .id(item.id)
        case .plan(let plan):
            PlanCard(item: item, plan: plan, project: project) { approved in
                agents.resume(item.sessionID, allowed: approved, tool: ToolActivity(name: "ExitPlanMode", detail: nil))
            }
            .id(item.id)
        }
    }

    private var list: some View {
        VStack(alignment: .leading, spacing: 8) {
            // Otázka nebo plán má přednost: na rozdíl od schválení u Claude Code terminál mezitím stojí.
            // Karta, na kterou agent čeká, má přednost před seznamem relací (ten se posouvá).
            if let item = interactions.pending.first {
                interactionCard(item).layoutPriority(1)
            } else if let approval = approvals.pending.first {
                ApprovalCard(approval: approval, session: agents.sessions[approval.sessionID]).layoutPriority(1)
            }
            let week = enabled && interactions.pending.isEmpty && approvals.pending.isEmpty ? recap.cardWeek() : nil
            let showGitHub = githubOn && (!github.mine.isEmpty || !github.reviews.isEmpty)
            let showCloudflare = cloudflareOn && !cloudflare.latest.isEmpty
            if agents.sessions.isEmpty && !showGitHub && !showCloudflare {
                if let week { RecapCard(week: week) }
                Spacer()
                VStack(spacing: 8) {
                    Image(systemName: "sparkles").font(.system(size: 24)).foregroundStyle(.gray)
                    Text(l.t(enabled ? "agents.empty" : "agents.off")).font(.callout).foregroundStyle(.gray)
                        .multilineTextAlignment(.center)
                    if !enabled {
                        Button(l.t("agents.enable")) { AppDelegate.shared.openSettings(page: .limits, scrollTo: "agents") }
                            .controlSize(.small)
                    }
                }
                .frame(maxWidth: .infinity)
                Spacer()
            } else {
                ScrollView {
                    VStack(spacing: 4) {
                        // Týdenní souhrn se posouvá se seznamem – běžící relace nesmí schovat pod okraj.
                        if let week { RecapCard(week: week, compact: true).padding(.bottom, 4) }
                        ForEach(agents.ordered) { s in
                            AgentRow(session: s,
                                     onReply: { withAnimation(.snappy) { agents.chatID = s.id } },
                                     onChanges: { withAnimation(.snappy) { agents.diffID = s.id } })
                        }
                        if showGitHub { GitHubSection().padding(.top, agents.sessions.isEmpty ? 0 : 6) }
                        if showCloudflare {
                            CloudflareSection().padding(.top, agents.sessions.isEmpty && !showGitHub ? 0 : 6)
                        }
                    }
                }
            }
        }
        .onAppear { DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { agents.markAllSeen() } }
    }
}

/// Tvoje otevřené pull requesty (s výsledkem CI) a ty, které čekají na tvou kontrolu. Klik otevře PR v prohlížeči.
struct GitHubSection: View {
    @EnvironmentObject var github: GitHubService
    @EnvironmentObject var l: L10n

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 5) {
                Image(systemName: "arrow.triangle.branch").font(.system(size: 9.5, weight: .semibold))
                Text("GitHub").font(.system(size: 10, weight: .semibold))
                if github.reviewCount > 0 {
                    Text(l.t("github.toReview", github.reviewCount)).font(.system(size: 9.5, weight: .medium))
                        .padding(.horizontal, 5).padding(.vertical, 1)
                        .background(Capsule().fill(Theme.violet.opacity(0.25))).foregroundStyle(Theme.violet)
                }
            }
            .foregroundStyle(.gray).padding(.horizontal, 8).padding(.bottom, 1)
            ForEach(github.reviews.prefix(3)) { pr in
                GitHubRow(pr: pr, review: true)
            }
            ForEach(github.mine.prefix(github.reviews.isEmpty ? 5 : 3)) { pr in
                GitHubRow(pr: pr, review: false)
            }
        }
    }
}

struct GitHubRow: View {
    let pr: GitHubService.PullRequest
    let review: Bool
    @EnvironmentObject var github: GitHubService
    @EnvironmentObject var l: L10n
    @State private var hover = false

    private var restarting: Bool { github.rerunning.contains(pr.id) || github.isRestarting(pr) }

    private var icon: (String, Color) {
        if review { return ("eye.fill", Theme.violet) }
        if restarting { return ("arrow.clockwise.circle.fill", Theme.amber) }
        switch pr.checks {
        case .success: return ("checkmark.circle.fill", Theme.success)
        case .failure: return ("xmark.circle.fill", Theme.danger)
        case .pending: return ("clock.fill", Theme.amber)
        case nil: return ("circle.dashed", .gray)
        }
    }

    private var detail: String {
        if review { return pr.author.map { "@\($0)" } ?? l.t("github.review.short") }
        if restarting { return l.t("github.ci.restarting") }
        switch pr.checks {
        case .success: return l.t("github.ci.success")
        case .failure: return l.t("github.ci.failure")
        case .pending: return l.t("github.ci.pending")
        case nil: return pr.isDraft ? l.t("github.draft") : l.t("github.ci.none")
        }
    }

    var body: some View {
        HStack(spacing: 7) {
            Image(systemName: icon.0).font(.system(size: 10.5)).foregroundStyle(icon.1).frame(width: 12)
            Text(pr.shortName).font(.system(size: 11, weight: .semibold)).lineLimit(1).layoutPriority(1)
            Text(pr.title).font(.system(size: 10.5)).foregroundStyle(.white.opacity(0.75)).lineLimit(1)
            Spacer(minLength: 4)
            Text(detail).font(.system(size: 10)).foregroundStyle(.gray).lineLimit(1)
            // Neúspěšné CI tvého PR jde jedním klikem spustit znovu.
            if !review, pr.checks == .failure, !restarting {
                Button { github.rerunFailed(pr) } label: {
                    Image(systemName: "arrow.clockwise").font(.system(size: 9, weight: .bold))
                        .foregroundStyle(Theme.danger)
                        .frame(width: 20, height: 15)
                        .background(Capsule().fill(Theme.danger.opacity(0.16)))
                        .overlay(Capsule().stroke(Theme.danger.opacity(0.45)))
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .help(l.t("github.rerun"))
            }
        }
        .padding(.horizontal, 8).padding(.vertical, 3.5)
        .background(RoundedRectangle(cornerRadius: 8).fill(hover ? Color.white.opacity(0.08) : .clear))
        .contentShape(Rectangle())
        .onHover { hover = $0 }
        .onTapGesture { NSWorkspace.shared.open(pr.url) }
        .help(pr.title)
    }
}

/// Vysoké jen tak, jak je potřeba, nejvýš `limit` – delší obsah se uvnitř posouvá.
/// (`frame(maxHeight:)` by krátký příkaz roztáhl na celou výšku, `ViewThatFits` zase neumí obojí najednou.)
struct HugHeight: Layout {
    var limit: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let view = subviews.first else { return .zero }
        let ideal = view.sizeThatFits(ProposedViewSize(width: proposal.width, height: nil))
        return CGSize(width: proposal.width ?? ideal.width, height: min(ideal.height, limit))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(width: bounds.width, height: bounds.height))
    }
}

struct ApprovalCard: View {
    let approval: PendingApproval
    let session: Session?
    @EnvironmentObject var approvals: ApprovalCenter
    @EnvironmentObject var agents: SessionStore
    @EnvironmentObject var l: L10n
    /// Povolit jde až chvíli po zobrazení: karta se může vysunout pod kurzor právě ve chvíli, kdy klikáš jinam.
    @State private var armed = false
    static let armDelay: TimeInterval = 0.7

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "hand.raised.fill").foregroundStyle(Theme.amber)
                Text(l.t("agents.asks", approval.agent.name, session?.projectName ?? ""))
                    .font(.system(size: 12, weight: .semibold))
                Spacer()
                TerminalButton { approvals.release(approval.id) }
            }
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: approval.tool.symbol).foregroundStyle(approval.agent.color).frame(width: 16)
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(approval.tool.displayName).font(.system(size: 11, weight: .semibold)).foregroundStyle(.gray)
                        if let detail = approval.tool.detail, detail != approval.exact {
                            Text(detail).font(.system(size: 11)).foregroundStyle(.gray).lineLimit(1)
                        }
                    }
                    if let exact = approval.exact ?? approval.tool.detail {
                        // Celý text, nic se neořezává: co není vidět, nesmí jít schválit naslepo. Delší se posouvá.
                        HugHeight(limit: 76) {
                            ScrollView(.vertical) { exactText(exact) }
                                .scrollIndicators(.visible).scrollBounceBehavior(.basedOnSize)
                        }
                        .padding(6)
                        .background(RoundedRectangle(cornerRadius: 6).fill(Color.white.opacity(0.06)))
                    }
                }
            }
            HStack(spacing: 8) {
                Spacer()
                Button(l.t("agents.deny")) { decide(.deny) }.buttonStyle(NotchButton(color: Theme.danger))
                Group {
                    if approval.canAlwaysAllow {
                        Button(l.t("agents.always")) { decide(.alwaysAllow) }.buttonStyle(NotchButton(color: .white))
                    }
                    // Bez Enteru: karta se může objevit, zatímco ve výřezu píšeš – Enter by schválil nepřečtený příkaz.
                    Button(l.t("agents.allow")) { decide(.allow) }
                        .buttonStyle(NotchButton(color: Theme.success, prominent: true))
                }
                .allowsHitTesting(armed)
                .opacity(armed ? 1 : 0.5)
            }
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 12).fill(Theme.amber.opacity(0.10)))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Theme.amber.opacity(0.45)))
        .task(id: approval.id) {
            armed = false
            try? await Task.sleep(nanoseconds: UInt64(Self.armDelay * 1_000_000_000))
            if !Task.isCancelled { withAnimation(.easeOut(duration: 0.15)) { armed = true } }
        }
    }

    private func exactText(_ text: String) -> some View {
        Text(text).font(.system(size: 12, design: .monospaced)).textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func decide(_ d: ApprovalDecision) {
        agents.resume(approval.sessionID, allowed: d != .deny, tool: approval.tool)
        approvals.decide(approval.id, d)
    }
}

struct AgentRow: View {
    let session: Session
    var onReply: (() -> Void)?
    var onChanges: (() -> Void)?
    @EnvironmentObject var l: L10n
    @State private var hover = false

    var body: some View {
        HStack(spacing: 8) {
            Circle().fill(session.accent).frame(width: 8, height: 8)
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 5) {
                    Text(session.projectName).font(.system(size: 12, weight: .semibold)).lineLimit(1)
                    Text(session.agent.name).font(.system(size: 9.5, weight: .medium))
                        .padding(.horizontal, 5).padding(.vertical, 1)
                        .background(Capsule().fill(session.agent.color.opacity(0.22)))
                        .foregroundStyle(session.agent.color)
                    if session.isUnseen { Circle().fill(Theme.success).frame(width: 6, height: 6) }
                }
                Text([session.statusTitle, session.statusDetail].compactMap { $0 }.joined(separator: " · "))
                    .font(.system(size: 10.5)).foregroundStyle(.gray).lineLimit(1)
                if session.state == .done, let summary = session.lastSummary {
                    Text(summary).font(.system(size: 10.5)).foregroundStyle(.white.opacity(0.8)).lineLimit(2)
                }
                if let onChanges, !session.changes.isEmpty {
                    ChangesBadge(session: session, onOpen: onChanges).padding(.top, 1)
                }
            }
            Spacer(minLength: 6)
            if let c = session.contextPercent { ContextRing(percent: c) }
            if let onReply, session.transcriptPath != nil, session.agent != .cursor {
                Button(action: onReply) {
                    Image(systemName: "bubble.left.and.text.bubble.right.fill").font(.system(size: 11))
                }
                .buttonStyle(NotchButton(color: session.state.isActive ? .white : session.agent.color))
                .padding(.horizontal, 2)
                .help(l.t("chat.reply"))
            }
        }
        .padding(.horizontal, 8).padding(.vertical, 5)
        .background(RoundedRectangle(cornerRadius: 9).fill(hover ? Color.white.opacity(0.08) : .clear))
        .contentShape(Rectangle())
        .onHover { hover = $0 }
        .onTapGesture { AppDelegate.shared.focusAgentSession(session) }
        .help(l.t("agents.focus"))
    }
}

/// Kroužek zaplnění kontextového okna.
struct ContextRing: View {
    let percent: Double
    @EnvironmentObject var l: L10n

    var body: some View {
        let color: Color = percent >= 85 ? Theme.danger : percent >= 60 ? Theme.amber : Theme.success
        ZStack {
            Circle().stroke(Color.white.opacity(0.15), lineWidth: 3)
            Circle().trim(from: 0, to: min(percent, 100) / 100)
                .stroke(color, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                .rotationEffect(.degrees(-90))
            Text("\(Int(percent.rounded()))").font(.system(size: 7.5, weight: .bold, design: .rounded))
        }
        .frame(width: 22, height: 22)
        .help(l.t("agents.context", Int(percent.rounded())))
    }
}

extension View {
    /// Opakované poskakování ikony; na macOS 14 neumí `.bounce` opakovat, tam ikona jen pulzuje.
    @ViewBuilder func repeatingBounce() -> some View {
        if #available(macOS 15, *) {
            symbolEffect(.bounce, options: .repeating.speed(0.6))
        } else {
            symbolEffect(.pulse, options: .repeating)
        }
    }
}

/// Barevné tlačítko, které vypadá stejně i v neaktivním okně výřezu.
struct NotchButton: ButtonStyle {
    var color: Color
    var prominent = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12, weight: .semibold))
            .padding(.horizontal, 12).padding(.vertical, 5)
            .background(Capsule().fill(prominent ? color : color.opacity(0.16)))
            .overlay(Capsule().stroke(color.opacity(prominent ? 0 : 0.45)))
            .foregroundStyle(prominent ? Color.black : color)
            .opacity(configuration.isPressed ? 0.7 : 1)
            .contentShape(Capsule())
    }
}

// Převzato z Nosy Notch (https://github.com/ddkbs/nosynotch), Views/ChatView.swift
// Copyright (c) 2026 David Kubus · MIT License · upraveno pro Zářez
import SwiftUI

/// Konverzace jedné relace přímo ve výřezu, s polem pro odpověď.
struct ChatView: View {
    let session: Session
    var onClose: () -> Void
    @EnvironmentObject var l: L10n

    @State private var messages: [ChatMessage] = []
    @State private var draft = ""
    @State private var status: String?
    @State private var sending = false
    @FocusState private var focused: Bool
    private let refresh = Timer.publish(every: 1.5, on: .main, in: .common).autoconnect()

    var body: some View {
        VStack(spacing: 6) {
            header
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 7) {
                        if messages.isEmpty {
                            Text(session.lastSummary ?? l.t("chat.empty"))
                                .font(.system(size: 12)).foregroundStyle(.white.opacity(0.6))
                        }
                        ForEach(messages) { ChatBubble(message: $0).id($0.id) }
                        Color.clear.frame(height: 1).id("end")
                    }
                    .padding(.horizontal, 4)
                }
                .scrollIndicators(.never)
                .frame(maxHeight: .infinity)
                .onAppear { proxy.scrollTo("end", anchor: .bottom) }
                .onChange(of: messages.last?.id) { _, _ in
                    withAnimation(.easeOut(duration: 0.25)) { proxy.scrollTo("end", anchor: .bottom) }
                }
            }
            input
            if let status {
                Text(status).font(.system(size: 10.5)).foregroundStyle(.white.opacity(0.5))
                    .frame(maxWidth: .infinity, alignment: .leading).padding(.leading, 6)
                    .transition(.opacity)
            }
        }
        .onAppear {
            load()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                AppDelegate.shared.makeNotchKey()
                focused = true
            }
        }
        .onReceive(refresh) { _ in load() }
        .onExitCommand(perform: onClose)
    }

    private func load() {
        guard let path = session.transcriptPath else { return }
        let next = ChatTranscript.messages(at: path)
        if next != messages { messages = next }
    }

    private var header: some View {
        HStack(spacing: 7) {
            Button(action: onClose) { Image(systemName: "chevron.left") }
                .buttonStyle(.plain).foregroundStyle(.gray).help(l.t("chat.back"))
            Circle().fill(session.accent).frame(width: 7, height: 7)
            Text(session.projectName).font(.system(size: 12, weight: .semibold)).lineLimit(1)
            Text(session.agent.name).font(.system(size: 9.5, weight: .medium))
                .padding(.horizontal, 5).padding(.vertical, 1)
                .background(Capsule().fill(session.agent.color.opacity(0.22)))
                .foregroundStyle(session.agent.color)
            Text(session.statusTitle).font(.system(size: 10.5, weight: .medium)).foregroundStyle(session.accent)
            Spacer()
            Button { AppDelegate.shared.focusAgentSession(session) } label: { Image(systemName: "arrow.up.forward.app") }
                .buttonStyle(.plain).foregroundStyle(.white.opacity(0.55)).help(l.t("agents.focus")).accessibilityLabel(l.t("agents.focus"))
        }
    }

    private var input: some View {
        HStack(spacing: 8) {
            TextField(l.t("chat.placeholder", session.agent.name), text: $draft, axis: .vertical)
                .textFieldStyle(.plain)
                .font(.system(size: 12.5))
                .lineLimit(1...3)
                .focused($focused)
                .onSubmit(send)
            Button(action: send) {
                Image(systemName: "arrow.up")
                    .font(.system(size: 11, weight: .bold)).foregroundStyle(.black)
                    .frame(width: 22, height: 22)
                    .background(Circle().fill(canSend ? session.agent.color : .white.opacity(0.25)))
            }
            .buttonStyle(.plain)
            .disabled(!canSend)
            .help(l.t("chat.send")).accessibilityLabel(l.t("chat.send"))
        }
        .padding(.leading, 12).padding(.trailing, 5).padding(.vertical, 5)
        .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(.white.opacity(0.08)))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(.white.opacity(focused ? 0.18 : 0.06)))
    }

    private var canSend: Bool { !sending && !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    private func send() {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !sending else { return }
        sending = true
        draft = ""
        ReplySender.send(text, to: session) { result in
            sending = false
            withAnimation { status = result.message }
            if case .needsAccessibility = result { draft = text }
            if case .noApp = result { draft = text }
            if case .failed = result { draft = text }
        }
    }
}

private struct ChatBubble: View {
    let message: ChatMessage

    var body: some View {
        HStack {
            if message.role == .user { Spacer(minLength: 60) }
            Text(Self.attributed(message.text))
                .font(.system(size: 12))
                .foregroundStyle(.white.opacity(message.role == .user ? 0.92 : 0.82))
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, message.role == .user ? 11 : 2)
                .padding(.vertical, message.role == .user ? 7 : 0)
                .background {
                    if message.role == .user {
                        RoundedRectangle(cornerRadius: 14, style: .continuous).fill(.white.opacity(0.1))
                    }
                }
            if message.role == .assistant { Spacer(minLength: 20) }
        }
    }

    /// Markdown v řádku (tučné, kód, odkazy) – nadpisy a seznamy zůstanou jako text.
    static func attributed(_ text: String) -> AttributedString {
        (try? AttributedString(markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
            ?? AttributedString(text)
    }
}

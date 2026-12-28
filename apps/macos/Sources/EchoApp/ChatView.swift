import SwiftUI
import AppKit
import EchoKit

struct ChatView: View {
    let engine: ChatEngine
    let peerId: String

    @State private var showInfo = false

    private var peer: UserPublic? {
        engine.contacts.first { $0.id == peerId }
    }

    private var messages: [StoredMessage] {
        engine.messagesByPeer[peerId] ?? []
    }

    private var isTyping: Bool {
        engine.typingPeers.contains(peerId)
    }

    var body: some View {
        VStack(spacing: 0) {
            if let warning = engine.identityWarnings[peerId] {
                IdentityWarningBanner(text: warning)
            }
            MessageListView(engine: engine, peerId: peerId, messages: messages, isTyping: isTyping)
            Divider()
            ComposerView(engine: engine, peerId: peerId)
        }
        .background(Color(nsColor: .controlBackgroundColor))
        .navigationTitle(peer?.displayName ?? "会话")
        .toolbar {
            ToolbarItem(placement: .principal) {
                Button {
                    showInfo = true
                } label: {
                    VStack(spacing: 1) {
                        Text(peer?.displayName ?? "会话")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(.primary)
                        HStack(spacing: 3) {
                            Image(systemName: "lock.fill")
                                .font(.system(size: 8))
                            Text(subtitle)
                                .font(.system(size: 11))
                        }
                        .foregroundStyle(isTyping ? Color.accentColor : Color.secondary)
                    }
                }
                .buttonStyle(.plain)
                .help("查看联系人资料")
            }
        }
        .sheet(isPresented: $showInfo) {
            if let peer {
                ProfileView(engine: engine, mode: .contact(peer))
            }
        }
        .task(id: peerId) {
            await engine.markRead(peerId: peerId)
        }
    }

    private var subtitle: String {
        if isTyping { return "正在输入…" }
        return peer?.online == true ? "在线 · 端到端加密" : "端到端加密"
    }
}

private struct IdentityWarningBanner: View {
    let text: String

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.shield.fill")
            Text(text)
            Spacer()
        }
        .font(.callout)
        .foregroundStyle(.orange)
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(Color.orange.opacity(0.12))
        .overlay(alignment: .bottom) { Divider() }
        .accessibilityElement(children: .combine)
    }
}

struct MessageListView: View {
    let engine: ChatEngine
    let peerId: String
    let messages: [StoredMessage]
    let isTyping: Bool

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    if messages.isEmpty {
                        emptyState
                    } else {
                        ForEach(Self.buildItems(messages)) { item in
                            switch item {
                            case .day(let millis):
                                DayHeader(title: Theme.dayHeader(millis))
                            case .message(let message, let isFirst, let isLast):
                                MessageBubble(
                                    message: message,
                                    isFirstInGroup: isFirst,
                                    isLastInGroup: isLast,
                                    onRetry: { retry(message) }
                                )
                            }
                        }
                    }
                    if isTyping {
                        TypingBubble()
                    }
                    Color.clear
                        .frame(height: 1)
                        .id("bottom")
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 14)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .onAppear { scrollToBottom(proxy, animated: false) }
            .onChange(of: messages.count) { _, _ in scrollToBottom(proxy, animated: true) }
            .onChange(of: peerId) { _, _ in scrollToBottom(proxy, animated: false) }
            .onChange(of: isTyping) { _, typing in
                if typing { scrollToBottom(proxy, animated: true) }
            }
        }
    }

    private var emptyState: some View {
        VStack(spacing: 10) {
            Image(systemName: "bubble.left.and.bubble.right")
                .font(.system(size: 34, weight: .light))
                .foregroundStyle(.tertiary)
            Text("开始对话")
                .font(.headline)
                .foregroundStyle(.secondary)
            Text("消息在发送前于本机端到端加密。")
                .font(.callout)
                .foregroundStyle(.tertiary)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 120)
        .accessibilityElement(children: .combine)
    }

    private func retry(_ message: StoredMessage) {
        Task { try? await engine.resend(clientMsgId: message.clientMsgId) }
    }

    private func scrollToBottom(_ proxy: ScrollViewProxy, animated: Bool) {
        DispatchQueue.main.async {
            if animated {
                withAnimation(.easeOut(duration: 0.2)) {
                    proxy.scrollTo("bottom", anchor: .bottom)
                }
            } else {
                proxy.scrollTo("bottom", anchor: .bottom)
            }
        }
    }

    static func buildItems(_ messages: [StoredMessage]) -> [ChatItem] {
        var result: [ChatItem] = []
        let calendar = Calendar.current
        let groupGap: Int64 = 5 * 60 * 1000
        var previousDay: Int64?
        for (index, message) in messages.enumerated() {
            let day = Int64(calendar.startOfDay(for: Theme.date(message.createdAt)).timeIntervalSince1970 * 1000)
            if day != previousDay {
                result.append(.day(day))
                previousDay = day
            }
            let previous = index > 0 ? messages[index - 1] : nil
            let next = index + 1 < messages.count ? messages[index + 1] : nil
            let isFirst = previous == nil || previous!.direction != message.direction || message.createdAt - previous!.createdAt > groupGap
            let isLast = next == nil || next!.direction != message.direction || next!.createdAt - message.createdAt > groupGap
            result.append(.message(message, isFirst: isFirst, isLast: isLast))
        }
        return result
    }
}

enum ChatItem: Identifiable {
    case day(Int64)
    case message(StoredMessage, isFirst: Bool, isLast: Bool)

    var id: String {
        switch self {
        case .day(let millis): return "day-\(millis)"
        case .message(let message, _, _): return "msg-\(message.clientMsgId)"
        }
    }
}

private struct DayHeader: View {
    let title: String

    var body: some View {
        Text(title)
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(.tertiary)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 10)
    }
}

private struct TypingBubble: View {
    var body: some View {
        HStack {
            Text("正在输入…")
                .font(.system(size: 13.5))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(Color(nsColor: .windowBackgroundColor), in: BubbleShape(direction: .incoming))
            Spacer(minLength: 80)
        }
        .accessibilityLabel("对方正在输入")
    }
}

struct MessageBubble: View {
    let message: StoredMessage
    let isFirstInGroup: Bool
    let isLastInGroup: Bool
    let onRetry: () -> Void

    private var isOutgoing: Bool { message.direction == .outgoing }

    var body: some View {
        HStack {
            if isOutgoing { Spacer(minLength: 80) }
            VStack(alignment: isOutgoing ? .trailing : .leading, spacing: 3) {
                content
                    .foregroundStyle(isOutgoing ? Color.white : Color.primary)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(bubbleFill, in: BubbleShape(direction: message.direction))
                    .contextMenu {
                        Button("复制文本") {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(message.payload.text ?? message.payload.preview, forType: .string)
                        }
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityLabel("\(isOutgoing ? "我" : "对方")：\(message.payload.text ?? message.payload.preview)")
                if isLastInGroup && isOutgoing {
                    statusRow
                }
            }
            if !isOutgoing { Spacer(minLength: 80) }
        }
    }

    @ViewBuilder
    private var content: some View {
        if let text = message.payload.text {
            Text(text)
                .font(.system(size: 13.5))
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        } else if let file = message.payload.file {
            HStack(spacing: 8) {
                Image(systemName: message.payload.kind == "image" ? "photo" : "doc.fill")
                    .font(.system(size: 15))
                VStack(alignment: .leading, spacing: 1) {
                    Text(file.name)
                        .font(.system(size: 13, weight: .medium))
                        .lineLimit(1)
                    Text(Theme.byteCount(file.size))
                        .font(.system(size: 11))
                        .opacity(0.8)
                }
            }
        } else {
            Text(message.payload.preview)
                .font(.system(size: 13.5))
                .italic()
                .opacity(0.85)
        }
    }

    private var bubbleFill: AnyShapeStyle {
        isOutgoing
            ? AnyShapeStyle(Color.accentColor)
            : AnyShapeStyle(Color(nsColor: .windowBackgroundColor))
    }

    @ViewBuilder
    private var statusRow: some View {
        switch message.status {
        case .pending:
            HStack(spacing: 4) {
                ProgressView().controlSize(.mini)
                Text("发送中…")
            }
            .font(.system(size: 11))
            .foregroundStyle(.tertiary)
        case .failed:
            Button(action: onRetry) {
                Label("发送失败，点按重试", systemImage: "exclamationmark.circle.fill")
                    .font(.system(size: 11))
                    .foregroundStyle(.red)
            }
            .buttonStyle(.plain)
            .help("重新发送")
        case .sent:
            Text(message.readAt != nil ? "已读" : "已送达")
                .font(.system(size: 11))
                .foregroundStyle(.tertiary)
        case .received:
            EmptyView()
        }
    }
}

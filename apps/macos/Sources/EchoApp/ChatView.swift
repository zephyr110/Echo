import SwiftUI
import AppKit
import EchoKit

struct ChatView: View {
    let engine: ChatEngine
    let peerId: String

    @State private var showInfo = false
    @State private var isDropTargeted = false
    @State private var errorText: String?

    private var peer: UserPublic? {
        engine.contacts.first { $0.id == peerId }
    }

    private var messages: [StoredMessage] {
        engine.messagesByPeer[peerId] ?? []
    }

    private var isTyping: Bool {
        engine.typingPeers.contains(peerId)
    }

    private var isBlocked: Bool {
        engine.blockedUserIds.contains(peerId)
    }

    var body: some View {
        VStack(spacing: 0) {
            if let warning = engine.identityWarnings[peerId] {
                IdentityWarningBanner(
                    text: warning,
                    onReview: { showInfo = true },
                    onDismiss: { engine.acknowledgeIdentityWarning(peerId: peerId) }
                )
            }
            if let errorText {
                AttachmentErrorBanner(text: errorText) { self.errorText = nil }
            }
            MessageListView(engine: engine, peerId: peerId, messages: messages, isTyping: isTyping)
            Divider()
            if isBlocked {
                BlockedBar {
                    Task { try? await engine.unblock(userId: peerId) }
                }
            } else {
                ComposerView(engine: engine, peerId: peerId)
            }
        }
        .background(Color(nsColor: .controlBackgroundColor))
        .overlay {
            if isDropTargeted {
                RoundedRectangle(cornerRadius: Theme.radiusCard, style: .continuous)
                    .strokeBorder(Color.accentColor, style: StrokeStyle(lineWidth: 2, dash: [6]))
                    .padding(8)
                    .overlay {
                        Label("松开以发送文件", systemImage: "paperclip")
                            .font(Theme.secondaryMedium)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(.regularMaterial, in: Capsule())
                    }
                    .allowsHitTesting(false)
            }
        }
        .dropDestination(for: URL.self) { urls, _ in
            guard !isBlocked else { return false }
            let files = urls.filter(\.isFileURL)
            guard !files.isEmpty else { return false }
            errorText = nil
            Task { @MainActor in
                for url in files {
                    do {
                        _ = try await engine.sendAttachment(url, to: peerId)
                    } catch {
                        errorText = error.localizedDescription
                        break
                    }
                }
            }
            return true
        } isTargeted: { targeted in
            isDropTargeted = targeted && !isBlocked
        }
        .navigationTitle(peer?.displayName ?? "会话")
        .toolbar {
            ToolbarItem(placement: .principal) {
                Button {
                    showInfo = true
                } label: {
                    VStack(spacing: 1) {
                        Text(peer?.displayName ?? "会话")
                            .font(Theme.bodyEmphasis)
                            .foregroundStyle(.primary)
                        Text(subtitle)
                            .font(Theme.caption)
                            .foregroundStyle(isTyping ? Color.accentColor : Color.secondary)
                    }
                }
                .buttonStyle(.plain)
                .help("查看联系人资料与安全码")
            }
        }
        .sheet(isPresented: $showInfo) {
            if let peer {
                ProfileView(engine: engine, mode: .contact(peer))
            }
        }
        .task(id: peerId) {
            errorText = nil
            await engine.markRead(peerId: peerId)
        }
    }

    private var subtitle: String {
        if isTyping { return "正在输入…" }
        return peer?.online == true ? "在线" : "离线"
    }
}

private struct IdentityWarningBanner: View {
    let text: String
    let onReview: () -> Void
    let onDismiss: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.shield.fill")
            Text(text)
            Spacer()
            Button("查看安全码", action: onReview)
                .controlSize(.small)
            Button("知道了", action: onDismiss)
                .controlSize(.small)
        }
        .font(Theme.secondary)
        .foregroundStyle(.red)
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(Color.red.opacity(0.1))
        .overlay(alignment: .bottom) { Divider() }
    }
}

private struct AttachmentErrorBanner: View {
    let text: String
    let onDismiss: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
            Text(text)
                .lineLimit(2)
            Spacer()
            Button("好", action: onDismiss)
                .controlSize(.small)
        }
        .font(Theme.secondary)
        .foregroundStyle(.red)
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(Color.red.opacity(0.1))
        .overlay(alignment: .bottom) { Divider() }
    }
}

private struct BlockedBar: View {
    let onUnblock: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "hand.raised.fill")
                .foregroundStyle(.secondary)
            Text("已屏蔽该联系人，解除屏蔽后可继续发送消息")
                .font(Theme.secondary)
                .foregroundStyle(.secondary)
            Spacer()
            Button("解除屏蔽", action: onUnblock)
                .buttonStyle(.bordered)
                .controlSize(.small)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(.bar)
    }
}

struct MessageListView: View {
    let engine: ChatEngine
    let peerId: String
    let messages: [StoredMessage]
    let isTyping: Bool

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isNearBottom = true
    @State private var newBelowCount = 0
    @State private var trackedPeerId = ""
    @State private var autoScrolling = false

    /// 距底 120pt 内视为「贴底」：贴底时新消息自动滚入视野，否则只累计「N 条新消息」浮钮
    private static let nearBottomThreshold: CGFloat = 120

    private struct LayoutSnapshot: Equatable {
        var contentHeight: CGFloat
        var bottomGap: CGFloat
    }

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
                                    engine: engine,
                                    message: message,
                                    isFirstInGroup: isFirst,
                                    isLastInGroup: isLast,
                                    onRetry: { retry(message) }
                                )
                                // 组间距 8pt，组内沿用 LazyVStack 的 2pt
                                .padding(.top, isFirst ? 8 : 0)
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
            .onScrollGeometryChange(for: Bool.self) { geometry in
                geometry.contentSize.height - geometry.visibleRect.maxY <= Self.nearBottomThreshold
            } action: { _, nearBottom in
                isNearBottom = nearBottom
                if nearBottom { newBelowCount = 0 }
            }
            .onScrollGeometryChange(for: LayoutSnapshot.self) { geometry in
                LayoutSnapshot(
                    contentHeight: geometry.contentSize.height,
                    bottomGap: geometry.contentSize.height - geometry.visibleRect.maxY
                )
            } action: { old, new in
                // 图片等异步内容撑高列表时重新贴底，避免最新消息被挤出视口
                guard new.contentHeight > old.contentHeight,
                      old.bottomGap <= Self.nearBottomThreshold,
                      !autoScrolling else { return }
                newBelowCount = 0
                scrollToBottom(proxy, animated: false)
            }
            .onAppear {
                trackedPeerId = peerId
                isNearBottom = true
                newBelowCount = 0
                scrollToBottom(proxy, animated: false)
            }
            .onChange(of: messages.count) { oldCount, newCount in
                handleMessagesChange(from: oldCount, to: newCount, proxy: proxy)
            }
            .onChange(of: peerId) { _, newPeer in
                trackedPeerId = newPeer
                isNearBottom = true
                newBelowCount = 0
                scrollToBottom(proxy, animated: false)
            }
            .onChange(of: isTyping) { _, typing in
                // 用户翻看历史时不因对方输入而抢滚动位置
                if typing && isNearBottom { scrollToBottom(proxy, animated: !reduceMotion) }
            }
            .overlay(alignment: .bottomTrailing) {
                newMessagesButton(proxy)
            }
        }
    }

    private func handleMessagesChange(from oldCount: Int, to newCount: Int, proxy: ScrollViewProxy) {
        guard trackedPeerId == peerId else { return }
        // 自己发出的消息总要出现在视野里；别人的消息只在贴底时自动滚动
        if isNearBottom || messages.last?.direction == .outgoing {
            newBelowCount = 0
            scrollToBottom(proxy, animated: !reduceMotion)
        } else if newCount > oldCount {
            let delta = newCount - oldCount
            if reduceMotion {
                newBelowCount += delta
            } else {
                withAnimation(.easeOut(duration: 0.18)) { newBelowCount += delta }
            }
        }
    }

    @ViewBuilder
    private func newMessagesButton(_ proxy: ScrollViewProxy) -> some View {
        if newBelowCount > 0 {
            Button {
                if reduceMotion {
                    newBelowCount = 0
                } else {
                    withAnimation(.easeOut(duration: 0.18)) { newBelowCount = 0 }
                }
                scrollToBottom(proxy, animated: !reduceMotion)
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "arrow.down")
                        .font(Theme.microSemibold)
                    Text("\(newBelowCount) 条新消息")
                        .font(Theme.secondaryMedium)
                }
                .foregroundStyle(Color.accentColor)
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(.regularMaterial, in: Capsule())
                .overlay(Capsule().strokeBorder(Color.accentColor.opacity(0.25)))
                .shadow(color: .black.opacity(0.12), radius: 6, y: 2)
            }
            .buttonStyle(.plain)
            .padding(.trailing, 16)
            .padding(.bottom, 14)
            .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
            .accessibilityLabel("\(newBelowCount) 条新消息，跳到最新")
        }
    }

    private var emptyState: some View {
        VStack(spacing: 10) {
            Image(systemName: "bubble.left.and.bubble.right")
                .font(.system(size: 34, weight: .light))
                .foregroundStyle(.tertiary)
            Text("开始对话")
                .font(Theme.heading)
                .foregroundStyle(.secondary)
            Text("发送第一条消息，开始聊天。")
                .font(Theme.secondary)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 120)
        .accessibilityElement(children: .combine)
    }

    private func retry(_ message: StoredMessage) {
        Task { try? await engine.resend(clientMsgId: message.clientMsgId) }
    }

    private func scrollToBottom(_ proxy: ScrollViewProxy, animated: Bool) {
        if animated {
            autoScrolling = true
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 350_000_000)
                autoScrolling = false
            }
        }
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
            let startsDay = day != previousDay
            if startsDay {
                result.append(.day(day))
                previousDay = day
            }
            let previous = index > 0 ? messages[index - 1] : nil
            let next = index + 1 < messages.count ? messages[index + 1] : nil
            // 跨天也断组，首条消息才不会贴在前一天的气泡上
            let isFirst = startsDay || previous == nil || previous!.direction != message.direction || message.createdAt - previous!.createdAt > groupGap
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
            .font(Theme.captionMedium)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity)
            .padding(.top, 14)
            .padding(.bottom, 6)
    }
}

private struct TypingBubble: View {
    var body: some View {
        HStack {
            Text("正在输入…")
                .font(Theme.body)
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
    let engine: ChatEngine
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
                    .background(bubbleFill, in: BubbleShape(direction: message.direction, isLast: isLastInGroup))
                    .contextMenu { bubbleMenu }
                    .accessibilityElement(children: .combine)
                    .accessibilityLabel("\(isOutgoing ? "我" : "对方")：\(message.payload.text ?? message.payload.preview)")
                if isLastInGroup {
                    metaRow
                }
            }
            // 宽窗口下长消息在 560pt 处折行，短消息仍贴合文字宽度
            .frame(maxWidth: 560, alignment: isOutgoing ? .trailing : .leading)
            if !isOutgoing { Spacer(minLength: 80) }
        }
    }

    @ViewBuilder
    private var bubbleMenu: some View {
        if let file = message.payload.file {
            Button("打开") { AttachmentActions.open(engine: engine, file: file) }
            Button("另存为…") { AttachmentActions.saveAs(engine: engine, file: file) }
            Divider()
            Button("复制文件名") { copyToPasteboard(file.name) }
        } else {
            Button("复制文本") { copyToPasteboard(message.payload.text ?? message.payload.preview) }
        }
    }

    private func copyToPasteboard(_ string: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(string, forType: .string)
    }

    @ViewBuilder
    private var content: some View {
        if let text = message.payload.text {
            Text(text)
                .font(Theme.body)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        } else if let file = message.payload.file {
            if message.payload.kind == "image" {
                ImageAttachmentView(engine: engine, file: file)
            } else {
                FileAttachmentView(engine: engine, file: file)
            }
        } else {
            Text(message.payload.preview)
                .font(Theme.body)
                .italic()
        }
    }

    private var bubbleFill: AnyShapeStyle {
        isOutgoing
            ? AnyShapeStyle(Theme.outgoingBubble)
            : AnyShapeStyle(Color(nsColor: .windowBackgroundColor))
    }

    private var isOffline: Bool {
        engine.phase == .reconnecting || engine.phase == .connecting
    }

    /// 组末气泡下方：发送状态 + 时间（11pt secondary）
    private var metaRow: some View {
        HStack(spacing: 5) {
            if isOutgoing { statusRow }
            Text(Theme.time(message.createdAt))
                .font(Theme.caption)
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .help(Theme.date(message.createdAt).formatted(date: .abbreviated, time: .standard))
        }
    }

    @ViewBuilder
    private var statusRow: some View {
        switch message.status {
        case .pending:
            HStack(spacing: 4) {
                if isOffline {
                    Image(systemName: "wifi.exclamationmark")
                        .font(Theme.microSemibold)
                } else {
                    ProgressView().controlSize(.mini)
                }
                Text(isOffline ? "等待连接后发送…" : "发送中…")
                    .font(Theme.caption)
            }
            .foregroundStyle(isOffline ? Color.orange : Color.secondary)
            .help(isOffline ? "网络恢复后自动重发" : "正在发送")
        case .failed:
            Button(action: onRetry) {
                Label("发送失败，点按重试", systemImage: "exclamationmark.circle.fill")
                    .font(Theme.caption)
                    .foregroundStyle(.red)
            }
            .buttonStyle(.plain)
            .help("重新发送")
        case .sent:
            Text(message.readAt != nil ? "已读" : "已送达")
                .font(Theme.caption)
                .foregroundStyle(.secondary)
        case .received:
            EmptyView()
        }
    }
}

import SwiftUI
import EchoKit

struct MessageListView: View {
    let engine: ChatEngine
    let peerId: String
    let messages: [StoredMessage]
    let isTyping: Bool
    let onError: (String) -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isNearBottom = true
    @State private var newBelowCount = 0
    @State private var trackedPeerId = ""

    /// 距底 120pt 内视为「贴底」：贴底时新消息自动滚入视野，否则只累计「N 条新消息」浮钮
    private static let nearBottomThreshold: CGFloat = 120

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
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .scrollDismissesKeyboard(.interactively)
            .onScrollGeometryChange(for: Bool.self) { geometry in
                geometry.contentSize.height - geometry.visibleRect.maxY <= Self.nearBottomThreshold
            } action: { _, nearBottom in
                isNearBottom = nearBottom
                if nearBottom { newBelowCount = 0 }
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
                        .font(.system(size: 11, weight: .semibold))
                    Text("\(newBelowCount) 条新消息")
                        .font(.system(size: 13, weight: .medium))
                }
                .foregroundStyle(Color.accentColor)
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .background(.regularMaterial, in: Capsule())
                .overlay(Capsule().strokeBorder(Color.accentColor.opacity(0.25)))
                .shadow(color: .black.opacity(0.12), radius: 6, y: 2)
            }
            .buttonStyle(.plain)
            .padding(.trailing, 12)
            .padding(.bottom, 10)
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
                .font(.headline)
                .foregroundStyle(.secondary)
            Text("消息在发送前于本机端到端加密。")
                .font(.footnote)
                .foregroundStyle(.tertiary)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 100)
        .accessibilityElement(children: .combine)
    }

    private func retry(_ message: StoredMessage) {
        Task { @MainActor in
            do {
                try await engine.resend(clientMsgId: message.clientMsgId)
            } catch {
                onError(error.localizedDescription)
            }
        }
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
                .font(.system(size: 16))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(Color(uiColor: .systemGray5), in: BubbleShape(direction: .incoming))
            Spacer(minLength: 60)
        }
        .accessibilityLabel("对方正在输入")
    }
}

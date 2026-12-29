import SwiftUI
import AppKit
import EchoKit

/// 输入区几何：默认两行可见、最多约九行；工具条按钮与发送按钮同为 28pt 高，保证同排对齐
private enum ComposerMetrics {
    static let minEditorHeight: CGFloat = 46
    static let maxEditorHeight: CGFloat = 160
    static let toolbarHeight: CGFloat = 28
}

struct ComposerView: View {
    let engine: ChatEngine
    let peerId: String

    @State private var text = ""
    @State private var editorHeight: CGFloat = ComposerMetrics.minEditorHeight
    @State private var editorFocused = false
    @State private var sending = false
    @State private var errorText: String?
    @State private var showEmojiPicker = false
    @State private var sendHovering = false
    @State private var typingTask: Task<Void, Never>?
    @State private var draftTask: Task<Void, Never>?
    /// 正在回填草稿时吞掉一次 onChange(of: text)，不触发输入中提示与再次保存
    @State private var pendingRestore: String?

    private var canSend: Bool {
        !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !sending
    }

    var body: some View {
        VStack(spacing: 0) {
            if let errorText {
                errorBar(errorText)
            }
            inputCard
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
        }
        .background(.bar)
        .onAppear { restoreDraft(for: peerId) }
        .onChange(of: text) { _, value in
            if pendingRestore == value {
                pendingRestore = nil
                return
            }
            pendingRestore = nil
            updateTyping(value)
            scheduleDraftSave(value)
        }
        .onChange(of: peerId) { oldPeer, newPeer in
            typingTask?.cancel()
            draftTask?.cancel()
            flushDraft(for: oldPeer)
            engine.setTyping(false, to: oldPeer)
            errorText = nil
            restoreDraft(for: newPeer)
        }
        .onDisappear {
            typingTask?.cancel()
            draftTask?.cancel()
            flushDraft(for: peerId)
        }
    }

    /// 飞书式输入卡片：上方多行输入区，下方工具条（附件/表情靠左、发送靠右）同排对齐
    private var inputCard: some View {
        VStack(alignment: .leading, spacing: 2) {
            ZStack(alignment: .topLeading) {
                GrowingTextView(
                    text: $text,
                    height: $editorHeight,
                    onSend: send,
                    onFocusChange: { editorFocused = $0 }
                )
                .frame(height: editorHeight)
                if text.isEmpty {
                    Text("发送消息…")
                        .font(Theme.body)
                        .foregroundStyle(.tertiary)
                        // 对齐 NSTextView 文字起点：外层 8 + textContainerInset 4 + lineFragmentPadding 5
                        .padding(.leading, 9)
                        .padding(.top, 6)
                        .allowsHitTesting(false)
                }
            }
            .padding(.horizontal, 8)
            .padding(.top, 8)

            HStack(spacing: 2) {
                IconButton(systemName: "paperclip", title: "添加附件", action: pickAttachments)

                IconButton(systemName: "face.smiling", title: "插入表情") {
                    showEmojiPicker.toggle()
                }
                .popover(isPresented: $showEmojiPicker, arrowEdge: .bottom) {
                    EmojiPickerView(
                        onPick: { emoji in
                            showEmojiPicker = false
                            insertEmoji(emoji)
                        },
                        onMore: {
                            showEmojiPicker = false
                            openSystemEmojiPalette()
                        }
                    )
                }

                Spacer(minLength: 8)

                sendButton
            }
            .padding(.horizontal, 8)
            .padding(.bottom, 8)
        }
        .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: Theme.radiusField, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: Theme.radiusField, style: .continuous)
                .strokeBorder(
                    editorFocused ? Color.accentColor : Color(nsColor: .separatorColor).opacity(0.6),
                    lineWidth: editorFocused ? 1.5 : 1
                )
        )
        .animation(.easeOut(duration: 0.12), value: editorFocused)
    }

    /// 文字发送按钮：与工具条按钮同为 28pt 高，空内容时禁用置灰
    private var sendButton: some View {
        Button(action: send) {
            Text("发送")
                .font(Theme.bodyMedium)
                .foregroundStyle(canSend ? Color.white : Color.secondary)
                .padding(.horizontal, 14)
                .frame(height: ComposerMetrics.toolbarHeight)
                .background(
                    canSend ? Color.accentColor : Color.secondary.opacity(0.14),
                    in: RoundedRectangle(cornerRadius: Theme.radiusControl, style: .continuous)
                )
                .opacity(canSend && sendHovering ? 0.88 : 1)
                .animation(.easeOut(duration: 0.12), value: canSend)
        }
        .buttonStyle(.plain)
        .onHover { sendHovering = $0 }
        .disabled(!canSend)
        .help("发送（Return）")
        .accessibilityLabel("发送")
    }

    private func errorBar(_ message: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: "exclamationmark.triangle.fill")
            Text(message)
                .lineLimit(2)
            Spacer(minLength: 8)
            Button("好") { errorText = nil }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
        }
        .font(Theme.caption)
        .foregroundStyle(.red)
        .padding(.horizontal, 14)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.red.opacity(0.1))
    }

    private func send() {
        guard canSend else { return }
        let outgoing = text.trimmingCharacters(in: .whitespacesAndNewlines)
        text = ""
        sending = true
        errorText = nil
        typingTask?.cancel()
        draftTask?.cancel()
        engine.saveDraft("", for: peerId)
        sendTyping(false)
        Task { @MainActor in
            defer { sending = false }
            do {
                _ = try await engine.sendText(outgoing, to: peerId)
            } catch {
                errorText = error.localizedDescription
            }
        }
    }

    private func insertEmoji(_ emoji: String) {
        text += emoji
    }

    /// 系统字符查看器：选中表情后插入到当前输入框
    private func openSystemEmojiPalette() {
        DispatchQueue.main.async {
            NSApp.orderFrontCharacterPalette(nil)
        }
    }

    private func pickAttachments() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        guard panel.runModal() == .OK else { return }
        let urls = panel.urls
        errorText = nil
        Task { @MainActor in
            for url in urls {
                do {
                    _ = try await engine.sendAttachment(url, to: peerId)
                } catch {
                    errorText = error.localizedDescription
                    break
                }
            }
        }
    }

    private func flushDraft(for peer: String) {
        guard engine.me != nil else { return }
        let empty = text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        engine.saveDraft(empty ? "" : text, for: peer)
    }

    private func restoreDraft(for peer: String) {
        let saved = engine.draft(for: peer)
        if saved != text {
            pendingRestore = saved
            text = saved
        }
    }

    private func scheduleDraftSave(_ value: String) {
        draftTask?.cancel()
        let peer = peerId
        let empty = value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        draftTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 400_000_000)
            guard !Task.isCancelled else { return }
            engine.saveDraft(empty ? "" : value, for: peer)
        }
    }

    private func updateTyping(_ value: String) {
        if value.isEmpty {
            typingTask?.cancel()
            sendTyping(false)
            return
        }
        sendTyping(true)
        typingTask?.cancel()
        typingTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 2_500_000_000)
            guard !Task.isCancelled else { return }
            sendTyping(false)
        }
    }

    private func sendTyping(_ active: Bool) {
        engine.setTyping(active, to: peerId)
    }
}

/// 常用表情面板：点按插入到输入框；「更多表情…」打开系统字符查看器
private struct EmojiPickerView: View {
    let onPick: (String) -> Void
    let onMore: () -> Void

    private static let emojis: [String] = [
        "😀", "😄", "😂", "🤣", "😊", "😍", "🥰", "😘",
        "😎", "🤔", "🤨", "😅", "😉", "😴", "😭", "😢",
        "😡", "🥳", "🤯", "😳", "🫡", "🤗", "🙃", "😇",
        "👍", "👎", "👌", "👏", "🙏", "💪", "🤝", "✌️",
        "❤️", "🧡", "💛", "💚", "💙", "💜", "🔥", "✨",
        "🎉", "🎂", "☕️", "🍺", "🌹", "✅", "❌", "⚡️",
    ]

    private let columns = Array(repeating: GridItem(.fixed(30), spacing: 4), count: 8)

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("常用表情")
                .font(Theme.caption)
                .foregroundStyle(.secondary)
            LazyVGrid(columns: columns, spacing: 4) {
                ForEach(Self.emojis, id: \.self) { emoji in
                    EmojiCell(emoji: emoji) { onPick(emoji) }
                }
            }
            Divider()
            Button(action: onMore) {
                Label("更多表情…", systemImage: "face.smiling")
                    .font(Theme.secondary)
            }
            .buttonStyle(.plain)
            .foregroundStyle(Color.accentColor)
            .accessibilityLabel("更多表情，打开系统字符查看器")
        }
        .padding(12)
        .frame(width: 292)
    }
}

/// 表情格子：悬停高亮，提示可点按
private struct EmojiCell: View {
    let emoji: String
    let onPick: () -> Void

    @State private var hovering = false

    var body: some View {
        Button(action: onPick) {
            Text(emoji)
                .font(.system(size: 20))
                .frame(width: 30, height: 30)
                .background(
                    hovering ? Theme.fillHover : Color.clear,
                    in: RoundedRectangle(cornerRadius: Theme.radiusControl, style: .continuous)
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .accessibilityLabel("表情 \(emoji)")
    }
}

/// 聚焦/失焦回调：NSTextView 的 textDidBeginEditing 在点击聚焦时不触发，改由子类上报
private final class ComposerTextView: NSTextView {
    var onFocusChange: ((Bool) -> Void)?

    override func becomeFirstResponder() -> Bool {
        let ok = super.becomeFirstResponder()
        if ok { onFocusChange?(true) }
        return ok
    }

    override func resignFirstResponder() -> Bool {
        let ok = super.resignFirstResponder()
        if ok { onFocusChange?(false) }
        return ok
    }
}

/// 多行输入：Enter 发送、Shift+Enter 换行；输入法合成期间的回车交给 IME 上屏。
struct GrowingTextView: NSViewRepresentable {
    @Binding var text: String
    @Binding var height: CGFloat
    let onSend: () -> Void
    var onFocusChange: (Bool) -> Void = { _ in }

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    func makeNSView(context: Context) -> NSScrollView {
        let scrollView = NSScrollView()
        scrollView.drawsBackground = false
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.borderType = .noBorder
        scrollView.hasHorizontalScroller = false

        let textView = ComposerTextView(frame: NSRect(x: 0, y: 0, width: 200, height: 40))
        textView.delegate = context.coordinator
        textView.isRichText = false
        textView.drawsBackground = false
        textView.font = NSFont.systemFont(ofSize: 13)
        textView.textColor = NSColor.labelColor
        textView.insertionPointColor = NSColor.labelColor
        textView.textContainerInset = NSSize(width: 4, height: 6)
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.isAutomaticSpellingCorrectionEnabled = false
        textView.allowsUndo = true
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.minSize = .zero
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.textContainer?.widthTracksTextView = true
        textView.textContainer?.containerSize = NSSize(width: 0, height: CGFloat.greatestFiniteMagnitude)
        textView.string = text
        textView.onFocusChange = { [weak coordinator = context.coordinator] focused in
            coordinator?.parent.onFocusChange(focused)
        }
        scrollView.documentView = textView
        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        context.coordinator.parent = self
        guard let textView = scrollView.documentView as? NSTextView else { return }
        if textView.string != text {
            textView.string = text
            context.coordinator.resize(textView)
        }
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: GrowingTextView

        init(_ parent: GrowingTextView) {
            self.parent = parent
        }

        func textDidChange(_ notification: Notification) {
            guard let textView = notification.object as? NSTextView else { return }
            parent.text = textView.string
            resize(textView)
        }

        func textView(_ textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
            guard commandSelector == #selector(NSResponder.insertNewline(_:)) else { return false }
            if textView.hasMarkedText() { return false }
            if NSApp.currentEvent?.modifierFlags.contains(.shift) == true {
                textView.insertNewlineIgnoringFieldEditor(nil)
                return true
            }
            parent.onSend()
            return true
        }

        func resize(_ textView: NSTextView) {
            guard let layoutManager = textView.layoutManager, let textContainer = textView.textContainer else { return }
            layoutManager.ensureLayout(for: textContainer)
            let used = layoutManager.usedRect(for: textContainer)
            let target = min(
                ComposerMetrics.maxEditorHeight,
                max(ComposerMetrics.minEditorHeight, ceil(used.height) + textView.textContainerInset.height * 2 + 2)
            )
            guard abs(parent.height - target) > 0.5 else { return }
            DispatchQueue.main.async { [parent] in
                parent.height = target
            }
        }
    }
}

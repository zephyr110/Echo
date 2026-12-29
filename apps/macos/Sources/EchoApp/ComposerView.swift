import SwiftUI
import AppKit
import EchoKit

struct ComposerView: View {
    let engine: ChatEngine
    let peerId: String

    @State private var text = ""
    @State private var editorHeight: CGFloat = 34
    @State private var sending = false
    @State private var errorText: String?
    @State private var showEmojiPicker = false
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
            HStack(alignment: .bottom, spacing: 8) {
                Button(action: pickAttachments) {
                    Image(systemName: "paperclip")
                        .font(.system(size: 16))
                        .foregroundStyle(.secondary)
                        .frame(width: 28, height: 34)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("发送图片或文件")
                .accessibilityLabel("添加附件")

                Button {
                    showEmojiPicker.toggle()
                } label: {
                    Image(systemName: "face.smiling")
                        .font(.system(size: 16))
                        .foregroundStyle(.secondary)
                        .frame(width: 28, height: 34)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("表情")
                .accessibilityLabel("插入表情")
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

                ZStack(alignment: .topLeading) {
                    GrowingTextView(text: $text, height: $editorHeight, onSend: send)
                        .frame(height: editorHeight)
                    if text.isEmpty {
                        Text("发送消息…")
                            .font(.system(size: 13.5))
                            .foregroundStyle(.tertiary)
                            .padding(.leading, 9)
                            .padding(.top, 6)
                            .allowsHitTesting(false)
                    }
                }
                .padding(.vertical, 2)
                .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(.separator.opacity(0.6), lineWidth: 1)
                )

                Button(action: send) {
                    Image(systemName: "arrow.up.circle.fill")
                        .font(.system(size: 28))
                        .symbolRenderingMode(.hierarchical)
                        .foregroundStyle(canSend ? Color.accentColor : Color.secondary.opacity(0.5))
                }
                .buttonStyle(.plain)
                .disabled(!canSend)
                .help("发送（Return）")
                .accessibilityLabel("发送")
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(.bar)
        }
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
        .font(.caption)
        .foregroundStyle(.red)
        .padding(.horizontal, 14)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.red.opacity(0.08))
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
                .font(.caption)
                .foregroundStyle(.secondary)
            LazyVGrid(columns: columns, spacing: 4) {
                ForEach(Self.emojis, id: \.self) { emoji in
                    Button {
                        onPick(emoji)
                    } label: {
                        Text(emoji)
                            .font(.system(size: 20))
                            .frame(width: 30, height: 30)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("表情 \(emoji)")
                }
            }
            Divider()
            Button(action: onMore) {
                Label("更多表情…", systemImage: "face.smiling")
                    .font(.system(size: 12))
            }
            .buttonStyle(.plain)
            .foregroundStyle(Color.accentColor)
            .accessibilityLabel("更多表情，打开系统字符查看器")
        }
        .padding(12)
        .frame(width: 292)
    }
}

/// 多行输入：Enter 发送、Shift+Enter 换行；输入法合成期间的回车交给 IME 上屏。
struct GrowingTextView: NSViewRepresentable {
    @Binding var text: String
    @Binding var height: CGFloat
    let onSend: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    func makeNSView(context: Context) -> NSScrollView {
        let scrollView = NSTextView.scrollableTextView()
        scrollView.drawsBackground = false
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.borderType = .noBorder
        guard let textView = scrollView.documentView as? NSTextView else { return scrollView }
        textView.delegate = context.coordinator
        textView.isRichText = false
        textView.drawsBackground = false
        textView.font = NSFont.systemFont(ofSize: 13.5)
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
        textView.textContainer?.widthTracksTextView = true
        textView.textContainer?.containerSize = NSSize(width: 0, height: CGFloat.greatestFiniteMagnitude)
        textView.string = text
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
            let target = min(140, max(34, ceil(used.height) + textView.textContainerInset.height * 2 + 2))
            guard abs(parent.height - target) > 0.5 else { return }
            DispatchQueue.main.async { [parent] in
                parent.height = target
            }
        }
    }
}

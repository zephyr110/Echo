import SwiftUI
import PhotosUI
import UniformTypeIdentifiers
import EchoKit

struct ComposerView: View {
    let engine: ChatEngine
    let peerId: String

    @State private var text = ""
    @State private var sending = false
    @State private var errorText: String?
    @State private var showEmojiSheet = false
    @State private var showPhotoPicker = false
    @State private var showFileImporter = false
    @State private var photoItem: PhotosPickerItem?
    @State private var typingTask: Task<Void, Never>?
    @State private var draftTask: Task<Void, Never>?
    /// 正在回填草稿时吞掉一次 onChange(of: text)，不触发输入中提示与再次保存
    @State private var pendingRestore: String?
    @FocusState private var focused: Bool

    private var canSend: Bool {
        !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !sending
    }

    var body: some View {
        VStack(spacing: 0) {
            if let errorText {
                errorBar(errorText)
            }
            Divider()
            HStack(alignment: .bottom, spacing: 0) {
                Menu {
                    Button {
                        showPhotoPicker = true
                    } label: {
                        Label("照片", systemImage: "photo")
                    }
                    Button {
                        showFileImporter = true
                    } label: {
                        Label("文件", systemImage: "doc")
                    }
                } label: {
                    // 三个图标按钮统一 44pt 触控区（HIG 最小目标），图标在框内居中
                    Image(systemName: "plus.circle")
                        .font(.system(size: 26))
                        .foregroundStyle(.secondary)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .tint(.secondary)
                .accessibilityLabel("添加附件")

                Button {
                    showEmojiSheet = true
                } label: {
                    Image(systemName: "face.smiling")
                        .font(.system(size: 24))
                        .foregroundStyle(.secondary)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(ComposerIconButtonStyle())
                .accessibilityLabel("插入表情")

                TextField("发送消息…", text: $text, axis: .vertical)
                    .font(Theme.body)
                    .lineLimit(1...6)
                    .focused($focused)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    // 与两侧 44pt 按钮同高，单行时图标与文字垂直居中对齐
                    .frame(minHeight: 44)
                    .background(Color(uiColor: .secondarySystemBackground), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 22, style: .continuous)
                            .strokeBorder(Color(uiColor: .separator).opacity(0.5), lineWidth: 0.5)
                    )

                Button(action: send) {
                    Image(systemName: "arrow.up.circle.fill")
                        .font(.system(size: 30))
                        .symbolRenderingMode(.hierarchical)
                        .foregroundStyle(canSend ? Color.accentColor : Color.secondary.opacity(0.5))
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                        .scaleEffect(canSend ? 1 : 0.92)
                        .animation(.spring(response: 0.28, dampingFraction: 0.7), value: canSend)
                }
                .buttonStyle(ComposerIconButtonStyle())
                .disabled(!canSend)
                .accessibilityLabel("发送")
            }
            .padding(.horizontal, 8)
            // 上下对称留白，避免输入框贴着分割线
            .padding(.vertical, 8)
            .background(.bar)
        }
        .photosPicker(isPresented: $showPhotoPicker, selection: $photoItem, matching: .images)
        .fileImporter(isPresented: $showFileImporter, allowedContentTypes: [.item], allowsMultipleSelection: true) { result in
            handleFileImport(result)
        }
        .onChange(of: photoItem) { _, item in
            guard let item else { return }
            Task { @MainActor in
                await sendPickedPhoto(item)
                photoItem = nil
            }
        }
        .sheet(isPresented: $showEmojiSheet) {
            EmojiPickerSheet { emoji in
                text += emoji
            }
            .presentationDetents([.height(300)])
            .presentationDragIndicator(.visible)
        }
        .onAppear { restoreDraft(for: peerId) }
        .onChange(of: peerId) { oldPeer, newPeer in
            // 同层级替换导航路径时本视图被复用承载另一会话：先收尾旧会话状态，再载入新草稿
            typingTask?.cancel()
            draftTask?.cancel()
            flushDraft(for: oldPeer)
            engine.setTyping(false, to: oldPeer)
            errorText = nil
            restoreDraft(for: newPeer)
        }
        .onChange(of: text) { _, value in
            if pendingRestore == value {
                pendingRestore = nil
                return
            }
            pendingRestore = nil
            updateTyping(value)
            scheduleDraftSave(value)
        }
        .onDisappear {
            typingTask?.cancel()
            draftTask?.cancel()
            flushDraft(for: peerId)
            sendTyping(false)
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
        .font(Theme.caption)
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

    private func sendPickedPhoto(_ item: PhotosPickerItem) async {
        errorText = nil
        do {
            guard let data = try await item.loadTransferable(type: Data.self) else {
                errorText = "无法读取所选照片"
                return
            }
            let ext = item.supportedContentTypes.first?.preferredFilenameExtension ?? "jpg"
            let dir = FileManager.default.temporaryDirectory.appendingPathComponent("EchoOutgoing", isDirectory: true)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let url = dir.appendingPathComponent("photo-\(Int(Date().timeIntervalSince1970)).\(ext)")
            try data.write(to: url, options: .atomic)
            defer { try? FileManager.default.removeItem(at: url) }
            _ = try await engine.sendAttachment(url, to: peerId)
        } catch {
            errorText = error.localizedDescription
        }
    }

    private func handleFileImport(_ result: Result<[URL], Error>) {
        errorText = nil
        switch result {
        case .failure(let error):
            errorText = error.localizedDescription
        case .success(let urls):
            Task { @MainActor in
                for url in urls {
                    // 沙箱外文件必须先开安全作用域，且要覆盖整个上传过程
                    let scoped = url.startAccessingSecurityScopedResource()
                    defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                    do {
                        _ = try await engine.sendAttachment(url, to: peerId)
                    } catch {
                        errorText = error.localizedDescription
                        break
                    }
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

/// 输入栏图标按钮的按压反馈：轻微缩小 + 变淡，松手回弹
private struct ComposerIconButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.86 : 1)
            .opacity(configuration.isPressed ? 0.55 : 1)
            .animation(.spring(response: 0.25, dampingFraction: 0.65), value: configuration.isPressed)
    }
}

/// 常用表情面板：点按插入到输入框（系统键盘自带完整表情）
private struct EmojiPickerSheet: View {
    let onPick: (String) -> Void
    @Environment(\.dismiss) private var dismiss

    private static let emojis: [String] = [
        "😀", "😄", "😂", "🤣", "😊", "😍", "🥰", "😘",
        "😎", "🤔", "🤨", "😅", "😉", "😴", "😭", "😢",
        "😡", "🥳", "🤯", "😳", "🫡", "🤗", "🙃", "😇",
        "👍", "👎", "👌", "👏", "🙏", "💪", "🤝", "✌️",
        "❤️", "🧡", "💛", "💚", "💙", "💜", "🔥", "✨",
        "🎉", "🎂", "☕️", "🍺", "🌹", "✅", "❌", "⚡️",
    ]

    private let columns = Array(repeating: GridItem(.flexible(), spacing: 4), count: 8)

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("常用表情")
                .font(Theme.caption)
                .foregroundStyle(.secondary)
            LazyVGrid(columns: columns, spacing: 6) {
                ForEach(Self.emojis, id: \.self) { emoji in
                    Button {
                        onPick(emoji)
                        dismiss()
                    } label: {
                        Text(emoji)
                            .font(.system(size: 26))
                            .frame(maxWidth: .infinity, minHeight: 38)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("表情 \(emoji)")
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 16)
        .padding(.top, 22)
    }
}

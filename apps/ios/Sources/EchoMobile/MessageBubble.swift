import SwiftUI
import UIKit
import EchoKit

struct MessageBubble: View {
    let engine: ChatEngine
    let message: StoredMessage
    let isFirstInGroup: Bool
    let isLastInGroup: Bool
    let onRetry: () -> Void

    private var isOutgoing: Bool { message.direction == .outgoing }

    var body: some View {
        HStack {
            if isOutgoing { Spacer(minLength: 56) }
            VStack(alignment: isOutgoing ? .trailing : .leading, spacing: 3) {
                content
                    .foregroundStyle(isOutgoing ? Color.white : Color.primary)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(bubbleFill, in: BubbleShape(direction: message.direction))
                    .contextMenu { bubbleMenu }
                    .accessibilityElement(children: .combine)
                    .accessibilityLabel("\(isOutgoing ? "我" : "对方")：\(message.payload.text ?? message.payload.preview)")
                if isLastInGroup {
                    metaRow
                }
            }
            if !isOutgoing { Spacer(minLength: 56) }
        }
    }

    @ViewBuilder
    private var bubbleMenu: some View {
        if let file = message.payload.file {
            Button {
                UIPasteboard.general.string = file.name
            } label: {
                Label("复制文件名", systemImage: "doc.on.doc")
            }
        } else {
            Button {
                UIPasteboard.general.string = message.payload.text ?? message.payload.preview
            } label: {
                Label("复制文本", systemImage: "doc.on.doc")
            }
        }
    }

    @ViewBuilder
    private var content: some View {
        if let text = message.payload.text {
            Text(text)
                .font(.system(size: 16))
                .fixedSize(horizontal: false, vertical: true)
        } else if let file = message.payload.file {
            if message.payload.kind == "image" {
                ImageAttachmentView(engine: engine, file: file)
            } else {
                FileAttachmentView(engine: engine, file: file)
            }
        } else {
            Text(message.payload.preview)
                .font(.system(size: 16))
                .italic()
                .opacity(0.85)
        }
    }

    private var bubbleFill: AnyShapeStyle {
        isOutgoing
            ? AnyShapeStyle(Color.accentColor)
            : AnyShapeStyle(Color(uiColor: .systemGray5))
    }

    private var isOffline: Bool {
        engine.phase == .reconnecting || engine.phase == .connecting
    }

    /// 组末气泡下方：发送状态 + 时间（11pt secondary）
    private var metaRow: some View {
        HStack(spacing: 5) {
            if isOutgoing { statusRow }
            Text(Theme.time(message.createdAt))
                .font(.system(size: 11))
                .monospacedDigit()
                .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private var statusRow: some View {
        switch message.status {
        case .pending:
            HStack(spacing: 4) {
                if isOffline {
                    Image(systemName: "wifi.exclamationmark")
                        .font(.system(size: 10, weight: .semibold))
                } else {
                    ProgressView().controlSize(.mini)
                }
                Text(isOffline ? "等待连接后发送…" : "发送中…")
                    .font(.system(size: 11))
            }
            .foregroundStyle(isOffline ? Color.orange : Color.secondary)
        case .failed:
            Button(action: onRetry) {
                Label("发送失败，点按重试", systemImage: "exclamationmark.circle.fill")
                    .font(.system(size: 11))
                    .foregroundStyle(.red)
            }
            .buttonStyle(.plain)
        case .sent:
            Text(message.readAt != nil ? "已读" : "已送达")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
        case .received:
            EmptyView()
        }
    }
}

enum AttachmentActions {
    /// 对方发来的文件名可能带路径分隔符，落盘前只取最后一段
    static func safeName(_ name: String) -> String {
        let last = (name as NSString).lastPathComponent
        return last.isEmpty || last == "." || last == ".." ? "attachment" : last
    }

    /// 解密后的明文落临时目录供 ShareLink 分享/存储；同一附件固定目录覆盖写，关闭预览即删
    static func writeTemporary(data: Data, id: String, name: String) -> URL? {
        let dir = directory(for: id)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent(safeName(name))
        guard (try? data.write(to: url, options: .atomic)) != nil else { return nil }
        return url
    }

    static func removeTemporary(id: String) {
        try? FileManager.default.removeItem(at: directory(for: id))
    }

    private static func directory(for id: String) -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("EchoAttachments/\(safeName(id))", isDirectory: true)
    }
}

struct ImageAttachmentView: View {
    let engine: ChatEngine
    let file: FileRef

    @State private var data: Data?
    @State private var image: UIImage?
    @State private var failed = false
    @State private var showPreview = false

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Group {
                if let image {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFit()
                        .frame(maxWidth: 220, maxHeight: 220)
                } else {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(Color.primary.opacity(0.08))
                        .frame(width: 180, height: 120)
                        .overlay {
                            if failed {
                                Image(systemName: "photo.badge.exclamationmark")
                                    .foregroundStyle(.secondary)
                            } else {
                                ProgressView()
                            }
                        }
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            .contentShape(Rectangle())
            .onTapGesture {
                if image != nil { showPreview = true }
            }
            .accessibilityLabel("图片 \(file.name)")
            .accessibilityAddTraits(.isButton)

            Text(file.name)
                .font(.system(size: 12))
                .lineLimit(1)
                .opacity(0.85)
        }
        .task(id: file.id) {
            if let loaded = try? await engine.attachmentData(for: file), let decoded = UIImage(data: loaded) {
                data = loaded
                image = decoded
            } else {
                failed = true
            }
        }
        .sheet(isPresented: $showPreview) {
            if let data {
                AttachmentPreviewSheet(id: file.id, name: file.name, data: data)
            }
        }
    }
}

struct FileAttachmentView: View {
    let engine: ChatEngine
    let file: FileRef

    @State private var loading = false
    @State private var data: Data?
    @State private var failed = false
    @State private var showPreview = false

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "doc.fill")
                .font(.system(size: 16))
            VStack(alignment: .leading, spacing: 1) {
                Text(file.name)
                    .font(.system(size: 15, weight: .medium))
                    .lineLimit(1)
                Text(Theme.byteCount(file.size))
                    .font(.system(size: 12))
                    .opacity(0.8)
            }
            if loading {
                ProgressView().controlSize(.small)
            } else if failed {
                Image(systemName: "exclamationmark.triangle")
                    .font(.system(size: 13))
            }
        }
        .contentShape(Rectangle())
        .onTapGesture { loadAndPreview() }
        .accessibilityLabel("文件 \(file.name)，\(Theme.byteCount(file.size))")
        .accessibilityAddTraits(.isButton)
        .sheet(isPresented: $showPreview) {
            if let data {
                AttachmentPreviewSheet(id: file.id, name: file.name, data: data)
            }
        }
    }

    private func loadAndPreview() {
        guard !loading else { return }
        if data != nil {
            showPreview = true
            return
        }
        loading = true
        failed = false
        Task { @MainActor in
            defer { loading = false }
            if let loaded = try? await engine.attachmentData(for: file) {
                data = loaded
                showPreview = true
            } else {
                failed = true
            }
        }
    }
}

/// 附件全屏预览：图片缩放适配，底部文件信息；右上角分享/存储（可存相册或「文件」）
struct AttachmentPreviewSheet: View {
    let id: String
    let name: String
    let data: Data
    @Environment(\.dismiss) private var dismiss
    @State private var fileURL: URL?

    var body: some View {
        NavigationStack {
            Group {
                if let image = UIImage(data: data) {
                    GeometryReader { geo in
                        Image(uiImage: image)
                            .resizable()
                            .scaledToFit()
                            .frame(width: geo.size.width, height: geo.size.height)
                    }
                    .background(Color.black)
                } else {
                    VStack(spacing: 12) {
                        Image(systemName: "doc.fill")
                            .font(.system(size: 44))
                            .foregroundStyle(.secondary)
                        Text(name)
                            .font(.headline)
                            .multilineTextAlignment(.center)
                        Text(Theme.byteCount(Int64(data.count)))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .padding(24)
                }
            }
            .navigationTitle(name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("关闭") { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    if let fileURL {
                        ShareLink(item: fileURL) {
                            Image(systemName: "square.and.arrow.up")
                        }
                        .accessibilityLabel("分享或存储")
                    }
                }
            }
        }
        .task {
            fileURL = AttachmentActions.writeTemporary(data: data, id: id, name: name)
        }
        .onDisappear {
            // 关闭预览即删掉明文副本，不在 tmp 里堆积
            AttachmentActions.removeTemporary(id: id)
        }
    }
}

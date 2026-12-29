import SwiftUI
import AppKit
import EchoKit

enum AttachmentActions {
    @MainActor
    static func open(engine: ChatEngine, file: FileRef) {
        Task { @MainActor in
            guard let data = try? await engine.attachmentData(for: file) else { return }
            let dir = FileManager.default.temporaryDirectory
                .appendingPathComponent("EchoAttachments/\(file.id)", isDirectory: true)
            try? FileManager.default.createDirectory(
                at: dir,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
            let url = dir.appendingPathComponent(safeName(file.name))
            guard (try? data.write(to: url, options: .atomic)) != nil else { return }
            NSWorkspace.shared.open(url)
        }
    }

    @MainActor
    static func saveAs(engine: ChatEngine, file: FileRef) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = safeName(file.name)
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task { @MainActor in
            guard let data = try? await engine.attachmentData(for: file) else { return }
            try? data.write(to: url, options: .atomic)
        }
    }

    /// 对方发来的文件名可能带路径分隔符，落盘前只取最后一段
    static func safeName(_ name: String) -> String {
        let last = (name as NSString).lastPathComponent
        return last.isEmpty || last == "." || last == ".." ? "attachment" : last
    }
}

struct ImageAttachmentView: View {
    let engine: ChatEngine
    let file: FileRef

    @State private var image: NSImage?
    @State private var failed = false

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Group {
                if let image {
                    Image(nsImage: image)
                        .resizable()
                        .scaledToFit()
                        .frame(maxWidth: 220, maxHeight: 220)
                } else {
                    RoundedRectangle(cornerRadius: Theme.radiusMedia, style: .continuous)
                        .fill(Color.primary.opacity(0.08))
                        .frame(width: 180, height: 120)
                        .overlay {
                            if failed {
                                Image(systemName: "photo.badge.exclamationmark")
                                    .foregroundStyle(.secondary)
                            } else {
                                ProgressView()
                                    .controlSize(.small)
                            }
                        }
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: Theme.radiusMedia, style: .continuous))
            .onTapGesture { AttachmentActions.open(engine: engine, file: file) }
            .help("点按打开图片")
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("图片 \(file.name)，点按打开")
            .accessibilityAddTraits(.isButton)

            Text(file.name)
                .font(Theme.caption)
                .lineLimit(1)
        }
        .task(id: file.id) {
            if let data = try? await engine.attachmentData(for: file), let loaded = NSImage(data: data) {
                image = loaded
            } else {
                failed = true
            }
        }
    }
}

struct FileAttachmentView: View {
    let engine: ChatEngine
    let file: FileRef

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "doc.fill")
                .font(.system(size: 15))
            VStack(alignment: .leading, spacing: 1) {
                Text(file.name)
                    .font(Theme.bodyMedium)
                    .lineLimit(1)
                Text(Theme.byteCount(file.size))
                    .font(Theme.caption)
            }
        }
        .onTapGesture { AttachmentActions.saveAs(engine: engine, file: file) }
        .help("点按另存为")
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("文件 \(file.name)，\(Theme.byteCount(file.size))，点按另存为")
        .accessibilityAddTraits(.isButton)
    }
}

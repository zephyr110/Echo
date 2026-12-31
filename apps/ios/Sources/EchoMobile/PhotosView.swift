import SwiftUI
import UIKit
import EchoKit

/// 相册：本机全部会话里的图片消息，3 列网格 + 点按全屏预览
struct PhotosView: View {
    let engine: ChatEngine

    private struct Photo: Identifiable {
        let message: StoredMessage
        let file: FileRef
        var id: String { "\(message.clientMsgId):\(file.id)" }
    }

    private struct PreviewFile: Identifiable {
        let file: FileRef
        var id: String { file.id }
    }

    @State private var previewFile: PreviewFile?

    private let columns = Array(repeating: GridItem(.flexible(), spacing: 3), count: 3)

    private var photos: [Photo] {
        engine.messagesByPeer.values
            .flatMap { $0 }
            .compactMap { message -> Photo? in
                guard message.payload.kind == "image", let file = message.payload.file else { return nil }
                return Photo(message: message, file: file)
            }
            .sorted { $0.message.createdAt > $1.message.createdAt }
    }

    var body: some View {
        Group {
            if photos.isEmpty {
                ContentUnavailableView {
                    Label("还没有图片", systemImage: "photo.on.rectangle")
                } description: {
                    Text("聊天里发送或收到的图片会出现在这里")
                }
            } else {
                ScrollView {
                    LazyVGrid(columns: columns, spacing: 3) {
                        ForEach(photos) { photo in
                            PhotoCell(engine: engine, photoId: photo.id, file: photo.file) {
                                previewFile = PreviewFile(file: photo.file)
                            }
                        }
                    }
                    .padding(.horizontal, 3)
                    .padding(.top, 3)
                }
                .background(Color(uiColor: .systemGroupedBackground))
            }
        }
        .navigationTitle("相册")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(item: $previewFile) { target in
            PhotoDetailView(engine: engine, file: target.file)
        }
    }
}

/// 网格单元：异步解密 + 缩略图降采样，点按看大图
private struct PhotoCell: View {
    let engine: ChatEngine
    let photoId: String
    let file: FileRef
    let onTap: () -> Void

    @State private var image: UIImage?
    @State private var failed = false

    var body: some View {
        Button(action: onTap) {
            Color.clear
                .aspectRatio(1, contentMode: .fit)
                .overlay {
                    if let image {
                        Image(uiImage: image)
                            .resizable()
                            .scaledToFill()
                    } else if failed {
                        Rectangle()
                            .fill(Color.primary.opacity(0.06))
                            .overlay {
                                Image(systemName: "photo.badge.exclamationmark")
                                    .foregroundStyle(.secondary)
                            }
                    } else {
                        Rectangle()
                            .fill(Color.primary.opacity(0.06))
                            .overlay {
                                ProgressView().controlSize(.small)
                            }
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("图片 \(file.name)")
        .task(id: photoId) {
            guard image == nil, !failed else { return }
            do {
                let data = try await engine.attachmentData(for: file)
                if let thumb = Self.thumbnail(from: data) {
                    image = thumb
                } else {
                    failed = true
                }
            } catch {
                failed = true
            }
        }
    }

    /// 网格只需要 ~130pt 的小图，按 420px 上限降采样避免整张解码占内存
    private static func thumbnail(from data: Data) -> UIImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else {
            return UIImage(data: data)
        }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: 420,
            kCGImageSourceCreateThumbnailWithTransform: true,
        ]
        if let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) {
            return UIImage(cgImage: cg)
        }
        return UIImage(data: data)
    }
}

/// 大图预览：等完整数据解密后复用 AttachmentPreviewSheet（带分享/存储）
private struct PhotoDetailView: View {
    let engine: ChatEngine
    let file: FileRef

    @State private var data: Data?
    @State private var failed = false

    var body: some View {
        Group {
            if let data {
                AttachmentPreviewSheet(id: file.id, name: file.name, data: data)
            } else if failed {
                VStack(spacing: 12) {
                    Image(systemName: "photo.badge.exclamationmark")
                        .font(.system(size: 36))
                        .foregroundStyle(.secondary)
                    Text("图片加载失败")
                        .font(Theme.secondary)
                        .foregroundStyle(.secondary)
                }
            } else {
                ProgressView().controlSize(.large)
            }
        }
        .task(id: file.id) {
            do {
                data = try await engine.attachmentData(for: file)
            } catch {
                failed = true
            }
        }
    }
}

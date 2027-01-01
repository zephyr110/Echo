import SwiftUI
import EchoKit

struct FilesView: View {
    let engine: ChatEngine
    var openChat: (String) -> Void

    private struct FileItem: Identifiable {
        let id: String
        let peerId: String
        let name: String
        let size: Int64
        let date: Int64
        let isImage: Bool
    }

    private var items: [FileItem] {
        var result: [FileItem] = []
        for (peerId, messages) in engine.messagesByPeer {
            for message in messages {
                guard let file = message.payload.file else { continue }
                result.append(FileItem(
                    id: message.clientMsgId,
                    peerId: peerId,
                    name: file.name,
                    size: file.size,
                    date: message.createdAt,
                    isImage: message.payload.kind == "image"
                ))
            }
        }
        return result.sorted { $0.date > $1.date }
    }

    var body: some View {
        List {
            if !items.isEmpty {
                Section {
                    ForEach(items) { item in
                        fileRow(item)
                    }
                } header: {
                    Text("全部文件（\(items.count)）").cardEdgeAligned()
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("文件")
        .overlay {
            if items.isEmpty {
                ContentUnavailableView {
                    Label("暂无文件", systemImage: "folder")
                } description: {
                    Text("图片和文件消息会显示在这里")
                }
            }
        }
    }

    private func fileRow(_ item: FileItem) -> some View {
        let tint: Color = item.isImage ? .teal : .orange
        return Button {
            openChat(item.peerId)
        } label: {
            HStack(spacing: 12) {
                Image(systemName: item.isImage ? "photo.fill" : "doc.fill")
                    .font(.system(size: 17, weight: .medium))
                    .foregroundStyle(tint)
                    .frame(width: 44, height: 44)
                    .background(tint.opacity(0.14), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                VStack(alignment: .leading, spacing: 3) {
                    Text(item.name)
                        .font(Theme.rowTitle)
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Text("\(peerName(item.peerId)) · \(Theme.byteCount(item.size)) · \(Theme.conversationTimestamp(item.date))")
                        .font(Theme.secondary)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .padding(.vertical, 6)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func peerName(_ id: String) -> String {
        engine.displayName(for: id)
    }
}

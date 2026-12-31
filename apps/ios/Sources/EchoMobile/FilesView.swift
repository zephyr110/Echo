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
            ForEach(items) { item in
                Button {
                    openChat(item.peerId)
                } label: {
                    HStack(spacing: 14) {
                        Image(systemName: item.isImage ? "photo" : "doc.fill")
                            .font(.system(size: 16))
                            .foregroundStyle(Color.accentColor)
                            .frame(width: 40, height: 40)
                            .background(Theme.fillSubtle, in: RoundedRectangle(cornerRadius: Theme.radiusMedia, style: .continuous))
                        VStack(alignment: .leading, spacing: 4) {
                            Text(item.name)
                                .font(Theme.listTitle)
                                .lineLimit(1)
                            Text("\(peerName(item.peerId)) · \(Theme.byteCount(item.size)) · \(Theme.conversationTimestamp(item.date))")
                                .font(Theme.secondary)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(.vertical, 8)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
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

    private func peerName(_ id: String) -> String {
        engine.contacts.first { $0.id == id }?.displayName ?? String(id.prefix(8))
    }
}

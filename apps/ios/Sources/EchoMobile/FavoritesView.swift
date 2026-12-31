import SwiftUI
import EchoKit

/// 收藏：本机收藏的消息（文本 / 图片 / 文件）；点按跳回原会话，左滑取消收藏
struct FavoritesView: View {
    let engine: ChatEngine
    var openChat: (String) -> Void = { _ in }

    var body: some View {
        List {
            Section {
                ForEach(engine.favorites) { item in
                    favoriteRow(item)
                }
            } header: {
                if !engine.favorites.isEmpty {
                    Text("共 \(engine.favorites.count) 条").cardEdgeAligned()
                }
            } footer: {
                if !engine.favorites.isEmpty {
                    Text("收藏只保存在本机；左滑可取消收藏。").cardEdgeAligned()
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("收藏")
        .navigationBarTitleDisplayMode(.inline)
        .overlay {
            if engine.favorites.isEmpty {
                ContentUnavailableView {
                    Label("还没有收藏", systemImage: "star")
                } description: {
                    Text("长按消息选择「收藏」，重要的消息会留在这里")
                }
            }
        }
    }

    private func favoriteRow(_ item: FavoriteItem) -> some View {
        Button {
            openChat(item.peerId)
        } label: {
            HStack(spacing: 12) {
                peerAvatar(item.peerId)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(engine.displayName(for: item.peerId))
                            .font(Theme.rowTitle)
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                        Spacer(minLength: 4)
                        Text(Theme.conversationTimestamp(item.createdAt))
                            .font(Theme.caption)
                            .foregroundStyle(.secondary)
                    }
                    Text(previewText(item))
                        .font(Theme.preview)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
            }
            .padding(.vertical, 4)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .swipeActions(edge: .trailing, allowsFullSwipe: true) {
            Button(role: .destructive) {
                engine.unfavorite(clientMsgId: item.clientMsgId)
            } label: {
                Label("取消收藏", systemImage: "star.slash")
            }
        }
        .contextMenu {
            Button(role: .destructive) {
                engine.unfavorite(clientMsgId: item.clientMsgId)
            } label: {
                Label("取消收藏", systemImage: "star.slash")
            }
        }
    }

    private func previewText(_ item: FavoriteItem) -> String {
        let sender: String
        if item.direction == .outgoing {
            sender = "我"
        } else if EchoProtocol.isGroupID(item.peerId) {
            sender = engine.memberName(for: item.senderId ?? item.peerId)
        } else {
            sender = engine.displayName(for: item.peerId)
        }
        return "\(sender)：\(item.payload.preview)"
    }

    @ViewBuilder
    private func peerAvatar(_ peerId: String) -> some View {
        if EchoProtocol.isGroupID(peerId) {
            GroupAvatarView(members: engine.groups.first { $0.id == peerId }?.members ?? [], size: 40)
        } else {
            let contact = engine.contacts.first { $0.id == peerId }
            AvatarView(name: contact?.displayName ?? peerId, id: peerId, avatar: contact?.avatar, size: 40)
        }
    }
}

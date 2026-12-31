import SwiftUI
import EchoKit

/// 我的群聊（群管理）：全部 / 未读 / 常用过滤，按最近活跃或群名排序
struct GroupListView: View {
    let engine: ChatEngine
    var openChat: (String) -> Void = { _ in }

    private enum Filter: String, CaseIterable, Identifiable {
        case all = "全部"
        case unread = "未读"
        case common = "常用"

        var id: String { rawValue }
    }

    private enum SortOrder {
        case activity
        case name
    }

    private struct Row: Identifiable {
        let group: GroupDto
        let summary: ConversationSummary?

        var id: String { group.id }
        var unread: Int { summary?.unreadCount ?? 0 }
        var lastActivity: Int64 { summary?.lastActivityAt ?? group.updatedAt }
    }

    @State private var filter: Filter = .all
    @State private var sort: SortOrder = .activity

    var body: some View {
        VStack(spacing: 0) {
            Picker("筛选", selection: $filter) {
                ForEach(Filter.allCases) { item in
                    Text(item.rawValue).tag(item)
                }
            }
            .pickerStyle(.segmented)
            .padding(.horizontal, 16)
            .padding(.top, 4)
            .padding(.bottom, 8)

            List {
                Section {
                    ForEach(rows) { row in
                        groupRow(row)
                    }
                } header: {
                    header
                }
            }
            .listStyle(.insetGrouped)
            .overlay {
                if rows.isEmpty {
                    ContentUnavailableView {
                        Label(emptyTitle, systemImage: "person.3")
                    } description: {
                        Text(emptyDescription)
                    }
                }
            }
        }
        .background(Color(uiColor: .systemGroupedBackground))
        .navigationTitle("我的群聊")
        .navigationBarTitleDisplayMode(.inline)
    }

    private var rows: [Row] {
        let summaries = Dictionary(uniqueKeysWithValues: engine.conversations.map { ($0.peerId, $0) })
        var rows = engine.groups.map { Row(group: $0, summary: summaries[$0.id]) }
        switch filter {
        case .all:
            break
        case .unread:
            rows = rows.filter { $0.unread > 0 }
        case .common:
            rows = rows.filter { engine.isPinned($0.id) }
        }
        switch sort {
        case .activity:
            rows.sort { $0.lastActivity > $1.lastActivity }
        case .name:
            rows.sort {
                let lhs = engine.displayName(for: $0.id)
                let rhs = engine.displayName(for: $1.id)
                return lhs.localizedStandardCompare(rhs) == .orderedAscending
            }
        }
        return rows
    }

    private var header: some View {
        HStack {
            Text("共 \(rows.count) 个群")
                .font(Theme.captionMedium)
                .foregroundStyle(.secondary)
            Spacer()
            Menu {
                Button {
                    sort = .activity
                } label: {
                    Label("按最近活跃", systemImage: sort == .activity ? "checkmark" : "arrow.up.arrow.down")
                }
                Button {
                    sort = .name
                } label: {
                    Label("按群名", systemImage: sort == .name ? "checkmark" : "textformat.abc")
                }
            } label: {
                HStack(spacing: 3) {
                    Text(sort == .activity ? "按最近活跃" : "按群名")
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.system(size: 10, weight: .semibold))
                }
                .font(Theme.captionMedium)
                .foregroundStyle(.secondary)
            }
            .tint(.secondary)
        }
        .padding(.leading, -20)
        .padding(.trailing, -20)
    }

    private var emptyTitle: String {
        switch filter {
        case .all: return "还没有群聊"
        case .unread: return "没有未读群聊"
        case .common: return "没有置顶的群聊"
        }
    }

    private var emptyDescription: String {
        switch filter {
        case .all: return "在「聊天」右上角「+」里可以发起群聊。"
        case .unread: return "所有群聊消息都看过了。"
        case .common: return "长按会话选择「置顶聊天」后，会出现在这里。"
        }
    }

    private func preview(_ row: Row) -> String {
        guard let last = row.summary?.lastMessage else { return "暂无消息" }
        if last.direction == .outgoing {
            return "我：" + last.payload.preview
        }
        let sender = engine.memberName(for: last.senderId ?? row.group.id)
        return "\(sender)：" + last.payload.preview
    }

    private func groupRow(_ row: Row) -> some View {
        let name = engine.displayName(for: row.group.id)
        return Button {
            openChat(row.group.id)
        } label: {
            HStack(spacing: 12) {
                GroupAvatarView(members: row.group.members, size: 48)
                VStack(alignment: .leading, spacing: 3) {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text("\(name) (\(row.group.members.count))")
                            .font(row.unread > 0 ? Theme.rowTitle : Theme.body)
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                        Spacer(minLength: 4)
                        if engine.isPinned(row.group.id) {
                            Image(systemName: "pin.fill")
                                .font(Theme.meta)
                                .foregroundStyle(.tertiary)
                                .rotationEffect(.degrees(45))
                                .accessibilityHidden(true)
                        }
                    }
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text("上次：" + preview(row))
                            .font(Theme.preview)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                        Spacer(minLength: 4)
                        if engine.isMuted(row.group.id) {
                            Image(systemName: "bell.slash.fill")
                                .font(Theme.meta)
                                .foregroundStyle(.tertiary)
                                .accessibilityLabel("消息免打扰")
                        }
                        if row.unread > 0 {
                            UnreadBadge(count: row.unread)
                        }
                        Image(systemName: "chevron.right")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(.tertiary)
                    }
                }
            }
            .padding(.vertical, 6)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contextMenu {
            let pinned = engine.isPinned(row.group.id)
            let muted = engine.isMuted(row.group.id)
            Button {
                engine.setPinned(!pinned, for: row.group.id)
            } label: {
                Label(pinned ? "取消置顶" : "置顶聊天", systemImage: pinned ? "pin.slash" : "pin")
            }
            Button {
                engine.setMuted(!muted, for: row.group.id)
            } label: {
                Label(muted ? "取消消息免打扰" : "消息免打扰", systemImage: muted ? "bell" : "bell.slash")
            }
            if row.unread > 0 {
                Button {
                    Task { await engine.markRead(peerId: row.group.id) }
                } label: {
                    Label("标为已读", systemImage: "checkmark.circle")
                }
            }
        }
    }
}

import XCTest
@testable import EchoKit

final class IntegrationTests: ServerTestCase {
    @MainActor
    func testEncryptedConversationThroughLocalServer() async throws {
        let server = try await startServer()
        let aliceDir = try makeTempDir("alice")
        let bobDir = try makeTempDir("bob")
        let alice = try makeEngine(server: server, label: "alice", dataDir: aliceDir)
        let bob = try makeEngine(server: server, label: "bob", dataDir: bobDir)
        try await alice.register(username: "alice", password: "secret1", displayName: "Alice")
        try await bob.register(username: "bob", password: "secret1", displayName: "Bob")
        XCTAssertEqual(alice.phase, .synced)
        XCTAssertEqual(bob.phase, .synced)
        let aliceId = try XCTUnwrap(alice.me?.id)
        let bobId = try XCTUnwrap(bob.me?.id)

        _ = try await alice.addContact(userId: bobId)
        try await waitUntil { bob.contacts.contains { $0.id == aliceId } }

        let text = "INTEGRATION-SECRET-MARKER-55aa 你好 Bob"
        let sent = try await alice.sendText(text, to: bobId)
        XCTAssertEqual(sent.status, .sent)
        XCTAssertNotNil(sent.serverId)
        XCTAssertEqual(alice.messagesByPeer[bobId]?.last?.payload.text, text)

        try await waitUntil { bob.messagesByPeer[aliceId]?.last?.payload.text == text }
        XCTAssertEqual(bob.conversations.first { $0.peerId == aliceId }?.unreadCount, 1)

        let reply = "REPLY-SECRET-MARKER-66bb 收到"
        let bobSent = try await bob.sendText(reply, to: aliceId)
        XCTAssertEqual(bobSent.status, .sent)
        try await waitUntil { alice.messagesByPeer[bobId]?.last?.payload.text == reply }

        await bob.markRead(peerId: aliceId)
        try await waitUntil {
            bob.messagesByPeer[aliceId]?.first { $0.direction == .incoming }?.readAt != nil
        }
        try await waitUntil {
            alice.messagesByPeer[bobId]?.first { $0.direction == .outgoing }?.readAt != nil
        }

        // 第二轮普通 olm 消息（已建立会话，走 type 1）
        let text2 = "SECOND-ROUND-77cc"
        _ = try await alice.sendText(text2, to: bobId)
        try await waitUntil { bob.messagesByPeer[aliceId]?.last?.payload.text == text2 }

        let serverBytes = readAllBytes(in: server.dataDir)
        for marker in [text, reply, text2] {
            XCTAssertFalse(serverBytes.containsBytes(Data(marker.utf8)), "服务端数据目录泄漏明文: \(marker)")
        }
        for marker in [text, reply, text2] {
            XCTAssertFalse(readAllBytes(in: bobDir).containsBytes(Data(marker.utf8)), "Bob 本地库泄漏明文: \(marker)")
            XCTAssertFalse(readAllBytes(in: aliceDir).containsBytes(Data(marker.utf8)), "Alice 本地库泄漏明文: \(marker)")
        }

        await alice.logout()
        await bob.logout()
    }

    @MainActor
    func testRegisterLoginSearchAndContacts() async throws {
        let server = try await startServer()
        let carol = try makeEngine(server: server, label: "carol")
        try await carol.register(username: "carol", password: "secret1")
        let dave = try makeEngine(server: server, label: "dave")
        try await dave.register(username: "dave", password: "secret1", displayName: "Dave")

        let found = try await carol.searchUsers("dav")
        XCTAssertEqual(found.map(\.username), ["dave"])
        let daveId = try XCTUnwrap(found.first?.id)
        let contact = try await carol.addContact(userId: daveId)
        XCTAssertEqual(contact.username, "dave")
        XCTAssertTrue(carol.contacts.contains { $0.id == daveId })

        try await carol.removeContact(userId: daveId)
        XCTAssertFalse(carol.contacts.contains { $0.id == daveId })

        // 另一台设备登录已有账号
        let carol2 = try makeEngine(server: server, label: "carol2")
        try await carol2.login(username: "carol", password: "secret1")
        XCTAssertEqual(carol2.phase, .synced)
        XCTAssertEqual(carol2.me?.username, "carol")

        await carol.logout()
        await dave.logout()
        await carol2.logout()
    }

    @MainActor
    func testGroupChatFanOutRenameLeaveAndRemoveThroughLocalServer() async throws {
        let server = try await startServer()
        let alice = try makeEngine(server: server, label: "alice")
        let bob = try makeEngine(server: server, label: "bob")
        let carol = try makeEngine(server: server, label: "carol")
        try await alice.register(username: "alice", password: "secret1", displayName: "Alice")
        try await bob.register(username: "bob", password: "secret1", displayName: "Bob")
        try await carol.register(username: "carol", password: "secret1", displayName: "Carol")
        let aliceId = try XCTUnwrap(alice.me?.id)
        let bobId = try XCTUnwrap(bob.me?.id)
        let carolId = try XCTUnwrap(carol.me?.id)

        // 三人不是好友也能建群：keys.fetch 对同群成员放开
        let group = try await alice.createGroup(name: "周末小聚", memberIds: [bobId, carolId])
        let gid = group.id
        XCTAssertTrue(gid.hasPrefix("g_"))
        XCTAssertEqual(alice.groups.map(\.id), [gid])
        XCTAssertEqual(alice.displayName(for: gid), "周末小聚")
        // 刚建、尚无消息的群也要在会话列表里
        XCTAssertNotNil(alice.conversations.first { $0.peerId == gid })
        try await waitUntil { bob.groups.contains { $0.id == gid } }
        try await waitUntil { carol.groups.contains { $0.id == gid } }
        XCTAssertEqual(bob.conversations.first { $0.peerId == gid }?.unreadCount, 0)

        let text = "GROUP-SECRET-MARKER-11aa 大家好"
        let sent = try await alice.sendText(text, to: gid)
        XCTAssertEqual(sent.status, .sent)
        XCTAssertEqual(alice.messagesByPeer[gid]?.last?.payload.text, text)
        try await waitUntil { bob.messagesByPeer[gid]?.last?.payload.text == text }
        try await waitUntil { carol.messagesByPeer[gid]?.last?.payload.text == text }
        XCTAssertEqual(bob.messagesByPeer[gid]?.last?.senderId, aliceId)
        XCTAssertEqual(bob.messagesByPeer[gid]?.last?.peerId, gid)
        XCTAssertEqual(bob.conversations.first { $0.peerId == gid }?.unreadCount, 1)

        // 群内已读只标本地，不发已读回执
        await bob.markRead(peerId: gid)
        XCTAssertEqual(bob.conversations.first { $0.peerId == gid }?.unreadCount, 0)

        // 回复：Bob 与 Carol 尚无直接会话，扇出时（回 Alice 用已有 olm 会话，回 Carol 走 prekey）
        let reply = "GROUP-REPLY-MARKER-22bb 收到"
        let bobSent = try await bob.sendText(reply, to: gid)
        XCTAssertEqual(bobSent.status, .sent)
        try await waitUntil { alice.messagesByPeer[gid]?.last?.payload.text == reply }
        try await waitUntil { carol.messagesByPeer[gid]?.last?.payload.text == reply }
        XCTAssertEqual(alice.messagesByPeer[gid]?.last?.senderId, bobId)
        XCTAssertEqual(carol.messagesByPeer[gid]?.last?.senderId, bobId)
        XCTAssertEqual(carol.conversations.first { $0.peerId == gid }?.unreadCount, 2)

        let serverBytes = readAllBytes(in: server.dataDir)
        for marker in [text, reply] {
            XCTAssertFalse(serverBytes.containsBytes(Data(marker.utf8)), "服务端数据目录泄漏明文: \(marker)")
        }

        // 普通成员也能改名，成员端同步到新名字
        try await bob.renameGroup(gid, name: "改名小聚")
        try await waitUntil { alice.displayName(for: gid) == "改名小聚" }
        try await waitUntil { alice.groups.first { $0.id == gid }?.name == "改名小聚" }

        // Carol 退群：本地群与消息清掉，其余成员看到少一人
        try await carol.leaveGroup(gid)
        XCTAssertTrue(carol.groups.isEmpty)
        XCTAssertNil(carol.messagesByPeer[gid])
        XCTAssertFalse(carol.conversations.contains { $0.peerId == gid })
        try await waitUntil { alice.groups.first { $0.id == gid }?.members.count == 2 }
        XCTAssertFalse(alice.groups.first { $0.id == gid }?.members.contains { $0.id == carolId } ?? true)

        // 群主把 Bob 移出：Bob 本地群与消息清掉
        try await alice.removeGroupMember(gid, userId: bobId)
        try await waitUntil { bob.groups.isEmpty }
        XCTAssertNil(bob.messagesByPeer[gid])
        XCTAssertFalse(bob.conversations.contains { $0.peerId == gid })
        try await waitUntil { alice.groups.first { $0.id == gid }?.members.map(\.id) == [aliceId] }

        await alice.logout()
        await bob.logout()
        await carol.logout()
    }
}

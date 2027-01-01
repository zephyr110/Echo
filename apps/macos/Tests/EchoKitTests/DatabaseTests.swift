import XCTest
@testable import EchoKit

final class DatabaseTests: XCTestCase {
    private func openDB(_ dir: URL) throws -> EchoDB {
        let key = try AESGCMBox.randomBytes(32)
        return try EchoDB(path: dir.appendingPathComponent("echo.sqlite").path, key: key)
    }

    func testAccountPickleEncryptedAtRest() throws {
        let dir = try makeTempDir("db")
        let db = try openDB(dir)
        let account = StoredAccount(
            identityKey: "identity-key-public",
            signingKey: "signing-key-public",
            pickle: .object(["secret": .string("PICKLE-SECRET-MARKER-7712")])
        )
        try db.saveAccount(account)
        XCTAssertEqual(try db.loadAccount(), account)
        db.close()
        let raw = readAllBytes(in: dir)
        XCTAssertTrue(raw.containsBytes(Data("identity-key-public".utf8)))
        XCTAssertFalse(raw.containsBytes(Data("PICKLE-SECRET-MARKER-7712".utf8)))
    }

    func testMessagesRoundTripUnreadAndSummary() throws {
        let dir = try makeTempDir("db")
        let key = try AESGCMBox.randomBytes(32)
        let db = try EchoDB(path: dir.appendingPathComponent("echo.sqlite").path, key: key)
        let incoming = StoredMessage(
            clientMsgId: "m1", serverId: 10, peerId: "bob", direction: .incoming,
            payload: .makeText("SECRET-INCOMING-91"), status: .received, createdAt: 1000
        )
        let outgoing = StoredMessage(
            clientMsgId: "m2", serverId: 11, peerId: "bob", direction: .outgoing,
            payload: .makeText("plain-outgoing"), status: .sent, createdAt: 2000
        )
        let pending = StoredMessage(
            clientMsgId: "m3", peerId: "bob", direction: .outgoing,
            payload: .makeText("pending"), status: .pending, createdAt: 3000
        )
        let id1 = try db.insertMessage(incoming)
        XCTAssertGreaterThan(id1, 0)
        _ = try db.insertMessage(outgoing)
        _ = try db.insertMessage(pending)
        XCTAssertEqual(try db.insertMessage(incoming), id1, "重复写入应幂等")

        let messages = try db.messages(peerId: "bob")
        XCTAssertEqual(messages.map(\.clientMsgId), ["m1", "m2", "m3"])
        XCTAssertEqual(messages[0].payload.text, "SECRET-INCOMING-91")
        XCTAssertEqual(try db.unreadCount(peerId: "bob"), 1)
        XCTAssertEqual(try db.unreadMaxServerId(peerId: "bob"), 10)

        let updated = try db.markIncomingRead(peerId: "bob", upToServerId: 10, now: 5000)
        XCTAssertEqual(updated, 1)
        XCTAssertEqual(try db.unreadCount(peerId: "bob"), 0)
        XCTAssertEqual(try db.messages(peerId: "bob")[0].readAt, 5000)

        let summaries = try db.conversationSummaries()
        XCTAssertEqual(summaries.count, 1)
        XCTAssertEqual(summaries[0].peerId, "bob")
        XCTAssertEqual(summaries[0].lastMessage?.clientMsgId, "m3")

        try db.updateMessage(clientMsgId: "m3", status: .sent, serverId: 12, createdAt: 3100)
        let sent = try db.message(clientMsgId: "m3")
        XCTAssertEqual(sent?.status, .sent)
        XCTAssertEqual(sent?.serverId, 12)
        XCTAssertEqual(try db.maxServerId(), 12)
        db.close()

        let raw = readAllBytes(in: dir)
        XCTAssertFalse(raw.containsBytes(Data("SECRET-INCOMING-91".utf8)))
        XCTAssertFalse(raw.containsBytes(Data("plain-outgoing".utf8)))
    }

    func testContactsAndSessionsRoundTrip() throws {
        let dir = try makeTempDir("db")
        let key = try AESGCMBox.randomBytes(32)
        let db = try EchoDB(path: dir.appendingPathComponent("echo.sqlite").path, key: key)
        let user = UserPublic(id: "u1", username: "bob", displayName: "Bob", avatar: nil, signature: nil, online: false)
        try db.upsertContact(user)
        try db.setContactIdentityKey(userId: "u1", identityKey: "IDKEY-1")
        try db.setOnline(userId: "u1", online: true)
        let contacts = try db.contacts()
        XCTAssertEqual(contacts.count, 1)
        XCTAssertTrue(contacts[0].online)
        XCTAssertEqual(try db.contactIdentityKey(userId: "u1"), "IDKEY-1")
        XCTAssertNil(try db.contactIdentityKey(userId: "nobody"))
        // 先收到密钥、后加联系人（或尚无资料）也要能写入身份码；身份码存独立表，不能在联系人里插空白行
        try db.setContactIdentityKey(userId: "ghost", identityKey: "IDKEY-G")
        XCTAssertEqual(try db.contactIdentityKey(userId: "ghost"), "IDKEY-G")
        XCTAssertFalse(try db.contacts().contains { $0.id == "ghost" })
        XCTAssertTrue(try db.contacts().contains { $0.id == "u1" && $0.username == "bob" && $0.displayName == "Bob" })

        let pickle = JSONValue.object(["session": .string("SESSION-SECRET-42")])
        try db.saveSession(peerId: "u1", pickle: pickle)
        XCTAssertEqual(try db.loadSession(peerId: "u1"), pickle)
        try db.deleteSession(peerId: "u1")
        XCTAssertNil(try db.loadSession(peerId: "u1"))
        try db.removeContact(userId: "u1")
        try db.removeContact(userId: "ghost")
        XCTAssertTrue(try db.contacts().isEmpty)
        db.close()
        let raw = readAllBytes(in: dir)
        XCTAssertFalse(raw.containsBytes(Data("SESSION-SECRET-42".utf8)))
    }

    func testContactRemarkPersistsAcrossUpsertAndSortsFirst() throws {
        let dir = try makeTempDir("db")
        let db = try openDB(dir)
        try db.upsertContact(UserPublic(id: "u1", username: "bob", displayName: "Bob"))
        try db.upsertContact(UserPublic(id: "u2", username: "carol", displayName: "Carol"))
        try db.setContactRemark(userId: "u1", remark: "老友")
        XCTAssertEqual(try db.contactRemarks(), ["u1": "老友"])
        // 联系人资料刷新不覆盖本地备注
        try db.upsertContact(UserPublic(id: "u1", username: "bob", displayName: "Bob New"))
        XCTAssertEqual(try db.contactRemarks()["u1"], "老友")
        // 排序按显示名：备注「老友」排在 Carol 之后
        XCTAssertEqual(try db.contacts().map(\.id), ["u2", "u1"])
        try db.setContactRemark(userId: "u1", remark: nil)
        XCTAssertNil(try db.contactRemarks()["u1"])
        XCTAssertEqual(try db.contacts().map(\.id), ["u1", "u2"])
        db.close()
    }

    func testSettingsAndDrafts() throws {
        let dir = try makeTempDir("db")
        let db = try openDB(dir)
        XCTAssertNil(try db.setting("theme"))
        try db.setSetting("theme", "dark")
        XCTAssertEqual(try db.setting("theme"), "dark")
        try db.setSetting("theme", "light")
        XCTAssertEqual(try db.setting("theme"), "light")
        XCTAssertNil(try db.draft(peerId: "u1"))
        XCTAssertTrue(try db.allDrafts().isEmpty)
        try db.setDraft(peerId: "u1", text: "写了一半")
        XCTAssertEqual(try db.draft(peerId: "u1"), "写了一半")
        XCTAssertEqual(try db.allDrafts(), ["u1": "写了一半"])
        try db.setDraft(peerId: "u2", text: "另一条草稿")
        XCTAssertEqual(try db.allDrafts(), ["u1": "写了一半", "u2": "另一条草稿"])
        try db.setDraft(peerId: "u1", text: nil)
        XCTAssertNil(try db.draft(peerId: "u1"))
        XCTAssertEqual(try db.allDrafts(), ["u2": "另一条草稿"])
        db.close()
    }

    func testPendingOutgoingMessagesOrderedByWrite() throws {
        let dir = try makeTempDir("db")
        let db = try openDB(dir)
        _ = try db.insertMessage(StoredMessage(
            clientMsgId: "p2", peerId: "bob", direction: .outgoing,
            payload: .makeText("second"), status: .pending, createdAt: 20
        ))
        _ = try db.insertMessage(StoredMessage(
            clientMsgId: "p1", peerId: "bob", direction: .outgoing,
            payload: .makeText("first"), status: .pending, createdAt: 10
        ))
        _ = try db.insertMessage(StoredMessage(
            clientMsgId: "s1", serverId: 1, peerId: "bob", direction: .outgoing,
            payload: .makeText("sent"), status: .sent, createdAt: 5
        ))
        _ = try db.insertMessage(StoredMessage(
            clientMsgId: "f1", peerId: "bob", direction: .outgoing,
            payload: .makeText("failed"), status: .failed, createdAt: 1
        ))
        _ = try db.insertMessage(StoredMessage(
            clientMsgId: "in1", serverId: 2, peerId: "bob", direction: .incoming,
            payload: .makeText("incoming"), status: .received, createdAt: 2
        ))

        XCTAssertEqual(try db.pendingOutgoingMessages().map(\.clientMsgId), ["p1", "p2"])
        try db.updateMessage(clientMsgId: "p1", status: .sent, serverId: 9, createdAt: 30)
        XCTAssertEqual(try db.pendingOutgoingMessages().map(\.clientMsgId), ["p2"])
        db.close()
    }

    func testSearchMessagesMatchesTextAndFileNames() throws {
        let dir = try makeTempDir("db")
        let db = try openDB(dir)
        _ = try db.insertMessage(StoredMessage(
            clientMsgId: "s1", serverId: 1, peerId: "bob", direction: .incoming,
            payload: .makeText("项目 Alpha 进度同步"), status: .received, createdAt: 1000
        ))
        let fileRef = FileRef(id: "f1", key: "k", nonce: "n", name: "beta-report.pdf", mime: "application/pdf", size: 12)
        _ = try db.insertMessage(StoredMessage(
            clientMsgId: "s2", serverId: 2, peerId: "bob", direction: .outgoing,
            payload: .makeFile(fileRef), status: .sent, createdAt: 2000
        ))
        _ = try db.insertMessage(StoredMessage(
            clientMsgId: "s3", serverId: 3, peerId: "carol", direction: .incoming,
            payload: .makeText("gamma"), status: .received, createdAt: 3000
        ))

        XCTAssertEqual(try db.searchMessages(query: "alpha").map(\.clientMsgId), ["s1"])
        XCTAssertEqual(try db.searchMessages(query: "项目").map(\.clientMsgId), ["s1"])
        XCTAssertEqual(try db.searchMessages(query: "BETA").map(\.clientMsgId), ["s2"])
        XCTAssertEqual(try db.searchMessages(query: "a").map(\.clientMsgId), ["s3", "s2", "s1"])
        XCTAssertEqual(try db.searchMessages(query: "a", limit: 2).map(\.clientMsgId), ["s3", "s2"])
        XCTAssertTrue(try db.searchMessages(query: "zzz").isEmpty)
        XCTAssertTrue(try db.searchMessages(query: "   ").isEmpty)
        db.close()
    }

    func testWipeClearsUserData() throws {
        let dir = try makeTempDir("db")
        let db = try openDB(dir)
        try db.saveAccount(StoredAccount(identityKey: "k", signingKey: "s", pickle: .object([:])))
        try db.setSetting("owner_user_id", "u1")
        try db.insertMessage(StoredMessage(clientMsgId: "m", serverId: 1, peerId: "u", direction: .incoming, payload: .makeText("hi"), status: .received, createdAt: 1))
        try db.wipe()
        XCTAssertNil(try db.loadAccount())
        XCTAssertNil(try db.setting("owner_user_id"))
        XCTAssertTrue(try db.messages(peerId: "u").isEmpty)
        db.close()
    }

    func testClearUserDataKeepsIdentityAndWipesAccountTables() throws {
        let dir = try makeTempDir("db")
        let db = try openDB(dir)
        let account = StoredAccount(identityKey: "k", signingKey: "s", pickle: .object(["p": .string("P")]))
        try db.saveAccount(account)
        try db.setSetting("owner_user_id", "u1")
        try db.setSyncCursor(42)
        try db.upsertContact(UserPublic(id: "u1", username: "bob", displayName: "Bob"))
        try db.setContactIdentityKey(userId: "u1", identityKey: "IDKEY-1")
        try db.saveSession(peerId: "u1", pickle: .object([:]))
        try db.setDraft(peerId: "u1", text: "草稿")
        _ = try db.insertMessage(StoredMessage(clientMsgId: "m", serverId: 1, peerId: "u1", direction: .incoming, payload: .makeText("hi"), status: .received, createdAt: 1))
        try db.upsertGroup(GroupDto(
            id: "g_1", name: "群", ownerId: "u1",
            members: [UserPublic(id: "u1", username: "bob", displayName: "Bob")],
            createdAt: 1, updatedAt: 1
        ))

        try db.clearUserData()
        XCTAssertEqual(try db.loadAccount(), account)
        XCTAssertEqual(try db.setting("owner_user_id"), "u1")
        XCTAssertEqual(try db.syncCursor(), 0)
        XCTAssertTrue(try db.contacts().isEmpty)
        XCTAssertTrue(try db.groups().isEmpty)
        XCTAssertNil(try db.contactIdentityKey(userId: "u1"))
        XCTAssertNil(try db.loadSession(peerId: "u1"))
        XCTAssertNil(try db.draft(peerId: "u1"))
        XCTAssertTrue(try db.messages(peerId: "u1").isEmpty)
        db.close()
    }

    func testGroupsRoundTripOverwriteAndSyncPrune() throws {
        let dir = try makeTempDir("db")
        let db = try openDB(dir)
        let alice = UserPublic(id: "u1", username: "alice", displayName: "Alice")
        let bob = UserPublic(id: "u2", username: "bob", displayName: "Bob", online: true)
        let carol = UserPublic(id: "u3", username: "carol", displayName: "Carol")
        let g1 = GroupDto(id: "g_1", name: "周末小聚", ownerId: "u1", members: [alice, bob, carol], createdAt: 100, updatedAt: 100)
        let g2 = GroupDto(id: "g_2", name: "项目组", ownerId: "u1", members: [alice, bob], createdAt: 200, updatedAt: 300)
        try db.upsertGroup(g1)
        try db.upsertGroup(g2)
        XCTAssertEqual(try db.groups().map(\.id), ["g_2", "g_1"], "按 updated_at 倒序")
        XCTAssertEqual(try db.group(id: "g_1")?.members.map(\.id), ["u1", "u2", "u3"], "成员顺序按服务端返回")
        XCTAssertTrue(try db.group(id: "g_1")?.members[1].online ?? false)

        // 改名 + 移除成员：整组覆盖写
        let renamed = GroupDto(id: "g_1", name: "改名了", ownerId: "u1", members: [alice, carol], createdAt: 100, updatedAt: 400)
        try db.upsertGroup(renamed)
        XCTAssertEqual(try db.group(id: "g_1")?.name, "改名了")
        XCTAssertEqual(try db.group(id: "g_1")?.members.map(\.id), ["u1", "u3"])

        // 群消息以群 id 作 peer_id 存，senderId 持久化
        _ = try db.insertMessage(StoredMessage(
            clientMsgId: "gm1", serverId: 1, peerId: "g_1", senderId: "u2", direction: .incoming,
            payload: .makeText("群里的话"), status: .received, createdAt: 500
        ))
        XCTAssertEqual(try db.messages(peerId: "g_1").first?.senderId, "u2")
        _ = try db.insertMessage(StoredMessage(
            clientMsgId: "gm2", serverId: 2, peerId: "g_2", senderId: "u2", direction: .incoming,
            payload: .makeText("将被清理"), status: .received, createdAt: 600
        ))
        try db.setDraft(peerId: "g_2", text: "群里草稿")

        // syncGroups 以服务端为准：服务端列表里没有的群连同消息、草稿一起清掉
        try db.syncGroups([renamed])
        XCTAssertEqual(try db.groups().map(\.id), ["g_1"])
        XCTAssertTrue(try db.messages(peerId: "g_2").isEmpty)
        XCTAssertNil(try db.draft(peerId: "g_2"))

        try db.syncGroups([])
        XCTAssertTrue(try db.groups().isEmpty)
        XCTAssertTrue(try db.messages(peerId: "g_1").isEmpty)
        db.close()
    }

    func testDraftEncryptedAtRest() throws {
        let dir = try makeTempDir("draft")
        let key = try AESGCMBox.randomBytes(32)
        let path = dir.appendingPathComponent("echo.sqlite").path
        let db = try EchoDB(path: path, key: key)
        try db.setDraft(peerId: "u1", text: "草稿明文 MARKER-1234")
        XCTAssertEqual(try db.draft(peerId: "u1"), "草稿明文 MARKER-1234")
        db.close()
        XCTAssertFalse(readAllBytes(in: dir).containsBytes(Data("MARKER-1234".utf8)))
        let reopened = try EchoDB(path: path, key: key)
        XCTAssertEqual(try reopened.draft(peerId: "u1"), "草稿明文 MARKER-1234")
        reopened.close()
    }

    func testOutgoingEnvelopePersistedAcrossStatusUpdates() throws {
        let dir = try makeTempDir("db")
        let db = try openDB(dir)
        _ = try db.insertMessage(StoredMessage(
            clientMsgId: "o1", peerId: "bob", direction: .outgoing,
            payload: .makeText("hi"), status: .pending, createdAt: 1
        ))
        XCTAssertNil(try db.message(clientMsgId: "o1")?.envelope)
        try db.setOutgoingEnvelope(clientMsgId: "o1", envelope: "ENV-1", envelopeKind: "prekey")
        XCTAssertEqual(try db.message(clientMsgId: "o1")?.envelope, "ENV-1")
        XCTAssertEqual(try db.message(clientMsgId: "o1")?.envelopeKind, "prekey")
        try db.updateMessage(clientMsgId: "o1", status: .failed, serverId: nil, createdAt: nil)
        XCTAssertEqual(try db.message(clientMsgId: "o1")?.envelope, "ENV-1", "失败状态不应清掉信封")
        try db.updateMessage(clientMsgId: "o1", status: .sent, serverId: 5, createdAt: 2)
        XCTAssertEqual(try db.message(clientMsgId: "o1")?.envelopeKind, "prekey")
        // 重复写入缺省信封的同一行不应覆盖已有信封
        _ = try db.insertMessage(StoredMessage(
            clientMsgId: "o1", serverId: 5, peerId: "bob", direction: .outgoing,
            payload: .makeText("hi"), status: .sent, createdAt: 2
        ))
        XCTAssertEqual(try db.message(clientMsgId: "o1")?.envelope, "ENV-1")
        db.close()
    }

    func testSyncCursorIndependentOfOutgoingServerIds() throws {
        let dir = try makeTempDir("db")
        let db = try openDB(dir)
        XCTAssertEqual(try db.syncCursor(), 0)
        XCTAssertFalse(try db.messageExists(serverId: 10))
        _ = try db.insertMessage(StoredMessage(
            clientMsgId: "in1", serverId: 10, peerId: "u", direction: .incoming,
            payload: .makeText("x"), status: .received, createdAt: 1
        ))
        XCTAssertTrue(try db.messageExists(serverId: 10))
        XCTAssertFalse(try db.messageExists(serverId: 11))
        _ = try db.insertMessage(StoredMessage(
            clientMsgId: "out1", serverId: 25, peerId: "u", direction: .outgoing,
            payload: .makeText("y"), status: .sent, createdAt: 2
        ))
        XCTAssertEqual(try db.maxServerId(), 25)
        XCTAssertEqual(try db.syncCursor(), 0, "自己的出站大 id 不应推动入站同步游标")
        try db.setSyncCursor(10)
        XCTAssertEqual(try db.syncCursor(), 10)
        try db.setSyncCursor(25)
        XCTAssertEqual(try db.syncCursor(), 25)
        db.close()
    }

    func testUndecodableRowDegradesToUndecryptable() throws {
        let dir = try makeTempDir("corrupt")
        let path = dir.appendingPathComponent("echo.sqlite").path
        do {
            let db = try EchoDB(path: path, key: try AESGCMBox.randomBytes(32))
            _ = try db.insertMessage(StoredMessage(
                clientMsgId: "c1", serverId: 7, peerId: "bob", direction: .incoming,
                payload: .makeText("secret"), status: .received, createdAt: 9
            ))
            db.close()
        }
        let wrong = try EchoDB(path: path, key: try AESGCMBox.randomBytes(32))
        let messages = try wrong.messages(peerId: "bob")
        XCTAssertEqual(messages.count, 1)
        XCTAssertEqual(messages[0].payload, .undecryptable)
        XCTAssertNotNil(try wrong.conversationSummaries().first?.lastMessage)
        XCTAssertNotNil(try wrong.message(clientMsgId: "c1"))
        wrong.close()
    }
}

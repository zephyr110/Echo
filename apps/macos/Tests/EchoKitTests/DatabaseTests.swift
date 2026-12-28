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

        let pickle = JSONValue.object(["session": .string("SESSION-SECRET-42")])
        try db.saveSession(peerId: "u1", pickle: pickle)
        XCTAssertEqual(try db.loadSession(peerId: "u1"), pickle)
        try db.deleteSession(peerId: "u1")
        XCTAssertNil(try db.loadSession(peerId: "u1"))
        try db.removeContact(userId: "u1")
        XCTAssertTrue(try db.contacts().isEmpty)
        db.close()
        let raw = readAllBytes(in: dir)
        XCTAssertFalse(raw.containsBytes(Data("SESSION-SECRET-42".utf8)))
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
        try db.setDraft(peerId: "u1", text: "写了一半")
        XCTAssertEqual(try db.draft(peerId: "u1"), "写了一半")
        try db.setDraft(peerId: "u1", text: nil)
        XCTAssertNil(try db.draft(peerId: "u1"))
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
        try db.insertMessage(StoredMessage(clientMsgId: "m", serverId: 1, peerId: "u", direction: .incoming, payload: .makeText("hi"), status: .received, createdAt: 1))
        try db.wipe()
        XCTAssertNil(try db.loadAccount())
        XCTAssertTrue(try db.messages(peerId: "u").isEmpty)
        db.close()
    }
}

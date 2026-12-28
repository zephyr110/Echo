import XCTest
@testable import EchoKit

@MainActor
final class M5IntegrationTests: ServerTestCase {
    private func registerPair(_ server: TestServer) async throws -> (alice: ChatEngine, bob: ChatEngine, aliceId: String, bobId: String, bobDir: URL) {
        let bobDir = try makeTempDir("bob")
        let alice = try makeEngine(server: server, label: "alice")
        let bob = try makeEngine(server: server, label: "bob", dataDir: bobDir)
        try await alice.register(username: "alice", password: "secret1", displayName: "Alice")
        try await bob.register(username: "bob", password: "secret1", displayName: "Bob")
        let aliceId = try XCTUnwrap(alice.me?.id)
        let bobId = try XCTUnwrap(bob.me?.id)
        _ = try await alice.addContact(userId: bobId)
        try await waitUntil { bob.contacts.contains { $0.id == aliceId } }
        return (alice, bob, aliceId, bobId, bobDir)
    }

    func testEncryptedAttachmentRoundTrip() async throws {
        let server = try await startServer()
        let (alice, bob, aliceId, bobId, bobDir) = try await registerPair(server)
        let dir = try makeTempDir("attach")

        let imageURL = dir.appendingPathComponent("photo.png")
        let imageBytes = Data("ATTACHMENT-PLAINTEXT-MARKER-88dd".utf8) + Data((0..<2048).map { UInt8($0 % 251) })
        try imageBytes.write(to: imageURL)
        let sent = try await alice.sendAttachment(imageURL, to: bobId)
        XCTAssertEqual(sent.status, .sent)
        XCTAssertEqual(sent.payload.kind, "image")
        let imageRef = try XCTUnwrap(sent.payload.file)
        XCTAssertEqual(imageRef.name, "photo.png")
        XCTAssertEqual(imageRef.mime, "image/png")
        XCTAssertEqual(imageRef.size, Int64(imageBytes.count))
        XCTAssertEqual(imageRef.id.count, 32)

        try await waitUntil { bob.messagesByPeer[aliceId]?.last?.payload.file != nil }
        let received = try XCTUnwrap(bob.messagesByPeer[aliceId]?.last)
        XCTAssertEqual(received.payload.kind, "image")
        let bobRef = try XCTUnwrap(received.payload.file)
        XCTAssertEqual(bobRef, imageRef)
        let downloaded = try await bob.attachmentData(for: bobRef)
        XCTAssertEqual(downloaded, imageBytes)

        // 本地附件缓存必须以密文落盘，再次读取仍可解密命中缓存
        let cacheURL = bobDir.appendingPathComponent("attachments").appendingPathComponent(bobRef.id)
        let cached = try Data(contentsOf: cacheURL)
        XCTAssertFalse(cached.containsBytes(Data("ATTACHMENT-PLAINTEXT-MARKER-88dd".utf8)), "本地附件缓存泄漏明文")
        let cachedAgain = try await bob.attachmentData(for: bobRef)
        XCTAssertEqual(cachedAgain, imageBytes)

        let docURL = dir.appendingPathComponent("notes.txt")
        let docBytes = Data("DOC-PLAINTEXT-MARKER-99ee 文档内容".utf8)
        try docBytes.write(to: docURL)
        let sentDoc = try await alice.sendAttachment(docURL, to: bobId)
        XCTAssertEqual(sentDoc.payload.kind, "file")
        try await waitUntil { bob.messagesByPeer[aliceId]?.last?.payload.kind == "file" }
        let docRef = try XCTUnwrap(bob.messagesByPeer[aliceId]?.last?.payload.file)
        let docDownloaded = try await bob.attachmentData(for: docRef)
        XCTAssertEqual(docDownloaded, docBytes)

        let serverBytes = readAllBytes(in: server.dataDir)
        for marker in ["ATTACHMENT-PLAINTEXT-MARKER-88dd", "DOC-PLAINTEXT-MARKER-99ee"] {
            XCTAssertFalse(serverBytes.containsBytes(Data(marker.utf8)), "服务端数据目录泄漏明文: \(marker)")
        }

        await alice.logout()
        await bob.logout()
    }

    func testSafetyNumberSymmetryAndBlocking() async throws {
        let server = try await startServer()
        let (alice, bob, aliceId, bobId, _) = try await registerPair(server)

        _ = try await alice.sendText("建立会话", to: bobId)
        try await waitUntil { bob.messagesByPeer[aliceId]?.last?.payload.text == "建立会话" }

        let aliceNumber = try alice.safetyNumber(for: bobId)
        let bobNumber = try bob.safetyNumber(for: aliceId)
        XCTAssertEqual(aliceNumber, bobNumber)
        let groups = aliceNumber.split(separator: " ")
        XCTAssertEqual(groups.count, 12)
        XCTAssertTrue(groups.allSatisfy { $0.count == 5 && $0.allSatisfy(\.isNumber) })

        // 屏蔽是双向的：任一方被屏蔽后，双方发送都得到 BLOCKED
        try await alice.block(userId: bobId)
        XCTAssertTrue(alice.blockedUserIds.contains(bobId))
        do {
            _ = try await bob.sendText("blocked-by-alice", to: aliceId)
            XCTFail("被屏蔽后仍发送成功")
        } catch let WSClientError.server(code, _) {
            XCTAssertEqual(code, "BLOCKED")
        } catch {
            XCTFail("意外的错误类型: \(error)")
        }
        do {
            _ = try await alice.sendText("blocked-by-alice", to: bobId)
            XCTFail("屏蔽方也不应发送成功")
        } catch let WSClientError.server(code, _) {
            XCTAssertEqual(code, "BLOCKED")
        } catch {
            XCTFail("意外的错误类型: \(error)")
        }

        try await alice.refreshBlocks()
        XCTAssertTrue(alice.blockedUserIds.contains(bobId))

        try await alice.unblock(userId: bobId)
        XCTAssertFalse(alice.blockedUserIds.contains(bobId))
        let after = try await bob.sendText("unblocked", to: aliceId)
        XCTAssertEqual(after.status, .sent)
        try await waitUntil { alice.messagesByPeer[bobId]?.last?.payload.text == "unblocked" }

        // 被拒的失败消息保留已加密信封，解除屏蔽后原样重发仍可被对方解密
        let failed = try XCTUnwrap(alice.messagesByPeer[bobId]?.first { $0.status == .failed })
        XCTAssertEqual(failed.payload.text, "blocked-by-alice")
        XCTAssertNotNil(failed.envelope)
        try await alice.resend(clientMsgId: failed.clientMsgId)
        try await waitUntil {
            bob.messagesByPeer[aliceId]?.contains { $0.direction == .incoming && $0.payload.text == "blocked-by-alice" } == true
        }
        let resent = try XCTUnwrap(alice.messagesByPeer[bobId]?.first { $0.clientMsgId == failed.clientMsgId })
        XCTAssertEqual(resent.status, .sent)

        await alice.logout()
        await bob.logout()
    }

    func testLogoutClearsUserDataButKeepsIdentity() async throws {
        let server = try await startServer()
        let aliceDir = try makeTempDir("alice-relogin")
        let bobDir = try makeTempDir("bob-relogin")
        let alice = try makeEngine(server: server, label: "alice-relogin", dataDir: aliceDir)
        let bob = try makeEngine(server: server, label: "bob-relogin", dataDir: bobDir)
        try await alice.register(username: "alice", password: "secret1", displayName: "Alice")
        try await bob.register(username: "bob", password: "secret1", displayName: "Bob")
        let aliceId = try XCTUnwrap(alice.me?.id)
        let bobId = try XCTUnwrap(bob.me?.id)
        _ = try await alice.addContact(userId: bobId)
        try await waitUntil { bob.contacts.contains { $0.id == aliceId } }

        _ = try await alice.sendText("before logout", to: bobId)
        try await waitUntil { bob.messagesByPeer[aliceId]?.last?.payload.text == "before logout" }
        let before = try alice.safetyNumber(for: bobId)
        XCTAssertEqual(try bob.safetyNumber(for: aliceId), before)

        await alice.logout()
        XCTAssertEqual(alice.phase, .loggedOut)
        XCTAssertNil(alice.me)
        XCTAssertTrue(alice.contacts.isEmpty)
        XCTAssertTrue(alice.messagesByPeer.isEmpty)
        XCTAssertTrue(alice.conversations.isEmpty)
        XCTAssertFalse(readAllBytes(in: aliceDir).containsBytes(Data("before logout".utf8)))

        try await alice.login(username: "alice", password: "secret1")
        XCTAssertEqual(alice.phase, .synced)
        XCTAssertEqual(alice.me?.id, aliceId)
        _ = try await alice.sendText("after relogin", to: bobId)
        try await waitUntil { bob.messagesByPeer[aliceId]?.last?.payload.text == "after relogin" }
        let after = try alice.safetyNumber(for: bobId)
        XCTAssertEqual(after, before, "同设备重登后安全码不应变化")
        XCTAssertEqual(try bob.safetyNumber(for: aliceId), before)
        XCTAssertTrue(bob.identityWarnings.isEmpty, "重登不应触发对方 TOFU 告警")

        await alice.logout()
        await bob.logout()
    }

    func testSwitchingAccountOnSameDataDirWipesPreviousState() async throws {
        let server = try await startServer()
        let sharedDir = try makeTempDir("shared-account")
        let bob = try makeEngine(server: server, label: "bob-switch")
        try await bob.register(username: "bob", password: "secret1", displayName: "Bob")
        let bobId = try XCTUnwrap(bob.me?.id)

        let alice = try makeEngine(server: server, label: "alice-switch", dataDir: sharedDir)
        try await alice.register(username: "alice", password: "secret1", displayName: "Alice")
        let aliceId = try XCTUnwrap(alice.me?.id)
        _ = try await alice.addContact(userId: bobId)
        _ = try await alice.sendText("alice-store-secret", to: bobId)
        try await waitUntil { bob.messagesByPeer[aliceId]?.last?.payload.text == "alice-store-secret" }
        let aliceSafety = try alice.safetyNumber(for: bobId)
        await alice.shutdown()

        let carol = try makeEngine(server: server, label: "carol-switch", dataDir: sharedDir)
        try await carol.register(username: "carol", password: "secret1", displayName: "Carol")
        XCTAssertEqual(carol.me?.username, "carol")
        XCTAssertTrue(carol.contacts.isEmpty, "换账号后不应残留上个账号的联系人")
        XCTAssertTrue(carol.messagesByPeer.isEmpty)
        XCTAssertTrue(carol.conversations.isEmpty)
        let carolId = try XCTUnwrap(carol.me?.id)

        _ = try await bob.addContact(userId: carolId)
        try await waitUntil { carol.contacts.contains { $0.id == bobId } }
        _ = try await carol.sendText("hi bob", to: bobId)
        try await waitUntil { bob.messagesByPeer[carolId]?.last?.payload.text == "hi bob" }
        let carolSafety = try carol.safetyNumber(for: bobId)
        XCTAssertNotEqual(carolSafety, aliceSafety, "换账号后应生成新加密身份")

        await bob.logout()
        await carol.logout()
    }
}

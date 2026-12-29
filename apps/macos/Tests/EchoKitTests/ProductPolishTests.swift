import XCTest
@testable import EchoKit

@MainActor
final class ProductPolishTests: ServerTestCase {
    private func registerPair(_ server: TestServer, label: String) async throws -> (alice: ChatEngine, bob: ChatEngine, aliceId: String, bobId: String) {
        let alice = try makeEngine(server: server, label: "\(label)-alice")
        let bob = try makeEngine(server: server, label: "\(label)-bob")
        try await alice.register(username: "alice", password: "secret1", displayName: "Alice")
        try await bob.register(username: "bob", password: "secret1", displayName: "Bob")
        let aliceId = try XCTUnwrap(alice.me?.id)
        let bobId = try XCTUnwrap(bob.me?.id)
        _ = try await alice.addContact(userId: bobId)
        try await waitUntil { bob.contacts.contains { $0.id == aliceId } }
        return (alice, bob, aliceId, bobId)
    }

    func testOfflineSendStaysPendingAndFlushesInOrderOnReconnect() async throws {
        let server = try await startServer()
        let (alice, bob, aliceId, bobId) = try await registerPair(server, label: "queue")

        _ = try await alice.sendText("before outage", to: bobId)
        try await waitUntil { bob.messagesByPeer[aliceId]?.last?.payload.text == "before outage" }

        // 断网：终止服务端，等两个客户端感知断线（测试引擎关闭了 autoReconnect）
        server.process.terminate()
        server.process.waitUntilExit()
        try await waitUntil { alice.phase == .reconnecting && bob.phase == .reconnecting }

        // 断线期间发送：不抛错，留在 pending 等待补发
        let first = try await alice.sendText("queued while offline", to: bobId)
        XCTAssertEqual(first.status, .pending)
        let second = try await alice.sendText("second while offline", to: bobId)
        XCTAssertEqual(second.status, .pending)

        // 同端口、同数据目录重启服务端；重连后按写入顺序自动补发
        _ = try await startServer(port: server.port, dataDir: server.dataDir)
        try await alice.retryConnection()
        XCTAssertEqual(alice.phase, .synced)
        try await waitUntil {
            let outgoing = alice.messagesByPeer[bobId] ?? []
            return outgoing.first { $0.clientMsgId == first.clientMsgId }?.status == .sent
                && outgoing.first { $0.clientMsgId == second.clientMsgId }?.status == .sent
        }
        try await bob.retryConnection()
        try await waitUntil { bob.messagesByPeer[aliceId]?.last?.payload.text == "second while offline" }
        let received = bob.messagesByPeer[aliceId]?.map(\.payload.text) ?? []
        XCTAssertEqual(received, ["before outage", "queued while offline", "second while offline"])
        XCTAssertTrue(bob.messagesByPeer[aliceId]?.allSatisfy { $0.payload != .undecryptable } ?? false)

        await alice.logout()
        await bob.logout()
    }

    func testRetryWhileOfflineRequeuesInsteadOfFailing() async throws {
        let server = try await startServer()
        let (alice, bob, aliceId, bobId) = try await registerPair(server, label: "requeue")

        _ = try await alice.sendText("warm up", to: bobId)
        try await waitUntil { bob.messagesByPeer[aliceId]?.last?.payload.text == "warm up" }

        // 先制造一条 failed 消息：屏蔽后发送被服务端拒绝
        try await bob.block(userId: aliceId)
        do {
            _ = try await alice.sendText("blocked", to: bobId)
            XCTFail("被屏蔽后仍发送成功")
        } catch let WSClientError.server(code, _) {
            XCTAssertEqual(code, "BLOCKED")
        }
        let failed = try XCTUnwrap(alice.messagesByPeer[bobId]?.first { $0.status == .failed })
        try await bob.unblock(userId: aliceId)

        // 断网后点重试：转为排队而非再次失败
        server.process.terminate()
        server.process.waitUntilExit()
        try await waitUntil { alice.phase == .reconnecting && bob.phase == .reconnecting }
        try await alice.resend(clientMsgId: failed.clientMsgId)
        XCTAssertEqual(alice.messagesByPeer[bobId]?.first { $0.clientMsgId == failed.clientMsgId }?.status, .pending)

        _ = try await startServer(port: server.port, dataDir: server.dataDir)
        try await alice.retryConnection()
        try await waitUntil {
            alice.messagesByPeer[bobId]?.first { $0.clientMsgId == failed.clientMsgId }?.status == .sent
        }
        try await bob.retryConnection()
        try await waitUntil { bob.messagesByPeer[aliceId]?.contains { $0.payload.text == "blocked" } == true }

        await alice.logout()
        await bob.logout()
    }

    func testDraftPublishesToObservableAndClearsOnLogout() async throws {
        let server = try await startServer()
        let alice = try makeEngine(server: server, label: "draft")
        try await alice.register(username: "alice", password: "secret1", displayName: "Alice")
        let bobId = "peer-\(UUID().uuidString)"
        XCTAssertNil(alice.drafts[bobId])

        alice.saveDraft("写了一半", for: bobId)
        XCTAssertEqual(alice.drafts[bobId], "写了一半")
        XCTAssertEqual(alice.draft(for: bobId), "写了一半")

        alice.saveDraft("", for: bobId)
        XCTAssertNil(alice.drafts[bobId])

        alice.saveDraft("保留到下次", for: bobId)
        await alice.logout()
        XCTAssertTrue(alice.drafts.isEmpty)

        try await alice.login(username: "alice", password: "secret1")
        XCTAssertTrue(alice.drafts.isEmpty, "登出会清空草稿")

        await alice.logout()
    }
}

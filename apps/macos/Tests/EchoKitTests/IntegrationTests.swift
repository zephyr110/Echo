import XCTest
@testable import EchoKit

final class IntegrationTests: XCTestCase {
    struct TestServer {
        let url: URL
        let dataDir: URL
        let process: Process
    }

    private func startServer() async throws -> TestServer {
        let binary = repoRootURL().appendingPathComponent("target/debug/echo-server")
        guard FileManager.default.isExecutableFile(atPath: binary.path) else {
            throw XCTSkip("echo-server 未构建（先运行 cargo build -p echo-server）: \(binary.path)")
        }
        let port = try freeTCPPort()
        let dataDir = try makeTempDir("server")
        let process = Process()
        process.executableURL = binary
        var env = ProcessInfo.processInfo.environment
        env["ECHO_BIND"] = "127.0.0.1:\(port)"
        env["ECHO_DATA_DIR"] = dataDir.path
        process.environment = env
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        addTeardownBlock {
            if process.isRunning { process.terminate() }
            process.waitUntilExit()
        }
        let url = try XCTUnwrap(URL(string: "http://127.0.0.1:\(port)"))
        let api = APIClient(baseURL: url)
        var healthy = false
        for _ in 0..<60 {
            if await api.health() {
                healthy = true
                break
            }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        XCTAssertTrue(healthy, "echo-server 未就绪")
        return TestServer(url: url, dataDir: dataDir, process: process)
    }

    @MainActor
    private func makeEngine(server: TestServer, label: String) throws -> ChatEngine {
        let dir = try makeTempDir(label)
        return try ChatEngine(config: .init(
            serverURL: server.url,
            dataDir: dir,
            keychainService: "echo-test-\(label)-\(UUID().uuidString)",
            keychainUseSecurity: false,
            autoReconnect: false
        ))
    }

    @MainActor
    private func waitUntil(timeout: TimeInterval = 8, _ condition: @MainActor () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() {
            if Date() > deadline {
                XCTFail("waitUntil 超时")
                throw CancellationError()
            }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
    }

    @MainActor
    func testEncryptedConversationThroughLocalServer() async throws {
        let server = try await startServer()
        let alice = try makeEngine(server: server, label: "alice")
        let bob = try makeEngine(server: server, label: "bob")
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
        let bobBytes = readAllBytes(in: server.dataDir)
        XCTAssertFalse(bobBytes.containsBytes(Data("INTEGRATION-SECRET-MARKER-55aa".utf8)))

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
}

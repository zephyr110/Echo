import XCTest
@testable import EchoKit

@MainActor
final class P1Tests: XCTestCase {
    private func makeEngine(dir: URL, label: String = "p1") throws -> ChatEngine {
        try ChatEngine(config: .init(
            serverURL: URL(string: "http://127.0.0.1:9")!,
            dataDir: dir,
            keychainService: "echo-test-\(label)-\(UUID().uuidString)",
            keychainUseSecurity: false,
            autoReconnect: false
        ))
    }

    func testDraftPersistsAcrossEngineRestart() throws {
        let dir = try makeTempDir("draft")
        do {
            let engine = try makeEngine(dir: dir)
            XCTAssertEqual(engine.draft(for: "peer-1"), "")
            engine.saveDraft("未发送的草稿", for: "peer-1")
            XCTAssertEqual(engine.draft(for: "peer-1"), "未发送的草稿")
            engine.saveDraft("", for: "peer-1")
            XCTAssertEqual(engine.draft(for: "peer-1"), "")
            engine.saveDraft("保留", for: "peer-1")
        }
        let reopened = try makeEngine(dir: dir)
        XCTAssertEqual(reopened.draft(for: "peer-1"), "保留")
    }

    func testSafetyNumberNeedsPeerIdentityKey() throws {
        let dir = try makeTempDir("safety")
        let engine = try makeEngine(dir: dir)
        XCTAssertThrowsError(try engine.safetyNumber(for: "nobody")) { error in
            XCTAssertEqual(error as? EngineError, .missingIdentityKey)
        }
    }

    func testAttachmentOverServerLimitRejected() async throws {
        let dir = try makeTempDir("big")
        let engine = try makeEngine(dir: dir)
        let url = dir.appendingPathComponent("big.bin")
        FileManager.default.createFile(atPath: url.path, contents: nil)
        let handle = try FileHandle(forWritingTo: url)
        try handle.truncate(atOffset: 25 * 1024 * 1024 + 1)
        try handle.close()
        do {
            _ = try await engine.sendAttachment(url, to: "peer-1")
            XCTFail("超过 25 MB 应被拒绝")
        } catch {
            XCTAssertEqual(error as? EngineError, .attachmentTooLarge)
        }
    }

    func testRemoteServerRequiresHTTPS() throws {
        let dir = try makeTempDir("https")
        let insecure = ChatEngine.Config(
            serverURL: URL(string: "http://example.com")!,
            dataDir: dir,
            keychainService: "echo-test-https-\(UUID().uuidString)",
            keychainUseSecurity: false,
            autoReconnect: false
        )
        XCTAssertThrowsError(try ChatEngine(config: insecure)) { error in
            XCTAssertEqual(error as? EngineError, .insecureServerURL)
        }
        XCTAssertTrue(ChatEngine.Config.isAllowedServerURL(URL(string: "https://example.com")!))
        XCTAssertTrue(ChatEngine.Config.isAllowedServerURL(URL(string: "http://127.0.0.1:4000")!))
        XCTAssertTrue(ChatEngine.Config.isAllowedServerURL(URL(string: "http://localhost:4000")!))
        XCTAssertFalse(ChatEngine.Config.isAllowedServerURL(URL(string: "ws://example.com")!))

        let secure = ChatEngine.Config(
            serverURL: URL(string: "https://example.com")!,
            dataDir: dir,
            keychainService: "echo-test-https2-\(UUID().uuidString)",
            keychainUseSecurity: false,
            autoReconnect: false
        )
        XCTAssertNoThrow(try ChatEngine(config: secure))
    }

    func testUnknownCommandDetection() {
        XCTAssertTrue(ChatEngine.isUnknownCommand(
            WSClientError.server(code: "BAD_REQUEST", message: "unknown command: groups.list")
        ))
        XCTAssertFalse(ChatEngine.isUnknownCommand(
            WSClientError.server(code: "BAD_REQUEST", message: "invalid group name")
        ))
        XCTAssertFalse(ChatEngine.isUnknownCommand(
            WSClientError.server(code: "AUTH_INVALID", message: "unknown command: groups.list")
        ))
        XCTAssertFalse(ChatEngine.isUnknownCommand(WSClientError.timeout))
    }
}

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
}

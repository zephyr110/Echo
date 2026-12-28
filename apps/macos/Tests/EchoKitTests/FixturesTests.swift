import XCTest
@testable import EchoKit

final class FixturesTests: XCTestCase {
    private var fixturesDir: URL {
        repoRootURL().appendingPathComponent("protocol/fixtures")
    }

    private func load(_ name: String) throws -> Data {
        try Data(contentsOf: fixturesDir.appendingPathComponent(name))
    }

    func testAtLeastSixFixturesExist() throws {
        let files = try FileManager.default.contentsOfDirectory(atPath: fixturesDir.path)
            .filter { $0.hasSuffix(".json") }
        XCTAssertGreaterThanOrEqual(files.count, 6, "fixtures: \(files)")
    }

    func testDecodeClientAuth() throws {
        let frame = try JSONDecoder().decode(ClientFrame.self, from: load("client_auth.json"))
        XCTAssertEqual(frame.id, "1")
        XCTAssertEqual(frame.type, "auth")
        let auth = try EchoJSON.decoder.decode(AuthData.self, from: JSONEncoder().encode(frame.data))
        XCTAssertFalse(auth.token.isEmpty)
    }

    func testDecodeClientMessageSend() throws {
        let frame = try JSONDecoder().decode(ClientFrame.self, from: load("client_message_send.json"))
        XCTAssertEqual(frame.type, "message.send")
        let send = try EchoJSON.decoder.decode(SendData.self, from: JSONEncoder().encode(frame.data))
        XCTAssertFalse(send.clientMsgId.isEmpty)
        XCTAssertFalse(send.to.isEmpty)
        XCTAssertFalse(send.envelope.isEmpty)
    }

    func testDecodeReplyAuthOk() throws {
        let frame = try JSONDecoder().decode(ReplyFrame.self, from: load("reply_auth_ok.json"))
        XCTAssertEqual(frame.type, "reply")
        XCTAssertTrue(frame.ok)
        XCTAssertEqual(frame.id, "1")
        let data = try XCTUnwrap(frame.data)
        let authOk = try EchoJSON.decoder.decode(AuthOkData.self, from: JSONEncoder().encode(data))
        XCTAssertEqual(authOk.user.username, "alice")
    }

    func testDecodeEventMessageNew() throws {
        let frame = try JSONDecoder().decode(EventFrame.self, from: load("event_message_new.json"))
        XCTAssertEqual(frame.type, "event")
        XCTAssertEqual(frame.event, "message.new")
        let event = try EchoJSON.decoder.decode(NewMessageEvent.self, from: JSONEncoder().encode(frame.data))
        XCTAssertEqual(event.messageId, 42)
        XCTAssertEqual(event.clientMsgId, "m-1")
    }

    func testDecodePayloadFixtures() throws {
        let text = try EchoJSON.decoder.decode(MessagePayload.self, from: load("payload_text.json"))
        XCTAssertEqual(text.kind, "text")
        XCTAssertFalse(text.text?.isEmpty ?? true)

        let image = try EchoJSON.decoder.decode(MessagePayload.self, from: load("payload_image.json"))
        XCTAssertEqual(image.kind, "image")
        XCTAssertEqual(image.file?.mime, "image/png")
        XCTAssertEqual(image.file?.w, 800)
    }
}

import XCTest
@testable import EchoKit

final class CryptoServiceTests: XCTestCase {
    private let crypto = CryptoService()

    func testGenerateAccountAndInfo() throws {
        let account = try crypto.generateAccount()
        XCTAssertFalse(account.identityKey.isEmpty)
        XCTAssertFalse(account.signingKey.isEmpty)
        let info = try crypto.accountInfo(pickle: account.pickle)
        XCTAssertEqual(info.identityKey, account.identityKey)
        XCTAssertEqual(info.signingKey, account.signingKey)
    }

    func testHandshakeAndBidirectionalRatchet() throws {
        let alice = try crypto.generateAccount()
        let bob = try crypto.generateAccount()
        let bobKeys = try crypto.generateOneTimeKeys(pickle: bob.pickle, count: 5)
        XCTAssertEqual(bobKeys.oneTimeKeys.count, 5)

        let session = try crypto.createOutbound(
            accountPickle: alice.pickle,
            identityKey: bob.identityKey,
            oneTimeKey: bobKeys.oneTimeKeys[0]
        )
        var aSession = session
        let enc1 = try crypto.encrypt(sessionPickle: aSession, plaintext: "hello bob")
        aSession = enc1.sessionPickle
        XCTAssertEqual(CryptoService.envelopeType(enc1.envelope), 0)
        XCTAssertEqual(CryptoService.envelopeKind(enc1.envelope), "prekey")

        let inbound = try crypto.createInbound(
            accountPickle: bobKeys.pickle,
            identityKey: alice.identityKey,
            envelope: enc1.envelope
        )
        XCTAssertEqual(inbound.plaintext, "hello bob")
        var bSession = inbound.sessionPickle

        for i in 0..<5 {
            let b = try crypto.encrypt(sessionPickle: bSession, plaintext: "bob \(i)")
            bSession = b.sessionPickle
            XCTAssertEqual(CryptoService.envelopeType(b.envelope), 1)
            let d = try crypto.decrypt(sessionPickle: aSession, envelope: b.envelope)
            aSession = d.sessionPickle
            XCTAssertEqual(d.plaintext, "bob \(i)")

            let a = try crypto.encrypt(sessionPickle: aSession, plaintext: "alice \(i) 你好")
            aSession = a.sessionPickle
            let d2 = try crypto.decrypt(sessionPickle: bSession, envelope: a.envelope)
            bSession = d2.sessionPickle
            XCTAssertEqual(d2.plaintext, "alice \(i) 你好")
        }
    }

    func testTamperedEnvelopeFails() throws {
        let alice = try crypto.generateAccount()
        let bob = try crypto.generateAccount()
        let bobKeys = try crypto.generateOneTimeKeys(pickle: bob.pickle, count: 1)
        let session = try crypto.createOutbound(
            accountPickle: alice.pickle,
            identityKey: bob.identityKey,
            oneTimeKey: bobKeys.oneTimeKeys[0]
        )
        let enc = try crypto.encrypt(sessionPickle: session, plaintext: "secret")
        let inbound = try crypto.createInbound(
            accountPickle: bobKeys.pickle,
            identityKey: alice.identityKey,
            envelope: enc.envelope
        )
        // 用已建立的会话发一条 type 1 消息，篡改密文但保留原 type
        let reply = try crypto.encrypt(sessionPickle: inbound.sessionPickle, plaintext: "reply")
        let type = try XCTUnwrap(CryptoService.envelopeType(reply.envelope))
        XCTAssertEqual(type, 1)
        let intact = try crypto.decrypt(sessionPickle: enc.sessionPickle, envelope: reply.envelope)
        XCTAssertEqual(intact.plaintext, "reply")
        var body = try XCTUnwrap(CryptoService.envelopeBody(reply.envelope))
        var bytes = Array(body.utf8)
        let mid = bytes.count / 2
        bytes[mid] = bytes[mid] == UInt8(ascii: "A") ? UInt8(ascii: "B") : UInt8(ascii: "A")
        body = String(decoding: bytes, as: UTF8.self)
        let tampered = "{\"type\":\(type),\"body\":\"\(body)\"}"
        XCTAssertThrowsError(try crypto.decrypt(sessionPickle: enc.sessionPickle, envelope: tampered))
    }

    func testSafetyNumberSymmetricAndFormatted() throws {
        let a = try crypto.generateAccount()
        let b = try crypto.generateAccount()
        let c = try crypto.generateAccount()
        let ab = try crypto.safetyNumber(identityKey: a.identityKey, otherIdentityKey: b.identityKey)
        let ba = try crypto.safetyNumber(identityKey: b.identityKey, otherIdentityKey: a.identityKey)
        XCTAssertEqual(ab, ba)
        let groups = ab.split(separator: " ")
        XCTAssertEqual(groups.count, 12)
        for g in groups {
            XCTAssertEqual(g.count, 5)
            XCTAssertTrue(g.allSatisfy { $0.isASCII && $0.isNumber })
        }
        let ac = try crypto.safetyNumber(identityKey: a.identityKey, otherIdentityKey: c.identityKey)
        XCTAssertNotEqual(ab, ac)
    }

    func testBadRequestsThrow() throws {
        XCTAssertThrowsError(try crypto.safetyNumber(identityKey: "!!!", otherIdentityKey: "!!!"))
        XCTAssertThrowsError(try crypto.accountInfo(pickle: .object(["bogus": .bool(true)])))
        XCTAssertThrowsError(try crypto.call(["op": .string("nope")]))
    }
}

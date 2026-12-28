import XCTest
@testable import EchoKit

final class CipherTests: XCTestCase {
    func testSealOpenRoundTrip() throws {
        let key = try AESGCMBox.randomBytes(32)
        let nonce1 = try AESGCMBox.randomBytes(12)
        let sealed = try AESGCMBox.seal(Data("hello".utf8), key: key, nonce: nonce1)
        XCTAssertEqual(try AESGCMBox.open(sealed, key: key), Data("hello".utf8))

        let nonce2 = try AESGCMBox.randomBytes(12)
        let sealed2 = try AESGCMBox.seal(Data("hello".utf8), key: key, nonce: nonce2)
        XCTAssertNotEqual(sealed, sealed2)
    }

    func testTamperedCiphertextFails() throws {
        let key = try AESGCMBox.randomBytes(32)
        var sealed = try AESGCMBox.seal(Data("hello".utf8), key: key)
        sealed[sealed.count - 1] ^= 0x01
        XCTAssertThrowsError(try AESGCMBox.open(sealed, key: key))
    }

    func testWrongKeyFails() throws {
        let key = try AESGCMBox.randomBytes(32)
        let otherKey = try AESGCMBox.randomBytes(32)
        let sealed = try AESGCMBox.seal(Data("hello".utf8), key: key)
        XCTAssertThrowsError(try AESGCMBox.open(sealed, key: otherKey))
    }

    func testInvalidKeyLengthThrows() throws {
        XCTAssertThrowsError(try AESGCMBox.seal(Data("x".utf8), key: Data(repeating: 0, count: 16)))
    }
}

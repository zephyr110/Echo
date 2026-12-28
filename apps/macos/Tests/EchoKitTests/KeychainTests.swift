import XCTest
@testable import EchoKit

final class KeychainTests: XCTestCase {
    func testMasterKeyIsCreatedOnceAndReused() throws {
        let dir = try makeTempDir("keychain")
        let fallback = dir.appendingPathComponent("master.key")
        let store = KeychainStore(service: "echo-test-\(UUID().uuidString)", fallbackURL: fallback, useSecurityFramework: false)
        let first = try store.loadOrCreateMasterKey()
        XCTAssertEqual(first.count, 32)
        let second = try store.loadOrCreateMasterKey()
        XCTAssertEqual(first, second)
        let attrs = try FileManager.default.attributesOfItem(atPath: fallback.path)
        XCTAssertEqual((attrs[.posixPermissions] as? NSNumber)?.intValue, 0o600)
    }

    func testTokenRoundTripAndDelete() throws {
        let dir = try makeTempDir("keychain")
        let store = KeychainStore(service: "echo-test-\(UUID().uuidString)", fallbackURL: dir.appendingPathComponent("master.key"), useSecurityFramework: false)
        XCTAssertNil(store.loadToken())
        try store.storeToken("tok-123")
        XCTAssertEqual(store.loadToken(), "tok-123")
        store.deleteToken()
        XCTAssertNil(store.loadToken())
    }
}

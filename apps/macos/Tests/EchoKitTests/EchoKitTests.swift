import XCTest
@testable import EchoKit

final class EchoKitTests: XCTestCase {
    func testProtocolVersion() {
        XCTAssertEqual(EchoKit.protocolVersion, 1)
    }
}

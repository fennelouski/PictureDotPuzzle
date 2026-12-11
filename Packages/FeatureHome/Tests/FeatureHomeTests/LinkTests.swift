import XCTest
@testable import FeatureHome

final class LinkTests: XCTestCase {
    func testFindsWebLinkInText() {
        XCTAssertEqual(firstWebLink(in: "look at https://example.com/cat.jpg, nice")?.absoluteString, "https://example.com/cat.jpg")
        XCTAssertEqual(firstWebLink(in: "mail me@example.com then http://a.example/b")?.absoluteString, "http://a.example/b")
        XCTAssertNil(firstWebLink(in: "no links here"))
        XCTAssertNil(firstWebLink(in: ""))
    }
}

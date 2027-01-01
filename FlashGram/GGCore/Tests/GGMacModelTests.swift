import XCTest

final class GGMacModelTests: XCTestCase {
    func testName() {
        XCTAssertEqual(GGMacModel.compose(family: "MacBook Pro", chip: "M4 Pro"), "MacBook Pro (M4 Pro)")
        XCTAssertEqual(GGMacModel.compose(family: nil, chip: "M4"), "Mac (M4)")
        XCTAssertEqual(GGMacModel.compose(family: "Mac mini", chip: nil), "Mac mini")
        XCTAssertEqual(GGMacModel.compose(family: "", chip: ""), "Mac")
    }
}

import Foundation
import XCTest

final class GGReplyTemplateLimitsTests: XCTestCase {
    func testEmptyListAndExactLimitsAreValid() {
        XCTAssertTrue(GGReplyTemplateLimits.isValid([]))
        XCTAssertTrue(GGReplyTemplateLimits.isValid(Array(repeating: String(repeating: "x", count: 512), count: 20)))
    }

    func testRejectsTooManyTooLongAndBlankTemplates() {
        XCTAssertFalse(GGReplyTemplateLimits.isValid(Array(repeating: "x", count: 21)))
        XCTAssertFalse(GGReplyTemplateLimits.isValid([String(repeating: "x", count: 513)]))
        for text in ["", " ", "\n\t", "\u{00A0}"] {
            XCTAssertFalse(GGReplyTemplateLimits.isValid([text]))
        }
    }

    func testUsesSwiftCharactersNotUTF16AndKeepsInternalBlankLines() {
        let emoji = "👨‍👩‍👧‍👦"
        XCTAssertTrue(GGReplyTemplateLimits.isValid([String(repeating: emoji, count: 512)]))
        XCTAssertFalse(GGReplyTemplateLimits.isValid([String(repeating: emoji, count: 513)]))
        XCTAssertTrue(GGReplyTemplateLimits.isValid(["\nfirst\n\nsecond\n"]))
    }
}

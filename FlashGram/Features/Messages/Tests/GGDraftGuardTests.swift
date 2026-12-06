import Foundation
import XCTest

final class GGDraftGuardTests: XCTestCase {
    private struct Draft: Equatable {
        let text: String
        let selection: Int
        let structure: String
    }

    func testRequiresFullEqualityAndAnExistingComposer() {
        let original = Draft(text: "same", selection: 4, structure: "body")
        XCTAssertTrue(GGDraftGuard.isCurrent(original: original, current: original))
        XCTAssertFalse(GGDraftGuard.isCurrent(original: original, current: nil))
        XCTAssertFalse(GGDraftGuard.isCurrent(original: original, current: Draft(text: "edited", selection: 4, structure: "body")))
        XCTAssertFalse(GGDraftGuard.isCurrent(original: original, current: Draft(text: "same", selection: 0, structure: "body")))
        XCTAssertFalse(GGDraftGuard.isCurrent(original: original, current: Draft(text: "same", selection: 4, structure: "code")))
    }
}

import Foundation
import XCTest

final class GGPackageAssetNamesTests: XCTestCase {
    func testAcceptsOrdinaryAndUnicodeNamesWithoutRewriting() {
        XCTAssertTrue(GGPackageAssetNames.areValid(["sticker.png", "Фото 1.jpg", "a_b.png"], maximumCount: 3))
    }

    func testRejectsTraversalAndAmbiguousComponents() {
        for name in ["", ".", "..", "../a.png", "a/b.png", "a\\b.png", "a..png", ".hidden", "a.", " a.png", "a.png ", "a:b.png", "a\u{0000}.png"] {
            XCTAssertFalse(GGPackageAssetNames.isValid(name), name)
        }
    }

    func testRejectsCaseAndCanonicalUnicodeCollisions() {
        XCTAssertFalse(GGPackageAssetNames.areValid(["A.png", "a.png"], maximumCount: 2))
        XCTAssertFalse(GGPackageAssetNames.areValid(["é.png", "e\u{0301}.png"], maximumCount: 2))
        XCTAssertFalse(GGPackageAssetNames.areValid(["same.png", "same.png"], maximumCount: 2))
    }

    func testBoundsCountAndUTF8NameLength() {
        XCTAssertFalse(GGPackageAssetNames.areValid(["a", "b"], maximumCount: 1))
        XCTAssertTrue(GGPackageAssetNames.isValid(String(repeating: "a", count: 128)))
        XCTAssertFalse(GGPackageAssetNames.isValid(String(repeating: "a", count: 129)))
        XCTAssertFalse(GGPackageAssetNames.isValid(String(repeating: "я", count: 65)))
    }
}

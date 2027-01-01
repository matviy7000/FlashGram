import Foundation
import XCTest

final class GGSigningCertificateSurplusTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func item(_ id: String, _ name: String?, days: Double?) -> GGSigningCertificateSurplus.Item {
        return .init(id: id, machineName: name, expirationDate: days.map { self.now.addingTimeInterval($0 * 86_400) })
    }

    func testExpiredThenOrphansThenOthersThenOtherPhones() {
        let device = "iPhone 17"
        let items = [
            self.item("other-phone", GGSigningCertificateSurplus.ownName(device: "iPad"), days: 20),
            self.item("xcode-new", "MacBook Pro", days: 300),
            self.item("altstore", "AltStore", days: 100),
            self.item("orphan", GGSigningCertificateSurplus.ownName(device: device), days: 340),
            self.item("expired", "AltStore", days: -1),
            self.item("unnamed", nil, days: nil)
        ]
        XCTAssertEqual(GGSigningCertificateSurplus.order(items, device: device, now: self.now).map(\.id),
                       ["expired", "orphan", "altstore", "xcode-new", "unnamed", "other-phone"])
    }

    func testACertificateWithoutAnIdentifierIsNeverOffered() {
        XCTAssertEqual(GGSigningCertificateSurplus.order([self.item("", "AltStore", days: -5)], device: "iPhone", now: self.now), [])
        XCTAssertEqual(GGSigningCertificateSurplus.order([], device: "iPhone", now: self.now), [])
    }
}

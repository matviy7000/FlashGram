import Foundation

/// An Apple account has room for very few development certificates (a free one for two at most). When there
/// is none left for the certificate FlashGram has to make, one of the others gives way without a question.
///
/// The caller never offers the certificate that signs the running FlashGram.
enum GGSigningCertificateSurplus {
    struct Item: Equatable, Sendable {
        let id: String
        let machineName: String?
        let expirationDate: Date?
    }

    static let ownNamePrefix = "FlashGram"

    static func ownName(device: String) -> String {
        return "\(self.ownNamePrefix) (\(device))"
    }

    /// In the order in which they are given up: expired ones; then those FlashGram made on a phone of this name, whose
    /// keys are gone (with the key here the certificate would have been used); then those of other programs, which make
    /// themselves a new one when they need it, the oldest first; and FlashGram's own of another device at the very end.
    static func order(_ items: [Item], device: String, now: Date) -> [Item] {
        let ownName = self.ownName(device: device)
        func rank(_ item: Item) -> Int {
            if let expirationDate = item.expirationDate, expirationDate <= now { return 0 }
            guard let machineName = item.machineName, machineName.hasPrefix(self.ownNamePrefix) else { return 2 }
            return machineName == ownName ? 1 : 3
        }
        return items.filter { !$0.id.isEmpty }.enumerated().sorted { lhs, rhs in
            let ranks = (rank(lhs.element), rank(rhs.element))
            if ranks.0 != ranks.1 { return ranks.0 < ranks.1 }
            let dates = (lhs.element.expirationDate ?? .distantFuture, rhs.element.expirationDate ?? .distantFuture)
            if dates.0 != dates.1 { return dates.0 < dates.1 }
            return lhs.offset < rhs.offset
        }.map(\.element)
    }
}

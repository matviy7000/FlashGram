import Foundation

/// An in-memory account setting value and its opaque mutation identity. Restoring
/// equal content does not restore this identity; it is not part of persisted JSON.
public struct GGAccountSettingSnapshot<Value: Equatable>: Equatable {
    public let value: Value
    let account: GGAccountID
    let identity: UUID
    let revision: UInt64
}

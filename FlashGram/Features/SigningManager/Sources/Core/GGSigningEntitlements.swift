import CoreFoundation
import Foundation

enum GGSigningCompatibilityError: Error, Equatable {
    case invalidContext, invalidBundle, limit
    case unsupportedEntitlement(String)
}

/// A deliberately narrow policy: unsupported shapes fail closed, rather than
/// silently discarding a capability or treating NSNumber(1) as an Apple Boolean.
/// These are requested values, not grants or verified Mach-O entitlements.
struct GGSigningEntitlements: Equatable {
    enum Value: Equatable {
        case boolean(Bool)
        case string(String)
        case strings([String])

        // Swift String equality normalizes Unicode. Preservation must not accept
        // rewriting the bytes of an existing value (including array order).
        static func == (left: Value, right: Value) -> Bool {
            switch (left, right) {
            case let (.boolean(a), .boolean(b)): return a == b
            case let (.string(a), .string(b)): return a.utf8.elementsEqual(b.utf8)
            case let (.strings(a), .strings(b)):
                return a.count == b.count && zip(a, b).allSatisfy { pair in pair.0.utf8.elementsEqual(pair.1.utf8) }
            default: return false
            }
        }

        var propertyList: Any {
            switch self {
            case let .boolean(value): return value
            case let .string(value): return value
            case let .strings(value): return value
            }
        }
    }

    static let countLimit = 512
    static let byteLimit = 256 * 1_024
    let values: [String: Value]

    init(propertyList: [String: Any]) throws {
        guard propertyList.count <= Self.countLimit else { throw GGSigningCompatibilityError.limit }
        var result: [String: Value] = [:]
        var bytes = 0
        for key in propertyList.keys.sorted() {
            guard !key.isEmpty, key.utf8.count <= 1_024,
                  key.unicodeScalars.allSatisfy({ (33...126).contains($0.value) }) else {
                throw GGSigningCompatibilityError.unsupportedEntitlement(key)
            }
            bytes += key.utf8.count
            let raw = propertyList[key]!
            if let number = raw as? NSNumber {
                guard CFGetTypeID(number) == CFBooleanGetTypeID() else {
                    throw GGSigningCompatibilityError.unsupportedEntitlement(key)
                }
                result[key] = .boolean(number.boolValue)
                bytes += 1
            } else if let value = raw as? String {
                guard Self.validString(value) else { throw GGSigningCompatibilityError.unsupportedEntitlement(key) }
                result[key] = .string(value)
                bytes += value.utf8.count
            } else if let values = raw as? [String] {
                guard values.count <= 256, Set(values).count == values.count,
                      values.allSatisfy(Self.validString) else {
                    throw GGSigningCompatibilityError.unsupportedEntitlement(key)
                }
                result[key] = .strings(values)
                bytes += values.reduce(0) { $0 + $1.utf8.count }
            } else {
                throw GGSigningCompatibilityError.unsupportedEntitlement(key)
            }
            guard bytes <= Self.byteLimit else { throw GGSigningCompatibilityError.limit }
        }
        self.values = result
    }

    var propertyList: [String: Any] { return self.values.mapValues { $0.propertyList } }

    private static func validString(_ value: String) -> Bool {
        return !value.isEmpty && value.utf8.count <= 4_096 &&
            !value.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) })
    }
}

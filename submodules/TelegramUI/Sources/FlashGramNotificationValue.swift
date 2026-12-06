import CoreFoundation
import Foundation

enum FlashGramNotificationValue {
    static func integer<T: FixedWidthInteger>(_ type: T.Type, _ value: Any?, allowsString: Bool = true) -> T? {
        let text: String
        if let number = value as? NSNumber {
            guard CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
            text = number.stringValue
        } else if allowsString, let string = value as? String {
            text = string
        } else {
            return nil
        }
        guard text.utf8.count <= 20 else { return nil }
        return T(text)
    }

    static func packedPeer(_ value: Any?) -> Int64? {
        guard let value = self.integer(Int64.self, value), value > 0 else { return nil }
        let bits = UInt64(value)
        let id = ((bits >> 35) << 32) | (bits & 0xffff_ffff)
        guard id > 0, id <= 0x00ff_ffff_ffff_ffff else { return nil }
        return value
    }

    static func legacyPeer(_ value: Any?, isSecret: Bool) -> Int64? {
        guard let value = self.integer(Int64.self, value), value != 0 else { return nil }
        if isSecret {
            return Int32(exactly: value) == nil ? nil : value
        }
        return value > 0 && value <= 0x00ff_ffff_ffff_ffff ? value : nil
    }
}

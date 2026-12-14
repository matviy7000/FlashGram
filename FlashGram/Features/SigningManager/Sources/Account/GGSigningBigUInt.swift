import Foundation

/// Arbitrary-precision unsigned integer over little-endian 32-bit limbs.
/// Scoped to the Apple SRP handshake: comparison, addition, subtraction,
/// multiplication and Montgomery modular exponentiation. It intentionally
/// exposes no division or generic big-number API.
struct GGSigningBigUInt: Equatable, Comparable {
    fileprivate let limbs: [UInt32]

    init(limbs: [UInt32] = []) {
        var value = limbs
        while let last = value.last, last == 0 { value.removeLast() }
        self.limbs = value
    }

    init(_ value: UInt64) {
        self.init(limbs: [UInt32(truncatingIfNeeded: value), UInt32(truncatingIfNeeded: value >> 32)])
    }

    /// Interprets big-endian bytes, as hashes and padded keys arrive on the wire.
    init(bytes: Data) {
        let bytes = [UInt8](bytes)
        var limbs: [UInt32] = []
        limbs.reserveCapacity((bytes.count + 3) / 4)
        var index = bytes.count
        while index > 0 {
            let start = Swift.max(0, index - 4)
            var limb: UInt32 = 0
            for byte in bytes[start..<index] { limb = (limb << 8) | UInt32(byte) }
            limbs.append(limb)
            index = start
        }
        self.init(limbs: limbs)
    }

    init?(hex: String) {
        var limbs: [UInt32] = []
        let characters = Array(hex.utf8)
        var nibbles: [UInt8] = []
        nibbles.reserveCapacity(characters.count)
        for character in characters {
            switch character {
            case 48...57: nibbles.append(character - 48)
            case 65...70: nibbles.append(character - 65 + 10)
            case 97...102: nibbles.append(character - 97 + 10)
            default: return nil
            }
        }
        var index = nibbles.count
        while index > 0 {
            let start = Swift.max(0, index - 8)
            var limb: UInt32 = 0
            for nibble in nibbles[start..<index] { limb = (limb << 4) | UInt32(nibble) }
            limbs.append(limb)
            index = start
        }
        self.init(limbs: limbs)
    }

    static let zero = GGSigningBigUInt()
    static let one = GGSigningBigUInt(1)

    var isZero: Bool { self.limbs.isEmpty }

    var bitWidth: Int {
        guard let last = self.limbs.last else { return 0 }
        return (self.limbs.count - 1) * 32 + (32 - last.leadingZeroBitCount)
    }

    func bit(at index: Int) -> Bool {
        guard index >= 0, index / 32 < self.limbs.count else { return false }
        return (self.limbs[index / 32] >> UInt32(index % 32)) & 1 == 1
    }

    /// Minimal big-endian representation; zero becomes an empty `Data`.
    func serialized() -> Data {
        var data = Data()
        data.reserveCapacity(self.limbs.count * 4)
        for limb in self.limbs.reversed() {
            data.append(UInt8(truncatingIfNeeded: limb >> 24))
            data.append(UInt8(truncatingIfNeeded: limb >> 16))
            data.append(UInt8(truncatingIfNeeded: limb >> 8))
            data.append(UInt8(truncatingIfNeeded: limb))
        }
        return data
    }

    func padded(to count: Int) -> Data? {
        let bytes = self.serialized()
        guard bytes.count <= count else { return nil }
        return Data(repeating: 0, count: count - bytes.count) + bytes
    }

    static func < (lhs: Self, rhs: Self) -> Bool {
        if lhs.limbs.count != rhs.limbs.count { return lhs.limbs.count < rhs.limbs.count }
        guard lhs.limbs.count > 0 else { return false }
        for index in stride(from: lhs.limbs.count - 1, through: 0, by: -1) {
            if lhs.limbs[index] != rhs.limbs[index] { return lhs.limbs[index] < rhs.limbs[index] }
        }
        return false
    }

    func adding(_ other: Self) -> Self {
        let count = Swift.max(self.limbs.count, other.limbs.count)
        var result = [UInt32](repeating: 0, count: count + 1)
        var carry: UInt64 = 0
        for index in 0..<count {
            let left = index < self.limbs.count ? UInt64(self.limbs[index]) : 0
            let right = index < other.limbs.count ? UInt64(other.limbs[index]) : 0
            let sum = left + right + carry
            result[index] = UInt32(truncatingIfNeeded: sum)
            carry = sum >> 32
        }
        result[count] = UInt32(truncatingIfNeeded: carry)
        return Self(limbs: result)
    }

    /// Requires `self >= other`; the Apple handshake never subtracts in the other direction.
    func subtracting(_ other: Self) -> Self {
        var result = [UInt32](repeating: 0, count: self.limbs.count)
        var borrow: Int64 = 0
        for index in 0..<self.limbs.count {
            let right = index < other.limbs.count ? Int64(other.limbs[index]) : 0
            var difference = Int64(self.limbs[index]) - right - borrow
            if difference < 0 {
                difference += Int64(1) << 32
                borrow = 1
            } else {
                borrow = 0
            }
            result[index] = UInt32(truncatingIfNeeded: difference)
        }
        return Self(limbs: result)
    }

    func multiplied(by other: Self) -> Self {
        guard !self.isZero, !other.isZero else { return .zero }
        var result = [UInt64](repeating: 0, count: self.limbs.count + other.limbs.count + 1)
        for left in 0..<self.limbs.count {
            var carry: UInt64 = 0
            for right in 0..<other.limbs.count {
                let product = UInt64(self.limbs[left]) * UInt64(other.limbs[right]) + result[left + right] + carry
                result[left + right] = product & 0xFFFF_FFFF
                carry = product >> 32
            }
            var index = left + other.limbs.count
            while carry != 0 {
                let sum = result[index] + carry
                result[index] = sum & 0xFFFF_FFFF
                carry = sum >> 32
                index += 1
            }
        }
        return Self(limbs: result.map { UInt32(truncatingIfNeeded: $0) })
    }
}

/// Montgomery arithmetic modulo an odd 2048-bit modulus. Values stay in `[0, n)`.
struct GGSigningMontgomery {
    private let modulus: [UInt32]
    private let negativeInverse: UInt32
    private let squaredRadix: [UInt32]
    private let one: [UInt32]

    init?(modulus value: GGSigningBigUInt) {
        guard let low = value.limbs.first, low & 1 == 1 else { return nil }
        let count = value.limbs.count
        var inverse: UInt32 = 1
        for _ in 0..<5 { inverse = inverse &* (2 &- low &* inverse) }
        self.modulus = value.limbs
        self.negativeInverse = 0 &- inverse
        // R^2 mod n is reached by repeated modular doubling: 2 * 32 * limbs steps.
        var radixSquare = GGSigningBigUInt.one
        for _ in 0..<(2 * 32 * count) { radixSquare = Self.double(radixSquare, modulus: value) }
        self.squaredRadix = Self.limbs(radixSquare, count: count)
        self.one = Self.limbs(.one, count: count)
    }

    /// `(a * b) / R mod n` for fixed-width operands below the modulus.
    private func multiply(_ left: [UInt32], _ right: [UInt32]) -> [UInt32] {
        let count = self.modulus.count
        var work = [UInt32](repeating: 0, count: count + 2)
        for outer in 0..<count {
            var carry: UInt64 = 0
            for inner in 0..<count {
                let value = UInt64(work[inner]) &+ UInt64(left[inner]) &* UInt64(right[outer]) &+ carry
                work[inner] = UInt32(truncatingIfNeeded: value)
                carry = value >> 32
            }
            var value = UInt64(work[count]) &+ carry
            work[count] = UInt32(truncatingIfNeeded: value)
            work[count + 1] = UInt32(truncatingIfNeeded: value >> 32)

            let factor = UInt32(truncatingIfNeeded: UInt64(work[0]) &* UInt64(self.negativeInverse))
            value = UInt64(work[0]) &+ UInt64(factor) &* UInt64(self.modulus[0])
            carry = value >> 32
            for inner in 1..<count {
                let combined = UInt64(work[inner]) &+ UInt64(factor) &* UInt64(self.modulus[inner]) &+ carry
                work[inner - 1] = UInt32(truncatingIfNeeded: combined)
                carry = combined >> 32
            }
            value = UInt64(work[count]) &+ carry
            work[count - 1] = UInt32(truncatingIfNeeded: value)
            work[count] = UInt32(truncatingIfNeeded: UInt64(work[count + 1]) &+ (value >> 32))
            work[count + 1] = 0
        }
        var result = Array(work[0..<count])
        // The intermediate result is below 2n; a single conditional subtraction is enough,
        // but the high word is folded in to keep operands below the modulus on every path.
        for _ in 0..<2 where work[count] != 0 || !Self.less(result, self.modulus) {
            result = Self.subtract(result, self.modulus)
            work[count] = 0
        }
        return result
    }

    func toMontgomery(_ value: GGSigningBigUInt) -> [UInt32] {
        let operands = Self.limbs(value, count: self.modulus.count)
        return self.multiply(operands, self.squaredRadix)
    }

    func fromMontgomery(_ value: [UInt32]) -> GGSigningBigUInt {
        GGSigningBigUInt(limbs: self.multiply(value, self.one))
    }

    func power(_ base: GGSigningBigUInt, _ exponent: GGSigningBigUInt) -> GGSigningBigUInt {
        guard !exponent.isZero else { return .one }
        let baseValue = self.toMontgomery(base)
        var result = self.toMontgomery(.one)
        for index in stride(from: exponent.bitWidth - 1, through: 0, by: -1) {
            result = self.multiply(result, result)
            if exponent.bit(at: index) { result = self.multiply(result, baseValue) }
        }
        return self.fromMontgomery(result)
    }

    func modMultiply(_ left: GGSigningBigUInt, _ right: GGSigningBigUInt) -> GGSigningBigUInt {
        let value = self.multiply(self.toMontgomery(left), self.toMontgomery(right))
        return self.fromMontgomery(value)
    }

    static func double(_ value: GGSigningBigUInt, modulus: GGSigningBigUInt) -> GGSigningBigUInt {
        let doubled = value.adding(value)
        return doubled < modulus ? doubled : doubled.subtracting(modulus)
    }

    private static func limbs(_ value: GGSigningBigUInt, count: Int) -> [UInt32] {
        var result = [UInt32](repeating: 0, count: count)
        for index in 0..<Swift.min(count, value.limbs.count) { result[index] = value.limbs[index] }
        return result
    }

    private static func less(_ left: [UInt32], _ right: [UInt32]) -> Bool {
        for index in stride(from: left.count - 1, through: 0, by: -1) {
            if left[index] != right[index] { return left[index] < right[index] }
        }
        return false
    }

    private static func subtract(_ left: [UInt32], _ right: [UInt32]) -> [UInt32] {
        var result = [UInt32](repeating: 0, count: left.count)
        var borrow: Int64 = 0
        for index in 0..<left.count {
            var difference = Int64(left[index]) - Int64(right[index]) - borrow
            if difference < 0 {
                difference += Int64(1) << 32
                borrow = 1
            } else {
                borrow = 0
            }
            result[index] = UInt32(truncatingIfNeeded: difference)
        }
        return result
    }
}

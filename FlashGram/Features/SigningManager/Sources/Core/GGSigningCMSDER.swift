import Foundation

/// Range-based reader for the fixed CMS grammar, not a general ASN.1 decoder.
/// No BER/indefinite lengths, high tags, recursive ANY decoding or hidden suffix.
/// Also reused for the narrow developer-certificate field gate. Cryptographic
/// certificate-chain validation still belongs to a separate public Security stage.
final class GGSigningCMSDER {
    struct Node {
        let tag: UInt8
        let encoded: Range<Int>
        let content: Range<Int>
    }

    let data: Data
    private let cancellation: GGSigningCancellation
    private let budget: GGSigningCodeDirectoryBudget
    private var remainingNodes = 4_096

    init(_ data: Data, cancellation: GGSigningCancellation, budget: GGSigningCodeDirectoryBudget,
         maximumBytes: Int = GGSigningCMSBinding.maximumCMSBytes) throws {
        try cancellation.check()
        guard !data.isEmpty, data.count <= maximumBytes else { throw GGSigningCMSBindingError.limit }
        try budget.reserve(metadata: UInt64(data.count), hashed: 0)
        self.data = data.subdata(in: data.startIndex..<data.endIndex)
        self.cancellation = cancellation
        self.budget = budget
    }

    func root() throws -> Node {
        let result = try self.read(at: 0, end: self.data.count)
        guard result.tag == 0x30, result.encoded.upperBound == self.data.count else { throw GGSigningCMSBindingError.malformed }
        return result
    }

    func children(_ node: Node, maximum: Int, sorted: Bool = false) throws -> [Node] {
        try self.cancellation.check()
        guard node.tag & 0x20 != 0 else { throw GGSigningCMSBindingError.malformed }
        var result: [Node] = []
        var cursor = node.content.lowerBound
        while cursor < node.content.upperBound {
            guard result.count < maximum else { throw GGSigningCMSBindingError.limit }
            let next = try self.read(at: cursor, end: node.content.upperBound)
            if sorted, let previous = result.last {
                // DER SET OF ordering is over complete encoded bytes, not OIDs
                // or semantic values. Equality is rejected as a duplicate too.
                guard self.data[previous.encoded].lexicographicallyPrecedes(self.data[next.encoded]) else {
                    throw GGSigningCMSBindingError.malformed
                }
            }
            result.append(next)
            cursor = next.encoded.upperBound
        }
        return result
    }

    func content(_ node: Node, tag: UInt8) throws -> Data {
        guard node.tag == tag else { throw GGSigningCMSBindingError.malformed }
        return try self.copy(node.content)
    }

    func copy(_ range: Range<Int>) throws -> Data {
        try self.cancellation.check()
        guard range.lowerBound >= 0, range.upperBound <= self.data.count else { throw GGSigningCMSBindingError.malformed }
        try self.budget.reserve(metadata: UInt64(range.count), hashed: 0)
        return self.data.subdata(in: range)
    }

    func equals(_ node: Node, tag: UInt8, bytes: [UInt8]) -> Bool {
        return node.tag == tag && self.data[node.content].elementsEqual(bytes)
    }

    func positiveInteger(_ node: Node, maximumBytes: Int) throws -> Data {
        guard node.tag == 0x02, !node.content.isEmpty, node.content.count <= maximumBytes else {
            throw GGSigningCMSBindingError.malformed
        }
        let first = self.data[node.content.lowerBound]
        guard first & 0x80 == 0,
              node.content.count == 1 || first != 0 || self.data[node.content.lowerBound + 1] & 0x80 != 0,
              !self.data[node.content].allSatisfy({ $0 == 0 }) else { throw GGSigningCMSBindingError.malformed }
        return try self.copy(node.content)
    }

    private func read(at start: Int, end: Int) throws -> Node {
        try self.cancellation.check()
        guard self.remainingNodes > 0 else { throw GGSigningCMSBindingError.limit }
        try self.budget.reserve(metadata: 128, hashed: 0)
        self.remainingNodes -= 1
        guard start >= 0, start <= end, end <= self.data.count, end - start >= 2 else {
            throw GGSigningCMSBindingError.malformed
        }
        let tag = self.data[start]
        let initial = self.data[start + 1]
        guard tag != 0, tag & 0x1f != 0x1f else { throw GGSigningCMSBindingError.malformed }
        var cursor = start + 2
        var length = Int(initial)
        if initial & 0x80 != 0 {
            let bytes = Int(initial & 0x7f)
            guard (1...4).contains(bytes), bytes <= end - cursor, self.data[cursor] != 0 else {
                throw GGSigningCMSBindingError.malformed
            }
            length = 0
            for _ in 0..<bytes {
                length = length << 8 | Int(self.data[cursor])
                cursor += 1
            }
            guard length >= 128 else { throw GGSigningCMSBindingError.malformed }
        }
        guard length <= end - cursor else { throw GGSigningCMSBindingError.malformed }
        return Node(tag: tag, encoded: start..<(cursor + length), content: cursor..<(cursor + length))
    }
}

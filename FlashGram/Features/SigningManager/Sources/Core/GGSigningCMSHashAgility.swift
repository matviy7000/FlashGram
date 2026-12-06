import Foundation

/// Only the small XML cdhashes bag emitted by plist writers. No general plist
/// deserializer: duplicate keys, entities/DTD expansion, nested objects and
/// bplist graphs cannot silently collapse into an apparently matching bag.
enum GGSigningCMSHashAgility {
    static func v1(_ data: Data, cancellation: GGSigningCancellation,
                   budget: GGSigningCodeDirectoryBudget) throws -> [Data] {
        try cancellation.check()
        guard !data.isEmpty, data.count <= 16 * 1_024 else { throw GGSigningCMSBindingError.limit }
        try budget.reserve(metadata: UInt64(data.count), hashed: 0)
        var reader = Reader(bytes: Array(data), cancellation: cancellation)
        if reader.prefix([0xef, 0xbb, 0xbf]) { reader.index += 3 }
        for header in ["<?xml version=\"1.0\" encoding=\"UTF-8\"?>", "<?xml version=\"1.0\"?>"] {
            if reader.prefix(Array(header.utf8)) { reader.index += header.utf8.count; break }
        }
        reader.whitespace()
        let declaration = "<!DOCTYPE plist PUBLIC \"-//Apple//DTD PLIST 1.0//EN\" \"http://www.apple.com/DTDs/PropertyList-1.0.dtd\">"
        if reader.prefix(Array(declaration.utf8)) { reader.index += declaration.utf8.count }
        try reader.take("<plist version=\"1.0\">")
        try reader.take("<dict>")
        try reader.take("<key>cdhashes</key>")
        try reader.take("<array>")
        var result: [Data] = []
        while true {
            try cancellation.check()
            reader.whitespace()
            if reader.prefix(Array("</array>".utf8)) { break }
            guard result.count < 6 else { throw GGSigningCMSBindingError.limit }
            try reader.take("<data>")
            var base64: [UInt8] = []
            while reader.index < reader.bytes.count && reader.bytes[reader.index] != 0x3c {
                let byte = reader.bytes[reader.index]
                reader.index += 1
                if Reader.isWhitespace(byte) { continue }
                guard base64.count < 28, (65...90).contains(byte) || (97...122).contains(byte) ||
                        (48...57).contains(byte) || byte == 43 || byte == 47 || byte == 61 else {
                    throw GGSigningCMSBindingError.malformed
                }
                base64.append(byte)
            }
            try reader.take("</data>")
            let text = String(decoding: base64, as: UTF8.self)
            guard let digest = Data(base64Encoded: text), digest.count == 20, digest.base64EncodedString() == text else {
                throw GGSigningCMSBindingError.malformed
            }
            result.append(digest)
        }
        try reader.take("</array>")
        try reader.take("</dict>")
        try reader.take("</plist>")
        reader.whitespace()
        guard !result.isEmpty, reader.index == reader.bytes.count else { throw GGSigningCMSBindingError.malformed }
        try cancellation.check()
        return result
    }

    private struct Reader {
        let bytes: [UInt8]
        let cancellation: GGSigningCancellation
        var index = 0

        func prefix(_ value: [UInt8]) -> Bool {
            return value.count <= self.bytes.count - self.index &&
                self.bytes[self.index..<(self.index + value.count)].elementsEqual(value)
        }

        mutating func whitespace() {
            while self.index < self.bytes.count && Self.isWhitespace(self.bytes[self.index]) { self.index += 1 }
        }

        mutating func take(_ text: String) throws {
            try self.cancellation.check()
            self.whitespace()
            guard self.prefix(Array(text.utf8)) else { throw GGSigningCMSBindingError.malformed }
            self.index += text.utf8.count
        }

        static func isWhitespace(_ byte: UInt8) -> Bool { return byte == 9 || byte == 10 || byte == 13 || byte == 32 }
    }
}

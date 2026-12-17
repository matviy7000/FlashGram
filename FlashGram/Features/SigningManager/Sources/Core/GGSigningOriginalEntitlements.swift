import Foundation

enum GGSigningOriginalEntitlementError: Error, Equatable {
    case unsupportedXML, unsupportedDER, duplicateKey, representationsDiffer
    case inconsistentSlices(String)
    case changedValue(String, String)
}

/// Bounded, narrow decoding of unverified signature payloads. This is NOT a
/// CodeDirectory/CMS verifier, and accepted DER is not proof of Apple interoperability.
enum GGSigningOriginalEntitlements {
    static func xml(_ data: Data, cancellation: GGSigningCancellation) throws -> GGSigningEntitlements {
        try cancellation.check()
        guard !data.isEmpty, data.count <= GGSigningEntitlements.byteLimit else { throw GGSigningCompatibilityError.limit }
        guard var text = String(data: data, encoding: .utf8) else { throw GGSigningOriginalEntitlementError.unsupportedXML }
        // Do not let a conflicting encoding declaration reinterpret our UTF-8
        // bytes. Only inert UTF-8/XML-1.0 headers (or no header) are supported.
        if text.hasPrefix("\u{feff}") { text.removeFirst() }
        for header in ["<?xml version=\"1.0\" encoding=\"UTF-8\"?>", "<?xml version=\"1.0\"?>"] {
            if text.hasPrefix(header) { text.removeFirst(header.count); break }
        }
        guard !text.contains("<?") else { throw GGSigningOriginalEntitlementError.unsupportedXML }
        // Permit only the inert declaration emitted by Apple's plist writer.
        // Strip it before XMLParser; arbitrary DTDs/entities/comments/CDATA never
        // reach the parser, so even internal entity expansion is unavailable.
        let declaration = "<!DOCTYPE plist PUBLIC \"-//Apple//DTD PLIST 1.0//EN\" \"http://www.apple.com/DTDs/PropertyList-1.0.dtd\">"
        if let range = text.range(of: declaration) {
            guard let root = text.range(of: "<plist"), range.upperBound <= root.lowerBound,
                  text[..<range.lowerBound].unicodeScalars.allSatisfy(self.isXMLWhitespace) else {
                throw GGSigningOriginalEntitlementError.unsupportedXML
            }
            text.removeSubrange(range)
        }
        guard !text.contains("<!") else { throw GGSigningOriginalEntitlementError.unsupportedXML }
        let delegate = GGSigningEntitlementXMLDelegate(cancellation: cancellation)
        let parser = XMLParser(data: Data(text.utf8))
        parser.shouldResolveExternalEntities = false
        parser.delegate = delegate
        let parsed = parser.parse()
        if let error = delegate.failure { throw error }
        try cancellation.check()
        guard parsed, delegate.finished else { throw GGSigningOriginalEntitlementError.unsupportedXML }
        return try GGSigningEntitlements(propertyList: delegate.values)
    }

    /// Two DER shapes occur in the wild. A provisioning profile wraps the
    /// dictionary as version-1 application blob 0x70 { INTEGER 1, 0xb0 dictionary }.
    /// A code signature's slot-7 entitlements are a bare SET (0x31) of
    /// SEQUENCE { UTF8String key, value } entries. Dictionary entries, values and
    /// limits are shared; anything else fails closed.
    static func der(_ data: Data, cancellation: GGSigningCancellation) throws -> GGSigningEntitlements {
        try cancellation.check()
        guard !data.isEmpty, data.count <= GGSigningEntitlements.byteLimit else { throw GGSigningCompatibilityError.limit }
        var reader = DERReader(data: data, cancellation: cancellation)
        let outer = try reader.read()
        guard reader.atEnd else { throw GGSigningOriginalEntitlementError.unsupportedDER }
        let dictionary: DERReader
        switch outer.tag {
        case 0x70:
            var contents = DERReader(data: outer.data, cancellation: cancellation)
            guard try contents.read(tag: 0x02) == Data([1]) else { throw GGSigningOriginalEntitlementError.unsupportedDER }
            dictionary = DERReader(data: try contents.read(tag: 0xb0), cancellation: cancellation)
            guard contents.atEnd else { throw GGSigningOriginalEntitlementError.unsupportedDER }
        case 0x31:
            dictionary = DERReader(data: outer.data, cancellation: cancellation)
        default:
            throw GGSigningOriginalEntitlementError.unsupportedDER
        }
        var entries = dictionary
        var values: [String: Any] = [:]
        while !entries.atEnd {
            guard values.count < GGSigningEntitlements.countLimit else { throw GGSigningCompatibilityError.limit }
            var entry = DERReader(data: try entries.read(tag: 0x30), cancellation: cancellation)
            let key = try self.string(try entry.read(tag: 0x0c))
            guard values[key] == nil else { throw GGSigningOriginalEntitlementError.duplicateKey }
            let value = try entry.read()
            switch value.tag {
            case 0x01:
                // DER Boolean true is canonically 0xff, but Apple's code-signature
                // entitlements encode it as 0x01. Both are unambiguous one-byte values.
                guard value.data == Data([0]) || value.data == Data([0xff]) || value.data == Data([0x01]) else {
                    throw GGSigningOriginalEntitlementError.unsupportedDER
                }
                values[key] = value.data != Data([0])
            case 0x0c: values[key] = try self.string(value.data)
            case 0x30:
                var array = DERReader(data: value.data, cancellation: cancellation)
                var strings: [String] = []
                while !array.atEnd {
                    guard strings.count < 256 else { throw GGSigningCompatibilityError.limit }
                    strings.append(try self.string(try array.read(tag: 0x0c)))
                }
                values[key] = strings
            default: throw GGSigningOriginalEntitlementError.unsupportedDER
            }
            guard entry.atEnd else { throw GGSigningOriginalEntitlementError.unsupportedDER }
        }
        try cancellation.check()
        return try GGSigningEntitlements(propertyList: values)
    }

    private static func string(_ data: Data) throws -> String {
        guard data.count <= 4_096, let string = String(data: data, encoding: .utf8) else {
            throw GGSigningOriginalEntitlementError.unsupportedDER
        }
        return string
    }

    fileprivate static func isXMLWhitespace(_ scalar: Unicode.Scalar) -> Bool {
        return scalar.value == 9 || scalar.value == 10 || scalar.value == 13 || scalar.value == 32
    }

    private struct DERReader {
        let data: Data
        let cancellation: GGSigningCancellation
        private var index = 0

        init(data: Data, cancellation: GGSigningCancellation) {
            self.data = data
            self.cancellation = cancellation
        }

        var atEnd: Bool { return self.index == self.data.count }

        mutating func read(tag: UInt8) throws -> Data {
            let value = try self.read()
            guard value.tag == tag else { throw GGSigningOriginalEntitlementError.unsupportedDER }
            return value.data
        }

        mutating func read() throws -> (tag: UInt8, data: Data) {
            try self.cancellation.check()
            guard self.data.count - self.index >= 2 else { throw GGSigningOriginalEntitlementError.unsupportedDER }
            // Data.SubSequence is also Data and can retain a nonzero startIndex.
            let tag = self.data[self.data.startIndex + self.index]
            let initial = self.data[self.data.startIndex + self.index + 1]
            self.index += 2
            guard tag & 0x1f != 0x1f else { throw GGSigningOriginalEntitlementError.unsupportedDER }
            var length = Int(initial)
            if initial & 0x80 != 0 {
                let bytes = Int(initial & 0x7f)
                guard (1...3).contains(bytes), bytes <= self.data.count - self.index,
                      self.data[self.data.startIndex + self.index] != 0 else { throw GGSigningOriginalEntitlementError.unsupportedDER }
                length = 0
                for _ in 0..<bytes {
                    length = (length << 8) | Int(self.data[self.data.startIndex + self.index])
                    self.index += 1
                }
                guard length >= 128 else { throw GGSigningOriginalEntitlementError.unsupportedDER }
            }
            guard length <= self.data.count - self.index else { throw GGSigningOriginalEntitlementError.unsupportedDER }
            let start = self.data.startIndex + self.index
            let result = self.data.subdata(in: start..<(start + length))
            self.index += length
            return (tag, result)
        }
    }
}

private final class GGSigningEntitlementXMLDelegate: NSObject, XMLParserDelegate {
    let cancellation: GGSigningCancellation
    private var stack: [String] = []
    private var text = ""
    private var pendingKey: String?
    private var array: [String] = []
    private var rootSeen = false
    private var dictionarySeen = false
    private(set) var values: [String: Any] = [:]
    private(set) var finished = false
    private(set) var failure: Error?

    init(cancellation: GGSigningCancellation) { self.cancellation = cancellation }

    private func reject(_ parser: XMLParser, _ error: Error = GGSigningOriginalEntitlementError.unsupportedXML) {
        if self.failure == nil { self.failure = error }
        parser.abortParsing()
    }

    private func check(_ parser: XMLParser) -> Bool {
        guard self.failure == nil else { return false }
        do { try self.cancellation.check(); return true }
        catch { self.reject(parser, error); return false }
    }

    func parser(_ parser: XMLParser, didStartElement element: String, namespaceURI: String?, qualifiedName: String?, attributes: [String: String]) {
        guard self.check(parser), !self.finished else { self.reject(parser); return }
        var allowed = false
        switch self.stack {
        case []:
            allowed = element == "plist" && attributes == ["version": "1.0"] && !self.rootSeen
            self.rootSeen = true
        case ["plist"]:
            allowed = element == "dict" && attributes.isEmpty && !self.dictionarySeen
            self.dictionarySeen = true
        case ["plist", "dict"]:
            if self.pendingKey == nil {
                allowed = element == "key" && attributes.isEmpty && self.values.count < GGSigningEntitlements.countLimit
            } else {
                allowed = ["string", "true", "false", "array"].contains(element) && attributes.isEmpty
                if element == "array" { self.array = [] }
            }
        case ["plist", "dict", "array"]:
            allowed = element == "string" && attributes.isEmpty && self.array.count < 256
        default: break
        }
        guard allowed else { self.reject(parser); return }
        self.text = ""
        self.stack.append(element)
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        guard self.check(parser) else { return }
        if self.stack.last == "string" || self.stack.last == "key" {
            let limit = self.stack.last == "key" ? 1_024 : 4_096
            guard string.utf8.count <= limit - self.text.utf8.count else {
                self.reject(parser, GGSigningCompatibilityError.limit); return
            }
            self.text += string
        } else if !string.unicodeScalars.allSatisfy(GGSigningOriginalEntitlements.isXMLWhitespace) {
            self.reject(parser)
        }
    }

    func parser(_ parser: XMLParser, didEndElement element: String, namespaceURI: String?, qualifiedName: String?) {
        guard self.check(parser), self.stack.last == element else { self.reject(parser); return }
        switch element {
        case "key":
            guard !self.text.isEmpty, self.values[self.text] == nil else {
                self.reject(parser, GGSigningOriginalEntitlementError.duplicateKey); return
            }
            self.pendingKey = self.text
        case "string":
            if self.stack.count == 4 { self.array.append(self.text) }
            else { self.store(self.text, parser: parser) }
        case "true": self.store(true, parser: parser)
        case "false": self.store(false, parser: parser)
        case "array": self.store(self.array, parser: parser)
        case "dict":
            guard self.pendingKey == nil else { self.reject(parser); return }
        case "plist": self.finished = self.dictionarySeen
        default: self.reject(parser); return
        }
        self.stack.removeLast()
        self.text = ""
    }

    private func store(_ value: Any, parser: XMLParser) {
        guard let key = self.pendingKey else { self.reject(parser); return }
        self.values[key] = value
        self.pendingKey = nil
    }

    func parser(_ parser: XMLParser, foundProcessingInstructionWithTarget target: String, data: String?) { self.reject(parser) }
    func parser(_ parser: XMLParser, foundSkippedEntityName name: String) { self.reject(parser) }
    func parser(_ parser: XMLParser, resolveExternalEntityName name: String, systemID: String?) -> Data? {
        self.reject(parser)
        return nil
    }
}

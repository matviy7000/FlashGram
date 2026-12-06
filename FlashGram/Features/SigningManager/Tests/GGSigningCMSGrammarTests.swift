import Foundation
import XCTest

/// Grammar/budget tests only; CMSBindingTests separately exercise public SecKey.
final class GGSigningCMSGrammarTests: XCTestCase {
    func testCanonicalDERShortAndLongLengthsNormalizeDataSliceIndices() throws {
        for count in [0, 1, 127, 128, 255, 256, 65_536] {
            let bytes = self.tlv(0x30, Data(repeating: 0x55, count: count))
            var prefixed = Data([0xff]) + bytes
            prefixed.removeFirst()
            let reader = try self.reader(prefixed)
            let node = try reader.root()
            XCTAssertEqual(node.encoded, 0..<bytes.count)
            XCTAssertEqual(try reader.copy(node.content), Data(repeating: 0x55, count: count))
        }
    }

    func testDERRejectsBERHighTagsNonminimalLengthsTruncationAndSuffix() throws {
        let invalid: [[UInt8]] = [
            [0x30], [0x30, 0x80, 0, 0], [0x30, 0x81, 0], [0x30, 0x82, 0, 0x80],
            [0x30, 0x85, 1, 0, 0, 0, 0], [0x30, 0x82, 1], [0x30, 2, 1],
            [0x30, 0, 0], [0x31, 0], [0, 0], [0x3f, 0]
        ]
        for bytes in invalid {
            self.assertCMSError(.malformed) { _ = try self.reader(Data(bytes)).root() }
        }
        let reader = try self.reader(Data([0x30, 4, 0x02, 1, 1, 0xff]))
        self.assertCMSError(.malformed) { _ = try reader.children(reader.root(), maximum: 2) }
        let highTag = try self.reader(Data([0x30, 2, 0x1f, 0]))
        self.assertCMSError(.malformed) { _ = try highTag.children(highTag.root(), maximum: 2) }
    }

    func testDERSetOrderUsesEntireEncodingAndRejectsExactDuplicates() throws {
        // DER order compares tag/length/content, not the INTEGER's numeric value.
        let one = Data([2, 1, 1])
        let large = Data([2, 2, 0, 0x80])
        let reader = try self.reader(self.tlv(0x30, one + large))
        XCTAssertEqual(try reader.children(reader.root(), maximum: 2, sorted: true).count, 2)
        for content in [large + one, one + one] {
            let bad = try self.reader(self.tlv(0x30, content))
            self.assertCMSError(.malformed) { _ = try bad.children(bad.root(), maximum: 2, sorted: true) }
        }
        let primitive = try XCTUnwrap(reader.children(reader.root(), maximum: 2).first)
        self.assertCMSError(.malformed) { _ = try reader.children(primitive, maximum: 2) }
        self.assertCMSError(.limit) { _ = try reader.children(reader.root(), maximum: 1) }
    }

    func testPositiveIntegersRejectNegativeZeroNonminimalAndOversizedValues() throws {
        for content in [Data([1]), Data([0, 0x80]), Data([0x7f])] {
            let reader = try self.reader(self.tlv(0x30, self.tlv(2, content)))
            let node = try XCTUnwrap(reader.children(reader.root(), maximum: 1).first)
            XCTAssertEqual(try reader.positiveInteger(node, maximumBytes: 2), content)
        }
        for content in [Data(), Data([0]), Data([0x80]), Data([0, 1]), Data([0, 0, 0x80]), Data([1, 2, 3])] {
            let reader = try self.reader(self.tlv(0x30, self.tlv(2, content)))
            let node = try XCTUnwrap(reader.children(reader.root(), maximum: 1).first)
            self.assertCMSError(.malformed) { _ = try reader.positiveInteger(node, maximumBytes: 2) }
        }
    }

    func testDERNodeAndCopyBudgetsAreCumulativeAndReservedBeforeCopies() throws {
        let bytes = Data([0x30, 3, 2, 1, 1])
        let budget = GGSigningCodeDirectoryBudget(metadataBytes: UInt64(bytes.count + 2 * 128 + 1))
        let reader = try self.reader(bytes, budget: budget)
        let root = try reader.root()
        let child = try XCTUnwrap(reader.children(root, maximum: 1).first)
        XCTAssertEqual(try reader.positiveInteger(child, maximumBytes: 1), Data([1]))
        XCTAssertThrowsError(try reader.copy(child.content)) { XCTAssertEqual($0 as? GGSigningCodeDirectoryError, .limitExceeded) }
        self.assertCMSError(.malformed) { _ = try reader.copy(-1..<0) }
        self.assertCMSError(.malformed) { _ = try reader.copy(0..<(bytes.count + 1)) }
        for count in [4_095, 4_096] {
            let large = try self.reader(self.tlv(0x30, Data(Array(repeating: [UInt8(2), 1, 1], count: count).joined())))
            let node = try large.root()
            if count == 4_095 {
                XCTAssertEqual(try large.children(node, maximum: 4_096).count, count)
                self.assertCMSError(.limit) { _ = try large.root() }
            } else {
                self.assertCMSError(.limit) { _ = try large.children(node, maximum: 4_096) }
            }
        }
    }

    func testCanonicalV1XMLWithBOMDeclarationWhitespaceAndExactDataOrder() throws {
        let first = Data(repeating: 0x11, count: 20)
        let second = Data(repeating: 0x22, count: 20)
        let data = [first, second].map { "<data>\n\t" + $0.base64EncodedString() + "\r\n</data>" }.joined()
        let body = self.xml(data)
        let declaration = "<!DOCTYPE plist PUBLIC \"-//Apple//DTD PLIST 1.0//EN\" \"http://www.apple.com/DTDs/PropertyList-1.0.dtd\">"
        for prefix in ["", "<?xml version=\"1.0\"?>\n", "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n" + declaration + "\n"] {
            for bom in [Data(), Data([0xef, 0xbb, 0xbf])] {
                XCTAssertEqual(try self.v1(bom + Data((prefix + body + " \t\r\n").utf8)), [first, second])
            }
        }
        let reversed = self.xml("<data>" + second.base64EncodedString() + "</data><data>" + first.base64EncodedString() + "</data>")
        XCTAssertEqual(try self.v1(Data(reversed.utf8)), [second, first]) // Binding, not parsing, checks expected order.
    }

    func testV1RejectsGeneralPlistsEntitiesCommentsDuplicateKeysAndNoncanonicalBase64() throws {
        let canonical = Data(repeating: 0, count: 20).base64EncodedString()
        for entry in ["", "<data/>", "<string>" + canonical + "</string>", "<data>&amp;</data>",
                      "<data>" + String(canonical.dropLast()) + "</data>", "<data>" + canonical + "=</data>",
                      "<data>" + String(canonical.dropLast(2)) + "B=</data>",
                      "<data>" + Data(repeating: 0, count: 19).base64EncodedString() + "</data>"] {
            self.assertCMSError(.malformed) { _ = try self.v1(Data(self.xml(entry).utf8)) }
        }
        let valid = self.xml("<data>" + canonical + "</data>")
        for invalid in [valid + "suffix", valid.replacingOccurrences(of: "<dict>", with: "<dict><!--comment-->"),
                        valid.replacingOccurrences(of: "</dict>", with: "<key>cdhashes</key><array/></dict>"),
                        "<!DOCTYPE plist [<!ENTITY x \"" + canonical + "\">]>" + valid,
                        valid.replacingOccurrences(of: "<array>", with: "<array><array>"),
                        valid.replacingOccurrences(of: "version=\"1.0\"", with: "version='1.0'")] {
            self.assertCMSError(.malformed) { _ = try self.v1(Data(invalid.utf8)) }
        }
        self.assertCMSError(.malformed) { _ = try self.v1(Data("bplist00".utf8)) }
        self.assertCMSError(.limit) { _ = try self.v1(Data(self.xml(Array(repeating: "<data>" + canonical + "</data>", count: 7).joined()).utf8)) }
        self.assertCMSError(.limit) { _ = try self.v1(Data(repeating: 0, count: 16_385)) }
    }

    func testGrammarCancellationWinsBeforeAllocationAndOnEverySubsequentEntry() throws {
        let cancellation = GGSigningCancellation()
        let reader = try self.reader(Data([0x30, 3, 2, 1, 1]), cancellation: cancellation)
        let root = try reader.root()
        cancellation.cancel()
        let operations: [() throws -> Void] = [
            { _ = try reader.root() }, { _ = try reader.children(root, maximum: 1) },
            { _ = try reader.copy(root.encoded) },
            { _ = try self.reader(Data(), cancellation: cancellation, budget: GGSigningCodeDirectoryBudget(metadataBytes: 0)) },
            { _ = try self.v1(Data(), cancellation: cancellation, budget: GGSigningCodeDirectoryBudget(metadataBytes: 0)) }
        ]
        for operation in operations {
            XCTAssertThrowsError(try operation()) { XCTAssertEqual($0 as? GGSigningError, .cancelled) }
        }
        let bytes = Data(self.xml("<data>" + Data(repeating: 0, count: 20).base64EncodedString() + "</data>").utf8)
        let budget = GGSigningCodeDirectoryBudget(metadataBytes: UInt64(bytes.count))
        _ = try self.v1(bytes, budget: budget)
        XCTAssertThrowsError(try self.v1(bytes, budget: budget)) { XCTAssertEqual($0 as? GGSigningCodeDirectoryError, .limitExceeded) }
    }

    private func reader(_ data: Data, cancellation: GGSigningCancellation = GGSigningCancellation(),
                        budget: GGSigningCodeDirectoryBudget = GGSigningCodeDirectoryBudget()) throws -> GGSigningCMSDER {
        return try GGSigningCMSDER(data, cancellation: cancellation, budget: budget)
    }

    private func v1(_ data: Data, cancellation: GGSigningCancellation = GGSigningCancellation(),
                    budget: GGSigningCodeDirectoryBudget = GGSigningCodeDirectoryBudget()) throws -> [Data] {
        return try GGSigningCMSHashAgility.v1(data, cancellation: cancellation, budget: budget)
    }

    private func xml(_ contents: String) -> String {
        return "<plist version=\"1.0\"><dict><key>cdhashes</key><array>" + contents + "</array></dict></plist>"
    }

    private func tlv(_ tag: UInt8, _ contents: Data) -> Data {
        var size = contents.count
        var length: [UInt8] = []
        if size < 128 { length = [UInt8(size)] }
        else {
            while size > 0 { length.insert(UInt8(size & 255), at: 0); size >>= 8 }
            length.insert(0x80 | UInt8(length.count), at: 0)
        }
        return Data([tag] + length) + contents
    }

    private func assertCMSError(_ expected: GGSigningCMSBindingError, file: StaticString = #filePath, line: UInt = #line,
                                _ operation: () throws -> Void) {
        XCTAssertThrowsError(try operation(), file: file, line: line) { XCTAssertEqual($0 as? GGSigningCMSBindingError, expected, file: file, line: line) }
    }
}

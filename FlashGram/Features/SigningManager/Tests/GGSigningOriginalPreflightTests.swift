import Foundation
import XCTest

/// Synthetic, non-installable Mach-O/CMS/IPA bytes. Passing these tests establishes
/// neither Apple signature verification nor native runtime/installation acceptance.
final class GGSigningOriginalPreflightTests: XCTestCase {
    private var scratch: URL!

    override func setUpWithError() throws {
        self.scratch = FileManager.default.temporaryDirectory.appendingPathComponent("GGOriginalPreflight-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: self.scratch, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let scratch { try FileManager.default.removeItem(at: scratch) }
    }

    func testXMLAndDERDecodeTypedValuesWithoutLosingOrderOrUnicodeBytes() throws {
        let input: [String: Any] = ["enabled": true, "disabled": false, "name": "cafe\u{301} & music",
            "groups": ["group.two", "group.one"], "empty-array": [String]()]
        let expected = try GGSigningEntitlements(propertyList: input)
        XCTAssertEqual(try self.xml(OriginalEntitlementFixture.xml(input)), expected)
        XCTAssertEqual(try self.der(OriginalEntitlementFixture.der(input)), expected)
        let inspected = try self.inspect(OriginalEntitlementFixture.macho(xml: OriginalEntitlementFixture.xml(input), der: OriginalEntitlementFixture.der(input)))
        XCTAssertEqual(inspected[0].entitlements, expected)
        XCTAssertEqual(inspected[0].inventory.entitlementKeys, input.keys.sorted())
        XCTAssertTrue(inspected[0].hasXMLEntitlements)
        XCTAssertTrue(inspected[0].inventory.hasDEREntitlements)
    }

    func testXMLRejectsDuplicateKeysEvenIfFoundationWouldKeepOneValue() throws {
        let data = OriginalEntitlementFixture.xmlBody("<key>name</key><string>one</string><key>name</key><string>two</string>")
        XCTAssertThrowsError(try self.xml(data)) { XCTAssertEqual($0 as? GGSigningOriginalEntitlementError, .duplicateKey) }
        XCTAssertThrowsError(try self.inspect(OriginalEntitlementFixture.macho(xml: data)))
    }

    func testXMLRejectsUnknownShapesDTDExpansionAndAmbiguousStructure() {
        let bodies = ["<key>x</key><integer>1</integer>", "<key>x</key><data>AA==</data>",
            "<key>x</key><dict/>", "<key>x</key><array><true/></array>", "<key>x</key>",
            "<key>x</key><true>text</true>", "<key>x</key><string flag=\"1\">one</string>",
            "<key>x</key><string><![CDATA[text]]></string>", "<key>x</key><string>&unknown;</string>",
            "<key>x</key><array><array/></array>", "<key>x</key><string/>",
            "<key>x</key><array><string>same</string><string>same</string></array>"]
        for body in bodies { XCTAssertThrowsError(try self.xml(OriginalEntitlementFixture.xmlBody(body)), body) }
        for document in ["<!DOCTYPE plist [<!ENTITY x 'expanded'>]><plist version=\"1.0\"><dict/></plist>",
            "<!DOCTYPE plist SYSTEM 'https://example.invalid/external.dtd'><plist version=\"1.0\"><dict/></plist>",
            "<plist version=\"1.0\"><dict/><dict/></plist>", "<plist version=\"1.0\"><dict/></plist>trailing",
            "<?unknown instruction?><plist version=\"1.0\"><dict/></plist>"] {
            XCTAssertThrowsError(try self.xml(Data(document.utf8)))
        }
    }

    func testXMLRejectsBinaryAndUTF16RatherThanGuessingAnEncoding() throws {
        let plist: [String: Any] = ["name": "one"]
        let binary = try PropertyListSerialization.data(fromPropertyList: plist, format: .binary, options: 0)
        XCTAssertThrowsError(try self.xml(binary))
        let utf16 = try XCTUnwrap(String(data: OriginalEntitlementFixture.xml(plist), encoding: .utf8)?.data(using: .utf16))
        XCTAssertThrowsError(try self.xml(utf16))
    }

    func testXMLRejectsConflictingEncodingDeclarationsAndAcceptsOnlyInertUTF8Headers() throws {
        let body = "<plist version=\"1.0\"><dict><key>name</key><string>café</string></dict></plist>"
        let expected = try GGSigningEntitlements(propertyList: ["name": "café"])
        for header in ["", "<?xml version=\"1.0\"?>", "<?xml version=\"1.0\" encoding=\"UTF-8\"?>"] {
            XCTAssertEqual(try self.xml(Data((header + body).utf8)), expected)
            XCTAssertEqual(try self.xml(Data(("\u{feff}" + header + body).utf8)), expected)
        }
        for header in ["<?xml version=\"1.0\" encoding=\"ISO-8859-1\"?>", "<?xml version=\"1.0\" encoding=\"UTF-16\"?>",
            "<?xml version=\"1.1\" encoding=\"UTF-8\"?>", "<?xml version=\"1.0\" standalone=\"yes\"?>",
            "<?xml version=\"1.0\"?><?xml version=\"1.0\"?>"] {
            XCTAssertThrowsError(try self.xml(Data((header + body).utf8))) {
                XCTAssertEqual($0 as? GGSigningOriginalEntitlementError, .unsupportedXML)
            }
        }
    }

    func testDERHandlesNonzeroDataIndicesWithoutReadingThePrefixOrTrapping() throws {
        let input: [String: Any] = ["name": String(repeating: "é", count: 90), "enabled": true]
        let bytes = try OriginalEntitlementFixture.der(input)
        let padded = Data(repeating: 0xff, count: 11) + bytes
        let sliced = padded.dropFirst(11)
        XCTAssertEqual(sliced.startIndex, 11)
        XCTAssertEqual(try self.der(sliced), try GGSigningEntitlements(propertyList: input))
        for count in 0..<bytes.count {
            XCTAssertThrowsError(try self.der(sliced.prefix(count)), "nonzero-index length \(count)")
        }
    }

    func testDERRejectsDuplicatesUnknownVersionsAndWrongValueTags() throws {
        let entry = OriginalEntitlementFixture.entry("name", tag: 0x0c, payload: Data("one".utf8))
        XCTAssertThrowsError(try self.der(OriginalEntitlementFixture.wrapper(entry + entry))) {
            XCTAssertEqual($0 as? GGSigningOriginalEntitlementError, .duplicateKey)
        }
        for version in [Data(), Data([0]), Data([2]), Data([0, 1])] {
            XCTAssertThrowsError(try self.der(OriginalEntitlementFixture.wrapper(entry, version: version)))
        }
        for (tag, payload) in [(UInt8(0x02), Data([1])), (0x04, Data([1])), (0xb0, Data()), (0x01, Data([2])),
            (0x01, Data([0, 0xff])), (0x0c, Data([0xff])), (0x30, OriginalEntitlementFixture.tlv(0x01, Data([0xff])))] {
            XCTAssertThrowsError(try self.der(OriginalEntitlementFixture.wrapper(OriginalEntitlementFixture.entry("x", tag: tag, payload: payload))))
        }
        // Apple's code-signature DER entitlements encode BOOLEAN TRUE as 0x01, so
        // both 0x01 and 0xff are accepted as true while 0x00 stays false.
        XCTAssertEqual(try self.der(OriginalEntitlementFixture.wrapper(OriginalEntitlementFixture.entry("x", tag: 0x01, payload: Data([1])))),
                       try GGSigningEntitlements(propertyList: ["x": true]))
    }

    func testDERAcceptsAppleCodeSignatureSetShape() throws {
        // Slot-7 entitlements are a bare SET of SEQUENCE entries, not the
        // provisioning profile's 0x70 wrapper.
        let entries = OriginalEntitlementFixture.entry("application-identifier", tag: 0x0c, payload: Data("TEAM.test".utf8))
            + OriginalEntitlementFixture.entry("get-task-allow", tag: 0x01, payload: Data([1]))
        let set = OriginalEntitlementFixture.tlv(0x31, entries)
        XCTAssertEqual(try self.der(set), try GGSigningEntitlements(propertyList: ["application-identifier": "TEAM.test", "get-task-allow": true]))
        XCTAssertThrowsError(try self.der(OriginalEntitlementFixture.tlv(0x30, entries)))
    }

    func testDERRejectsEveryTruncationBERNonminimalLengthsAndTrailingBytes() throws {
        let data = try OriginalEntitlementFixture.der(["name": String(repeating: "a", count: 180), "enabled": true])
        for count in 0..<data.count { XCTAssertThrowsError(try self.der(Data(data.prefix(count))), "length \(count)") }
        let empty = OriginalEntitlementFixture.wrapper(Data())
        XCTAssertThrowsError(try self.der(empty + Data([0])))
        XCTAssertThrowsError(try self.der(Data([0x70, 0x80]) + Data(empty.dropFirst(2)) + Data([0, 0])))
        XCTAssertThrowsError(try self.der(Data([0x70, 0x81, empty[1]]) + Data(empty.dropFirst(2))))
        XCTAssertThrowsError(try self.der(Data([0x70, 0x82, 0, empty[1]]) + Data(empty.dropFirst(2))))
        XCTAssertThrowsError(try self.der(Data([0x7f, 0x01, 0])))
    }

    func testDecodersEnforceInputKeyArrayAndTextBudgetsAndEarlyCancellation() throws {
        let tooLarge = Data(repeating: 32, count: GGSigningEntitlements.byteLimit + 1)
        for decode in [self.xml, self.der] {
            XCTAssertThrowsError(try decode(tooLarge)) { XCTAssertEqual($0 as? GGSigningCompatibilityError, .limit) }
        }
        XCTAssertThrowsError(try self.xml(OriginalEntitlementFixture.xmlBody("<key>x</key><string>" + String(repeating: "a", count: 4_097) + "</string>")))
        XCTAssertThrowsError(try self.xml(OriginalEntitlementFixture.xmlBody("<key>x</key><array>" + String(repeating: "<string>a</string>", count: 257) + "</array>")))
        let keys = (0...GGSigningEntitlements.countLimit).map { "<key>x\($0)</key><true/>" }.joined()
        XCTAssertThrowsError(try self.xml(OriginalEntitlementFixture.xmlBody(keys)))
        let cancellation = GGSigningCancellation()
        cancellation.cancel()
        XCTAssertThrowsError(try GGSigningOriginalEntitlements.xml(Data([0]), cancellation: cancellation)) { XCTAssertEqual($0 as? GGSigningError, .cancelled) }
        XCTAssertThrowsError(try GGSigningOriginalEntitlements.der(Data([0]), cancellation: cancellation)) { XCTAssertEqual($0 as? GGSigningError, .cancelled) }
    }

    func testRepresentationMismatchIncludesBooleanTypeUnicodeBytesAndArrayOrder() throws {
        let xml = try OriginalEntitlementFixture.xml(["name": "café", "groups": ["one", "two"], "enabled": true])
        let variants: [[String: Any]] = [["name": "cafe\u{301}", "groups": ["one", "two"], "enabled": true],
            ["name": "café", "groups": ["two", "one"], "enabled": true],
            ["name": "café", "groups": ["one", "two"], "enabled": false]]
        for input in variants {
            XCTAssertThrowsError(try self.inspect(OriginalEntitlementFixture.macho(xml: xml, der: OriginalEntitlementFixture.der(input)))) {
                XCTAssertEqual($0 as? GGSigningOriginalEntitlementError, .representationsDiffer)
            }
        }
    }

    func testDEROnlyAndAbsentVersusEmptySlotsAreNotConfused() throws {
        let der = try OriginalEntitlementFixture.der(["enabled": true])
        let inspected = try self.inspect(OriginalEntitlementFixture.macho(der: der))[0]
        XCTAssertFalse(inspected.hasXMLEntitlements)
        XCTAssertTrue(inspected.inventory.entitlementKeys.isEmpty)
        XCTAssertEqual(inspected.entitlements?.values["enabled"], .boolean(true))
        XCTAssertNil(try self.inspect(SigningFixture.macho())[0].entitlements)
        XCTAssertEqual(try self.inspect(OriginalEntitlementFixture.macho(xml: OriginalEntitlementFixture.xml([:])))[0].entitlements?.values.count, 0)
    }

    func testHiddenEntitlementSlotAndDuplicateSlotsAreRejected() throws {
        let xml = try OriginalEntitlementFixture.xml(["enabled": true])
        for slot in [UInt32(5), 9] {
            let data = OriginalEntitlementFixture.macho(xml: xml, extraSlot: (slot, 0xfade7171, xml))
            XCTAssertThrowsError(try self.inspect(data)) { XCTAssertEqual($0 as? GGSigningError, .malformedMachO) }
        }
    }

    func testMachOSlicesConsumeOneBudgetAndCancelBeforeOpeningAFile() throws {
        let data = try OriginalEntitlementFixture.macho(xml: OriginalEntitlementFixture.xml(["enabled": true]))
        let budget = GGSigningMetadataBudget(bytes: UInt64(data.count - 32))
        let url = try self.file(data)
        XCTAssertEqual(try GGSigningMachOParser.reinspectEntitlements(url: url, cancellation: GGSigningCancellation(), metadataBudget: budget).count, 1)
        XCTAssertThrowsError(try GGSigningMachOParser.reinspectEntitlements(url: url, cancellation: GGSigningCancellation(), metadataBudget: budget)) {
            XCTAssertEqual($0 as? GGSigningError, .archiveLimit)
        }
        let cancellation = GGSigningCancellation()
        cancellation.cancel()
        XCTAssertThrowsError(try GGSigningMachOParser.reinspectEntitlements(url: self.scratch.appendingPathComponent("missing"),
            cancellation: cancellation, metadataBudget: GGSigningMetadataBudget(bytes: 0))) { XCTAssertEqual($0 as? GGSigningError, .cancelled) }
    }

    func testFatInventoryUsesTheExactCPUAndSubtypePairInBothTableWidths() throws {
        let xml = try OriginalEntitlementFixture.xml(["enabled": true])
        let first = OriginalEntitlementFixture.macho(xml: xml, subtype: 0)
        let second = OriginalEntitlementFixture.macho(xml: xml, subtype: 2)
        for wide in [false, true] {
            let data = OriginalEntitlementFixture.fat(first, second, wide: wide)
            let inspected = try self.inspect(data)
            XCTAssertEqual(inspected.count, 2)
            XCTAssertEqual(inspected.map { $0.inventory.cpuType }, [UInt32(0x0100000c), 0x0100000c])
            XCTAssertEqual(inspected.map { $0.entitlements }, [inspected[0].entitlements, inspected[0].entitlements])
            XCTAssertEqual(try GGSigningMachOParser.parse(url: self.file(data), cancellation: GGSigningCancellation()).count, 2)

            let stride = wide ? 32 : 20
            // Mismatches must fail, even though both slices contain readable
            // entitlements. CPU capability/subtype bits are compared exactly.
            for field in [0, 4] {
                var changed = data
                let offset = 8 + stride + field
                changed.putBE32(offset, changed.be32(offset) ^ 0x80000000)
                XCTAssertThrowsError(try self.inspect(changed)) { XCTAssertEqual($0 as? GGSigningError, .malformedMachO) }
            }
            let duplicate = OriginalEntitlementFixture.fat(first, first, wide: wide)
            XCTAssertThrowsError(try self.inspect(duplicate)) { XCTAssertEqual($0 as? GGSigningError, .malformedMachO) }
            if wide {
                var reserved = data
                reserved.putBE32(8 + stride + 28, 1)
                XCTAssertThrowsError(try self.inspect(reserved)) { XCTAssertEqual($0 as? GGSigningError, .malformedMachO) }
            }
        }
    }

    func testFatInventoryReservesTheTableBeforeReadingAndSharesTheSliceBudget() throws {
        let xml = try OriginalEntitlementFixture.xml(["enabled": true])
        let first = OriginalEntitlementFixture.macho(xml: xml)
        let second = OriginalEntitlementFixture.macho(xml: xml, subtype: 2)
        for wide in [false, true] {
            let data = OriginalEntitlementFixture.fat(first, second, wide: wide)
            let tableBytes = 2 * (wide ? 32 : 20)
            let exact = UInt64(tableBytes + first.count - 32 + second.count - 32)
            let url = try self.file(data)
            XCTAssertEqual(try GGSigningMachOParser.reinspectEntitlements(url: url, cancellation: GGSigningCancellation(),
                metadataBudget: GGSigningMetadataBudget(bytes: exact)).count, 2)
            XCTAssertThrowsError(try GGSigningMachOParser.reinspectEntitlements(url: url, cancellation: GGSigningCancellation(),
                metadataBudget: GGSigningMetadataBudget(bytes: exact - 1))) { XCTAssertEqual($0 as? GGSigningError, .archiveLimit) }
            let truncated = try self.file(Data(data.prefix(8)))
            XCTAssertThrowsError(try GGSigningMachOParser.reinspectEntitlements(url: truncated, cancellation: GGSigningCancellation(),
                metadataBudget: GGSigningMetadataBudget(bytes: UInt64(tableBytes - 1)))) {
                XCTAssertEqual($0 as? GGSigningError, .archiveLimit) // Not a later short-read error.
            }
        }
    }

    func testHashCheckedOriginalPreflightPreservesLibraryAndNeverClaimsVerification() throws {
        let input = PreflightFixture.identity().merging(["get-task-allow": true, "keychain-access-groups": [PreflightFixture.prefix + ".test.a"],
            "com.apple.security.application-groups": ["group.test.shared"]], uniquingKeysWith: { _, new in new })
        let binary = try OriginalEntitlementFixture.macho(xml: OriginalEntitlementFixture.xml(input), der: OriginalEntitlementFixture.der(input))
        let (store, application, bytes) = try self.importIPA(binary)
        let metadata = try Data(contentsOf: self.savedURL(store, application, "metadata.json"))
        let result = try self.preflight(store, application, input)
        XCTAssertTrue(result.isMetadataCompatible)
        XCTAssertTrue(result.requiresCryptographicVerification)
        XCTAssertFalse(try XCTUnwrap(result.assignments.first).compatibility.metadata.cmsVerified)
        XCTAssertEqual(result.originalArchiveSHA256, application.archiveSHA256)
        XCTAssertEqual(try store.load(), [application])
        XCTAssertEqual(try Data(contentsOf: self.savedURL(store, application, "metadata.json")), metadata)
        XCTAssertEqual(try Data(contentsOf: self.savedURL(store, application, "original.ipa")), bytes)
        XCTAssertEqual(application.signature, .unknown)
        XCTAssertEqual(application.installation, .unknown)
        XCTAssertNil(application.lastSignedAt)
        let exported = try store.createExport(id: application.id, cancellation: GGSigningCancellation())
        XCTAssertEqual(try Data(contentsOf: exported), bytes)
        try store.discardExport(exported)
        try self.assertEmptyStaging(store)
    }

    func testValueRewriteIsBlockedEvenWhenRequestedValueFitsProfileGrants() throws {
        for (key, old, new) in [("keychain-access-groups", [PreflightFixture.prefix + ".old"] as Any, [PreflightFixture.prefix + ".new"] as Any),
            ("com.apple.security.application-groups", ["group.test.shared"] as Any, [String]() as Any),
            ("com.apple.developer.usernotifications.communication", true as Any, false as Any)] {
            var input = PreflightFixture.identity()
            input[key] = old
            let (store, application, bytes) = try self.importIPA(OriginalEntitlementFixture.macho(xml: OriginalEntitlementFixture.xml(input)))
            var requested = input
            requested[key] = new
            XCTAssertThrowsError(try self.preflight(store, application, requested)) {
                XCTAssertEqual($0 as? GGSigningOriginalEntitlementError, .changedValue(PreflightFixture.root, key))
            }
            XCTAssertEqual(try Data(contentsOf: self.savedURL(store, application, "original.ipa")), bytes)
            try self.assertEmptyStaging(store)
        }
    }

    func testOldIdentityIsNeverRewrittenAndOnlyDebuggingMayBeDisabled() throws {
        var input = PreflightFixture.identity()
        input["application-identifier"] = "OLDPREFIX.test.a"
        let (oldStore, oldApplication, _) = try self.importIPA(OriginalEntitlementFixture.macho(xml: OriginalEntitlementFixture.xml(input)))
        XCTAssertThrowsError(try self.preflight(oldStore, oldApplication, PreflightFixture.identity())) {
            XCTAssertEqual($0 as? GGSigningOriginalEntitlementError, .changedValue(PreflightFixture.root, "application-identifier"))
        }
        input = PreflightFixture.identity()
        input["get-task-allow"] = true
        let (store, application, _) = try self.importIPA(OriginalEntitlementFixture.macho(xml: OriginalEntitlementFixture.xml(input)))
        input["get-task-allow"] = false
        XCTAssertTrue(try self.preflight(store, application, input).isMetadataCompatible)
    }

    func testDEROnlyExistingValuesCannotBeOmittedDespiteEmptySavedXMLKeyInventory() throws {
        var input = PreflightFixture.identity()
        input["keychain-access-groups"] = [PreflightFixture.prefix + ".test.a"]
        let (store, application, _) = try self.importIPA(OriginalEntitlementFixture.macho(der: OriginalEntitlementFixture.der(input)))
        XCTAssertTrue(try XCTUnwrap(application.mainBundle?.slices.first).entitlementKeys.isEmpty)
        XCTAssertThrowsError(try self.preflight(store, application, PreflightFixture.identity())) {
            XCTAssertEqual($0 as? GGSigningOriginalEntitlementError, .changedValue(PreflightFixture.root, "keychain-access-groups"))
        }
        XCTAssertTrue(try self.preflight(store, application, input).isMetadataCompatible)
    }

    func testSliceValuesAndRepresentationPresenceMustAgreeForTheWholeBinary() throws {
        let input = PreflightFixture.identity()
        let first = try OriginalEntitlementFixture.macho(xml: OriginalEntitlementFixture.xml(input))
        var changed = input
        changed["application-identifier"] = "OLDPREFIX.test.a"
        let variants = [try OriginalEntitlementFixture.macho(xml: OriginalEntitlementFixture.xml(changed), cpu: 0x01000007),
            try OriginalEntitlementFixture.macho(der: OriginalEntitlementFixture.der(input), cpu: 0x01000007),
            SigningFixture.macho(cpu: 0x01000007)]
        for second in variants {
            let (store, application, _) = try self.importIPA(OriginalEntitlementFixture.fat(first, second))
            XCTAssertThrowsError(try self.preflight(store, application, input)) {
                XCTAssertEqual($0 as? GGSigningOriginalEntitlementError, .inconsistentSlices(PreflightFixture.root + "/A"))
            }
            try self.assertEmptyStaging(store)
        }
        let second = try OriginalEntitlementFixture.macho(xml: OriginalEntitlementFixture.xml(input), cpu: 0x01000007)
        let (store, application, _) = try self.importIPA(OriginalEntitlementFixture.fat(first, second))
        XCTAssertTrue(try self.preflight(store, application, input).isMetadataCompatible)
    }

    func testOriginalAndPersistedInventoryTamperingCannotReturnAPlan() throws {
        let (store, application, bytes) = try self.importIPA(SigningFixture.macho())
        let original = self.savedURL(store, application, "original.ipa")
        var tampered = bytes
        tampered[tampered.count / 2] ^= 1
        try tampered.write(to: original)
        XCTAssertThrowsError(try self.preflight(store, application, [:])) { XCTAssertEqual($0 as? GGSigningError, .corruptLibrary) }
        XCTAssertEqual(try Data(contentsOf: original), tampered) // Do not "repair" user/library bytes.
        try bytes.write(to: original)
        let metadata = self.savedURL(store, application, "metadata.json")
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: metadata)) as? [String: Any])
        object["expandedBytes"] = application.expandedBytes + 1
        try JSONSerialization.data(withJSONObject: object).write(to: metadata)
        XCTAssertThrowsError(try self.preflight(store, application, [:])) { XCTAssertEqual($0 as? GGSigningError, .corruptLibrary) }
        try self.assertEmptyStaging(store)
    }

    func testCancellationDuringCopyAndExtractionLeavesOriginalAndMetadataUntouched() throws {
        let (store, application, bytes) = try self.importIPA(SigningFixture.macho())
        let selection = try PreflightFixture.selection()
        let metadata = try Data(contentsOf: self.savedURL(store, application, "metadata.json"))
        for threshold in [0.0, 0.2] {
            let cancellation = GGSigningCancellation()
            XCTAssertThrowsError(try store.preflightOriginal(id: application.id, selections: [selection], context: PreflightFixture.context(),
                cancellation: cancellation, progress: { if $0 > threshold { cancellation.cancel() } })) {
                XCTAssertEqual($0 as? GGSigningError, .cancelled)
            }
            XCTAssertEqual(try Data(contentsOf: self.savedURL(store, application, "original.ipa")), bytes)
            XCTAssertEqual(try Data(contentsOf: self.savedURL(store, application, "metadata.json")), metadata)
            try self.assertEmptyStaging(store)
        }
    }

    func testPreflightBudgetAndUnsupportedOriginalDoNotBreakOriginalExport() throws {
        let binaryPlist = try PropertyListSerialization.data(fromPropertyList: ["enabled": true], format: .binary, options: 0)
        let (store, application, bytes) = try self.importIPA(OriginalEntitlementFixture.macho(xml: binaryPlist))
        XCTAssertThrowsError(try self.preflight(store, application, ["enabled": true])) {
            XCTAssertEqual($0 as? GGSigningOriginalEntitlementError, .unsupportedXML)
        }
        var limits = store.limits
        limits.inventoryBytes = 1
        let smaller = GGSigningStorage(root: store.root, limits: limits)
        XCTAssertThrowsError(try self.preflight(smaller, application, ["enabled": true])) { XCTAssertEqual($0 as? GGSigningError, .archiveLimit) }
        let exported = try store.createExport(id: application.id, cancellation: GGSigningCancellation())
        XCTAssertEqual(try Data(contentsOf: exported), bytes)
        try store.discardExport(exported)
        try self.assertEmptyStaging(store)
    }

    func testEmptyFrameworkEntitlementsCannotSlipThroughTheSavedKeyGate() throws {
        let framework = try OriginalEntitlementFixture.macho(xml: OriginalEntitlementFixture.xml([:]))
        let extra = [(PreflightFixture.frameworkPath + "/Info.plist", try SigningFixture.info("test.f", executable: "F")),
            (PreflightFixture.frameworkPath + "/F", framework)]
        let (store, application, _) = try self.importIPA(SigningFixture.macho(), extra: extra)
        XCTAssertThrowsError(try self.preflight(store, application, [:])) {
            XCTAssertEqual($0 as? GGSigningAssignmentError, .nonApplicationEntitlements(PreflightFixture.frameworkPath))
        }
        try self.assertEmptyStaging(store)
    }

    func testNestedAppExtensionFrameworkAndDylibAreReinspectedWithoutGlobalProfileFallback() throws {
        let rootInput = PreflightFixture.identity()
        let extensionPath = PreflightFixture.extensionPath
        let nestedApp = PreflightFixture.root + "/AppClips/C.app"
        let framework = extensionPath + "/Frameworks/F.framework"
        let dylib = nestedApp + "/Frameworks/helper.dylib"
        let extensionInput: [String: Any] = ["application-identifier": PreflightFixture.prefix + ".test.a.e",
            "com.apple.developer.team-identifier": PreflightFixture.team, "keychain-access-groups": [PreflightFixture.prefix + ".extension"]]
        let nestedInput: [String: Any] = ["application-identifier": PreflightFixture.prefix + ".test.a.c",
            "com.apple.developer.team-identifier": PreflightFixture.team]
        let extra = [(extensionPath + "/Info.plist", try SigningFixture.info("test.a.e", executable: "E")),
            (extensionPath + "/E", try OriginalEntitlementFixture.macho(der: OriginalEntitlementFixture.der(extensionInput))),
            (nestedApp + "/Info.plist", try SigningFixture.info("test.a.c", executable: "C")),
            (nestedApp + "/C", try OriginalEntitlementFixture.macho(xml: OriginalEntitlementFixture.xml(nestedInput))),
            (framework + "/Info.plist", try SigningFixture.info("test.f", executable: "F")),
            (framework + "/F", SigningFixture.macho()), (dylib, SigningFixture.macho())]
        let (store, application, bytes) = try self.importIPA(OriginalEntitlementFixture.macho(xml: OriginalEntitlementFixture.xml(rootInput)), extra: extra)
        let selections = [try PreflightFixture.selection(requested: rootInput),
            try PreflightFixture.selection(path: extensionPath, profile: PreflightFixture.profile(pattern: PreflightFixture.prefix + ".test.a.e"), requested: extensionInput),
            try PreflightFixture.selection(path: nestedApp, profile: PreflightFixture.profile(pattern: PreflightFixture.prefix + ".test.a.c"), requested: nestedInput)]
        let result = try store.preflightOriginal(id: application.id, selections: selections, context: PreflightFixture.context(), cancellation: GGSigningCancellation())
        XCTAssertTrue(result.isMetadataCompatible)
        XCTAssertTrue(result.requiresCryptographicVerification)
        XCTAssertEqual(Set(result.assignments.map { $0.bundlePath }), Set([PreflightFixture.root, extensionPath, nestedApp]))
        XCTAssertEqual(Set(result.nestedSigningOrder), Set([PreflightFixture.root, extensionPath, nestedApp, framework, dylib]))
        XCTAssertEqual(result.nestedSigningOrder.last, PreflightFixture.root)
        XCTAssertLessThan(try XCTUnwrap(result.nestedSigningOrder.firstIndex(of: framework)), try XCTUnwrap(result.nestedSigningOrder.firstIndex(of: extensionPath)))
        XCTAssertLessThan(try XCTUnwrap(result.nestedSigningOrder.firstIndex(of: dylib)), try XCTUnwrap(result.nestedSigningOrder.firstIndex(of: nestedApp)))

        let omittedExtensionValue = try selections.map { selection in
            return selection.bundlePath == extensionPath ? GGSigningBundleProfileSelection(bundlePath: selection.bundlePath,
                profileData: selection.profileData, requestedEntitlements: try GGSigningEntitlements(propertyList: [
                    "application-identifier": PreflightFixture.prefix + ".test.a.e", "com.apple.developer.team-identifier": PreflightFixture.team])) : selection
        }
        XCTAssertThrowsError(try store.preflightOriginal(id: application.id, selections: omittedExtensionValue, context: PreflightFixture.context(), cancellation: GGSigningCancellation())) {
            XCTAssertEqual($0 as? GGSigningOriginalEntitlementError, .changedValue(extensionPath, "keychain-access-groups"))
        }
        XCTAssertEqual(try Data(contentsOf: self.savedURL(store, application, "original.ipa")), bytes)
        XCTAssertEqual(try store.load(), [application])
        try self.assertEmptyStaging(store)
    }

    func testEmptyDylibEntitlementSlotsAreRejectedEvenWithAnEmptyKeyInventory() throws {
        for binary in [try OriginalEntitlementFixture.macho(xml: OriginalEntitlementFixture.xml([:])),
            try OriginalEntitlementFixture.macho(der: OriginalEntitlementFixture.der([:]))] {
            let path = PreflightFixture.root + "/Frameworks/helper.dylib"
            let (store, application, bytes) = try self.importIPA(SigningFixture.macho(), extra: [(path, binary)])
            XCTAssertTrue(try XCTUnwrap(application.dynamicLibraries.first?.slices.first).entitlementKeys.isEmpty)
            XCTAssertThrowsError(try self.preflight(store, application, [:])) {
                XCTAssertEqual($0 as? GGSigningAssignmentError, .nonApplicationEntitlements(path))
            }
            XCTAssertEqual(try Data(contentsOf: self.savedURL(store, application, "original.ipa")), bytes)
            try self.assertEmptyStaging(store)
        }
    }

    func testInjectedInspectionSetAndPayloadPresenceCannotContradictTheirInventory() throws {
        let path = Data((PreflightFixture.root + "/A").utf8)
        let slice = PreflightFixture.slice()
        let valid = GGSigningMachOEntitlementInspection(inventory: slice, hasXMLEntitlements: false, entitlements: nil)
        let app = PreflightFixture.application()
        let selections = [try PreflightFixture.selection()]
        let invalidSets: [[Data: [GGSigningMachOEntitlementInspection]]] = [[:], [path: []],
            [path: [valid], Data((PreflightFixture.root + "/extra.dylib").utf8): [valid]],
            [path: [GGSigningMachOEntitlementInspection(inventory: PreflightFixture.slice(cpu: 0x01000007), hasXMLEntitlements: false, entitlements: nil)]]]
        for inspections in invalidSets {
            XCTAssertThrowsError(try GGSigningOriginalPreflight.assess(application: app, selections: selections, inspections: inspections,
                context: PreflightFixture.context(), cancellation: GGSigningCancellation())) {
                XCTAssertEqual($0 as? GGSigningAssignmentError, .invalidInventory)
            }
        }
        let empty = try GGSigningEntitlements(propertyList: [:])
        let nonempty = try GGSigningEntitlements(propertyList: ["enabled": true])
        for inspected in [GGSigningMachOEntitlementInspection(inventory: slice, hasXMLEntitlements: false, entitlements: empty),
            GGSigningMachOEntitlementInspection(inventory: slice, hasXMLEntitlements: true, entitlements: nil),
            GGSigningMachOEntitlementInspection(inventory: slice, hasXMLEntitlements: true, entitlements: nonempty),
            GGSigningMachOEntitlementInspection(inventory: PreflightFixture.slice(der: true), hasXMLEntitlements: false, entitlements: nil),
            GGSigningMachOEntitlementInspection(inventory: PreflightFixture.slice(signed: false), hasXMLEntitlements: true, entitlements: empty)] {
            let matchingInventory = PreflightFixture.application(bundles: [PreflightFixture.bundle(slices: [inspected.inventory])])
            XCTAssertThrowsError(try GGSigningOriginalPreflight.assess(application: matchingInventory, selections: selections, inspections: [path: [inspected]],
                context: PreflightFixture.context(), cancellation: GGSigningCancellation())) {
                XCTAssertEqual($0 as? GGSigningAssignmentError, .invalidInventory)
            }
        }
    }

    func testInspectionKeysPreserveUnicodeBytesAndRejectReplacementOrExtraAliases() throws {
        let nested = PreflightFixture.root + "/AppClips/cafe\u{301}.app"
        let bundle = PreflightFixture.bundle(path: nested, identifier: "test.a.c", executable: "cafe\u{301}")
        let dylib = GGSigningBinaryMetadata(path: nested + "/Frameworks/cafe\u{301}.dylib", slices: [PreflightFixture.slice()])
        let app = PreflightFixture.application(bundles: [PreflightFixture.bundle(), bundle], libraries: [dylib])
        let selections = try [PreflightFixture.selection(), PreflightFixture.selection(path: nested,
            profile: PreflightFixture.profile(pattern: PreflightFixture.prefix + ".test.a.c"))]
        let inspected = GGSigningMachOEntitlementInspection(inventory: PreflightFixture.slice(), hasXMLEntitlements: false, entitlements: nil)
        let paths = [PreflightFixture.root + "/A", nested + "/" + bundle.executable, dylib.path]
        let exact = Dictionary(uniqueKeysWithValues: paths.map { (Data($0.utf8), [inspected]) })
        let result = try GGSigningOriginalPreflight.assess(application: app, selections: selections, inspections: exact,
            context: PreflightFixture.context(), cancellation: GGSigningCancellation())
        XCTAssertTrue(result.isMetadataCompatible)
        XCTAssertTrue(result.requiresCryptographicVerification)
        XCTAssertEqual(result.assignments.map { Data($0.bundlePath.utf8) }, [Data(PreflightFixture.root.utf8), Data(nested.utf8)])
        for path in paths.dropFirst() {
            let alias = path.precomposedStringWithCanonicalMapping
            XCTAssertEqual(path, alias) // Demonstrate why String keys are insufficient.
            XCTAssertNotEqual(Data(path.utf8), Data(alias.utf8))
            for replacing in [true, false] {
                var changed = exact
                if replacing { changed.removeValue(forKey: Data(path.utf8)) }
                changed[Data(alias.utf8)] = [inspected]
                XCTAssertThrowsError(try GGSigningOriginalPreflight.assess(application: app, selections: selections, inspections: changed,
                    context: PreflightFixture.context(), cancellation: GGSigningCancellation())) {
                    XCTAssertEqual($0 as? GGSigningAssignmentError, .invalidInventory)
                }
            }
        }
    }

    private func xml(_ data: Data) throws -> GGSigningEntitlements {
        return try GGSigningOriginalEntitlements.xml(data, cancellation: GGSigningCancellation())
    }

    private func der(_ data: Data) throws -> GGSigningEntitlements {
        return try GGSigningOriginalEntitlements.der(data, cancellation: GGSigningCancellation())
    }

    private func file(_ data: Data) throws -> URL {
        let url = self.scratch.appendingPathComponent(UUID().uuidString)
        try data.write(to: url)
        return url
    }

    private func inspect(_ data: Data) throws -> [GGSigningMachOEntitlementInspection] {
        return try GGSigningMachOParser.reinspectEntitlements(url: self.file(data), cancellation: GGSigningCancellation(),
            metadataBudget: GGSigningMetadataBudget(bytes: GGSigningArchiveLimits().inventoryBytes))
    }

    private func importIPA(_ binary: Data, extra: [(String, Data)] = []) throws -> (GGSigningStorage, GGSigningApplication, Data) {
        var limits = GGSigningArchiveLimits()
        limits.entryBytes = 1_024 * 1_024
        limits.reserveBytes = 0
        let store = GGSigningStorage(root: self.scratch.appendingPathComponent(UUID().uuidString), limits: limits)
        try store.prepare()
        let bytes = SigningFixture.zip([("Payload/A.app/Info.plist", try SigningFixture.info("test.a", executable: "A")),
            ("Payload/A.app/A", binary)] + extra)
        let pending = try store.analyze(source: self.file(bytes), cancellation: GGSigningCancellation(), progress: { _ in })
        try store.commit(pending, cancellation: GGSigningCancellation())
        return (store, pending.application, bytes)
    }

    private func preflight(_ store: GGSigningStorage, _ application: GGSigningApplication, _ requested: [String: Any]) throws -> GGSigningOriginalPreflightResult {
        return try store.preflightOriginal(id: application.id, selections: [PreflightFixture.selection(requested: requested)],
            context: PreflightFixture.context(), cancellation: GGSigningCancellation())
    }

    private func savedURL(_ store: GGSigningStorage, _ application: GGSigningApplication, _ name: String) -> URL {
        return store.root.appendingPathComponent("Applications/" + application.id.uuidString + "/" + name)
    }

    private func assertEmptyStaging(_ store: GGSigningStorage, file: StaticString = #filePath, line: UInt = #line) throws {
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(at: store.root.appendingPathComponent("Staging"),
            includingPropertiesForKeys: nil).isEmpty, file: file, line: line)
    }
}

enum OriginalEntitlementFixture {
    static func xml(_ values: [String: Any]) throws -> Data {
        return try PropertyListSerialization.data(fromPropertyList: values, format: .xml, options: 0)
    }

    static func xmlBody(_ body: String) -> Data { return Data(("<plist version=\"1.0\"><dict>" + body + "</dict></plist>").utf8) }

    static func tlv(_ tag: UInt8, _ payload: Data) -> Data {
        var header = Data([tag])
        if payload.count < 128 { header.append(UInt8(payload.count)) }
        else {
            var length = payload.count
            var bytes: [UInt8] = []
            while length > 0 { bytes.insert(UInt8(length & 255), at: 0); length >>= 8 }
            header.append(UInt8(0x80 | bytes.count))
            header.append(contentsOf: bytes)
        }
        return header + payload
    }

    static func wrapper(_ entries: Data, version: Data = Data([1])) -> Data {
        return self.tlv(0x70, self.tlv(0x02, version) + self.tlv(0xb0, entries))
    }

    static func entry(_ key: String, tag: UInt8, payload: Data) -> Data {
        return self.tlv(0x30, self.tlv(0x0c, Data(key.utf8)) + self.tlv(tag, payload))
    }

    static func der(_ input: [String: Any]) throws -> Data {
        let values = try GGSigningEntitlements(propertyList: input).values
        var entries = Data()
        for key in values.keys.sorted() {
            switch values[key]! {
            case let .boolean(value): entries += self.entry(key, tag: 0x01, payload: Data([value ? 0xff : 0]))
            case let .string(value): entries += self.entry(key, tag: 0x0c, payload: Data(value.utf8))
            case let .strings(values): entries += self.entry(key, tag: 0x30, payload: values.reduce(Data()) { $0 + self.tlv(0x0c, Data($1.utf8)) })
            }
        }
        return self.wrapper(entries)
    }

    static func macho(xml: Data? = nil, der: Data? = nil, cpu: UInt32 = 0x0100000c, subtype: UInt32 = 0,
                      extraSlot: (UInt32, UInt32, Data)? = nil) -> Data {
        var slots: [(UInt32, UInt32, Data)] = [(0, 0xfade0c02, Data(repeating: 0, count: 36))]
        if let xml { slots.append((5, 0xfade7171, xml)) }
        if let der { slots.append((7, 0xfade7172, der)) }
        if let extraSlot { slots.append(extraSlot) }
        var blob = Data(repeating: 0, count: 12 + slots.count * 8)
        blob.putBE32(0, 0xfade0cc0)
        blob.putBE32(8, UInt32(slots.count))
        for (index, slot) in slots.enumerated() {
            blob.putBE32(12 + index * 8, slot.0)
            blob.putBE32(16 + index * 8, UInt32(blob.count))
            var header = Data(repeating: 0, count: 8)
            header.putBE32(0, slot.1)
            header.putBE32(4, UInt32(8 + slot.2.count))
            blob += header + slot.2
        }
        blob.putBE32(4, UInt32(blob.count))
        var header = Data(repeating: 0, count: 48)
        header.put32(0, 0xfeedfacf)
        header.put32(4, cpu)
        header.put32(8, subtype)
        header.put32(12, 2)
        header.put32(16, 1)
        header.put32(20, 16)
        header.put32(32, 0x1d)
        header.put32(36, 16)
        header.put32(40, 48)
        header.put32(44, UInt32(blob.count))
        return header + blob
    }

    static func fat(_ first: Data, _ second: Data, wide: Bool = false) -> Data {
        let stride = wide ? 32 : 20
        var header = Data(repeating: 0, count: 8 + 2 * stride)
        header.putBE32(0, wide ? 0xcafebabf : 0xcafebabe)
        header.putBE32(4, 2)
        for (index, slice) in [first, second].enumerated() {
            let offset = index == 0 ? header.count : header.count + first.count
            let base = 8 + index * stride
            header.putBE32(base, slice.u32(4))
            header.putBE32(base + 4, slice.u32(8))
            if wide {
                // Fixture lengths/offsets fit UInt32; high words stay zero.
                header.putBE32(base + 12, UInt32(offset))
                header.putBE32(base + 20, UInt32(slice.count))
            } else {
                header.putBE32(base + 8, UInt32(offset))
                header.putBE32(base + 12, UInt32(slice.count))
            }
        }
        return header + first + second
    }
}

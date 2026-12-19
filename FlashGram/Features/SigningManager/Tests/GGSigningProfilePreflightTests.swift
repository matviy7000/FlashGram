import CoreFoundation
import CryptoKit
import Foundation
import XCTest

/// Exercises the production negative gate, not an Apple verifier or a signing
/// backend. All CMS envelopes, certificate bytes, identifiers and UDIDs are fake.
final class GGSigningProfilePreflightTests: XCTestCase {
    func testEntitlementsPreserveRealBooleansAndRoundTripBothPlistFormats() throws {
        let input: [String: Any] = ["enabled": true, "disabled": false, "name": "value", "groups": ["one", "two"]]
        let expected = try GGSigningEntitlements(propertyList: input)
        XCTAssertEqual(expected.values["enabled"], .boolean(true))
        XCTAssertEqual(expected.values["disabled"], .boolean(false))
        for format in [PropertyListSerialization.PropertyListFormat.xml, .binary] {
            let data = try PropertyListSerialization.data(fromPropertyList: expected.propertyList, format: format, options: 0)
            let decoded = try XCTUnwrap(PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any])
            XCTAssertEqual(try GGSigningEntitlements(propertyList: decoded), expected)
            let boolean = try XCTUnwrap(decoded["enabled"] as? NSNumber)
            XCTAssertEqual(CFGetTypeID(boolean), CFBooleanGetTypeID())
        }
    }

    func testEntitlementsRejectNumbersAndUnsupportedShapesInsteadOfCoercingThem() {
        let inputs: [Any] = [NSNumber(value: 1), NSNumber(value: 0), NSNumber(value: 1.0), "", NSNull(),
                             Data([1]), Date(timeIntervalSince1970: 1), ["nested": true], ["one", 1] as [Any]]
        for value in inputs {
            XCTAssertThrowsError(try GGSigningEntitlements(propertyList: ["capability": value])) {
                XCTAssertEqual($0 as? GGSigningCompatibilityError, .unsupportedEntitlement("capability"))
            }
        }
    }

    func testEntitlementKeysStringsAndArraysAreBoundedAndNotSilentlyDeduplicated() throws {
        for key in ["", "has space", "line\nbreak", "nonASCIIé", String(repeating: "k", count: 1_025)] {
            XCTAssertThrowsError(try GGSigningEntitlements(propertyList: [key: true]))
        }
        for value in ["a\u{0}b", "a\nb", String(repeating: "v", count: 4_097)] {
            XCTAssertThrowsError(try GGSigningEntitlements(propertyList: ["key": value]))
        }
        XCTAssertNoThrow(try GGSigningEntitlements(propertyList: [String(repeating: "k", count: 1_024): true]))
        XCTAssertNoThrow(try GGSigningEntitlements(propertyList: ["key": String(repeating: "v", count: 4_096)]))
        XCTAssertNoThrow(try GGSigningEntitlements(propertyList: ["key": (0..<256).map { "group\($0)" }]))
        XCTAssertThrowsError(try GGSigningEntitlements(propertyList: ["key": (0..<257).map { "group\($0)" }]))
        XCTAssertThrowsError(try GGSigningEntitlements(propertyList: ["key": ["same", "same"]]))
        XCTAssertThrowsError(try GGSigningEntitlements(propertyList: ["key": ["valid", ""]]))
        var values = Dictionary(uniqueKeysWithValues: (0..<512).map { ("key\($0)", true as Any) })
        XCTAssertNoThrow(try GGSigningEntitlements(propertyList: values))
        values["extra"] = true
        XCTAssertThrowsError(try GGSigningEntitlements(propertyList: values)) {
            XCTAssertEqual($0 as? GGSigningCompatibilityError, .limit)
        }
    }

    func testEntitlementByteBudgetIncludesKeysAndEveryArrayValue() throws {
        var values = (0..<63).map { index -> String in
            let prefix = String(index)
            return prefix + String(repeating: "x", count: 4_096 - prefix.utf8.count)
        }
        values.append(String(repeating: "y", count: 4_086))
        // 10 key bytes + 63 * 4096 + 4086 = exactly 256 KiB.
        XCTAssertNoThrow(try GGSigningEntitlements(propertyList: ["capability": values]))
        values[63].append("y")
        XCTAssertThrowsError(try GGSigningEntitlements(propertyList: ["capability": values])) {
            XCTAssertEqual($0 as? GGSigningCompatibilityError, .limit)
        }
    }

    func testMetadataCompatibleIsNeverVerifiedAndDoesNotCopyUnusedProfileGrants() throws {
        let data = try PreflightFixture.profile()
        let original = data
        let result = try self.assess(data)
        XCTAssertTrue(result.isMetadataCompatible)
        XCTAssertTrue(result.requiresCryptographicVerification)
        XCTAssertFalse(result.metadata.cmsVerified)
        XCTAssertEqual(result.profileSHA256, PreflightFixture.hash(data))
        XCTAssertEqual(try GGSigningProfileParser.parse(data), try GGSigningProfileParser.parseContents(data).metadata)
        let candidate = try XCTUnwrap(result.candidateEntitlements)
        XCTAssertEqual(candidate.values, ["application-identifier": .string(PreflightFixture.prefix + ".test.a"),
                                          "com.apple.developer.team-identifier": .string(PreflightFixture.team)])
        XCTAssertNil(candidate.values["get-task-allow"])
        XCTAssertNil(candidate.values["com.apple.security.application-groups"])
        XCTAssertEqual(data, original)
        XCTAssertNotEqual(result.metadata.teamIdentifiers, result.metadata.applicationIdentifierPrefixes)
    }

    func testTeamMetadataAndTeamEntitlementMustBothMatchIndependentlyOfPrefix() throws {
        self.assertBlocked(try self.assess(PreflightFixture.profile { $0["TeamIdentifier"] = ["OTHER00001"] }), by: .wrongTeam)
        self.assertBlocked(try self.assess(PreflightFixture.profile(extraGrants: ["com.apple.developer.team-identifier": "OTHER00001"])), by: .wrongTeam)
        let context = PreflightFixture.context(prefix: PreflightFixture.team)
        let result = try self.assess(context: context)
        self.assertBlocked(result, by: .wrongPrefix)
        self.assertBlocked(result, by: .bundleIdentifierNotAllowed)
    }

    func testCertificateHashAndProvisioningUDIDMustBeIncluded() throws {
        self.assertBlocked(try self.assess(context: PreflightFixture.context(certificate: String(repeating: "a", count: 64))), by: .certificateNotIncluded)
        self.assertBlocked(try self.assess(context: PreflightFixture.context(udid: "00000001-1111111111111111")), by: .deviceNotIncluded)
        XCTAssertTrue(try self.assess(context: PreflightFixture.context(udid: PreflightFixture.udid.uppercased())).isMetadataCompatible)
        let legacy = String(repeating: "a", count: 40)
        let data = try PreflightFixture.profile { $0["ProvisionedDevices"] = [legacy] }
        XCTAssertTrue(try self.assess(data, context: PreflightFixture.context(udid: legacy.uppercased())).isMetadataCompatible)
    }

    func testInvalidContextsRejectIFVUUIDsNonHexAndUnboundedIdentifiers() {
        let invalid = [PreflightFixture.context(udid: "00000000-0000-0000-0000-000000000000"),
                       PreflightFixture.context(udid: "00000001-gggggggggggggggg"),
                       PreflightFixture.context(udid: ""), PreflightFixture.context(certificate: "abc"),
                       PreflightFixture.context(certificate: String(repeating: "A", count: 64)),
                       PreflightFixture.context(team: "TEAM.ID"), PreflightFixture.context(prefix: ""),
                       PreflightFixture.context(prefix: String(repeating: "p", count: 129)),
                       PreflightFixture.context(now: Date(timeIntervalSince1970: .infinity))]
        for context in invalid {
            XCTAssertThrowsError(try self.assess(context: context)) {
                XCTAssertEqual($0 as? GGSigningCompatibilityError, .invalidContext)
            }
        }
    }

    func testValidityDatesUseClosedCreationAndOpenExpirationBoundaries() throws {
        XCTAssertTrue(try self.assess(context: PreflightFixture.context(now: PreflightFixture.created)).isMetadataCompatible)
        self.assertBlocked(try self.assess(context: PreflightFixture.context(now: PreflightFixture.created.addingTimeInterval(-1))), by: .notYetValid)
        XCTAssertTrue(try self.assess(context: PreflightFixture.context(now: PreflightFixture.expiry.addingTimeInterval(-1))).isMetadataCompatible)
        self.assertBlocked(try self.assess(context: PreflightFixture.context(now: PreflightFixture.expiry)), by: .expired)
        self.assertBlocked(try self.assess(context: PreflightFixture.context(now: PreflightFixture.expiry.addingTimeInterval(1))), by: .expired)
        XCTAssertThrowsError(try self.assess(PreflightFixture.profile { $0["ExpirationDate"] = PreflightFixture.created })) {
            XCTAssertEqual($0 as? GGSigningError, .malformedProfile)
        }
    }

    func testOnlyProfilesExplicitlyAuthorizingIOSDevelopmentAreConsidered() throws {
        XCTAssertTrue(try self.assess(PreflightFixture.profile { $0["Platform"] = ["iOS", "xrOS", "visionOS"] }).isMetadataCompatible)
        XCTAssertTrue(try self.assess(PreflightFixture.profile { $0["Platform"] = ["iOS", "tvOS"] }).isMetadataCompatible)
        let mutations: [(inout [String: Any]) -> Void] = [
            { $0.removeValue(forKey: "Platform") }, { $0["Platform"] = [] as [String] },
            { $0["Platform"] = ["tvOS"] }, { $0["Platform"] = ["xrOS", "visionOS"] },
            { $0["ProvisionsAllDevices"] = true }, { $0["ProvisionedDevices"] = [] as [String] },
            { $0.removeValue(forKey: "ProvisionedDevices") }
        ]
        for mutate in mutations {
            self.assertBlocked(try self.assess(PreflightFixture.profile(mutate)), by: .notIOSDevelopmentProfile)
        }
        self.assertBlocked(try self.assess(PreflightFixture.profile(extraGrants: ["get-task-allow": false])), by: .notIOSDevelopmentProfile)
    }

    func testMalformedProfileFieldsAreNotCoercedOrDeduplicated() {
        let mutations: [(inout [String: Any]) -> Void] = [
            { $0["ProvisionsAllDevices"] = NSNumber(value: 1) }, { $0["Platform"] = "iOS" },
            { $0["Platform"] = ["iOS", "iOS"] }, { $0["Platform"] = Array(repeating: "iOS", count: 17) },
            { $0["ProvisionedDevices"] = "not-an-array" }, { $0["ProvisionedDevices"] = ["not-a-udid"] },
            { $0["ProvisionedDevices"] = [PreflightFixture.udid, PreflightFixture.udid.uppercased()] },
            { $0["TeamIdentifier"] = [PreflightFixture.team, PreflightFixture.team] },
            { $0["TeamIdentifier"] = [PreflightFixture.team, "bad.team"] },
            { $0["ApplicationIdentifierPrefix"] = [PreflightFixture.prefix, "bad prefix"] },
            { $0["ApplicationIdentifierPrefix"] = [PreflightFixture.prefix, PreflightFixture.prefix] }
        ]
        for mutate in mutations {
            XCTAssertThrowsError(try self.assess(PreflightFixture.profile(mutate))) {
                XCTAssertEqual($0 as? GGSigningError, .malformedProfile)
            }
        }
        XCTAssertThrowsError(try self.assess(PreflightFixture.profile(extraGrants: ["get-task-allow": NSNumber(value: 1)]))) {
            XCTAssertEqual($0 as? GGSigningCompatibilityError, .unsupportedEntitlement("get-task-allow"))
        }
        XCTAssertThrowsError(try self.assess(PreflightFixture.profile(extraGrants: ["unknown": ["nested": true]]))) {
            XCTAssertEqual($0 as? GGSigningCompatibilityError, .unsupportedEntitlement("unknown"))
        }
    }

    func testApplicationIdentifierWildcardsAreOnlyTerminalAndRespectComponentBoundaries() throws {
        XCTAssertTrue(try self.assess(PreflightFixture.profile(pattern: PreflightFixture.prefix + ".*")).isMetadataCompatible)
        let data = try PreflightFixture.profile(pattern: PreflightFixture.prefix + ".test.*")
        XCTAssertTrue(try self.assess(data).isMetadataCompatible)
        self.assertBlocked(try self.assess(data, bundle: "test"), by: .bundleIdentifierNotAllowed)
        self.assertBlocked(try self.assess(data, bundle: "testing.a"), by: .bundleIdentifierNotAllowed)
        for pattern in ["*", PreflightFixture.prefix + ".test*", PreflightFixture.prefix + ".*.a",
                        PreflightFixture.prefix + ".test.**", PreflightFixture.prefix + "..*", "OTHER00001.*"] {
            self.assertBlocked(try self.assess(PreflightFixture.profile(pattern: pattern)), by: .bundleIdentifierNotAllowed)
        }
        self.assertBlocked(try self.assess(PreflightFixture.profile { values in
            var grants = values["Entitlements"] as! [String: Any]
            grants.removeValue(forKey: "application-identifier")
            values["Entitlements"] = grants
        }), by: .bundleIdentifierNotAllowed)
    }

    func testFullApplicationIdentifierHasAnAdditionalPrefixBudget() throws {
        let prefix = String(repeating: "p", count: 128)
        let bundle = "test." + String(repeating: "a", count: 250)
        let fullID = prefix + "." + bundle
        XCTAssertEqual(bundle.utf8.count, 255)
        XCTAssertEqual(fullID.utf8.count, 384)
        let data = try PreflightFixture.profile(pattern: fullID, extraGrants: ["keychain-access-groups": [prefix + ".*"]]) {
            $0["ApplicationIdentifierPrefix"] = [prefix]
        }
        let result = try self.assess(data, bundle: bundle, requested: ["keychain-access-groups": [fullID]], context: PreflightFixture.context(prefix: prefix))
        XCTAssertTrue(result.isMetadataCompatible)
        XCTAssertEqual(result.candidateEntitlements?.values["application-identifier"], .string(fullID))
        XCTAssertThrowsError(try self.assess(data, bundle: bundle + "a", context: PreflightFixture.context(prefix: prefix))) {
            XCTAssertEqual($0 as? GGSigningCompatibilityError, .invalidBundle)
        }
    }

    func testInvalidBundleIdentifiersAreRejectedBeforeProfileParsing() {
        for bundle in ["", "a..b", ".a", "a.", "a_b", "a/b", "a.*", "a.é", String(repeating: "a", count: 256)] {
            XCTAssertThrowsError(try self.assess(Data([0]), bundle: bundle)) {
                XCTAssertEqual($0 as? GGSigningCompatibilityError, .invalidBundle)
            }
        }
    }

    func testExistingIdentityEntitlementsAreNeverRewrittenToMakeAProfileFit() throws {
        self.assertBlocked(try self.assess(requested: ["application-identifier": "OLDPREFIX.test.a"]), by: .entitlementNotAllowed("application-identifier"))
        self.assertBlocked(try self.assess(requested: ["com.apple.developer.team-identifier": "OLDTEAM"]), by: .entitlementNotAllowed("com.apple.developer.team-identifier"))
        self.assertBlocked(try self.assess(requested: ["application-identifier": true]), by: .entitlementNotAllowed("application-identifier"))
        XCTAssertTrue(try self.assess(requested: PreflightFixture.identity()).isMetadataCompatible)
    }

    func testSideloadRewriteReplacesIdentityAndDropsUngrantedCapabilities() throws {
        let requested: [String: Any] = [
            "application-identifier": "OLDPREFIX.test.a",
            "com.apple.developer.team-identifier": "OLDTEAM",
            "keychain-access-groups": ["OLDPREFIX.shared"],
            "aps-environment": "production",
            "com.apple.security.application-groups": ["group.foreign"],
            "get-task-allow": false
        ]
        let result = try GGSigningProfileCompatibility.assess(profileData: PreflightFixture.profile(), bundleIdentifier: "test.a",
            requested: GGSigningEntitlements(propertyList: requested), context: PreflightFixture.context(), allowIdentityRewrite: true)
        XCTAssertTrue(result.isMetadataCompatible)
        XCTAssertEqual(result.candidateEntitlements?.values["application-identifier"], .string(PreflightFixture.prefix + ".test.a"))
        XCTAssertEqual(result.candidateEntitlements?.values["com.apple.developer.team-identifier"], .string(PreflightFixture.team))
        XCTAssertEqual(result.candidateEntitlements?.values["keychain-access-groups"], .strings([PreflightFixture.prefix + ".test.a"]))
        XCTAssertNil(result.candidateEntitlements?.values["aps-environment"])
        XCTAssertNil(result.candidateEntitlements?.values["com.apple.security.application-groups"])
        XCTAssertEqual(result.candidateEntitlements?.values["get-task-allow"], .boolean(false))
        // The same request stays blocked without the explicit rewrite.
        self.assertBlocked(try self.assess(requested: requested), by: .entitlementNotAllowed("application-identifier"))
    }

    func testKeychainWildcardGrantsDoNotRewriteOldGroupsOrAuthorizeSiblingPrefixes() throws {
        XCTAssertTrue(try self.assess(requested: ["keychain-access-groups": [PreflightFixture.prefix + ".shared"]]).isMetadataCompatible)
        for value in ["OLDPREFIX.shared", PreflightFixture.prefix + "X.shared", PreflightFixture.prefix, PreflightFixture.prefix + ".*"] {
            self.assertBlocked(try self.assess(requested: ["keychain-access-groups": [value]]), by: .entitlementNotAllowed("keychain-access-groups"))
        }
        for pattern in [PreflightFixture.prefix + "*", PreflightFixture.prefix + ".*.shared"] {
            let data = try PreflightFixture.profile(extraGrants: ["keychain-access-groups": [pattern]])
            self.assertBlocked(try self.assess(data, requested: ["keychain-access-groups": [PreflightFixture.prefix + ".shared"]]), by: .entitlementNotAllowed("keychain-access-groups"))
        }
    }

    func testAppGroupsRequireExactGrantsAndOtherCapabilitiesDoNotUseGenericWildcards() throws {
        XCTAssertTrue(try self.assess(requested: ["com.apple.security.application-groups": ["group.test.shared"]]).isMetadataCompatible)
        for groups in [["group.test.other"], ["group.test.shared", "group.test.other"], ["group.test.*"]] {
            self.assertBlocked(try self.assess(requested: ["com.apple.security.application-groups": groups]), by: .entitlementNotAllowed("com.apple.security.application-groups"))
        }
        let data = try PreflightFixture.profile(extraGrants: ["com.apple.security.application-groups": ["group.test.*"],
                                                            "unknown-array": ["value.*"], "unknown-string": "value.*"])
        self.assertBlocked(try self.assess(data, requested: ["com.apple.security.application-groups": ["group.test.shared"]]), by: .entitlementNotAllowed("com.apple.security.application-groups"))
        self.assertBlocked(try self.assess(data, requested: ["unknown-array": ["value.one"]]), by: .entitlementNotAllowed("unknown-array"))
        self.assertBlocked(try self.assess(data, requested: ["unknown-string": "value.one"]), by: .entitlementNotAllowed("unknown-string"))
    }

    func testBooleanPermissionRelaxationIsLimitedToDisablingDebugging() throws {
        XCTAssertTrue(try self.assess(requested: ["get-task-allow": false]).isMetadataCompatible)
        XCTAssertTrue(try self.assess(requested: ["com.apple.developer.usernotifications.communication": true]).isMetadataCompatible)
        self.assertBlocked(try self.assess(requested: ["com.apple.developer.usernotifications.communication": false]),
                           by: .entitlementNotAllowed("com.apple.developer.usernotifications.communication"))
        let data = try PreflightFixture.profile(extraGrants: ["unknown-bool": false])
        XCTAssertTrue(try self.assess(data, requested: ["unknown-bool": false]).isMetadataCompatible)
        self.assertBlocked(try self.assess(data, requested: ["unknown-bool": true]), by: .entitlementNotAllowed("unknown-bool"))
        self.assertBlocked(try self.assess(requested: ["missing-bool": false]), by: .entitlementNotAllowed("missing-bool"))
    }

    func testRequestedTypesAndStringValuesMustMatchProfileGrants() throws {
        self.assertBlocked(try self.assess(requested: ["aps-environment": "production"]), by: .entitlementNotAllowed("aps-environment"))
        self.assertBlocked(try self.assess(requested: ["aps-environment": ["development"]]), by: .entitlementNotAllowed("aps-environment"))
        self.assertBlocked(try self.assess(requested: ["keychain-access-groups": PreflightFixture.prefix + ".shared"]), by: .entitlementNotAllowed("keychain-access-groups"))
        XCTAssertTrue(try self.assess(requested: ["aps-environment": "development"]).isMetadataCompatible)
    }

    func testAssignmentRequiresAnExactSelectionForEveryAppAndExtension() throws {
        let root = PreflightFixture.bundle()
        let ext = PreflightFixture.bundle(path: PreflightFixture.extensionPath, kind: .appExtension, identifier: "test.a.e")
        let framework = PreflightFixture.bundle(path: PreflightFixture.frameworkPath, kind: .framework, identifier: "test.f")
        let app = PreflightFixture.application(bundles: [root, ext, framework])
        let selection = try PreflightFixture.selection()
        self.assertAssignmentError(.incompleteSelection, application: app, selections: [selection])
        self.assertAssignmentError(.duplicateSelection, application: app, selections: [selection, selection])
        self.assertAssignmentError(.unexpectedSelection, application: app, selections: [try PreflightFixture.selection(path: framework.path)])
        self.assertAssignmentError(.unexpectedSelection, application: app, selections: [try PreflightFixture.selection(path: "Payload/B.app")])
        self.assertAssignmentError(.unexpectedSelection, application: app, selections: [try PreflightFixture.selection(path: PreflightFixture.root.lowercased())])
        let extSelection = try PreflightFixture.selection(path: ext.path, profile: PreflightFixture.profile(pattern: PreflightFixture.prefix + ".test.a.e"))
        let result = try self.assign(app, [extSelection, selection])
        XCTAssertTrue(result.isMetadataCompatible)
        XCTAssertEqual(Set(result.assignments.map { $0.bundlePath }), Set([root.path, ext.path]))
        XCTAssertTrue(result.requiresOriginalReinspection)
        XCTAssertTrue(result.requiresCryptographicVerification)
    }

    func testSwappedProfilesFailPerBundleWithoutFirstProfileFallback() throws {
        let ext = PreflightFixture.bundle(path: PreflightFixture.extensionPath, kind: .appExtension, identifier: "test.a.e")
        let app = PreflightFixture.application(bundles: [PreflightFixture.bundle(), ext])
        let rootProfile = try PreflightFixture.profile()
        let extensionProfile = try PreflightFixture.profile(pattern: PreflightFixture.prefix + ".test.a.e")
        let result = try self.assign(app, [PreflightFixture.selection(profile: extensionProfile),
                                          PreflightFixture.selection(path: ext.path, profile: rootProfile)])
        XCTAssertFalse(result.isMetadataCompatible)
        for assignment in result.assignments { self.assertBlocked(assignment.compatibility, by: .bundleIdentifierNotAllowed) }
        XCTAssertEqual(result.assignments.first(where: { $0.bundlePath == PreflightFixture.root })?.compatibility.profileSHA256, PreflightFixture.hash(extensionProfile))
    }

    func testProfilesDoNotUnionTheirGrantsAcrossBundles() throws {
        let ext = PreflightFixture.bundle(path: PreflightFixture.extensionPath, kind: .appExtension, identifier: "test.a.e")
        let app = PreflightFixture.application(bundles: [PreflightFixture.bundle(), ext])
        let requested: [String: Any] = ["com.apple.security.application-groups": ["group.test.shared"]]
        let profile = try PreflightFixture.profile(pattern: PreflightFixture.prefix + ".test.a.e", extraGrants: ["com.apple.security.application-groups": [] as [String]])
        let result = try self.assign(app, [PreflightFixture.selection(requested: requested),
                                          PreflightFixture.selection(path: ext.path, profile: profile, requested: requested)])
        XCTAssertFalse(result.isMetadataCompatible)
        XCTAssertTrue(try XCTUnwrap(result.assignments.first(where: { $0.bundlePath == PreflightFixture.root })).compatibility.isMetadataCompatible)
        self.assertBlocked(try XCTUnwrap(result.assignments.first(where: { $0.bundlePath == ext.path })).compatibility,
                           by: .entitlementNotAllowed("com.apple.security.application-groups"))
    }

    func testNestedSigningOrderIsDeterministicAndAlwaysChildrenBeforeContainers() throws {
        let clipPath = PreflightFixture.root + "/AppClips/Clip.app"
        let extPath = clipPath + "/PlugIns/E.appex"
        let frameworkPath = extPath + "/Frameworks/F.framework"
        let root = PreflightFixture.bundle()
        let clip = PreflightFixture.bundle(path: clipPath, identifier: "test.a.clip")
        let ext = PreflightFixture.bundle(path: extPath, kind: .appExtension, identifier: "test.a.clip.e")
        let framework = PreflightFixture.bundle(path: frameworkPath, kind: .framework, identifier: "test.f")
        let dylib = GGSigningBinaryMetadata(path: frameworkPath + "/Libraries/libtest.dylib", slices: [PreflightFixture.slice()])
        let app = PreflightFixture.application(bundles: [framework, ext, root, clip], libraries: [dylib])
        let selections = try [PreflightFixture.selection(), PreflightFixture.selection(path: clipPath, profile: PreflightFixture.profile(pattern: PreflightFixture.prefix + ".test.a.clip")),
                              PreflightFixture.selection(path: extPath, profile: PreflightFixture.profile(pattern: PreflightFixture.prefix + ".test.a.clip.e"))]
        let result = try self.assign(app, selections)
        XCTAssertTrue(result.isMetadataCompatible)
        XCTAssertEqual(result.nestedSigningOrder, [dylib.path, frameworkPath, extPath, clipPath, root.path])
        let reordered = PreflightFixture.application(bundles: Array(app.bundles.reversed()), libraries: app.dynamicLibraries)
        XCTAssertEqual(try self.assign(reordered, Array(selections.reversed())).nestedSigningOrder, result.nestedSigningOrder)
        // An extension inside the clip must not claim an unrelated root-app identity.
        let wrongExt = PreflightFixture.bundle(path: extPath, kind: .appExtension, identifier: "test.a.other")
        self.assertAssignmentError(.invalidInventory, application: PreflightFixture.application(bundles: [root, clip, wrongExt]), selections: [])
    }

    func testEveryExistingEntitlementKeyIncludingIdentityMustBeSupplied() throws {
        let keys = ["application-identifier", "com.apple.developer.team-identifier", "com.apple.security.application-groups"]
        let root = PreflightFixture.bundle(slices: [PreflightFixture.slice(keys: keys)])
        let app = PreflightFixture.application(bundles: [root])
        self.assertAssignmentError(.missingEntitlements(root.path, keys.sorted()), application: app, selections: [try PreflightFixture.selection()])
        self.assertAssignmentError(.missingEntitlements(root.path, ["com.apple.security.application-groups"]), application: app,
                                   selections: [try PreflightFixture.selection(requested: PreflightFixture.identity())])
        var requested = PreflightFixture.identity()
        requested["com.apple.security.application-groups"] = ["group.test.shared"]
        XCTAssertTrue(try self.assign(app, [PreflightFixture.selection(requested: requested)]).isMetadataCompatible)
    }

    func testKeyCoverageAndDERPresenceNeverProveOriginalEntitlementValues() throws {
        let root = PreflightFixture.bundle(slices: [PreflightFixture.slice(keys: ["com.apple.security.application-groups"], der: true)])
        let app = PreflightFixture.application(bundles: [root])
        let original = app
        let result = try self.assign(app, [PreflightFixture.selection(requested: ["com.apple.security.application-groups": ["group.test.shared"]])])
        // Saved inventory contains keys only, so this could be a changed group value.
        // The worker MUST reinspect values and DER in the hash-checked original.
        XCTAssertTrue(result.isMetadataCompatible)
        XCTAssertTrue(result.requiresOriginalReinspection)
        XCTAssertTrue(result.requiresCryptographicVerification)
        XCTAssertEqual(app, original)
        XCTAssertEqual(app.signature, .unknown)
        XCTAssertEqual(app.installation, .unknown)
        XCTAssertNil(app.lastSignedAt)
    }

    func testEncryptedSlicesRejectAppsFrameworksAndLooseDylibs() throws {
        let encrypted = PreflightFixture.slice(encrypted: true)
        let root = PreflightFixture.bundle(slices: [PreflightFixture.slice(), PreflightFixture.slice(cpu: 7, encrypted: true)])
        self.assertAssignmentError(.encryptedBinary(root.path), application: PreflightFixture.application(bundles: [root]), selections: [])
        let framework = PreflightFixture.bundle(path: PreflightFixture.frameworkPath, kind: .framework, identifier: "test.f", slices: [encrypted])
        self.assertAssignmentError(.encryptedBinary(framework.path), application: PreflightFixture.application(bundles: [PreflightFixture.bundle(), framework]), selections: [])
        let dylib = GGSigningBinaryMetadata(path: PreflightFixture.root + "/Frameworks/libtest.dylib", slices: [encrypted])
        self.assertAssignmentError(.encryptedBinary(dylib.path), application: PreflightFixture.application(libraries: [dylib]), selections: [])
    }

    func testFrameworkAndDylibEntitlementsCannotBeSilentlyDropped() {
        for slice in [PreflightFixture.slice(keys: ["get-task-allow"]), PreflightFixture.slice(der: true)] {
            let framework = PreflightFixture.bundle(path: PreflightFixture.frameworkPath, kind: .framework, identifier: "test.f", slices: [slice])
            self.assertAssignmentError(.nonApplicationEntitlements(framework.path), application: PreflightFixture.application(bundles: [PreflightFixture.bundle(), framework]), selections: [])
            let dylib = GGSigningBinaryMetadata(path: PreflightFixture.root + "/Frameworks/libtest.dylib", slices: [slice])
            self.assertAssignmentError(.nonApplicationEntitlements(dylib.path), application: PreflightFixture.application(libraries: [dylib]), selections: [])
        }
    }

    func testInventoryRejectsMissingDuplicateAndInconsistentSlices() {
        let invalid = [[], Array(repeating: PreflightFixture.slice(), count: 17),
                       [PreflightFixture.slice(keys: ["same", "same"])],
                       [PreflightFixture.slice(keys: ["get-task-allow"], signed: false)], [PreflightFixture.slice(der: true, signed: false)],
                       [PreflightFixture.slice(keys: [""])], [PreflightFixture.slice(keys: (0..<513).map { "key\($0)" })]]
        for slices in invalid {
            self.assertAssignmentError(.invalidInventory, application: PreflightFixture.application(bundles: [PreflightFixture.bundle(slices: slices)]), selections: [])
        }
    }

    func testARM64AndARM64eInventoryRequiresOriginalArchitectureReinspection() throws {
        let dylib = GGSigningBinaryMetadata(path: PreflightFixture.root + "/Frameworks/libswiftCompatibilitySpan.dylib",
                                            slices: [PreflightFixture.slice(), PreflightFixture.slice()])
        let result = try self.assign(PreflightFixture.application(libraries: [dylib]), [PreflightFixture.selection()])
        XCTAssertTrue(result.isMetadataCompatible)
        XCTAssertTrue(result.requiresOriginalReinspection)
        XCTAssertTrue(result.requiresCryptographicVerification)
    }

    func testInventoryRejectsOutsideTargetsAliasesInvalidKindsAndFileContainers() {
        let outside = PreflightFixture.bundle(path: "Payload/B.app")
        self.assertAssignmentError(.invalidInventory, application: PreflightFixture.application(bundles: [PreflightFixture.bundle(), outside]), selections: [])
        let rootFramework = PreflightFixture.bundle(kind: .framework)
        self.assertAssignmentError(.invalidInventory, application: PreflightFixture.application(bundles: [rootFramework]), selections: [])
        let alias = PreflightFixture.bundle(path: PreflightFixture.root + "/Frameworks/f.framework", kind: .framework, identifier: "test.f")
        let framework = PreflightFixture.bundle(path: PreflightFixture.frameworkPath, kind: .framework, identifier: "test.f")
        self.assertAssignmentError(.invalidInventory, application: PreflightFixture.application(bundles: [PreflightFixture.bundle(), framework, alias]), selections: [])
        let parentDylib = GGSigningBinaryMetadata(path: PreflightFixture.root + "/parent.dylib", slices: [PreflightFixture.slice()])
        let child = PreflightFixture.bundle(path: parentDylib.path + "/F.framework", kind: .framework, identifier: "test.f")
        self.assertAssignmentError(.invalidInventory, application: PreflightFixture.application(bundles: [PreflightFixture.bundle(), child], libraries: [parentDylib]), selections: [])
        let collision = PreflightFixture.bundle(executable: "parent.dylib")
        self.assertAssignmentError(.invalidInventory, application: PreflightFixture.application(bundles: [collision], libraries: [parentDylib]), selections: [])
        let nestedApp = PreflightFixture.bundle(path: PreflightFixture.root + "/Nested.app")
        self.assertAssignmentError(.invalidInventory, application: PreflightFixture.application(bundles: [PreflightFixture.bundle(), nestedApp]), selections: [])
    }

    func testProfileSelectionsEnforceIndividualAndAggregateInputBudgetsBeforeDecoding() throws {
        for data in [Data(), Data(repeating: 0, count: 4 * 1_024 * 1_024 + 1)] {
            XCTAssertThrowsError(try self.assign(PreflightFixture.application(), [PreflightFixture.selection(profile: data)])) {
                XCTAssertEqual($0 as? GGSigningError, .malformedProfile)
            }
        }
        let roots = [PreflightFixture.bundle()] + (1...8).map {
            PreflightFixture.bundle(path: PreflightFixture.root + "/AppClips/C\($0).app", identifier: "test.a.c\($0)")
        }
        // Same immutable data buffer is shared; nine individually legal 4 MiB
        // profiles exceed the 32 MiB aggregate budget before any CMS is decoded.
        let data = Data(repeating: 0, count: 4 * 1_024 * 1_024)
        let selections = try roots.map { try PreflightFixture.selection(path: $0.path, profile: data) }
        XCTAssertThrowsError(try self.assign(PreflightFixture.application(bundles: roots), selections)) {
            XCTAssertEqual($0 as? GGSigningError, .archiveLimit)
        }
        let tooMany = Array(repeating: try PreflightFixture.selection(), count: 129)
        XCTAssertThrowsError(try self.assign(PreflightFixture.application(), tooMany)) {
            XCTAssertEqual($0 as? GGSigningCompatibilityError, .limit)
        }
    }

    func testCancellationPrecedesParsingAndCannotReturnAPlanOrMutateInventory() throws {
        let cancellation = GGSigningCancellation()
        cancellation.cancel()
        let app = PreflightFixture.application()
        let original = app
        XCTAssertThrowsError(try GGSigningProfileAssignmentPreflight.assess(application: app,
            selections: [PreflightFixture.selection(profile: Data([0]))], context: PreflightFixture.context(), cancellation: cancellation)) {
            XCTAssertEqual($0 as? GGSigningError, .cancelled)
        }
        XCTAssertEqual(app, original)
    }

    private func assess(_ data: Data? = nil, bundle: String = "test.a", requested: [String: Any] = [:],
                        context: GGSigningCompatibilityContext = PreflightFixture.context()) throws -> GGSigningProfileCompatibilityResult {
        return try GGSigningProfileCompatibility.assess(profileData: data ?? PreflightFixture.profile(), bundleIdentifier: bundle,
            requested: GGSigningEntitlements(propertyList: requested), context: context)
    }

    private func assign(_ app: GGSigningApplication, _ selections: [GGSigningBundleProfileSelection]) throws -> GGSigningProfileAssignmentPreflightResult {
        return try GGSigningProfileAssignmentPreflight.assess(application: app, selections: selections,
            context: PreflightFixture.context(), cancellation: GGSigningCancellation())
    }

    private func assertBlocked(_ result: GGSigningProfileCompatibilityResult, by blocker: GGSigningProfileIncompatibility,
                               file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(result.blockers.contains(blocker), "Expected metadata blocker", file: file, line: line)
        XCTAssertFalse(result.isMetadataCompatible, file: file, line: line)
        XCTAssertNil(result.candidateEntitlements, file: file, line: line)
        XCTAssertFalse(result.metadata.cmsVerified, file: file, line: line)
        XCTAssertTrue(result.requiresCryptographicVerification, file: file, line: line)
    }

    private func assertAssignmentError(_ expected: GGSigningAssignmentError, application: GGSigningApplication,
                                        selections: [GGSigningBundleProfileSelection], file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertThrowsError(try self.assign(application, selections), file: file, line: line) {
            XCTAssertEqual($0 as? GGSigningAssignmentError, expected, file: file, line: line)
        }
    }
}

enum PreflightFixture {
    static let team = "TEAM000001"
    static let prefix = "PREFIX0001"
    static let udid = "00000001-abcdef0123456789"
    static let created = Date(timeIntervalSince1970: 1_000)
    static let expiry = Date(timeIntervalSince1970: 1_000_000)
    static let certificateBytes = Data([1, 2, 3]) // Intentionally not an X.509 certificate.
    static let root = "Payload/A.app"
    static let extensionPath = root + "/PlugIns/E.appex"
    static let frameworkPath = root + "/Frameworks/F.framework"

    static func context(team: String = PreflightFixture.team, prefix: String = PreflightFixture.prefix,
                        certificate: String = PreflightFixture.hash(PreflightFixture.certificateBytes),
                        udid: String = PreflightFixture.udid, now: Date = Date(timeIntervalSince1970: 10_000)) -> GGSigningCompatibilityContext {
        return GGSigningCompatibilityContext(teamIdentifier: team, applicationIdentifierPrefix: prefix,
            certificateSHA256: certificate, deviceUDID: udid, now: now)
    }

    static func identity() -> [String: Any] {
        return ["application-identifier": self.prefix + ".test.a", "com.apple.developer.team-identifier": self.team]
    }

    static func profile(pattern: String? = nil, extraGrants: [String: Any] = [:],
                        _ mutate: (inout [String: Any]) -> Void = { _ in }) throws -> Data {
        var grants: [String: Any] = ["application-identifier": pattern ?? self.prefix + ".test.a",
            "com.apple.developer.team-identifier": self.team, "get-task-allow": true,
            "keychain-access-groups": [self.prefix + ".*"], "com.apple.security.application-groups": ["group.test.shared"],
            "aps-environment": "development", "com.apple.developer.usernotifications.communication": true]
        grants.merge(extraGrants, uniquingKeysWith: { _, new in new })
        var values: [String: Any] = ["UUID": "SYNTHETIC-PREFLIGHT", "Name": "Not an Apple profile",
            "TeamIdentifier": [self.team], "ApplicationIdentifierPrefix": [self.prefix],
            "CreationDate": self.created, "ExpirationDate": self.expiry, "DeveloperCertificates": [self.certificateBytes],
            "ProvisionedDevices": [self.udid], "Platform": ["iOS"], "ProvisionsAllDevices": false, "Entitlements": grants]
        mutate(&values)
        let plist = try PropertyListSerialization.data(fromPropertyList: values, format: .binary, options: 0)
        let oidBase = Data([0x2a, 0x86, 0x48, 0x86, 0xf7, 0x0d, 0x01, 0x07])
        let encapsulated = self.der(0x30, self.der(0x06, oidBase + Data([1])) + self.der(0xa0, self.der(0x04, plist)))
        // Empty signerInfos/digestAlgorithms. Deliberately has no CMS signature.
        let signed = self.der(0x30, self.der(0x02, Data([1])) + self.der(0x31, Data()) + encapsulated + self.der(0x31, Data()))
        return self.der(0x30, self.der(0x06, oidBase + Data([2])) + self.der(0xa0, signed))
    }

    static func hash(_ data: Data) -> String { return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }

    static func slice(cpu: UInt32 = 0x0100000c, encrypted: Bool = false, keys: [String] = [], der: Bool = false,
                      signed: Bool = true) -> GGSigningMachOSlice {
        return GGSigningMachOSlice(cpuType: cpu, encrypted: encrypted, hasCodeSignature: signed, entitlementKeys: keys, hasDEREntitlements: der)
    }

    static func bundle(path: String = PreflightFixture.root, kind: GGSigningBundleMetadata.Kind = .application, identifier: String = "test.a",
                       executable: String = "A", slices: [GGSigningMachOSlice] = [PreflightFixture.slice()]) -> GGSigningBundleMetadata {
        return GGSigningBundleMetadata(path: path, kind: kind, name: "Synthetic", bundleIdentifier: identifier, version: "1.0", build: "1",
            executable: executable, slices: slices, profile: nil, hasResourceSeal: false, iconPaths: [])
    }

    static func application(bundles: [GGSigningBundleMetadata] = [PreflightFixture.bundle()], libraries: [GGSigningBinaryMetadata] = []) -> GGSigningApplication {
        return GGSigningApplication(id: UUID(), importedAt: Date(timeIntervalSince1970: 10_000), originalFilename: "synthetic.ipa",
            archiveBytes: 1, expandedBytes: 1, archiveSHA256: String(repeating: "a", count: 64), rootBundlePath: self.root,
            bundles: bundles, dynamicLibraries: libraries, signature: .unknown, installation: .unknown, lastSignedAt: nil)
    }

    static func selection(path: String = PreflightFixture.root, profile: Data? = nil, requested: [String: Any] = [:]) throws -> GGSigningBundleProfileSelection {
        return try GGSigningBundleProfileSelection(bundlePath: path, profileData: profile ?? self.profile(),
            requestedEntitlements: GGSigningEntitlements(propertyList: requested))
    }

    private static func der(_ tag: UInt8, _ payload: Data) -> Data {
        var result = Data([tag])
        if payload.count < 128 { result.append(UInt8(payload.count)) }
        else {
            var length = payload.count
            var bytes: [UInt8] = []
            while length > 0 { bytes.insert(UInt8(length & 255), at: 0); length >>= 8 }
            result.append(UInt8(0x80 | bytes.count))
            result.append(contentsOf: bytes)
        }
        return result + payload
    }
}

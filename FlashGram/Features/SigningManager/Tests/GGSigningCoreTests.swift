import CryptoKit
import Foundation
import XCTest
import ZIPFoundation

final class GGSigningCoreTests: XCTestCase {
    private var scratch: URL!

    override func setUpWithError() throws {
        self.scratch = FileManager.default.temporaryDirectory.appendingPathComponent("GGSigningTests-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: self.scratch, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let scratch { try FileManager.default.removeItem(at: scratch) }
    }

    func testRejectsUnsafePaths() {
        for path in ["", "/Payload/a.app", "../a", "a/../b", "a/./b", "a//b", "a\\b", "C:/a", "a\u{0}b", "a\nb", "a/"] {
            XCTAssertThrowsError(try GGSigningArchivePolicy.pathKey(path, directory: false), path)
        }
        XCTAssertNoThrow(try GGSigningArchivePolicy.pathKey("Payload/Тест.app/", directory: true))
    }

    func testRecoveredGeneratedAppIDMatchesTheOriginalBundleAfterReimport() {
        let original = "com.example.original"
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let recovered = GGSigningBundleIdentity.rootIdentifier(original: original, namespace: "previous-account-namespace")
        let unrelated = GGSigningBundleIdentity.rootIdentifier(original: "com.example.unrelated", namespace: "TEAM1")
        let otherTeam = GGSigningBundleIdentity.rootIdentifier(original: original, namespace: "TEAM2")
        func profile(_ identifier: String, team: String = "TEAM1", expires: Date) -> GGSigningProfileMetadata {
            return GGSigningProfileMetadata(uuid: UUID().uuidString, name: "Synthetic", teamIdentifiers: [team],
                applicationIdentifierPrefixes: ["OLDPREFIX"], applicationIdentifier: "OLDPREFIX." + identifier,
                creationDate: now.addingTimeInterval(-1000), expirationDate: expires, developerCertificateSHA256: [],
                deviceCount: 1, cmsVerified: false)
        }
        let expired = GGSigningBundleIdentity.rootIdentifier(original: original, namespace: "EXPIRED")
        let metadata = [profile(recovered + ".Extension", expires: now.addingTimeInterval(500)),
                        profile(unrelated, expires: now.addingTimeInterval(500)),
                        profile(recovered, expires: now.addingTimeInterval(300)),
                        profile(recovered, expires: now.addingTimeInterval(100)),
                        profile(otherTeam, team: "TEAM2", expires: now.addingTimeInterval(400)),
                        profile(expired, expires: now.addingTimeInterval(-1))]
        XCTAssertEqual(GGSigningBundleIdentity.recoveredRoots(original: original, profiles: metadata, team: "TEAM1", now: now), [recovered])
        XCTAssertEqual(GGSigningBundleIdentity.recoveredRoots(original: original, profiles: metadata, team: nil, now: now), [otherTeam, recovered])
        XCTAssertEqual(GGSigningBundleIdentity.recoveredRoots(original: original, profiles: metadata, team: "TEAM1", now: now, includeExpired: true), [recovered, expired])
        XCTAssertTrue(GGSigningBundleIdentity.recoveredRoots(original: "com.example.missing", profiles: metadata, team: nil, now: now).isEmpty)
    }

    func testForeignAppIdentityKeepsExtensionsUnderTheNewRoot() throws {
        let mainPath = "Payload/Example.app"
        let originalID = "com.example.original"
        let extensionID = originalID + ".Safari.Extension"
        func bundle(_ path: String, _ kind: GGSigningBundleMetadata.Kind, _ identifier: String) -> GGSigningBundleMetadata {
            GGSigningBundleMetadata(path: path, kind: kind, name: "Example", bundleIdentifier: identifier,
                version: "1", build: "1", executable: "Executable", slices: [], profile: nil, hasResourceSeal: false, iconPaths: [])
        }
        let application = GGSigningApplication(id: UUID(), importedAt: Date(), originalFilename: "Example.ipa",
            archiveBytes: 1, expandedBytes: 1, archiveSHA256: "fixture", rootBundlePath: mainPath,
            bundles: [bundle(mainPath, .application, originalID),
                bundle(mainPath + "/PlugIns/Safari.appex", .appExtension, extensionID),
                bundle(mainPath + "/Frameworks/Support.framework", .framework, "com.example.support")],
            dynamicLibraries: [], signature: .unknown, installation: .unknown, lastSignedAt: nil)
        let root = GGSigningBundleIdentity.rootIdentifier(original: originalID, namespace: "TEAM1")
        XCTAssertTrue(GGSigningBundleIdentity.isGeneratedRoot(root))
        XCTAssertEqual(root, GGSigningBundleIdentity.rootIdentifier(original: originalID, namespace: "TEAM1"))
        XCTAssertNotEqual(root, GGSigningBundleIdentity.rootIdentifier(original: originalID, namespace: "TEAM2"))
        let mapped = try GGSigningBundleIdentity.replacingIdentifiers(in: application, rootIdentifier: root)
        XCTAssertEqual(mapped.bundles.map(\.bundleIdentifier), [root, root + ".Safari.Extension", "com.example.support"])
        XCTAssertEqual(application.mainBundle?.bundleIdentifier, originalID)
        let originalInfo: [String: Any] = ["CFBundleIdentifier": extensionID, "CFBundleExecutable": "Executable",
            "NSExtension": ["NSExtensionAttributes": ["WKAppBundleIdentifier": originalID]]]
        let data = try PropertyListSerialization.data(fromPropertyList: originalInfo, format: .binary, options: 0)
        let rewritten = try GGSigningBundleIdentity.rewrittenInfo(data, originalIdentifier: extensionID,
            replacement: root + ".Safari.Extension", identifiers: [originalID: root, extensionID: root + ".Safari.Extension"])
        let info = try XCTUnwrap(PropertyListSerialization.propertyList(from: rewritten, format: nil) as? [String: Any])
        XCTAssertEqual(info["CFBundleIdentifier"] as? String, root + ".Safari.Extension")
        XCTAssertEqual(info["CFBundleExecutable"] as? String, "Executable")
        let ext = info["NSExtension"] as? [String: Any]
        let attributes = ext?["NSExtensionAttributes"] as? [String: Any]
        XCTAssertEqual(attributes?["WKAppBundleIdentifier"] as? String, root)

        let moddedApp = GGSigningApplication(id: UUID(), importedAt: Date(), originalFilename: "Modded.ipa",
            archiveBytes: 1, expandedBytes: 1, archiveSHA256: "fixture2", rootBundlePath: mainPath,
            bundles: [bundle(mainPath, .application, "com.google.ios.youtube"),
                bundle(mainPath + "/PlugIns/Open.appex", .appExtension, "com.google.ios.YouTube.Open_Extension"),
                bundle(mainPath + "/PlugIns/Custom.appex", .appExtension, "org.modder.injected.extension")],
            dynamicLibraries: [], signature: .unknown, installation: .unknown, lastSignedAt: nil)
        let moddedMapped = try GGSigningBundleIdentity.replacingIdentifiers(in: moddedApp, rootIdentifier: root)
        XCTAssertEqual(moddedMapped.bundles[1].bundleIdentifier, root + ".Open-Extension")
        XCTAssertTrue(moddedMapped.bundles[2].bundleIdentifier.hasPrefix(root + ".ext-"))
    }

    func testUpdateOfFlashGramKeepsTheIdentifiersOfItsInstalledCopy() throws {
        let original = "com.local.telegram"
        let generated = GGSigningBundleIdentity.rootIdentifier(original: original, namespace: "TEAM1")
        for identifier in [original, original + ".ABCDE12345", generated] {
            XCTAssertTrue(GGSigningBundleIdentity.isInstalled(identifier, original: original), identifier)
        }
        for identifier in ["com.local.telegram2", "com.example.other"] {
            XCTAssertFalse(GGSigningBundleIdentity.isInstalled(identifier, original: original), identifier)
        }
        XCTAssertFalse(GGSigningBundleIdentity.isInstalled(generated, original: "com.example.other"))
        XCTAssertFalse(GGSigningBundleIdentity.isInstalled(original, original: ""))

        // What the previous installer called the extensions is read from the installed copy itself.
        let installed = self.scratch.appendingPathComponent("Installed.app", isDirectory: true)
        let widget = installed.appendingPathComponent("PlugIns/Widget.appex", isDirectory: true)
        try FileManager.default.createDirectory(at: widget, withIntermediateDirectories: true)
        try PropertyListSerialization.data(fromPropertyList: ["CFBundleIdentifier": original + ".TEAM1.Renamed"], format: .binary, options: 0)
            .write(to: widget.appendingPathComponent("Info.plist"))
        let identifiers = GGSigningSelfApplication.installedIdentifiers(in: installed)
        XCTAssertEqual(identifiers, ["PlugIns/Widget.appex": original + ".TEAM1.Renamed"])

        let mainPath = "Payload/Telegram.app"
        func bundle(_ path: String, _ kind: GGSigningBundleMetadata.Kind, _ identifier: String) -> GGSigningBundleMetadata {
            GGSigningBundleMetadata(path: path, kind: kind, name: "FlashGram", bundleIdentifier: identifier,
                version: "2", build: "2", executable: "Telegram", slices: [], profile: nil, hasResourceSeal: false, iconPaths: [])
        }
        let update = GGSigningApplication(id: UUID(), importedAt: Date(), originalFilename: "FlashGram.ipa",
            archiveBytes: 1, expandedBytes: 1, archiveSHA256: "fixture", rootBundlePath: mainPath,
            bundles: [bundle(mainPath, .application, original),
                bundle(mainPath + "/PlugIns/Widget.appex", .appExtension, original + ".Widget"),
                bundle(mainPath + "/PlugIns/Added.appex", .appExtension, original + ".Added")],
            dynamicLibraries: [], signature: .unknown, installation: .unknown, lastSignedAt: nil)
        let mapped = try GGSigningBundleIdentity.updatingInstalled(update, rootIdentifier: original + ".TEAM1", installed: identifiers)
        XCTAssertEqual(mapped.bundles.map(\.bundleIdentifier),
                       [original + ".TEAM1", original + ".TEAM1.Renamed", original + ".TEAM1.Added"])
        XCTAssertThrowsError(try GGSigningBundleIdentity.updatingInstalled(update, rootIdentifier: "com.example.other", installed: identifiers))
    }

    func testCertificateReplacementIsRememberedUntilFlashGramCarriesItsOwnCertificate() throws {
        let suite = "GGSigningCoreTests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        XCTAssertNil(GGSigningCertificateReplacement.unfinished(installedCertificates: ["old"], ownCertificates: ["new"], defaults: defaults))
        GGSigningCertificateReplacement.begin(at: now, defaults: defaults)
        XCTAssertEqual(GGSigningCertificateReplacement.unfinished(installedCertificates: ["old"], ownCertificates: ["new"], defaults: defaults), now)
        XCTAssertEqual(GGSigningCertificateReplacement.unfinished(installedCertificates: ["old"], ownCertificates: [], defaults: defaults), now)
        XCTAssertNil(GGSigningCertificateReplacement.unfinished(installedCertificates: ["new"], ownCertificates: ["new"], defaults: defaults))
        XCTAssertNil(GGSigningCertificateReplacement.started(defaults: defaults))

        let waiting = GGSigningCertificateReplacement.Installation(id: UUID(), requestedAt: now)
        GGSigningCertificateReplacement.remember(waiting, defaults: defaults)
        XCTAssertEqual(GGSigningCertificateReplacement.installation(now: now.addingTimeInterval(3_600), defaults: defaults), waiting)
        XCTAssertNil(GGSigningCertificateReplacement.installation(now: now.addingTimeInterval(25 * 3_600), defaults: defaults))
        XCTAssertNil(GGSigningCertificateReplacement.installation(now: now, defaults: defaults))
    }

    func testSigningIdentifierIsPersistedAcrossRetries() throws {
        let store = try self.store()
        let source = try self.file(try SigningFixture.ipa(), name: "unsigned.ipa")
        let cancellation = GGSigningCancellation()
        let pending = try store.analyze(source: source, cancellation: cancellation, progress: { _ in })
        try store.commit(pending, cancellation: cancellation)
        let id = pending.application.id
        XCTAssertNil(try store.signingRootIdentifier(id: id, proposed: nil))
        let first = GGSigningBundleIdentity.rootIdentifier(original: "com.example.original", namespace: "TEAM1")
        let second = GGSigningBundleIdentity.rootIdentifier(original: "com.example.original", namespace: "TEAM2")
        XCTAssertEqual(try store.signingRootIdentifier(id: id, proposed: first), first)
        let reopened = GGSigningStorage(root: store.root)
        XCTAssertEqual(try reopened.signingRootIdentifier(id: id, proposed: second), first)
        XCTAssertEqual(try reopened.signingRootIdentifier(id: id, proposed: nil), first)
        XCTAssertEqual(try reopened.replaceSigningRootIdentifier(id: id, replacement: second), second)
        XCTAssertEqual(try GGSigningStorage(root: store.root).signingRootIdentifier(id: id, proposed: nil), second)
        XCTAssertEqual(try reopened.load(), [pending.application])
    }

    func testInstallationReceiptRemainsAtActuallyInstalledRevision() throws {
        let store = try self.store()
        let source = try self.file(try SigningFixture.ipa(), name: "unsigned.ipa")
        let cancellation = GGSigningCancellation()
        let pending = try store.analyze(source: source, cancellation: cancellation, progress: { _ in })
        try store.commit(pending, cancellation: cancellation)
        let id = pending.application.id
        XCTAssertNil(try store.installationReceipt(id: id))
        let now = Date()
        let device = "00001234-000123456789ABCD"
        let original = GGSigningInstallationReceipt(revisionID: UUID(), bundleIdentifier: "org.example.signed", deviceUDID: device,
            installedAt: now, expiresAt: now.addingTimeInterval(3600))
        try store.recordInstallation(id: id, receipt: original)

        // Signing a replacement updates the library pointer, but the installed profile still expires at the old time.
        let replacement = GGSigningLocalRevision(id: UUID(), bytes: 1, sha256: String(repeating: "0", count: 64),
            signedAt: now, expiresAt: now.addingTimeInterval(7 * 86400), earlierEvents: nil, bundleIdentifier: original.bundleIdentifier, recipe: nil)
        let folder = store.root.appendingPathComponent("Applications").appendingPathComponent(id.uuidString)
        try Data([0]).write(to: folder.appendingPathComponent(replacement.fileName))
        try JSONEncoder().encode(replacement).write(to: folder.appendingPathComponent("signed.json"))
        let reopened = GGSigningStorage(root: store.root)
        XCTAssertEqual(try reopened.localRevision(id: id), replacement)
        XCTAssertFalse(replacement.isCurrentRecipe, "a copy signed before repairs existed has to be signed again")
        XCTAssertEqual(try reopened.installationReceipt(id: id), original)
        let updated = GGSigningInstallationReceipt(revisionID: replacement.id, bundleIdentifier: original.bundleIdentifier,
            deviceUDID: device, installedAt: now.addingTimeInterval(1), expiresAt: replacement.expiresAt)
        try reopened.recordInstallation(id: id, receipt: updated)
        XCTAssertEqual(try GGSigningStorage(root: store.root).installationReceipt(id: id), updated)
    }

    func testCopyReplacedByAnotherEntryIsNeverRenewed() {
        let device = "00001234-000123456789ABCD"
        let now = Date()
        func receipt(_ bundle: String, _ age: TimeInterval, _ on: String = "00001234-000123456789abcd") -> GGSigningInstallationReceipt {
            return GGSigningInstallationReceipt(revisionID: nil, bundleIdentifier: bundle, deviceUDID: on, installedAt: now.addingTimeInterval(-age), expiresAt: nil)
        }
        func revision(_ bundle: String?) -> GGSigningLocalRevision {
            return GGSigningLocalRevision(id: UUID(), bytes: 1, sha256: "", signedAt: now, expiresAt: now.addingTimeInterval(1),
                earlierEvents: nil, bundleIdentifier: bundle, recipe: nil)
        }
        let old = UUID(), new = UUID(), signedOnly = UUID(), other = UUID(), elsewhere = UUID(), unknown = UUID()
        let receipts = [old: receipt("org.example.video", 100), new: receipt("org.example.video", 10),
                        other: receipt("org.example.music", 500), elsewhere: receipt("org.example.music", 1, "another-device-000000000")]
        let revisions = [old: revision("org.example.video"), signedOnly: revision("org.example.video"),
                         other: revision("org.example.music"), unknown: revision(nil)]
        XCTAssertEqual(GGSigningInstallationReceipt.replaced(receipts: receipts, revisions: revisions, on: device), [old, signedOnly])
        XCTAssertEqual(GGSigningInstallationReceipt.replaced(receipts: [:], revisions: revisions, on: device), [])
    }

    func testRejectsCaseAndUnicodeAliasesAndFileParents() {
        for names in [["Payload/A", "payload/a"], ["a/café", "a/cafe\u{301}"], ["a", "a/b"]] {
            XCTAssertThrowsError(try GGSigningArchivePolicy.validatePaths(names.map { self.index($0) }))
        }
    }

    func testZIPPreflightAcceptsClassicArchiveAndDescriptor() throws {
        for descriptor in [false, true] {
            let bytes = SigningFixture.zip([("Payload/A.app/a", Data("content".utf8))], descriptor: descriptor)
            let entries = try self.preflight(bytes)
            XCTAssertEqual(entries.count, 1)
            XCTAssertEqual(entries[0].expandedBytes, 7)
            XCTAssertEqual(entries[0].crc32, SigningFixture.crc(Data("content".utf8)))
        }
    }

    func testInstalledApplicationArchiveKeepsPayloadAndProducesStableBytes() throws {
        let bundle = self.scratch.appendingPathComponent("FlashGram.app", isDirectory: true)
        let plugin = bundle.appendingPathComponent("PlugIns/Share.appex", isDirectory: true)
        try FileManager.default.createDirectory(at: plugin, withIntermediateDirectories: true)
        try Data("application".utf8).write(to: bundle.appendingPathComponent("FlashGram"))
        try Data("extension".utf8).write(to: plugin.appendingPathComponent("Share"))
        try Data().write(to: bundle.appendingPathComponent("Empty"))
        let first = self.scratch.appendingPathComponent("First.ipa")
        let second = self.scratch.appendingPathComponent("Second.ipa")
        let limits = GGSigningArchiveLimits()
        var progress = 0.0
        try GGSigningSelfApplication.package(bundleURL: bundle, to: first, limits: limits, cancellation: GGSigningCancellation()) {
            progress = $0
        }
        try GGSigningSelfApplication.package(bundleURL: bundle, to: second, limits: limits, cancellation: GGSigningCancellation())
        XCTAssertEqual(progress, 1)
        XCTAssertEqual(try Data(contentsOf: first), try Data(contentsOf: second))
        let entries = try GGSigningZIPPreflight.read(url: first, limits: limits, cancellation: GGSigningCancellation())
        XCTAssertEqual(entries.map(\.path), [
            "Payload/FlashGram.app/Empty",
            "Payload/FlashGram.app/FlashGram",
            "Payload/FlashGram.app/PlugIns/Share.appex/Share"
        ])
        XCTAssertEqual(entries.map(\.expandedBytes), [0, 11, 9])
    }

    func testInstalledApplicationArchiveRejectsSymlinksAndCancellation() throws {
        let bundle = self.scratch.appendingPathComponent("FlashGram.app", isDirectory: true)
        try FileManager.default.createDirectory(at: bundle, withIntermediateDirectories: false)
        let outside = self.scratch.appendingPathComponent("External")
        try Data([1]).write(to: outside)
        try FileManager.default.createSymbolicLink(at: bundle.appendingPathComponent("Linked"), withDestinationURL: outside)
        let destination = self.scratch.appendingPathComponent("FlashGram.ipa")
        let cancellation = GGSigningCancellation()
        XCTAssertThrowsError(try GGSigningSelfApplication.package(bundleURL: bundle, to: destination,
                                                                  limits: GGSigningArchiveLimits(), cancellation: cancellation)) {
            XCTAssertEqual($0 as? GGSigningError, .unsafePath)
        }
        cancellation.cancel()
        XCTAssertThrowsError(try GGSigningSelfApplication.package(bundleURL: bundle, to: destination,
                                                                  limits: GGSigningArchiveLimits(), cancellation: cancellation)) {
            XCTAssertEqual($0 as? GGSigningError, .cancelled)
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: destination.path))
    }

    func testZIPPreflightRejectsTruncationAtEveryByte() throws {
        let valid = SigningFixture.zip([("Payload/A.app/a", Data("content".utf8))])
        for count in 0..<valid.count {
            XCTAssertThrowsError(try self.preflight(Data(valid.prefix(count))), "length \(count)")
        }
    }

    func testZIPPreflightRejectsHeaderDisagreement() throws {
        var bytes = SigningFixture.zip([("Payload/A.app/a", Data("content".utf8))])
        bytes[30] = UInt8(ascii: "X")
        XCTAssertThrowsError(try self.preflight(bytes))
    }

    func testZIPPreflightRejectsForgedEntryCount() throws {
        var bytes = SigningFixture.zip([("a", Data([1]))])
        bytes.put16(bytes.count - 22 + 8, 2)
        bytes.put16(bytes.count - 22 + 10, 2)
        XCTAssertThrowsError(try self.preflight(bytes))
    }

    func testZIPPreflightRejectsEncryptionAndZIP64() throws {
        let valid = SigningFixture.zip([("a", Data([1]))])
        let central = Int(valid.u32(valid.count - 6))
        var encrypted = valid
        encrypted.put16(6, 1)
        encrypted.put16(central + 8, 1)
        XCTAssertThrowsError(try self.preflight(encrypted)) { XCTAssertEqual($0 as? GGSigningError, .unsupportedArchive) }
        var zip64 = valid
        zip64.put32(central + 20, UInt32.max)
        XCTAssertThrowsError(try self.preflight(zip64)) { XCTAssertEqual($0 as? GGSigningError, .unsupportedArchive) }
    }

    func testZIPPreflightRejectsSymlinksAndOverlappingData() throws {
        var link = SigningFixture.zip([("a", Data("target".utf8))])
        let central = Int(link.u32(link.count - 6))
        link.put32(central + 38, UInt32(0xa1ff) << 16)
        XCTAssertThrowsError(try self.preflight(link))
        var overlap = SigningFixture.zip([("a", Data([1])), ("b", Data([2]))])
        let cd = Int(overlap.u32(overlap.count - 6))
        let second = cd + 46 + 1
        overlap.put32(second + 42, 0)
        XCTAssertThrowsError(try self.preflight(overlap))
    }

    func testZIPPreflightRejectsLimitsBeforeDecompression() throws {
        let bytes = SigningFixture.zip([("a", Data(repeating: 1, count: 200))])
        var limits = GGSigningArchiveLimits()
        limits.entryBytes = 100
        XCTAssertThrowsError(try self.preflight(bytes, limits: limits))
        limits.entryBytes = 1_000
        limits.expandedBytes = 100
        XCTAssertThrowsError(try self.preflight(bytes, limits: limits))
    }

    func testZIPPreflightRejectsForgedDataDescriptor() throws {
        var bytes = SigningFixture.zip([("a", Data([1, 2, 3]))], descriptor: true)
        bytes.put32(30 + 1 + 3 + 4, 0)
        XCTAssertThrowsError(try self.preflight(bytes))
    }

    func testMachOInventoryDoesNotAssertSignatureTrust() throws {
        let url = try self.file(SigningFixture.macho(signed: true), name: "signed.macho")
        let slices = try GGSigningMachOParser.parse(url: url, cancellation: GGSigningCancellation())
        XCTAssertEqual(slices.count, 1)
        XCTAssertTrue(slices[0].hasCodeSignature)
        XCTAssertEqual(slices[0].entitlementKeys, ["application-identifier"])
        // This fixture contains no actual valid CMS/code-page hashes, deliberately.
    }

    func testMachORejectsEveryTruncatedSignedFixture() throws {
        let data = SigningFixture.macho(signed: true)
        for count in 0..<data.count {
            let url = try self.file(Data(data.prefix(count)), name: "truncated.macho")
            XCTAssertThrowsError(try GGSigningMachOParser.parse(url: url, cancellation: GGSigningCancellation()), "length \(count)")
        }
    }

    func testMachORejectsZeroSizeLoadCommand() throws {
        var data = SigningFixture.macho(signed: true)
        data.put32(36, 0)
        let url = try self.file(data, name: "bad.macho")
        XCTAssertThrowsError(try GGSigningMachOParser.parse(url: url, cancellation: GGSigningCancellation()))
    }

    func testMachORejectsSignatureOffsetsOutsideSlice() throws {
        var data = SigningFixture.macho(signed: true)
        data.put32(40, UInt32.max)
        let url = try self.file(data, name: "bad.macho")
        XCTAssertThrowsError(try GGSigningMachOParser.parse(url: url, cancellation: GGSigningCancellation()))
    }

    func testMachORejectsOverlappingSignatureSlots() throws {
        var data = SigningFixture.macho(signed: true)
        // Both slot offsets point at the CodeDirectory.
        data.putBE32(48 + 24, 28)
        let url = try self.file(data, name: "bad.macho")
        XCTAssertThrowsError(try GGSigningMachOParser.parse(url: url, cancellation: GGSigningCancellation()))
    }

    func testMachOInventoryDetectsEncryptedCode() throws {
        let url = try self.file(SigningFixture.encryptedMachO(), name: "encrypted.macho")
        XCTAssertTrue(try GGSigningMachOParser.parse(url: url, cancellation: GGSigningCancellation())[0].encrypted)
    }

    func testProfileParserNeverClaimsCMSTrustOrConfusesPrefixWithTeam() throws {
        let profile = try GGSigningProfileParser.parse(SigningFixture.profile())
        XCTAssertFalse(profile.cmsVerified)
        XCTAssertEqual(profile.teamIdentifiers, ["TESTTEAM"])
        XCTAssertEqual(profile.applicationIdentifierPrefixes, ["OLDPREFIX"])
        XCTAssertNotEqual(profile.teamIdentifiers, profile.applicationIdentifierPrefixes)
        XCTAssertEqual(profile.developerCertificateSHA256.count, 1)
    }

    func testProfileParserRejectsXMLSearchAndIndefiniteDER() throws {
        XCTAssertThrowsError(try GGSigningProfileParser.parse(Data("garbage<?xml version='1.0'?>".utf8)))
        XCTAssertThrowsError(try GGSigningProfileParser.parse(Data([0x30, 0x80, 0, 0])))
        var truncated = SigningFixture.profile()
        truncated.removeLast()
        XCTAssertThrowsError(try GGSigningProfileParser.parse(truncated))
    }

    func testProfileParserRejectsExpiredBeforeCreation() throws {
        XCTAssertThrowsError(try GGSigningProfileParser.parse(SigningFixture.profile(expiry: Date(timeIntervalSince1970: 1))))
    }

    func testExpiryThresholdsUseActualHours() {
        let now = Date(timeIntervalSince1970: 10_000)
        XCTAssertEqual(GGSigningExpiryBand.value(expiry: nil, now: now), .unknown)
        XCTAssertEqual(GGSigningExpiryBand.value(expiry: now, now: now), .expired)
        XCTAssertEqual(GGSigningExpiryBand.value(expiry: now.addingTimeInterval(86_399), now: now), .urgent)
        XCTAssertEqual(GGSigningExpiryBand.value(expiry: now.addingTimeInterval(86_400), now: now), .soon)
        XCTAssertEqual(GGSigningExpiryBand.value(expiry: now.addingTimeInterval(3 * 86_400), now: now), .soon)
        XCTAssertEqual(GGSigningExpiryBand.value(expiry: now.addingTimeInterval(3 * 86_400 + 1), now: now), .healthy)
    }

    func testOriginalSurvivesReviewCancelCommitAndExport() throws {
        let bytes = try SigningFixture.ipa(signed: true, profile: true, nested: true)
        let source = try self.file(bytes, name: "input.ipa")
        let store = try self.store()
        let cancelledReview = try store.analyze(source: source, cancellation: GGSigningCancellation(), progress: { _ in })
        XCTAssertTrue(try store.load().isEmpty)
        try store.discard(cancelledReview)
        XCTAssertTrue(try store.load().isEmpty)
        let pending = try store.analyze(source: source, cancellation: GGSigningCancellation(), progress: { _ in })
        XCTAssertEqual(pending.application.bundles.count, 3)
        XCTAssertEqual(pending.application.signature, .unknown)
        XCTAssertEqual(pending.application.installation, .unknown)
        XCTAssertEqual(pending.application.displayStatus(now: Date()), .unknown)
        XCTAssertNil(pending.application.lastSignedAt)
        try store.commit(pending, cancellation: GGSigningCancellation())
        XCTAssertEqual(try store.load(), [pending.application])
        let exported = try store.createExport(id: pending.application.id, cancellation: GGSigningCancellation())
        XCTAssertEqual(try Data(contentsOf: exported), bytes)
        XCTAssertEqual(try Data(contentsOf: source), bytes)
        try store.discardExport(exported)
        XCTAssertFalse(FileManager.default.fileExists(atPath: exported.path))
        try store.remove(id: pending.application.id)
        XCTAssertTrue(try store.load().isEmpty)
    }

    func testImporterDoesNotInventSignatureForUnsignedCode() throws {
        let store = try self.store()
        let source = try self.file(try SigningFixture.ipa(), name: "unsigned.ipa")
        let pending = try store.analyze(source: source, cancellation: GGSigningCancellation(), progress: { _ in })
        XCTAssertEqual(pending.application.signature, .unsigned)
        XCTAssertEqual(pending.application.displayStatus(now: Date()), .unsigned)
        try store.discard(pending)
    }

    func testAllArchiveResourcesAreChecksummedNotJustInfoPlist() throws {
        var bytes = try SigningFixture.ipa(extra: [("Payload/A.app/resource.txt", Data("original".utf8))])
        let target = Data("original".utf8)
        let range = try XCTUnwrap(bytes.range(of: target))
        bytes[range.lowerBound] ^= 0xff
        let store = try self.store()
        let source = try self.file(bytes, name: "corrupt.ipa")
        XCTAssertThrowsError(try store.analyze(source: source, cancellation: GGSigningCancellation(), progress: { _ in }))
        XCTAssertTrue(try store.load().isEmpty)
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(at: store.root.appendingPathComponent("Staging"), includingPropertiesForKeys: nil).isEmpty)
    }

    func testCancellationDuringAnalysisLeavesNoEntryOrStaging() throws {
        let store = try self.store()
        let source = try self.file(try SigningFixture.ipa(), name: "cancel.ipa")
        let cancellation = GGSigningCancellation()
        XCTAssertThrowsError(try store.analyze(source: source, cancellation: cancellation, progress: { _ in cancellation.cancel() })) {
            XCTAssertEqual($0 as? GGSigningError, .cancelled)
        }
        XCTAssertTrue(try store.load().isEmpty)
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(at: store.root.appendingPathComponent("Staging"), includingPropertiesForKeys: nil).isEmpty)
    }

    func testDuplicateImportDoesNotOverwriteVerifiedOriginal() throws {
        let store = try self.store()
        let source = try self.file(try SigningFixture.ipa(), name: "same.ipa")
        let first = try store.analyze(source: source, cancellation: GGSigningCancellation(), progress: { _ in })
        try store.commit(first, cancellation: GGSigningCancellation())
        let second = try store.analyze(source: source, cancellation: GGSigningCancellation(), progress: { _ in })
        XCTAssertThrowsError(try store.commit(second, cancellation: GGSigningCancellation())) {
            XCTAssertEqual($0 as? GGSigningError, .duplicateApplication)
        }
        XCTAssertEqual(try store.load(), [first.application])
        try store.discard(second)
    }

    func testExportRejectsSameSizeTampering() throws {
        let store = try self.store()
        let source = try self.file(try SigningFixture.ipa(), name: "app.ipa")
        let pending = try store.analyze(source: source, cancellation: GGSigningCancellation(), progress: { _ in })
        try store.commit(pending, cancellation: GGSigningCancellation())
        let original = store.root.appendingPathComponent("Applications/" + pending.application.id.uuidString + "/original.ipa")
        var bytes = try Data(contentsOf: original)
        bytes[0] ^= 0xff
        try bytes.write(to: original)
        let destination = self.scratch.appendingPathComponent("failed-hash-export.ipa")
        XCTAssertThrowsError(try store.export(id: pending.application.id, destination: destination, cancellation: GGSigningCancellation())) {
            XCTAssertEqual($0 as? GGSigningError, .corruptLibrary)
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: destination.path))
        XCTAssertEqual(try Data(contentsOf: original), bytes) // Failure removes only the returned copy.
        XCTAssertThrowsError(try store.createExport(id: pending.application.id, cancellation: GGSigningCancellation()))
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(at: store.root.appendingPathComponent("Exports"), includingPropertiesForKeys: nil).isEmpty)
    }

    func testFailedExportExclusiveCreationPreservesExistingFileAndDanglingLink() throws {
        let store = try self.store()
        let bytes = try SigningFixture.ipa()
        let source = try self.file(bytes, name: "export-ownership-source.ipa")
        let pending = try store.analyze(source: source, cancellation: GGSigningCancellation(), progress: { _ in })
        try store.commit(pending, cancellation: GGSigningCancellation())
        let metadataURL = store.root.appendingPathComponent("Applications/" + pending.application.id.uuidString + "/metadata.json")
        let metadata = try Data(contentsOf: metadataURL)
        let existingBytes = Data([9, 8, 7])
        let existing = try self.file(existingBytes, name: "existing-export.ipa")
        XCTAssertThrowsError(try store.export(id: pending.application.id, destination: existing, cancellation: GGSigningCancellation())) {
            XCTAssertEqual($0 as? GGSigningError, .storage)
        }
        XCTAssertEqual(try Data(contentsOf: existing), existingBytes)
        for dangling in [false, true] {
            let target = self.scratch.appendingPathComponent(UUID().uuidString + ".target")
            if !dangling { try existingBytes.write(to: target) }
            let destination = self.scratch.appendingPathComponent(UUID().uuidString + ".ipa")
            try FileManager.default.createSymbolicLink(at: destination, withDestinationURL: target)
            XCTAssertThrowsError(try store.export(id: pending.application.id, destination: destination, cancellation: GGSigningCancellation())) {
                XCTAssertEqual($0 as? GGSigningError, .storage)
            }
            // The dangling case reaches copy()/O_EXCL: failed creation must not delete the link.
            XCTAssertEqual(try FileManager.default.destinationOfSymbolicLink(atPath: destination.path), target.path)
            if dangling { XCTAssertFalse(FileManager.default.fileExists(atPath: target.path)) }
            else { XCTAssertEqual(try Data(contentsOf: target), existingBytes) }
        }
        XCTAssertEqual(try store.load(), [pending.application])
        XCTAssertEqual(try Data(contentsOf: metadataURL), metadata)
        XCTAssertEqual(try Data(contentsOf: source), bytes)
        let exported = try store.createExport(id: pending.application.id, cancellation: GGSigningCancellation())
        XCTAssertEqual(try Data(contentsOf: exported), bytes)
        try store.discardExport(exported)
    }

    func testCopySpaceExactBoundaryZeroAndOverflow() throws {
        let accepted: [(UInt64, UInt64, UInt64, UInt64)] = [
            (0, 0, 0, 0), (2, 3, 4, 9), (2, 3, 4, 10),
            (UInt64.max, 0, 0, UInt64.max), (0, UInt64.max, 0, UInt64.max),
            (0, 0, UInt64.max, UInt64.max), (UInt64.max - 2, 1, 1, UInt64.max)
        ]
        for (archive, analysis, reserve, free) in accepted {
            XCTAssertNoThrow(try GGSigningStorage.requireCopySpace(archiveBytes: archive, analysisBytes: analysis, reserveBytes: reserve, freeBytes: free))
        }
        let rejected: [(UInt64, UInt64, UInt64, UInt64)] = [
            (2, 3, 4, 8), (1, 0, 0, 0), (0, 1, 0, 0), (0, 0, 1, 0),
            (UInt64.max, 1, 0, UInt64.max), (UInt64.max, 0, 1, UInt64.max),
            (0, UInt64.max, 1, UInt64.max), (1, 1, UInt64.max, UInt64.max),
            (UInt64.max, UInt64.max, UInt64.max, UInt64.max)
        ]
        for (archive, analysis, reserve, free) in rejected {
            XCTAssertThrowsError(try GGSigningStorage.requireCopySpace(archiveBytes: archive, analysisBytes: analysis, reserveBytes: reserve, freeBytes: free)) {
                XCTAssertEqual($0 as? GGSigningError, .insufficientSpace)
            }
        }
    }

    func testOverflowingCopyReserveFailsBeforeWritingAndPreservesLibrary() throws {
        let store = try self.store()
        let bytes = try SigningFixture.ipa()
        let source = try self.file(bytes, name: "space-source.ipa")
        let pending = try store.analyze(source: source, cancellation: GGSigningCancellation(), progress: { _ in })
        try store.commit(pending, cancellation: GGSigningCancellation())
        var limits = store.limits
        limits.reserveBytes = UInt64.max
        let failing = GGSigningStorage(root: store.root, limits: limits)
        var progressCalls = 0
        XCTAssertThrowsError(try failing.analyze(source: source, cancellation: GGSigningCancellation(), progress: { _ in progressCalls += 1 })) {
            XCTAssertEqual($0 as? GGSigningError, .insufficientSpace)
        }
        XCTAssertEqual(progressCalls, 0)
        let destination = self.scratch.appendingPathComponent("space-export.ipa")
        XCTAssertThrowsError(try failing.export(id: pending.application.id, destination: destination, cancellation: GGSigningCancellation())) {
            XCTAssertEqual($0 as? GGSigningError, .insufficientSpace)
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: destination.path))
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(at: store.root.appendingPathComponent("Staging"), includingPropertiesForKeys: nil).isEmpty)
        XCTAssertEqual(try store.load(), [pending.application])
        XCTAssertEqual(try Data(contentsOf: source), bytes)
        XCTAssertEqual(try Data(contentsOf: store.root.appendingPathComponent("Applications/" + pending.application.id.uuidString + "/original.ipa")), bytes)
    }

    func testImportRejectsRegularAndDanglingSourceSymlinksBeforeCopy() throws {
        let store = try self.store()
        let bytes = try SigningFixture.ipa()
        for dangling in [false, true] {
            let target = self.scratch.appendingPathComponent(UUID().uuidString + ".target")
            if !dangling { try bytes.write(to: target) }
            let source = self.scratch.appendingPathComponent(UUID().uuidString + ".ipa")
            try FileManager.default.createSymbolicLink(at: source, withDestinationURL: target)
            var progressCalls = 0
            XCTAssertThrowsError(try store.analyze(source: source, cancellation: GGSigningCancellation(), progress: { _ in progressCalls += 1 })) {
                XCTAssertEqual($0 as? GGSigningError, .invalidArchive)
            }
            XCTAssertEqual(progressCalls, 0)
            XCTAssertEqual(try FileManager.default.destinationOfSymbolicLink(atPath: source.path), target.path)
            if dangling { XCTAssertFalse(FileManager.default.fileExists(atPath: target.path)) }
            else { XCTAssertEqual(try Data(contentsOf: target), bytes) }
            XCTAssertTrue(try store.load().isEmpty)
            XCTAssertTrue(try FileManager.default.contentsOfDirectory(at: store.root.appendingPathComponent("Staging"), includingPropertiesForKeys: nil).isEmpty)
        }
    }

    func testCorruptLibraryIsNotSilentlyReset() throws {
        let store = try self.store()
        let directory = store.root.appendingPathComponent("Applications/" + UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let metadata = directory.appendingPathComponent("metadata.json")
        try Data("not json".utf8).write(to: metadata)
        XCTAssertThrowsError(try store.load())
        XCTAssertTrue(FileManager.default.fileExists(atPath: metadata.path))
    }

    func testStartupRecoversOnlyAbandonedWork() throws {
        let store = try self.store()
        let source = try self.file(try SigningFixture.ipa(), name: "app.ipa")
        let pending = try store.analyze(source: source, cancellation: GGSigningCancellation(), progress: { _ in })
        try store.prepare()
        XCTAssertFalse(FileManager.default.fileExists(atPath: pending.directory.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: source.path))
    }

    func testCancellationImmediatelyBeforeRenameDoesNotCommit() throws {
        let cancellation = GGSigningCancellation()
        var renameBoundaryCalls = 0
        let store = try self.store(beforeCommitRename: {
            renameBoundaryCalls += 1
            cancellation.cancel()
        })
        let bytes = try SigningFixture.ipa()
        let source = try self.file(bytes, name: "rename-cancel.ipa")
        let pending = try store.analyze(source: source, cancellation: cancellation, progress: { _ in })
        XCTAssertThrowsError(try store.commit(pending, cancellation: cancellation)) {
            XCTAssertEqual($0 as? GGSigningError, .cancelled)
        }
        XCTAssertEqual(renameBoundaryCalls, 1)
        XCTAssertTrue(try store.load().isEmpty)
        XCTAssertEqual(try Data(contentsOf: pending.directory.appendingPathComponent("original.ipa")), bytes)
        try store.discard(pending)
        XCTAssertFalse(FileManager.default.fileExists(atPath: pending.directory.path))
        XCTAssertEqual(try Data(contentsOf: source), bytes)
    }

    func testCommittedRemovalSurvivesCleanupFailureAndRecoveryPreservesOtherEntry() throws {
        var failCleanup = true
        var cleanupAttempts: [URL] = []
        let store = try self.store(removeStagingItem: { url in
            cleanupAttempts.append(url)
            if failCleanup { throw GGSigningError.storage }
            try FileManager.default.removeItem(at: url)
        })
        let firstBytes = try SigningFixture.ipa()
        let secondBytes = try SigningFixture.ipa(extra: [("Payload/A.app/other", Data([1]))])
        let firstSource = try self.file(firstBytes, name: "remove-first.ipa")
        let secondSource = try self.file(secondBytes, name: "keep-second.ipa")
        let first = try store.analyze(source: firstSource, cancellation: GGSigningCancellation(), progress: { _ in })
        try store.commit(first, cancellation: GGSigningCancellation())
        let second = try store.analyze(source: secondSource, cancellation: GGSigningCancellation(), progress: { _ in })
        try store.commit(second, cancellation: GGSigningCancellation())
        XCTAssertNoThrow(try store.remove(id: first.application.id))
        XCTAssertEqual(try store.load(), [second.application])
        XCTAssertEqual(cleanupAttempts.count, 1)
        let trash = try XCTUnwrap(cleanupAttempts.first)
        XCTAssertEqual(try Data(contentsOf: trash.appendingPathComponent("original.ipa")), firstBytes)
        XCTAssertThrowsError(try store.prepare()) // A failed recovery is not silently called ready.
        XCTAssertEqual(try store.load(), [second.application])
        failCleanup = false
        try store.prepare()
        XCTAssertFalse(FileManager.default.fileExists(atPath: trash.path))
        XCTAssertEqual(try store.load(), [second.application])
        let export = try store.createExport(id: second.application.id, cancellation: GGSigningCancellation())
        XCTAssertEqual(try Data(contentsOf: export), secondBytes)
        try store.discardExport(export)
        XCTAssertEqual(try Data(contentsOf: firstSource), firstBytes)
        XCTAssertEqual(try Data(contentsOf: secondSource), secondBytes)
    }

    func testRecoveryPreflightsUnknownNamesBeforeDeletingOwnedWork() throws {
        var removed: [URL] = []
        let store = try self.store(removeStagingItem: { url in
            removed.append(url)
            try FileManager.default.removeItem(at: url)
        })
        let source = try self.file(try SigningFixture.ipa(), name: "abandoned.ipa")
        let pending = try store.analyze(source: source, cancellation: GGSigningCancellation(), progress: { _ in })
        let unknown = store.root.appendingPathComponent("Exports/not-our-work")
        try Data([7]).write(to: unknown)
        XCTAssertThrowsError(try store.prepare()) { XCTAssertEqual($0 as? GGSigningError, .corruptLibrary) }
        XCTAssertTrue(removed.isEmpty)
        XCTAssertTrue(FileManager.default.fileExists(atPath: pending.directory.path))
        XCTAssertEqual(try Data(contentsOf: unknown), Data([7]))
        try FileManager.default.removeItem(at: unknown)
        try store.prepare()
        // By name: the system may list the same folder under /private/var instead of /var.
        XCTAssertEqual(removed.map { $0.lastPathComponent }, [pending.directory.lastPathComponent])
        XCTAssertTrue(FileManager.default.fileExists(atPath: source.path))
    }

    func testRecoveryRejectsUUIDFileWithoutDeletingIt() throws {
        let store = try self.store()
        let unknown = store.root.appendingPathComponent("Staging/" + UUID().uuidString)
        try Data([8]).write(to: unknown)
        XCTAssertThrowsError(try store.prepare()) { XCTAssertEqual($0 as? GGSigningError, .corruptLibrary) }
        XCTAssertEqual(try Data(contentsOf: unknown), Data([8]))
    }

    func testStagingSymlinkCannotBeCommittedDiscardedOrRecovered() throws {
        let store = try self.store()
        let bytes = try SigningFixture.ipa()
        let source = try self.file(bytes, name: "symlink-source.ipa")
        let pending = try store.analyze(source: source, cancellation: GGSigningCancellation(), progress: { _ in })
        let outside = self.scratch.appendingPathComponent("outside-staging", isDirectory: true)
        try FileManager.default.moveItem(at: pending.directory, to: outside)
        try FileManager.default.createSymbolicLink(at: pending.directory, withDestinationURL: outside)
        XCTAssertThrowsError(try store.commit(pending, cancellation: GGSigningCancellation())) {
            XCTAssertEqual($0 as? GGSigningError, .corruptLibrary)
        }
        XCTAssertThrowsError(try store.discard(pending)) { XCTAssertEqual($0 as? GGSigningError, .corruptLibrary) }
        XCTAssertThrowsError(try store.prepare()) { XCTAssertEqual($0 as? GGSigningError, .corruptLibrary) }
        XCTAssertTrue(try store.load().isEmpty)
        XCTAssertEqual(try Data(contentsOf: outside.appendingPathComponent("original.ipa")), bytes)
        XCTAssertEqual(try Data(contentsOf: source), bytes)
    }

    func testForgedPendingOutsideStagingCannotBeMovedOrDeleted() throws {
        let store = try self.store()
        let source = try self.file(try SigningFixture.ipa(), name: "forged-source.ipa")
        let pending = try store.analyze(source: source, cancellation: GGSigningCancellation(), progress: { _ in })
        let forged = GGSigningStorage.Pending(directory: self.scratch, application: pending.application)
        XCTAssertThrowsError(try store.commit(forged, cancellation: GGSigningCancellation())) {
            XCTAssertEqual($0 as? GGSigningError, .storage)
        }
        XCTAssertThrowsError(try store.discard(forged)) { XCTAssertEqual($0 as? GGSigningError, .storage) }
        XCTAssertTrue(FileManager.default.fileExists(atPath: source.path))
        XCTAssertTrue(try store.load().isEmpty)
        try store.discard(pending)
    }

    func testDanglingStagingAndExportDirectoriesAreRejectedNotSilentlyDiscarded() throws {
        let store = try self.store()
        let source = try self.file(try SigningFixture.ipa(), name: "dangling-cleanup.ipa")
        let committed = try store.analyze(source: source, cancellation: GGSigningCancellation(), progress: { _ in })
        try store.commit(committed, cancellation: GGSigningCancellation())
        let pending = try store.analyze(source: source, cancellation: GGSigningCancellation(), progress: { _ in })
        let export = try store.createExport(id: committed.application.id, cancellation: GGSigningCancellation())
        let exportDirectory = export.deletingLastPathComponent()
        for directory in [pending.directory, exportDirectory] {
            let saved = self.scratch.appendingPathComponent(UUID().uuidString, isDirectory: true)
            try FileManager.default.moveItem(at: directory, to: saved)
            let missing = self.scratch.appendingPathComponent(UUID().uuidString, isDirectory: true)
            try FileManager.default.createSymbolicLink(at: directory, withDestinationURL: missing)
            if directory == pending.directory {
                XCTAssertThrowsError(try store.discard(pending)) { XCTAssertEqual($0 as? GGSigningError, .corruptLibrary) }
            } else {
                XCTAssertThrowsError(try store.discardExport(export)) { XCTAssertEqual($0 as? GGSigningError, .corruptLibrary) }
            }
            XCTAssertEqual(try FileManager.default.destinationOfSymbolicLink(atPath: directory.path), missing.path)
            XCTAssertTrue(FileManager.default.fileExists(atPath: saved.path))
            XCTAssertFalse(FileManager.default.fileExists(atPath: missing.path))
        }
        XCTAssertThrowsError(try store.prepare()) { XCTAssertEqual($0 as? GGSigningError, .corruptLibrary) }
        XCTAssertEqual(try store.load(), [committed.application])
    }

    func testReplacedLibraryRootIsRejectedBeforeReadWriteOrCleanup() throws {
        let store = try self.store()
        let bytes = try SigningFixture.ipa()
        let source = try self.file(bytes, name: "root-link-source.ipa")
        let committed = try store.analyze(source: source, cancellation: GGSigningCancellation(), progress: { _ in })
        try store.commit(committed, cancellation: GGSigningCancellation())
        let pending = try store.analyze(source: source, cancellation: GGSigningCancellation(), progress: { _ in })
        let export = try store.createExport(id: committed.application.id, cancellation: GGSigningCancellation())
        let outside = self.scratch.appendingPathComponent("moved-library", isDirectory: true)
        try FileManager.default.moveItem(at: store.root, to: outside)
        try FileManager.default.createSymbolicLink(at: store.root, withDestinationURL: outside)
        let destination = self.scratch.appendingPathComponent("root-link-export.ipa")
        let actions: [() throws -> Void] = [
            { _ = try store.load() },
            { _ = try store.analyze(source: source, cancellation: GGSigningCancellation(), progress: { _ in }) },
            { try store.commit(pending, cancellation: GGSigningCancellation()) },
            { try store.discard(pending) },
            { try store.remove(id: committed.application.id) },
            { _ = try store.createExport(id: committed.application.id, cancellation: GGSigningCancellation()) },
            { try store.export(id: committed.application.id, destination: destination, cancellation: GGSigningCancellation()) },
            { try store.discardExport(export) }
        ]
        for action in actions {
            XCTAssertThrowsError(try action()) { XCTAssertEqual($0 as? GGSigningError, .corruptLibrary) }
        }
        XCTAssertThrowsError(try store.prepare()) { XCTAssertEqual($0 as? GGSigningError, .storage) }
        XCTAssertEqual(try FileManager.default.destinationOfSymbolicLink(atPath: store.root.path), outside.path)
        XCTAssertFalse(FileManager.default.fileExists(atPath: destination.path))
        XCTAssertEqual(try Data(contentsOf: outside.appendingPathComponent("Applications/" + committed.application.id.uuidString + "/original.ipa")), bytes)
        XCTAssertEqual(try Data(contentsOf: outside.appendingPathComponent("Staging/" + pending.application.id.uuidString + "/original.ipa")), bytes)
        XCTAssertEqual(try Data(contentsOf: outside.appendingPathComponent("Exports/" + export.deletingLastPathComponent().lastPathComponent + "/Original.ipa")), bytes)
        XCTAssertEqual(try Data(contentsOf: source), bytes)
    }

    func testPreparedDirectoriesEnforcePrivatePermissionsOnExistingPaths() throws {
        let store = try self.store()
        let directories = [store.root] + ["Applications", "Staging", "Exports"].map { store.root.appendingPathComponent($0) }
        for directory in directories { try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: directory.path) }
        try store.prepare()
        for directory in directories {
            let attributes = try FileManager.default.attributesOfItem(atPath: directory.path)
            XCTAssertEqual((attributes[.posixPermissions] as? NSNumber)?.intValue, 0o700)
            XCTAssertEqual(try directory.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup, true)
        }
    }

    func testStagedMetadataMismatchIsRejectedBeforeRename() throws {
        let store = try self.store()
        let source = try self.file(try SigningFixture.ipa(), name: "changed-metadata.ipa")
        let pending = try store.analyze(source: source, cancellation: GGSigningCancellation(), progress: { _ in })
        var metadata = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: pending.directory.appendingPathComponent("metadata.json"))) as? [String: Any])
        metadata["originalFilename"] = "changed-without-review.ipa"
        try JSONSerialization.data(withJSONObject: metadata).write(to: pending.directory.appendingPathComponent("metadata.json"))
        XCTAssertThrowsError(try store.commit(pending, cancellation: GGSigningCancellation())) {
            XCTAssertEqual($0 as? GGSigningError, .corruptLibrary)
        }
        XCTAssertTrue(try store.load().isEmpty)
        try store.discard(pending)
    }

    func testExportDirectorySymlinkCannotBeDeletedByCallbackOrRecovery() throws {
        let store = try self.store()
        let outside = self.scratch.appendingPathComponent("outside-export", isDirectory: true)
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        let original = outside.appendingPathComponent("Original.ipa")
        try Data([9]).write(to: original)
        let link = store.root.appendingPathComponent("Exports/" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: outside)
        XCTAssertThrowsError(try store.discardExport(link.appendingPathComponent("Original.ipa"))) {
            XCTAssertEqual($0 as? GGSigningError, .corruptLibrary)
        }
        XCTAssertThrowsError(try store.prepare()) { XCTAssertEqual($0 as? GGSigningError, .corruptLibrary) }
        XCTAssertEqual(try Data(contentsOf: original), Data([9]))
    }

    func testRejectsTwoPayloadApplicationsAndMissingExecutable() throws {
        let store = try self.store()
        let extra = [("Payload/B.app/Info.plist", try SigningFixture.info("test.b", executable: "B")),
                     ("Payload/B.app/B", SigningFixture.macho())]
        let source = try self.file(try SigningFixture.ipa(extra: extra), name: "two.ipa")
        XCTAssertThrowsError(try store.analyze(source: source, cancellation: GGSigningCancellation(), progress: { _ in }))
        let missing = try self.file(SigningFixture.zip([("Payload/A.app/Info.plist", try SigningFixture.info("test.a", executable: "A"))]), name: "missing.ipa")
        XCTAssertThrowsError(try store.analyze(source: missing, cancellation: GGSigningCancellation(), progress: { _ in }))
    }

    func testCompressedZIPUsesRealDecompressorAndChecksums() throws {
        let url = scratch.appendingPathComponent("compressed.ipa")
        let archive = try Archive(url: url, accessMode: .create)
        let resources = [("Payload/A.app/Info.plist", try SigningFixture.info("test.a", executable: "A")),
                         ("Payload/A.app/A", SigningFixture.macho()),
                         ("Payload/A.app/resource", Data(repeating: 65, count: 200_000))]
        for (path, data) in resources {
            try archive.addEntry(with: path, type: .file, uncompressedSize: Int64(data.count), compressionMethod: .deflate) { position, size in
                return data.subdata(in: Int(position)..<min(data.count, Int(position) + size))
            }
        }
        let store = try self.store()
        let pending = try store.analyze(source: url, cancellation: GGSigningCancellation(), progress: { _ in })
        XCTAssertEqual(pending.application.mainBundle?.bundleIdentifier, "test.a")
        try store.discard(pending)
    }

    func testDeflateAcceptsCompleteStreamsIncludingEmptyAndFullInputChunk() throws {
        // RFC 1951 final stored block containing ABC, and a final empty fixed block.
        let block = Data([0x01, 0x03, 0x00, 0xfc, 0xff, 65, 66, 67])
        XCTAssertEqual(try self.decompress(block, bufferSize: block.count), Data("ABC".utf8))
        XCTAssertEqual(try self.decompress(Data([0x03, 0x00]), bufferSize: 16), Data())
    }

    func testDeflateRejectsEOFWithoutSpinningAndRejectsTrailingPayload() {
        let complete = Data([0x01, 0x03, 0x00, 0xfc, 0xff, 65, 66, 67])
        let nonFinal = Data([0x00, 0x03, 0x00, 0xfc, 0xff, 65, 66, 67])
        for input in [Data(), Data(complete.dropLast()), nonFinal, complete + Data([0xff])] {
            XCTAssertThrowsError(try self.decompress(input, bufferSize: 16)) { error in
                // Keep a regressed dependency from hanging the test process; reaching this
                // fixture-only safety net is a failure, not proof of parser rejection.
                XCTAssertFalse(error is SigningFixtureError, "Decompressor failed to terminate on malformed input")
            }
        }
    }

    func testMetadataBudgetFailureLeavesNoCommittedOrStagedEntry() throws {
        var limits = GGSigningArchiveLimits()
        limits.entryBytes = 1_024 * 1_024
        limits.reserveBytes = 0
        limits.metadataBytes = 512
        let store = GGSigningStorage(root: self.scratch.appendingPathComponent("SmallMetadataLibrary"), limits: limits)
        try store.prepare()
        let source = try self.file(try SigningFixture.ipa(), name: String(repeating: "a", count: 200) + ".ipa")
        XCTAssertThrowsError(try store.analyze(source: source, cancellation: GGSigningCancellation(), progress: { _ in })) {
            XCTAssertEqual($0 as? GGSigningError, .archiveLimit)
        }
        XCTAssertTrue(try store.load().isEmpty)
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(at: store.root.appendingPathComponent("Staging"), includingPropertiesForKeys: nil).isEmpty)
    }

    func testAggregateMetadataBudgetUsesOverflowSafeReservations() throws {
        let budget = GGSigningMetadataBudget(bytes: 3)
        try budget.reserve(2)
        XCTAssertThrowsError(try budget.reserve(UInt64.max)) { XCTAssertEqual($0 as? GGSigningError, .archiveLimit) }
        try budget.reserve(1)
        try budget.reserve(0)
        XCTAssertThrowsError(try budget.reserve(1)) { XCTAssertEqual($0 as? GGSigningError, .archiveLimit) }
    }

    func testNestedPlistsShareOneInventoryBudgetAndFailureCleansStaging() throws {
        var limits = GGSigningArchiveLimits()
        limits.entryBytes = 1_024 * 1_024
        limits.reserveBytes = 0
        // Each plist fits; the second nested bundle must exhaust the shared budget.
        limits.inventoryBytes = UInt64(try SigningFixture.info("test.a", executable: "A").count)
        let store = GGSigningStorage(root: self.scratch.appendingPathComponent("SmallInventoryLibrary"), limits: limits)
        try store.prepare()
        let source = try self.file(try SigningFixture.ipa(nested: true), name: "nested.ipa")
        XCTAssertThrowsError(try store.analyze(source: source, cancellation: GGSigningCancellation(), progress: { _ in })) {
            XCTAssertEqual($0 as? GGSigningError, .archiveLimit)
        }
        XCTAssertTrue(try store.load().isEmpty)
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(at: store.root.appendingPathComponent("Staging"), includingPropertiesForKeys: nil).isEmpty)
    }

    func testMachOSignaturesShareTheImportInventoryBudget() throws {
        let data = SigningFixture.macho(signed: true)
        let url = try self.file(data, name: "budget.macho")
        // 16 bytes of commands and the complete signature blob, excluding the header.
        let budget = GGSigningMetadataBudget(bytes: UInt64(data.count - 32))
        XCTAssertEqual(try GGSigningMachOParser.parse(url: url, cancellation: GGSigningCancellation(), metadataBudget: budget).count, 1)
        XCTAssertThrowsError(try GGSigningMachOParser.parse(url: url, cancellation: GGSigningCancellation(), metadataBudget: budget)) {
            XCTAssertEqual($0 as? GGSigningError, .archiveLimit)
        }
    }

    private func decompress(_ input: Data, bufferSize: Int) throws -> Data {
        var result = Data()
        var calls = 0
        _ = try Data.decompress(size: Int64(input.count), bufferSize: bufferSize, skipCRC32: false, provider: { position, count in
            calls += 1
            guard calls <= 64 else { throw SigningFixtureError.stalled }
            return input.subdata(in: Int(position)..<(Int(position) + count))
        }, consumer: { chunk in
            calls += 1
            guard calls <= 64 else { throw SigningFixtureError.stalled }
            result.append(chunk)
        })
        return result
    }

    private func file(_ data: Data, name: String) throws -> URL {
        let url = self.scratch.appendingPathComponent(name)
        try data.write(to: url)
        return url
    }

    private func preflight(_ data: Data, limits: GGSigningArchiveLimits = GGSigningArchiveLimits()) throws -> [GGSigningZIPEntry] {
        return try GGSigningZIPPreflight.read(url: self.file(data, name: "archive.zip"), limits: limits, cancellation: GGSigningCancellation())
    }

    private func store(removeStagingItem: @escaping (URL) throws -> Void = { try FileManager.default.removeItem(at: $0) },
                       beforeCommitRename: @escaping () -> Void = {}) throws -> GGSigningStorage {
        var limits = GGSigningArchiveLimits()
        limits.entryBytes = 1_024 * 1_024
        limits.reserveBytes = 0
        let store = GGSigningStorage(root: self.scratch.appendingPathComponent("Library-" + UUID().uuidString), limits: limits,
                                     removeStagingItem: removeStagingItem, beforeCommitRename: beforeCommitRename)
        try store.prepare()
        return store
    }

    private func index(_ path: String) -> GGSigningZIPEntry {
        return GGSigningZIPEntry(path: path, directory: false, compressedBytes: 0, expandedBytes: 0, crc32: 0, localOffset: 0, endOffset: 0)
    }
}

private enum SigningFixtureError: Error { case stalled }

// Synthetic, non-installable fixtures. No real credentials, certificates, app binaries or UDIDs.
enum SigningFixture {
    static func info(_ id: String, executable: String) throws -> Data {
        return try PropertyListSerialization.data(fromPropertyList: ["CFBundleIdentifier": id, "CFBundleExecutable": executable,
            "CFBundleName": executable, "CFBundleVersion": "1", "CFBundleShortVersionString": "1.0"], format: .binary, options: 0)
    }

    static func ipa(signed: Bool = false, profile: Bool = false, nested: Bool = false, extra: [(String, Data)] = []) throws -> Data {
        var items = [("Payload/A.app/Info.plist", try self.info("test.a", executable: "A")), ("Payload/A.app/A", self.macho(signed: signed))]
        if profile { items.append(("Payload/A.app/embedded.mobileprovision", self.profile())) }
        if nested {
            items += [("Payload/A.app/PlugIns/E.appex/Info.plist", try self.info("test.a.e", executable: "E")),
                      ("Payload/A.app/PlugIns/E.appex/E", self.macho(signed: signed)),
                      ("Payload/A.app/Frameworks/F.framework/Info.plist", try self.info("test.f", executable: "F")),
                      ("Payload/A.app/Frameworks/F.framework/F", self.macho(signed: signed))]
        }
        return self.zip(items + extra)
    }

    static func macho(signed: Bool = false, cpu: UInt32 = 0x0100000c) -> Data {
        var data = Data(repeating: 0, count: signed ? 48 : 32)
        data.put32(0, 0xfeedfacf)
        data.put32(4, cpu)
        data.put32(12, 2)
        if signed {
            let entitlements = try! PropertyListSerialization.data(fromPropertyList: ["application-identifier": "OLDPREFIX.test.a"], format: .xml, options: 0)
            var blob = Data(repeating: 0, count: 28 + 44 + 8)
            blob.putBE32(0, 0xfade0cc0)
            blob.putBE32(8, 2)
            blob.putBE32(12, 0)
            blob.putBE32(16, 28)
            blob.putBE32(20, 5)
            blob.putBE32(24, 72)
            blob.putBE32(28, 0xfade0c02)
            blob.putBE32(32, 44)
            blob.putBE32(72, 0xfade7171)
            blob.putBE32(76, UInt32(8 + entitlements.count))
            blob.append(entitlements)
            blob.putBE32(4, UInt32(blob.count))
            data.put32(16, 1)
            data.put32(20, 16)
            data.put32(32, 0x1d)
            data.put32(36, 16)
            data.put32(40, 48)
            data.put32(44, UInt32(blob.count))
            data.append(blob)
        }
        return data
    }

    static func encryptedMachO() -> Data {
        var data = self.macho()
        data.put32(16, 1)
        data.put32(20, 24)
        var command = Data(repeating: 0, count: 24)
        command.put32(0, 0x2c)
        command.put32(4, 24)
        command.put32(16, 1)
        data.append(command)
        return data
    }

    static func profile(expiry: Date = Date(timeIntervalSince1970: 2_000_000_000)) -> Data {
        let plist = try! PropertyListSerialization.data(fromPropertyList: [
            "UUID": "SYNTHETIC-PROFILE", "Name": "Untrusted test profile", "TeamIdentifier": ["TESTTEAM"],
            "ApplicationIdentifierPrefix": ["OLDPREFIX"], "CreationDate": Date(timeIntervalSince1970: 100),
            "ExpirationDate": expiry, "DeveloperCertificates": [Data([1, 2, 3])],
            "Entitlements": ["application-identifier": "OLDPREFIX.test.a"]
        ], format: .xml, options: 0)
        let oidBase = Data([0x2a, 0x86, 0x48, 0x86, 0xf7, 0x0d, 0x01, 0x07])
        let encapsulated = self.der(0x30, self.der(0x06, oidBase + Data([1])) + self.der(0xa0, self.der(0x04, plist)))
        let signed = self.der(0x30, self.der(0x02, Data([1])) + self.der(0x31, Data()) + encapsulated + self.der(0x31, Data()))
        return self.der(0x30, self.der(0x06, oidBase + Data([2])) + self.der(0xa0, signed))
    }

    private static func der(_ tag: UInt8, _ payload: Data) -> Data {
        var data = Data([tag])
        if payload.count < 128 { data.append(UInt8(payload.count)) }
        else {
            var length = payload.count
            var bytes: [UInt8] = []
            while length > 0 { bytes.insert(UInt8(length & 255), at: 0); length >>= 8 }
            data.append(UInt8(0x80 | bytes.count))
            data.append(contentsOf: bytes)
        }
        return data + payload
    }

    static func zip(_ items: [(String, Data)], descriptor: Bool = false) -> Data {
        var data = Data()
        var central = Data()
        for (path, content) in items {
            let name = Data(path.utf8)
            let offset = UInt32(data.count)
            let crc = self.crc(content)
            let flags: UInt16 = descriptor ? 0x808 : 0x800
            var local = Data(repeating: 0, count: 30)
            local.put32(0, 0x04034b50)
            local.put16(4, 20)
            local.put16(6, flags)
            local.put16(26, UInt16(name.count))
            if !descriptor {
                local.put32(14, crc)
                local.put32(18, UInt32(content.count))
                local.put32(22, UInt32(content.count))
            }
            data += local + name + content
            if descriptor {
                var trailing = Data(repeating: 0, count: 16)
                trailing.put32(0, 0x08074b50)
                trailing.put32(4, crc)
                trailing.put32(8, UInt32(content.count))
                trailing.put32(12, UInt32(content.count))
                data += trailing
            }
            var header = Data(repeating: 0, count: 46)
            header.put32(0, 0x02014b50)
            header.put16(4, 0x0314)
            header.put16(6, 20)
            header.put16(8, flags)
            header.put32(16, crc)
            header.put32(20, UInt32(content.count))
            header.put32(24, UInt32(content.count))
            header.put16(28, UInt16(name.count))
            header.put32(38, UInt32(path.hasSuffix("/") ? 0x41c0 : 0x81a4) << 16)
            header.put32(42, offset)
            central += header + name
        }
        let offset = UInt32(data.count)
        data += central
        var end = Data(repeating: 0, count: 22)
        end.put32(0, 0x06054b50)
        end.put16(8, UInt16(items.count))
        end.put16(10, UInt16(items.count))
        end.put32(12, UInt32(central.count))
        end.put32(16, offset)
        return data + end
    }

    static func crc(_ data: Data) -> UInt32 {
        var result: UInt32 = 0xffffffff
        for byte in data {
            result ^= UInt32(byte)
            for _ in 0..<8 { result = (result >> 1) ^ (result & 1 == 1 ? 0xedb88320 : 0) }
        }
        return result ^ 0xffffffff
    }
}

// Shared by synthetic archive/Mach-O fixtures in the core test target only.
extension Data {
    mutating func put16(_ i: Int, _ value: UInt16) {
        self[i] = UInt8(truncatingIfNeeded: value)
        self[i + 1] = UInt8(truncatingIfNeeded: value >> 8)
    }
    mutating func put32(_ i: Int, _ value: UInt32) {
        self.put16(i, UInt16(truncatingIfNeeded: value))
        self.put16(i + 2, UInt16(truncatingIfNeeded: value >> 16))
    }
    mutating func putBE32(_ i: Int, _ value: UInt32) { self.put32(i, value.byteSwapped) }
}

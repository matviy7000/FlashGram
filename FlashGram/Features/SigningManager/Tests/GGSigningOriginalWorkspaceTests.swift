import Foundation
import XCTest
import ZIPFoundation

/// Real bounded extraction of synthetic, non-installable IPA bytes. No signer,
/// Apple credentials, signature verifier or installation is exercised here.
final class GGSigningOriginalWorkspaceTests: XCTestCase {
    private var scratch: URL!
    private enum Failure: Error { case callback, cleanup }

    private struct Snapshot {
        let store: GGSigningStorage
        let application: GGSigningApplication
        let bytes: Data
        let metadata: Data
    }

    override func setUpWithError() throws {
        self.scratch = FileManager.default.temporaryDirectory.appendingPathComponent("GGOriginalWorkspace-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: self.scratch, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let scratch { try FileManager.default.removeItem(at: scratch) }
    }

    func testCompleteTreeHashesPermissionsAndLeaseScopePreserveOriginalExport() throws {
        let resource = PreflightFixture.root + "/Resources/cafe\u{301} %?#.txt"
        let emptyDirectory = PreflightFixture.root + "/Empty/"
        let items = try self.items(extra: [(resource, Data("unchanged resource".utf8)), (emptyDirectory, Data())])
        let snapshot = try self.importIPA(SigningFixture.zip(items, descriptor: true))
        var lease: GGSigningOriginalWorkspace?
        var contents: URL?
        let count = try snapshot.store.withOriginalWorkspace(id: snapshot.application.id, selections: self.selections(),
            context: PreflightFixture.context(), cancellation: GGSigningCancellation()) { workspace in
            lease = workspace
            contents = try workspace.contentsURL()
            XCTAssertEqual(workspace.application, snapshot.application)
            XCTAssertTrue(workspace.preflight.isMetadataCompatible)
            XCTAssertTrue(workspace.preflight.requiresCryptographicVerification)
            XCTAssertEqual(workspace.preflight.originalArchiveSHA256, snapshot.application.archiveSHA256)
            XCTAssertFalse(try XCTUnwrap(workspace.preflight.assignments.first).compatibility.metadata.cmsVerified)
            XCTAssertEqual(try workspace.applicationURL(), try workspace.contentsURL().appendingPathComponent(PreflightFixture.root, isDirectory: true))
            XCTAssertEqual(Set(workspace.files.map { $0.path }), Set(items.filter { !$0.0.hasSuffix("/") }.map { $0.0 }))
            for (path, bytes) in items where !path.hasSuffix("/") {
                let file = try XCTUnwrap(workspace.files.first { $0.path.utf8.elementsEqual(path.utf8) })
                XCTAssertEqual(file.bytes, UInt64(bytes.count))
                XCTAssertEqual(file.sha256, PreflightFixture.hash(bytes))
                XCTAssertEqual(try Data(contentsOf: workspace.fileURL(path: path)), bytes)
                XCTAssertEqual(file.executable, path == PreflightFixture.root + "/A")
                try self.assertPermissions(workspace.fileURL(path: path), file.executable ? 0o700 : 0o600)
            }
            let empty = try workspace.applicationURL().appendingPathComponent("Empty", isDirectory: true)
            try GGSigningStorage.regularDirectory(empty)
            try self.assertPermissions(empty, 0o700)
            try self.assertPermissions(workspace.contentsURL(), 0o700)
            XCTAssertThrowsError(try workspace.fileURL(path: PreflightFixture.root + "/Resources/café %?#.txt")) {
                XCTAssertEqual($0 as? GGSigningError, .unsafePath)
            }
            for path in ["../original.ipa", PreflightFixture.root + "/Missing", emptyDirectory] {
                XCTAssertThrowsError(try workspace.fileURL(path: path)) { XCTAssertEqual($0 as? GGSigningError, .unsafePath) }
            }
            return workspace.files.count
        }
        XCTAssertEqual(count, items.count - 1)
        try self.assertExpired(XCTUnwrap(lease))
        XCTAssertFalse(FileManager.default.fileExists(atPath: try XCTUnwrap(contents).path))
        try self.assertUnchanged(snapshot)
        try self.assertEmptyStaging(snapshot.store)
        let exported = try snapshot.store.createExport(id: snapshot.application.id, cancellation: GGSigningCancellation())
        XCTAssertEqual(try Data(contentsOf: exported), snapshot.bytes)
        try snapshot.store.discardExport(exported)
    }

    func testNestedCodeAndResourcesUseExactPerBundleAssignments() throws {
        let clip = PreflightFixture.root + "/AppClips/C.app"
        let framework = PreflightFixture.extensionPath + "/Frameworks/F.framework"
        let dylib = clip + "/Frameworks/helper.dylib"
        let extra = [(PreflightFixture.extensionPath + "/Info.plist", try SigningFixture.info("test.a.e", executable: "E")),
            (PreflightFixture.extensionPath + "/E", SigningFixture.macho()),
            (clip + "/Info.plist", try SigningFixture.info("test.a.c", executable: "C")), (clip + "/C", SigningFixture.macho()),
            (framework + "/Info.plist", try SigningFixture.info("test.f", executable: "F")), (framework + "/F", SigningFixture.macho()),
            (dylib, SigningFixture.macho()), (framework + "/Resources/data", Data([3, 2, 1]))]
        let snapshot = try self.importIPA(SigningFixture.zip(self.items(extra: extra)))
        let selections = try self.selections() + [PreflightFixture.selection(path: PreflightFixture.extensionPath,
            profile: PreflightFixture.profile(pattern: PreflightFixture.prefix + ".test.a.e")),
            PreflightFixture.selection(path: clip, profile: PreflightFixture.profile(pattern: PreflightFixture.prefix + ".test.a.c"))]
        let expected = try snapshot.store.preflightOriginal(id: snapshot.application.id, selections: selections,
            context: PreflightFixture.context(), cancellation: GGSigningCancellation())
        try snapshot.store.withOriginalWorkspace(id: snapshot.application.id, selections: selections,
            context: PreflightFixture.context(), cancellation: GGSigningCancellation()) { workspace in
            XCTAssertEqual(workspace.preflight.nestedSigningOrder, expected.nestedSigningOrder)
            XCTAssertEqual(workspace.preflight.assignments.map { $0.bundlePath }, expected.assignments.map { $0.bundlePath })
            XCTAssertEqual(Set(workspace.files.filter { $0.executable }.map { $0.path }),
                Set([PreflightFixture.root + "/A", PreflightFixture.extensionPath + "/E", clip + "/C", framework + "/F", dylib]))
            for (path, bytes) in extra { XCTAssertEqual(try Data(contentsOf: workspace.fileURL(path: path)), bytes) }
            XCTAssertEqual(workspace.preflight.nestedSigningOrder.last, PreflightFixture.root)
        }
        try self.assertUnchanged(snapshot)
        try self.assertEmptyStaging(snapshot.store)
    }

    func testIncompatibleIncompleteAndEncryptedInputsNeverCallAction() throws {
        let snapshot = try self.importIPA(SigningFixture.zip(self.items()))
        let expired = try PreflightFixture.selection(profile: PreflightFixture.profile { $0["ExpirationDate"] = PreflightFixture.created })
        var calls = 0
        for selections in [[expired], []] {
            XCTAssertThrowsError(try snapshot.store.withOriginalWorkspace(id: snapshot.application.id, selections: selections,
                context: PreflightFixture.context(), cancellation: GGSigningCancellation()) { _ in calls += 1 })
            try self.assertUnchanged(snapshot)
            try self.assertEmptyStaging(snapshot.store)
        }
        let encrypted = try self.importIPA(SigningFixture.zip(self.items(binary: SigningFixture.encryptedMachO())))
        XCTAssertThrowsError(try encrypted.store.withOriginalWorkspace(id: encrypted.application.id, selections: self.selections(),
            context: PreflightFixture.context(), cancellation: GGSigningCancellation()) { _ in calls += 1 }) {
            XCTAssertEqual($0 as? GGSigningAssignmentError, .encryptedBinary(PreflightFixture.root))
        }
        XCTAssertEqual(calls, 0)
        try self.assertUnchanged(encrypted)
        try self.assertEmptyStaging(encrypted.store)
    }

    func testCopyReinspectionAndUnpackCancellationNeverCallAction() throws {
        let snapshot = try self.importIPA(SigningFixture.zip(self.items(extra: [(PreflightFixture.root + "/large", Data(repeating: 3, count: 200_000))])))
        for threshold in [0.0, 0.1, 0.45, 0.6, 0.95] {
            let cancellation = GGSigningCancellation()
            var calls = 0
            XCTAssertThrowsError(try snapshot.store.withOriginalWorkspace(id: snapshot.application.id, selections: self.selections(),
                context: PreflightFixture.context(), cancellation: cancellation,
                progress: { if $0 >= threshold { cancellation.cancel() } }) { _ in calls += 1 }) {
                XCTAssertEqual($0 as? GGSigningError, .cancelled)
            }
            XCTAssertEqual(calls, 0)
            try self.assertUnchanged(snapshot)
            try self.assertEmptyStaging(snapshot.store)
        }
        let cancelled = GGSigningCancellation()
        cancelled.cancel()
        XCTAssertThrowsError(try snapshot.store.withOriginalWorkspace(id: snapshot.application.id, selections: [],
            context: PreflightFixture.context(), cancellation: cancelled) { _ in XCTFail("Cancelled action") }) {
            XCTAssertEqual($0 as? GGSigningError, .cancelled)
        }
        try self.assertEmptyStaging(snapshot.store)
    }

    func testThrowingOrCancellingActionInvalidatesLeaseAndDiscardsMutableTree() throws {
        for cancel in [false, true] {
            let snapshot = try self.importIPA(SigningFixture.zip(self.items()))
            let cancellation = GGSigningCancellation()
            var lease: GGSigningOriginalWorkspace?
            XCTAssertThrowsError(try snapshot.store.withOriginalWorkspace(id: snapshot.application.id, selections: self.selections(),
                context: PreflightFixture.context(), cancellation: cancellation) { workspace in
                lease = workspace
                try Data([9, 9]).write(to: workspace.fileURL(path: PreflightFixture.root + "/A"))
                if cancel { cancellation.cancel() }
                else { throw Failure.callback }
            }) { error in
                if cancel { XCTAssertEqual(error as? GGSigningError, .cancelled) }
                else { XCTAssertTrue(error is Failure) }
            }
            try self.assertExpired(XCTUnwrap(lease))
            try self.assertUnchanged(snapshot)
            try self.assertEmptyStaging(snapshot.store)
        }
    }

    func testLeaseCannotBeReenteredOrReusedAfterCallback() throws {
        let snapshot = try self.importIPA(SigningFixture.zip(self.items()))
        var lease: GGSigningOriginalWorkspace?
        try snapshot.store.withOriginalWorkspace(id: snapshot.application.id, selections: self.selections(),
            context: PreflightFixture.context(), cancellation: GGSigningCancellation()) { workspace in
            lease = workspace
            XCTAssertThrowsError(try GGSigningOriginalWorkspace.use(workspace, cancellation: GGSigningCancellation()) { _ in XCTFail("Reentered lease") }) {
                XCTAssertEqual($0 as? GGSigningWorkspaceError, .expired)
            }
            XCTAssertNoThrow(try workspace.contentsURL()) // Refused reentry must not expire the active callback.
        }
        XCTAssertThrowsError(try GGSigningOriginalWorkspace.use(XCTUnwrap(lease), cancellation: GGSigningCancellation()) { _ in XCTFail("Reused lease") }) {
            XCTAssertEqual($0 as? GGSigningWorkspaceError, .expired)
        }
        try self.assertEmptyStaging(snapshot.store)
    }

    func testOriginalValuesAndEverySliceSurvivePreparationAndRejectSilentChanges() throws {
        var original = PreflightFixture.identity()
        original["keychain-access-groups"] = [PreflightFixture.prefix + ".shared", PreflightFixture.prefix + ".test.a"]
        original["get-task-allow"] = true
        original["display-name"] = "cafe\u{301}"
        let grants: [String: Any] = ["display-name": "cafe\u{301}"]
        let xml = try OriginalEntitlementFixture.xml(original)
        let der = try OriginalEntitlementFixture.der(original)
        let binary = OriginalEntitlementFixture.fat(OriginalEntitlementFixture.macho(xml: xml, der: der),
            OriginalEntitlementFixture.macho(xml: xml, der: der, cpu: 0x01000007))
        let snapshot = try self.importIPA(SigningFixture.zip(self.items(binary: binary)))
        var candidate = original
        candidate["get-task-allow"] = false // The only explicit allowed downgrade.
        let selection = try PreflightFixture.selection(profile: PreflightFixture.profile(extraGrants: grants), requested: candidate)
        try snapshot.store.withOriginalWorkspace(id: snapshot.application.id, selections: [selection],
            context: PreflightFixture.context(), cancellation: GGSigningCancellation()) { workspace in
            let url = try workspace.fileURL(path: PreflightFixture.root + "/A")
            XCTAssertEqual(try Data(contentsOf: url), binary)
            let slices = try GGSigningMachOParser.reinspectEntitlements(url: url, cancellation: GGSigningCancellation(),
                metadataBudget: GGSigningMetadataBudget(bytes: GGSigningArchiveLimits().inventoryBytes))
            XCTAssertEqual(slices.count, 2)
            for slice in slices { XCTAssertEqual(slice.entitlements, try GGSigningEntitlements(propertyList: original)) }
            XCTAssertEqual(try XCTUnwrap(workspace.preflight.assignments.first).compatibility.candidateEntitlements,
                try GGSigningEntitlements(propertyList: candidate))
        }
        for key in ["display-name", "keychain-access-groups"] {
            var changed = candidate
            if key == "display-name" { changed[key] = "café" }
            else { changed[key] = [PreflightFixture.prefix + ".test.a", PreflightFixture.prefix + ".shared"] }
            let selection = try PreflightFixture.selection(profile: PreflightFixture.profile(extraGrants: grants), requested: changed)
            XCTAssertThrowsError(try snapshot.store.withOriginalWorkspace(id: snapshot.application.id, selections: [selection],
                context: PreflightFixture.context(), cancellation: GGSigningCancellation()) { _ in XCTFail("Changed original values") }) {
                XCTAssertEqual($0 as? GGSigningOriginalEntitlementError, .changedValue(PreflightFixture.root, key))
            }
        }
        try self.assertUnchanged(snapshot)
        try self.assertEmptyStaging(snapshot.store)
    }

    func testUnicodeNormalizedSelectionCannotStandInForAnExactBundlePath() throws {
        let path = PreflightFixture.root + "/AppClips/cafe\u{301}.app"
        let snapshot = try self.importIPA(SigningFixture.zip(self.items(extra: [
            (path + "/Info.plist", try SigningFixture.info("test.a.c", executable: "C")), (path + "/C", SigningFixture.macho())])))
        let profile = try PreflightFixture.profile(pattern: PreflightFixture.prefix + ".test.a.c")
        let alias = try self.selections() + [PreflightFixture.selection(path: PreflightFixture.root + "/AppClips/café.app", profile: profile)]
        XCTAssertThrowsError(try snapshot.store.withOriginalWorkspace(id: snapshot.application.id, selections: alias,
            context: PreflightFixture.context(), cancellation: GGSigningCancellation()) { _ in XCTFail("Normalized selection") }) {
            XCTAssertEqual($0 as? GGSigningAssignmentError, .unexpectedSelection)
        }
        let exact = try self.selections() + [PreflightFixture.selection(path: path, profile: profile)]
        try snapshot.store.withOriginalWorkspace(id: snapshot.application.id, selections: exact,
            context: PreflightFixture.context(), cancellation: GGSigningCancellation()) { workspace in
            XCTAssertTrue(workspace.preflight.assignments.contains { $0.bundlePath.utf8.elementsEqual(path.utf8) })
        }
        try self.assertUnchanged(snapshot)
        try self.assertEmptyStaging(snapshot.store)
    }

    func testImplicitCaseAndUnicodeDirectoryAliasesAreBlockedWithoutChangingImportPolicy() throws {
        for (first, second) in [("Resources", "resources"), ("café", "cafe\u{301}")] {
            let snapshot = try self.importIPA(SigningFixture.zip(self.items(extra: [
                (PreflightFixture.root + "/" + first + "/one", Data([1])), (PreflightFixture.root + "/" + second + "/two", Data([2]))])))
            XCTAssertThrowsError(try snapshot.store.withOriginalWorkspace(id: snapshot.application.id, selections: self.selections(),
                context: PreflightFixture.context(), cancellation: GGSigningCancellation()) { _ in XCTFail("Aliased tree") }) {
                XCTAssertEqual($0 as? GGSigningError, .duplicatePath)
            }
            try self.assertUnchanged(snapshot)
            try self.assertEmptyStaging(snapshot.store)
            let exported = try snapshot.store.createExport(id: snapshot.application.id, cancellation: GGSigningCancellation())
            XCTAssertEqual(try Data(contentsOf: exported), snapshot.bytes)
            try snapshot.store.discardExport(exported)
        }
    }

    func testComponentByteLimitAndCodeTargetSpellingAreCheckedBeforeAllocation() throws {
        for count in [255, 256] {
            let path = PreflightFixture.root + "/" + String(repeating: "a", count: count)
            let snapshot = try self.importIPA(SigningFixture.zip(self.items(extra: [(path, Data([1]))])))
            if count == 255 {
                try snapshot.store.withOriginalWorkspace(id: snapshot.application.id, selections: self.selections(),
                    context: PreflightFixture.context(), cancellation: GGSigningCancellation()) { XCTAssertNoThrow(try $0.fileURL(path: path)) }
            } else {
                XCTAssertThrowsError(try snapshot.store.withOriginalWorkspace(id: snapshot.application.id, selections: self.selections(),
                    context: PreflightFixture.context(), cancellation: GGSigningCancellation()) { _ in XCTFail("Oversized component") }) {
                    XCTAssertEqual($0 as? GGSigningError, .unsafePath)
                }
            }
            try self.assertUnchanged(snapshot)
            try self.assertEmptyStaging(snapshot.store)
        }
        let mismatched = [(PreflightFixture.root + "/Info.plist", try SigningFixture.info("test.a", executable: "café")),
            (PreflightFixture.root + "/cafe\u{301}", SigningFixture.macho())]
        let snapshot = try self.importIPA(SigningFixture.zip(mismatched))
        XCTAssertThrowsError(try snapshot.store.withOriginalWorkspace(id: snapshot.application.id, selections: self.selections(),
            context: PreflightFixture.context(), cancellation: GGSigningCancellation()) { _ in XCTFail("Normalized code target") }) {
            // Full reinspection rejects the mismatched executable before the
            // unpacker's additional exact code-target gate is reached.
            XCTAssertEqual($0 as? GGSigningAssignmentError, .invalidInventory)
        }
        try self.assertUnchanged(snapshot)
        try self.assertEmptyStaging(snapshot.store)
    }

    func testPrefixManifestBudgetIsReservedBeforeCreatingContents() throws {
        let snapshot = try self.importIPA(SigningFixture.zip(self.items()))
        let preflight = try snapshot.store.preflightOriginal(id: snapshot.application.id, selections: self.selections(),
            context: PreflightFixture.context(), cancellation: GGSigningCancellation())
        var limits = snapshot.store.limits
        limits.inventoryBytes = 1
        let contents = self.scratch.appendingPathComponent("BudgetContents", isDirectory: true)
        XCTAssertThrowsError(try GGSigningOriginalWorkspace.prepare(archiveURL: self.savedURL(snapshot, "original.ipa"), contents: contents,
            application: snapshot.application, preflight: preflight, limits: limits, cancellation: GGSigningCancellation(), progress: { _ in })) {
            XCTAssertEqual($0 as? GGSigningError, .archiveLimit)
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: contents.path))
        try self.assertUnchanged(snapshot)
    }

    func testExpandedDiskReserveIsOverflowSafeAndIncludesWholeTree() throws {
        XCTAssertNoThrow(try GGSigningOriginalWorkspace.requireSpace(expandedBytes: 6, freeBytes: 9, reserveBytes: 3))
        XCTAssertNoThrow(try GGSigningOriginalWorkspace.requireSpace(expandedBytes: UInt64.max, freeBytes: UInt64.max, reserveBytes: 0))
        let cases: [(UInt64, UInt64, UInt64)] = [(6, 8, 3), (10, 9, 0), (1, UInt64.max, UInt64.max), (UInt64.max, UInt64.max, 1)]
        for (expanded, free, reserve) in cases {
            XCTAssertThrowsError(try GGSigningOriginalWorkspace.requireSpace(expandedBytes: expanded, freeBytes: free, reserveBytes: reserve)) {
                XCTAssertEqual($0 as? GGSigningError, .insufficientSpace)
            }
        }
    }

    func testRealDeflateUnpacksEveryFileWithOriginalHashes() throws {
        let items = try self.items(extra: [(PreflightFixture.root + "/resource", Data(repeating: 65, count: 200_000)),
            (PreflightFixture.root + "/empty-file", Data())])
        let snapshot = try self.importIPA(self.compressed(items))
        try snapshot.store.withOriginalWorkspace(id: snapshot.application.id, selections: self.selections(),
            context: PreflightFixture.context(), cancellation: GGSigningCancellation()) { workspace in
            for (path, data) in items {
                XCTAssertEqual(try Data(contentsOf: workspace.fileURL(path: path)), data)
                XCTAssertEqual(try XCTUnwrap(workspace.files.first { $0.path == path }).sha256, PreflightFixture.hash(data))
            }
        }
        try self.assertUnchanged(snapshot)
        try self.assertEmptyStaging(snapshot.store)
    }

    func testCRCIsRecheckedIfPrivateArchiveChangesAfterReinspection() throws {
        let resource = PreflightFixture.root + "/resource"
        let snapshot = try self.importIPA(SigningFixture.zip(self.items(extra: [(resource, Data([1, 2, 3]))])))
        var changed = false
        var mutationError: Error?
        XCTAssertThrowsError(try snapshot.store.withOriginalWorkspace(id: snapshot.application.id, selections: self.selections(),
            context: PreflightFixture.context(), cancellation: GGSigningCancellation(), progress: { value in
                if value >= 0.45, !changed {
                    changed = true
                    do {
                        let archive = try self.privateArchive(snapshot.store)
                        let index = try XCTUnwrap(GGSigningZIPPreflight.read(url: archive, limits: snapshot.store.limits,
                            cancellation: GGSigningCancellation()).first { $0.path == resource })
                        var bytes = try Data(contentsOf: archive)
                        let local = Int(index.localOffset)
                        let payload = local + 30 + Int(bytes.u16(local + 26)) + Int(bytes.u16(local + 28))
                        bytes[payload] ^= 1
                        try bytes.write(to: archive)
                    } catch { mutationError = error }
                }
            }) { _ in XCTFail("Changed archive reached action") }) { XCTAssertEqual($0 as? GGSigningError, .corruptEntry) }
        XCTAssertTrue(changed)
        XCTAssertNil(mutationError)
        try self.assertUnchanged(snapshot)
        try self.assertEmptyStaging(snapshot.store)
    }

    func testFinalHashIsCheckedAfterUnpackBeforeAction() throws {
        let snapshot = try self.importIPA(SigningFixture.zip(self.items()))
        var changed = false
        var mutationError: Error?
        XCTAssertThrowsError(try snapshot.store.withOriginalWorkspace(id: snapshot.application.id, selections: self.selections(),
            context: PreflightFixture.context(), cancellation: GGSigningCancellation(), progress: { value in
                if value >= 0.95, !changed {
                    changed = true
                    do {
                        let archive = try self.privateArchive(snapshot.store)
                        var bytes = try Data(contentsOf: archive)
                        let central = Int(bytes.u32(bytes.count - 22 + 16))
                        bytes[central + 38] ^= 1 // Permissions only; same payloads/CRC/size.
                        try bytes.write(to: archive)
                    } catch { mutationError = error }
                }
            }) { _ in XCTFail("Final hash mismatch reached action") }) { XCTAssertEqual($0 as? GGSigningError, .corruptLibrary) }
        XCTAssertTrue(changed)
        XCTAssertNil(mutationError)
        try self.assertUnchanged(snapshot)
        try self.assertEmptyStaging(snapshot.store)
    }

    func testExistingAndDanglingAncestorSymlinksNeverWriteOutsideContents() throws {
        for dangling in [false, true] {
            let snapshot = try self.importIPA(SigningFixture.zip(self.items(extra: [(PreflightFixture.root + "/Resources/new", Data([7]))])))
            let outside = self.scratch.appendingPathComponent("Outside-" + UUID().uuidString, isDirectory: true)
            if !dangling { try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: false) }
            var injected = false
            var injectionError: Error?
            XCTAssertThrowsError(try snapshot.store.withOriginalWorkspace(id: snapshot.application.id, selections: self.selections(),
                context: PreflightFixture.context(), cancellation: GGSigningCancellation(), progress: { value in
                    if value > 0.45, !injected {
                        injected = true
                        do {
                            let link = try self.privateArchive(snapshot.store).deletingLastPathComponent()
                                .appendingPathComponent("Contents/" + PreflightFixture.root + "/Resources", isDirectory: true)
                            try FileManager.default.createSymbolicLink(at: link, withDestinationURL: outside)
                        } catch { injectionError = error }
                    }
                }) { _ in XCTFail("Symlink reached action") })
            XCTAssertTrue(injected)
            XCTAssertNil(injectionError)
            XCTAssertFalse(FileManager.default.fileExists(atPath: outside.appendingPathComponent("new").path))
            if dangling { XCTAssertFalse(FileManager.default.fileExists(atPath: outside.path)) }
            else { XCTAssertTrue(try FileManager.default.contentsOfDirectory(at: outside, includingPropertiesForKeys: nil).isEmpty) }
            try self.assertUnchanged(snapshot)
            try self.assertEmptyStaging(snapshot.store)
        }
    }

    func testExclusiveFileCreationRejectsExistingAndDanglingLinksWithoutTruncation() throws {
        for dangling in [false, true] {
            let outside = self.scratch.appendingPathComponent(UUID().uuidString + ".outside")
            let bytes = Data([7, 6, 5])
            if !dangling { try bytes.write(to: outside) }
            let link = self.scratch.appendingPathComponent(UUID().uuidString + ".link")
            try FileManager.default.createSymbolicLink(at: link, withDestinationURL: outside)
            XCTAssertThrowsError(try GGSigningStorage.createFile(at: link)) { XCTAssertEqual($0 as? GGSigningError, .storage) }
            XCTAssertEqual(try FileManager.default.destinationOfSymbolicLink(atPath: link.path), outside.path)
            if dangling { XCTAssertFalse(FileManager.default.fileExists(atPath: outside.path)) }
            else { XCTAssertEqual(try Data(contentsOf: outside), bytes) }
        }
        let regular = self.scratch.appendingPathComponent(UUID().uuidString + ".existing")
        let bytes = Data([1, 2, 3])
        try bytes.write(to: regular)
        XCTAssertThrowsError(try GGSigningStorage.createFile(at: regular)) { XCTAssertEqual($0 as? GGSigningError, .storage) }
        XCTAssertEqual(try Data(contentsOf: regular), bytes)
    }

    func testDanglingFinalFileSymlinkCannotBeFollowedDuringUnpack() throws {
        let path = PreflightFixture.root + "/next"
        let snapshot = try self.importIPA(SigningFixture.zip(self.items(extra: [(path, Data([8]))])))
        let outside = self.scratch.appendingPathComponent(UUID().uuidString + ".outside")
        var injected = false
        var injectionError: Error?
        XCTAssertThrowsError(try snapshot.store.withOriginalWorkspace(id: snapshot.application.id, selections: self.selections(),
            context: PreflightFixture.context(), cancellation: GGSigningCancellation(), progress: { value in
                if value > 0.45, !injected {
                    injected = true
                    do {
                        let link = try self.privateArchive(snapshot.store).deletingLastPathComponent().appendingPathComponent("Contents/" + path)
                        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: outside)
                    } catch { injectionError = error }
                }
            }) { _ in XCTFail("Dangling file reached action") }) { XCTAssertEqual($0 as? GGSigningError, .storage) }
        XCTAssertTrue(injected)
        XCTAssertNil(injectionError)
        XCTAssertFalse(FileManager.default.fileExists(atPath: outside.path))
        try self.assertUnchanged(snapshot)
        try self.assertEmptyStaging(snapshot.store)
    }

    func testCleanupFailureDoesNotReturnSuccessOrReviveLeaseAndStartupRecovers() throws {
        for failAction in [false, true] {
            let snapshot = try self.importIPA(SigningFixture.zip(self.items()))
            var cleanupCalls = 0
            let failing = GGSigningStorage(root: snapshot.store.root, limits: snapshot.store.limits, removeStagingItem: { _ in
                cleanupCalls += 1
                throw Failure.cleanup
            })
            var lease: GGSigningOriginalWorkspace?
            XCTAssertThrowsError(try failing.withOriginalWorkspace(id: snapshot.application.id, selections: self.selections(),
                context: PreflightFixture.context(), cancellation: GGSigningCancellation()) { workspace in
                lease = workspace
                if failAction { throw Failure.callback }
                return workspace.files.count
            }) { error in
                if failAction { XCTAssertTrue(error is Failure) }
                else { XCTAssertEqual(error as? GGSigningError, .storage) }
            }
            XCTAssertEqual(cleanupCalls, 1)
            try self.assertExpired(XCTUnwrap(lease))
            let abandoned = try FileManager.default.contentsOfDirectory(at: snapshot.store.root.appendingPathComponent("Staging"), includingPropertiesForKeys: nil)
            XCTAssertEqual(abandoned.count, 1)
            XCTAssertNotNil(UUID(uuidString: try XCTUnwrap(abandoned.first).lastPathComponent))
            try self.assertUnchanged(snapshot)
            try snapshot.store.prepare()
            try self.assertEmptyStaging(snapshot.store)
            try self.assertUnchanged(snapshot)
        }
    }

    private func items(binary: Data = SigningFixture.macho(), extra: [(String, Data)] = []) throws -> [(String, Data)] {
        return [(PreflightFixture.root + "/Info.plist", try SigningFixture.info("test.a", executable: "A")),
            (PreflightFixture.root + "/A", binary)] + extra
    }

    private func selections() throws -> [GGSigningBundleProfileSelection] { return [try PreflightFixture.selection()] }

    private func importIPA(_ bytes: Data) throws -> Snapshot {
        var limits = GGSigningArchiveLimits()
        limits.entryBytes = 1_024 * 1_024
        limits.reserveBytes = 0
        let store = GGSigningStorage(root: self.scratch.appendingPathComponent("Library-" + UUID().uuidString), limits: limits)
        try store.prepare()
        let source = self.scratch.appendingPathComponent(UUID().uuidString + ".ipa")
        try bytes.write(to: source)
        let pending = try store.analyze(source: source, cancellation: GGSigningCancellation(), progress: { _ in })
        try store.commit(pending, cancellation: GGSigningCancellation())
        let metadata = try Data(contentsOf: store.root.appendingPathComponent("Applications/" + pending.application.id.uuidString + "/metadata.json"))
        return Snapshot(store: store, application: pending.application, bytes: bytes, metadata: metadata)
    }

    private func compressed(_ items: [(String, Data)]) throws -> Data {
        let url = self.scratch.appendingPathComponent(UUID().uuidString + ".ipa")
        do {
            let archive = try Archive(url: url, accessMode: .create)
            for (path, bytes) in items {
                try archive.addEntry(with: path, type: .file, uncompressedSize: Int64(bytes.count), compressionMethod: .deflate) { position, size in
                    return bytes.subdata(in: Int(position)..<min(bytes.count, Int(position) + size))
                }
            }
        }
        return try Data(contentsOf: url)
    }

    private func privateArchive(_ store: GGSigningStorage) throws -> URL {
        let directories = try FileManager.default.contentsOfDirectory(at: store.root.appendingPathComponent("Staging"), includingPropertiesForKeys: nil)
        XCTAssertEqual(directories.count, 1)
        return try XCTUnwrap(directories.first).appendingPathComponent("original.ipa")
    }

    private func savedURL(_ snapshot: Snapshot, _ name: String) -> URL {
        return snapshot.store.root.appendingPathComponent("Applications/" + snapshot.application.id.uuidString + "/" + name)
    }

    private func assertPermissions(_ url: URL, _ expected: Int, file: StaticString = #filePath, line: UInt = #line) throws {
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        XCTAssertEqual((attributes[.posixPermissions] as? NSNumber)?.intValue, expected, file: file, line: line)
    }

    private func assertExpired(_ workspace: GGSigningOriginalWorkspace, file: StaticString = #filePath, line: UInt = #line) throws {
        for action in [workspace.contentsURL, workspace.applicationURL, { try workspace.fileURL(path: PreflightFixture.root + "/A") }] {
            XCTAssertThrowsError(try action(), file: file, line: line) { XCTAssertEqual($0 as? GGSigningWorkspaceError, .expired, file: file, line: line) }
        }
    }

    private func assertUnchanged(_ snapshot: Snapshot, file: StaticString = #filePath, line: UInt = #line) throws {
        XCTAssertEqual(try snapshot.store.load(), [snapshot.application], file: file, line: line)
        XCTAssertEqual(try Data(contentsOf: self.savedURL(snapshot, "original.ipa")), snapshot.bytes, file: file, line: line)
        XCTAssertEqual(try Data(contentsOf: self.savedURL(snapshot, "metadata.json")), snapshot.metadata, file: file, line: line)
        XCTAssertNotEqual(snapshot.application.signature, .verified, file: file, line: line)
        XCTAssertEqual(snapshot.application.installation, .unknown, file: file, line: line)
        XCTAssertNil(snapshot.application.lastSignedAt, file: file, line: line)
    }

    private func assertEmptyStaging(_ store: GGSigningStorage, file: StaticString = #filePath, line: UInt = #line) throws {
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(at: store.root.appendingPathComponent("Staging"), includingPropertiesForKeys: nil).isEmpty,
            file: file, line: line)
    }
}

import Combine
import Foundation
import Security
import SwiftUI
import UIKit
import UniformTypeIdentifiers
import XCTest
@testable import GGSigningManager

@available(iOS 16.3, *)
final class GGSigningMaterialsViewModelTests: XCTestCase {
    @MainActor
    func testFilesCancellationWithoutDelegateCallbackPublishesAndDoesNotReadMaterials() async throws {
        let fixture = try self.fixture()
        defer { fixture.cleanup() }
        fixture.model.load()
        await self.drain(fixture.worker)
        var publications = 0
        let observer = fixture.model.objectWillChange.sink { publications += 1 }
        let selection = try XCTUnwrap(fixture.model.beginFileSelection())
        let presentation = GGSigningImportPresentation(selection: selection, contentTypes: [.data]) { outcome in
            XCTAssertEqual(outcome, .cancelled)
            fixture.model.cancelFileSelection(selection)
        }
        var presented: GGSigningImportPresentation? = presentation
        var dismissing: GGSigningImportPresentation?
        let source = Binding(get: { presented }, set: { presented = $0 })
        let retained = Binding(get: { dismissing }, set: { dismissing = $0 })
        let binding = GGSigningImportPresenter.presentationBinding(presentation: source, dismissing: retained)
        XCTAssertFalse(fixture.model.canChooseFile)
        binding.wrappedValue = nil
        presentation.receive(.selected(fixture.certificate))
        XCTAssertFalse(fixture.model.canChooseFile)
        XCTAssertFalse(fixture.model.isPresentingReview)
        XCTAssertEqual(publications, 1)
        GGSigningImportPresenter.finishDismissal(dismissing: retained)
        XCTAssertTrue(fixture.model.canChooseFile)
        XCTAssertEqual(publications, 2)
        GGSigningImportPresenter.finishDismissal(dismissing: retained)
        fixture.model.reviewProfile(fixture.root.appendingPathComponent("missing.mobileprovision"), selection: selection)
        await self.drain(fixture.worker)
        XCTAssertNil(fixture.model.passwordRequest)
        XCTAssertNil(fixture.model.pendingProfile)
        XCTAssertNil(fixture.model.errorMessage)
        XCTAssertEqual(fixture.pkcs12.calls, 0)
        XCTAssertTrue(fixture.client.adds.isEmpty)
        XCTAssertTrue(fixture.client.deletes.isEmpty)
        withExtendedLifetime(observer) {}
    }

    @MainActor
    func testOldAndRepeatedFilesCallbacksCannotSelectOrReadMaterialsAfterReentry() async throws {
        let fixture = try self.fixture()
        defer { fixture.cleanup() }
        fixture.model.load()
        await self.drain(fixture.worker)
        let old = try XCTUnwrap(fixture.model.beginFileSelection())
        XCTAssertFalse(fixture.model.canChooseFile)
        XCTAssertNil(fixture.model.beginFileSelection())
        let copies = fixture.client.copies.count
        fixture.model.load()
        await self.drain(fixture.worker)
        XCTAssertEqual(fixture.client.copies.count, copies)
        fixture.model.close()
        fixture.model.load()
        await self.drain(fixture.worker)
        let current = try XCTUnwrap(fixture.model.beginFileSelection())
        let missing = fixture.root.appendingPathComponent("missing.mobileprovision")
        let error = NSError(domain: "private-provider-path", code: 1)
        fixture.model.chooseCertificate(fixture.certificate, selection: old)
        fixture.model.reviewProfile(missing, selection: old)
        fixture.model.filePickerFailed(error, selection: old)
        await self.drain(fixture.worker)
        XCTAssertNil(fixture.model.passwordRequest)
        XCTAssertNil(fixture.model.pendingProfile)
        XCTAssertNil(fixture.model.errorMessage)
        XCTAssertFalse(fixture.model.isBusy)
        XCTAssertFalse(fixture.model.canChooseFile)
        XCTAssertEqual(fixture.pkcs12.calls, 0)
        fixture.model.chooseCertificate(fixture.certificate, selection: current)
        fixture.model.reviewProfile(missing, selection: current)
        fixture.model.filePickerFailed(error, selection: current)
        await self.drain(fixture.worker)
        XCTAssertEqual(fixture.model.passwordRequest, fixture.certificate)
        XCTAssertTrue(fixture.model.isPresentingReview)
        XCTAssertNil(fixture.model.errorMessage)
        XCTAssertEqual(fixture.pkcs12.calls, 0) // Password confirmation still precedes reading/import.
        fixture.model.discardReview()
        let cancelled = try XCTUnwrap(fixture.model.beginFileSelection())
        fixture.model.filePickerFailed(NSError(domain: NSCocoaErrorDomain, code: CocoaError.userCancelled.rawValue), selection: cancelled)
        fixture.model.reviewProfile(missing, selection: cancelled)
        await self.drain(fixture.worker)
        XCTAssertTrue(fixture.model.canChooseFile)
        XCTAssertFalse(fixture.model.isBusy)
        XCTAssertNil(fixture.model.pendingProfile)
        XCTAssertNil(fixture.model.errorMessage)
        XCTAssertTrue(fixture.client.adds.isEmpty)
        XCTAssertTrue(fixture.client.deletes.isEmpty)
    }

    @MainActor
    func testReviewUsesOnePresentationAndWritesOnlyAfterExplicitImport() async throws {
        let fixture = try self.fixture()
        defer { fixture.cleanup() }
        let model = fixture.model
        model.load()
        await self.drain(fixture.worker)
        XCTAssertTrue(model.ready)
        XCTAssertTrue(model.canChooseFile)
        XCTAssertEqual(fixture.events.changes, [.snapshot([])])
        model.chooseCertificate(fixture.certificate)
        XCTAssertTrue(model.isPresentingReview)
        XCTAssertNotNil(model.passwordRequest)
        model.reviewCertificate(password: GGSigningSyntheticMaterials.password)
        XCTAssertTrue(model.isPresentingReview)
        XCTAssertNil(model.passwordRequest)
        XCTAssertEqual(model.operation, .reviewingCertificate)
        await self.drain(fixture.worker)
        XCTAssertTrue(model.isPresentingReview)
        XCTAssertNotNil(model.pendingIdentity)
        XCTAssertTrue(fixture.client.records.isEmpty)
        XCTAssertTrue(fixture.client.adds.isEmpty)
        XCTAssertEqual(fixture.events.changes, [.snapshot([])]) // Review is not a committed material.
        model.importCertificate()
        model.importCertificate()
        model.discardReview() // Approved atomic mutation is not silently cancelled.
        XCTAssertTrue(model.isMutating)
        await self.drain(fixture.worker)
        XCTAssertEqual(fixture.client.adds.count, 1)
        XCTAssertEqual(model.certificates.count, 1)
        XCTAssertNil(model.pendingIdentity)
        XCTAssertFalse(model.isPresentingReview)
        XCTAssertTrue(model.canChooseFile)
        let certificate = try XCTUnwrap(model.certificates.first)
        XCTAssertEqual(fixture.events.changes, [.snapshot([]), .upsert(certificate.expirySource), .snapshot([certificate.expirySource])])
    }

    @MainActor
    func testDiscardReleasesReviewAndBadPasswordCanRetryInSameSheetWithoutWriting() async throws {
        let fixture = try self.fixture()
        defer { fixture.cleanup() }
        fixture.model.load()
        await self.drain(fixture.worker)
        fixture.model.chooseCertificate(fixture.certificate)
        fixture.model.reviewCertificate(password: GGSigningSyntheticMaterials.password)
        await self.drain(fixture.worker)
        XCTAssertNotNil(fixture.model.pendingIdentity)
        fixture.model.discardReview()
        XCTAssertNil(fixture.model.pendingIdentity)
        XCTAssertFalse(fixture.model.isPresentingReview)
        XCTAssertTrue(fixture.model.canChooseFile)
        fixture.model.chooseCertificate(fixture.certificate)
        fixture.model.reviewCertificate(password: "wrong-public-password")
        await self.drain(fixture.worker)
        XCTAssertNil(fixture.model.pendingIdentity)
        XCTAssertEqual(fixture.model.passwordRequest, fixture.certificate)
        XCTAssertTrue(fixture.model.isPresentingReview)
        XCTAssertNotNil(fixture.model.errorMessage)
        XCTAssertFalse(fixture.model.canChooseFile)
        XCTAssertTrue(fixture.client.adds.isEmpty)
        XCTAssertTrue(fixture.client.records.isEmpty)
        XCTAssertEqual(try Data(contentsOf: fixture.certificate), GGSigningSyntheticMaterials.rsa)
        fixture.model.reviewCertificate(password: GGSigningSyntheticMaterials.password)
        await self.drain(fixture.worker)
        XCTAssertTrue(fixture.model.isPresentingReview)
        XCTAssertNotNil(fixture.model.pendingIdentity)
        XCTAssertNil(fixture.model.passwordRequest)
        XCTAssertNil(fixture.model.errorMessage)
        XCTAssertTrue(fixture.client.adds.isEmpty)
        fixture.model.discardReview()
    }

    @MainActor
    func testCancellationBeforeWorkerStartsNeverCallsSecurityImporter() async throws {
        let fixture = try self.fixture()
        defer { fixture.cleanup() }
        fixture.model.load()
        await self.drain(fixture.worker)
        let release = DispatchSemaphore(value: 0)
        fixture.worker.async { XCTAssertEqual(release.wait(timeout: .now() + 10), .success) }
        fixture.model.chooseCertificate(fixture.certificate)
        fixture.model.reviewCertificate(password: GGSigningSyntheticMaterials.password)
        fixture.model.discardReview()
        XCTAssertFalse(fixture.model.isPresentingReview)
        release.signal()
        await self.drain(fixture.worker)
        XCTAssertEqual(fixture.pkcs12.calls, 0)
        XCTAssertNil(fixture.model.pendingIdentity)
        XCTAssertNil(fixture.model.errorMessage)
        XCTAssertTrue(fixture.client.records.isEmpty)
    }

    @MainActor
    func testCloseDuringUninterruptibleImportRejectsLateResultAndReloadsAfterDrain() async throws {
        let fixture = try self.fixture()
        defer { fixture.cleanup() }
        fixture.model.load()
        await self.drain(fixture.worker)
        let entered = self.expectation(description: "Security review entered")
        let release = DispatchSemaphore(value: 0)
        fixture.pkcs12.beforeImport = {
            entered.fulfill()
            XCTAssertEqual(release.wait(timeout: .now() + 10), .success)
        }
        fixture.model.chooseCertificate(fixture.certificate)
        fixture.model.reviewCertificate(password: GGSigningSyntheticMaterials.password)
        await self.fulfillment(of: [entered], timeout: 10)
        fixture.model.close()
        XCTAssertFalse(fixture.model.isPresentingReview)
        XCTAssertNil(fixture.model.pendingIdentity)
        fixture.model.load() // Foreground while the old operation is still busy.
        release.signal()
        await self.drain(fixture.worker)
        await self.drain(fixture.worker)
        XCTAssertTrue(fixture.model.ready)
        XCTAssertFalse(fixture.model.isBusy)
        XCTAssertFalse(fixture.model.isPresentingReview)
        XCTAssertNil(fixture.model.pendingIdentity)
        XCTAssertNil(fixture.model.errorMessage)
        XCTAssertTrue(fixture.client.adds.isEmpty)
    }

    @MainActor
    func testApprovedImportSurvivesCloseButHiddenSheetDoesNotReappear() async throws {
        let fixture = try self.fixture()
        defer { fixture.cleanup() }
        fixture.model.load()
        await self.drain(fixture.worker)
        fixture.model.chooseCertificate(fixture.certificate)
        fixture.model.reviewCertificate(password: GGSigningSyntheticMaterials.password)
        await self.drain(fixture.worker)
        let imported = try XCTUnwrap(fixture.model.pendingIdentity?.info.expirySource)
        let entered = self.expectation(description: "approved atomic add entered")
        let release = DispatchSemaphore(value: 0)
        fixture.client.beforeAdd = {
            entered.fulfill()
            XCTAssertEqual(release.wait(timeout: .now() + 10), .success)
        }
        fixture.model.importCertificate()
        await self.fulfillment(of: [entered], timeout: 10)
        fixture.model.close()
        XCTAssertNil(fixture.model.pendingIdentity)
        XCTAssertEqual(fixture.events.changes, [.snapshot([])]) // Close never publishes an empty store.
        fixture.model.load()
        release.signal()
        await self.drain(fixture.worker)
        await self.drain(fixture.worker)
        XCTAssertEqual(fixture.client.adds.count, 1)
        XCTAssertEqual(fixture.model.certificates.count, 1)
        XCTAssertTrue(fixture.model.ready)
        XCTAssertFalse(fixture.model.isPresentingReview)
        XCTAssertNil(fixture.model.pendingIdentity)
        XCTAssertEqual(fixture.events.changes, [.snapshot([]), .upsert(imported), .snapshot([imported])])
    }

    @MainActor
    func testCommitFollowedByRefreshFailureIsReportedAsSavedNotFailedSigning() async throws {
        let fixture = try self.fixture()
        defer { fixture.cleanup() }
        fixture.model.load()
        await self.drain(fixture.worker)
        fixture.model.chooseCertificate(fixture.certificate)
        fixture.model.reviewCertificate(password: GGSigningSyntheticMaterials.password)
        await self.drain(fixture.worker)
        let imported = try XCTUnwrap(fixture.model.pendingIdentity?.info.expirySource)
        fixture.client.beforeAdd = { fixture.client.copyStatus = errSecInteractionNotAllowed }
        fixture.model.importCertificate()
        await self.drain(fixture.worker)
        XCTAssertEqual(fixture.client.records.count, 1)
        XCTAssertEqual(fixture.client.adds.count, 1)
        XCTAssertEqual(fixture.model.certificates.count, 1)
        XCTAssertNil(fixture.model.pendingIdentity)
        XCTAssertFalse(fixture.model.isPresentingReview)
        XCTAssertFalse(fixture.model.ready)
        XCTAssertNotNil(fixture.model.errorMessage)
        XCTAssertFalse(fixture.model.canChooseFile)
        XCTAssertEqual(fixture.events.changes, [.snapshot([]), .upsert(imported)])
        fixture.client.copyStatus = nil
        fixture.model.load()
        await self.drain(fixture.worker)
        XCTAssertTrue(fixture.model.ready)
        XCTAssertEqual(fixture.model.certificates.count, 1)
        XCTAssertNil(fixture.model.errorMessage)
        XCTAssertEqual(fixture.client.adds.count, 1)
        XCTAssertTrue(fixture.client.deletes.isEmpty)
    }

    @MainActor
    func testCommittedCertificateRemovalAndFailedRefreshKeepOnlyKnownSurvivors() async throws {
        let fixture = try self.fixture()
        defer { fixture.cleanup() }
        let first = try GGSigningIdentity.prepare(pkcs12: GGSigningSyntheticMaterials.rsa, password: GGSigningSyntheticMaterials.password)
        let second = try GGSigningIdentity.prepare(pkcs12: GGSigningSyntheticMaterials.ec256, password: GGSigningSyntheticMaterials.password)
        let keychain = GGSigningKeychain(client: fixture.client)
        try keychain.insert(first)
        try keychain.insert(second)
        let profile = try self.seedProfile(fixture, identity: first, name: "kept profile")
        fixture.model.load()
        await self.drain(fixture.worker)
        let previousEvents = fixture.events.changes
        fixture.client.beforeDelete = { fixture.client.copyStatus = errSecInteractionNotAllowed }
        fixture.model.removeCertificate(id: first.info.id)
        fixture.model.removeCertificate(id: first.info.id)
        await self.drain(fixture.worker)
        XCTAssertNil(fixture.client.records[first.info.id])
        XCTAssertNotNil(fixture.client.records[second.info.id])
        XCTAssertEqual(fixture.client.deletes.count, 1)
        XCTAssertEqual(fixture.model.certificates, [second.info])
        XCTAssertEqual(fixture.model.profiles, [profile.row])
        XCTAssertFalse(fixture.model.ready)
        XCTAssertNotNil(fixture.model.errorMessage)
        XCTAssertEqual(fixture.events.changes, previousEvents + [.remove(.certificate, first.info.id)])
        fixture.model.removeCertificate(id: second.info.id)
        fixture.model.removeProfile(id: profile.row.id)
        await self.drain(fixture.worker)
        XCTAssertEqual(fixture.client.deletes.count, 1)
        XCTAssertEqual(try Data(contentsOf: profile.storedURL), profile.bytes)
        fixture.client.copyStatus = nil
        fixture.client.beforeDelete = nil
        fixture.model.load()
        await self.drain(fixture.worker)
        fixture.model.removeCertificate(id: first.info.id) // A stale confirmation is not another delete.
        await self.drain(fixture.worker)
        XCTAssertEqual(fixture.client.deletes.count, 1)
        XCTAssertEqual(fixture.model.certificates, [second.info])
        XCTAssertEqual(fixture.model.profiles, [profile.row])
        XCTAssertTrue(fixture.model.canChooseFile)
        XCTAssertNil(fixture.model.errorMessage)
        XCTAssertEqual(try Data(contentsOf: fixture.certificate), GGSigningSyntheticMaterials.rsa)
    }

    @MainActor
    func testCommittedProfileRemovalAndFailedRefreshPreserveCertificateAndOtherProfile() async throws {
        let fixture = try self.fixture()
        defer { fixture.cleanup() }
        let identity = try GGSigningIdentity.prepare(pkcs12: GGSigningSyntheticMaterials.rsa, password: GGSigningSyntheticMaterials.password)
        try GGSigningKeychain(client: fixture.client).insert(identity)
        let first = try self.seedProfile(fixture, identity: identity, name: "removed profile")
        let second = try self.seedProfile(fixture, identity: identity, name: "kept profile")
        fixture.model.load()
        await self.drain(fixture.worker)
        let previousEvents = fixture.events.changes
        fixture.client.copyStatus = errSecInteractionNotAllowed
        fixture.model.removeProfile(id: first.row.id)
        fixture.model.removeProfile(id: first.row.id)
        await self.drain(fixture.worker)
        XCTAssertFalse(FileManager.default.fileExists(atPath: first.storedURL.path))
        XCTAssertEqual(fixture.model.profiles, [second.row])
        XCTAssertEqual(fixture.model.certificates, [identity.info])
        XCTAssertTrue(fixture.client.deletes.isEmpty)
        XCTAssertFalse(fixture.model.ready)
        XCTAssertNotNil(fixture.model.errorMessage)
        XCTAssertEqual(fixture.events.changes, previousEvents + [.remove(.profile, first.row.id)])
        fixture.model.removeProfile(id: second.row.id)
        await self.drain(fixture.worker)
        XCTAssertEqual(try Data(contentsOf: second.storedURL), second.bytes)
        fixture.client.copyStatus = nil
        fixture.model.load()
        await self.drain(fixture.worker)
        fixture.model.removeProfile(id: first.row.id)
        await self.drain(fixture.worker)
        XCTAssertEqual(fixture.model.profiles, [second.row])
        XCTAssertTrue(fixture.model.canChooseFile)
        XCTAssertNil(fixture.model.errorMessage)
        XCTAssertEqual(try Data(contentsOf: first.sourceURL), first.bytes)
        XCTAssertEqual(try Data(contentsOf: second.sourceURL), second.bytes)
    }

    @MainActor
    func testFailedCertificateRemovalLeavesRowAndAllowsOnlyExplicitRetry() async throws {
        let fixture = try self.fixture()
        defer { fixture.cleanup() }
        let identity = try GGSigningIdentity.prepare(pkcs12: GGSigningSyntheticMaterials.rsa, password: GGSigningSyntheticMaterials.password)
        try GGSigningKeychain(client: fixture.client).insert(identity)
        fixture.model.load()
        await self.drain(fixture.worker)
        let previousEvents = fixture.events.changes
        fixture.client.deleteStatus = errSecInteractionNotAllowed
        fixture.model.removeCertificate(id: identity.info.id)
        await self.drain(fixture.worker)
        XCTAssertEqual(fixture.model.certificates, [identity.info])
        XCTAssertEqual(fixture.client.records.count, 1)
        XCTAssertEqual(fixture.client.deletes.count, 1)
        XCTAssertNotNil(fixture.model.errorMessage)
        XCTAssertEqual(fixture.events.changes, previousEvents) // A failed mutation emits no success/removal.
        fixture.client.deleteStatus = nil
        fixture.model.load() // Refresh must not retry a destructive action.
        await self.drain(fixture.worker)
        XCTAssertEqual(fixture.client.deletes.count, 1)
        fixture.model.removeCertificate(id: identity.info.id)
        await self.drain(fixture.worker)
        XCTAssertEqual(fixture.client.deletes.count, 2)
        XCTAssertTrue(fixture.client.records.isEmpty)
        XCTAssertTrue(fixture.model.certificates.isEmpty)
        XCTAssertNil(fixture.model.errorMessage)
    }

    @MainActor
    func testFailedProfileRemovalKeepsKnownRowAndRefreshDoesNotRetryDeletion() async throws {
        let fixture = try self.fixture()
        defer { fixture.cleanup() }
        let identity = try GGSigningIdentity.prepare(pkcs12: GGSigningSyntheticMaterials.rsa, password: GGSigningSyntheticMaterials.password)
        try GGSigningKeychain(client: fixture.client).insert(identity)
        let first = try self.seedProfile(fixture, identity: identity, name: "temporarily unavailable profile")
        let second = try self.seedProfile(fixture, identity: identity, name: "unaffected profile")
        fixture.model.load()
        await self.drain(fixture.worker)
        let previous = fixture.model.profiles
        let previousEvents = fixture.events.changes
        // Simulate an unavailable source without changing permissions, user storage or
        // the store's implementation. Restore these test-owned bytes before refreshing.
        let originalDirectory = first.storedURL.deletingLastPathComponent()
        let parked = fixture.root.appendingPathComponent("parked-profile", isDirectory: true)
        try FileManager.default.moveItem(at: originalDirectory, to: parked)
        fixture.model.removeProfile(id: first.row.id)
        await self.drain(fixture.worker)
        XCTAssertEqual(fixture.model.profiles, previous)
        XCTAssertEqual(fixture.model.certificates, [identity.info])
        XCTAssertNotNil(fixture.model.errorMessage)
        XCTAssertEqual(fixture.events.changes, previousEvents)
        XCTAssertEqual(try Data(contentsOf: parked.appendingPathComponent("profile.mobileprovision")), first.bytes)
        XCTAssertEqual(try Data(contentsOf: second.storedURL), second.bytes)
        try FileManager.default.moveItem(at: parked, to: originalDirectory)
        fixture.model.load()
        await self.drain(fixture.worker)
        XCTAssertEqual(fixture.model.profiles, previous)
        XCTAssertEqual(try Data(contentsOf: first.storedURL), first.bytes) // Load did not repeat remove.
        XCTAssertTrue(fixture.model.canChooseFile)
        XCTAssertNil(fixture.model.errorMessage)
        fixture.model.removeProfile(id: first.row.id) // Only this new explicit action removes it.
        await self.drain(fixture.worker)
        XCTAssertFalse(FileManager.default.fileExists(atPath: first.storedURL.path))
        XCTAssertEqual(fixture.model.profiles, [second.row])
        XCTAssertEqual(fixture.model.certificates, [identity.info])
        XCTAssertTrue(fixture.client.deletes.isEmpty)
        XCTAssertEqual(try Data(contentsOf: first.sourceURL), first.bytes)
    }

    @MainActor
    func testApprovedProfileRemovalSurvivesCloseAndDoesNotTouchOtherProfile() async throws {
        let fixture = try self.fixture()
        defer { fixture.cleanup() }
        let identity = try GGSigningIdentity.prepare(pkcs12: GGSigningSyntheticMaterials.rsa, password: GGSigningSyntheticMaterials.password)
        try GGSigningKeychain(client: fixture.client).insert(identity)
        let first = try self.seedProfile(fixture, identity: identity, name: "removed profile")
        let second = try self.seedProfile(fixture, identity: identity, name: "kept profile")
        fixture.model.load()
        await self.drain(fixture.worker)
        let release = DispatchSemaphore(value: 0)
        fixture.worker.async { XCTAssertEqual(release.wait(timeout: .now() + 10), .success) }
        fixture.model.removeProfile(id: first.row.id)
        fixture.model.close()
        fixture.model.load()
        fixture.model.load()
        release.signal()
        await self.drain(fixture.worker)
        XCTAssertFalse(FileManager.default.fileExists(atPath: first.storedURL.path))
        XCTAssertEqual(fixture.model.profiles, [second.row])
        XCTAssertEqual(try Data(contentsOf: second.storedURL), second.bytes)
        XCTAssertEqual(fixture.model.certificates, [identity.info])
        XCTAssertTrue(fixture.client.deletes.isEmpty)
        XCTAssertTrue(fixture.model.canChooseFile)
        XCTAssertNil(fixture.model.errorMessage)
        XCTAssertEqual(try Data(contentsOf: first.sourceURL), first.bytes)
    }

    @MainActor
    func testProfileReviewCancellationAndExplicitCommitStoreOnlyOriginalCMS() async throws {
        let fixture = try self.fixture()
        defer { fixture.cleanup() }
        let identity = try GGSigningIdentity.prepare(pkcs12: GGSigningSyntheticMaterials.rsa, password: GGSigningSyntheticMaterials.password)
        try GGSigningKeychain(client: fixture.client).insert(identity)
        let data = try SigningMaterialProfileFixture.data(certificates: identity.chain)
        let url = fixture.root.appendingPathComponent("source.mobileprovision")
        try data.write(to: url)
        fixture.model.load()
        await self.drain(fixture.worker)
        let previousEvents = fixture.events.changes
        fixture.model.reviewProfile(url)
        await self.drain(fixture.worker)
        XCTAssertNotNil(fixture.model.pendingProfile)
        XCTAssertTrue(fixture.model.profiles.isEmpty)
        XCTAssertEqual(fixture.events.changes, previousEvents)
        fixture.model.discardReview()
        XCTAssertNil(fixture.model.pendingProfile)
        fixture.model.reviewProfile(url)
        await self.drain(fixture.worker)
        let imported = try XCTUnwrap(fixture.model.pendingProfile?.profile.expirySource)
        XCTAssertEqual(fixture.events.changes, previousEvents)
        fixture.model.importProfile()
        fixture.model.importProfile()
        await self.drain(fixture.worker)
        let profile = try XCTUnwrap(fixture.model.profiles.first)
        XCTAssertFalse(profile.metadata.cmsVerified)
        XCTAssertEqual(fixture.model.profiles.count, 1)
        XCTAssertNil(fixture.model.pendingProfile)
        XCTAssertFalse(fixture.model.isPresentingReview)
        XCTAssertEqual(try Data(contentsOf: url), data)
        XCTAssertEqual(fixture.events.changes, previousEvents + [.upsert(imported), .snapshot([identity.info.expirySource, imported])])
        fixture.model.removeCertificate(id: identity.info.id)
        await self.drain(fixture.worker)
        XCTAssertTrue(fixture.model.certificates.isEmpty)
        XCTAssertEqual(fixture.model.profiles, [profile]) // Removing a key does not delete/rewrite its profile.
        fixture.model.removeProfile(id: profile.id)
        await self.drain(fixture.worker)
        XCTAssertTrue(fixture.model.profiles.isEmpty)
        XCTAssertEqual(try Data(contentsOf: url), data)
    }

    @MainActor
    func testProfileCommitRechecksCertificateRemovedSinceReview() async throws {
        let fixture = try self.fixture()
        defer { fixture.cleanup() }
        let identity = try GGSigningIdentity.prepare(pkcs12: GGSigningSyntheticMaterials.rsa, password: GGSigningSyntheticMaterials.password)
        let keychain = GGSigningKeychain(client: fixture.client)
        try keychain.insert(identity)
        let url = fixture.root.appendingPathComponent("source.mobileprovision")
        try SigningMaterialProfileFixture.data(certificates: identity.chain).write(to: url)
        fixture.model.load()
        await self.drain(fixture.worker)
        fixture.model.reviewProfile(url)
        await self.drain(fixture.worker)
        XCTAssertNotNil(fixture.model.pendingProfile)
        let previousEvents = fixture.events.changes
        try keychain.remove(id: identity.info.id)
        fixture.model.importProfile()
        await self.drain(fixture.worker)
        XCTAssertNotNil(fixture.model.errorMessage)
        XCTAssertNotNil(fixture.model.pendingProfile)
        XCTAssertTrue(fixture.model.profiles.isEmpty)
        let profiles = fixture.root.appendingPathComponent("library/Profiles")
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: profiles.path).isEmpty)
        XCTAssertEqual(fixture.events.changes, previousEvents)
    }

    @MainActor
    func testLockedLoadAndReentryDoNotEraseCertificatesOrProfiles() async throws {
        let fixture = try self.fixture()
        defer { fixture.cleanup() }
        let identity = try GGSigningIdentity.prepare(pkcs12: GGSigningSyntheticMaterials.rsa, password: GGSigningSyntheticMaterials.password)
        try GGSigningKeychain(client: fixture.client).insert(identity)
        fixture.client.copyStatus = errSecInteractionNotAllowed
        fixture.model.load()
        await self.drain(fixture.worker)
        XCTAssertFalse(fixture.model.ready)
        XCTAssertNotNil(fixture.model.errorMessage)
        XCTAssertEqual(fixture.client.records.count, 1)
        XCTAssertTrue(fixture.client.deletes.isEmpty)
        fixture.client.copyStatus = nil
        fixture.model.load()
        await self.drain(fixture.worker)
        XCTAssertTrue(fixture.model.ready)
        XCTAssertEqual(fixture.model.certificates, [identity.info])
        XCTAssertNil(fixture.model.errorMessage)
    }

    @MainActor
    func testPickerCancellationIsSilentAndOtherErrorsDoNotExposeFilePaths() throws {
        let fixture = try self.fixture()
        defer { fixture.cleanup() }
        fixture.model.filePickerFailed(NSError(domain: NSCocoaErrorDomain, code: CocoaError.userCancelled.rawValue))
        XCTAssertNil(fixture.model.errorMessage)
        fixture.model.filePickerFailed(NSError(domain: NSCocoaErrorDomain, code: CocoaError.fileReadNoPermission.rawValue,
                                             userInfo: [NSLocalizedDescriptionKey: "private-user-path"] ))
        XCTAssertNotNil(fixture.model.errorMessage)
        XCTAssertFalse(fixture.model.errorMessage?.contains("private-user-path") ?? true)
    }

    @MainActor
    func testOverlayDisappearanceDoesNotCloseManagerOrDiscardPreparedKey() async throws {
        let fixture = try self.fixture()
        defer { fixture.cleanup() }
        fixture.model.load()
        await self.drain(fixture.worker)
        fixture.model.chooseCertificate(fixture.certificate)
        fixture.model.reviewCertificate(password: GGSigningSyntheticMaterials.password)
        await self.drain(fixture.worker)
        let identity = try XCTUnwrap(fixture.model.pendingIdentity)
        var closes = 0
        let host = SigningPresentationTestHost()
        defer { host.cleanup() }
        // Isolated hosting content: no real Telegram controller, library or Keychain.
        let controller = GGSigningManagerController(rootView: EmptyView()) {
            closes += 1
            fixture.model.close()
        }
        controller.modalPresentationStyle = .fullScreen
        await host.present(controller, from: host.root, test: self)
        let overlay = UIViewController()
        overlay.modalPresentationStyle = .fullScreen
        await host.present(overlay, from: controller, test: self)
        XCTAssertEqual(closes, 0)
        XCTAssertTrue(fixture.model.isPresentingReview)
        XCTAssertEqual(fixture.model.pendingIdentity?.info, identity.info)
        XCTAssertTrue(fixture.client.adds.isEmpty)
        await host.dismiss(overlay, test: self)
        XCTAssertEqual(closes, 0)
        XCTAssertEqual(fixture.model.pendingIdentity?.info, identity.info)
        await host.dismiss(controller, test: self)
        XCTAssertEqual(closes, 1)
        XCTAssertNil(fixture.model.pendingIdentity)
        XCTAssertFalse(fixture.model.isPresentingReview)
        XCTAssertTrue(fixture.client.adds.isEmpty)
    }

    @MainActor
    func testClosedLoadingResultDoesNotRepopulateUntilForegroundReload() async throws {
        let fixture = try self.fixture()
        defer { fixture.cleanup() }
        let release = DispatchSemaphore(value: 0)
        fixture.worker.async { XCTAssertEqual(release.wait(timeout: .now() + 10), .success) }
        fixture.model.load()
        fixture.model.close()
        release.signal()
        await self.drain(fixture.worker)
        XCTAssertFalse(fixture.model.ready)
        XCTAssertFalse(fixture.model.isBusy)
        XCTAssertTrue(fixture.model.certificates.isEmpty)
        XCTAssertNil(fixture.model.errorMessage)
        XCTAssertTrue(fixture.events.changes.isEmpty)
        fixture.model.load()
        await self.drain(fixture.worker)
        XCTAssertTrue(fixture.model.ready)
        XCTAssertTrue(fixture.model.canChooseFile)
        XCTAssertEqual(fixture.events.changes, [.snapshot([])])
    }

    @MainActor
    func testConfirmedMaterialRemovalsEmitAfterCloseEvenWhenRefreshFails() async throws {
        for removeProfile in [false, true] {
            let fixture = try self.fixture()
            defer { fixture.cleanup() }
            let identity = try GGSigningIdentity.prepare(pkcs12: GGSigningSyntheticMaterials.rsa, password: GGSigningSyntheticMaterials.password)
            try GGSigningKeychain(client: fixture.client).insert(identity)
            let profile = try self.seedProfile(fixture, identity: identity, name: "event-profile")
            fixture.model.load()
            await self.drain(fixture.worker)
            let previousEvents = fixture.events.changes
            let release = DispatchSemaphore(value: 0)
            fixture.worker.async { XCTAssertEqual(release.wait(timeout: .now() + 10), .success) }
            if removeProfile { fixture.model.removeProfile(id: profile.row.id) }
            else { fixture.model.removeCertificate(id: identity.info.id) }
            fixture.client.copyStatus = errSecInteractionNotAllowed
            fixture.model.close()
            XCTAssertEqual(fixture.events.changes, previousEvents)
            release.signal()
            await self.drain(fixture.worker)
            let removed: GGSigningMaterialExpiryChange = removeProfile ? .remove(.profile, profile.row.id) : .remove(.certificate, identity.info.id)
            XCTAssertEqual(fixture.events.changes, previousEvents + [removed])
            XCTAssertTrue(fixture.model.certificates.isEmpty)
            XCTAssertTrue(fixture.model.profiles.isEmpty)
            XCTAssertFalse(fixture.model.ready)
            XCTAssertNil(fixture.model.errorMessage)
            XCTAssertEqual(try Data(contentsOf: profile.sourceURL), profile.bytes)
            fixture.model.load() // An unavailable store is not an empty snapshot.
            await self.drain(fixture.worker)
            XCTAssertEqual(fixture.events.changes, previousEvents + [removed])
        }
    }

    @MainActor
    func testFailedConfirmedCertificateImportEmitsNoUpsertAndKeepsReviewForRetry() async throws {
        let fixture = try self.fixture()
        defer { fixture.cleanup() }
        fixture.model.load()
        await self.drain(fixture.worker)
        fixture.model.chooseCertificate(fixture.certificate)
        fixture.model.reviewCertificate(password: GGSigningSyntheticMaterials.password)
        await self.drain(fixture.worker)
        let identity = try XCTUnwrap(fixture.model.pendingIdentity)
        // An independently inserted duplicate simulates a commit-time failure.
        try GGSigningKeychain(client: fixture.client).insert(identity)
        let previousEvents = fixture.events.changes
        fixture.model.importCertificate()
        await self.drain(fixture.worker)
        XCTAssertEqual(fixture.events.changes, previousEvents)
        XCTAssertNotNil(fixture.model.pendingIdentity)
        XCTAssertNotNil(fixture.model.errorMessage)
        XCTAssertEqual(fixture.client.records.count, 1)
    }

    @MainActor
    func testApprovedRemovalSurvivesCloseAndDeferredReloadRunsAfterCommit() async throws {
        let fixture = try self.fixture()
        defer { fixture.cleanup() }
        let identity = try GGSigningIdentity.prepare(pkcs12: GGSigningSyntheticMaterials.rsa, password: GGSigningSyntheticMaterials.password)
        try GGSigningKeychain(client: fixture.client).insert(identity)
        fixture.model.load()
        await self.drain(fixture.worker)
        let release = DispatchSemaphore(value: 0)
        fixture.worker.async { XCTAssertEqual(release.wait(timeout: .now() + 10), .success) }
        fixture.model.removeCertificate(id: identity.info.id)
        fixture.model.removeCertificate(id: identity.info.id)
        XCTAssertTrue(fixture.model.isMutating)
        fixture.model.close()
        fixture.model.load()
        fixture.model.load()
        release.signal()
        await self.drain(fixture.worker)
        await self.drain(fixture.worker)
        XCTAssertEqual(fixture.client.deletes.count, 1)
        XCTAssertTrue(fixture.client.records.isEmpty)
        XCTAssertTrue(fixture.model.certificates.isEmpty)
        XCTAssertTrue(fixture.model.ready)
        XCTAssertFalse(fixture.model.isBusy)
        XCTAssertFalse(fixture.model.isPresentingReview)
        XCTAssertNil(fixture.model.errorMessage)
    }

    @MainActor
    private func drain(_ worker: DispatchQueue) async {
        // A completion may schedule one deferred reload behind the first marker.
        for _ in 0..<2 {
            let done = self.expectation(description: "serial worker and main completion drained")
            worker.async { DispatchQueue.main.async { done.fulfill() } }
            await self.fulfillment(of: [done], timeout: 10)
        }
    }

    @MainActor
    private func seedProfile(_ fixture: Fixture, identity: GGSigningPreparedIdentity, name: String) throws -> SeededProfile {
        let bytes = try SigningMaterialProfileFixture.data(certificates: identity.chain, name: name)
        let source = fixture.root.appendingPathComponent(name + ".mobileprovision")
        try bytes.write(to: source)
        let store = GGSigningProfileStore(root: fixture.root.appendingPathComponent("library"))
        try store.prepare()
        let row = try store.review(bytes, certificates: [identity.info])
        try store.insert(bytes, reviewed: row, certificates: [identity.info])
        let stored = fixture.root.appendingPathComponent("library/Profiles/" + row.id + "/profile.mobileprovision")
        return SeededProfile(row: row, bytes: bytes, sourceURL: source, storedURL: stored)
    }

    private struct SeededProfile {
        let row: GGSigningImportedProfile
        let bytes: Data
        let sourceURL: URL
        let storedURL: URL
    }

    @MainActor
    private func fixture() throws -> Fixture {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let certificate = root.appendingPathComponent("source.p12")
        try GGSigningSyntheticMaterials.rsa.write(to: certificate)
        let client = SigningMemoryKeychain()
        let pkcs12 = SigningPKCS12Spy()
        let worker = DispatchQueue(label: "public-signing-material-test-" + UUID().uuidString)
        let events = MaterialEventRecorder()
        let model = GGSigningMaterialsViewModel(root: .success(root.appendingPathComponent("library")),
                                               keychain: GGSigningKeychain(client: client), pkcs12: pkcs12,
                                               onMaterialsChanged: { events.record($0) }, worker: worker)
        return Fixture(root: root, certificate: certificate, client: client, pkcs12: pkcs12, worker: worker, model: model, events: events)
    }

    private struct Fixture {
        let root: URL
        let certificate: URL
        let client: SigningMemoryKeychain
        let pkcs12: SigningPKCS12Spy
        let worker: DispatchQueue
        let model: GGSigningMaterialsViewModel
        let events: MaterialEventRecorder
        func cleanup() { try? FileManager.default.removeItem(at: self.root) }
    }

    @MainActor
    private final class MaterialEventRecorder {
        private(set) var changes: [GGSigningMaterialExpiryChange] = []
        func record(_ change: GGSigningMaterialExpiryChange) {
            XCTAssertTrue(Thread.isMainThread)
            self.changes.append(change)
        }
    }
}

import Combine
import Foundation
import SwiftUI
import UIKit
import UniformTypeIdentifiers
import XCTest
@testable import GGSigningManager

/// Injected serial storage/reader; no real IPA, Files provider or user's library.
final class GGSigningLibraryViewModelTests: XCTestCase {
    @MainActor
    func testFilesCancellationWithoutDelegateCallbackReenablesPublishedSelectionState() async throws {
        let fixture = self.fixture()
        fixture.model.load()
        await self.drain(fixture.worker)
        var publications = 0
        let observer = fixture.model.objectWillChange.sink { publications += 1 }
        let selection = try XCTUnwrap(fixture.model.beginFileSelection())
        let presentation = GGSigningImportPresentation(selection: selection, contentTypes: [.zip]) { outcome in
            XCTAssertEqual(outcome, .cancelled)
            fixture.model.cancelFileSelection(selection)
        }
        var presented: GGSigningImportPresentation? = presentation
        var dismissing: GGSigningImportPresentation?
        let source = Binding(get: { presented }, set: { presented = $0 })
        let retained = Binding(get: { dismissing }, set: { dismissing = $0 })
        let binding = GGSigningImportPresenter.presentationBinding(presentation: source, dismissing: retained)
        XCTAssertFalse(fixture.model.canChooseFile)
        binding.wrappedValue = nil // Interactive dismissal, without documentPickerWasCancelled.
        presentation.receive(.selected(fixture.source)) // A late provider cannot undo Cancel.
        XCTAssertFalse(fixture.model.canChooseFile)
        XCTAssertNil(fixture.model.selectedIPA)
        XCTAssertEqual(publications, 1) // No model change while Files is closing.
        GGSigningImportPresenter.finishDismissal(dismissing: retained)
        XCTAssertTrue(fixture.model.canChooseFile)
        XCTAssertEqual(publications, 2) // UI gets both disabling and reenabling updates.
        GGSigningImportPresenter.finishDismissal(dismissing: retained)
        presentation.finish()
        fixture.model.chooseIPA(fixture.source, selection: selection)
        XCTAssertNil(fixture.model.selectedIPA)
        XCTAssertNil(fixture.model.errorMessage)
        XCTAssertTrue(fixture.reader.urls.isEmpty)
        withExtendedLifetime(observer) {}
    }

    @MainActor
    func testHeldFilesResultHasNoIOAndOldDismissalCannotChooseAfterReentry() async throws {
        let fixture = self.fixture()
        fixture.model.load()
        await self.drain(fixture.worker)
        let selection = try XCTUnwrap(fixture.model.beginFileSelection())
        let presentation = GGSigningImportPresentation(selection: selection, contentTypes: [.zip]) { outcome in
            if case let .selected(url) = outcome { fixture.model.chooseIPA(url, selection: selection) }
        }
        presentation.receive(.selected(fixture.source))
        fixture.model.load()
        await self.drain(fixture.worker)
        XCTAssertNil(fixture.model.selectedIPA)
        XCTAssertTrue(fixture.reader.urls.isEmpty)
        fixture.model.close()
        fixture.model.load()
        await self.drain(fixture.worker)
        let current = try XCTUnwrap(fixture.model.beginFileSelection())
        presentation.finish()
        fixture.model.cancelFileSelection(selection)
        XCTAssertNil(fixture.model.selectedIPA)
        XCTAssertFalse(fixture.model.canChooseFile)
        fixture.model.chooseIPA(fixture.source, selection: current)
        XCTAssertEqual(fixture.model.selectedIPA, fixture.source)
        XCTAssertTrue(fixture.reader.urls.isEmpty)
        fixture.model.discardPending()
    }

    @MainActor
    func testWholeOwnerDismissalUnderExportOverlayKeepsExactSourceUntilPickerEnds() async throws {
        let fixture = self.fixture(populated: true)
        fixture.model.load()
        await self.drain(fixture.worker)
        let host = SigningPresentationTestHost()
        defer { host.cleanup() }
        var closes = 0
        let owner = GGSigningManagerController(rootView: EmptyView()) {
            closes += 1
            fixture.model.close()
        }
        owner.modalPresentationStyle = .fullScreen
        await host.present(owner, from: host.root, test: self)
        fixture.model.exportOriginal(id: fixture.store.application.id)
        await self.drain(fixture.worker)
        let export = try XCTUnwrap(fixture.model.export)
        let view = GGSigningExportPicker(url: export.url) { fixture.model.finishExport(id: export.id) }
        let coordinator = view.makeCoordinator()
        let picker = view.makePicker(coordinator: coordinator)
        // A plain full-screen overlay isolates UIKit owner dismissal from the
        // Files service. The real picker is constructed only for delegate testing.
        let overlay = UIViewController()
        overlay.modalPresentationStyle = .fullScreen
        await host.present(overlay, from: owner, test: self)
        XCTAssertEqual(closes, 0)
        XCTAssertEqual(fixture.model.exportForPresentation?.id, export.id)
        await host.dismiss(host.root, test: self)
        XCTAssertEqual(closes, 1)
        XCTAssertEqual(fixture.model.export?.id, export.id)
        XCTAssertNil(fixture.model.exportForPresentation)
        XCTAssertTrue(fixture.store.discardedExports.isEmpty)
        fixture.model.load() // A new owner must wait for the old picker's cleanup.
        GGSigningExportPicker.dismantleUIViewController(picker, coordinator: coordinator)
        await self.drain(fixture.worker)
        XCTAssertEqual(fixture.store.discardedExports, [export.url])
        XCTAssertTrue(fixture.model.canChooseFile)
        coordinator.documentPickerWasCancelled(picker)
        coordinator.documentPicker(picker, didPickDocumentsAt: [])
        await self.drain(fixture.worker)
        XCTAssertEqual(fixture.store.discardedExports, [export.url])
    }

    @MainActor
    func testRealOverlayPresentationKeepsURLSelectionUntilOwnerDismisses() async throws {
        let fixture = self.fixture()
        fixture.model.load()
        await self.drain(fixture.worker)
        fixture.model.chooseIPA(fixture.source)
        let calls = fixture.store.calls
        let host = SigningPresentationTestHost()
        defer { host.cleanup() }
        var closes = 0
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
        XCTAssertEqual(fixture.model.selectedIPA, fixture.source)
        await host.dismiss(overlay, test: self)
        XCTAssertEqual(closes, 0)
        XCTAssertEqual(fixture.model.selectedIPA, fixture.source)
        await host.dismiss(controller, test: self)
        await self.drain(fixture.worker)
        XCTAssertEqual(closes, 1)
        XCTAssertNil(fixture.model.selectedIPA)
        XCTAssertFalse(fixture.model.ready)
        XCTAssertEqual(fixture.store.calls, calls)
        XCTAssertTrue(fixture.reader.urls.isEmpty)
    }

    @MainActor
    func testFileSelectionTokenRejectsOldRepeatedAndCrossModelCallbacksWithoutReadingIPA() async throws {
        let fixture = self.fixture()
        fixture.model.load()
        await self.drain(fixture.worker)
        let old = try XCTUnwrap(fixture.model.beginFileSelection())
        XCTAssertFalse(fixture.model.canChooseFile)
        XCTAssertNil(fixture.model.beginFileSelection())
        let calls = fixture.store.calls
        fixture.model.load() // A Files overlay reappearance must not start another load.
        await self.drain(fixture.worker)
        XCTAssertEqual(fixture.store.calls, calls)
        fixture.model.close()
        fixture.model.load()
        await self.drain(fixture.worker)
        let current = try XCTUnwrap(fixture.model.beginFileSelection())
        let error = NSError(domain: "private-provider-path", code: 1)
        fixture.model.chooseIPA(fixture.source, selection: old)
        fixture.model.filePickerFailed(error, selection: old)
        let other = self.fixture()
        other.model.load()
        await self.drain(other.worker)
        let unrelated = try XCTUnwrap(other.model.beginFileSelection())
        fixture.model.chooseIPA(fixture.source, selection: unrelated)
        XCTAssertNil(fixture.model.selectedIPA)
        XCTAssertNil(fixture.model.errorMessage)
        XCTAssertFalse(fixture.model.canChooseFile) // Old callbacks did not consume current.
        fixture.model.chooseIPA(fixture.source, selection: current)
        fixture.model.filePickerFailed(error, selection: current)
        fixture.model.chooseIPA(URL(fileURLWithPath: "/nonexistent-signing-test/another.ipa"), selection: current)
        await self.drain(fixture.worker)
        XCTAssertEqual(fixture.model.selectedIPA, fixture.source)
        XCTAssertNil(fixture.model.errorMessage)
        XCTAssertTrue(fixture.reader.urls.isEmpty)
        XCTAssertFalse(fixture.store.calls.contains("analyze"))
        fixture.model.discardPending()
        let cancelled = try XCTUnwrap(fixture.model.beginFileSelection())
        fixture.model.filePickerFailed(NSError(domain: NSCocoaErrorDomain, code: CocoaError.userCancelled.rawValue), selection: cancelled)
        fixture.model.chooseIPA(fixture.source, selection: cancelled)
        XCTAssertTrue(fixture.model.canChooseFile)
        XCTAssertNil(fixture.model.selectedIPA)
        XCTAssertNil(fixture.model.errorMessage)
        other.model.close()
    }

    @MainActor
    func testSelectionAndDismissalDoNotReadOrCopyTheSelectedIPA() async {
        let fixture = self.fixture()
        fixture.model.load()
        await self.drain(fixture.worker)
        let calls = fixture.store.calls
        let missing = URL(fileURLWithPath: "/nonexistent-signing-test/offline.ipa")
        fixture.model.chooseIPA(missing)
        fixture.model.load() // Appearance/foreground must not inspect a selected file.
        await self.drain(fixture.worker)
        XCTAssertEqual(fixture.model.selectedIPA, missing)
        XCTAssertNil(fixture.model.operation)
        XCTAssertTrue(fixture.model.applications.isEmpty)
        XCTAssertEqual(fixture.reader.urls, [])
        XCTAssertEqual(fixture.store.calls, calls)
        fixture.model.discardPending()
        fixture.model.addToLibrary() // No approval without a selection.
        await self.drain(fixture.worker)
        XCTAssertEqual(fixture.store.calls, calls)
        XCTAssertTrue(fixture.reader.urls.isEmpty)
        XCTAssertTrue(fixture.model.canChooseFile)
    }

    @MainActor
    func testApprovalProcessesOnceAndNeverInventsSigningOrInstallation() async {
        let fixture = self.fixture()
        fixture.model.load()
        await self.drain(fixture.worker)
        fixture.model.chooseIPA(fixture.source)
        fixture.model.addToLibrary()
        fixture.model.addToLibrary()
        fixture.model.chooseIPA(URL(fileURLWithPath: "/other.ipa"))
        fixture.model.discardPending()
        await self.drain(fixture.worker)
        XCTAssertEqual(fixture.reader.urls, [fixture.source])
        XCTAssertEqual(fixture.store.calls.filter { $0 == "analyze" }.count, 1)
        XCTAssertEqual(fixture.store.calls.filter { $0 == "commit" }.count, 1)
        XCTAssertEqual(fixture.store.discarded.count, 1)
        XCTAssertEqual(fixture.model.applications, [fixture.store.application])
        XCTAssertEqual(fixture.model.applications.first?.signature, .unknown)
        XCTAssertEqual(fixture.model.applications.first?.installation, .unknown)
        XCTAssertNil(fixture.model.applications.first?.lastSignedAt)
        XCTAssertNil(fixture.model.selectedIPA)
        XCTAssertNil(fixture.model.errorMessage)
        XCTAssertTrue(fixture.model.canChooseFile)
    }

    @MainActor
    func testProgressRejectsNonfiniteAndRegressiveValuesAndBoundsPublications() async {
        let fixture = self.fixture()
        fixture.model.load()
        await self.drain(fixture.worker)
        fixture.store.progressValues = [-1, .nan, .infinity, -.infinity] +
            (0...2_000).map { Double($0) / 2_000 } + [0.1, 2]
        var values: [Double] = []
        let observer = fixture.model.$progress.dropFirst().sink { values.append($0) }
        fixture.model.chooseIPA(fixture.source)
        fixture.model.addToLibrary()
        await self.drain(fixture.worker)
        withExtendedLifetime(observer) {}
        XCTAssertTrue(values.allSatisfy { $0.isFinite && (0...1).contains($0) })
        XCTAssertTrue(zip(values, values.dropFirst()).allSatisfy { $0 <= $1 })
        XCTAssertLessThanOrEqual(values.count, 103) // Percent steps plus explicit resets.
        XCTAssertEqual(fixture.model.progress, 1)
    }

    @MainActor
    func testCancellationBeforeWorkerStartsDoesNotAcquireReaderOrAnalyze() async {
        let fixture = self.fixture()
        fixture.model.load()
        await self.drain(fixture.worker)
        let calls = fixture.store.calls
        let release = self.block(fixture.worker)
        fixture.model.chooseIPA(fixture.source)
        fixture.model.addToLibrary()
        fixture.model.cancel()
        release.signal()
        await self.drain(fixture.worker)
        XCTAssertEqual(fixture.store.calls, calls)
        XCTAssertTrue(fixture.reader.urls.isEmpty)
        XCTAssertFalse(fixture.model.isBusy)
        XCTAssertNil(fixture.model.errorMessage)
        fixture.model.discardPending()
        XCTAssertTrue(fixture.model.canChooseFile)
    }

    @MainActor
    func testCancellationAfterAnalysisDiscardsPendingAndSuppressesLateProgress() async {
        let fixture = self.fixture()
        fixture.model.load()
        await self.drain(fixture.worker)
        let entered = self.expectation(description: "analysis entered")
        let release = DispatchSemaphore(value: 0)
        fixture.store.progressValues = [0.25]
        fixture.reader.beforeReturn = {
            entered.fulfill()
            XCTAssertEqual(release.wait(timeout: .now() + 10), .success)
        }
        fixture.reader.lateProgress = 0.9
        fixture.model.chooseIPA(fixture.source)
        fixture.model.addToLibrary()
        await self.fulfillment(of: [entered], timeout: 10)
        fixture.model.cancel()
        let progressAtCancellation = fixture.model.progress
        release.signal()
        await self.drain(fixture.worker)
        XCTAssertTrue(fixture.store.entries.isEmpty)
        XCTAssertFalse(fixture.store.calls.contains("commit"))
        XCTAssertEqual(fixture.store.discarded.count, 1)
        XCTAssertNil(fixture.model.errorMessage)
        XCTAssertFalse(fixture.model.isBusy)
        XCTAssertEqual(fixture.model.progress, progressAtCancellation)
    }

    @MainActor
    func testCloseDuringAnalysisRejectsLateResultThenRunsOneDeferredReload() async {
        let fixture = self.fixture()
        fixture.model.load()
        await self.drain(fixture.worker)
        let entered = self.expectation(description: "analysis result held")
        let release = DispatchSemaphore(value: 0)
        fixture.reader.beforeReturn = {
            entered.fulfill()
            XCTAssertEqual(release.wait(timeout: .now() + 10), .success)
        }
        fixture.model.chooseIPA(fixture.source)
        fixture.model.addToLibrary()
        await self.fulfillment(of: [entered], timeout: 10)
        fixture.model.close()
        fixture.model.load()
        fixture.model.load()
        release.signal()
        await self.drain(fixture.worker)
        await self.drain(fixture.worker)
        XCTAssertEqual(fixture.store.calls.filter { $0 == "load" }.count, 2)
        XCTAssertEqual(fixture.store.discarded.count, 1)
        XCTAssertTrue(fixture.store.entries.isEmpty)
        XCTAssertTrue(fixture.model.applications.isEmpty)
        XCTAssertNil(fixture.model.selectedIPA)
        XCTAssertNil(fixture.model.errorMessage)
        XCTAssertTrue(fixture.model.canChooseFile)
    }

    @MainActor
    func testCommitFailureDiscardsPendingAndAllowsExplicitRetry() async {
        let fixture = self.fixture()
        fixture.model.load()
        await self.drain(fixture.worker)
        fixture.store.commitError = GGSigningError.duplicateApplication
        fixture.model.chooseIPA(fixture.source)
        fixture.model.addToLibrary()
        await self.drain(fixture.worker)
        XCTAssertTrue(fixture.store.entries.isEmpty)
        XCTAssertEqual(fixture.store.discarded.count, 1)
        XCTAssertNotNil(fixture.model.errorMessage)
        XCTAssertEqual(fixture.model.selectedIPA, fixture.source)
        fixture.store.commitError = nil
        fixture.model.addToLibrary()
        await self.drain(fixture.worker)
        XCTAssertEqual(fixture.model.applications.count, 1)
        XCTAssertEqual(fixture.reader.urls.count, 2)
        XCTAssertNil(fixture.model.errorMessage)
    }

    @MainActor
    func testCommittedAdditionAndFailedRefreshKeepKnownFactAndBlockRetry() async {
        let fixture = self.fixture()
        fixture.model.load()
        await self.drain(fixture.worker)
        fixture.store.afterCommit = { fixture.store.loadError = GGSigningError.corruptLibrary }
        fixture.model.chooseIPA(fixture.source)
        fixture.model.addToLibrary()
        await self.drain(fixture.worker)
        XCTAssertEqual(fixture.store.entries, [fixture.store.application])
        XCTAssertEqual(fixture.model.applications, [fixture.store.application])
        XCTAssertNil(fixture.model.selectedIPA)
        XCTAssertFalse(fixture.model.ready)
        XCTAssertNotNil(fixture.model.errorMessage)
        let calls = fixture.store.calls
        fixture.model.chooseIPA(fixture.source)
        fixture.model.addToLibrary()
        fixture.model.exportOriginal(id: fixture.store.application.id)
        fixture.model.remove(id: fixture.store.application.id)
        await self.drain(fixture.worker)
        XCTAssertEqual(fixture.store.calls, calls)
        fixture.store.loadError = nil
        fixture.model.load()
        await self.drain(fixture.worker)
        XCTAssertTrue(fixture.model.canChooseFile)
        XCTAssertEqual(fixture.model.applications.count, 1)
        XCTAssertEqual(fixture.reader.urls.count, 1)
        XCTAssertNil(fixture.model.errorMessage)
    }

    @MainActor
    func testCommittedRemovalAndFailedRefreshDoNotKeepTheRemovedRow() async {
        let fixture = self.fixture(populated: true)
        fixture.model.load()
        await self.drain(fixture.worker)
        fixture.store.afterRemove = { fixture.store.loadError = GGSigningError.corruptLibrary }
        fixture.model.remove(id: fixture.store.application.id)
        fixture.model.remove(id: fixture.store.application.id)
        await self.drain(fixture.worker)
        XCTAssertTrue(fixture.model.applications.isEmpty)
        XCTAssertTrue(fixture.store.entries.isEmpty)
        XCTAssertEqual(fixture.store.calls.filter { $0 == "remove" }.count, 1)
        XCTAssertFalse(fixture.model.ready)
        XCTAssertNotNil(fixture.model.errorMessage)
        fixture.store.loadError = nil
        fixture.model.load()
        await self.drain(fixture.worker)
        XCTAssertTrue(fixture.model.canChooseFile)
        XCTAssertTrue(fixture.model.applications.isEmpty)
    }

    @MainActor
    func testApprovedRemovalSurvivesCloseAndReentryDoesNotStartAnotherWorker() async {
        let fixture = self.fixture(populated: true)
        fixture.model.load()
        await self.drain(fixture.worker)
        let release = self.block(fixture.worker)
        fixture.model.remove(id: fixture.store.application.id)
        fixture.model.close()
        fixture.model.load()
        fixture.model.load()
        release.signal()
        await self.drain(fixture.worker)
        await self.drain(fixture.worker)
        XCTAssertEqual(fixture.store.calls.filter { $0 == "remove" }.count, 1)
        XCTAssertTrue(fixture.store.entries.isEmpty)
        XCTAssertTrue(fixture.model.applications.isEmpty)
        XCTAssertTrue(fixture.model.canChooseFile)
        XCTAssertNil(fixture.model.errorMessage)
    }

    @MainActor
    func testClosedLoadingResultCannotRepopulateOrReportItsError() async {
        let fixture = self.fixture(populated: true)
        let release = self.block(fixture.worker)
        fixture.model.load()
        fixture.model.close()
        release.signal()
        await self.drain(fixture.worker)
        XCTAssertTrue(fixture.model.applications.isEmpty)
        XCTAssertFalse(fixture.model.ready)
        XCTAssertFalse(fixture.model.isBusy)
        XCTAssertNil(fixture.model.errorMessage)
        fixture.model.load()
        await self.drain(fixture.worker)
        XCTAssertEqual(fixture.model.applications, fixture.store.entries)
        XCTAssertTrue(fixture.model.canChooseFile)
    }

    @MainActor
    func testLateExportAfterCloseIsDiscardedAndNeverPresented() async {
        let fixture = self.fixture(populated: true)
        fixture.model.load()
        await self.drain(fixture.worker)
        let entered = self.expectation(description: "export copy held")
        let release = DispatchSemaphore(value: 0)
        fixture.store.beforeExportReturn = {
            entered.fulfill()
            XCTAssertEqual(release.wait(timeout: .now() + 10), .success)
        }
        fixture.model.exportOriginal(id: fixture.store.application.id)
        await self.fulfillment(of: [entered], timeout: 10)
        fixture.model.close()
        fixture.model.load()
        release.signal()
        await self.drain(fixture.worker)
        await self.drain(fixture.worker)
        XCTAssertNil(fixture.model.export)
        XCTAssertNil(fixture.model.errorMessage)
        XCTAssertEqual(fixture.store.exports, fixture.store.discardedExports)
        XCTAssertEqual(fixture.store.exports.count, 1)
        XCTAssertTrue(fixture.model.canChooseFile)
    }

    @MainActor
    func testCancelSuppressesLateExportErrorWithoutClosingTheManager() async {
        let fixture = self.fixture(populated: true)
        fixture.model.load()
        await self.drain(fixture.worker)
        let release = self.block(fixture.worker)
        fixture.store.exportError = NSError(domain: "private-path", code: 1)
        fixture.model.exportOriginal(id: fixture.store.application.id)
        fixture.model.cancel()
        release.signal()
        await self.drain(fixture.worker)
        XCTAssertNil(fixture.model.export)
        XCTAssertNil(fixture.model.errorMessage)
        XCTAssertTrue(fixture.model.canChooseFile)
    }

    @MainActor
    func testPresentedExportSurvivesCloseUntilItsExactPickerFinishes() async throws {
        let fixture = self.fixture(populated: true)
        fixture.model.load()
        await self.drain(fixture.worker)
        fixture.model.exportOriginal(id: fixture.store.application.id)
        await self.drain(fixture.worker)
        let first = try XCTUnwrap(fixture.model.export)
        XCTAssertEqual(fixture.model.exportForPresentation?.id, first.id)
        fixture.model.load()
        fixture.model.close()
        await self.drain(fixture.worker)
        XCTAssertEqual(fixture.model.export?.id, first.id)
        XCTAssertNil(fixture.model.exportForPresentation)
        XCTAssertTrue(fixture.store.discardedExports.isEmpty)
        fixture.model.finishExport(id: UUID())
        XCTAssertEqual(fixture.model.export?.id, first.id)
        fixture.model.finishExport(id: first.id)
        fixture.model.finishExport(id: first.id)
        await self.drain(fixture.worker)
        XCTAssertEqual(fixture.store.discardedExports, [first.url])
        fixture.model.load()
        await self.drain(fixture.worker)
        fixture.model.exportOriginal(id: fixture.store.application.id)
        await self.drain(fixture.worker)
        let second = try XCTUnwrap(fixture.model.export)
        XCTAssertEqual(fixture.model.exportForPresentation?.id, second.id)
        XCTAssertNotEqual(second.id, first.id)
        fixture.model.finishExport(id: first.id)
        await self.drain(fixture.worker)
        XCTAssertEqual(fixture.model.export?.id, second.id)
        XCTAssertEqual(fixture.store.discardedExports, [first.url])
        fixture.model.finishExport(id: second.id)
        await self.drain(fixture.worker)
        XCTAssertEqual(fixture.store.discardedExports, [first.url, second.url])
    }

    @MainActor
    func testForegroundReloadWaitsForPresentedExportAndRunsAfterMatchingCompletion() async throws {
        let fixture = self.fixture(populated: true)
        fixture.model.load()
        await self.drain(fixture.worker)
        fixture.model.exportOriginal(id: fixture.store.application.id)
        fixture.model.load() // Foreground while the copy is still on the worker.
        await self.drain(fixture.worker)
        let export = try XCTUnwrap(fixture.model.export)
        XCTAssertEqual(fixture.store.calls.filter { $0 == "load" }.count, 1)
        fixture.model.load() // Files still owns the presented copy.
        fixture.model.finishExport(id: UUID())
        await self.drain(fixture.worker)
        XCTAssertEqual(fixture.store.calls.filter { $0 == "load" }.count, 1)
        XCTAssertTrue(fixture.store.discardedExports.isEmpty)
        fixture.model.finishExport(id: export.id)
        fixture.model.finishExport(id: export.id)
        await self.drain(fixture.worker)
        XCTAssertEqual(fixture.store.discardedExports, [export.url])
        XCTAssertEqual(fixture.store.calls.filter { $0 == "load" }.count, 2)
        XCTAssertTrue(fixture.model.canChooseFile)
        XCTAssertNil(fixture.model.errorMessage)
    }

    @MainActor
    func testReentryBeforeOldPickerFinishesReloadsWithoutAnotherAppearanceCallback() async throws {
        let fixture = self.fixture(populated: true)
        fixture.model.load()
        await self.drain(fixture.worker)
        fixture.model.exportOriginal(id: fixture.store.application.id)
        await self.drain(fixture.worker)
        let export = try XCTUnwrap(fixture.model.export)
        fixture.model.close()
        fixture.model.load()
        fixture.model.load()
        await self.drain(fixture.worker)
        XCTAssertFalse(fixture.model.ready)
        XCTAssertTrue(fixture.model.applications.isEmpty)
        XCTAssertEqual(fixture.model.export?.id, export.id)
        XCTAssertNil(fixture.model.exportForPresentation)
        XCTAssertTrue(fixture.store.discardedExports.isEmpty)
        fixture.model.finishExport(id: export.id)
        await self.drain(fixture.worker)
        XCTAssertEqual(fixture.store.discardedExports, [export.url])
        XCTAssertEqual(fixture.store.calls.filter { $0 == "load" }.count, 2)
        XCTAssertEqual(fixture.model.applications, fixture.store.entries)
        XCTAssertTrue(fixture.model.canChooseFile)
    }

    @MainActor
    func testSheetBindingDoesNotReleaseSourceAndOldCoordinatorCannotFinishNewPicker() async throws {
        let fixture = self.fixture(populated: true)
        fixture.model.load()
        await self.drain(fixture.worker)
        fixture.model.exportOriginal(id: fixture.store.application.id)
        await self.drain(fixture.worker)
        let first = try XCTUnwrap(fixture.model.export)
        let binding = GGSigningExportPicker.presentationBinding(model: fixture.model)
        XCTAssertEqual(binding.wrappedValue?.id, first.id)
        let firstView = GGSigningExportPicker(url: first.url) { fixture.model.finishExport(id: first.id) }
        let firstCoordinator = firstView.makeCoordinator()
        let firstPicker = firstView.makePicker(coordinator: firstCoordinator)
        XCTAssertTrue(firstPicker.delegate === firstCoordinator)
        binding.wrappedValue = nil // A sheet dismissal request is not a Files completion.
        await self.drain(fixture.worker)
        XCTAssertEqual(binding.wrappedValue?.id, first.id)
        XCTAssertTrue(fixture.store.discardedExports.isEmpty)
        fixture.model.cancel() // Backgrounding retains a picker that may still be copying.
        fixture.model.load()
        await self.drain(fixture.worker)
        XCTAssertEqual(binding.wrappedValue?.id, first.id)
        fixture.model.close()
        fixture.model.load()
        XCTAssertNil(binding.wrappedValue) // Re-entry must not create a second owner of the old copy.
        XCTAssertEqual(fixture.model.export?.id, first.id)
        XCTAssertTrue(fixture.store.discardedExports.isEmpty)
        GGSigningExportPicker.dismantleUIViewController(firstPicker, coordinator: firstCoordinator)
        await self.drain(fixture.worker)
        XCTAssertEqual(fixture.store.discardedExports, [first.url])
        XCTAssertTrue(fixture.model.canChooseFile)
        fixture.model.exportOriginal(id: fixture.store.application.id)
        await self.drain(fixture.worker)
        let second = try XCTUnwrap(fixture.model.export)
        XCTAssertEqual(binding.wrappedValue?.id, second.id)
        firstCoordinator.documentPickerWasCancelled(firstPicker)
        firstCoordinator.documentPicker(firstPicker, didPickDocumentsAt: [])
        GGSigningExportPicker.dismantleUIViewController(firstPicker, coordinator: firstCoordinator)
        await self.drain(fixture.worker)
        XCTAssertEqual(binding.wrappedValue?.id, second.id)
        XCTAssertEqual(fixture.store.discardedExports, [first.url])
        let secondView = GGSigningExportPicker(url: second.url) { fixture.model.finishExport(id: second.id) }
        let secondCoordinator = secondView.makeCoordinator()
        let secondPicker = secondView.makePicker(coordinator: secondCoordinator)
        secondCoordinator.documentPicker(secondPicker, didPickDocumentsAt: [])
        secondCoordinator.documentPickerWasCancelled(secondPicker)
        GGSigningExportPicker.dismantleUIViewController(secondPicker, coordinator: secondCoordinator)
        await self.drain(fixture.worker)
        XCTAssertEqual(fixture.store.discardedExports, [first.url, second.url])
        XCTAssertNil(binding.wrappedValue)
        XCTAssertNil(fixture.model.export)
    }

    @MainActor
    func testExportDelegateSuccessCancellationAndDismantleFinishExactlyOnceInAnyOrder() {
        for firstEvent in 0..<3 {
            var completions = 0
            let view = GGSigningExportPicker(url: URL(fileURLWithPath: "/nonexistent-signing-test/export.ipa")) { completions += 1 }
            let coordinator = view.makeCoordinator()
            let picker = view.makePicker(coordinator: coordinator)
            for index in 0..<6 {
                switch (firstEvent + index) % 3 {
                case 0: coordinator.documentPickerWasCancelled(picker)
                case 1: coordinator.documentPicker(picker, didPickDocumentsAt: [])
                default: GGSigningExportPicker.dismantleUIViewController(picker, coordinator: coordinator)
                }
                XCTAssertEqual(completions, 1)
            }
        }
    }

    @MainActor
    func testPickerCancellationIsSilentAndErrorsAreRedacted() {
        let fixture = self.fixture()
        fixture.model.filePickerFailed(NSError(domain: NSCocoaErrorDomain, code: CocoaError.userCancelled.rawValue))
        XCTAssertNil(fixture.model.errorMessage)
        fixture.model.filePickerFailed(NSError(domain: "private-provider-path", code: 1,
                                               userInfo: [NSLocalizedDescriptionKey: "private-user-content"]))
        XCTAssertNotNil(fixture.model.errorMessage)
        XCTAssertFalse(fixture.model.errorMessage?.contains("private-") ?? true)
    }

    private func block(_ worker: DispatchQueue) -> DispatchSemaphore {
        let release = DispatchSemaphore(value: 0)
        worker.async { XCTAssertEqual(release.wait(timeout: .now() + 10), .success) }
        return release
    }

    @MainActor
    private func drain(_ worker: DispatchQueue) async {
        // A main completion can enqueue export cleanup or one deferred reload behind
        // the first marker. Drain that bounded second hop before inspecting spies.
        for _ in 0..<2 {
            let done = self.expectation(description: "serial worker and main completion drained")
            worker.async { DispatchQueue.main.async { done.fulfill() } }
            await self.fulfillment(of: [done], timeout: 10)
        }
    }

    @MainActor
    private func fixture(populated: Bool = false) -> Fixture {
        let store = SigningLibrarySpy()
        if populated { store.entries = [store.application] }
        let reader = SigningIPAReaderSpy()
        let worker = DispatchQueue(label: "injected-signing-library-" + UUID().uuidString)
        let model = GGSigningViewModel(storage: .success(store), reader: reader, worker: worker)
        return Fixture(store: store, reader: reader, worker: worker, model: model)
    }

    private struct Fixture {
        let source = URL(fileURLWithPath: "/nonexistent-signing-test/source.ipa")
        let store: SigningLibrarySpy
        let reader: SigningIPAReaderSpy
        let worker: DispatchQueue
        let model: GGSigningViewModel
    }
}

private final class SigningIPAReaderSpy: GGSigningIPAReader {
    var urls: [URL] = []
    var beforeReturn: () -> Void = {}
    var lateProgress: Double?

    func analyze(_ url: URL, store: GGSigningLibraryStore, cancellation: GGSigningCancellation,
                 progress: (Double) -> Void) throws -> GGSigningStorage.Pending {
        self.urls.append(url)
        let pending = try store.analyze(source: url, cancellation: cancellation, progress: progress)
        self.beforeReturn() // Simulate an uninterruptible provider returning after cancellation.
        if let lateProgress { progress(lateProgress) }
        return pending
    }
}

private final class SigningLibrarySpy: GGSigningLibraryStore {
    let application = GGSigningApplication(
        id: UUID(), importedAt: Date(timeIntervalSince1970: 100), originalFilename: "public-test.ipa",
        archiveBytes: 100, expandedBytes: 100, archiveSHA256: String(repeating: "a", count: 64),
        rootBundlePath: "Payload/Test.app", bundles: [], dynamicLibraries: [],
        signature: .unknown, installation: .unknown, lastSignedAt: nil
    )
    var calls: [String] = []
    var entries: [GGSigningApplication] = []
    var discarded: [URL] = []
    var exports: [URL] = []
    var discardedExports: [URL] = []
    var loadError: Error?
    var commitError: Error?
    var exportError: Error?
    var progressValues: [Double] = [0, 0.5, 1]
    var afterCommit: () -> Void = {}
    var afterRemove: () -> Void = {}
    var beforeExportReturn: () -> Void = {}

    func prepare() throws { self.calls.append("prepare") }
    func load() throws -> [GGSigningApplication] {
        self.calls.append("load")
        if let loadError { throw loadError }
        return self.entries
    }
    func analyze(source: URL, cancellation: GGSigningCancellation, progress: (Double) -> Void) throws -> GGSigningStorage.Pending {
        self.calls.append("analyze")
        try cancellation.check()
        self.progressValues.forEach(progress)
        return GGSigningStorage.Pending(directory: URL(fileURLWithPath: "/injected-staging/" + self.application.id.uuidString),
                                        application: self.application)
    }
    func commit(_ pending: GGSigningStorage.Pending, cancellation: GGSigningCancellation) throws {
        self.calls.append("commit")
        try cancellation.check()
        if let commitError { throw commitError }
        self.entries.append(pending.application)
        self.afterCommit()
    }
    func discard(_ pending: GGSigningStorage.Pending) throws { self.discarded.append(pending.directory) }
    func remove(id: UUID) throws {
        self.calls.append("remove")
        self.entries.removeAll(where: { $0.id == id })
        self.afterRemove()
    }
    func iconURL(id: UUID) -> URL {
        self.calls.append("icon")
        return URL(fileURLWithPath: "/nonexistent-signing-test/" + id.uuidString + ".png")
    }
    func createExport(id: UUID, cancellation: GGSigningCancellation) throws -> URL {
        self.calls.append("export")
        if let exportError { throw exportError }
        try cancellation.check()
        let url = URL(fileURLWithPath: "/injected-exports/" + UUID().uuidString + "/Original.ipa")
        self.exports.append(url)
        self.beforeExportReturn()
        return url
    }
    func discardExport(_ url: URL) throws { self.discardedExports.append(url) }
}

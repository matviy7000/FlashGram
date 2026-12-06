import Foundation
import SwiftUI
import UIKit
import UniformTypeIdentifiers
import XCTest
@testable import GGSigningManager

/// No Files service is presented and no selected URL is read here. These tests
/// pin the delegate and dismissal handshake, not SwiftUI/provider behaviour.
final class GGSigningImportPickerTests: XCTestCase {
    @MainActor
    func testSuccessWaitsForSheetDismissalAndRepeatsCannotChangeTheResult() {
        let url = URL(fileURLWithPath: "/nonexistent-signing-test/offline.ipa")
        var outcomes: [GGSigningImportPicker.Outcome] = []
        let presentation = GGSigningImportPresentation(selection: GGSigningFileSelection(generation: 1), contentTypes: [.zip]) {
            outcomes.append($0)
        }
        let view = GGSigningImportPicker(contentTypes: presentation.contentTypes, onDismantle: {
            presentation.receive(.cancelled)
        }) { presentation.receive($0) }
        let coordinator = view.makeCoordinator()
        let picker = view.makePicker(coordinator: coordinator)
        XCTAssertFalse(picker.allowsMultipleSelection)
        XCTAssertTrue(picker.delegate === coordinator)
        coordinator.documentPicker(picker, didPickDocumentsAt: [url])
        coordinator.documentPickerWasCancelled(picker)
        GGSigningImportPicker.dismantleUIViewController(picker, coordinator: coordinator)
        XCTAssertTrue(outcomes.isEmpty) // A second review sheet must not open under Files.
        presentation.finish()
        presentation.finish()
        presentation.receive(.selected(URL(fileURLWithPath: "/another.ipa")))
        presentation.finish()
        XCTAssertEqual(outcomes, [.selected(url)])
    }

    @MainActor
    func testCancelDismantleAndMissingDelegateResultFinishSilentlyOnce() {
        for path in 0..<3 {
            var outcomes: [GGSigningImportPicker.Outcome] = []
            let presentation = GGSigningImportPresentation(selection: GGSigningFileSelection(generation: 1), contentTypes: [.data]) {
                outcomes.append($0)
            }
            let view = GGSigningImportPicker(contentTypes: presentation.contentTypes, onDismantle: {
                presentation.receive(.cancelled)
            }) { presentation.receive($0) }
            let coordinator = view.makeCoordinator()
            let picker = view.makePicker(coordinator: coordinator)
            switch path {
            case 0: coordinator.documentPickerWasCancelled(picker)
            case 1: GGSigningImportPicker.dismantleUIViewController(picker, coordinator: coordinator)
            default: break // SwiftUI can dismiss without a delegate callback.
            }
            XCTAssertTrue(outcomes.isEmpty)
            presentation.finish()
            coordinator.documentPicker(picker, didPickDocumentsAt: [URL(fileURLWithPath: "/late.p12")])
            GGSigningImportPicker.dismantleUIViewController(picker, coordinator: coordinator)
            presentation.finish()
            XCTAssertEqual(outcomes, [.cancelled])
        }
    }

    @MainActor
    func testMultipleEmptyOrRemoteSelectionsAreRejectedWithoutProviderIO() {
        let file = URL(fileURLWithPath: "/nonexistent-signing-test/profile.mobileprovision")
        for urls in [[], [file, file], [URL(string: "https://example.invalid/secret.p12")!]] as [[URL]] {
            var outcomes: [GGSigningImportPicker.Outcome] = []
            let view = GGSigningImportPicker(contentTypes: [.data]) { outcomes.append($0) }
            let coordinator = view.makeCoordinator()
            let picker = view.makePicker(coordinator: coordinator)
            coordinator.documentPicker(picker, didPickDocumentsAt: urls)
            coordinator.documentPicker(picker, didPickDocumentsAt: [file])
            coordinator.documentPickerWasCancelled(picker)
            GGSigningImportPicker.dismantleUIViewController(picker, coordinator: coordinator)
            XCTAssertEqual(outcomes, [.invalidSelection])
        }
    }

    @MainActor
    func testConcurrentPresentationObjectsCannotStealEachOthersResult() {
        var firstOutcomes: [GGSigningImportPicker.Outcome] = []
        var secondOutcomes: [GGSigningImportPicker.Outcome] = []
        let first = GGSigningImportPresentation(selection: GGSigningFileSelection(generation: 1), contentTypes: [.data]) {
            firstOutcomes.append($0)
        }
        let second = GGSigningImportPresentation(selection: GGSigningFileSelection(generation: 2), contentTypes: [.zip]) {
            secondOutcomes.append($0)
        }
        XCTAssertNotEqual(first.id, second.id)
        first.finish()
        let url = URL(fileURLWithPath: "/nonexistent-signing-test/new.ipa")
        second.receive(.selected(url))
        first.receive(.selected(url))
        first.finish()
        XCTAssertEqual(firstOutcomes, [.cancelled])
        XCTAssertTrue(secondOutcomes.isEmpty)
        second.finish()
        XCTAssertEqual(secondOutcomes, [.selected(url)])
    }

    @MainActor
    func testPresenterHoldsEveryDelegateOutcomeUntilDismissalInEitherDismantleOrder() {
        let url = URL(fileURLWithPath: "/nonexistent-signing-test/offline.ipa")
        for outcome in [GGSigningImportPicker.Outcome.selected(url), .cancelled, .invalidSelection] {
            for dismantleFirst in [false, true] {
                let state = SigningImportBindingState()
                var outcomes: [GGSigningImportPicker.Outcome] = []
                let request = GGSigningImportPresentation(selection: GGSigningFileSelection(generation: 1), contentTypes: [.zip]) {
                    outcomes.append($0)
                }
                state.presentation = request
                let binding = state.sheetBinding
                let view = state.picker(for: request)
                let coordinator = view.makeCoordinator()
                let picker = view.makePicker(coordinator: coordinator)
                coordinator.finish(outcome)
                binding.wrappedValue = nil // A later SwiftUI reset must not overwrite success/error.
                XCTAssertNil(state.presentation)
                XCTAssertTrue(state.dismissing === request)
                XCTAssertTrue(outcomes.isEmpty)
                let writes = state.writes
                if dismantleFirst {
                    GGSigningImportPicker.dismantleUIViewController(picker, coordinator: coordinator)
                    XCTAssertEqual(state.writes, writes)
                    XCTAssertTrue(outcomes.isEmpty)
                }
                state.finishDismissal()
                XCTAssertEqual(outcomes, [outcome])
                XCTAssertNil(state.dismissing)
                let finishedWrites = state.writes
                GGSigningImportPicker.dismantleUIViewController(picker, coordinator: coordinator)
                coordinator.documentPicker(picker, didPickDocumentsAt: [url])
                coordinator.documentPickerWasCancelled(picker)
                XCTAssertEqual(state.writes, finishedWrites)
                state.finishDismissal()
                XCTAssertEqual(outcomes, [outcome])
            }
        }
    }

    @MainActor
    func testDismantleDoesNotWriteBindingsOrDeliverToModelAndRejectsLateDelegate() {
        let state = SigningImportBindingState()
        var outcomes: [GGSigningImportPicker.Outcome] = []
        let request = GGSigningImportPresentation(selection: GGSigningFileSelection(generation: 1), contentTypes: [.data]) {
            outcomes.append($0)
        }
        state.presentation = request
        let binding = state.sheetBinding
        let view = state.picker(for: request)
        let coordinator = view.makeCoordinator()
        let picker = view.makePicker(coordinator: coordinator)
        let writes = state.writes
        GGSigningImportPicker.dismantleUIViewController(picker, coordinator: coordinator)
        coordinator.documentPicker(picker, didPickDocumentsAt: [URL(fileURLWithPath: "/late.p12")])
        XCTAssertEqual(state.writes, writes)
        XCTAssertTrue(state.presentation === request)
        XCTAssertNil(state.dismissing)
        XCTAssertTrue(outcomes.isEmpty)
        binding.wrappedValue = nil
        state.finishDismissal()
        XCTAssertEqual(outcomes, [.cancelled])
    }

    @MainActor
    func testInteractiveCancellationWinsOverADelegateResultArrivingBeforeDismantle() {
        let state = SigningImportBindingState()
        var outcomes: [GGSigningImportPicker.Outcome] = []
        let request = GGSigningImportPresentation(selection: GGSigningFileSelection(generation: 1), contentTypes: [.data]) {
            outcomes.append($0)
        }
        state.presentation = request
        let view = state.picker(for: request)
        let coordinator = view.makeCoordinator()
        let picker = view.makePicker(coordinator: coordinator)
        state.sheetBinding.wrappedValue = nil // User dismisses without a delegate result.
        let writes = state.writes
        coordinator.documentPicker(picker, didPickDocumentsAt: [URL(fileURLWithPath: "/late.p12")])
        XCTAssertEqual(state.writes, writes)
        XCTAssertTrue(state.dismissing === request)
        XCTAssertTrue(outcomes.isEmpty)
        state.finishDismissal()
        GGSigningImportPicker.dismantleUIViewController(picker, coordinator: coordinator)
        XCTAssertEqual(outcomes, [.cancelled])
    }

    @MainActor
    func testStaleBindingAndDelegateCannotCancelReentrantNextPresentation() {
        let state = SigningImportBindingState()
        var firstOutcomes: [GGSigningImportPicker.Outcome] = []
        var secondOutcomes: [GGSigningImportPicker.Outcome] = []
        let second = GGSigningImportPresentation(selection: GGSigningFileSelection(generation: 2), contentTypes: [.zip]) {
            secondOutcomes.append($0)
        }
        let first = GGSigningImportPresentation(selection: GGSigningFileSelection(generation: 1), contentTypes: [.data]) {
            firstOutcomes.append($0)
            XCTAssertNil(state.dismissing)
            state.presentation = second // Completion can immediately enable another import.
        }
        state.presentation = first
        let oldBinding = state.sheetBinding
        let view = state.picker(for: first)
        let coordinator = view.makeCoordinator()
        let picker = view.makePicker(coordinator: coordinator)
        oldBinding.wrappedValue = nil
        state.finishDismissal()
        XCTAssertEqual(firstOutcomes, [.cancelled])
        XCTAssertTrue(state.presentation === second)
        XCTAssertNil(oldBinding.wrappedValue)
        let writes = state.writes
        oldBinding.wrappedValue = nil
        oldBinding.wrappedValue = first
        coordinator.documentPicker(picker, didPickDocumentsAt: [URL(fileURLWithPath: "/late.p12")])
        GGSigningImportPicker.dismantleUIViewController(picker, coordinator: coordinator)
        XCTAssertEqual(state.writes, writes)
        XCTAssertTrue(state.presentation === second)
        XCTAssertNil(state.dismissing)
        state.finishDismissal()
        XCTAssertTrue(secondOutcomes.isEmpty)
        state.sheetBinding.wrappedValue = nil
        state.finishDismissal()
        XCTAssertEqual(firstOutcomes, [.cancelled])
        XCTAssertEqual(secondOutcomes, [.cancelled])
    }

    @MainActor
    func testAnotherRequestCannotReplaceTheExactRetainedDismissal() {
        let state = SigningImportBindingState()
        var firstOutcomes: [GGSigningImportPicker.Outcome] = []
        var secondOutcomes: [GGSigningImportPicker.Outcome] = []
        let first = GGSigningImportPresentation(selection: GGSigningFileSelection(generation: 1), contentTypes: [.data]) {
            firstOutcomes.append($0)
        }
        let second = GGSigningImportPresentation(selection: GGSigningFileSelection(generation: 2), contentTypes: [.zip]) {
            secondOutcomes.append($0)
        }
        state.presentation = first
        state.sheetBinding.wrappedValue = nil
        state.presentation = second // Simulate a replacement outside the presenter's control.
        let url = URL(fileURLWithPath: "/nonexistent-signing-test/new.ipa")
        second.receive(.selected(url))
        state.requestDismissal(second)
        XCTAssertTrue(state.dismissing === first)
        XCTAssertTrue(state.presentation === second)
        state.finishDismissal()
        XCTAssertEqual(firstOutcomes, [.cancelled])
        XCTAssertTrue(secondOutcomes.isEmpty)
        state.requestDismissal(second)
        XCTAssertTrue(state.dismissing === second)
        XCTAssertNil(state.presentation)
        state.finishDismissal()
        XCTAssertEqual(secondOutcomes, [.selected(url)])
    }
}

/// Exercises the production binding/actions without installing a SwiftUI State
/// value or presenting the Files service. Writes count only presentation state.
@MainActor
private final class SigningImportBindingState {
    var writes = 0
    var presentation: GGSigningImportPresentation? { didSet { self.writes += 1 } }
    var dismissing: GGSigningImportPresentation? { didSet { self.writes += 1 } }

    private var presentationBinding: Binding<GGSigningImportPresentation?> {
        return Binding(get: { self.presentation }, set: { self.presentation = $0 })
    }

    private var dismissingBinding: Binding<GGSigningImportPresentation?> {
        return Binding(get: { self.dismissing }, set: { self.dismissing = $0 })
    }

    var sheetBinding: Binding<GGSigningImportPresentation?> {
        return GGSigningImportPresenter.presentationBinding(presentation: self.presentationBinding, dismissing: self.dismissingBinding)
    }

    func picker(for request: GGSigningImportPresentation) -> GGSigningImportPicker {
        return GGSigningImportPicker(contentTypes: request.contentTypes, onDismantle: {
            request.receive(.cancelled)
        }) { outcome in
            request.receive(outcome)
            self.requestDismissal(request)
        }
    }

    func requestDismissal(_ request: GGSigningImportPresentation) {
        GGSigningImportPresenter.requestDismissal(request, presentation: self.presentationBinding, dismissing: self.dismissingBinding)
    }

    func finishDismissal() {
        GGSigningImportPresenter.finishDismissal(dismissing: self.dismissingBinding)
    }
}

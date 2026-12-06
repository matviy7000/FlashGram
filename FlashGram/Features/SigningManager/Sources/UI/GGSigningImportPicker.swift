import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// Opens a provider URL in place. Neither this picker nor its presentation reads,
/// copies or parses the selected file; the model owns the confirmation boundary.
@MainActor
struct GGSigningImportPicker: UIViewControllerRepresentable {
    enum Outcome: Equatable {
        case selected(URL)
        case cancelled
        case invalidSelection
    }

    let contentTypes: [UTType]
    let onDismantle: () -> Void
    let completion: (Outcome) -> Void

    init(contentTypes: [UTType], onDismantle: @escaping () -> Void = {}, completion: @escaping (Outcome) -> Void) {
        self.contentTypes = contentTypes
        self.onDismantle = onDismantle
        self.completion = completion
    }

    func makeCoordinator() -> Coordinator { Coordinator(onDismantle: self.onDismantle, completion: self.completion) }

    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        return self.makePicker(coordinator: context.coordinator)
    }

    // Tests construct, but never present, this real picker. Provider behaviour is
    // a separate Mac/device check, not established by manually calling delegates.
    func makePicker(coordinator: Coordinator) -> UIDocumentPickerViewController {
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: self.contentTypes, asCopy: false)
        picker.allowsMultipleSelection = false
        picker.delegate = coordinator
        return picker
    }

    func updateUIViewController(_ controller: UIDocumentPickerViewController, context: Context) { }

    static func dismantleUIViewController(_ controller: UIDocumentPickerViewController, coordinator: Coordinator) {
        // Removal already happens inside a SwiftUI update. Do not request another
        // sheet dismissal or publish model changes from this callback.
        coordinator.dismantle()
    }

    @MainActor
    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        private let onDismantle: () -> Void
        private let completion: (Outcome) -> Void
        private var completed = false
        private var dismantled = false

        init(onDismantle: @escaping () -> Void, completion: @escaping (Outcome) -> Void) {
            self.onDismantle = onDismantle
            self.completion = completion
        }

        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) { self.finish(.cancelled) }

        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            guard urls.count == 1, let url = urls.first, url.isFileURL else {
                self.finish(.invalidSelection)
                return
            }
            self.finish(.selected(url))
        }

        func finish(_ outcome: Outcome) {
            guard !self.completed else { return }
            self.completed = true
            self.completion(outcome)
        }

        func dismantle() {
            guard !self.dismantled else { return }
            self.dismantled = true
            self.completed = true
            self.onDismantle()
        }
    }
}

/// The provider result is held until the import sheet has actually dismissed.
/// This avoids presenting the confirmation/password sheet underneath Files.
@MainActor
final class GGSigningImportPresentation: Identifiable {
    nonisolated let id: UUID
    let contentTypes: [UTType]
    private let completion: (GGSigningImportPicker.Outcome) -> Void
    private var outcome: GGSigningImportPicker.Outcome?
    private var finished = false

    init(selection: GGSigningFileSelection, contentTypes: [UTType], completion: @escaping (GGSigningImportPicker.Outcome) -> Void) {
        self.id = selection.id
        self.contentTypes = contentTypes
        self.completion = completion
    }

    func receive(_ outcome: GGSigningImportPicker.Outcome) {
        guard !self.finished, self.outcome == nil else { return }
        self.outcome = outcome
    }

    func finish() {
        guard !self.finished else { return }
        self.finished = true
        let outcome = self.outcome ?? .cancelled
        self.outcome = nil
        self.completion(outcome)
    }
}

@MainActor
struct GGSigningImportPresenter: ViewModifier {
    @Binding var presentation: GGSigningImportPresentation?
    @State private var dismissing: GGSigningImportPresentation?

    func body(content: Content) -> some View {
        content.sheet(item: Self.presentationBinding(presentation: self.$presentation, dismissing: self.$dismissing), onDismiss: {
            Self.finishDismissal(dismissing: self.$dismissing)
        }) { current in
            GGSigningImportPicker(contentTypes: current.contentTypes, onDismantle: {
                // Only retain a fallback result. onDismiss owns delivery to the
                // model, and an already received selection always wins.
                current.receive(.cancelled)
            }) { outcome in
                current.receive(outcome)
                Self.requestDismissal(current, presentation: self.$presentation, dismissing: self.$dismissing)
            }
        }
    }

    // The same binding/actions are exercised by isolated tests. No real Files
    // service or SwiftUI transition is established by those tests.
    static func presentationBinding(presentation: Binding<GGSigningImportPresentation?>,
                                    dismissing: Binding<GGSigningImportPresentation?>) -> Binding<GGSigningImportPresentation?> {
        let id = presentation.wrappedValue?.id
        return Binding(get: {
            guard presentation.wrappedValue?.id == id else { return nil }
            return presentation.wrappedValue
        }, set: { value in
            // Interactive dismissal need not produce a delegate callback. Scope
            // this binding to its request so a stale setter cannot cancel a new one.
            guard value == nil, let current = presentation.wrappedValue, current.id == id else { return }
            current.receive(.cancelled)
            Self.requestDismissal(current, presentation: presentation, dismissing: dismissing)
        })
    }

    static func requestDismissal(_ current: GGSigningImportPresentation, presentation: Binding<GGSigningImportPresentation?>,
                                 dismissing: Binding<GGSigningImportPresentation?>) {
        guard presentation.wrappedValue?.id == current.id,
              dismissing.wrappedValue == nil || dismissing.wrappedValue?.id == current.id else { return }
        dismissing.wrappedValue = current
        presentation.wrappedValue = nil
    }

    static func finishDismissal(dismissing: Binding<GGSigningImportPresentation?>) {
        guard let current = dismissing.wrappedValue else { return }
        dismissing.wrappedValue = nil // Clear before a completion can request a new import.
        current.finish()
    }
}

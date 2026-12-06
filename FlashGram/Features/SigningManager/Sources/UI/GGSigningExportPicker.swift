import SwiftUI
import UIKit

@MainActor
struct GGSigningExportPicker: UIViewControllerRepresentable {
    let url: URL
    let completion: () -> Void

    static func presentationBinding(model: GGSigningViewModel) -> Binding<GGSigningViewModel.Export?> {
        // SwiftUI clearing the sheet binding is not permission to remove a source
        // that Files may still be copying. Delegate/dismantle owns that exact token.
        return Binding(get: { model.exportForPresentation }, set: { _ in })
    }

    func makeCoordinator() -> Coordinator { Coordinator(completion: completion) }

    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        return self.makePicker(coordinator: context.coordinator)
    }

    // Also used by isolated delegate tests, without presenting a Files service.
    func makePicker(coordinator: Coordinator) -> UIDocumentPickerViewController {
        let picker = UIDocumentPickerViewController(forExporting: [url], asCopy: true)
        picker.delegate = coordinator
        return picker
    }

    func updateUIViewController(_ controller: UIDocumentPickerViewController, context: Context) { }

    static func dismantleUIViewController(_ controller: UIDocumentPickerViewController, coordinator: Coordinator) {
        // Unlike view disappearance, dismantle ends ownership of this picker.
        coordinator.finish()
    }

    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        private let completion: () -> Void
        private var completed = false

        init(completion: @escaping () -> Void) { self.completion = completion }

        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) { self.finish() }
        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) { self.finish() }

        func finish() {
            guard !self.completed else { return }
            self.completed = true
            self.completion()
        }
    }
}

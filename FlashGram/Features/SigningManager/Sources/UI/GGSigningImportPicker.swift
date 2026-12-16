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
        content.background(
            GGSigningImportHost(presentation: self.$presentation, dismissing: self.$dismissing)
                .frame(width: 0, height: 0)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        )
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

/// Presents `UIDocumentPickerViewController` directly from UIKit rather than SwiftUI `.sheet`.
/// `UIDocumentPickerViewController` dismisses itself before invoking `didPickDocumentsAt` in its
/// dismissal completion; a SwiftUI `.sheet` treats that self-dismissal as an interactive cancel
/// and dismantles the coordinator before the selected URL arrives.
@MainActor
private struct GGSigningImportHost: UIViewControllerRepresentable {
    @Binding var presentation: GGSigningImportPresentation?
    @Binding var dismissing: GGSigningImportPresentation?

    func makeCoordinator() -> HostCoordinator {
        HostCoordinator(presentation: self.$presentation, dismissing: self.$dismissing)
    }

    func makeUIViewController(context: Context) -> HostViewController {
        let controller = HostViewController()
        controller.onReady = { [weak coordinator = context.coordinator, weak controller] in
            guard let coordinator, let controller else { return }
            coordinator.sync(with: controller)
        }
        return controller
    }

    func updateUIViewController(_ controller: HostViewController, context: Context) {
        context.coordinator.updateBindings(presentation: self.$presentation, dismissing: self.$dismissing)
        context.coordinator.sync(with: controller)
    }

    static func dismantleUIViewController(_ controller: HostViewController, coordinator: HostCoordinator) {
        coordinator.teardown()
    }

    @MainActor
    final class HostViewController: UIViewController {
        var onReady: (() -> Void)?

        override func loadView() {
            let view = AnchorView(frame: .zero)
            view.backgroundColor = .clear
            view.isUserInteractionEnabled = false
            view.onMoveToWindow = { [weak self] in self?.onReady?() }
            self.view = view
        }

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            self.onReady?()
        }
    }

    private final class AnchorView: UIView {
        var onMoveToWindow: (() -> Void)?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            if self.window != nil {
                self.onMoveToWindow?()
            }
        }
    }

    @MainActor
    final class HostCoordinator: NSObject, UIAdaptivePresentationControllerDelegate {
        private struct ActiveSession {
            let request: GGSigningImportPresentation
            let picker: UIDocumentPickerViewController
            let coordinator: GGSigningImportPicker.Coordinator
        }

        private var presentationBinding: Binding<GGSigningImportPresentation?>
        private var dismissingBinding: Binding<GGSigningImportPresentation?>
        private var active: ActiveSession?
        private var scheduledRequestID: UUID?

        init(presentation: Binding<GGSigningImportPresentation?>, dismissing: Binding<GGSigningImportPresentation?>) {
            self.presentationBinding = presentation
            self.dismissingBinding = dismissing
        }

        func updateBindings(presentation: Binding<GGSigningImportPresentation?>, dismissing: Binding<GGSigningImportPresentation?>) {
            self.presentationBinding = presentation
            self.dismissingBinding = dismissing
        }

        func sync(with controller: HostViewController) {
            if let request = self.presentationBinding.wrappedValue {
                guard self.active == nil,
                      self.dismissingBinding.wrappedValue == nil,
                      self.scheduledRequestID != request.id,
                      controller.viewIfLoaded?.window != nil,
                      controller.presentedViewController == nil else { return }
                let requestID = request.id
                self.scheduledRequestID = requestID
                DispatchQueue.main.async { [weak self, weak controller] in
                    guard let self, let controller else { return }
                    if self.scheduledRequestID == requestID {
                        self.scheduledRequestID = nil
                    }
                    guard let current = self.presentationBinding.wrappedValue,
                          current.id == requestID,
                          self.active == nil,
                          self.dismissingBinding.wrappedValue == nil,
                          controller.viewIfLoaded?.window != nil,
                          controller.presentedViewController == nil else { return }
                    self.present(current, from: controller)
                }
            } else if self.dismissingBinding.wrappedValue == nil, let active = self.active {
                self.active = nil
                active.coordinator.dismantle()
                active.request.receive(.cancelled)
                if active.picker.presentingViewController != nil && !active.picker.isBeingDismissed {
                    active.picker.dismiss(animated: false) {
                        active.request.finish()
                    }
                } else {
                    DispatchQueue.main.async {
                        active.request.finish()
                    }
                }
            }
        }

        private func present(_ request: GGSigningImportPresentation, from controller: HostViewController) {
            let representable = GGSigningImportPicker(contentTypes: request.contentTypes, onDismantle: {
                request.receive(.cancelled)
            }) { [weak self] outcome in
                guard let self else { return }
                request.receive(outcome)
                GGSigningImportPresenter.requestDismissal(request, presentation: self.presentationBinding, dismissing: self.dismissingBinding)
                self.completeDismissalWhenReady(for: request)
            }
            let pickerCoordinator = representable.makeCoordinator()
            let picker = representable.makePicker(coordinator: pickerCoordinator)
            self.active = ActiveSession(request: request, picker: picker, coordinator: pickerCoordinator)
            controller.present(picker, animated: true) { [weak self, weak picker] in
                guard let self, let picker else { return }
                picker.presentationController?.delegate = self
            }
        }

        func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
            guard let active = self.active, presentationController.presentedViewController === active.picker else { return }
            let binding = GGSigningImportPresenter.presentationBinding(presentation: self.presentationBinding, dismissing: self.dismissingBinding)
            binding.wrappedValue = nil
            self.completeDismissalWhenReady(for: active.request)
        }

        private func completeDismissalWhenReady(for request: GGSigningImportPresentation) {
            guard let active = self.active, active.request.id == request.id else {
                if self.dismissingBinding.wrappedValue?.id == request.id {
                    DispatchQueue.main.async { [weak self] in
                        guard let self else { return }
                        GGSigningImportPresenter.finishDismissal(dismissing: self.dismissingBinding)
                    }
                }
                return
            }
            let picker = active.picker
            if picker.presentingViewController == nil && !picker.isBeingDismissed {
                self.active = nil
                active.coordinator.dismantle()
                DispatchQueue.main.async { [weak self] in
                    guard let self else { return }
                    GGSigningImportPresenter.finishDismissal(dismissing: self.dismissingBinding)
                }
            } else if picker.isBeingDismissed {
                if let coordinator = picker.transitionCoordinator {
                    coordinator.animate(alongsideTransition: nil) { [weak self] _ in
                        self?.completeDismissalWhenReady(for: request)
                    }
                } else {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
                        self?.completeDismissalWhenReady(for: request)
                    }
                }
            } else {
                picker.dismiss(animated: true) { [weak self] in
                    self?.completeDismissalWhenReady(for: request)
                }
            }
        }

        func teardown() {
            self.scheduledRequestID = nil
            guard let active = self.active else { return }
            self.active = nil
            active.coordinator.dismantle()
            active.request.receive(.cancelled)
            if active.picker.presentingViewController != nil && !active.picker.isBeingDismissed {
                active.picker.dismiss(animated: false, completion: nil)
            }
        }
    }
}

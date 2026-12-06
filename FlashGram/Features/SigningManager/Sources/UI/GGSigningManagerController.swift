import SwiftUI
import UIKit

/// A full-screen Files picker can hide the hosting view without closing the manager.
/// Only a completed dismissal of the owning controller ends the models' lifetime.
@MainActor
final class GGSigningManagerController<Content: View>: UIHostingController<Content> {
    private let onClose: () -> Void
    private var isLeaving = false
    private var didClose = false

    init(rootView: Content, onClose: @escaping () -> Void) {
        self.onClose = onClose
        super.init(rootView: rootView)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("Use init(rootView:onClose:)") }

    override func viewWillDisappear(_ animated: Bool) {
        self.isLeaving = self.isBeingDismissed || self.parent?.isBeingDismissed == true || self.navigationController?.isBeingDismissed == true
        super.viewWillDisappear(animated)
    }

    override func viewWillAppear(_ animated: Bool) {
        self.isLeaving = false
        super.viewWillAppear(animated)
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        guard self.isLeaving, !self.didClose else { return }
        self.isLeaving = false
        self.didClose = true
        self.onClose()
    }
}

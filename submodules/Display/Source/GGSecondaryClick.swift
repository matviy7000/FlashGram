import AsyncDisplayKit
import UIKit

/// A click with the right button, or with two fingers on a trackpad, opens the menu a long press opens.
///
/// On a Mac such a click never reaches the gesture recognizers: UIKit only asks the context menu interactions under the
/// pointer about it. This one lies on the root view, so whatever has a menu of the system's own (a text field, a table)
/// is asked before it.
final class GGSecondaryClick: NSObject, UIContextMenuInteractionDelegate {
    private weak var view: UIView?

    init(view: UIView) {
        self.view = view
        super.init()
        view.addInteraction(UIContextMenuInteraction(delegate: self))
    }

    func contextMenuInteraction(_ interaction: UIContextMenuInteraction, configurationForMenuAtLocation location: CGPoint) -> UIContextMenuConfiguration? {
        self.openMenu(at: location)
        return nil
    }

    private func openMenu(at location: CGPoint) {
        guard let root = self.view, let target = root.hitTest(location, with: nil) else { return }
        // Control and a click is a click as well: without this it would also open the chat whose menu it asks for.
        var chain: [UIView] = []
        var next: UIView? = target
        while let view = next {
            chain.append(view)
            next = view === root ? nil : view.superview
        }
        for recognizer in chain.flatMap({ $0.gestureRecognizers ?? [] }) where recognizer.numberOfTouches > 0 && recognizer.isEnabled {
            recognizer.isEnabled = false
            recognizer.isEnabled = true
        }
        for view in chain {
            let point = root.convert(location, to: view)
            for recognizer in view.gestureRecognizers ?? [] {
                if let recognizer = recognizer as? ContextGesture, self.hasMenu(view), recognizer.ggOpenMenu(at: point) { return }
                if let recognizer = recognizer as? TapLongTapOrDoubleTapGestureRecognizer, recognizer.ggOpenMenu(at: point) { return }
            }
        }
    }

    /// The source nodes always have the gesture, but only some of them a menu.
    private func hasMenu(_ view: UIView) -> Bool {
        if let node = view.asyncdisplaykit_node as? ContextControllerSourceNode { return node.activated != nil }
        if let view = view as? ContextControllerSourceView { return view.activated != nil }
        return true
    }
}

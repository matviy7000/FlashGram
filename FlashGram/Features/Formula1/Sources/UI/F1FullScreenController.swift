import AsyncDisplayKit
import Display
import SwiftUI
import UIKit

@MainActor private final class F1ScreenLayout: ObservableObject {
    @Published var insets = EdgeInsets()
}

private struct F1FullScreenPage: View {
    @ObservedObject var layout: F1ScreenLayout
    let page: AnyView
    let close: () -> Void

    var body: some View {
        self.page
            .environment(\.f1ScreenInsets, self.layout.insets)
            .environment(\.f1Close, self.close)
            .preferredColorScheme(.dark)
    }
}

final class F1FullScreenController: ViewController {
    private let page: AnyView
    private let layout: F1ScreenLayout
    private lazy var host = UIHostingController(rootView: F1FullScreenPage(layout: self.layout, page: self.page, close: { [weak self] in
        guard let self, let navigation = self.navigationController as? NavigationController else { return }
        navigation.filterController(self, animated: true)
    }))

    @MainActor init(page: AnyView) {
        self.page = page
        self.layout = F1ScreenLayout()
        super.init(navigationBarPresentationData: nil)
        self.statusBar.statusBarStyle = .White
    }

    required init(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func loadDisplayNode() {
        self.displayNode = ASDisplayNode()
        self.displayNodeDidLoad()
        self.displayNode.backgroundColor = .black
        self.addChild(self.host)
        self.host.view.backgroundColor = .clear
        self.displayNode.view.addSubview(self.host.view)
        self.host.didMove(toParent: self)
        // The page turns a car or moves a map under the finger: a drag never means "go back".
        self.displayNode.view.disablesInteractiveTransitionGestureRecognizerNow = { true }
    }

    override func containerLayoutUpdated(_ layout: ContainerViewLayout, transition: ContainedViewLayoutTransition) {
        super.containerLayoutUpdated(layout, transition: transition)
        self.host.view.frame = CGRect(origin: .zero, size: layout.size)
        // The title stands below the buttons of a Mac's window.
        let buttons: CGFloat = isRunningOnMac ? 28 : 0
        let insets = EdgeInsets(top: max(layout.statusBarHeight ?? 0, layout.safeInsets.top, buttons), leading: layout.safeInsets.left,
                                bottom: max(layout.intrinsicInsets.bottom, layout.safeInsets.bottom), trailing: layout.safeInsets.right)
        if self.layout.insets != insets { self.layout.insets = insets }
    }

    override func dismiss(animated flag: Bool, completion: (() -> Void)? = nil) {
        if !f1Dismiss(from: self, animated: flag, completion: completion) { super.dismiss(animated: flag, completion: completion) }
    }
}

extension F1FullScreenController: KeyShortcutResponder {
    var keyShortcuts: [KeyShortcut] {
        guard let navigation = self.navigationController as? NavigationController, navigation.viewControllers.last === self else { return [] }
        return [KeyShortcut(input: UIKeyCommand.inputEscape, action: { [weak self, weak navigation] in
            if let self { navigation?.filterController(self, animated: true) }
        })]
    }
}

/// Closes what SwiftUI presented over a controller. `ViewController.dismiss` means "leave the navigation
/// stack" in this app, so a sheet or an alert that asks its presenter to close it would stay open.
@MainActor func f1Dismiss(from controller: UIViewController, animated: Bool, completion: (() -> Void)?) -> Bool {
    guard let presented = controller.presentedViewController, let presenter = presented.presentingViewController, presenter !== controller else { return false }
    presenter.dismiss(animated: animated, completion: completion)
    return true
}

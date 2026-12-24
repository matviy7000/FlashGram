import Foundation
import UIKit
import SwiftUI
import MapKit
import AsyncDisplayKit
import Display
import GGCore
import GGHooks
import GGFormula1Core
import TelegramPresentationData
import AccountContext
import TelegramCore
import TabBarUI

public enum GGFormula1Module {
    private static var registered = false

    public static func register() {
        assert(Thread.isMainThread)
        guard !registered else { return }
        registered = true
        GGRootHooks.additionalTabs.register { context in
            MainActor.assumeIsolated {
                [F1LauncherController(context: context)]
            }
        }
        GGLifecycleHooks.remoteNotificationToken.register({ token in
            Task { @MainActor in F1PushManager.shared.receivedToken(token) }
        })
        GGAccountHooks.accountWillBeRemoved.register({ id in
            Task { @MainActor in
                await F1PushManager.shared.remove(account: id.int64)
                F1Alarms.remove(account: id.int64)
                await F1Reminders.remove(account: id.int64)
                F1CenterModel.removeAccount(id.int64)
            }
        })
        GGLifecycleHooks.openURL.register({ url, context, navigation in
            guard GGCore.isFlashGramURL(url), url.host?.lowercased() == "formula1" else { return false }
            MainActor.assumeIsolated {
                F1Controller.open(context: context, navigation: navigation, link: F1DeepLink(url: url) ?? F1DeepLink(route: "home"))
            }
            return true
        }, order: 10)
        GGAssistantHooks.formula1.register({ question, context, completion in
            let account = context.account.id.gg.rawValue
            Task { @MainActor in completion(await F1Assistant.answer(question, account: account)) }
            return true
        })
    }
}

private final class F1LauncherController: ViewController, GGRootTabIdentifying, TabBarActionController {
    private let context: AccountContext
    var ggRootTabId: String { "formula1" }
    override var preloadsAsTabNeighbour: Bool { false }

    @MainActor init(context: AccountContext) {
        self.context = context
        let data = context.sharedContext.currentPresentationData.with { $0 }
        super.init(navigationBarPresentationData: NavigationBarPresentationData(presentationData: data))
        let configuration = UIImage.SymbolConfiguration(pointSize: 26, weight: .semibold)
        let icon = UIImage(systemName: "flag.checkered", withConfiguration: configuration)
            ?? UIImage(systemName: "flag.fill", withConfiguration: configuration)
        self.tabBarItem.title = GGStrings.Formula1.title
        self.tabBarItem.image = F1BrandMark.tabImage() ?? icon?.withRenderingMode(.alwaysTemplate)
        self.tabBarItem.selectedImage = self.tabBarItem.image
    }

    required init(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func performTabBarAction(from navigationController: NavigationController) {
        MainActor.assumeIsolated {
            F1Controller.open(context: context, navigation: navigationController, link: nil)
        }
    }
}

final class F1Controller: ViewController, UIGestureRecognizerDelegate {
    private let model: F1CenterModel
    private let motion: F1PageMotion
    private var isPullingPage = false
    private var isTurningTab = false
    private var scrollsUnderFinger: [UIScrollView] = []
    private lazy var host = UIHostingController(rootView: F1RootView(model: model, motion: motion, returnToFlashGram: { [weak self] in
        guard let self, let navigation = self.navigationController as? NavigationController else { return }
        navigation.filterController(self, animated: true)
    }, fullScreen: F1FullScreen { [weak self] page in
        guard let navigation = self?.navigationController as? NavigationController else { return }
        navigation.pushViewController(F1FullScreenController(page: page))
    }))

    @MainActor static func open(context: AccountContext, navigation: NavigationController, link: F1DeepLink?) {
        if let current = navigation.topViewController as? F1Controller, current.model.account == context.account.id.int64 {
            if let link { current.model.open(link) }
            return
        }
        navigation.pushViewController(F1Controller(context: context, link: link))
    }

    @MainActor init(context: AccountContext, link: F1DeepLink?) {
        let colors = F1Colors(dark: true)
        self.model = F1CenterModel(account: context.account.id.int64, colors: colors, link: link)
        self.motion = F1PageMotion()
        super.init(navigationBarPresentationData: nil)
        self.statusBar.statusBarStyle = .White
        self.title = GGStrings.Formula1.title
        self.attemptNavigation = { _ in false }
    }

    required init(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func dismiss(animated flag: Bool, completion: (() -> Void)? = nil) {
        if !f1Dismiss(from: self, animated: flag, completion: completion) { super.dismiss(animated: flag, completion: completion) }
    }

    override func loadDisplayNode() {
        self.displayNode = ASDisplayNode()
        self.displayNodeDidLoad()
        self.displayNode.backgroundColor = UIColor(model.colors.background)
        self.addChild(host)
        host.view.backgroundColor = .clear
        self.displayNode.view.addSubview(host.view)
        host.didMove(toParent: self)
        // Formula 1 owns horizontal navigation. The Telegram navigation stack
        // must never interpret these drags as a request to leave racing mode.
        self.displayNode.view.disablesInteractiveTransitionGestureRecognizerNow = { true }
        let swipe = UIPanGestureRecognizer(target: self, action: #selector(self.swipe(_:)))
        swipe.maximumNumberOfTouches = 1
        swipe.delegate = self
        self.host.view.addGestureRecognizer(swipe)
        self.model.turn.prepare(after: 1.2)
    }

    /// Across an open page the finger pulls it back; across a tab it turns to the one beside it.
    @objc private func swipe(_ gesture: UIPanGestureRecognizer) {
        guard let view = gesture.view else { return }
        let side: CGFloat = GGLocalization.shared.languageCode == "ar" ? -1 : 1
        let movement = gesture.translation(in: view), x = movement.x * side, speed = gesture.velocity(in: view).x * side
        switch gesture.state {
        case .began:
            isPullingPage = model.route != nil && !motion.isSettling
            isTurningTab = model.route == nil
            motion.width = max(1, view.bounds.width)
            if isTurningTab {
                gesture.setTranslation(.zero, in: view)
                model.turn.width = motion.width
                model.turn.grab()
                var hit = view.hitTest(gesture.location(in: view), with: nil)
                while let subview = hit, subview !== view {
                    if let scroll = subview as? UIScrollView { scrollsUnderFinger.append(scroll) }
                    hit = subview.superview
                }
                holdScrolls()
            }
        case .changed:
            if isPullingPage { motion.offset = max(0, x) }
            if isTurningTab {
                holdScrolls()
                model.turn.drag(x)
            }
        case .ended, .cancelled, .failed:
            if isPullingPage {
                isPullingPage = false
                let depth = model.path.count
                motion.release(leaving: gesture.state == .ended && x > 12 && (x > view.bounds.width * 0.36 || speed > 480) && speed > -200) { [model] in
                    guard model.path.count == depth else { return }
                    model.path.removeLast()
                    model.objectWillChange.send()
                }
                return
            }
            guard isTurningTab else { return }
            isTurningTab = false
            scrollsUnderFinger = []
            let next = F1Tab.allCases[model.turn.release(speed: gesture.state == .ended ? speed : nil)]
            guard next != model.tab, model.route == nil else { return }
            UISelectionFeedbackGenerator().selectionChanged()
            model.choose(next)
        default:
            break
        }
    }

    /// A page that is being turned does not scroll as well. Its scroll takes the touch first, so that the button under
    /// the finger is let go, and only then loses it.
    private func holdScrolls() {
        for scroll in scrollsUnderFinger {
            let pan = scroll.panGestureRecognizer
            guard pan.state == .began || pan.state == .changed else { continue }
            pan.isEnabled = false
            pan.isEnabled = true
        }
    }

    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard let pan = gestureRecognizer as? UIPanGestureRecognizer, let view = pan.view else { return false }
        let velocity = pan.velocity(in: view)
        guard abs(velocity.x) > abs(velocity.y) * 1.4 else { return false }
        let point = pan.location(in: view)
        guard point.y < view.bounds.maxY - 66 else { return false }
        // Preserve horizontal carousels and any horizontal chart inside a tab.
        var hit = view.hitTest(point, with: nil)
        while let subview = hit, subview !== view {
            if subview is MKMapView { return false }
            if let scroll = subview as? UIScrollView, scroll.contentSize.width > scroll.bounds.width + 8 || scroll.alwaysBounceHorizontal { return false }
            hit = subview.superview
        }
        return true
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
        guard let scroll = otherGestureRecognizer.view as? UIScrollView,
              otherGestureRecognizer === scroll.panGestureRecognizer else { return false }
        return !scroll.alwaysBounceHorizontal && scroll.contentSize.width <= scroll.bounds.width + 8
    }

    override func containerLayoutUpdated(_ layout: ContainerViewLayout, transition: ContainedViewLayoutTransition) {
        super.containerLayoutUpdated(layout, transition: transition)
        let top = max(layout.statusBarHeight ?? 0, layout.safeInsets.top)
        motion.width = max(1, layout.size.width - layout.safeInsets.left - layout.safeInsets.right)
        model.turn.width = motion.width
        host.view.frame = CGRect(x: layout.safeInsets.left, y: top,
                                 width: max(0, layout.size.width - layout.safeInsets.left - layout.safeInsets.right),
                                 height: max(0, layout.size.height - top - max(layout.intrinsicInsets.bottom, layout.safeInsets.bottom)))
    }
}

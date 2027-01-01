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
        self?.returnToFlashGram()
    }, fullScreen: F1FullScreen { [weak self] page in
        guard let navigation = self?.navigationController as? NavigationController else { return }
        navigation.pushViewController(F1FullScreenController(page: page))
    }))

    @MainActor static func open(context: AccountContext, navigation: NavigationController, link: F1DeepLink?) {
        if let current = navigation.topViewController as? F1Controller, current.model.account == context.account.id.int64 {
            if let link { current.model.open(link) }
            return
        }
        let controller = F1Controller(context: context, link: link)
        F1Passage.enter(over: navigation, change: { navigation.pushViewController(controller, animated: false) },
                        isDone: { controller.isViewLoaded && controller.view.window != nil })
    }

    private func returnToFlashGram() {
        guard let navigation = self.navigationController as? NavigationController else { return }
        F1Passage.leave(from: navigation, page: self.displayNode.view, change: { [weak self, weak navigation] in
            if let self { navigation?.filterController(self, animated: false) }
        }, isDone: { [weak self] in self?.view.window == nil })
    }

    @MainActor init(context: AccountContext, link: F1DeepLink?) {
        let colors = F1Colors(dark: true)
        self.model = F1CenterModel(account: context.account.id.int64, colors: colors, link: link)
        self.motion = F1PageMotion()
        super.init(navigationBarPresentationData: nil)
        // The whole window of a Mac, over the list of chats too. The pages that open from here go with it.
        if GGCore.isMac { self.navigationPresentation = .flatModal }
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
        // Two fingers on a trackpad turn the pages too.
        if GGCore.isMac { swipe.allowedScrollTypesMask = .continuous }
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
        let fitsThreeCards = GGCore.isMac && F1ColumnPlan.columns(width: motion.width - 32, gap: 14, items: 3) == 3
        if model.fitsThreeCards != fitsThreeCards { model.fitsThreeCards = fitsThreeCards }
        host.view.frame = CGRect(x: layout.safeInsets.left, y: top,
                                 width: max(0, layout.size.width - layout.safeInsets.left - layout.safeInsets.right),
                                 height: max(0, layout.size.height - top - max(layout.intrinsicInsets.bottom, layout.safeInsets.bottom)))
    }
}

/// The keys of a Mac, and of a keyboard beside an iPad.
extension F1Controller: KeyShortcutResponder {
    var keyShortcuts: [KeyShortcut] {
        return MainActor.assumeIsolated {
            guard let window = self.view.window, let navigation = self.navigationController as? NavigationController, navigation.viewControllers.last === self,
                  self.presentedViewController == nil, self.host.presentedViewController == nil else { return [] }
            var result = [KeyShortcut(title: GGStrings.Formula1.home, input: UIKeyCommand.inputEscape, action: { [weak self] in
                guard let self else { return }
                if self.model.route != nil { self.model.pop() } else { self.returnToFlashGram() }
            }), KeyShortcut(title: GGStrings.Formula1.refresh, input: "r", modifiers: .command, action: { [weak self] in
                guard let self else { return }
                Task { @MainActor in await self.model.load(force: true) }
            })]
            for (index, tab) in F1Tab.allCases.enumerated() {
                result.append(KeyShortcut(title: tab.title, input: String(index + 1), modifiers: .command, action: { [weak self] in self?.model.choose(tab) }))
            }
            guard self.model.route == nil, !window.f1IsEditing else { return result }
            for (input, step) in [(UIKeyCommand.inputLeftArrow, -1), (UIKeyCommand.inputRightArrow, 1)] {
                result.append(KeyShortcut(input: input, action: { [weak self] in
                    guard let self, let index = F1Tab.allCases.firstIndex(of: self.model.tab) else { return }
                    let next = index + (GGLocalization.shared.languageCode == "ar" ? -step : step)
                    if F1Tab.allCases.indices.contains(next) { self.model.choose(F1Tab.allCases[next]) }
                }))
            }
            return result
        }
    }
}

private extension UIView {
    var f1IsEditing: Bool {
        return (self.isFirstResponder && self is UITextInput) || self.subviews.contains { $0.f1IsEditing }
    }
}

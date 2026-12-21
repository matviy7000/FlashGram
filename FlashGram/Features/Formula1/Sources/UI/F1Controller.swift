import Foundation
import UIKit
import SwiftUI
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
    }
}

private final class F1LauncherController: ViewController, GGRootTabIdentifying, TabBarActionController {
    private let context: AccountContext
    var ggRootTabId: String { "formula1" }
    override var preloadsAsTabNeighbour: Bool { false }

    init(context: AccountContext) {
        self.context = context
        let data = context.sharedContext.currentPresentationData.with { $0 }
        super.init(navigationBarPresentationData: NavigationBarPresentationData(presentationData: data))
        let configuration = UIImage.SymbolConfiguration(pointSize: 26, weight: .semibold)
        let icon = UIImage(systemName: "flag.checkered", withConfiguration: configuration)
            ?? UIImage(systemName: "flag.fill", withConfiguration: configuration)
        self.tabBarItem.title = GGStrings.Formula1.title
        self.tabBarItem.image = icon?.withRenderingMode(.alwaysTemplate)
        self.tabBarItem.selectedImage = self.tabBarItem.image
    }

    required init(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func performTabBarAction(from navigationController: NavigationController) {
        MainActor.assumeIsolated {
            F1Controller.open(context: context, navigation: navigationController, link: nil)
        }
    }
}

final class F1Controller: ViewController {
    private let model: F1CenterModel
    private lazy var host = UIHostingController(rootView: F1RootView(model: model, returnToFlashGram: { [weak self] in
        guard let self, let navigation = self.navigationController as? NavigationController else { return }
        navigation.filterController(self, animated: true)
    }))

    @MainActor static func open(context: AccountContext, navigation: NavigationController, link: F1DeepLink?) {
        if let current = navigation.topViewController as? F1Controller, current.model.account == context.account.id.int64 {
            if let link { current.model.open(link) }
            return
        }
        navigation.pushViewController(F1Controller(context: context, link: link))
    }

    @MainActor init(context: AccountContext, link: F1DeepLink?) {
        let data = context.sharedContext.currentPresentationData.with { $0 }
        let colors = F1Colors(dark: data.theme.overallDarkAppearance, palette: GGFlashState.shared.variant.palette)
        self.model = F1CenterModel(account: context.account.id.int64, colors: colors, link: link)
        super.init(navigationBarPresentationData: NavigationBarPresentationData(presentationData: data))
        self.title = GGStrings.Formula1.title
        self.attemptNavigation = { [weak model] _ in
            guard let model, model.route != nil else { return true }
            model.pop()
            return false
        }
    }

    required init(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func loadDisplayNode() {
        self.displayNode = ASDisplayNode()
        self.displayNodeDidLoad()
        self.displayNode.backgroundColor = UIColor(model.colors.background)
        self.addChild(host)
        host.view.backgroundColor = .clear
        self.displayNode.view.addSubview(host.view)
        host.didMove(toParent: self)
    }

    override func containerLayoutUpdated(_ layout: ContainerViewLayout, transition: ContainedViewLayoutTransition) {
        super.containerLayoutUpdated(layout, transition: transition)
        let top = self.navigationLayout(layout: layout).navigationFrame.maxY
        host.view.frame = CGRect(x: layout.safeInsets.left, y: top,
                                 width: max(0, layout.size.width - layout.safeInsets.left - layout.safeInsets.right),
                                 height: max(0, layout.size.height - top - layout.intrinsicInsets.bottom))
    }
}

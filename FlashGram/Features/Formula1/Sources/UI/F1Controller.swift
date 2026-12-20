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

public enum GGFormula1Module {
    private static var registered = false

    public static func register() {
        assert(Thread.isMainThread)
        guard !registered else { return }
        registered = true
        GGSettingsTabHooks.rows.register(GGSettingsTabRow(
            id: "formula1.menu", placement: .ownSectionAfterMyProfile, order: 1,
            icon: { _ in F1Controller.icon }, title: { GGStrings.Formula1.title },
            action: { context, navigation in
                MainActor.assumeIsolated {
                    if let navigation { F1Controller.open(context: context, navigation: navigation, link: nil) }
                }
            }
        ), order: 1)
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

final class F1Controller: ViewController {
    private let model: F1CenterModel
    private let host: UIHostingController<F1RootView>
    // Like the existing FlashGram menu tile, created once.
    nonisolated static let icon: UIImage? = {
        let size = CGSize(width: 30, height: 30)
        return UIGraphicsImageRenderer(size: size).image { context in
            UIColor(red: 0.82, green: 0.11, blue: 0.12, alpha: 1).setFill()
            UIBezierPath(roundedRect: CGRect(origin: .zero, size: size), cornerRadius: 8).fill()
            UIColor.white.setFill()
            let origin = CGPoint(x: 6, y: 6)
            for row in 0..<4 {
                for column in 0..<4 where (row + column).isMultiple(of: 2) {
                    context.fill(CGRect(x: origin.x + CGFloat(column) * 4.5, y: origin.y + CGFloat(row) * 4.5, width: 4.5, height: 4.5))
                }
            }
        }
    }()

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
        self.host = UIHostingController(rootView: F1RootView(model: model))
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

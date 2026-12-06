import SwiftUI
import UIKit
import XCTest
@testable import GGSigningManager

/// Real UIKit containment/presentation in a disposable test-process window. No
/// Telegram, shared signing models, Files service, credentials or user storage.
final class GGSigningControllerTests: XCTestCase {
    @MainActor
    func testOwnerDismissalClosesExactlyOnceFromEitherSideOfPresentation() async {
        for dismissFromPresenter in [false, true] {
            let host = SigningPresentationTestHost()
            defer { host.cleanup() }
            var closes = 0
            let controller = GGSigningManagerController(rootView: EmptyView()) { closes += 1 }
            controller.modalPresentationStyle = .fullScreen
            await host.present(controller, from: host.root, test: self)
            XCTAssertEqual(closes, 0)
            await host.dismiss(dismissFromPresenter ? host.root : controller, test: self)
            XCTAssertNil(host.root.presentedViewController)
            XCTAssertNil(controller.presentingViewController)
            XCTAssertEqual(closes, 1)
            await host.dismiss(controller, test: self)
            XCTAssertEqual(closes, 1)
        }
    }

    @MainActor
    func testDismissingWholeManagerWhileCoveredClosesExactlyOnce() async {
        for style in [UIModalPresentationStyle.fullScreen, .overFullScreen] {
            let host = SigningPresentationTestHost()
            defer { host.cleanup() }
            var closes = 0
            let controller = GGSigningManagerController(rootView: EmptyView()) { closes += 1 }
            controller.modalPresentationStyle = .fullScreen
            await host.present(controller, from: host.root, test: self)
            let overlay = UIViewController()
            overlay.modalPresentationStyle = style
            await host.present(overlay, from: controller, test: self)
            XCTAssertEqual(closes, 0)
            // Includes the harder path: the owner already disappeared underneath
            // a full-screen overlay when its whole presentation chain is dismissed.
            await host.dismiss(host.root, test: self)
            XCTAssertNil(host.root.presentedViewController)
            XCTAssertNil(controller.presentingViewController)
            XCTAssertNil(overlay.presentingViewController)
            XCTAssertEqual(closes, 1)
            await host.dismiss(controller, test: self)
            XCTAssertEqual(closes, 1)
        }
    }

    @MainActor
    func testNavigationPushPopAndContainerDismissalRespectOwnerLifetime() async {
        let host = SigningPresentationTestHost()
        defer { host.cleanup() }
        var closes = 0
        let controller = GGSigningManagerController(rootView: EmptyView()) { closes += 1 }
        let navigation = UINavigationController(rootViewController: controller)
        navigation.modalPresentationStyle = .fullScreen
        await host.present(navigation, from: host.root, test: self)
        let detail = UIViewController()
        navigation.pushViewController(detail, animated: false)
        XCTAssertTrue(navigation.topViewController === detail)
        XCTAssertEqual(closes, 0)
        navigation.popViewController(animated: false)
        XCTAssertTrue(navigation.topViewController === controller)
        XCTAssertEqual(closes, 0)
        await host.dismiss(navigation, test: self)
        XCTAssertNil(host.root.presentedViewController)
        XCTAssertEqual(closes, 1)
    }
}

@MainActor
final class SigningPresentationTestHost {
    let root = UIViewController()
    let window: UIWindow

    init() {
        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .first(where: { $0.activationState == .foregroundActive })
        if let scene {
            self.window = UIWindow(windowScene: scene)
            self.window.frame = scene.coordinateSpace.bounds
        } else {
            // Hostless XCTest runners may use the legacy non-scene lifecycle.
            self.window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        }
        self.window.rootViewController = self.root
        self.window.isHidden = false // Do not steal another window's key status.
        self.root.loadViewIfNeeded()
        self.root.view.layoutIfNeeded()
    }

    func present(_ controller: UIViewController, from presenter: UIViewController, test: XCTestCase) async {
        XCTAssertNil(presenter.presentedViewController)
        let finished = test.expectation(description: "UIKit presentation completed")
        presenter.present(controller, animated: false) { finished.fulfill() }
        await test.fulfillment(of: [finished], timeout: 10)
        XCTAssertTrue(controller.presentingViewController === presenter)
        XCTAssertNotNil(controller.viewIfLoaded?.window)
    }

    func dismiss(_ controller: UIViewController, test: XCTestCase) async {
        guard controller.presentingViewController != nil || controller.presentedViewController != nil else { return }
        let finished = test.expectation(description: "UIKit dismissal completed")
        controller.dismiss(animated: false) { finished.fulfill() }
        await test.fulfillment(of: [finished], timeout: 10)
    }

    func cleanup() {
        self.root.dismiss(animated: false)
        self.window.isHidden = true
        self.window.rootViewController = nil
    }
}

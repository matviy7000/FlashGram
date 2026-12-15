import Foundation
import GGCore
import GGSettingsUI
import SwiftUI
import TelegramPresentationData
import UIKit

public enum GGSigningManagerModule {
    private static var registered = false

    public static func register() {
        assert(Thread.isMainThread)
        guard !self.registered else { return }
        self.registered = true
        MainActor.assumeIsolated { GGSigningAutomaticRenewal.shared.register() }
        let section = GGMenuSectionID("signingManager.entry")
        GGMenuRegistry.register(section: GGMenuSectionDescriptor(id: section, screen: .category(.more), order: 900))
        GGMenuRegistry.register(GGMenuRow(
            id: "signingManager.menu", section: section, order: 100,
            title: { GGStrings.SigningManager.title }, subtitle: { GGStrings.SigningManager.subtitle },
            icon: .category(symbol: "diamond.fill", fill: 0x088b84), kind: .action { context in
                Task { @MainActor in context.presentNative(self.makeController(dark: context.presentationData.theme.overallDarkAppearance)) }
            },
            searchKeywords: { ["IPA", "SideStore", "Apple Developer", "signing"] }
        ))
        GGMenuRegistry.register(license: GGMenuLicense(
            id: "signingManager.zipfoundation", name: "ZIPFoundation", license: "MIT",
            url: "https://github.com/weichsel/ZIPFoundation/blob/22787ffb59de99e5dc1fbfe80b19c97a904ad48d/LICENSE",
            order: 900
        ))
    }

    @MainActor private static func makeController(dark: Bool) -> UIViewController {
        let controller = GGSigningManagerController(rootView: GGSigningManagerView(model: .shared)) {
            GGSigningViewModel.shared.close()
            GGSigningMaterialsViewModel.shared.close()
            GGSigningAccountViewModel.shared.cancelOperation()
        }
        controller.modalPresentationStyle = .fullScreen
        controller.overrideUserInterfaceStyle = dark ? .dark : .light
        return controller
    }

}

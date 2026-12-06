import Foundation
import UIKit
import Display
import SwiftSignalKit
import TelegramCore
import AccountContext
import ItemListUI
import GGCore
import GGSettingsUI

// The server-backed badge feature is disabled in this build. Keep this local status screen so old
// cached badge bulletins can be dismissed without contacting the removed service.

func ggMakeNickBadgeScreen(context: AccountContext) -> ViewController {
    let model = GGLocalization.shared.languageCodeSignal
    |> map { _ -> GGPEScreenModel in
        var model = GGPEScreenModel(title: GGStrings.NickBadge.Screen.title)
        model.sections.append([
            GGPERow(id: "statusHeader", kind: .header(GGStrings.NickBadge.Screen.statusHeader)),
            GGPERow(id: "status", kind: .disclosure(title: GGStrings.NickBadge.Screen.status, label: GGStrings.NickBadge.Status.off, icon: GGPEImage(image: GGNickBadgeArt.sampleImage(height: 28.0)), enabled: false)),
            GGPERow(id: "statusFooter", kind: .footer(GGStrings.NickBadge.Screen.offFooter))
        ])
        return model
    }

    return ggPEMakeListController(context: context, model: model)
}

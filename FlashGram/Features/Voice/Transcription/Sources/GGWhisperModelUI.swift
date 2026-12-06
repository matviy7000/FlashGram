import Foundation
import Display
import SwiftSignalKit
import AccountContext
import TelegramPresentationData
import PresentationDataUtils
import GGCore

/// Shared by the settings row and both manual transcription buttons.
public enum GGWhisperModelUI {
    public static func status(_ state: GGWhisperModel.State) -> String {
        switch state {
        case .checking: return GGStrings.Voice.Model.checking
        case .missing: return GGStrings.Voice.Model.missing
        case let .downloading(bytes):
            return GGStrings.Voice.Model.downloading(percent: String(min(100, bytes * 100 / GGWhisperModel.expectedBytes)))
        case .ready: return GGStrings.Voice.Model.ready
        case .failed: return GGStrings.Voice.Model.failed
        }
    }

    public static func present(context: AccountContext, present: @escaping (ViewController) -> Void) {
        let _ = (GGWhisperModel.shared.state |> take(1) |> deliverOnMainQueue).startStandalone(next: { state in
            let data = context.sharedContext.currentPresentationData.with { $0 }
            var actions = [TextAlertAction(type: .defaultAction, title: data.strings.Common_OK, action: {})]
            var text = self.status(state)
            if state == .missing || state == .failed {
                text = (state == .failed ? self.status(state) + "\n\n" : "") + GGStrings.Voice.Model.confirmText
                actions = [
                    TextAlertAction(type: .genericAction, title: data.strings.Common_Cancel, action: {}),
                    TextAlertAction(type: .defaultAction, title: GGStrings.Voice.Model.download, action: {
                        GGWhisperModel.shared.downloadConfirmed()
                    })
                ]
            }
            present(textAlertController(context: context, title: GGStrings.Voice.Model.title, text: text, actions: actions))
        })
    }
}

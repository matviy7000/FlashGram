// Compiled into TelegramUI (filegroup //FlashGram/GGHooks:TelegramUIHookSources).

import Foundation
import SwiftSignalKit
import TelegramCore

extension ChatControllerImpl {
    /// GHOST hook target: `navigateButtons.mentionsPressed`. The mention the button leads to is seen as soon as it is in the
    /// chat: a mention from far back is loaded by the jump itself.
    func ggMarkMentionSeen(_ id: EngineMessage.Id, attempts: Int = 12) {
        let _ = (GGMentions.markSeenAfterJump(account: self.context.account, id: id)
        |> deliverOnMainQueue).startStandalone(next: { [weak self] isStored in
            guard !isStored, attempts > 1 else { return }
            Queue.mainQueue().after(0.5) {
                self?.ggMarkMentionSeen(id, attempts: attempts - 1)
            }
        })
    }
}

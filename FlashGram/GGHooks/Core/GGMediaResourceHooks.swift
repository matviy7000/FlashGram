// Compiled into TelegramCore (filegroup //FlashGram/GGHooks:TelegramCoreHookSources).
// Files that do not come from Telegram but are played, cached and counted by its media box: the FlashGram module that
// knows such a resource fetches it part by part.

import Foundation
import Postbox
import SwiftSignalKit
import GGCore

public typealias GGMediaResourceRanges = Signal<[(Range<Int64>, MediaBoxFetchPriority)], NoError>

public enum GGMediaResourceHooks {
    /// The parts of a resource, or nil when it is not the handler's. Asked before Telegram's own kinds.
    public static let fetch = GGHookPoint<(MediaResource, GGMediaResourceRanges) -> Signal<MediaResourceDataFetchResult, MediaResourceDataFetchError>?>("mediaResource.fetch")

    /// Called by `makeTelegramAccountAuxiliaryMethods` for every resource that is not Telegram's own.
    public static func fetched(_ resource: MediaResource, ranges: GGMediaResourceRanges) -> Signal<MediaResourceDataFetchResult, MediaResourceDataFetchError>? {
        guard !self.fetch.isEmpty else { return nil }
        for handler in self.fetch.handlers {
            if let signal = handler(resource, ranges) { return signal }
        }
        return nil
    }
}

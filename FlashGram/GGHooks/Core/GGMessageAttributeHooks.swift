// Compiled into TelegramCore (filegroup //FlashGram/GGHooks:TelegramCoreHookSources).
// Features declare their own Postbox-coded types (message attributes: deleted, versions,
// local edit, bookmark, previous reactions…) in the same place TelegramCore declares its own,
// before any Postbox opens — in the app and in every extension.

import Foundation
import Postbox
import GGCore

public enum GGMessageAttributeHooks {
    /// Observer, called once per process from TelegramCore's `declaredEncodables`
    /// (`initializeAccountManagement()`), on the thread that initializes account management.
    /// Handlers call `declareEncodable(MyAttribute.self, f: { MyAttribute(decoder: $0) })`.
    /// Register from `GG<Zone>Shared.register()` so extensions decode the attributes too.
    public static let declareEncodables = GGHookPoint<() -> Void>("attributes.declareEncodables")

    /// Transformer: when the server stores a message again over an existing one (holes, history
    /// validation, `storeMessages`), Postbox merges the stored version's local attributes into the
    /// new one (`SeedConfiguration.mergeMessageAttributes`). Handlers copy their own local
    /// attributes from `previous` into `updated` (deleted, versions, local edit, bookmark…).
    /// Called inside the Postbox transaction for every such message: one cheap pass, no I/O.
    public static let mergeAttributes = GGHookPoint<([MessageAttribute], inout [MessageAttribute]) -> Void>("attributes.merge")

    /// Media-aware preparation, before the usual attribute preservation. A feature may
    /// remove its stale entries from BOTH the previous and incoming attribute lists.
    /// Every message rewrite goes through this, including history/feed and edit replies.
    public static let prepareMerge = GGHookPoint<(MessageAttributeMergeContext, inout [MessageAttribute], inout [MessageAttribute]) -> Void>("attributes.prepareMerge")
    /// Cheap identity-only gate, before visiting messages sharing an updated media row.
    public static let mediaUpdateRequiresMerge = GGHookPoint<(Media, Media?) -> Bool>("attributes.mediaUpdateRequiresMerge")
}

func ggDeclareFeatureEncodables() {
    for handler in GGMessageAttributeHooks.declareEncodables.handlers {
        handler()
    }
}

/// GHOST hook target: `telegramPostboxSeedConfiguration.mergeMessageAttributes`.
func ggMergeFeatureAttributes(_ previous: [MessageAttribute], _ updated: inout [MessageAttribute]) {
    if GGMessageAttributeHooks.mergeAttributes.isEmpty || previous.isEmpty {
        return
    }
    for handler in GGMessageAttributeHooks.mergeAttributes.handlers {
        handler(previous, &updated)
    }
}

func ggPrepareFeatureAttributeMerge(_ context: MessageAttributeMergeContext, _ previous: inout [MessageAttribute], _ updated: inout [MessageAttribute]) {
    for handler in GGMessageAttributeHooks.prepareMerge.handlers {
        handler(context, &previous, &updated)
    }
}

func ggMediaUpdateRequiresFeatureAttributeMerge(_ previous: Media, _ updated: Media?) -> Bool {
    return GGMessageAttributeHooks.mediaUpdateRequiresMerge.handlers.contains { $0(previous, updated) }
}

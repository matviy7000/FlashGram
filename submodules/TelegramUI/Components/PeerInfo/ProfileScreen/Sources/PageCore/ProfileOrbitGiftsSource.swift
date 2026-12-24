import Foundation
import UIKit
import SwiftSignalKit
import TelegramCore
import AccountContext
import ProfileModel

/// A gift's id on the orbits: a collectible's slug, or the ordinary gift's own id, which its copies share.
func profileOrbitGiftId(_ gift: StarGift) -> String {
    switch gift {
    case let .unique(gift):
        return gift.slug
    case let .generic(gift):
        return "\(profileOrbitOrdinaryGiftPrefix)\(gift.id)"
    }
}

/// Not a character of a slug.
let profileOrbitOrdinaryGiftPrefix = "gift:"

/// The gifts on orbits around a peer's avatar (slice 8a, P §0, §1.1): its pinned collectibles, without the one it wears
/// as its emoji status, up to `stargifts_pinned_to_top_limit` (6), or a few of its other gifts when it has none of those
/// (`profileOrbitGifts`), as its gifts context and its status change. Shared by
/// the profile (`ProfileScreen`) and Settings v2 (`SettingsScreen`); a move out of the profile's subscription.
func profileOrbitGiftsSignal(context: AccountContext, giftsContext: ProfileGiftsContext, peerId: EnginePeer.Id) -> Signal<[ProfileGiftOrbitsView.Gift], NoError> {
    let limit = (context.currentAppConfiguration.with({ $0 }).data?["stargifts_pinned_to_top_limit"] as? Double).map { Int($0) } ?? 6
    let strings = context.sharedContext.currentPresentationData.with({ $0 }).strings
    // The gift the peer wears as its emoji status leaves the orbits (a user's or a channel's, P §5 #6).
    let worn = context.engine.data.subscribe(TelegramEngine.EngineData.Item.Peer.Peer(id: peerId))
    |> map { peer -> Int64? in
        if case let .starGift(id, _, _, _, _, _, _, _, _) = peer?.emojiStatus?.content {
            return id
        }
        return nil
    }
    |> distinctUntilChanged
    return combineLatest(queue: Queue.mainQueue(), giftsContext.state, worn)
    |> map { state, wornId -> [ProfileGiftOrbitsView.Gift] in
        var details: [String: ProfileGiftOrbitsView.Gift] = [:]
        var candidates: [ProfileOrbitGiftCandidate] = []
        for item in state.gifts {
            // GHOST: the owner's list holds the gifts hidden from the profile too; they stay off its orbits.
            if !item.pinnedToTop && !item.savedToProfile {
                continue
            }
            let id = profileOrbitGiftId(item.gift)
            guard case let .unique(gift) = item.gift else {
                if case let .generic(gift) = item.gift {
                    candidates.append(ProfileOrbitGiftCandidate(id: id, isPinned: item.pinnedToTop, uniqueId: nil))
                    let color = gift.background.map { UIColor(rgb: UInt32(bitPattern: $0.centerColor)) } ?? UIColor(rgb: 0x7cc4ff)
                    details[id] = ProfileGiftOrbitsView.Gift(id: id, title: gift.title ?? strings.PeerInfo_PaneGifts, number: nil, model: gift.file, pattern: nil, color: color)
                }
                continue
            }
            var model: TelegramMediaFile?
            var pattern: TelegramMediaFile?
            var color = UIColor.white
            for attribute in gift.attributes {
                switch attribute {
                case let .model(_, file, _, _):
                    model = file
                case let .pattern(_, file, _):
                    pattern = file
                case let .backdrop(_, _, innerColor, _, _, _, _):
                    color = UIColor(rgb: UInt32(bitPattern: innerColor))
                default:
                    break
                }
            }
            guard let model else {
                continue
            }
            candidates.append(ProfileOrbitGiftCandidate(id: id, isPinned: item.pinnedToTop, uniqueId: gift.id))
            details[id] = ProfileGiftOrbitsView.Gift(id: id, title: gift.title, number: gift.number, model: model, pattern: pattern, color: color)
        }
        return profileOrbitGifts(candidates, wornGiftId: wornId, limit: limit).compactMap { details[$0] }
    }
}

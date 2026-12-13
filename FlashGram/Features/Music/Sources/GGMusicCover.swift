import UIKit
import Display
import AccountContext
import AvatarNode
import GGCore
import PhotoResources
import SwiftSignalKit
import TelegramCore

func ggMusicCover(context: AccountContext, item: GGMusicPlaybackItem, thumbnail: Bool = false) -> Signal<UIImage?, NoError> {
    let edge: CGFloat = thumbnail ? 128 : 320
    let size = CGSize(width: edge, height: edge)
    let channelAvatar = GGMusicArtwork.channelAvatar(item.track, context: context, size: size, thumbnail: thumbnail)
    let fallback: Signal<UIImage?, NoError>
    if let url = item.track.artworkURL.flatMap(GGMusicArtwork.allowedURL) {
        fallback = GGMusicArtwork.serviceImage(url)
        |> mapToSignal { image in
            if let image { return .single(image) }
            return channelAvatar
        }
    } else {
        fallback = channelAvatar
    }
    guard let reference = item.reference else { return fallback }
    return playerAlbumArt(engine: context.engine, fileReference: reference, albumArt: nil, thumbnail: thumbnail, drawPlaceholderWhenEmpty: false)
    |> map { generator in
        let arguments = TransformImageArguments(corners: ImageCorners(), imageSize: size, boundingSize: size, intrinsicInsets: .zero)
        return generator(arguments)?.generateImage()
    }
    |> distinctUntilChanged
    |> mapToSignal { image -> Signal<UIImage?, NoError> in
        if let image { return .single(image) }
        return fallback
    }
}

enum GGMusicArtwork {
    private static let hosts: Set<String> = ["i.scdn.co", "image-cdn-ak.spotifycdn.com", "image-cdn-fa.spotifycdn.com", "i.ytimg.com"]
    private static let cache: NSCache<NSURL, UIImage> = {
        let cache = NSCache<NSURL, UIImage>()
        cache.totalCostLimit = 12 * 1024 * 1024
        return cache
    }()

    static func allowedURL(_ value: String) -> URL? {
        guard value.utf8.count <= 512, let url = URL(string: value), url.scheme == "https",
              let host = url.host, self.hosts.contains(host), url.user == nil, url.password == nil, url.port == nil else { return nil }
        return url
    }

    static func channelAvatar(_ track: GGMusicTrack, context: AccountContext, size: CGSize, thumbnail: Bool) -> Signal<UIImage?, NoError> {
        guard let id = track.message?.peerId, id.namespace == Namespaces.Peer.CloudChannel else { return .single(nil) }
        return context.engine.data.get(TelegramEngine.EngineData.Item.Peer.Peer(id: id))
        |> mapToSignal { peer -> Signal<UIImage?, NoError> in
            guard let peer, !peer.profileImageRepresentations.isEmpty else { return .single(nil) }
            return peerAvatarCompleteImage(account: context.account, peer: peer, size: size, round: false,
                                           drawLetters: false, fullSize: !thumbnail)
        }
    }

    static func image(_ track: GGMusicTrack, context: AccountContext) -> Signal<UIImage?, NoError> {
        if let url = track.artworkURL.flatMap(Self.allowedURL) {
            return self.serviceImage(url)
        }
        return GGMusicLibrary.artworkReference(track, context: context)
        |> mapToSignal { reference in
            let item = GGMusicPlaybackItem(track: track, reference: reference)
            return ggMusicCover(context: context, item: item, thumbnail: true)
        }
    }

    fileprivate static func serviceImage(_ url: URL) -> Signal<UIImage?, NoError> {
        if let cached = self.cache.object(forKey: url as NSURL) { return .single(cached) }
        return GGNetwork.shared.fetch(GGNetworkRequest(url: url, maxBytes: 512 * 1024, allowedHosts: self.hosts))
        |> map { response -> UIImage? in
            guard let data = response.data,
                  let image = decodeUntrustedImage(data, fittingPixelSize: CGSize(width: 420, height: 420)) else { return nil }
            let result = UIImage(cgImage: image)
            self.cache.setObject(result, forKey: url as NSURL, cost: image.bytesPerRow * image.height)
            return result
        }
        |> `catch` { _ -> Signal<UIImage?, NoError> in .single(nil) }
    }
}

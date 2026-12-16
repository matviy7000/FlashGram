import UIKit
import Display
import AccountContext
import AvatarNode
import GGCore
import PhotoResources
import SwiftSignalKit
import TelegramCore
import MusicAlbumArtResources

func ggMusicCover(context: AccountContext, item: GGMusicPlaybackItem, thumbnail: Bool = false) -> Signal<UIImage?, NoError> {
    let edge: CGFloat = thumbnail ? 256 : 640
    let size = CGSize(width: edge, height: edge)
    let channelAvatar = GGMusicArtwork.channelAvatar(item.track, context: context, size: size, thumbnail: thumbnail)
    let discovered = GGMusicArtwork.discoveredServiceImage(item.track)

    let remoteOrChannelFallback: Signal<UIImage?, NoError> = channelAvatar
    |> mapToSignal { avatar in
        if let avatar { return .single(avatar) }
        return discovered
    }

    let playerOrFallback: Signal<UIImage?, NoError>
    if let reference = item.reference {
        let albumArt = item.albumArt ?? GGMusicArtwork.defaultAlbumArt(for: item.track, reference: reference)
        let fromEngine = playerAlbumArt(engine: context.engine, fileReference: reference, albumArt: albumArt, thumbnail: thumbnail, drawPlaceholderWhenEmpty: false)
        |> map { generator in
            let arguments = TransformImageArguments(corners: ImageCorners(), imageSize: size, boundingSize: size, intrinsicInsets: .zero)
            return generator(arguments)?.generateImage()
        }
        |> distinctUntilChanged
        |> mapToSignal { image -> Signal<UIImage?, NoError> in
            if let image { return .single(image) }
            return remoteOrChannelFallback
        }

        if item.track.artworkURL == nil, item.track.serviceURL != nil {
            playerOrFallback = discovered
            |> mapToSignal { image in
                if let image { return .single(image) }
                return fromEngine
            }
        } else {
            playerOrFallback = fromEngine
        }
    } else {
        playerOrFallback = remoteOrChannelFallback
    }

    if let url = item.track.artworkURL.flatMap(GGMusicArtwork.allowedURL) {
        return GGMusicArtwork.serviceImage(GGMusicArtwork.upgradedURL(url))
        |> mapToSignal { image in
            if let image { return .single(image) }
            return playerOrFallback
        }
    }
    return playerOrFallback
}

enum GGMusicArtwork {
    private static let hosts: Set<String> = [
        "i.scdn.co",
        "mosaic.scdn.co",
        "image-cdn-ak.spotifycdn.com",
        "image-cdn-fa.spotifycdn.com",
        "seed-mix-image.spotifycdn.com",
        "pickasso.spotifycdn.com",
        "i.ytimg.com",
        "lh3.googleusercontent.com",
        "yt3.ggpht.com",
        "is1-ssl.mzstatic.com",
        "is2-ssl.mzstatic.com",
        "is3-ssl.mzstatic.com",
        "is4-ssl.mzstatic.com",
        "is5-ssl.mzstatic.com",
    ]
    private static let spotifyHosts: Set<String> = [
        "i.scdn.co",
        "image-cdn-ak.spotifycdn.com",
        "image-cdn-fa.spotifycdn.com",
    ]
    private static let googleThumbHosts: Set<String> = [
        "lh3.googleusercontent.com",
        "yt3.ggpht.com",
    ]
    private static let cache: NSCache<NSURL, UIImage> = {
        let cache = NSCache<NSURL, UIImage>()
        cache.totalCostLimit = 24 * 1024 * 1024
        return cache
    }()
    private static let discoveredURLCache: NSCache<NSString, NSURL> = {
        let cache = NSCache<NSString, NSURL>()
        cache.countLimit = 512
        return cache
    }()
    private static let encodedDataCache: NSCache<NSString, NSData> = {
        let cache = NSCache<NSString, NSData>()
        cache.totalCostLimit = 16 * 1024 * 1024
        return cache
    }()

    static func allowedURL(_ value: String) -> URL? {
        guard value.utf8.count <= 512, let url = URL(string: value), url.scheme == "https",
              let host = url.host, self.hosts.contains(host), url.user == nil, url.password == nil, url.port == nil else { return nil }
        return url
    }

    static func upgradedURL(_ url: URL) -> URL {
        guard let host = url.host else { return url }
        var raw = url.absoluteString
        if self.spotifyHosts.contains(host) {
            raw = raw
                .replacingOccurrences(of: "ab67616d00004851", with: "ab67616d0000b273")
                .replacingOccurrences(of: "ab67616d00001e02", with: "ab67616d0000b273")
        } else if self.googleThumbHosts.contains(host) {
            if let range = raw.range(of: #"=w\d+-h\d+[^/]*$"#, options: .regularExpression) {
                raw.replaceSubrange(range, with: "=w544-h544-l90-rj")
            } else if let range = raw.range(of: #"=s\d+[^/]*$"#, options: .regularExpression) {
                raw.replaceSubrange(range, with: "=s640")
            }
        }
        return self.allowedURL(raw) ?? url
    }

    static func defaultAlbumArt(for track: GGMusicTrack, reference: FileMediaReference?) -> SharedMediaPlaybackAlbumArt? {
        guard let reference else { return nil }
        let title = track.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let performer = track.performer.trimmingCharacters(in: .whitespacesAndNewlines)
        let effectiveTitle = title.isEmpty ? "FlashGram" : title
        let effectivePerformer = performer.isEmpty ? effectiveTitle : performer
        return SharedMediaPlaybackAlbumArt(
            thumbnailResource: ExternalMusicAlbumArtResource(file: reference, title: effectiveTitle, performer: effectivePerformer, isThumbnail: true),
            fullSizeResource: ExternalMusicAlbumArtResource(file: reference, title: effectiveTitle, performer: effectivePerformer, isThumbnail: false)
        )
    }

    /// Resolves and seeds full-size cover JPEG bytes into `MediaBox` custom resource storage so
    /// `MPNowPlayingInfoCenter` (iOS Lock Screen / Dynamic Island) and global controls display
    /// crisp artwork even when downloaded `.m4a`/`.webm` streams have no embedded cover tags.
    static func playbackAlbumArt(_ track: GGMusicTrack, reference: FileMediaReference, context: AccountContext) -> Signal<SharedMediaPlaybackAlbumArt?, NoError> {
        let title = track.title.isEmpty ? "FlashGram" : track.title
        let performerKey = "\(track.performer.isEmpty ? "FlashGram" : track.performer)#\(track.id)"
        let seeded = SharedMediaPlaybackAlbumArt(
            thumbnailResource: ExternalMusicAlbumArtResource(file: reference, title: title, performer: performerKey, isThumbnail: true),
            fullSizeResource: ExternalMusicAlbumArtResource(file: reference, title: title, performer: performerKey, isThumbnail: false)
        )
        let cacheKey = track.sourceKey as NSString
        if let cached = self.encodedDataCache.object(forKey: cacheKey) as Data? {
            context.engine.resources.storeResourceData(id: seeded.thumbnailResource.id, data: cached, synchronous: true)
            context.engine.resources.storeResourceData(id: seeded.fullSizeResource.id, data: cached, synchronous: true)
            return .single(seeded)
        }
        let probeItem = GGMusicPlaybackItem(track: track, reference: reference, albumArt: self.defaultAlbumArt(for: track, reference: reference))
        return ggMusicCover(context: context, item: probeItem, thumbnail: false)
        |> filter { $0 != nil }
        |> take(1)
        |> timeout(8.0, queue: Queue.concurrentDefaultQueue(), alternate: .single(nil))
        |> then(.single(nil))
        |> take(1)
        |> deliverOn(Queue.concurrentDefaultQueue())
        |> map { image -> SharedMediaPlaybackAlbumArt? in
            guard let image, let data = image.jpegData(compressionQuality: 0.90), !data.isEmpty else {
                return self.defaultAlbumArt(for: track, reference: reference)
            }
            self.encodedDataCache.setObject(data as NSData, forKey: cacheKey, cost: data.count)
            context.engine.resources.storeResourceData(id: seeded.thumbnailResource.id, data: data, synchronous: true)
            context.engine.resources.storeResourceData(id: seeded.fullSizeResource.id, data: data, synchronous: true)
            return seeded
        }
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

    static func image(_ track: GGMusicTrack, context: AccountContext, thumbnail: Bool = true) -> Signal<UIImage?, NoError> {
        if let url = track.artworkURL.flatMap(Self.allowedURL) {
            return self.serviceImage(self.upgradedURL(url))
        }
        return GGMusicLibrary.artworkReference(track, context: context)
        |> mapToSignal { reference in
            let item = GGMusicPlaybackItem(track: track, reference: reference)
            return ggMusicCover(context: context, item: item, thumbnail: thumbnail)
        }
    }

    fileprivate static func discoveredServiceImage(_ track: GGMusicTrack) -> Signal<UIImage?, NoError> {
        let key = track.sourceKey as NSString
        if let cachedURL = self.discoveredURLCache.object(forKey: key) as URL? {
            return self.serviceImage(cachedURL)
        }
        let spotifyLookup: Signal<URL?, NoError>
        if let raw = track.serviceURL, let link = GGMusicServiceLink(raw), link.service == .spotify, link.isSpotifyItem,
           var components = URLComponents(string: "https://open.spotify.com/oembed") {
            components.queryItems = [URLQueryItem(name: "url", value: link.original.absoluteString)]
            if let oembedURL = components.url {
                spotifyLookup = GGNetwork.shared.fetch(GGNetworkRequest(url: oembedURL, maxBytes: 16 * 1024, allowedHosts: ["open.spotify.com"]))
                |> map { response -> URL? in
                    guard let data = response.data,
                          let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                          let thumb = json["thumbnail_url"] as? String,
                          let allowed = self.allowedURL(thumb) else { return nil }
                    return self.upgradedURL(allowed)
                }
                |> `catch` { _ -> Signal<URL?, NoError> in .single(nil) }
                |> timeout(5.0, queue: Queue.concurrentDefaultQueue(), alternate: .single(nil))
                |> then(.single(nil))
                |> take(1)
            } else {
                spotifyLookup = .single(nil)
            }
        } else {
            spotifyLookup = .single(nil)
        }

        let query = [track.title, track.performer]
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: " ")

        return spotifyLookup
        |> mapToSignal { spotifyURL -> Signal<URL?, NoError> in
            if let spotifyURL { return .single(spotifyURL) }
            guard !query.isEmpty, track.message == nil else { return .single(nil) }
            return GGMusicSongSearch.search(query)
            |> map { results -> URL? in
                guard let results, !results.isEmpty else { return nil }
                let matched = results.first { candidate in
                    if let lhs = track.recording, let rhs = candidate.recording, lhs.title == rhs.title {
                        return true
                    }
                    return false
                } ?? results.first
                guard let raw = matched?.artworkURL, let allowed = self.allowedURL(raw) else { return nil }
                return self.upgradedURL(allowed)
            }
            |> timeout(5.0, queue: Queue.concurrentDefaultQueue(), alternate: .single(nil))
            |> then(.single(nil))
            |> take(1)
        }
        |> mapToSignal { url -> Signal<UIImage?, NoError> in
            guard let url else { return .single(nil) }
            self.discoveredURLCache.setObject(url as NSURL, forKey: key)
            return self.serviceImage(url)
        }
    }

    fileprivate static func serviceImage(_ url: URL) -> Signal<UIImage?, NoError> {
        let url = self.upgradedURL(url)
        if let cached = self.cache.object(forKey: url as NSURL) { return .single(cached) }
        return GGNetwork.shared.fetch(GGNetworkRequest(url: url, maxBytes: 2 * 1024 * 1024, allowedHosts: self.hosts))
        |> map { response -> UIImage? in
            guard let data = response.data,
                  let image = decodeUntrustedImage(data, fittingPixelSize: CGSize(width: 640, height: 640)) else { return nil }
            let result = UIImage(cgImage: image)
            self.cache.setObject(result, forKey: url as NSURL, cost: image.bytesPerRow * image.height)
            return result
        }
        |> `catch` { _ -> Signal<UIImage?, NoError> in .single(nil) }
    }
}

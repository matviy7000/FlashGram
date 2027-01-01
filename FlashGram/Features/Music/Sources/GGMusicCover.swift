import UIKit
import AVFoundation
import Display
import AccountContext
import AvatarNode
import GGCore
import PhotoResources
import SwiftSignalKit
import TelegramCore
import MusicAlbumArtResources
import UniversalMediaPlayer

func ggMusicCover(context: AccountContext, item: GGMusicPlaybackItem, thumbnail: Bool = false) -> Signal<UIImage?, NoError> {
    let edge: CGFloat = thumbnail ? 256 : 640
    let size = CGSize(width: edge, height: edge)
    let stored: Signal<UIImage?, NoError> = item.track.message == nil || item.reference != nil
        ? GGMusicArtwork.storedImage(item.track, context: context, size: size) : .single(nil)
    return stored |> mapToSignal { image in
        if let image { return .single(image) }
        return ggMusicUncachedCover(context: context, item: item, thumbnail: thumbnail)
    }
}

private func ggMusicUncachedCover(context: AccountContext, item: GGMusicPlaybackItem, thumbnail: Bool,
                                  preferService: Bool = false) -> Signal<UIImage?, NoError> {
    let edge: CGFloat = thumbnail ? 256 : 640
    let size = CGSize(width: edge, height: edge)
    if let data = item.albumArt?.resolvedImageData,
       let image = decodeUntrustedImage(data, fittingPixelSize: size) {
        return .single(UIImage(cgImage: image))
    }
    let channelAvatar = GGMusicArtwork.channelAvatar(item.track, context: context, size: size, thumbnail: thumbnail)
    let embedded = item.reference != nil ? GGMusicArtwork.embeddedImage(item.track, context: context, size: size) : .single(nil)
    let fromEngine: Signal<UIImage?, NoError>
    if let reference = item.reference {
        let albumArt = item.albumArt ?? GGMusicArtwork.defaultAlbumArt(for: item.track, reference: reference)
        fromEngine = playerAlbumArt(engine: context.engine, fileReference: reference, albumArt: albumArt, thumbnail: thumbnail, drawPlaceholderWhenEmpty: false)
        |> map { generator in
            let arguments = TransformImageArguments(corners: ImageCorners(), imageSize: size, boundingSize: size, intrinsicInsets: .zero)
            return generator(arguments)?.generateImage()
        }
        |> distinctUntilChanged
    } else {
        fromEngine = .single(nil)
    }
    let local = combineLatest(.single(nil) |> then(embedded), .single(nil) |> then(fromEngine), .single(nil) |> then(channelAvatar))
        |> map { embedded, engine, channel in embedded ?? engine ?? channel }
        |> distinctUntilChanged
    let service: Signal<UIImage?, NoError>
    if let url = item.track.artworkURL.flatMap(GGMusicArtwork.allowedURL) {
        service = GGMusicArtwork.serviceImage(url)
    } else {
        service = GGMusicArtwork.discoveredServiceImage(item.track)
    }
    let hasService = item.track.serviceURL != nil || item.track.artworkURL != nil
    if preferService {
        // An embedded cover takes precedence over an avatar when saving audio.
        let preferredLocal = embedded
        |> timeout(4.0, queue: Queue.concurrentDefaultQueue(), alternate: .single(nil))
        |> then(.single(nil))
        |> take(1)
        |> mapToSignal { image -> Signal<UIImage?, NoError> in
            if let image { return .single(image) }
            return combineLatest(.single(nil) |> then(fromEngine), .single(nil) |> then(channelAvatar))
            |> map { engine, channel in engine ?? channel }
        }
        if hasService {
            return service
            |> timeout(8.0, queue: Queue.concurrentDefaultQueue(), alternate: .single(nil))
            |> then(.single(nil))
            |> take(1)
            |> mapToSignal { image in
                if let image { return .single(image) }
                return preferredLocal
            }
        }
        return preferredLocal
        |> filter { $0 != nil }
        |> take(1)
        |> timeout(8.0, queue: Queue.concurrentDefaultQueue(), alternate: .single(nil))
        |> then(.single(nil))
        |> take(1)
        |> mapToSignal { image in
            if let image { return .single(image) }
            return service
        }
    }
    // Local/embedded art and the cached channel avatar are usable immediately,
    // even if a service artwork request cannot complete without the internet.
    return combineLatest(.single(nil) |> then(service), local)
        |> map { remote, local in hasService ? (remote ?? local) : (local ?? remote) }
        |> distinctUntilChanged
}

enum GGMusicArtwork {
    private static let artworkIO = Queue(name: "GGMusicArtworkIO", qos: .utility)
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

    static func storedImage(_ track: GGMusicTrack, context: AccountContext, size: CGSize) -> Signal<UIImage?, NoError> {
        guard track.externalURL == nil else { return .single(nil) }
        let directory = GGMusicLibrary.directory(context)
        let signal = Signal<UIImage?, NoError> { subscriber in
            self.artworkIO.async {
                let audio = directory.appendingPathComponent(GGMusicLibrary.offlineFileName(track))
                let image = GGMusicOfflineArtwork.read(forAudio: audio).flatMap { data in
                    decodeUntrustedImage(data, fittingPixelSize: size).map { UIImage(cgImage: $0) }
                }
                subscriber.putNext(image)
                subscriber.putCompletion()
            }
            return EmptyDisposable
        }
        return signal |> deliverOnMainQueue
    }

    static func embeddedImage(_ track: GGMusicTrack, context: AccountContext, size: CGSize) -> Signal<UIImage?, NoError> {
        guard track.externalURL == nil else { return .single(nil) }
        let directory = GGMusicLibrary.directory(context)
        return Signal { subscriber in
            let task = Task.detached(priority: .utility) {
                let audio = directory.appendingPathComponent(GGMusicLibrary.offlineFileName(track))
                guard GGMusicLibrary.isOffline(track, directory: directory),
                      let resourceLease = MediaPlayerResourceFile.acquire(path: audio.path) else {
                    subscriber.putNext(nil)
                    subscriber.putCompletion()
                    return
                }
                defer { resourceLease.release() }
                let asset = AVURLAsset(url: audio, options: [AVURLAssetReferenceRestrictionsKey: NSNumber(value: AVAssetReferenceRestrictions.forbidAll.rawValue)])
                let metadata = (try? await asset.load(.commonMetadata)) ?? []
                let artwork = AVMetadataItem.metadataItems(from: metadata, filteredByIdentifier: .commonIdentifierArtwork).first
                let data = try? await artwork?.load(.dataValue)
                let image = data.flatMap { data -> UIImage? in
                    guard data.count <= 8 * 1024 * 1024, let image = decodeUntrustedImage(data, fittingPixelSize: size) else { return nil }
                    return UIImage(cgImage: image)
                }
                guard !Task.isCancelled else { return }
                subscriber.putNext(image)
                subscriber.putCompletion()
            }
            return ActionDisposable { task.cancel() }
        }
    }

    static func cacheOfflineCover(_ track: GGMusicTrack, context: AccountContext, reference: FileMediaReference? = nil,
                                  lease: GGMusicFileLease? = nil) -> Signal<Bool, NoError> {
        let size = CGSize(width: 640, height: 640)
        let audio = GGMusicLibrary.offlineURL(track, context: context)
        let signal = self.storedImage(track, context: context, size: size) |> mapToSignal { stored in
            if stored != nil { return .single(true) }
            let referenceSignal = reference.map { Signal<FileMediaReference?, NoError>.single($0) }
                ?? GGMusicLibrary.artworkReference(track, context: context)
            return referenceSignal
            |> then(.single(nil))
            |> take(1)
            |> mapToSignal { reference -> Signal<UIImage?, NoError> in
                guard track.message == nil || reference != nil else { return .single(nil) }
                return ggMusicUncachedCover(context: context, item: GGMusicPlaybackItem(track: track, reference: reference), thumbnail: false, preferService: true)
            }
            |> filter { $0 != nil }
            |> take(1)
            |> timeout(18.0, queue: Queue.concurrentDefaultQueue(), alternate: .single(nil))
            |> then(.single(nil))
            |> take(1)
            |> mapToSignal { image -> Signal<Bool, NoError> in
                guard let image else { return .single(false) }
                return Signal { subscriber in
                    self.artworkIO.async {
                        guard let data = image.jpegData(compressionQuality: 0.88), !data.isEmpty else {
                            subscriber.putNext(false)
                            subscriber.putCompletion()
                            return
                        }
                        GGMusicDownloads.io.async {
                            subscriber.putNext(GGMusicOfflineArtwork.write(data, forAudio: audio, lease: lease))
                            subscriber.putCompletion()
                        }
                    }
                    return EmptyDisposable
                }
            }
        }
        return signal |> timeout(25.0, queue: Queue.concurrentDefaultQueue(), alternate: .single(false)) |> take(1)
    }

    /// Populate covers for audio saved by older versions, with a small number
    /// of concurrent lookups and no disk scanning on the main queue.
    static func backfillOfflineCovers(_ tracks: [GGMusicTrack], context: AccountContext) -> Signal<Bool, NoError> {
        let directory = GGMusicLibrary.directory(context)
        let scan = Signal<[GGMusicTrack], NoError> { subscriber in
            self.artworkIO.async {
                var seen = Set<GGMusicTrack>()
                let missing = tracks.filter { track in
                    guard seen.insert(track).inserted, GGMusicLibrary.isOffline(track, directory: directory) else { return false }
                    let audio = directory.appendingPathComponent(GGMusicLibrary.offlineFileName(track))
                    return !GGMusicOfflineArtwork.hasCover(forAudio: audio)
                }
                subscriber.putNext(missing)
                subscriber.putCompletion()
            }
            return EmptyDisposable
        }
        return scan |> mapToSignal { tracks -> Signal<Bool, NoError> in
            return Signal { subscriber in
                let cancelled = Atomic(value: false)
                let request = MetaDisposable()
                func next(_ offset: Int) {
                    guard !cancelled.with({ $0 }) else { return }
                    let batch = tracks.dropFirst(offset).prefix(3)
                    guard !batch.isEmpty else { subscriber.putCompletion(); return }
                    let current = MetaDisposable()
                    request.set(current)
                    current.set((combineLatest(batch.map { self.cacheOfflineCover($0, context: context) })
                    |> take(1)
                    |> deliverOnMainQueue).start(next: { results in
                        guard !cancelled.with({ $0 }) else { return }
                        subscriber.putNext(results.allSatisfy { $0 })
                        Queue.mainQueue().justDispatch { next(offset + batch.count) }
                    }))
                }
                Queue.mainQueue().async { next(0) }
                return ActionDisposable {
                    let _ = cancelled.swap(true)
                    request.dispose()
                }
            }
        }
    }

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

    /// Carry actual image bytes with the playback item. This does not depend on
    /// a second MediaBox write, fetch or an external album-art resource ID.
    static func resolvedPlaybackAlbumArt(_ data: Data, track: GGMusicTrack, reference: FileMediaReference) -> SharedMediaPlaybackAlbumArt {
        let title = track.title.isEmpty ? "FlashGram" : track.title
        let performerKey = "\(track.performer.isEmpty ? "FlashGram" : track.performer)#\(track.id)"
        return SharedMediaPlaybackAlbumArt(
            thumbnailResource: ExternalMusicAlbumArtResource(file: reference, title: title, performer: performerKey, isThumbnail: true),
            fullSizeResource: ExternalMusicAlbumArtResource(file: reference, title: title, performer: performerKey, isThumbnail: false),
            resolvedImageData: data
        )
    }

    static func playbackAlbumArt(_ track: GGMusicTrack, reference: FileMediaReference, context: AccountContext) -> Signal<SharedMediaPlaybackAlbumArt?, NoError> {
        let cacheKey = "\(context.account.id.gg):\(track.sourceKey)" as NSString
        if let cached = self.encodedDataCache.object(forKey: cacheKey) as Data? {
            return .single(self.resolvedPlaybackAlbumArt(cached, track: track, reference: reference))
        }
        let probeItem = GGMusicPlaybackItem(track: track, reference: reference, albumArt: self.defaultAlbumArt(for: track, reference: reference))
        return ggMusicCover(context: context, item: probeItem, thumbnail: false)
        |> filter { $0 != nil }
        |> take(1)
        |> timeout(20.0, queue: Queue.concurrentDefaultQueue(), alternate: .single(nil))
        |> then(.single(nil))
        |> take(1)
        |> deliverOn(Queue.concurrentDefaultQueue())
        |> map { image -> SharedMediaPlaybackAlbumArt? in
            guard let image, let data = image.jpegData(compressionQuality: 0.90), !data.isEmpty else {
                return self.defaultAlbumArt(for: track, reference: reference)
            }
            self.encodedDataCache.setObject(data as NSData, forKey: cacheKey, cost: data.count)
            return self.resolvedPlaybackAlbumArt(data, track: track, reference: reference)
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
                    return allowed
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
                return allowed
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
        let upgraded = self.upgradedURL(url)
        return self.fetchImage(upgraded)
        |> mapToSignal { image -> Signal<UIImage?, NoError> in
            if let image { return .single(image) }
            guard upgraded != url else { return .single(nil) }
            return self.fetchImage(url)
        }
    }

    private static func fetchImage(_ url: URL) -> Signal<UIImage?, NoError> {
        if let cached = self.cache.object(forKey: url as NSURL) { return .single(cached) }
        return GGNetwork.shared.fetch(GGNetworkRequest(url: url, maxBytes: 2 * 1024 * 1024, allowedHosts: self.hosts))
        |> map { response -> UIImage? in
            guard let data = response.data,
                  var image = decodeUntrustedImage(data, fittingPixelSize: CGSize(width: 640, height: 640)) else { return nil }
            // YouTube's ordinary thumbnail is a wide frame with black bars above and below: the cover is the middle of the frame.
            if url.host == "i.ytimg.com", image.width * 3 == image.height * 4 {
                let side = image.height * 3 / 4
                image = image.cropping(to: CGRect(x: (image.width - side) / 2, y: (image.height - side) / 2, width: side, height: side)) ?? image
            }
            let result = UIImage(cgImage: image)
            self.cache.setObject(result, forKey: url as NSURL, cost: image.bytesPerRow * image.height)
            return result
        }
        |> `catch` { _ -> Signal<UIImage?, NoError> in .single(nil) }
        |> timeout(8.0, queue: Queue.concurrentDefaultQueue(), alternate: .single(nil))
        |> then(.single(nil))
        |> take(1)
    }
}

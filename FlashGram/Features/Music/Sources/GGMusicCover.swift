import UIKit
import Display
import AccountContext
import GGCore
import PhotoResources
import SwiftSignalKit
import TelegramCore

func ggMusicCover(engine: TelegramEngine, item: GGMusicPlaybackItem, thumbnail: Bool = false) -> Signal<UIImage?, NoError> {
    guard let reference = item.reference else { return .single(nil) }
    return playerAlbumArt(engine: engine, fileReference: reference, albumArt: nil, thumbnail: thumbnail, drawPlaceholderWhenEmpty: false)
    |> map { generator in
        let size = CGSize(width: 320, height: 320)
        let arguments = TransformImageArguments(corners: ImageCorners(), imageSize: size, boundingSize: size, intrinsicInsets: .zero)
        return generator(arguments)?.generateImage()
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

    static func image(_ track: GGMusicTrack, context: AccountContext) -> Signal<UIImage?, NoError> {
        if let url = track.artworkURL.flatMap(Self.allowedURL) {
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
        return GGMusicLibrary.artworkReference(track, context: context)
        |> mapToSignal { reference in
            let item = GGMusicPlaybackItem(track: track, reference: reference)
            return ggMusicCover(engine: context.engine, item: item, thumbnail: true)
        }
    }
}

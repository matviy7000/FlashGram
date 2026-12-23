import Foundation
import ImageIO
import SwiftUI
import UIKit

/// Pictures decoded away from the main thread, at the size they are shown, and kept while there is room.
enum F1Pictures {
    private static let cache: NSCache<NSString, UIImage> = {
        let cache = NSCache<NSString, UIImage>()
        cache.totalCostLimit = 72 * 1024 * 1024
        return cache
    }()

    static func cached(_ key: String) -> UIImage? {
        return self.cache.object(forKey: key as NSString)
    }

    static func store(_ picture: CGImage, for key: String) -> UIImage {
        let image = UIImage(cgImage: picture)
        self.cache.setObject(image, forKey: key as NSString, cost: picture.bytesPerRow * picture.height)
        return image
    }

    /// Decodes at once, on the calling thread, at no more than `side` pixels.
    static func decode(_ source: CGImageSource?, side: Int) -> CGImage? {
        guard let source else { return nil }
        let size = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        let longest = max(size?[kCGImagePropertyPixelWidth] as? Int ?? 0, size?[kCGImagePropertyPixelHeight] as? Int ?? 0)
        if longest > side || (size?[kCGImagePropertyOrientation] as? Int ?? 1) != 1 {
            return CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: side, kCGImageSourceShouldCacheImmediately: true
            ] as CFDictionary)
        }
        return CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary)
    }

    /// A picture that came from the network or from a file already read.
    static func image(_ data: Data, key: String, side: Int) async -> UIImage? {
        let key = "\(key)@\(side)"
        if let cached = self.cached(key) { return cached }
        return await Task.detached(priority: .userInitiated) {
            self.decode(CGImageSourceCreateWithData(data as CFData, nil), side: side).map { self.store($0, for: key) }
        }.value
    }

    /// A picture of the app bundle.
    static func bundled(_ name: String, side: Int) async -> UIImage? {
        let key = "\(name)@\(side)"
        if let cached = self.cached(key) { return cached }
        return await Task.detached(priority: .userInitiated) {
            F1CarLibrary.picture(name, side: side).map { self.store($0, for: key) }
        }.value
    }
}

/// A bundled picture that fades in once it is decoded.
struct F1BundledPicture: View {
    let name: String
    let side: Int
    @State private var image: UIImage?

    var body: some View {
        ZStack {
            Color.clear
            if let image = self.image ?? F1Pictures.cached("\(self.name)@\(self.side)") {
                Image(uiImage: image).resizable().scaledToFit().transition(.opacity)
            }
        }
        .accessibilityHidden(true)
        .task(id: self.name) {
            self.image = F1Pictures.cached("\(self.name)@\(self.side)")
            guard self.image == nil else { return }
            let loaded = await F1Pictures.bundled(self.name, side: self.side)
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.2)) { self.image = loaded }
        }
    }
}

import Foundation
import UIKit
import ImageIO

/// Imported masks keep static, upright PNGs, not arbitrary compressed files for the renderer to decode.
enum GGMaskAssetDecoding {
    static let maximumSourcePixels = 4096 * 4096
    static let maximumPixelSize = 2048

    static func normalizedPNG(_ data: Data) -> Data? {
        guard !data.isEmpty,
            let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
            CGImageSourceGetCount(source) == 1,
            let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
            let width = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue,
            let height = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue,
            width > 0, height > 0 else {
            return nil
        }
        let (pixels, overflow) = width.multipliedReportingOverflow(by: height)
        guard !overflow, pixels <= GGMaskAssetDecoding.maximumSourcePixels else {
            return nil
        }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: GGMaskAssetDecoding.maximumPixelSize
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
            image.width <= GGMaskAssetDecoding.maximumPixelSize, image.height <= GGMaskAssetDecoding.maximumPixelSize else {
            return nil
        }
        return UIImage(cgImage: image).pngData()
    }
}

import Foundation
import ImageIO
import SwiftUI
import UIKit

/// The 3D cars and their rendered pictures in the app bundle, prepared by Tools/CarPacker.
enum F1CarLibrary {
    struct Car: Identifiable, Hashable {
        let id: String
        let team: String
        let chassis: String
    }

    /// A fixed order, so that the garage gives no hint of the standings.
    static let cars = [
        Car(id: "mclaren", team: "McLaren", chassis: "MCL40"), Car(id: "ferrari", team: "Ferrari", chassis: "SF-26"),
        Car(id: "red_bull", team: "Red Bull Racing", chassis: "RB22"), Car(id: "mercedes", team: "Mercedes", chassis: "W17"),
        Car(id: "aston_martin", team: "Aston Martin", chassis: "AMR26"), Car(id: "williams", team: "Williams", chassis: "FW48"),
        Car(id: "alpine", team: "Alpine", chassis: "A526"), Car(id: "haas", team: "Haas", chassis: "VF-26"),
        Car(id: "rb", team: "Racing Bulls", chassis: "VCARB 03"), Car(id: "audi", team: "Audi", chassis: "R26"),
        Car(id: "cadillac", team: "Cadillac", chassis: "MAC-26")
    ]

    static func car(_ teamID: String?) -> Car? {
        let id: String
        switch teamID?.lowercased() {
        case "haas_f1": id = "haas"
        case "racing_bulls", "alphatauri": id = "rb"
        case "sauber", "kick_sauber": id = "audi"
        case "aston_martin_f1_team": id = "aston_martin"
        case let other?: id = other
        case nil: return nil
        }
        return self.cars.first { $0.id == id }
    }

    /// The car of a season, or nil when the model shows another year's.
    static func car(_ teamID: String?, year: Int) -> Car? {
        return year >= 2026 && teamID?.lowercased().hasSuffix("sauber") != true ? self.car(teamID) : nil
    }

    static func url(_ name: String) -> URL? {
        return Bundle.main.url(forResource: name, withExtension: nil) ?? Bundle.main.url(forResource: name, withExtension: nil, subdirectory: "F1Artwork")
    }

    /// Decodes at once, on the calling thread, at no more than `side` pixels.
    static func picture(_ name: String, side: Int) -> CGImage? {
        guard let url = self.url(name), let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let size = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        let longest = max(size?[kCGImagePropertyPixelWidth] as? Int ?? 0, size?[kCGImagePropertyPixelHeight] as? Int ?? 0)
        if longest > side {
            return CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: side, kCGImageSourceShouldCacheImmediately: true
            ] as CFDictionary)
        }
        return CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary)
    }

    private static let stills: NSCache<NSString, UIImage> = {
        let cache = NSCache<NSString, UIImage>()
        cache.totalCostLimit = 40 * 1024 * 1024
        return cache
    }()

    static func cachedStill(_ id: String, side: Int) -> UIImage? {
        return self.stills.object(forKey: "\(id)-\(side)" as NSString)
    }

    static func still(_ id: String, side: Int) -> UIImage? {
        if let cached = self.cachedStill(id, side: side) { return cached }
        guard let picture = self.picture("Formula1CarStill-\(id).heic", side: side) else { return nil }
        let image = UIImage(cgImage: picture)
        self.stills.setObject(image, forKey: "\(id)-\(side)" as NSString, cost: picture.bytesPerRow * picture.height)
        return image
    }

    /// Phones with little memory get half-size textures and no reflection.
    static let isRoomy = ProcessInfo.processInfo.physicalMemory > 5 * 1024 * 1024 * 1024

    /// Takes about a second: call it off the main thread.
    static func stage(_ id: String, isCancelled: () -> Bool) -> F1CarModel.Stage? {
        guard let url = self.url("Formula1Car-\(id).f1car"), let data = try? Data(contentsOf: url), let file = F1CarFile(packed: data), !isCancelled() else { return nil }
        let names = Array(Set(file.header.materials.compactMap(\.texture) + [file.header.shadow]))
        var pictures = [CGImage?](repeating: nil, count: names.count)
        let lock = NSLock(), side = self.isRoomy ? 4096 : 2048
        DispatchQueue.concurrentPerform(iterations: names.count) { index in
            let picture = self.picture(names[index], side: side)
            lock.lock()
            pictures[index] = picture
            lock.unlock()
        }
        guard !isCancelled() else { return nil }
        let found = Dictionary(uniqueKeysWithValues: zip(names, pictures))
        let stage = F1CarModel.stage(file) { found[$0] ?? nil }
        F1CarModel.addFloor(to: stage, reflective: self.isRoomy)
        return stage
    }
}

/// A rendered picture of a team's car on a transparent background, seen from the viewer's first angle.
struct F1CarStill: View {
    let id: String
    var side = 1000
    @State private var image: UIImage?

    /// Width over height of the pictures, and the camera's framing they share with the 3D view.
    static let aspect: CGFloat = 1.92

    var body: some View {
        ZStack {
            Color.clear
            if let image = self.image ?? F1CarLibrary.cachedStill(self.id, side: self.side) {
                Image(uiImage: image).resizable().scaledToFit().transition(.opacity)
            }
        }
        .aspectRatio(Self.aspect, contentMode: .fit)
        .accessibilityHidden(true)
        .task(id: self.id) {
            let id = self.id, side = self.side
            self.image = F1CarLibrary.cachedStill(id, side: side)
            guard self.image == nil else { return }
            let loaded = await Task.detached(priority: .userInitiated) { F1CarLibrary.still(id, side: side) }.value
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.2)) { self.image = loaded }
        }
    }
}

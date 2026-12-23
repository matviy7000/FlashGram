import Foundation
import GGFormula1Core
import ImageIO
import SwiftUI
import UIKit

/// The 3D cars and their rendered pictures in the app bundle, prepared by Tools/CarPacker.
enum F1CarLibrary {
    typealias Car = F1TeamCar

    static let cars = F1TeamCar.all

    static func car(_ teamID: String?) -> Car? { return F1TeamCar.car(teamID) }

    /// The car of a season, or nil when the model shows another year's.
    static func car(_ teamID: String?, year: Int) -> Car? {
        return year >= 2026 && teamID?.lowercased().hasSuffix("sauber") != true ? self.car(teamID) : nil
    }

    static func url(_ name: String) -> URL? {
        return Bundle.main.url(forResource: name, withExtension: nil) ?? Bundle.main.url(forResource: name, withExtension: nil, subdirectory: "F1Artwork")
    }

    /// Decodes at once, on the calling thread, at no more than `side` pixels.
    static func picture(_ name: String, side: Int) -> CGImage? {
        return self.url(name).flatMap { F1Pictures.decode(CGImageSourceCreateWithURL($0 as CFURL, nil), side: side) }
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

    /// Width over height of the pictures, and the camera's framing they share with the 3D view.
    static let aspect: CGFloat = 1.92

    var body: some View {
        F1BundledPicture(name: "Formula1CarStill-\(self.id).heic", side: self.side).aspectRatio(Self.aspect, contentMode: .fit)
    }
}

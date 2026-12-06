import Foundation

enum GGSigningLocations {
    static let worker = DispatchQueue(label: "org.flashgram.signing-storage", qos: .userInitiated)

    static func defaultRoot() throws -> URL {
        let support = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
        return support.appendingPathComponent("GGSigningManager", isDirectory: true)
    }
}

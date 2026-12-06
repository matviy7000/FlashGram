import Foundation

// Signature validity, the last signing job, and installation are independent facts.
// This first importer never manufactures a verified signature or an installation result.
enum GGSigningSignatureState: String, Codable {
    case unsigned, unknown, verified, invalid
}

enum GGSigningInstallationState: String, Codable {
    case unknown, notInstalled, installed
}

enum GGSigningDisplayStatus: String {
    case signed, expiringSoon, expired, unsigned, invalidProfile, signingFailed, notInstalled, unknown
}

enum GGSigningExpiryBand {
    case healthy, soon, urgent, expired, unknown

    static func value(expiry: Date?, now: Date) -> GGSigningExpiryBand {
        guard let expiry, expiry.timeIntervalSince1970.isFinite, now.timeIntervalSince1970.isFinite else { return .unknown }
        let remaining = expiry.timeIntervalSince(now)
        if remaining <= 0 { return .expired }
        if remaining < 86_400 { return .urgent }
        if remaining <= 3 * 86_400 { return .soon }
        return .healthy
    }
}

struct GGSigningProfileMetadata: Codable, Equatable {
    let uuid: String
    let name: String
    let teamIdentifiers: [String]
    // App Identifier Prefix is not necessarily the Team ID.
    let applicationIdentifierPrefixes: [String]
    let applicationIdentifier: String?
    let creationDate: Date
    let expirationDate: Date
    let developerCertificateSHA256: [String]
    let deviceCount: Int
    // Parsed CMS payload only. No certificate-chain or CMS trust assertion is made.
    let cmsVerified: Bool
}

struct GGSigningMachOSlice: Codable, Equatable {
    let cpuType: UInt32
    let encrypted: Bool
    let hasCodeSignature: Bool
    let entitlementKeys: [String]
    let hasDEREntitlements: Bool
}

struct GGSigningBundleMetadata: Codable, Equatable, Identifiable {
    enum Kind: String, Codable { case application, appExtension, framework }
    var id: String { self.path }
    let path: String
    let kind: Kind
    let name: String
    let bundleIdentifier: String
    let version: String
    let build: String
    let executable: String
    let slices: [GGSigningMachOSlice]
    let profile: GGSigningProfileMetadata?
    let hasResourceSeal: Bool
    let iconPaths: [String]
}

struct GGSigningApplication: Codable, Equatable, Identifiable {
    let id: UUID
    let importedAt: Date
    let originalFilename: String
    let archiveBytes: UInt64
    let expandedBytes: UInt64
    let archiveSHA256: String
    let rootBundlePath: String
    let bundles: [GGSigningBundleMetadata]
    let dynamicLibraries: [GGSigningBinaryMetadata]
    let signature: GGSigningSignatureState
    let installation: GGSigningInstallationState
    let lastSignedAt: Date?

    var mainBundle: GGSigningBundleMetadata? {
        return self.bundles.first(where: { $0.path == self.rootBundlePath })
    }

    func displayStatus(now: Date) -> GGSigningDisplayStatus {
        if self.signature == .unsigned { return .unsigned }
        if self.signature == .invalid { return .invalidProfile }
        // A date found inside an untrusted profile never changes Unknown into Signed/Expired.
        guard self.signature == .verified, let main = self.mainBundle,
              main.profile?.cmsVerified == true else { return .unknown }
        switch GGSigningExpiryBand.value(expiry: main.profile?.expirationDate, now: now) {
        case .expired: return .expired
        case .soon, .urgent: return .expiringSoon
        case .healthy: return .signed
        case .unknown: return .unknown
        }
    }
}

struct GGSigningBinaryMetadata: Codable, Equatable, Identifiable {
    var id: String { self.path }
    let path: String
    let slices: [GGSigningMachOSlice]
}

enum GGSigningError: String, Error {
    case invalidArchive, unsafePath, duplicatePath, archiveLimit, unsupportedArchive
    case corruptEntry, invalidApplication, malformedMachO, malformedProfile
    case insufficientSpace, cancelled, storage, corruptLibrary, duplicateApplication
}

/// Checked from the worker and the UI; cancellation cannot become a successful import.
final class GGSigningCancellation: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false

    func cancel() {
        self.lock.lock()
        self.cancelled = true
        self.lock.unlock()
    }

    func check() throws {
        self.lock.lock()
        let value = self.cancelled
        self.lock.unlock()
        if value { throw GGSigningError.cancelled }
    }
}

import Foundation
import LocalAuthentication

/// GHOST: the passcode on a Mac (`build-system/FlashGramMac.py`). A Catalyst app has only the keychain that needs an Apple-issued
/// signature, and an app packed on the Mac itself has none: every request ends with `errSecMissingEntitlement`. The items lie
/// beside the database, whose key is kept in a file of the same folder too, readable by this user only.
@available(macOS 10.15, *)
final class GGPasscodeFileStorage: PasscodeStorage {
    static let isNeeded: Bool = ProcessInfo.processInfo.isMacCatalystApp

    private let directory: URL?

    init(directory: URL? = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
        .appendingPathComponent("FlashGram", isDirectory: true).appendingPathComponent("passcode", isDirectory: true)) {
        self.directory = directory
    }

    private func url(_ account: String) throws -> URL {
        guard let directory = self.directory, !account.isEmpty else { throw PasscodeError.unavailable }
        // Account names contain identifiers: only their bytes make up the file's name.
        return directory.appendingPathComponent(Data(account.utf8).map { String(format: "%02x", $0) }.joined())
    }

    func read(_ account: String, context: LAContext?) throws -> Data? {
        let url = try self.url(account)
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        guard let data = try? Data(contentsOf: url) else { throw PasscodeError.unavailable }
        return data
    }

    func write(_ data: Data, account: String, biometric: Bool) throws {
        // A file cannot be bound to a fingerprint.
        guard !biometric else { throw PasscodeError.biometricsUnavailable }
        let url = try self.url(account)
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            try data.write(to: url, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        } catch {
            throw PasscodeError.unavailable
        }
    }

    func remove(_ account: String) throws {
        let url = try self.url(account)
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        do { try FileManager.default.removeItem(at: url) } catch { throw PasscodeError.unavailable }
    }
}

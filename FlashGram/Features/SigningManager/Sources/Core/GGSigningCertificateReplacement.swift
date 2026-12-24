import Foundation

/// Another installer signed FlashGram with a certificate whose key this phone does not have, and Apple
/// issues no second one. The user may let FlashGram replace that certificate with its own. From the moment
/// the old one is revoked until FlashGram is installed again, iOS may refuse to open it, so both the
/// unfinished replacement and the installation that asked for it are remembered across launches.
enum GGSigningCertificateReplacement {
    struct Installation: Codable, Equatable, Sendable {
        let id: UUID
        let requestedAt: Date
    }

    private static let startedKey = "flashgram.signing.certificateReplacement.started"
    private static let installationKey = "flashgram.signing.certificateReplacement.installation"
    static let installationLifetime: TimeInterval = 24 * 3_600

    /// Set right before Apple is asked to revoke the certificate.
    static func begin(at date: Date = Date(), defaults: UserDefaults = .standard) {
        defaults.set(date, forKey: self.startedKey)
    }

    /// The certificate turned out to be still there, or FlashGram has been signed with its own one.
    static func end(defaults: UserDefaults = .standard) {
        defaults.removeObject(forKey: self.startedKey)
    }

    static func started(defaults: UserDefaults = .standard) -> Date? {
        return defaults.object(forKey: self.startedKey) as? Date
    }

    /// The date the replacement began, if the running copy still carries the certificate of the other installer.
    static func unfinished(installedCertificates: [String], ownCertificates: [String],
                           defaults: UserDefaults = .standard) -> Date? {
        guard let started = self.started(defaults: defaults) else { return nil }
        guard Set(installedCertificates).isDisjoint(with: ownCertificates) else {
            self.end(defaults: defaults)
            return nil
        }
        return started
    }

    static func remember(_ installation: Installation?, defaults: UserDefaults = .standard) {
        guard let installation, let data = try? JSONEncoder().encode(installation) else {
            defaults.removeObject(forKey: self.installationKey)
            return
        }
        defaults.set(data, forKey: self.installationKey)
    }

    /// The application that waits for FlashGram. A request nobody finished within a day is dropped.
    static func installation(now: Date = Date(), defaults: UserDefaults = .standard) -> Installation? {
        guard let data = defaults.data(forKey: self.installationKey) else { return nil }
        guard let installation = try? JSONDecoder().decode(Installation.self, from: data),
              abs(now.timeIntervalSince(installation.requestedAt)) < self.installationLifetime else {
            defaults.removeObject(forKey: self.installationKey)
            return nil
        }
        return installation
    }
}

import BackgroundTasks
import Foundation
import GGCore
import SwiftUI
import UIKit

@MainActor
final class GGSigningAutomaticRenewal: ObservableObject {
    static let shared = GGSigningAutomaticRenewal()
    static let didRenew = Notification.Name("GGSigningAutomaticRenewalDidRenew")
    private static let preferenceKey = "flashgram.signing.automaticRenewal"

    @Published private(set) var enabled = UserDefaults.standard.object(forKey: GGSigningAutomaticRenewal.preferenceKey) as? Bool ?? true
    @Published private(set) var isRenewing = false
    @Published private(set) var lastFailure: String? = UserDefaults.standard.string(forKey: "flashgram.signing.renewalFailure")
    private(set) var supported = false
    private var registered = false
    private var identifier: String?
    private var cancellation: GGSigningCancellation?
    private var backgroundTask: BGTask?
    private var nextForegroundAttempt = Date.distantPast
    private var foregroundObservation: NSObjectProtocol?
    private var unlockedObservation: NSObjectProtocol?
    private var foregroundTimer: Timer?

    func register() {
        guard !self.registered else { return }
        self.registered = true
        self.supported = GGSigningOnDeviceInstaller.isAvailable
        guard self.supported else { return }
        let identifiers = Bundle.main.object(forInfoDictionaryKey: "BGTaskSchedulerPermittedIdentifiers") as? [String] ?? []
        let modes = Bundle.main.object(forInfoDictionaryKey: "UIBackgroundModes") as? [String] ?? []
        if modes.contains("processing"), let identifier = identifiers.first(where: { $0.hasSuffix(".signing-renewal") }) {
            let registered = BGTaskScheduler.shared.register(forTaskWithIdentifier: identifier, using: .main) { task in
                MainActor.assumeIsolated {
                    Self.shared.schedule(after: 12 * 3_600)
                    Self.shared.renew(task: task)
                }
            }
            if registered { self.identifier = identifier }
        }
        self.foregroundObservation = NotificationCenter.default.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { Self.shared.renew() }
        }
        self.unlockedObservation = NotificationCenter.default.addObserver(forName: UIApplication.protectedDataDidBecomeAvailableNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated {
                if UIApplication.shared.applicationState == .active { Self.shared.renew() }
            }
        }
        self.foregroundTimer = Timer.scheduledTimer(withTimeInterval: 15 * 60, repeats: true) { _ in
            Task { @MainActor in
                if UIApplication.shared.applicationState == .active { Self.shared.renew() }
            }
        }
        self.schedule(after: 12 * 3_600)
    }

    func setEnabled(_ enabled: Bool) {
        guard self.supported, self.enabled != enabled else { return }
        self.enabled = enabled
        UserDefaults.standard.set(enabled, forKey: Self.preferenceKey)
        if enabled {
            self.materialsDidChange()
        } else {
            self.cancellation?.cancel()
            if let identifier = self.identifier { BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: identifier) }
        }
    }

    func materialsDidChange() {
        self.nextForegroundAttempt = .distantPast
        self.schedule(after: 15 * 60)
        if UIApplication.shared.applicationState == .active { self.renew() }
    }

    func pauseForManualSigning() {
        self.cancellation?.cancel()
    }

    private func schedule(after interval: TimeInterval) {
        guard self.supported, self.enabled, let identifier = self.identifier else { return }
        let request = BGProcessingTaskRequest(identifier: identifier)
        request.requiresNetworkConnectivity = true
        request.earliestBeginDate = Date().addingTimeInterval(interval)
        try? BGTaskScheduler.shared.submit(request)
    }

    func retry() {
        self.nextForegroundAttempt = .distantPast
        self.renew(ignoreManager: true)
    }

    private func renew(task: BGTask? = nil, ignoreManager: Bool = false) {
        // A replaced certificate and the application waiting for it are finished even without automatic renewal.
        let unfinished = GGSigningCertificateReplacement.started() != nil || GGSigningCertificateReplacement.installation() != nil
        let renewExpiring = self.enabled
        guard renewExpiring || unfinished, self.supported, self.cancellation == nil, !GGSigningViewModel.shared.isBusy,
              (ignoreManager || !GGSigningManagerModule.isPresentingManager), UIApplication.shared.isProtectedDataAvailable else {
            task?.setTaskCompleted(success: false)
            return
        }
        if task == nil {
            guard Date() >= self.nextForegroundAttempt else { return }
            self.nextForegroundAttempt = Date().addingTimeInterval(30 * 60)
        }

        let cancellation = GGSigningCancellation()
        self.cancellation = cancellation
        self.isRenewing = true
        self.backgroundTask = task
        let deviceName = UIDevice.current.name
        let isIPad = UIDevice.current.userInterfaceIdiom == .pad
        let currentApp = GGSigningSelfApplication(bundle: .main)
        task?.expirationHandler = { cancellation.cancel() }

        Task { @MainActor [weak self] in
            let outcome = await Self.performRenewal(
                currentApplication: currentApp,
                renewExpiring: renewExpiring,
                deviceName: deviceName,
                isIPad: isIPad,
                cancellation: cancellation
            )
            guard let self else { return }
            self.cancellation = nil
            self.isRenewing = false
            let activeTask = self.backgroundTask
            self.backgroundTask = nil
            activeTask?.expirationHandler = nil
            let finished = outcome.failure == nil && (try? cancellation.check()) != nil
            activeTask?.setTaskCompleted(success: finished)
            if outcome.renewed {
                NotificationCenter.default.post(name: Self.didRenew, object: nil)
            }
            if (try? cancellation.check()) != nil {
                self.lastFailure = outcome.failure
                UserDefaults.standard.set(outcome.failure, forKey: "flashgram.signing.renewalFailure")
            }
            if outcome.failure != nil { self.schedule(after: 15 * 60) }
        }
    }

    private struct Candidate: Sendable {
        let id: UUID
        let name: String
        let expiry: Date
        let bundleIdentifier: String?
        let current: Bool
        let preserveIdentity: Bool
        let revisionExpiry: Date?
        // Signed before the certificate was replaced, whatever its profile says.
        let outdated: Bool
    }

    private struct Preparation: Sendable {
        let device: String
        let root: URL
        let candidates: [Candidate]
        let waiting: (id: UUID, name: String)?
    }

    nonisolated private static func errorText(_ error: Error) -> String {
        if error is GGSigningOnDeviceInstaller.Failure { return GGSigningUI.deviceErrorText(error, pairing: false) }
        return GGSigningUI.localSigningErrorText(error)
    }

    /// Signs and installs what waited for FlashGram to get its own certificate.
    nonisolated private static func installWaiting(id: UUID, prep: Preparation, deviceName: String, isIPad: Bool,
                                                   cancellation: GGSigningCancellation) async throws {
        for refresh in [false, true] {
            _ = try await GGSigningProvisioner.signWithRecovery(id: id, materialsRoot: prep.root, deviceUDID: prep.device,
                deviceName: deviceName, isIPad: isIPad, laterThan: nil, preservingInstalledIdentity: false,
                cancellation: cancellation, refreshRejectedSignature: refresh, progress: { _ in })
            do {
                try await GGSigningProvisioner.onWorker {
                    try GGSigningOnDeviceInstaller.installLibraryRevision(id: id, storage: GGSigningStorage(root: prep.root),
                                                                          cancellation: cancellation)
                }
                return
            } catch GGSigningOnDeviceInstaller.Failure.signatureRejected where !refresh {
                continue
            }
        }
    }

    nonisolated private static func performRenewal(currentApplication: GGSigningSelfApplication?,
                                                   renewExpiring: Bool,
                                                   deviceName: String,
                                                   isIPad: Bool,
                                                   cancellation: GGSigningCancellation) async -> (renewed: Bool, failure: String?) {
        do {
            let prep = try await GGSigningProvisioner.onWorker { () -> Preparation? in
                guard let pairing = try GGSigningOnDeviceInstaller.loadPairing(),
                      let device = GGSigningOnDeviceInstaller.deviceIdentifier(from: pairing) else { return nil }
                let root = try GGSigningStorage.defaultRoot()
                let storage = GGSigningStorage(root: root)
                if !FileManager.default.fileExists(atPath: root.appendingPathComponent("Applications").path) { try storage.prepare() }
                let deadline = Date().addingTimeInterval(48 * 3_600)
                var replaced: Date?
                if let current = currentApplication, GGSigningCertificateReplacement.started() != nil {
                    let own = try GGSigningKeychain().list().map(\.id)
                    replaced = GGSigningCertificateReplacement.unfinished(installedCertificates: current.certificateSHA256, ownCertificates: own)
                }
                if let current = currentApplication {
                    // This copy was updated from an IPA of the library, which has done its work.
                    for app in try storage.load() where current.isUpdated(by: app) && current.hasSameVersion(as: app) {
                        guard try storage.localRevision(id: app.id)?.bundleIdentifier == current.bundleIdentifier else { continue }
                        try? storage.remove(id: app.id)
                    }
                }
                var currentID: UUID?
                if let current = currentApplication, let expiry = current.expiresAt,
                   replaced != nil || (renewExpiring && expiry <= deadline) {
                    let existing = try storage.load().first {
                        $0.originalFilename == GGSigningSelfApplication.archiveName && current.matches($0)
                            && $0.mainBundle?.profile?.expirationDate == expiry
                    }
                    let imported = try existing ?? storage.importInstalledApplication(current, cancellation: cancellation, progress: { _ in })
                    currentID = imported.id
                }
                var candidates: [Candidate] = []
                let library = try storage.load()
                var receipts: [UUID: GGSigningInstallationReceipt] = [:]
                var revisions: [UUID: GGSigningLocalRevision] = [:]
                for app in library {
                    receipts[app.id] = try? storage.installationReceipt(id: app.id)
                    revisions[app.id] = try? storage.localRevision(id: app.id)
                }
                let outlived = GGSigningInstallationReceipt.replaced(receipts: receipts, revisions: revisions, on: device)
                for app in library {
                    try cancellation.check()
                    let isCurrent = app.id == currentID
                    if !isCurrent, outlived.contains(app.id) { continue }
                    if !isCurrent, !renewExpiring || app.originalFilename == GGSigningSelfApplication.archiveName { continue }
                    let revision = revisions[app.id]
                    let matchingReceipt = receipts[app.id].flatMap { $0.isFor(device) ? $0 : nil }
                    // Before receipts existed, renewal could produce a newer library copy without installing it.
                    // Check the device if an earlier recorded signing event may still be installed.
                    let legacyExpiry = revision?.events.map(\.expiresAt).min()
                    let expiry = isCurrent ? currentApplication?.expiresAt : (matchingReceipt?.expiresAt ?? legacyExpiry)
                    guard let expiry, expiry <= deadline || (isCurrent && replaced != nil) else { continue }
                    let bundle = matchingReceipt?.bundleIdentifier ?? revision?.bundleIdentifier ?? app.mainBundle?.bundleIdentifier
                    // An IPA of another FlashGram version must never be installed over this copy by itself.
                    if !isCurrent, let current = currentApplication, bundle == current.bundleIdentifier { continue }
                    let preserve = isCurrent
                    candidates.append(Candidate(id: app.id, name: app.mainBundle?.name ?? app.originalFilename,
                        expiry: expiry, bundleIdentifier: bundle, current: isCurrent, preserveIdentity: preserve,
                        revisionExpiry: revision?.expiresAt,
                        outdated: isCurrent && replaced.map { (revision?.signedAt ?? .distantPast) < $0 } ?? false))
                }
                // The application waits until FlashGram itself is signed with its own certificate.
                var waiting: (id: UUID, name: String)?
                if replaced == nil, let installation = GGSigningCertificateReplacement.installation() {
                    if let app = try storage.load().first(where: { $0.id == installation.id }) {
                        waiting = (app.id, app.mainBundle?.name ?? app.originalFilename)
                    } else {
                        GGSigningCertificateReplacement.remember(nil)
                    }
                }
                // Install FlashGram after all other copies, since replacing this app may terminate the process.
                // Without its certificate it goes first: iOS may refuse to open it at any moment.
                let currentFirst = replaced != nil
                return Preparation(device: device, root: root, candidates: candidates.sorted {
                    currentFirst ? ($0.current && !$1.current) : (!$0.current && $1.current)
                }, waiting: waiting)
            }
            guard let prep else { return (false, nil) }
            var renewed = false
            var failure: String?
            if let waiting = prep.waiting {
                do {
                    try await Self.installWaiting(id: waiting.id, prep: prep, deviceName: deviceName, isIPad: isIPad, cancellation: cancellation)
                    GGSigningCertificateReplacement.remember(nil)
                    renewed = true
                } catch {
                    try cancellation.check()
                    if error as? GGSigningProvisioningError == .currentApplicationCertificate {
                        // Another installer owns the certificate again. Only the user can decide to replace it.
                        GGSigningCertificateReplacement.remember(nil)
                    }
                    failure = waiting.name + " · " + Self.errorText(error)
                }
            }
            for candidate in prep.candidates {
                try cancellation.check()
                do {
                    var installed = candidate.current
                    if !installed, let bundle = candidate.bundleIdentifier {
                        do {
                            installed = try await GGSigningProvisioner.onWorker {
                                try GGSigningOnDeviceInstaller.isInstalled(bundleIdentifier: bundle, cancellation: cancellation)
                            }
                        } catch {
                            try cancellation.check()
                            if failure == nil { failure = candidate.name + " · " + Self.errorText(error) }
                        }
                    }
                    let libraryExpiry = candidate.revisionExpiry ?? .distantPast
                    let targetExpiry = installed ? candidate.expiry : libraryExpiry
                    let deadline = Date().addingTimeInterval(48 * 3600)
                    if !installed && libraryExpiry > deadline { continue }
                    if candidate.outdated || libraryExpiry <= max(targetExpiry, Date()) {
                        _ = try await GGSigningProvisioner.signWithRecovery(id: candidate.id, materialsRoot: prep.root,
                            deviceUDID: prep.device, deviceName: deviceName, isIPad: isIPad, laterThan: candidate.outdated ? nil : targetExpiry,
                            preservingInstalledIdentity: candidate.preserveIdentity, cancellation: cancellation, progress: { _ in })
                        renewed = true
                    }
                    guard installed else { continue }
                    let install: @Sendable () async throws -> Void = {
                        try await GGSigningProvisioner.onWorker {
                            // The same pairing must still be selected when the installation takes place.
                            guard let pairing = try GGSigningOnDeviceInstaller.loadPairing(),
                                  GGSigningOnDeviceInstaller.deviceIdentifier(from: pairing)?.caseInsensitiveCompare(prep.device) == .orderedSame else { throw GGSigningOnDeviceInstaller.Failure.missingPairing }
                            try GGSigningOnDeviceInstaller.installLibraryRevision(id: candidate.id,
                                storage: GGSigningStorage(root: prep.root), cancellation: cancellation)
                        }
                    }
                    do {
                        try await install()
                    } catch GGSigningOnDeviceInstaller.Failure.signatureRejected {
                        _ = try await GGSigningProvisioner.signWithRecovery(id: candidate.id, materialsRoot: prep.root,
                            deviceUDID: prep.device, deviceName: deviceName, isIPad: isIPad, laterThan: candidate.outdated ? nil : candidate.expiry,
                            preservingInstalledIdentity: candidate.preserveIdentity, cancellation: cancellation,
                            refreshRejectedSignature: true, progress: { _ in })
                        try await install()
                    }
                    renewed = true
                } catch {
                    try cancellation.check()
                    if failure == nil { failure = candidate.name + " · " + Self.errorText(error) }
                }
            }
            return (renewed, failure)
        } catch {
            return (false, Self.errorText(error))
        }
    }
}

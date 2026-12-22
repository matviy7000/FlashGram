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
        guard self.enabled, self.supported, self.cancellation == nil, !GGSigningViewModel.shared.isBusy,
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
    }

    nonisolated private static func errorText(_ error: Error) -> String {
        if error is GGSigningOnDeviceInstaller.Failure { return GGSigningUI.deviceErrorText(error, pairing: false) }
        return GGSigningUI.localSigningErrorText(error)
    }

    nonisolated private static func performRenewal(currentApplication: GGSigningSelfApplication?,
                                                   deviceName: String,
                                                   isIPad: Bool,
                                                   cancellation: GGSigningCancellation) async -> (renewed: Bool, failure: String?) {
        do {
            let prep = try await GGSigningProvisioner.onWorker { () -> (device: String, root: URL, candidates: [Candidate])? in
                guard let pairing = try GGSigningOnDeviceInstaller.loadPairing(),
                      let device = GGSigningOnDeviceInstaller.deviceIdentifier(from: pairing) else { return nil }
                let root = try GGSigningStorage.defaultRoot()
                let storage = GGSigningStorage(root: root)
                if !FileManager.default.fileExists(atPath: root.appendingPathComponent("Applications").path) { try storage.prepare() }
                let deadline = Date().addingTimeInterval(48 * 3_600)
                var currentID: UUID?
                if let current = currentApplication, let expiry = current.expiresAt, expiry <= deadline {
                    let existing = try storage.load().first {
                        $0.originalFilename == GGSigningSelfApplication.archiveName && current.matches($0)
                            && $0.mainBundle?.profile?.expirationDate == expiry
                    }
                    let imported = try existing ?? storage.importInstalledApplication(current, cancellation: cancellation, progress: { _ in })
                    currentID = imported.id
                }
                var candidates: [Candidate] = []
                for app in try storage.load() {
                    try cancellation.check()
                    let isCurrent = app.id == currentID
                    if app.originalFilename == GGSigningSelfApplication.archiveName && !isCurrent { continue }
                    let revision = try storage.localRevision(id: app.id)
                    let receipt = try storage.installationReceipt(id: app.id)
                    let matchingReceipt = receipt.flatMap { $0.deviceUDID.caseInsensitiveCompare(device) == .orderedSame ? $0 : nil }
                    // Before receipts existed, renewal could produce a newer library copy without installing it.
                    // Check the device if an earlier recorded signing event may still be installed.
                    let legacyExpiry = revision?.events.map(\.expiresAt).min()
                    let expiry = isCurrent ? currentApplication?.expiresAt : (matchingReceipt?.expiresAt ?? legacyExpiry)
                    guard let expiry, expiry <= deadline else { continue }
                    let bundle = matchingReceipt?.bundleIdentifier ?? revision?.bundleIdentifier ?? app.mainBundle?.bundleIdentifier
                    let preserve = isCurrent || (matchingReceipt?.revisionID == nil && matchingReceipt != nil)
                    candidates.append(Candidate(id: app.id, name: app.mainBundle?.name ?? app.originalFilename,
                        expiry: expiry, bundleIdentifier: bundle, current: isCurrent, preserveIdentity: preserve,
                        revisionExpiry: revision?.expiresAt))
                }
                // Install FlashGram after all other copies, since replacing this app may terminate the process.
                return (device, root, candidates.sorted { !$0.current && $1.current })
            }
            guard let prep else { return (false, nil) }
            var renewed = false
            var failure: String?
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
                    if libraryExpiry <= max(targetExpiry, Date()) {
                        _ = try await GGSigningProvisioner.signWithRecovery(id: candidate.id, materialsRoot: prep.root,
                            deviceUDID: prep.device, deviceName: deviceName, isIPad: isIPad, laterThan: targetExpiry,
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
                            deviceUDID: prep.device, deviceName: deviceName, isIPad: isIPad, laterThan: candidate.expiry,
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

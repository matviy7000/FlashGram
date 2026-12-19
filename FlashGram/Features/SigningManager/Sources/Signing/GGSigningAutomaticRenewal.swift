import BackgroundTasks
import Foundation
import SwiftUI
import UIKit

@MainActor
final class GGSigningAutomaticRenewal: ObservableObject {
    static let shared = GGSigningAutomaticRenewal()
    static let didRenew = Notification.Name("GGSigningAutomaticRenewalDidRenew")
    private static let preferenceKey = "flashgram.signing.automaticRenewal"

    @Published private(set) var enabled = UserDefaults.standard.object(forKey: GGSigningAutomaticRenewal.preferenceKey) as? Bool ?? true
    @Published private(set) var isRenewing = false
    private(set) var supported = false
    private var registered = false
    private var identifier: String?
    private var cancellation: GGSigningCancellation?
    private var backgroundTask: BGTask?
    private var nextForegroundAttempt = Date.distantPast
    private var foregroundObservation: NSObjectProtocol?
    private var unlockedObservation: NSObjectProtocol?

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

    private func renew(task: BGTask? = nil) {
        guard self.enabled, self.supported, self.cancellation == nil, !GGSigningViewModel.shared.isBusy,
              !GGSigningManagerModule.isPresentingManager, UIApplication.shared.isProtectedDataAvailable else {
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
            let finished = outcome.failed == false && (try? cancellation.check()) != nil
            activeTask?.setTaskCompleted(success: finished)
            if outcome.renewed {
                NotificationCenter.default.post(name: Self.didRenew, object: nil)
            }
            if outcome.failed { self.schedule(after: 15 * 60) }
        }
    }

    nonisolated private static func performRenewal(currentApplication: GGSigningSelfApplication?,
                                                   deviceName: String,
                                                   isIPad: Bool,
                                                   cancellation: GGSigningCancellation) async -> (renewed: Bool, failed: Bool) {
        do {
            let prep = try await GGSigningProvisioner.onWorker { () -> (device: String, root: URL, targets: [GGSigningProvisioningBundleTarget], minimumExpiry: Date?, currentID: UUID?)? in
                guard let pairing = try GGSigningOnDeviceInstaller.loadPairing(),
                      let device = GGSigningOnDeviceInstaller.deviceIdentifier(from: pairing) else { return nil }
                let root = try GGSigningStorage.defaultRoot()
                let storage = GGSigningStorage(root: root)
                if !FileManager.default.fileExists(atPath: root.appendingPathComponent("Applications").path) {
                    try storage.prepare()
                }
                let deadline = Date().addingTimeInterval(48 * 3_600)

                var currentID: UUID?
                if let current = currentApplication,
                   let currentExpiry = current.expiresAt,
                   currentExpiry <= deadline {
                    let existing = try storage.load().first {
                        $0.originalFilename == GGSigningSelfApplication.archiveName && current.matches($0)
                            && $0.mainBundle?.profile?.expirationDate == currentExpiry
                    }
                    let imported = try existing ?? storage.importInstalledApplication(current, cancellation: cancellation, progress: { _ in })
                    currentID = imported.id
                }

                let applications = try storage.load()
                var expiring: [(GGSigningApplication, Date)] = []
                for app in applications {
                    let isCurrent = app.id == currentID
                    if app.originalFilename == GGSigningSelfApplication.archiveName && !isCurrent { continue }
                    let revExpiry = try storage.localRevision(id: app.id)?.expiresAt
                    let effectiveExpiry = isCurrent ? currentApplication?.expiresAt : revExpiry
                    if let effectiveExpiry, effectiveExpiry <= deadline {
                        expiring.append((app, effectiveExpiry))
                    }
                }
                guard !expiring.isEmpty else { return nil }

                var mergedTargets: [GGSigningProvisioningBundleTarget] = []
                var seenBundleIDs = Set<String>()
                var latestCurrentExpiry: Date?
                for (app, expiry) in expiring {
                    if app.id == currentID, let revision = try storage.localRevision(id: app.id),
                       revision.expiresAt > max(expiry, Date()) {
                        continue
                    }
                    let rewrite = app.id != currentID
                    if let (signingApp, inspections) = try? storage.inspectSigningEntitlements(id: app.id, deviceUDID: device,
                        preservingInstalledIdentity: !rewrite, cancellation: cancellation) {
                        let targets = (try? GGSigningProvisioner.targetsRequiringProvisioning(for: signingApp, inspections: inspections,
                            deviceUDID: device, materialsRoot: root, laterThan: expiry,
                            cancellation: cancellation, allowIdentityRewrite: rewrite)) ?? []
                        try cancellation.check()
                        if !targets.isEmpty {
                            latestCurrentExpiry = max(latestCurrentExpiry ?? expiry, expiry)
                        }
                        for target in targets where seenBundleIDs.insert(target.bundleIdentifier).inserted {
                            mergedTargets.append(target)
                        }
                    }
                }
                return (device, root, mergedTargets, latestCurrentExpiry, currentID)
            }

            guard let prep else { return (false, false) }

            if !prep.targets.isEmpty,
               let accountRoot = try? GGSigningAccountStorage.defaultRoot() {
                let accountStorage = GGSigningAccountStorage(root: accountRoot)
                let prefs = accountStorage.loadPreferences()
                if prefs.autoProvision, accountStorage.loadAccount() != nil {
                    _ = try? await GGSigningProvisioner.provision(
                        targets: prep.targets,
                        deviceUDID: prep.device,
                        deviceName: deviceName,
                        isIPad: isIPad,
                        minimumExpiry: prep.minimumExpiry,
                        materialsRoot: prep.root,
                        accountStorage: accountStorage,
                        cancellation: cancellation
                    )
                }
            }

            return try await Self.renewEligibleCopies(currentApplication: currentApplication, currentID: prep.currentID,
                device: prep.device, root: prep.root, deviceName: deviceName, isIPad: isIPad, cancellation: cancellation)
        } catch {
            return (false, true)
        }
    }

    nonisolated private static func renewEligibleCopies(currentApplication: GGSigningSelfApplication?, currentID: UUID?,
                                                        device: String, root: URL, deviceName: String, isIPad: Bool,
                                                        cancellation: GGSigningCancellation) async throws -> (renewed: Bool, failed: Bool) {
        let candidates = try await GGSigningProvisioner.onWorker {
            let storage = GGSigningStorage(root: root)
            let deadline = Date().addingTimeInterval(48 * 3_600)
            return try storage.load().compactMap { application -> (GGSigningApplication, Date, Bool)? in
                if application.originalFilename == GGSigningSelfApplication.archiveName && application.id != currentID { return nil }
                let revision = try storage.localRevision(id: application.id)
                let expiry = application.id == currentID ? currentApplication?.expiresAt : revision?.expiresAt
                guard let expiry, expiry <= deadline else { return nil }
                let needsSigning = application.id != currentID || (revision?.expiresAt ?? .distantPast) <= max(expiry, Date())
                return (application, expiry, needsSigning)
            }
        }
        guard !candidates.isEmpty else { return (false, false) }
        var renewed = false
        var failed = false
        for (application, expiry, needsSigning) in candidates {
            guard (try? cancellation.check()) != nil else { break }
            let preserveIdentity = application.id == currentID
            do {
                if needsSigning {
                    _ = try await GGSigningProvisioner.signWithRecovery(
                        id: application.id,
                        materialsRoot: root,
                        deviceUDID: device,
                        deviceName: deviceName,
                        isIPad: isIPad,
                        laterThan: expiry,
                        preservingInstalledIdentity: preserveIdentity,
                        cancellation: cancellation,
                        progress: { _ in }
                    )
                }
                if preserveIdentity {
                    let install: @Sendable () async throws -> Void = {
                        try await GGSigningProvisioner.onWorker {
                            let storage = GGSigningStorage(root: root)
                            let copy = try storage.createSignedExport(id: application.id, cancellation: cancellation)
                            defer { try? storage.discardExport(copy) }
                            try GGSigningOnDeviceInstaller.installSignedArchive(copy, cancellation: cancellation)
                        }
                    }
                    do {
                        try await install()
                    } catch GGSigningOnDeviceInstaller.Failure.signatureRejected {
                        _ = try await GGSigningProvisioner.signWithRecovery(id: application.id, materialsRoot: root,
                            deviceUDID: device, deviceName: deviceName, isIPad: isIPad, laterThan: expiry,
                            preservingInstalledIdentity: true, cancellation: cancellation, refreshRejectedSignature: true, progress: { _ in })
                        try await install()
                    }
                }
                renewed = true
            } catch {
                failed = true
            }
        }
        return (renewed, failed)
    }
}

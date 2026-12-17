import BackgroundTasks
import Foundation
import SwiftUI
import UIKit

@MainActor
final class GGSigningAutomaticRenewal: ObservableObject {
    static let shared = GGSigningAutomaticRenewal()
    static let didRenew = Notification.Name("GGSigningAutomaticRenewalDidRenew")
    private static let preferenceKey = "flashgram.signing.automaticRenewal"

    @Published private(set) var enabled = UserDefaults.standard.bool(forKey: GGSigningAutomaticRenewal.preferenceKey)
    private(set) var supported = false
    private var identifier: String?
    private var cancellation: GGSigningCancellation?
    private var backgroundTask: BGTask?
    private var nextForegroundAttempt = Date.distantPast
    private var foregroundObservation: NSObjectProtocol?
    private var unlockedObservation: NSObjectProtocol?

    func register() {
        let identifiers = Bundle.main.object(forInfoDictionaryKey: "BGTaskSchedulerPermittedIdentifiers") as? [String] ?? []
        guard self.identifier == nil, let identifier = identifiers.first(where: { $0.hasSuffix(".signing-renewal") }) else { return }
        let registered = BGTaskScheduler.shared.register(forTaskWithIdentifier: identifier, using: .main) { task in
            MainActor.assumeIsolated {
                Self.shared.schedule(after: 12 * 3_600)
                Self.shared.renew(task: task)
            }
        }
        guard registered else { return }
        self.identifier = identifier
        self.supported = GGSigningOnDeviceInstaller.isAvailable
        guard self.supported else { return }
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

    private func schedule(after interval: TimeInterval) {
        guard self.supported, self.enabled, let identifier = self.identifier else { return }
        let request = BGProcessingTaskRequest(identifier: identifier)
        request.requiresNetworkConnectivity = true
        request.earliestBeginDate = Date().addingTimeInterval(interval)
        try? BGTaskScheduler.shared.submit(request)
    }

    private func renew(task: BGTask? = nil) {
        guard self.enabled, self.supported, self.cancellation == nil, UIApplication.shared.isProtectedDataAvailable else {
            task?.setTaskCompleted(success: false)
            return
        }
        if task == nil {
            guard Date() >= self.nextForegroundAttempt else { return }
            self.nextForegroundAttempt = Date().addingTimeInterval(30 * 60)
        }

        let cancellation = GGSigningCancellation()
        self.cancellation = cancellation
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
            let activeTask = self.backgroundTask
            self.backgroundTask = nil
            activeTask?.expirationHandler = nil
            let finished = outcome.failed == false && (try? cancellation.check()) != nil
            activeTask?.setTaskCompleted(success: finished)
            if outcome.renewed {
                NotificationCenter.default.post(name: Self.didRenew, object: nil)
            }
        }
    }

    nonisolated private static func performRenewal(currentApplication: GGSigningSelfApplication?,
                                                   deviceName: String,
                                                   isIPad: Bool,
                                                   cancellation: GGSigningCancellation) async -> (renewed: Bool, failed: Bool) {
        do {
            let prep = try await GGSigningProvisioner.onWorker { () -> (device: String, root: URL, targets: [GGSigningProvisioningBundleTarget], minimumExpiry: Date?)? in
                guard let pairing = try GGSigningOnDeviceInstaller.loadPairing(),
                      let device = GGSigningOnDeviceInstaller.deviceIdentifier(from: pairing) else { return nil }
                let root = try GGSigningStorage.defaultRoot()
                let storage = GGSigningStorage(root: root)
                let deadline = Date().addingTimeInterval(48 * 3_600)

                if let current = currentApplication,
                   let currentExpiry = current.expiresAt,
                   currentExpiry <= deadline {
                    _ = try? storage.importInstalledApplication(current, cancellation: cancellation, progress: { _ in })
                }

                let applications = try storage.load()
                var expiring: [(GGSigningApplication, Date)] = []
                for app in applications {
                    let revExpiry = (try? storage.localRevision(id: app.id))?.expiresAt
                    let effectiveExpiry = revExpiry ?? app.mainBundle?.profile?.expirationDate
                    if let effectiveExpiry, effectiveExpiry <= deadline {
                        expiring.append((app, effectiveExpiry))
                    }
                }
                guard !expiring.isEmpty else { return nil }

                var mergedTargets: [GGSigningProvisioningBundleTarget] = []
                var seenBundleIDs = Set<String>()
                var latestCurrentExpiry: Date?
                for (app, expiry) in expiring {
                    if let latest = latestCurrentExpiry {
                        latestCurrentExpiry = max(latest, expiry)
                    } else {
                        latestCurrentExpiry = expiry
                    }
                    if let (_, inspections) = try? storage.inspectEntitlements(id: app.id, cancellation: cancellation,
                                                                               allowRepresentationMismatch: currentApplication?.matches(app) != true) {
                        let rewrite = currentApplication?.matches(app) != true
                        for target in GGSigningProvisioner.targets(for: app, inspections: inspections,
                                                                  allowIdentityRewrite: rewrite) where seenBundleIDs.insert(target.bundleIdentifier).inserted {
                            mergedTargets.append(target)
                        }
                    }
                }
                return (device, root, mergedTargets, latestCurrentExpiry)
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

            return try await GGSigningProvisioner.onWorker {
                try Self.renewEligibleCopies(currentApplication: currentApplication, cancellation: cancellation)
            }
        } catch {
            return (false, true)
        }
    }

    nonisolated private static func renewEligibleCopies(currentApplication: GGSigningSelfApplication? = nil,
                                                        cancellation: GGSigningCancellation) throws -> (renewed: Bool, failed: Bool) {
        guard let pairing = try GGSigningOnDeviceInstaller.loadPairing(),
              let device = GGSigningOnDeviceInstaller.deviceIdentifier(from: pairing) else { return (false, false) }
        let storage = GGSigningStorage(root: try GGSigningStorage.defaultRoot())
        let deadline = Date().addingTimeInterval(48 * 3_600)
        let candidates = try storage.load().compactMap { application -> (GGSigningApplication, Date)? in
            let expiry = (try? storage.localRevision(id: application.id))?.expiresAt
                ?? (currentApplication?.matches(application) == true ? (application.mainBundle?.profile?.expirationDate ?? currentApplication?.expiresAt) : nil)
            guard let expiry, expiry <= deadline else { return nil }
            return (application, expiry)
        }
        guard !candidates.isEmpty else { return (false, false) }
        let now = Date()
        let profiles = try GGSigningProfileStore(root: storage.root).list().map(\.metadata).filter {
            $0.creationDate <= now && $0.expirationDate > now && $0.deviceCount > 0
        }
        var renewed = false
        var failed = false
        for (application, expiry) in candidates {
            guard (try? cancellation.check()) != nil else { break }
            let eligible = profiles.filter { $0.expirationDate > expiry }
            guard application.bundles.filter({ $0.kind != .framework }).allSatisfy({ bundle in
                eligible.contains { profile in
                    guard let pattern = profile.applicationIdentifier else { return false }
                    return profile.applicationIdentifierPrefixes.contains {
                        GGSigningProfileCompatibility.identifierPattern(pattern, permits: $0 + "." + bundle.bundleIdentifier)
                    }
                }
            }) else { continue }
            let preserveIdentity = currentApplication?.matches(application) == true
            do {
                _ = try storage.signLocally(
                    id: application.id,
                    deviceUDID: device,
                    laterThan: expiry,
                    preservingInstalledIdentity: preserveIdentity,
                    cancellation: cancellation,
                    progress: { _ in }
                )
                renewed = true
            } catch GGSigningLocalError.renewalMaterialsRequired {
                continue
            } catch GGSigningLocalError.incompatibleMaterials {
                continue
            } catch GGSigningLocalError.missingMaterials {
                break
            } catch {
                failed = true
            }
        }
        return (renewed, failed)
    }
}

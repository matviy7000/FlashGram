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
        task?.expirationHandler = { cancellation.cancel() }
        GGSigningLocations.worker.async {
            let result = Result { try Self.renewEligibleCopies(cancellation: cancellation) }
            DispatchQueue.main.async {
                self.cancellation = nil
                let task = self.backgroundTask
                self.backgroundTask = nil
                task?.expirationHandler = nil
                let outcome = try? result.get()
                let finished = outcome?.failed == false && (try? cancellation.check()) != nil
                task?.setTaskCompleted(success: finished)
                if outcome?.renewed == true {
                    NotificationCenter.default.post(name: Self.didRenew, object: nil)
                }
            }
        }
    }

    nonisolated private static func renewEligibleCopies(cancellation: GGSigningCancellation) throws -> (renewed: Bool, failed: Bool) {
        guard let pairing = try GGSigningOnDeviceInstaller.loadPairing(),
              let device = GGSigningOnDeviceInstaller.deviceIdentifier(from: pairing) else { return (false, false) }
        let storage = GGSigningStorage(root: try GGSigningStorage.defaultRoot())
        let deadline = Date().addingTimeInterval(48 * 3_600)
        let candidates = try storage.load().compactMap { application -> (GGSigningApplication, Date)? in
            guard let revision = try? storage.localRevision(id: application.id), revision.expiresAt <= deadline else { return nil }
            return (application, revision.expiresAt)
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
            do {
                _ = try storage.signLocally(id: application.id, deviceUDID: device, laterThan: expiry, cancellation: cancellation, progress: { _ in })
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

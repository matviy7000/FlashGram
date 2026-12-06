import Foundation
import GGCore
import SwiftUI

/// One app-owned serial worker, independent of Telegram account selection.
/// Review never writes a key. Import/removal are explicit, atomic user-confirmed operations.
@MainActor
final class GGSigningMaterialsViewModel: ObservableObject {
    enum Operation { case loading, reviewingCertificate, reviewingProfile, importing, removing }
    struct PendingProfile {
        let data: Data
        let profile: GGSigningImportedProfile
    }
    private struct Snapshot {
        let certificates: [GGSigningCertificateInfo]
        let profiles: [GGSigningImportedProfile]
    }

    // The serial worker owns material reads and writes, including test clients.
    private struct WorkerState: @unchecked Sendable {
        let store: Result<GGSigningProfileStore, Error>
        let keychain: GGSigningKeychain
        let pkcs12: GGSigningPKCS12Client
    }

    static let shared = GGSigningMaterialsViewModel(root: Result { try GGSigningLocations.defaultRoot() },
        onMaterialsChanged: {
            GGSigningExpiryReminders.shared.materialsChanged($0)
            if case .upsert = $0 { GGSigningAutomaticRenewal.shared.materialsDidChange() }
        }, worker: GGSigningLocations.worker)

    @Published private(set) var certificates: [GGSigningCertificateInfo] = []
    @Published private(set) var profiles: [GGSigningImportedProfile] = []
    @Published private(set) var operation: Operation?
    @Published private(set) var passwordRequest: URL?
    @Published private(set) var pendingIdentity: GGSigningPreparedIdentity?
    @Published private(set) var pendingProfile: PendingProfile?
    @Published private(set) var isPresentingReview = false
    @Published private(set) var ready = false
    @Published var errorMessage: String?

    private let worker: DispatchQueue
    private let workerState: WorkerState
    private let onMaterialsChanged: (GGSigningMaterialExpiryChange) -> Void
    private var cancellation: GGSigningCancellation?
    private var generation: UInt64 = 0
    @Published private var fileSelection: GGSigningFileSelection?
    private var prepared = false
    private var reloadAfterOperation = false

    init(root: Result<URL, Error>, keychain: GGSigningKeychain = GGSigningKeychain(),
         pkcs12: GGSigningPKCS12Client = GGSigningSystemPKCS12(),
         onMaterialsChanged: @escaping (GGSigningMaterialExpiryChange) -> Void = { _ in },
         worker: DispatchQueue = DispatchQueue(label: "com.local.telegram.signing-manager.materials", qos: .userInitiated)) {
        self.workerState = WorkerState(store: root.map { GGSigningProfileStore(root: $0) }, keychain: keychain, pkcs12: pkcs12)
        self.onMaterialsChanged = onMaterialsChanged
        self.worker = worker
    }

    var isBusy: Bool { self.operation != nil }
    var isMutating: Bool { self.operation == .importing || self.operation == .removing }
    var canChooseFile: Bool {
        return self.ready && !self.isBusy && !self.isPresentingReview && self.fileSelection == nil
    }

    func load() {
        guard self.fileSelection == nil else { return }
        guard !self.isPresentingReview else { return }
        // Foreground/re-entry can race the completion of an old, closed operation.
        // Keep one worker and reload only after that operation has drained.
        guard !self.isBusy else { self.reloadAfterOperation = true; return }
        self.operation = .loading
        self.errorMessage = nil
        self.ready = false
        let generation = self.generation
        let prepare = !self.prepared
        let state = self.workerState
        self.worker.async {
            let result = Result { () -> Snapshot in
                let store = try state.store.get()
                if prepare { try store.prepare() }
                return Snapshot(certificates: try state.keychain.list(), profiles: try store.list())
            }
            DispatchQueue.main.async {
                self.operation = nil
                defer { self.reloadIfNeeded() }
                guard self.generation == generation else { return }
                switch result {
                case let .success(snapshot):
                    self.prepared = true
                    self.apply(snapshot)
                case let .failure(error): self.fail(error)
                }
            }
        }
    }

    func beginFileSelection() -> GGSigningFileSelection? {
        guard self.canChooseFile else { return nil }
        let selection = GGSigningFileSelection(generation: self.generation)
        self.fileSelection = selection
        return selection
    }

    func chooseCertificate(_ url: URL, selection: GGSigningFileSelection) {
        guard self.consumeFileSelection(selection) else { return }
        self.chooseCertificate(url)
    }

    func reviewProfile(_ url: URL, selection: GGSigningFileSelection) {
        guard self.consumeFileSelection(selection) else { return }
        self.reviewProfile(url)
    }

    func filePickerFailed(_ error: Error, selection: GGSigningFileSelection) {
        guard self.consumeFileSelection(selection) else { return }
        self.filePickerFailed(error)
    }

    func cancelFileSelection(_ selection: GGSigningFileSelection) {
        _ = self.consumeFileSelection(selection)
    }

    private func consumeFileSelection(_ selection: GGSigningFileSelection) -> Bool {
        guard self.fileSelection == selection, selection.generation == self.generation else { return false }
        self.fileSelection = nil
        return true
    }

    func chooseCertificate(_ url: URL) {
        guard self.canChooseFile else { return }
        self.errorMessage = nil
        self.passwordRequest = url
        self.isPresentingReview = true
    }

    func reviewCertificate(password: String) {
        guard !self.isBusy, let url = self.passwordRequest else { return }
        self.passwordRequest = nil
        let state = self.workerState
        self.review(.reviewingCertificate) { cancellation in
            let data = try GGSigningMaterialFiles.read(url, byteLimit: GGSigningIdentity.pkcs12ByteLimit, cancellation: cancellation)
            try cancellation.check()
            let identity = try GGSigningIdentity.prepare(pkcs12: data, password: password, client: state.pkcs12)
            // Security's synchronous importer cannot be interrupted; a cancelled result is never presented or saved.
            try cancellation.check()
            return identity
        } completion: { self.pendingIdentity = $0 } failure: {
            // Keep the same sheet alive. The URL is not a key/password and lets the
            // user retry a mistyped password without a dismiss/alert presentation race.
            self.passwordRequest = url
        }
    }

    func reviewProfile(_ url: URL) {
        guard self.canChooseFile else { return }
        let state = self.workerState
        self.review(.reviewingProfile) { cancellation in
            let data = try GGSigningMaterialFiles.read(url, byteLimit: GGSigningProfileStore.byteLimit, cancellation: cancellation)
            let certificates = try state.keychain.list()
            try cancellation.check()
            let profile = try state.store.get().review(data, certificates: certificates)
            try cancellation.check()
            return PendingProfile(data: data, profile: profile)
        } completion: { self.pendingProfile = $0 }
    }

    func importCertificate() {
        guard !self.isBusy, let identity = self.pendingIdentity else { return }
        let state = self.workerState
        self.mutate(.importing, action: { _ in try state.keychain.insert(identity) }, imported: true,
                    expiryChange: .upsert(identity.info.expirySource),
                    committed: { self.certificates.insert(identity.info, at: 0) })
    }

    func importProfile() {
        guard !self.isBusy, let pending = self.pendingProfile else { return }
        let state = self.workerState
        self.mutate(.importing, action: { store in
            try store.insert(pending.data, reviewed: pending.profile, certificates: state.keychain.list())
        }, imported: true, expiryChange: .upsert(pending.profile.expirySource), committed: { self.profiles.insert(pending.profile, at: 0) })
    }

    func removeCertificate(id: String) {
        guard self.canChooseFile, self.certificates.contains(where: { $0.id == id }) else { return }
        let state = self.workerState
        self.mutate(.removing, action: { _ in try state.keychain.remove(id: id) }, imported: false,
                    expiryChange: .remove(.certificate, id),
                    committed: { self.certificates.removeAll(where: { $0.id == id }) })
    }

    func removeProfile(id: String) {
        guard self.canChooseFile, self.profiles.contains(where: { $0.id == id }) else { return }
        self.mutate(.removing, action: { try $0.remove(id: id) }, imported: false,
                    expiryChange: .remove(.profile, id),
                    committed: { self.profiles.removeAll(where: { $0.id == id }) })
    }

    func discardReview() {
        guard !self.isMutating else { return }
        guard self.isPresentingReview else { return }
        self.generation &+= 1
        self.cancellation?.cancel()
        self.passwordRequest = nil
        self.pendingIdentity = nil
        self.pendingProfile = nil
        self.isPresentingReview = false
        self.errorMessage = nil
    }

    func close() {
        self.generation &+= 1
        self.fileSelection = nil
        self.cancellation?.cancel()
        // Even an approved mutation retains its key only on the worker, never in a hidden sheet.
        self.passwordRequest = nil
        self.pendingIdentity = nil
        self.pendingProfile = nil
        self.isPresentingReview = false
        self.reloadAfterOperation = false
        self.errorMessage = nil
        self.certificates = []
        self.profiles = []
        self.ready = false
    }

    func filePickerFailed(_ error: Error) {
        let error = error as NSError
        guard !(error.domain == NSCocoaErrorDomain && error.code == CocoaError.userCancelled.rawValue) else { return }
        self.errorMessage = GGStrings.SigningManager.filePickerError
    }

    private func review<Value>(_ operation: Operation, action: @escaping (GGSigningCancellation) throws -> Value,
                                completion: @escaping (Value) -> Void, failure: @escaping () -> Void = {}) {
        self.operation = operation
        self.isPresentingReview = true
        self.errorMessage = nil
        let generation = self.generation
        let cancellation = GGSigningCancellation()
        self.cancellation = cancellation
        self.worker.async {
            let result = Result { try action(cancellation) }
            DispatchQueue.main.async {
                self.operation = nil
                self.cancellation = nil
                defer { self.reloadIfNeeded() }
                guard self.generation == generation else { return }
                do { try cancellation.check() } catch { return }
                switch result {
                case let .success(value): completion(value)
                case let .failure(error):
                    failure()
                    self.fail(error)
                }
            }
        }
    }

    private func mutate(_ operation: Operation, action: @escaping (GGSigningProfileStore) throws -> Void,
                        imported: Bool, expiryChange: GGSigningMaterialExpiryChange, committed: @escaping () -> Void = {}) {
        self.operation = operation
        self.errorMessage = nil
        let generation = self.generation
        let state = self.workerState
        self.worker.async {
            let mutation = Result { try action(state.store.get()) }
            let refresh: Result<Snapshot, Error>?
            if case .success = mutation {
                refresh = Result { Snapshot(certificates: try state.keychain.list(), profiles: try state.store.get().list()) }
            } else {
                refresh = nil
            }
            DispatchQueue.main.async {
                self.operation = nil
                defer { self.reloadIfNeeded() }
                if case .success = mutation {
                    // Confirmed atomic mutations outlive a hidden/closed sheet. Cancel
                    // the removed material's reminders even if refresh fails or the UI
                    // generation has ended; never publish a review as a saved material.
                    self.onMaterialsChanged(expiryChange)
                }
                guard self.generation == generation else { return }
                switch mutation {
                case .success:
                    committed()
                    if imported {
                        self.pendingIdentity = nil
                        self.pendingProfile = nil
                        self.isPresentingReview = false
                    }
                    if let refresh {
                        switch refresh {
                        case let .success(snapshot): self.apply(snapshot)
                        case .failure:
                            self.ready = false
                            self.errorMessage = GGStrings.SigningManager.materialSavedReloadError
                        }
                    }
                case let .failure(error): self.fail(error)
                }
            }
        }
    }

    private func apply(_ snapshot: Snapshot) {
        self.certificates = snapshot.certificates
        self.profiles = snapshot.profiles
        self.ready = true
        self.onMaterialsChanged(.snapshot(snapshot.certificates.map { $0.expirySource } + snapshot.profiles.map { $0.expirySource }))
    }

    private func reloadIfNeeded() {
        guard self.reloadAfterOperation else { return }
        self.reloadAfterOperation = false
        self.load()
    }

    private func fail(_ error: Error) {
        guard (error as? GGSigningError) != .cancelled else { return }
        if (error as? GGSigningError) == .malformedProfile {
            self.errorMessage = GGStrings.SigningManager.malformedProfileError
            return
        }
        switch error as? GGSigningMaterialError {
        case .passwordOrDamagedPKCS12: self.errorMessage = GGStrings.SigningManager.pkcs12PasswordError
        case .invalidIdentity, .multipleIdentities, .keyMismatch: self.errorMessage = GGStrings.SigningManager.identityError
        case .unsupportedKey: self.errorMessage = GGStrings.SigningManager.keyTypeError
        case .duplicate: self.errorMessage = GGStrings.SigningManager.materialDuplicateError
        case .keychainLocked: self.errorMessage = GGStrings.SigningManager.keychainLockedError
        case .keychain: self.errorMessage = GGStrings.SigningManager.keychainError
        case .corruptStore: self.errorMessage = GGStrings.SigningManager.materialStoreError
        case .noMatchingCertificate: self.errorMessage = GGStrings.SigningManager.profileCertificateError
        case .unsupportedSystem: self.errorMessage = GGStrings.SigningManager.materialSystemError
        case .limit: self.errorMessage = GGStrings.SigningManager.materialLimitError
        case .file, .none: self.errorMessage = GGStrings.SigningManager.materialFileError
        }
    }
}

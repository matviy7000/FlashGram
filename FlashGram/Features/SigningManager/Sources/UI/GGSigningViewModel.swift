import Foundation
import GGCore
import ImageIO
import SwiftUI
import UIKit

@MainActor
final class GGSigningViewModel: ObservableObject {
    struct Export: Identifiable {
        let id = UUID()
        let url: URL
        let generation: UInt64
    }

    private struct Snapshot {
        let applications: [GGSigningApplication]
        let icons: [UUID: UIImage]
        let revisions: [UUID: GGSigningLocalRevision]
        let receipts: [UUID: GGSigningInstallationReceipt]
        let certificateReplacementUnfinished: Bool
    }

    // Both dependencies are accessed on the serial worker, including when a test injects a store.
    private struct WorkerState: @unchecked Sendable {
        let storage: Result<GGSigningLibraryStore, Error>
        let reader: GGSigningIPAReader
    }

    struct CertificateRevocationPrompt: Identifiable {
        let id = UUID()
        let certificates: [GGSigningApplePortalCertificate]
        let retry: (String) -> Void
        /// The only one there is, or the one FlashGram made itself and lost the key of.
        var suggestedID: String {
            let own = self.certificates.filter { $0.machineName?.hasPrefix("FlashGram") == true }
            if let only = self.certificates.first, self.certificates.count == 1 { return only.id }
            return own.count == 1 ? own[0].id : ""
        }
    }

    enum Operation { case loading, importing, committing, exporting, removing, pairing, connecting, installing, provisioning, signing }
    enum InstallRepair: Equatable { case pairing, connection, account, materials, certificate, retry }
    /// A step FlashGram takes by itself, but only after the user has agreed to it.
    enum Offer: Equatable { case certificateReplacement, update(UUID) }
    static let shared = GGSigningViewModel(storage: Result { GGSigningStorage(root: try GGSigningStorage.defaultRoot()) },
                                           currentApplication: GGSigningSelfApplication(bundle: .main),
                                           worker: GGSigningLocations.worker)

    @Published private(set) var applications: [GGSigningApplication] = []
    @Published private(set) var icons: [UUID: UIImage] = [:]
    @Published private(set) var operation: Operation?
    @Published private(set) var progress: Double = 0
    @Published private(set) var selectedIPA: URL?
    @Published private(set) var automaticImport = false
    @Published private(set) var pendingInstallID: UUID?
    @Published private(set) var installRepair: InstallRepair?
    private var pendingRenewal = false
    /// Signing that failed only because the Apple account is missing. It goes on by itself after the sign-in.
    private var workWaitingForAccount: ((GGSigningViewModel) -> Void)?
    @Published private(set) var export: Export?
    @Published var errorMessage: String?
    @Published var successMessage: String?
    @Published var certificateRevocationPrompt: CertificateRevocationPrompt?
    @Published private(set) var offer: Offer?
    /// The old certificate is gone, and this copy of FlashGram still carries it.
    @Published private(set) var certificateReplacementUnfinished = false
    /// Certificates that had to make room for a new one during the current operation.
    private var revokedCertificates: [String] = []
    @Published private(set) var isReplacingCertificate = false
    private var replacementTask = UIBackgroundTaskIdentifier.invalid
    private var idleTimerWasDisabled = false
    @Published private(set) var hasDevicePairing = false
    @Published private(set) var pairingDeviceID: String?
    @Published private(set) var revisions: [UUID: GGSigningLocalRevision] = [:]
    @Published private(set) var installedInThisSession: Set<UUID> = []
    @Published private(set) var installationReceipts: [UUID: GGSigningInstallationReceipt] = [:]
    @Published private(set) var ready = false
    let currentApplication: GGSigningSelfApplication?

    private let worker: DispatchQueue
    private let workerState: WorkerState
    private var cancellation: GGSigningCancellation?
    private var activeTask: Task<Void, Never>?
    private var generation: UInt64 = 0
    @Published private var fileSelection: GGSigningFileSelection?
    private var prepared = false
    private var reloadAfterOperation = false
    private var tunnelTask: Task<Void, Never>?
    private var tunnelRequested = false
    /// Work that FlashGram goes on with by itself opens LocalDevVPN once, not every time it is refused.
    private var resumesByItself = false

    init(storage: Result<GGSigningLibraryStore, Error>, reader: GGSigningIPAReader = GGSigningCoordinatedIPAReader(),
         currentApplication: GGSigningSelfApplication? = nil,
         worker: DispatchQueue = DispatchQueue(label: "com.local.telegram.signing-manager", qos: .userInitiated)) {
        self.workerState = WorkerState(storage: storage, reader: reader)
        self.currentApplication = currentApplication
        self.worker = worker
    }

    var isBusy: Bool { self.operation != nil }
    var isMutating: Bool { self.operation == .committing || self.operation == .removing }
    var canChooseFile: Bool {
        self.ready && !self.isBusy && !GGSigningAutomaticRenewal.shared.isRenewing && self.selectedIPA == nil && self.export == nil && self.fileSelection == nil
    }
    var listedApplications: [GGSigningApplication] {
        guard let current = self.currentApplication else { return self.applications }
        return self.applications.filter {
            if self.replacesCurrentApplication($0) { return !current.hasSameVersion(as: $0) || self.pendingInstallID == $0.id }
            return $0.originalFilename != GGSigningSelfApplication.archiveName || $0.mainBundle?.bundleIdentifier != current.bundleIdentifier
        }
    }
    /// An IPA of FlashGram itself. It is installed only when the user asks for exactly that version.
    private func replacesCurrentApplication(_ application: GGSigningApplication) -> Bool {
        guard let current = self.currentApplication, application.originalFilename != GGSigningSelfApplication.archiveName else { return false }
        return current.isUpdated(by: application) || self.revisions[application.id]?.bundleIdentifier == current.bundleIdentifier
    }
    private var renewableApplications: [GGSigningApplication] {
        let replaced = self.replacedApplications
        return self.listedApplications.filter { !self.replacesCurrentApplication($0) && !replaced.contains($0.id) }
    }
    private var replacedApplications: Set<UUID> {
        guard let device = self.pairingDeviceID else { return [] }
        return GGSigningInstallationReceipt.replaced(receipts: self.installationReceipts, revisions: self.revisions, on: device)
    }
    var canReplaceCertificate: Bool {
        return self.currentApplication != nil && self.pairingDeviceID != nil && GGSigningOnDeviceInstaller.isAvailable
    }
    var currentApplicationExpiry: Date? {
        return self.currentApplication?.expiresAt
    }
    var currentApplicationIcon: UIImage? {
        guard let current = self.currentApplication else { return nil }
        if let matched = self.applications.first(where: { $0.originalFilename == GGSigningSelfApplication.archiveName && current.matches($0) }),
           let storedIcon = self.icons[matched.id] {
            return storedIcon
        }
        let bundle = Bundle(url: current.bundleURL) ?? .main
        if let icons = bundle.infoDictionary?["CFBundleIcons"] as? [String: Any] {
            if let alternate = UIApplication.shared.alternateIconName,
               let alternateIcons = icons["CFBundleAlternateIcons"] as? [String: Any],
               let alternateEntry = alternateIcons[alternate] as? [String: Any],
               let files = alternateEntry["CFBundleIconFiles"] as? [String],
               let name = files.last,
               let image = UIImage(named: name, in: bundle, compatibleWith: nil) {
                return image
            }
            if let primary = icons["CFBundlePrimaryIcon"] as? [String: Any],
               let files = primary["CFBundleIconFiles"] as? [String],
               let name = files.last,
               let image = UIImage(named: name, in: bundle, compatibleWith: nil) {
                return image
            }
        }
        return UIImage(named: "AppIcon60x60", in: bundle, compatibleWith: nil)
            ?? UIImage(named: GGFlashState.shared.variant.emblemImageName)
    }
    func wasInstalled(id: UUID) -> Bool {
        if self.replacedApplications.contains(id) { return false }
        if self.installedInThisSession.contains(id) { return true }
        guard let receipt = self.installationReceipts[id] else { return false }
        return self.pairingDeviceID?.caseInsensitiveCompare(receipt.deviceUDID) == .orderedSame
    }

    func installedExpiry(id: UUID) -> Date? {
        guard let receipt = self.installationReceipts[id], self.pairingDeviceID?.caseInsensitiveCompare(receipt.deviceUDID) == .orderedSame else { return nil }
        return receipt.expiresAt
    }

    var expiringApplications: [(id: UUID, expiry: Date)] {
        let cutoff = Date().addingTimeInterval(48 * 3_600)
        return self.renewableApplications.compactMap { application in
            let legacyExpiry = self.revisions[application.id]?.events.map(\.expiresAt).min()
            guard let expiry = self.installedExpiry(id: application.id) ?? legacyExpiry ?? application.mainBundle?.profile?.expirationDate,
                  expiry <= cutoff else { return nil }
            return (application.id, expiry)
        }
    }
    var currentApplicationNeedsRenewal: Bool {
        self.currentApplicationExpiry.map { $0 <= Date().addingTimeInterval(48 * 3_600) } ?? false
    }
    var expiringCount: Int {
        self.expiringApplications.count + (self.currentApplicationNeedsRenewal ? 1 : 0)
    }
    // A new owning controller must not present an old controller's still-retained
    // source. Only the old picker can release that source, by its exact export id.
    var exportForPresentation: Export? {
        guard let export = self.export, export.generation == self.generation else { return nil }
        return export
    }

    func load(keepsMessage: Bool = false) {
        guard self.fileSelection == nil else { return }
        // Don't replace an active review/picker. Re-entry during work gets one deferred reload.
        guard !self.isBusy else { self.reloadAfterOperation = true; return }
        guard self.selectedIPA == nil else { return }
        guard self.export == nil else { self.reloadAfterOperation = true; return }
        self.operation = .loading
        if !keepsMessage { self.errorMessage = nil }
        self.ready = false
        let generation = self.generation
        let state = self.workerState
        let prepare = !self.prepared
        self.worker.async {
            let result = Result { () -> Snapshot in
                let store = try state.storage.get()
                if prepare { try store.prepare() }
                return try Self.snapshot(store)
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

    func chooseIPA(_ url: URL, selection: GGSigningFileSelection, installAutomatically: Bool = false) {
        guard self.consumeFileSelection(selection) else { return }
        self.chooseIPA(url)
        if installAutomatically, self.selectedIPA != nil {
            self.automaticImport = true
            self.addToLibrary()
        }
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

    func chooseIPA(_ url: URL) {
        guard self.canChooseFile else { return }
        self.errorMessage = nil
        self.progress = 0
        // URL-only selection, including for missing/offline files. No worker or file I/O.
        self.automaticImport = false
        self.selectedIPA = url
    }

    func addToLibrary() {
        guard self.ready, !self.isBusy, let url = self.selectedIPA else { return }
        self.operation = .importing
        self.errorMessage = nil
        self.progress = 0
        let generation = self.generation
        let cancellation = GGSigningCancellation()
        self.cancellation = cancellation
        let state = self.workerState
        let automatic = self.automaticImport
        self.worker.async {
            let mutation = Result { () -> GGSigningApplication in
                try cancellation.check()
                let store = try state.storage.get()
                var reportedProgress = -1.0
                let pending = try state.reader.analyze(url, store: store, cancellation: cancellation) { value in
                    guard value.isFinite else { return }
                    let quantized = (min(1, max(0, value)) * 100).rounded(.down) / 100
                    guard quantized > reportedProgress else { return }
                    reportedProgress = quantized
                    DispatchQueue.main.async {
                        guard self.generation == generation, self.operation == .importing,
                              (try? cancellation.check()) != nil else { return }
                        self.progress = max(self.progress, quantized)
                    }
                }
                // The pending directory exists only on the serial worker, after confirmation.
                // Failed/cancelled commits discard it; a completed rename has nothing to discard.
                defer { try? store.discard(pending) }
                try cancellation.check()
                // Selecting the same IPA again retries the existing application,
                // retaining its signed revision and installation history.
                if automatic, let existing = try store.load().first(where: { $0.archiveSHA256 == pending.application.archiveSHA256 }) {
                    return existing
                }
                DispatchQueue.main.async {
                    if self.generation == generation, self.operation == .importing { self.operation = .committing }
                }
                try store.commit(pending, cancellation: cancellation)
                return pending.application
            }
            let refresh: Result<Snapshot, Error>?
            if case .success = mutation { refresh = Result { try Self.snapshot(state.storage.get()) } }
            else { refresh = nil }
            DispatchQueue.main.async {
                self.operation = nil
                self.cancellation = nil
                defer { self.reloadIfNeeded() }
                guard self.generation == generation else { return }
                switch mutation {
                case let .success(application):
                    self.selectedIPA = nil
                    self.automaticImport = false
                    self.remember(application)
                    self.applyRefresh(refresh)
                    if automatic, self.ready {
                        if self.currentApplication?.isUpdated(by: application) == true { self.offer = .update(application.id) }
                        else { self.signAndInstall(id: application.id) }
                    }
                case let .failure(error):
                    if automatic { self.selectedIPA = nil; self.automaticImport = false }
                    if (try? cancellation.check()) != nil { self.fail(error) }
                }
            }
        }
    }

    func discardPending() {
        guard !self.isBusy else { return }
        self.selectedIPA = nil
        self.automaticImport = false
        self.errorMessage = nil
        self.reloadIfNeeded()
    }

    func remove(id: UUID) {
        guard self.canChooseFile, self.applications.contains(where: { $0.id == id }) else { return }
        self.operation = .removing
        self.errorMessage = nil
        let generation = self.generation
        let state = self.workerState
        self.worker.async {
            // Approved removal is atomic and is not cancelled by closing the controller.
            let mutation = Result { try state.storage.get().remove(id: id) }
            let refresh: Result<Snapshot, Error>?
            if case .success = mutation { refresh = Result { try Self.snapshot(state.storage.get()) } }
            else { refresh = nil }
            DispatchQueue.main.async {
                self.operation = nil
                defer { self.reloadIfNeeded() }
                guard self.generation == generation else { return }
                switch mutation {
                case .success:
                    self.applications.removeAll(where: { $0.id == id })
                    self.icons.removeValue(forKey: id)
                    self.installedInThisSession.remove(id)
                    self.installationReceipts.removeValue(forKey: id)
                    self.revisions.removeValue(forKey: id)
                    if self.pendingInstallID == id { self.clearPendingInstall() }
                    self.applyRefresh(refresh)
                case let .failure(error): self.fail(error)
                }
            }
        }
    }

    func exportOriginal(id: UUID, signed: Bool = false) {
        guard self.canChooseFile, self.applications.contains(where: { $0.id == id }) else { return }
        self.operation = .exporting
        self.errorMessage = nil
        let generation = self.generation
        let cancellation = GGSigningCancellation()
        self.cancellation = cancellation
        let state = self.workerState
        self.worker.async {
            let result = Result { () -> URL in
                let store = try state.storage.get()
                if signed {
                    guard let concrete = store as? GGSigningStorage else { throw GGSigningError.storage }
                    return try concrete.createSignedExport(id: id, cancellation: cancellation)
                }
                return try store.createExport(id: id, cancellation: cancellation)
            }
            DispatchQueue.main.async {
                self.operation = nil
                self.cancellation = nil
                defer { self.reloadIfNeeded() }
                switch result {
                case let .success(url):
                    if self.generation == generation, (try? cancellation.check()) != nil {
                        self.export = Export(url: url, generation: generation)
                    } else {
                        self.worker.async { try? state.storage.get().discardExport(url) }
                    }
                case let .failure(error):
                    if self.generation == generation, (try? cancellation.check()) != nil { self.fail(error) }
                }
            }
        }
    }

    func importPairing(_ url: URL, selection: GGSigningFileSelection) {
        guard self.consumeFileSelection(selection), self.canChooseFile, GGSigningOnDeviceInstaller.isAvailable else { return }
        self.runDeviceOperation(.pairing) { _, cancellation in
            let data = try GGSigningMaterialFiles.read(url, byteLimit: GGSigningOnDeviceInstaller.pairingByteLimit,
                                                       cancellation: cancellation)
            try cancellation.check()
            try GGSigningOnDeviceInstaller.savePairing(data)
            return GGSigningOnDeviceInstaller.deviceIdentifier(from: data)
        } completed: { device in
            self.hasDevicePairing = true
            self.pairingDeviceID = device
            GGSigningAutomaticRenewal.shared.materialsDidChange()
            self.resumePendingInstall()
        }
    }

    static func canInstall(_ application: GGSigningApplication, at now: Date = Date()) -> Bool {
        guard application.mainBundle != nil else { return false }
        return application.bundles.allSatisfy { bundle in
            let signed = !bundle.slices.isEmpty && bundle.slices.allSatisfy { $0.hasCodeSignature && !$0.encrypted }
            return signed && (bundle.kind == .framework || (bundle.profile?.expirationDate ?? .distantPast) > now)
        } && application.dynamicLibraries.allSatisfy { library in
            !library.slices.isEmpty && library.slices.allSatisfy { $0.hasCodeSignature && !$0.encrypted }
        }
    }

    func install(id: UUID) {
        guard self.canChooseFile else { self.errorMessage = GGStrings.SigningManager.installBlocked; return }
        guard GGSigningOnDeviceInstaller.isAvailable else { self.errorMessage = GGStrings.SigningManager.installUnavailableError; return }
        guard let application = self.applications.first(where: { $0.id == id }) else { return }
        guard self.tunnelIsReady(orAfterwards: { $0.install(id: id) }) else { return }
        let locallySigned = (self.revisions[id]?.expiresAt ?? .distantPast) > Date()
        guard locallySigned || Self.canInstall(application) else { self.errorMessage = GGStrings.SigningManager.installNotLocallySignedError; return }
        if locallySigned, self.pairingDeviceID != nil {
            self.signAndInstall(id: id)
            return
        }
        self.runDeviceOperation(.installing, onFailure: { [weak self] error in
            guard let self, self.pairingDeviceID != nil,
                  case .signatureRejected? = error as? GGSigningOnDeviceInstaller.Failure else { return false }
            self.signAndInstall(id: id)
            return true
        }) { storage, cancellation in
            if locallySigned {
                guard let concrete = storage as? GGSigningStorage else { throw GGSigningError.storage }
                try Self.installSignedCopy(id: id, storage: concrete, cancellation: cancellation)
                return
            }
            let url = try storage.createExport(id: id, cancellation: cancellation)
            defer { try? storage.discardExport(url) }
            try GGSigningOnDeviceInstaller.installSignedArchive(url, cancellation: cancellation)
            if let concrete = storage as? GGSigningStorage, let pairing = try GGSigningOnDeviceInstaller.loadPairing(),
               let device = GGSigningOnDeviceInstaller.deviceIdentifier(from: pairing), let bundle = application.mainBundle {
                let expiry = application.bundles.compactMap { $0.profile?.expirationDate }.min()
                try concrete.recordInstallation(id: id, receipt: GGSigningInstallationReceipt(revisionID: nil, bundleIdentifier: bundle.bundleIdentifier,
                    deviceUDID: device, installedAt: Date(), expiresAt: expiry))
            }
        } completed: { _ in
            self.hasDevicePairing = true
            self.installedInThisSession.insert(id)
            self.successMessage = GGStrings.SigningManager.installSuccess
            self.refreshInstallationReceipts()
        }
    }

    func signLocally(id: UUID, deviceUDID: String, revokeCertificateID: String? = nil) {
        guard let application = self.applications.first(where: { $0.id == id }) else { return }
        let preserveIdentity = self.currentApplication?.matches(application) == true
        let expiry = preserveIdentity ? self.currentApplicationExpiry : self.revisions[id]?.expiresAt
        self.signLocally([LocalSigningRequest(id: id, expiry: expiry, preserveInstalledIdentity: preserveIdentity)], deviceUDID: deviceUDID, batch: false, revokeCertificateID: revokeCertificateID)
    }

    /// Asks before the certificate of another installer is given up: other applications signed with it stop opening.
    func offerCertificateReplacement() {
        guard self.canReplaceCertificate, !self.isBusy else { return }
        self.errorMessage = nil
        self.successMessage = nil
        self.offer = .certificateReplacement
    }

    /// Gives FlashGram its own certificate: revokes the one of the other installer, signs FlashGram again and
    /// installs it. iOS closes FlashGram at the end, and the pending installation goes on after the next launch.
    func replaceCertificate() {
        self.offer = nil
        guard self.canReplaceCertificate, let device = self.pairingDeviceID else { return }
        if let id = self.pendingInstallID {
            GGSigningCertificateReplacement.remember(.init(id: id, requestedAt: Date()))
        }
        self.refreshCurrentApplication(install: true, deviceUDID: device, replacingCertificate: true)
    }

    func dismissMessage() {
        self.errorMessage = nil
        self.successMessage = nil
        self.offer = nil
    }

    private func beginCertificateReplacement() {
        self.isReplacingCertificate = true
        let application = UIApplication.shared
        // Locking the screen would interrupt the signing half way.
        self.idleTimerWasDisabled = application.isIdleTimerDisabled
        application.isIdleTimerDisabled = true
        self.replacementTask = application.beginBackgroundTask(withName: "FlashGram certificate") { [weak self] in
            self?.cancellation?.cancel()
            self?.endCertificateReplacement()
        }
    }

    private func endCertificateReplacement() {
        guard self.isReplacingCertificate else { return }
        self.isReplacingCertificate = false
        self.certificateReplacementUnfinished = GGSigningCertificateReplacement.started() != nil
        UIApplication.shared.isIdleTimerDisabled = self.idleTimerWasDisabled
        if self.replacementTask != .invalid {
            UIApplication.shared.endBackgroundTask(self.replacementTask)
            self.replacementTask = .invalid
        }
    }

    private func recordReplacementFailure(_ error: Error) {
        guard (error as? GGSigningError) != .cancelled else { return }
        let reason = error is GGSigningOnDeviceInstaller.Failure
            ? GGSigningUI.deviceErrorText(error, pairing: false) : GGSigningUI.localSigningErrorText(error)
        if self.pendingInstallID != nil { self.installRepair = .certificate }
        guard GGSigningCertificateReplacement.started() != nil else {
            // Nothing has changed yet, so nothing has to go on after the next launch.
            GGSigningCertificateReplacement.remember(nil)
            self.errorMessage = reason
            return
        }
        self.certificateReplacementUnfinished = true
        self.errorMessage = GGStrings.SigningManager.certificateReplaceUnfinished + "\n\n" + reason
    }

    func refreshCurrentApplication(install: Bool, deviceUDID: String, revokeCertificateID: String? = nil, replacingCertificate: Bool = false) {
        guard self.canChooseFile, let current = self.currentApplication else { return }
        let device = deviceUDID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard Self.validDeviceIdentifier(device) else {
            self.errorMessage = GGStrings.SigningManager.localSigningDeviceRequired
            return
        }
        if install {
            guard self.tunnelIsReady(orAfterwards: {
                $0.refreshCurrentApplication(install: install, deviceUDID: device, revokeCertificateID: revokeCertificateID, replacingCertificate: replacingCertificate)
            }) else { return }
        }
        let deviceName = UIDevice.current.name
        let isIPad = UIDevice.current.userInterfaceIdiom == .pad
        if replacingCertificate { self.beginCertificateReplacement() }
        self.runAsyncSigningOperation(
            afterSignIn: replacingCertificate ? nil : {
                $0.refreshCurrentApplication(install: install, deviceUDID: device, revokeCertificateID: revokeCertificateID)
            },
            onCertificateLimit: { [weak self] certs in
                self?.certificateRevocationPrompt = CertificateRevocationPrompt(certificates: certs) { chosenID in
                    self?.refreshCurrentApplication(install: install, deviceUDID: device, revokeCertificateID: chosenID, replacingCertificate: replacingCertificate)
                }
            },
            perform: { [weak self] cancellation in
                guard let self else { throw GGSigningError.cancelled }
                let prep = try await self.runOnWorker { storage -> (application: GGSigningApplication, root: URL, expiry: Date?) in
                    guard let concrete = storage as? GGSigningStorage else { throw GGSigningError.storage }
                    if install { try Self.checkPairedDevice(device) }
                    if replacingCertificate {
                        // Without a working connection FlashGram could not be installed again.
                        guard try GGSigningOnDeviceInstaller.isInstalled(bundleIdentifier: current.bundleIdentifier, cancellation: cancellation) else {
                            throw GGSigningOnDeviceInstaller.Failure.missingPairing
                        }
                    }
                    let application = try concrete.importInstalledApplication(current, cancellation: cancellation) { fraction in
                        DispatchQueue.main.async {
                            guard self.cancellation === cancellation else { return }
                            self.progress = max(self.progress, fraction * 0.2)
                        }
                    }
                    if replacingCertificate {
                        try concrete.checkInstalledSignature(id: application.id, current: current, deviceUDID: device, cancellation: cancellation)
                        // Any profile of the new certificate will do, even one that ends sooner.
                        return (application, concrete.root, nil)
                    }
                    let installedExpiry = application.mainBundle?.profile?.expirationDate ?? current.expiresAt
                    return (application, concrete.root, installedExpiry)
                }

                self.operation = .signing
                let baseProgress = max(self.progress, 0.35)
                self.progress = baseProgress
                let request = LocalSigningRequest(id: prep.application.id, expiry: prep.expiry, preserveInstalledIdentity: true)
                let revision = try await self.signPrepared(request,
                    root: prep.root, device: device, deviceName: deviceName, isIPad: isIPad, cancellation: cancellation,
                    progressStart: baseProgress, progressRange: 1.0 - baseProgress, revokeCertificateID: revokeCertificateID,
                    replacingCertificate: replacingCertificate)
                if install {
                    let installed = await self.installWithRecovery(request, revision: revision, root: prep.root, device: device,
                        deviceName: deviceName, isIPad: isIPad, cancellation: cancellation, revokeCertificateID: revokeCertificateID)
                    return (prep.application, installed.0, installed.1 as Result<Void, Error>?)
                }
                return (prep.application, revision, nil as Result<Void, Error>?)
            },
            onFailure: replacingCertificate ? { [weak self] error in self?.recordReplacementFailure(error) } : nil,
            completed: { application, revision, installation in
                self.remember(application)
                self.revisions[application.id] = revision
                if replacingCertificate, let installation {
                    switch installation {
                    case .success:
                        // iOS normally closes FlashGram before this point.
                        GGSigningCertificateReplacement.end()
                        self.certificateReplacementUnfinished = false
                        self.finishInstallation(installation, id: application.id)
                        self.resumePendingInstall()
                    case let .failure(error): self.recordReplacementFailure(error)
                    }
                } else if let installation {
                    self.finishInstallation(installation, id: application.id)
                } else {
                    self.exportOriginal(id: application.id, signed: true)
                }
            }
        )
    }

    func exportInstalledApplication() {
        guard self.canChooseFile, let current = self.currentApplication else { return }
        self.runDeviceOperation(.exporting) { storage, cancellation in
            guard let concrete = storage as? GGSigningStorage else { throw GGSigningError.storage }
            return try concrete.importInstalledApplication(current, cancellation: cancellation, progress: { _ in })
        } completed: { application in
            self.remember(application)
            self.exportOriginal(id: application.id)
        }
    }

    private func remember(_ application: GGSigningApplication) {
        if !self.applications.contains(where: { $0.id == application.id }) {
            self.applications.insert(application, at: 0)
        }
    }

    /// What the buttons of an application call. Another version of FlashGram replaces the running one, so it is confirmed first.
    func startInstallation(id: UUID, renew: Bool) {
        guard self.canChooseFile, let application = self.applications.first(where: { $0.id == id }) else { return }
        if self.replacesCurrentApplication(application) { self.offer = .update(id) }
        else { self.signAndInstall(id: id, renew: renew) }
    }

    func signAndInstall(id: UUID, renew: Bool = false, revokeCertificateID: String? = nil) {
        guard self.canChooseFile, self.applications.contains(where: { $0.id == id }) else { return }
        self.pendingInstallID = id
        self.pendingRenewal = renew
        self.installRepair = nil
        self.errorMessage = nil
        self.successMessage = nil
        guard GGSigningOnDeviceInstaller.isAvailable else {
            self.recordInstallFailure(GGSigningOnDeviceInstaller.Failure.unavailable)
            return
        }
        guard self.tunnelIsReady(orAfterwards: { $0.signAndInstall(id: id, renew: renew, revokeCertificateID: revokeCertificateID) }) else { return }
        guard let device = self.pairingDeviceID else {
            // Resolve the device using the saved file, even when the file has no UDID.
            self.runDeviceOperation(.pairing, onFailure: { [weak self] error in
                self?.recordInstallFailure(error)
                return true
            }) { _, cancellation in
                try GGSigningOnDeviceInstaller.resolvePairingDevice(cancellation: cancellation)
            } completed: { device in
                self.hasDevicePairing = true
                self.pairingDeviceID = device
                guard self.pendingInstallID == id else { return }
                self.signAndInstall(id: id, renew: renew, revokeCertificateID: revokeCertificateID)
            }
            return
        }
        let preserveIdentity = self.applications.first(where: { $0.id == id })
            .map { self.currentApplication?.matches($0) == true } ?? false
        let installedExpiry = renew ? (self.installedExpiry(id: id) ?? self.revisions[id]?.expiresAt) : nil
        let deviceName = UIDevice.current.name
        let isIPad = UIDevice.current.userInterfaceIdiom == .pad
        self.runAsyncSigningOperation(
            onCertificateLimit: { [weak self] certs in
                self?.certificateRevocationPrompt = CertificateRevocationPrompt(certificates: certs) { chosenID in
                    self?.signAndInstall(id: id, renew: renew, revokeCertificateID: chosenID)
                }
            },
            perform: { [weak self] cancellation in
                guard let self else { throw GGSigningError.cancelled }
                let prep = try await self.runOnWorker { storage -> (root: URL, revision: GGSigningLocalRevision?) in
                    try Self.checkPairedDevice(device)
                    guard let concrete = storage as? GGSigningStorage else { throw GGSigningError.storage }
                    let revision = try concrete.localRevision(id: id)
                    return (concrete.root, revision.flatMap { $0.expiresAt > Date() ? $0 : nil })
                }

                self.operation = .signing
                let baseProgress = max(self.progress, 0.25)
                self.progress = baseProgress
                let request = LocalSigningRequest(id: id, expiry: installedExpiry, preserveInstalledIdentity: preserveIdentity)
                let revision: GGSigningLocalRevision
                if let existing = prep.revision, existing.isCurrentRecipe, installedExpiry.map({ existing.expiresAt > $0 }) ?? true {
                    revision = existing
                } else {
                    revision = try await self.signPrepared(request, root: prep.root, device: device, deviceName: deviceName,
                        isIPad: isIPad, cancellation: cancellation, progressStart: baseProgress, progressRange: 1.0 - baseProgress,
                        revokeCertificateID: revokeCertificateID)
                }
                return await self.installWithRecovery(request, revision: revision, root: prep.root, device: device,
                    deviceName: deviceName, isIPad: isIPad, cancellation: cancellation, revokeCertificateID: revokeCertificateID)
            },
            onFailure: { [weak self] error in self?.recordInstallFailure(error) },
            completed: { revision, installation in
                self.revisions[id] = revision
                self.finishInstallation(installation, id: id)
            }
        )
    }

    nonisolated private static func checkPairedDevice(_ device: String) throws {
        guard GGSigningOnDeviceInstaller.isAvailable else { throw GGSigningOnDeviceInstaller.Failure.unavailable }
        guard let pairing = try GGSigningOnDeviceInstaller.loadPairing(),
              let pairedDevice = GGSigningOnDeviceInstaller.deviceIdentifier(from: pairing),
              pairedDevice.caseInsensitiveCompare(device) == .orderedSame else { throw GGSigningOnDeviceInstaller.Failure.missingPairing }
    }

    nonisolated private static func installSignedCopy(id: UUID, storage: GGSigningStorage, cancellation: GGSigningCancellation) throws {
        try GGSigningOnDeviceInstaller.installLibraryRevision(id: id, storage: storage, cancellation: cancellation)
    }

    private func installPrepared(id: UUID, cancellation: GGSigningCancellation) async -> Result<Void, Error> {
        self.operation = .installing
        do {
            try await self.runOnWorker { storage in
                guard let concrete = storage as? GGSigningStorage else { throw GGSigningError.storage }
                try Self.installSignedCopy(id: id, storage: concrete, cancellation: cancellation)
            }
            return .success(())
        } catch {
            return .failure(error)
        }
    }

    private func installWithRecovery(_ request: LocalSigningRequest, revision: GGSigningLocalRevision, root: URL,
                                     device: String, deviceName: String, isIPad: Bool, cancellation: GGSigningCancellation,
                                     revokeCertificateID: String?) async -> (GGSigningLocalRevision, Result<Void, Error>) {
        let first = await self.installPrepared(id: request.id, cancellation: cancellation)
        guard case let .failure(error) = first,
              case .signatureRejected? = error as? GGSigningOnDeviceInstaller.Failure else { return (revision, first) }
        do {
            try cancellation.check()
            let renewed = try await self.signPrepared(request, root: root, device: device, deviceName: deviceName, isIPad: isIPad,
                cancellation: cancellation, progressStart: self.progress, progressRange: 1.0 - self.progress,
                revokeCertificateID: revokeCertificateID, refreshRejectedSignature: true)
            let installation = await self.installPrepared(id: request.id, cancellation: cancellation)
            return (renewed, installation)
        } catch {
            return (revision, .failure(error))
        }
    }

    private func finishInstallation(_ result: Result<Void, Error>, id: UUID) {
        switch result {
        case .success:
            self.installedInThisSession.insert(id)
            if self.pendingInstallID == id { self.clearPendingInstall() }
            self.successMessage = self.withRevokedCertificates(GGStrings.SigningManager.installSuccess)
            self.refreshInstallationReceipts()
        case let .failure(error):
            guard (error as? GGSigningError) != .cancelled else { return }
            self.recordInstallFailure(error)
        }
    }

    private func recordInstallFailure(_ error: Error) {
        if let failure = error as? GGSigningOnDeviceInstaller.Failure {
            switch failure {
            case .missingPairing, .invalidPairing, .pairingRefused:
                self.installRepair = .pairing
                self.pairingDeviceID = nil
                self.hasDevicePairing = false
            case .connectionUnavailable, .tunnelOff, .deviceSilent, .uploadFailed: self.installRepair = .connection
            default: self.installRepair = .retry
            }
            self.errorMessage = GGSigningUI.deviceErrorText(error, pairing: false)
            return
        }
        if let provisioning = error as? GGSigningProvisioningError {
            switch provisioning {
            case _ where Self.needsAccount(provisioning):
                self.installRepair = .account
                Self.endSession(after: provisioning)
            case .currentApplicationCertificate:
                if self.canReplaceCertificate {
                    self.installRepair = .certificate
                    self.offer = .certificateReplacement
                    return
                }
                self.installRepair = .materials
            case .teamMismatch, .material: self.installRepair = .materials
            default: self.installRepair = .retry
            }
        } else if let local = error as? GGSigningLocalError {
            switch local {
            case .missingMaterials, .incompatibleMaterials, .renewalMaterialsRequired, .invalidProfile:
                self.installRepair = GGSigningAccountViewModel.shared.isSignedIn ? .materials : .account
            default: self.installRepair = .retry
            }
        } else {
            self.installRepair = .retry
        }
        self.errorMessage = GGSigningUI.localSigningErrorText(error)
    }

    func resumePendingInstall() {
        guard let id = self.pendingInstallID, self.canChooseFile else { return }
        self.signAndInstall(id: id, renew: self.pendingRenewal)
    }

    private func clearPendingInstall() {
        if let id = self.pendingInstallID, GGSigningCertificateReplacement.installation()?.id == id {
            GGSigningCertificateReplacement.remember(nil)
        }
        self.pendingInstallID = nil
        self.installRepair = nil
        self.pendingRenewal = false
    }

    nonisolated private static func validDeviceIdentifier(_ value: String) -> Bool {
        (20...64).contains(value.count) && value.allSatisfy({ $0.isASCII && ($0.isHexDigit || $0 == "-") })
    }

    func renewApplication(id: UUID, deviceUDID: String) {
        let expiry = self.installedExpiry(id: id) ?? self.revisions[id]?.events.map(\.expiresAt).min()
        let preserve = self.applications.first(where: { $0.id == id }).map { self.currentApplication?.matches($0) == true } ?? false
        self.signLocally([LocalSigningRequest(id: id, expiry: expiry, preserveInstalledIdentity: preserve)], deviceUDID: deviceUDID, batch: true)
    }

    func renewExpiringSignatures(deviceUDID: String, revokeCertificateID: String? = nil) {
        let requests = self.expiringApplications.map { app in
            let preserve = self.applications.first(where: { $0.id == app.id }).map { self.currentApplication?.matches($0) == true } ?? false
            return LocalSigningRequest(id: app.id, expiry: app.expiry, preserveInstalledIdentity: preserve)
        }
        self.signLocally(requests, includeCurrent: self.currentApplicationNeedsRenewal, deviceUDID: deviceUDID, batch: true, revokeCertificateID: revokeCertificateID)
    }

    func renewAllSignatures(deviceUDID: String, revokeCertificateID: String? = nil) {
        let requests = self.renewableApplications.map { application -> LocalSigningRequest in
            let expiry = self.installedExpiry(id: application.id) ?? self.revisions[application.id]?.expiresAt
            let preserve = self.currentApplication?.matches(application) == true
            return LocalSigningRequest(id: application.id, expiry: expiry, preserveInstalledIdentity: preserve)
        }
        if requests.isEmpty, self.currentApplication != nil {
            let trimmed = deviceUDID.trimmingCharacters(in: .whitespacesAndNewlines)
            let canInstall = GGSigningOnDeviceInstaller.isAvailable
                && self.pairingDeviceID?.caseInsensitiveCompare(trimmed) == .orderedSame
            self.refreshCurrentApplication(install: canInstall, deviceUDID: trimmed, revokeCertificateID: revokeCertificateID)
            return
        }
        self.signLocally(requests, includeCurrent: self.currentApplication != nil, deviceUDID: deviceUDID, batch: true, revokeCertificateID: revokeCertificateID)
    }

    private struct LocalSigningRequest: Sendable {
        let id: UUID
        let expiry: Date?
        let preserveInstalledIdentity: Bool
    }

    private func signPrepared(_ request: LocalSigningRequest, root: URL, device: String, deviceName: String, isIPad: Bool,
                              cancellation: GGSigningCancellation, progressStart: Double, progressRange: Double,
                              revokeCertificateID: String? = nil, replacingCertificate: Bool = false, refreshRejectedSignature: Bool = false,
                              allowProvisioningRecovery: Bool = true) async throws -> GGSigningLocalRevision {
        self.operation = .signing
        defer {
            GGSigningMaterialsViewModel.shared.load()
            GGSigningAccountViewModel.shared.load()
        }
        return try await GGSigningProvisioner.signWithRecovery(id: request.id, materialsRoot: root, deviceUDID: device,
            deviceName: deviceName, isIPad: isIPad, laterThan: request.expiry, preservingInstalledIdentity: request.preserveInstalledIdentity,
            cancellation: cancellation, revokeCertificateID: revokeCertificateID, replacingCurrentCertificate: replacingCertificate,
            refreshRejectedSignature: refreshRejectedSignature,
            allowProvisioningRecovery: allowProvisioningRecovery, onProvisioning: {
                DispatchQueue.main.async {
                    guard self.cancellation === cancellation else { return }
                    self.operation = .provisioning
                }
            }, onCertificateRevoked: self.certificateRevoked(cancellation), onMaterialChange: { change in
                DispatchQueue.main.async {
                    GGSigningExpiryReminders.shared.materialsChanged(change)
                    GGSigningAutomaticRenewal.shared.materialsDidChange()
                }
            }, progress: { fraction in
                DispatchQueue.main.async {
                    guard self.cancellation === cancellation else { return }
                    if self.operation == .provisioning { self.operation = .signing }
                    self.progress = max(self.progress, progressStart + fraction * progressRange)
                }
            })
    }

    private func signLocally(_ requests: [LocalSigningRequest], includeCurrent: Bool = false, deviceUDID: String, batch: Bool, revokeCertificateID: String? = nil) {
        let device = deviceUDID.trimmingCharacters(in: .whitespacesAndNewlines)
        let current = includeCurrent ? self.currentApplication : nil
        let currentExpiry = includeCurrent ? self.currentApplicationExpiry : nil
        guard self.canChooseFile, !requests.isEmpty || current != nil else { return }
        guard Self.validDeviceIdentifier(device) else {
            self.errorMessage = GGStrings.SigningManager.localSigningDeviceRequired
            return
        }
        let deviceName = UIDevice.current.name
        let isIPad = UIDevice.current.userInterfaceIdiom == .pad
        let paired = GGSigningOnDeviceInstaller.isAvailable && self.pairingDeviceID?.caseInsensitiveCompare(device) == .orderedSame
        let installCurrent = includeCurrent && paired
        if batch && paired {
            guard self.tunnelIsReady(orAfterwards: {
                $0.signLocally(requests, includeCurrent: includeCurrent, deviceUDID: device, batch: batch, revokeCertificateID: revokeCertificateID)
            }) else { return }
        }
        let installedReceipts = self.installationReceipts.filter { $0.value.deviceUDID.caseInsensitiveCompare(device) == .orderedSame }
        let afterSignIn: (GGSigningViewModel) -> Void = {
            $0.signLocally(requests, includeCurrent: includeCurrent, deviceUDID: device, batch: batch, revokeCertificateID: revokeCertificateID)
        }
        self.runAsyncSigningOperation(
            afterSignIn: afterSignIn,
            onCertificateLimit: { [weak self] certs in
                self?.certificateRevocationPrompt = CertificateRevocationPrompt(certificates: certs) { chosenID in
                    self?.signLocally(requests, includeCurrent: includeCurrent, deviceUDID: device, batch: batch, revokeCertificateID: chosenID)
                }
            },
            perform: { [weak self] cancellation in
                guard let self else { throw GGSigningError.cancelled }
                let prep = try await self.runOnWorker { storage -> (root: URL, resolvedRequests: [LocalSigningRequest], importedCurrent: GGSigningApplication?, targets: [GGSigningProvisioningBundleTarget], minimumExpiry: Date?) in
                    guard let concrete = storage as? GGSigningStorage else { throw GGSigningError.storage }
                    var resolvedRequests = requests
                    var importedCurrent: GGSigningApplication?
                    if let current {
                        let imported = try concrete.importInstalledApplication(current, cancellation: cancellation, progress: { _ in })
                        importedCurrent = imported
                        let exp = currentExpiry ?? imported.mainBundle?.profile?.expirationDate ?? current.expiresAt
                        if !resolvedRequests.contains(where: { $0.id == imported.id }) {
                            resolvedRequests.insert(LocalSigningRequest(id: imported.id, expiry: exp, preserveInstalledIdentity: true), at: 0)
                        }
                    }
                    var mergedTargets: [GGSigningProvisioningBundleTarget] = []
                    var seenBundleIDs = Set<String>()
                    var latestExpiry: Date?
                    for request in resolvedRequests where batch {
                        try cancellation.check()
                        if let (application, inspections) = try? concrete.inspectSigningEntitlements(id: request.id, deviceUDID: device,
                            preservingInstalledIdentity: request.preserveInstalledIdentity, cancellation: cancellation) {
                            let targets = (try? GGSigningProvisioner.targetsRequiringProvisioning(for: application, inspections: inspections,
                                deviceUDID: device, materialsRoot: concrete.root, laterThan: request.expiry,
                                cancellation: cancellation, allowIdentityRewrite: !request.preserveInstalledIdentity)) ?? []
                            try cancellation.check()
                            if !targets.isEmpty, let exp = request.expiry {
                                latestExpiry = latestExpiry.map { max($0, exp) } ?? exp
                            }
                            for target in targets where seenBundleIDs.insert(target.bundleIdentifier).inserted {
                                mergedTargets.append(target)
                            }
                        }
                    }
                    return (concrete.root, resolvedRequests, importedCurrent, mergedTargets, latestExpiry)
                }

                let provisioningFailure: Error?
                do {
                    try await self.maybeProvision(
                        targets: prep.targets,
                        deviceUDID: device,
                        deviceName: deviceName,
                        isIPad: isIPad,
                        minimumExpiry: prep.minimumExpiry,
                        revokeCertificateID: revokeCertificateID,
                        materialsRoot: prep.root,
                        cancellation: cancellation
                    )
                    provisioningFailure = nil
                } catch {
                    guard batch else { throw error }
                    try cancellation.check()
                    // Continue with locally available materials if one portal
                    // operation failed. Keep the original failure for the user.
                    provisioningFailure = error
                }

                self.operation = .signing
                let baseProgress = max(self.progress, 0.25)
                self.progress = baseProgress
                let resolvedRequests = prep.resolvedRequests
                let importedCurrent = prep.importedCurrent
                var completed: [UUID: GGSigningLocalRevision] = [:]
                var failures = 0
                var firstError: Error?
                let step = (1.0 - baseProgress) / Double(max(1, resolvedRequests.count))
                let canRetryProvisioningPerItem: Bool
                switch provisioningFailure as? GGSigningProvisioningError {
                case nil, .bundleIdentifierUnavailable?, .invalidBundleIdentifier?:
                    canRetryProvisioningPerItem = true
                default:
                    canRetryProvisioningPerItem = false
                }
                for (index, request) in resolvedRequests.enumerated() {
                    guard (try? cancellation.check()) != nil else { break }
                    do {
                        if let expiry = request.expiry, let existing = self.revisions[request.id], existing.isCurrentRecipe, existing.expiresAt > max(expiry, Date()) {
                            completed[request.id] = existing
                            continue
                        }
                        completed[request.id] = try await self.signPrepared(request, root: prep.root, device: device,
                            deviceName: deviceName, isIPad: isIPad, cancellation: cancellation,
                            progressStart: baseProgress + Double(index) * step, progressRange: step,
                            revokeCertificateID: revokeCertificateID,
                            allowProvisioningRecovery: canRetryProvisioningPerItem)
                    } catch {
                        guard (try? cancellation.check()) != nil else { break }
                        failures += 1
                        if firstError == nil {
                            switch error as? GGSigningLocalError {
                            case .missingMaterials?, .incompatibleMaterials?, .renewalMaterialsRequired?:
                                firstError = provisioningFailure ?? error
                            default:
                                firstError = error
                            }
                        }
                    }
                }
                if batch && paired {
                    for request in resolvedRequests where request.id != importedCurrent?.id {
                        guard let revision = completed[request.id], (try? cancellation.check()) != nil,
                              let bundle = installedReceipts[request.id]?.bundleIdentifier ?? self.revisions[request.id]?.bundleIdentifier else { continue }
                        do {
                            let remainsInstalled = try await self.runOnWorker { _ in
                                try GGSigningOnDeviceInstaller.isInstalled(bundleIdentifier: bundle, cancellation: cancellation)
                            }
                            if remainsInstalled {
                                let (newRevision, outcome) = await self.installWithRecovery(request, revision: revision, root: prep.root,
                                    device: device, deviceName: deviceName, isIPad: isIPad, cancellation: cancellation, revokeCertificateID: revokeCertificateID)
                                completed[request.id] = newRevision
                                try outcome.get()
                                self.refreshInstallationReceipts()
                            }
                        } catch {
                            failures += 1
                            if firstError == nil { firstError = error }
                        }
                    }
                }
                if installCurrent, let importedCurrent, let revision = completed[importedCurrent.id],
                   let request = resolvedRequests.first(where: { $0.id == importedCurrent.id }), (try? cancellation.check()) != nil {
                    let (installedRevision, result) = await self.installWithRecovery(request, revision: revision, root: prep.root,
                        device: device, deviceName: deviceName, isIPad: isIPad, cancellation: cancellation, revokeCertificateID: revokeCertificateID)
                    completed[importedCurrent.id] = installedRevision
                    if case let .failure(error) = result {
                        failures += 1
                        if firstError == nil { firstError = error }
                    }
                }
                if completed.isEmpty, let firstError { throw firstError }
                return (importedCurrent, completed, failures, firstError, (try? cancellation.check()) == nil)
            },
            completed: { result in
                let (importedCurrent, completed, failures, firstError, cancelled) = result
                if let importedCurrent {
                    self.remember(importedCurrent)
                }
                self.revisions.merge(completed) { _, revision in revision }
                guard !cancelled else { return }
                if batch {
                    let summary = GGStrings.SigningManager.localSigningBatchResult(signed: completed.count.formatted(), failed: failures.formatted())
                    if self.offerReplacement(for: firstError) { return }
                    if let firstError {
                        if Self.needsAccount(firstError) {
                            self.workWaitingForAccount = afterSignIn
                            Self.endSession(after: firstError)
                        }
                        let detail = firstError is GGSigningOnDeviceInstaller.Failure
                            ? GGSigningUI.deviceErrorText(firstError, pairing: false) : GGSigningUI.localSigningErrorText(firstError)
                        self.errorMessage = summary + "\n" + detail
                    } else {
                        self.successMessage = self.withRevokedCertificates(summary)
                    }
                } else {
                    self.successMessage = self.withRevokedCertificates(GGStrings.SigningManager.localSigningSuccess)
                }
            }
        )
    }

    /// Goes on with interrupted work without being asked.
    func resumeByItself(_ work: () -> Void) {
        self.resumesByItself = true
        defer { self.resumesByItself = false }
        work()
    }

    func retryAutomaticRenewal() {
        guard !self.isBusy, self.tunnelIsReady(orAfterwards: { _ in GGSigningAutomaticRenewal.shared.retry() }) else { return }
        GGSigningAutomaticRenewal.shared.retry()
    }

    /// Everything that installs reaches the iPhone through LocalDevVPN. If it is off, this opens LocalDevVPN, which
    /// starts the connection and comes back, and only then does the work. When that does not help, the work runs
    /// anyway and fails with the reason.
    private func tunnelIsReady(orAfterwards work: @escaping (GGSigningViewModel) -> Void) -> Bool {
        guard GGSigningOnDeviceInstaller.isAvailable, !GGSigningOnDeviceInstaller.isTunnelUp, self.tunnelTask == nil,
              !(self.resumesByItself && self.tunnelRequested), UIApplication.shared.applicationState == .active,
              let url = URL(string: "localdevvpn://enable?scheme=flashgram") else { return true }
        self.tunnelRequested = true
        self.operation = .connecting
        self.errorMessage = nil
        self.successMessage = nil
        self.tunnelTask = Task { @MainActor [weak self] in
            if await UIApplication.shared.open(url) {
                // Counts only the time spent in FlashGram: the user may stay in LocalDevVPN longer.
                var attempts = 30
                while attempts > 0, !Task.isCancelled {
                    let active = UIApplication.shared.applicationState == .active
                    if active, GGSigningOnDeviceInstaller.isTunnelUp { break }
                    if active { attempts -= 1 }
                    try? await Task.sleep(nanoseconds: 300_000_000)
                }
            }
            guard let self, !Task.isCancelled else { return }
            self.operation = nil
            work(self)
            self.tunnelTask = nil
            self.reloadIfNeeded()
        }
        return false
    }

    private func stopWaitingForTunnel() {
        guard let task = self.tunnelTask else { return }
        task.cancel()
        self.tunnelTask = nil
        self.operation = nil
        self.reloadIfNeeded()
    }

    private func offerReplacement(for error: Error?) -> Bool {
        guard case .currentApplicationCertificate? = error as? GGSigningProvisioningError, self.canReplaceCertificate else { return false }
        self.offer = .certificateReplacement
        return true
    }

    private func maybeProvision(targets: [GGSigningProvisioningBundleTarget],
                                deviceUDID: String,
                                deviceName: String,
                                isIPad: Bool,
                                minimumExpiry: Date?,
                                revokeCertificateID: String?,
                                materialsRoot: URL,
                                cancellation: GGSigningCancellation) async throws {
        guard !targets.isEmpty, let accountRoot = try? GGSigningAccountStorage.defaultRoot() else { return }
        let accountStorage = GGSigningAccountStorage(root: accountRoot)
        let prefs = accountStorage.loadPreferences()
        guard prefs.autoProvision, accountStorage.loadAccount() != nil else { return }

        self.operation = .provisioning
        self.progress = max(self.progress, 0.15)
        let outcome = try await GGSigningProvisioner.provision(
            targets: targets,
            deviceUDID: deviceUDID,
            deviceName: deviceName,
            isIPad: isIPad,
            minimumExpiry: minimumExpiry,
            revokeCertificateID: revokeCertificateID,
            materialsRoot: materialsRoot,
            accountStorage: accountStorage,
            cancellation: cancellation,
            onCertificateRevoked: self.certificateRevoked(cancellation),
            onMaterialChange: { change in
                DispatchQueue.main.async {
                    GGSigningExpiryReminders.shared.materialsChanged(change)
                    if case .upsert = change {
                        GGSigningAutomaticRenewal.shared.materialsDidChange()
                    }
                }
            }
        )
        GGSigningListedCertificate.remember(outcome.certificateSHA256)
        GGSigningMaterialsViewModel.shared.load()
        GGSigningAccountViewModel.shared.load()
    }

    private func certificateRevoked(_ cancellation: GGSigningCancellation) -> @Sendable (String) -> Void {
        return { name in
            DispatchQueue.main.async {
                guard self.cancellation === cancellation else { return }
                self.revokedCertificates.append(name)
            }
        }
    }

    /// Says which certificates are gone, since other programs may have used them.
    private func withRevokedCertificates(_ message: String) -> String {
        guard !self.revokedCertificates.isEmpty else { return message }
        let names = self.revokedCertificates.map { "«\($0)»" }.joined(separator: ", ")
        self.revokedCertificates = []
        return message + "\n\n" + GGStrings.SigningManager.certificatesReplaced(names: names)
    }

    private func runOnWorker<Value: Sendable>(_ work: @Sendable @escaping (GGSigningLibraryStore) throws -> Value) async throws -> Value {
        let state = self.workerState
        let queue = self.worker
        return try await withCheckedThrowingContinuation { continuation in
            queue.async {
                continuation.resume(with: Result { try work(state.storage.get()) })
            }
        }
    }

    private static func needsAccount(_ error: Error) -> Bool {
        switch error as? GGSigningProvisioningError {
        case .notSignedIn?, .unauthorized?, .portal(.unauthorized)?: return true
        default: return false
        }
    }

    private static func endSession(after error: Error) {
        guard error as? GGSigningProvisioningError != .notSignedIn else { return }
        GGSigningAccountViewModel.shared.sessionEnded()
    }

    var waitsForAccount: Bool { self.installRepair == .account || self.workWaitingForAccount != nil }

    func resumeAfterSignIn() {
        if self.installRepair == .account {
            self.resumePendingInstall()
        } else if let work = self.workWaitingForAccount, self.canChooseFile {
            self.workWaitingForAccount = nil
            work(self)
        }
    }

    private func runAsyncSigningOperation<Value>(afterSignIn: ((GGSigningViewModel) -> Void)? = nil,
                                                 onCertificateLimit: @escaping ([GGSigningApplePortalCertificate]) -> Void,
                                                 perform: @escaping @MainActor (GGSigningCancellation) async throws -> Value,
                                                 onFailure: ((Error) -> Void)? = nil,
                                                 completed: @escaping (Value) -> Void) {
        self.operation = .signing
        self.workWaitingForAccount = nil
        self.errorMessage = nil
        self.successMessage = nil
        self.revokedCertificates = []
        self.certificateRevocationPrompt = nil
        self.offer = nil
        self.progress = 0
        let cancellation = GGSigningCancellation()
        self.cancellation = cancellation
        let generation = self.generation
        self.activeTask = Task { @MainActor [weak self] in
            let result: Result<Value, Error>
            do {
                result = .success(try await perform(cancellation))
            } catch {
                result = .failure(error)
            }
            guard let self else { return }
            self.operation = nil
            self.cancellation = nil
            self.activeTask = nil
            self.endCertificateReplacement()
            defer { self.reloadIfNeeded() }
            guard self.generation == generation else { return }
            switch result {
            case let .success(value):
                completed(value)
            case let .failure(error):
                guard (error as? GGSigningError) != .cancelled, (try? cancellation.check()) != nil else { return }
                if case let .certificateLimitReached(certs)? = error as? GGSigningProvisioningError, !certs.isEmpty {
                    onCertificateLimit(certs)
                    return
                }
                if let onFailure { onFailure(error) }
                else if !self.offerReplacement(for: error) {
                    if Self.needsAccount(error) {
                        self.workWaitingForAccount = afterSignIn
                        Self.endSession(after: error)
                    }
                    self.errorMessage = !(error is GGSigningOnDeviceInstaller.Failure)
                        ? GGSigningUI.localSigningErrorText(error)
                        : GGSigningUI.deviceErrorText(error, pairing: false)
                }
            }
        }
    }

    private func runDeviceOperation<Value>(_ operation: Operation, onFailure: ((Error) -> Bool)? = nil,
                                           perform: @escaping (GGSigningLibraryStore, GGSigningCancellation) throws -> Value,
                                           completed: @escaping (Value) -> Void) {
        self.operation = operation
        self.errorMessage = nil
        self.successMessage = nil
        self.progress = 0
        let cancellation = GGSigningCancellation()
        self.cancellation = cancellation
        let state = self.workerState
        let generation = self.generation
        self.worker.async {
            let result = Result { try perform(state.storage.get(), cancellation) }
            DispatchQueue.main.async {
                self.operation = nil
                self.cancellation = nil
                defer { self.reloadIfNeeded() }
                guard self.generation == generation else { return }
                switch result {
                case let .success(value): completed(value)
                case let .failure(error):
                    guard (error as? GGSigningError) != .cancelled, (try? cancellation.check()) != nil else { return }
                    if onFailure?(error) == true { return }
                    self.errorMessage = operation == .signing && !(error is GGSigningOnDeviceInstaller.Failure)
                        ? GGSigningUI.localSigningErrorText(error)
                        : GGSigningUI.deviceErrorText(error, pairing: operation == .pairing)
                }
            }
        }
    }

    private func refreshInstallationReceipts() {
        let state = self.workerState
        let generation = self.generation
        self.worker.async {
            guard let concrete = (try? state.storage.get()) as? GGSigningStorage,
                  let apps = try? concrete.load() else { return }
            var receipts: [UUID: GGSigningInstallationReceipt] = [:]
            for app in apps {
                if let receipt = try? concrete.installationReceipt(id: app.id) { receipts[app.id] = receipt }
            }
            let updated = receipts
            DispatchQueue.main.async {
                guard self.generation == generation else { return }
                self.installationReceipts = updated
            }
        }
    }

    func updatePairingStatus() {
        guard GGSigningOnDeviceInstaller.isAvailable else { return }
        let generation = self.generation
        self.worker.async {
            let pairing = try? GGSigningOnDeviceInstaller.loadPairing()
            let available = pairing != nil
            let device = pairing.flatMap { GGSigningOnDeviceInstaller.deviceIdentifier(from: $0) }
            DispatchQueue.main.async {
                guard self.generation == generation else { return }
                self.hasDevicePairing = available
                self.pairingDeviceID = device
            }
        }
    }

    func finishExport(id: UUID) {
        // A late dismissal callback from an old picker must not delete a new export.
        guard let export = self.export, export.id == id else { return }
        self.export = nil
        let state = self.workerState
        // Cleanup failures are recovered at startup, not attributed to a later operation.
        self.worker.async { try? state.storage.get().discardExport(export.url) }
        self.reloadIfNeeded()
    }

    func cancel() {
        self.clearPendingInstall()
        self.stopWaitingForTunnel()
        self.cancellation?.cancel()
        self.activeTask?.cancel()
    }

    func pauseInstallation() {
        // iOS leaves half a minute in the background, which is worth more than starting over.
        guard !self.isReplacingCertificate else { return }
        self.cancellation?.cancel()
        self.activeTask?.cancel()
    }

    func close() {
        self.generation &+= 1
        self.fileSelection = nil
        // Leaving the screen does not take back a request that waits for the next launch.
        let waiting = GGSigningCertificateReplacement.installation()
        self.cancel()
        if waiting != nil { GGSigningCertificateReplacement.remember(waiting) }
        self.certificateRevocationPrompt = nil
        self.offer = nil
        self.selectedIPA = nil
        self.automaticImport = false
        self.reloadAfterOperation = false
        self.errorMessage = nil
        self.successMessage = nil
        self.applications = []
        self.icons = [:]
        self.revisions = [:]
        self.ready = false
        // A presented export is released only by its own picker callback, never while
        // Files may still be copying it. An unpresented late export is discarded above.
    }

    func filePickerFailed(_ error: Error) {
        let error = error as NSError
        guard !(error.domain == NSCocoaErrorDomain && error.code == CocoaError.userCancelled.rawValue) else { return }
        self.errorMessage = GGStrings.SigningManager.filePickerError
    }

    private func apply(_ snapshot: Snapshot) {
        self.applications = snapshot.applications
        self.icons = snapshot.icons
        self.revisions = snapshot.revisions
        self.installationReceipts = snapshot.receipts
        self.certificateReplacementUnfinished = snapshot.certificateReplacementUnfinished
        if self.pendingInstallID == nil, let waiting = GGSigningCertificateReplacement.installation(),
           snapshot.applications.contains(where: { $0.id == waiting.id }) {
            self.pendingInstallID = waiting.id
        }
        self.ready = true
    }

    private func applyRefresh(_ refresh: Result<Snapshot, Error>?) {
        guard let refresh else { return }
        switch refresh {
        case let .success(snapshot): self.apply(snapshot)
        case .failure:
            self.ready = false
            self.errorMessage = GGStrings.SigningManager.libraryChangedReloadError
        }
    }

    private func reloadIfNeeded() {
        guard self.reloadAfterOperation, !self.isBusy, self.selectedIPA == nil, self.export == nil else { return }
        self.reloadAfterOperation = false
        self.load(keepsMessage: true)
    }

    private func fail(_ error: Error) {
        guard (error as? GGSigningError) != .cancelled else { return }
        // Never surface paths, profile contents, credentials or third-party error text.
        self.errorMessage = GGSigningUI.errorText(error as? GGSigningError ?? .storage)
    }

    nonisolated private static func snapshot(_ storage: GGSigningLibraryStore) throws -> Snapshot {
        let applications = try storage.load()
        var revisions: [UUID: GGSigningLocalRevision] = [:]
        var receipts: [UUID: GGSigningInstallationReceipt] = [:]
        if let concrete = storage as? GGSigningStorage {
            for application in applications {
                if let revision = try? concrete.localRevision(id: application.id) { revisions[application.id] = revision }
                if let receipt = try? concrete.installationReceipt(id: application.id) { receipts[application.id] = receipt }
            }
        }
        var unfinished = false
        if GGSigningCertificateReplacement.started() != nil, let current = GGSigningSelfApplication(bundle: .main) {
            let own = (try? GGSigningKeychain().list().map(\.id)) ?? []
            unfinished = GGSigningCertificateReplacement.unfinished(installedCertificates: current.certificateSHA256, ownCertificates: own) != nil
        }
        return Snapshot(applications: applications, icons: self.loadIcons(applications: applications, storage: storage),
                        revisions: revisions, receipts: receipts, certificateReplacementUnfinished: unfinished)
    }

    nonisolated private static func loadIcons(applications: [GGSigningApplication], storage: GGSigningLibraryStore) -> [UUID: UIImage] {
        var result: [UUID: UIImage] = [:]
        for application in applications {
            guard let source = CGImageSourceCreateWithURL(storage.iconURL(id: application.id) as CFURL, nil),
                  let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceThumbnailMaxPixelSize: 192,
                    kCGImageSourceCreateThumbnailWithTransform: true,
                    kCGImageSourceShouldCacheImmediately: true
                  ] as CFDictionary) else { continue }
            result[application.id] = UIImage(cgImage: image)
        }
        return result
    }
}

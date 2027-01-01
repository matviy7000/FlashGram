import Foundation
import GGCore
import SwiftUI

@MainActor
final class GGSigningAccountViewModel: ObservableObject {
    static let shared = GGSigningAccountViewModel(
        storage: Result { GGSigningAccountStorage(root: try GGSigningAccountStorage.defaultRoot()) }
    )

    @Published private(set) var anisetteCheckMessage: String?

    @Published private(set) var account: GGSigningAppleAccount?
    @Published private(set) var developer: GGSigningAppleDeveloper?
    @Published private(set) var teams: [GGSigningAppleTeam] = []
    @Published private(set) var devices: [GGSigningAppleDevice] = []
    @Published var preferences = GGSigningAccountPreferences()
    @Published private(set) var twoFactorChallenge: GGSigningAppleTwoFactorChallenge?
    @Published private(set) var isBusy = false
    /// The address of the account that was signed in, so that it need not be typed again.
    private(set) var lastUsername: String?
    @Published var errorMessage: String?

    private let storageResult: Result<GGSigningAccountStorage, Error>
    private var activeGSAClient: GGSigningAppleGSAClient?
    private var cancellation: GGSigningCancellation?
    private var activeTask: Task<Void, Never>?

    init(storage: Result<GGSigningAccountStorage, Error>) {
        self.storageResult = storage
        self.load()
    }

    var isSignedIn: Bool { self.account != nil }

    var selectedTeam: GGSigningAppleTeam? {
        if let id = self.preferences.selectedTeamID,
           let matched = self.teams.first(where: { $0.id == id }) {
            return matched
        }
        return self.teams.first
    }

    func suggestedDeviceUDID(pairingUDID: String?) -> String {
        if let pairingUDID, !pairingUDID.isEmpty {
            return pairingUDID
        }
        if let preferred = self.preferences.preferredDeviceUDID, !preferred.isEmpty {
            return preferred
        }
        return self.devices.first?.udid ?? ""
    }

    func load() {
        guard let store = try? self.storageResult.get() else { return }
        self.preferences = store.loadPreferences()
        self.account = store.loadAccount()
        if let metadata = store.loadMetadata(), metadata.username == self.account?.username {
            self.developer = metadata.developer
            self.teams = metadata.teams
            self.devices = metadata.devices
        } else if self.account == nil {
            self.developer = nil
            self.teams = []
            self.devices = []
        }
    }

    func signIn(username rawUsername: String, password: String) {
        guard !self.isBusy else { return }
        let username = rawUsername.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !username.isEmpty, !password.isEmpty else {
            self.errorMessage = GGStrings.SigningManager.authInvalidCredentials
            return
        }
        guard let store = try? self.storageResult.get() else {
            self.errorMessage = GGStrings.SigningManager.storageError
            return
        }

        self.errorMessage = nil
        self.isBusy = true
        let cancellation = GGSigningCancellation()
        self.cancellation = cancellation
        let config = self.preferences.anisetteConfiguration

        self.activeTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                self.isBusy = false
                self.cancellation = nil
                self.activeTask = nil
            }
            do {
                let anisette = GGSigningAnisette(configuration: config, storage: store)
                let gsa = GGSigningAppleGSAClient(anisette: anisette)
                self.activeGSAClient = gsa
                let outcome = try await gsa.signIn(username: username, password: password, cancellation: cancellation)
                try cancellation.check()
                switch outcome {
                case let .authenticated(authenticatedAccount):
                    self.activeGSAClient = nil
                    self.twoFactorChallenge = nil
                    try await self.completeSignIn(authenticatedAccount, store: store, anisette: anisette, cancellation: cancellation)
                case let .twoFactor(challenge):
                    self.twoFactorChallenge = challenge
                }
            } catch {
                self.activeGSAClient = nil
                guard (error as? GGSigningError) != .cancelled, (try? cancellation.check()) != nil else { return }
                self.errorMessage = GGSigningUI.accountErrorText(error)
            }
        }
    }

    func submitTwoFactorCode(_ code: String) {
        guard !self.isBusy, let gsa = self.activeGSAClient else { return }
        guard let store = try? self.storageResult.get() else {
            self.errorMessage = GGStrings.SigningManager.storageError
            return
        }

        self.errorMessage = nil
        self.isBusy = true
        let cancellation = GGSigningCancellation()
        self.cancellation = cancellation
        let config = self.preferences.anisetteConfiguration

        self.activeTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                self.isBusy = false
                self.cancellation = nil
                self.activeTask = nil
            }
            do {
                let outcome = try await gsa.submitTwoFactorCode(code, cancellation: cancellation)
                try cancellation.check()
                switch outcome {
                case let .authenticated(authenticatedAccount):
                    self.activeGSAClient = nil
                    self.twoFactorChallenge = nil
                    let anisette = GGSigningAnisette(configuration: config, storage: store)
                    try await self.completeSignIn(authenticatedAccount, store: store, anisette: anisette, cancellation: cancellation)
                case let .twoFactor(challenge):
                    self.twoFactorChallenge = challenge
                }
            } catch {
                guard (error as? GGSigningError) != .cancelled, (try? cancellation.check()) != nil else { return }
                self.errorMessage = GGSigningUI.accountErrorText(error)
            }
        }
    }

    func requestSMSCode() {
        guard !self.isBusy, let gsa = self.activeGSAClient else { return }
        self.errorMessage = nil
        self.isBusy = true
        let cancellation = GGSigningCancellation()
        self.cancellation = cancellation

        self.activeTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                self.isBusy = false
                self.cancellation = nil
                self.activeTask = nil
            }
            do {
                let challenge = try await gsa.requestSMSCode(cancellation: cancellation)
                try cancellation.check()
                self.twoFactorChallenge = challenge
            } catch {
                guard (error as? GGSigningError) != .cancelled, (try? cancellation.check()) != nil else { return }
                self.errorMessage = GGSigningUI.accountErrorText(error)
            }
        }
    }

    func cancelOperation() {
        self.cancellation?.cancel()
        self.activeTask?.cancel()
        self.activeTask = nil
        self.cancellation = nil
        self.isBusy = false
    }

    func dismissTwoFactor() {
        self.cancelOperation()
        self.activeGSAClient = nil
        self.twoFactorChallenge = nil
    }

    func refreshPortalMetadata() {
        guard !self.isBusy, let account = self.account, let store = try? self.storageResult.get() else { return }
        self.errorMessage = nil
        self.isBusy = true
        let cancellation = GGSigningCancellation()
        self.cancellation = cancellation
        let config = self.preferences.anisetteConfiguration

        self.activeTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                self.isBusy = false
                self.cancellation = nil
                self.activeTask = nil
            }
            do {
                let anisette = GGSigningAnisette(configuration: config, storage: store)
                try await self.syncPortalMetadata(account: account, store: store, anisette: anisette, cancellation: cancellation)
            } catch {
                guard (error as? GGSigningError) != .cancelled, (try? cancellation.check()) != nil else { return }
                switch error {
                case GGSigningProvisioningError.unauthorized, GGSigningApplePortalError.unauthorized: self.sessionEnded()
                default: break
                }
                self.errorMessage = GGSigningUI.accountErrorText(error)
            }
        }
    }

    func selectTeam(_ teamID: String) {
        guard self.preferences.selectedTeamID != teamID else { return }
        self.preferences.selectedTeamID = teamID
        if let store = try? self.storageResult.get() {
            try? store.savePreferences(self.preferences)
        }
        if self.account != nil && !self.isBusy {
            self.refreshPortalMetadata()
        }
    }

    func selectPreferredDevice(_ udid: String) {
        self.preferences.preferredDeviceUDID = udid
        if let store = try? self.storageResult.get() {
            try? store.savePreferences(self.preferences)
        }
    }

    func setAutoProvision(_ enabled: Bool) {
        self.preferences.autoProvision = enabled
        if let store = try? self.storageResult.get() {
            try? store.savePreferences(self.preferences)
        }
    }

    func updateAnisetteServerURL(_ rawURL: String) {
        guard !self.isBusy, self.twoFactorChallenge == nil else { return }
        let trimmed = rawURL.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolved: String
        if trimmed.isEmpty {
            resolved = GGSigningAnisetteConfiguration.defaultServer.absoluteString
        } else if let url = URL(string: trimmed),
                  let scheme = url.scheme?.lowercased(),
                  (scheme == "https" || scheme == "http"),
                  url.host != nil, url.user == nil, url.password == nil, url.query == nil, url.fragment == nil {
            resolved = url.absoluteString
        } else {
            self.errorMessage = GGStrings.SigningManager.anisetteError
            return
        }
        guard let store = try? self.storageResult.get() else {
            self.errorMessage = GGStrings.SigningManager.storageError
            return
        }
        guard resolved != self.preferences.serverURLString else { return }
        do {
            var updated = self.preferences
            updated.serverURLString = resolved
            updated.clientInfoOverride = nil
            // The identity belongs to the previous server, unless the two share them. Apple would ask for a code again.
            if let server = URL(string: resolved),
               !GGSigningAnisetteConfiguration.shareIdentity(self.preferences.anisetteConfiguration.baseURL, server) {
                try store.remove(.anisette)
            }
            GGSigningAnisetteMemory.remember(nil)
            try store.savePreferences(updated)
            self.preferences = updated
            self.anisetteCheckMessage = nil
        } catch {
            self.errorMessage = GGStrings.SigningManager.storageError
        }
    }

    func checkAnisetteServer() {
        guard !self.isBusy, self.twoFactorChallenge == nil, let store = try? self.storageResult.get() else { return }
        let cancellation = GGSigningCancellation()
        let configuration = self.preferences.anisetteConfiguration
        self.cancellation = cancellation
        self.isBusy = true
        self.anisetteCheckMessage = nil
        self.errorMessage = nil
        self.activeTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                if self.cancellation === cancellation {
                    self.isBusy = false
                    self.cancellation = nil
                    self.activeTask = nil
                }
            }
            do {
                try await GGSigningAnisette(configuration: configuration, storage: store).checkServer(cancellation: cancellation)
                try cancellation.check()
                self.anisetteCheckMessage = GGStrings.SigningManager.anisetteServerAvailable
            } catch {
                guard (try? cancellation.check()) != nil else { return }
                self.anisetteCheckMessage = GGStrings.SigningManager.anisetteServerUnavailable
            }
        }
    }

    func resetAnisetteIdentity() {
        guard !self.isBusy, let store = try? self.storageResult.get() else { return }
        do {
            try store.remove(.anisette)
        } catch {
            self.errorMessage = GGStrings.SigningManager.storageError
        }
    }

    /// Apple no longer takes the saved session. The screen goes straight to the sign-in.
    func sessionEnded() {
        guard self.account != nil else { return }
        self.forgetAccount()
    }

    func signOut() {
        self.dismissTwoFactor()
        self.forgetAccount()
        self.errorMessage = nil
    }

    private func forgetAccount() {
        self.lastUsername = self.account?.username ?? self.lastUsername
        if let store = try? self.storageResult.get() {
            try? store.clearAccount()
        }
        self.account = nil
        self.developer = nil
        self.teams = []
        self.devices = []
    }

    // MARK: - Private

    private func completeSignIn(_ authenticatedAccount: GGSigningAppleAccount,
                                store: GGSigningAccountStorage,
                                anisette: GGSigningAnisette,
                                cancellation: GGSigningCancellation) async throws {
        try store.saveAccount(authenticatedAccount)
        self.account = authenticatedAccount
        do {
            try await self.syncPortalMetadata(account: authenticatedAccount, store: store, anisette: anisette, cancellation: cancellation)
        } catch {
            if (error as? GGSigningError) != .cancelled, (try? cancellation.check()) != nil {
                self.errorMessage = GGSigningUI.accountErrorText(error)
            }
        }
        GGSigningAutomaticRenewal.shared.materialsDidChange()
    }

    private func syncPortalMetadata(account initialAccount: GGSigningAppleAccount,
                                    store: GGSigningAccountStorage,
                                    anisette: GGSigningAnisette,
                                    cancellation: GGSigningCancellation) async throws {
        var account = initialAccount
        var didRefreshToken = false
        if account.canRefreshAppToken, Date().timeIntervalSince(account.updatedAt) > 600 {
            if let refreshed = try? await GGSigningAppleGSAClient(anisette: anisette).refreshAppToken(
                for: account,
                cancellation: cancellation
            ) {
                account = refreshed
                didRefreshToken = true
                try? store.saveAccount(refreshed)
                self.account = refreshed
            }
        }

        let portal = GGSigningApplePortal(anisette: anisette)
        var dev: GGSigningAppleDeveloper?
        let fetchedTeams: [GGSigningAppleTeam]
        do {
            dev = try? await portal.fetchDeveloper(account: account, cancellation: cancellation)
            fetchedTeams = try await portal.fetchTeams(account: account, cancellation: cancellation)
        } catch GGSigningApplePortalError.unauthorized where !didRefreshToken && account.canRefreshAppToken {
            account = try await GGSigningProvisioner.renewedSession(of: account, anisette: anisette, cancellation: cancellation)
            try? store.saveAccount(account)
            self.account = account
            dev = try? await portal.fetchDeveloper(account: account, cancellation: cancellation)
            fetchedTeams = try await portal.fetchTeams(account: account, cancellation: cancellation)
        }
        try cancellation.check()

        var prefs = store.loadPreferences()
        let activeTeamID: String
        if let existing = prefs.selectedTeamID, fetchedTeams.contains(where: { $0.id == existing }) {
            activeTeamID = existing
        } else {
            activeTeamID = fetchedTeams[0].id
            prefs.selectedTeamID = activeTeamID
        }
        let fetchedDevices = (try? await portal.fetchDevices(teamID: activeTeamID, account: account, cancellation: cancellation)) ?? []
        if prefs.preferredDeviceUDID == nil, let firstUDID = fetchedDevices.first?.udid {
            prefs.preferredDeviceUDID = firstUDID
        }
        try? store.savePreferences(prefs)
        let metadata = GGSigningAccountCachedMetadata(
            username: account.username,
            developer: dev,
            teams: fetchedTeams,
            devices: fetchedDevices,
            updatedAt: Date()
        )
        try? store.saveMetadata(metadata)

        self.preferences = prefs
        self.developer = dev
        self.teams = fetchedTeams
        self.devices = fetchedDevices
    }
}

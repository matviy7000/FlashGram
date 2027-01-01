import Foundation
import GGCore

enum GGSigningUI {
    static func bytes(_ count: UInt64) -> String {
        return ByteCountFormatter.string(fromByteCount: Int64(clamping: count), countStyle: .file)
    }

    static func operationText(_ operation: GGSigningViewModel.Operation) -> String {
        switch operation {
        case .loading: return GGStrings.SigningManager.loading
        case .importing: return GGStrings.SigningManager.analyzing
        case .committing: return GGStrings.SigningManager.saving
        case .exporting: return GGStrings.SigningManager.exporting
        case .removing: return GGStrings.SigningManager.removing
        case .pairing: return GGStrings.SigningManager.importPairing
        case .connecting: return GGStrings.SigningManager.startingTunnel
        case .installing: return GGStrings.SigningManager.installingApp
        case .provisioning: return GGStrings.SigningManager.provisioningProgress
        case .signing: return GGStrings.SigningManager.signingProgress
        }
    }

    static func authenticationErrorText(_ error: GGSigningAppleAuthError) -> String {
        switch error {
        case .invalidCredentials: return GGStrings.SigningManager.authInvalidCredentials
        case let .wrongPassword(code): return GGStrings.SigningManager.authWrongPasswordError(code: String(code))
        case .accountNotFound: return GGStrings.SigningManager.authAccountNotFoundError(code: "-20970")
        case .accountLocked: return GGStrings.SigningManager.authAccountLocked
        case .invalidAnisette: return GGStrings.SigningManager.authIdentityRefusedError(code: "-22421")
        case let .identityRefused(code): return GGStrings.SigningManager.authIdentityRefusedError(code: String(code))
        case .incorrectVerificationCode: return GGStrings.SigningManager.authIncorrectCode
        case .requiresTwoFactor: return GGStrings.SigningManager.accountUnauthorizedError
        case .textMessageRefused: return GGStrings.SigningManager.authTextMessageError
        case let .rejected(code, _): return GGStrings.SigningManager.authRejectedError(code: String(code))
        case let .unavailable(status): return GGStrings.SigningManager.appleUnavailableError(code: String(status))
        case .handshake: return GGStrings.SigningManager.appleUnavailableError(code: "–")
        case .network: return GGStrings.SigningManager.appleConnectionError
        }
    }

    static func anisetteErrorText(_ error: GGSigningAnisetteError) -> String {
        switch error {
        case .appleUnreachable: return GGStrings.SigningManager.appleConnectionError
        case let .appleRefused(code): return GGStrings.SigningManager.authIdentityRefusedError(code: String(code))
        case .storage: return GGStrings.SigningManager.storageError
        default: return GGStrings.SigningManager.anisetteError
        }
    }

    static func accountErrorText(_ error: Error) -> String {
        if let auth = error as? GGSigningAppleAuthError {
            return self.authenticationErrorText(auth)
        }
        if let anisette = error as? GGSigningAnisetteError {
            return self.anisetteErrorText(anisette)
        }
        if let portal = error as? GGSigningApplePortalError {
            return self.portalErrorText(portal)
        }
        if let prov = error as? GGSigningProvisioningError {
            return self.provisioningErrorText(prov)
        }
        if error is GGSigningAccountStorageError {
            return GGStrings.SigningManager.keychainLockedError
        }
        if let reason = error as? GGSigningError {
            return self.errorText(reason)
        }
        return GGStrings.SigningManager.appleConnectionError
    }

    static func portalErrorText(_ error: GGSigningApplePortalError) -> String {
        switch error {
        case .unauthorized: return GGStrings.SigningManager.accountUnauthorizedError
        case .noTeams: return GGStrings.SigningManager.noTeamsError
        case .certificateLimitReached: return GGStrings.SigningManager.certificateLimitError
        case .maximumAppIDLimitReached: return GGStrings.SigningManager.appIDQuotaExceededError(used: "10", limit: "10")
        case let .bundleIdentifierUnavailable(id), let .invalidBundleIdentifier(id):
            return GGStrings.SigningManager.bundleIDUnavailableError(id: id)
        case .invalidDeviceIdentifier: return GGStrings.SigningManager.localSigningDeviceRequired
        case let .rejected(code, _): return GGStrings.SigningManager.portalCodeError(code: String(code))
        case let .unavailable(status): return GGStrings.SigningManager.appleUnavailableError(code: String(status))
        case .badResponse: return GGStrings.SigningManager.appleUnavailableError(code: "–")
        case .network: return GGStrings.SigningManager.appleConnectionError
        }
    }

    static func provisioningErrorText(_ error: GGSigningProvisioningError) -> String {
        switch error {
        case .notSignedIn: return GGStrings.SigningManager.accountRequiredError
        case .unauthorized: return GGStrings.SigningManager.accountUnauthorizedError
        case .noTeams: return GGStrings.SigningManager.noTeamsError
        case let .teamMismatch(team): return GGStrings.SigningManager.teamMismatchError(team: team)
        case .invalidDeviceUDID: return GGStrings.SigningManager.localSigningDeviceRequired
        case .certificateLimitReached: return GGStrings.SigningManager.certificateLimitError
        case .currentApplicationCertificate: return GGStrings.SigningManager.currentApplicationCertificateError
        case .currentApplicationNotRenewable: return GGStrings.SigningManager.certificateReplaceRefused
        case .certificateIssuancePending: return GGStrings.SigningManager.certificateRetryError
        case .appIDQuotaExceeded: return GGStrings.SigningManager.appIDQuotaExceededError(used: "10", limit: "10")
        case let .bundleIdentifierUnavailable(id), let .invalidBundleIdentifier(id):
            return GGStrings.SigningManager.bundleIDUnavailableError(id: id)
        case let .anisette(anisette): return self.anisetteErrorText(anisette)
        case let .authentication(authentication): return self.authenticationErrorText(authentication)
        case let .portal(portal): return self.portalErrorText(portal)
        case let .material(material): return self.materialErrorText(material)
        }
    }

    static func materialErrorText(_ error: GGSigningMaterialError) -> String {
        switch error {
        case .file: return GGStrings.SigningManager.materialFileError
        case .limit: return GGStrings.SigningManager.materialLimitError
        case .passwordOrDamagedPKCS12: return GGStrings.SigningManager.pkcs12PasswordError
        case .invalidIdentity, .multipleIdentities: return GGStrings.SigningManager.identityError
        case .unsupportedKey, .keyMismatch: return GGStrings.SigningManager.keyTypeError
        case .noMatchingCertificate: return GGStrings.SigningManager.profileCertificateError
        case .duplicate: return GGStrings.SigningManager.materialDuplicateError
        case .keychainLocked: return GGStrings.SigningManager.keychainLockedError
        case .keychain: return GGStrings.SigningManager.keychainError
        case .corruptStore: return GGStrings.SigningManager.materialStoreError
        case .unsupportedSystem: return GGStrings.SigningManager.materialSystemError
        }
    }

    static func localSigningErrorText(_ error: Error) -> String {
        if let prov = error as? GGSigningProvisioningError {
            return self.provisioningErrorText(prov)
        }
        if let portal = error as? GGSigningApplePortalError {
            return self.portalErrorText(portal)
        }
        if let anisette = error as? GGSigningAnisetteError {
            return self.anisetteErrorText(anisette)
        }
        if let material = error as? GGSigningMaterialError {
            return self.materialErrorText(material)
        }
        if let local = error as? GGSigningLocalError {
            switch local {
            case .missingMaterials: return GGStrings.SigningManager.localSigningMaterialsRequired
            case .incompatibleMaterials: return GGStrings.SigningManager.localSigningIncompatible
            case .renewalMaterialsRequired: return GGStrings.SigningManager.localSigningRenewalMaterialsRequired
            case .invalidProfile: return GGStrings.SigningManager.profileRepairError
            case .invalidPackage: return GGStrings.SigningManager.localSigningPackageFailed
            }
        }
        if case .encrypted? = error as? GGSigningMachOSigningError { return GGStrings.SigningManager.encryptedNotice }
        if let trust = error as? GGSigningAppleTrustError {
            switch trust {
            case .certificateRevoked: return GGStrings.SigningManager.certificateRevokedRepair
            case .revocationNotConfirmed, .trustNotEstablished, .staleEvaluation: return GGStrings.SigningManager.trustNetworkRepair
            default: return GGStrings.SigningManager.profileRepairError
            }
        }
        if let certificate = error as? GGSigningDeveloperCertificateError {
            switch certificate {
            case .expired: return GGStrings.SigningManager.certificateExpiredRepair
            case .notYetValid, .invalidVerificationTime: return GGStrings.SigningManager.clockRepair
            case .wrongTeam, .invalidTeam, .unsupportedPurpose: return GGStrings.SigningManager.certificateTeamRepair
            default: return GGStrings.SigningManager.profileRepairError
            }
        }
        if error is GGSigningCMSBindingError { return GGStrings.SigningManager.profileRepairError }
        if let reason = error as? GGSigningError { return self.errorText(reason) }
        return GGStrings.SigningManager.localSigningPackageFailed
    }

    static func deviceErrorText(_ error: Error, pairing: Bool) -> String {
        guard let failure = error as? GGSigningOnDeviceInstaller.Failure else {
            if pairing { return GGStrings.SigningManager.invalidPairingHelp }
            return self.errorText(error as? GGSigningError ?? .storage)
        }
        switch failure {
        case .unavailable: return GGStrings.SigningManager.installationUnavailable
        case .invalidPairing: return GGStrings.SigningManager.invalidPairingHelp
        case .missingPairing: return GGStrings.SigningManager.missingPairingHelp
        case .connectionUnavailable: return GGStrings.SigningManager.installConnectionError
        case .tunnelOff: return GGStrings.SigningManager.installTunnelOffError
        case .deviceSilent:
            return GGSigningOnDeviceInstaller.isOnWiFi ? GGStrings.SigningManager.installDeviceSilentError : GGStrings.SigningManager.installWiFiError
        case .pairingRefused: return GGStrings.SigningManager.installPairingRefusedError
        case .uploadFailed: return GGStrings.SigningManager.installTransferError
        case .installationFailed: return GGStrings.SigningManager.installRejectedError
        case .signatureRejected: return GGStrings.SigningManager.profileRepairError
        case .keychain: return GGStrings.SigningManager.storageError
        }
    }

    static func statusText(_ status: GGSigningDisplayStatus) -> String {
        switch status {
        case .signed: return GGStrings.SigningManager.signed
        case .expiringSoon: return GGStrings.SigningManager.expiringSoon
        case .expired: return GGStrings.SigningManager.expired
        case .unsigned: return GGStrings.SigningManager.unsigned
        case .invalidProfile: return GGStrings.SigningManager.invalidProfile
        case .signingFailed: return GGStrings.SigningManager.signingFailed
        case .notInstalled: return GGStrings.SigningManager.notInstalled
        case .unknown: return GGStrings.SigningManager.unknown
        }
    }

    static func errorText(_ error: GGSigningError) -> String {
        switch error {
        case .invalidArchive, .corruptEntry: return GGStrings.SigningManager.invalidArchiveError
        case .unsafePath, .duplicatePath: return GGStrings.SigningManager.unsafeArchiveError
        case .archiveLimit: return GGStrings.SigningManager.archiveLimitError
        case .unsupportedArchive: return GGStrings.SigningManager.unsupportedArchiveError
        case .invalidApplication: return GGStrings.SigningManager.invalidApplicationError
        case .malformedMachO: return GGStrings.SigningManager.malformedMachOError
        case .malformedProfile: return GGStrings.SigningManager.malformedProfileError
        case .insufficientSpace: return GGStrings.SigningManager.spaceError
        case .duplicateApplication: return GGStrings.SigningManager.duplicateError
        case .corruptLibrary: return GGStrings.SigningManager.corruptLibraryError
        case .storage, .cancelled: return GGStrings.SigningManager.storageError
        }
    }
}

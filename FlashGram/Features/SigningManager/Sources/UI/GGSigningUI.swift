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
        case .installing: return GGStrings.SigningManager.installingApp
        case .signing: return GGStrings.SigningManager.signingProgress
        }
    }

    static func localSigningErrorText(_ error: Error) -> String {
        if let local = error as? GGSigningLocalError {
            switch local {
            case .missingMaterials: return GGStrings.SigningManager.localSigningMaterialsRequired
            case .incompatibleMaterials: return GGStrings.SigningManager.localSigningIncompatible
            case .renewalMaterialsRequired: return GGStrings.SigningManager.localSigningRenewalMaterialsRequired
            case .invalidProfile: return GGStrings.SigningManager.localSigningTrustFailed
            case .invalidPackage: return GGStrings.SigningManager.localSigningPackageFailed
            }
        }
        if case .encrypted? = error as? GGSigningMachOSigningError { return GGStrings.SigningManager.encryptedNotice }
        if error is GGSigningAppleTrustError || error is GGSigningDeveloperCertificateError || error is GGSigningCMSBindingError {
            return GGStrings.SigningManager.localSigningTrustFailed
        }
        if let reason = error as? GGSigningError { return self.errorText(reason) }
        return GGStrings.SigningManager.localSigningPackageFailed
    }

    static func deviceErrorText(_ error: Error, pairing: Bool) -> String {
        guard let failure = error as? GGSigningOnDeviceInstaller.Failure else {
            if pairing { return GGStrings.SigningManager.invalidPairingFile }
            return self.errorText(error as? GGSigningError ?? .storage)
        }
        switch failure {
        case .unavailable: return GGStrings.SigningManager.installationUnavailable
        case .invalidPairing, .missingPairing: return GGStrings.SigningManager.invalidPairingFile
        case .connectionUnavailable: return GGStrings.SigningManager.installConnectionError
        case .uploadFailed: return GGStrings.SigningManager.installTransferError
        case .installationFailed: return GGStrings.SigningManager.installRejectedError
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

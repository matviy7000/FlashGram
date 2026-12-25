import Darwin
import Foundation
import Security

enum GGSigningOnDeviceInstaller {
    enum Failure: Error {
        case unavailable
        case invalidPairing
        case missingPairing
        /// The iPhone was reached, but the connection broke.
        case connectionUnavailable
        /// LocalDevVPN is off, or another VPN has taken its place.
        case tunnelOff
        /// LocalDevVPN is on, but the iPhone's pairing service does not answer through it.
        case deviceSilent
        /// The service answers, but no longer accepts the saved pairing.
        case pairingRefused
        case uploadFailed
        case installationFailed
        case signatureRejected
        case keychain
    }

    private typealias ValidatePairing = @convention(c) (UnsafePointer<UInt8>, Int) -> Int32
    private typealias CheckCancellation = @convention(c) (UnsafeMutableRawPointer?) -> Int32
    private typealias InstallIPA = @convention(c) (
        UnsafePointer<UInt8>, Int, UnsafePointer<CChar>, UnsafePointer<CChar>,
        CheckCancellation, UnsafeMutableRawPointer?
    ) -> Int32

    private typealias ResolveDevice = @convention(c) (UnsafePointer<UInt8>, Int, CheckCancellation, UnsafeMutableRawPointer?, UnsafeMutablePointer<CChar>, Int) -> Int32

    private typealias CheckTunnel = @convention(c) () -> Int32

    private typealias QueryInstalled = @convention(c) (UnsafePointer<UInt8>, Int, UnsafePointer<CChar>, CheckCancellation, UnsafeMutableRawPointer?, UnsafeMutablePointer<Int32>) -> Int32

    static let pairingByteLimit = 2 * 1_024 * 1_024
    private static let library: UnsafeMutableRawPointer? = {
        #if targetEnvironment(simulator)
        return nil
        #else
        guard #available(iOS 17.0, *),
              Bundle.main.object(forInfoDictionaryKey: "FlashGramSideload") as? Bool == true,
              let directory = Bundle.main.privateFrameworksURL else { return nil }
        return dlopen(directory.appendingPathComponent("GGDeviceInstaller.framework/GGDeviceInstaller").path,
                      RTLD_NOW | RTLD_LOCAL)
        #endif
    }()

    private static var keychainQuery: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "org.flashgram.signing.device-pairing",
            kSecAttrAccount as String: "trusted-device",
            kSecAttrSynchronizable as String: false,
        ]
    }

    static var isAvailable: Bool { self.library != nil }

    /// Whether LocalDevVPN, through which the iPhone reaches itself, is on.
    static var isTunnelUp: Bool {
        guard let library, let symbol = dlsym(library, "gg_device_tunnel_is_up") else { return false }
        return unsafeBitCast(symbol, to: CheckTunnel.self)() != 0
    }

    static var isOnWiFi: Bool {
        var interfaces: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&interfaces) == 0 else { return false }
        defer { freeifaddrs(interfaces) }
        return sequence(first: interfaces, next: { $0?.pointee.ifa_next }).contains { entry in
            guard let entry = entry?.pointee, let address = entry.ifa_addr else { return false }
            return String(cString: entry.ifa_name) == "en0" && address.pointee.sa_family == sa_family_t(AF_INET)
                && entry.ifa_flags & UInt32(IFF_UP) != 0
        }
    }

    /// The numbers of DeviceInstaller.c.
    private static func failure(_ result: Int32) -> Error {
        switch result {
        case 1: return Failure.invalidPairing
        case 2: return Failure.connectionUnavailable
        case 3: return Failure.uploadFailed
        case 5: return GGSigningError.cancelled
        case 6: return Failure.signatureRejected
        case 7: return Failure.tunnelOff
        case 8: return Failure.deviceSilent
        case 9: return Failure.pairingRefused
        default: return Failure.installationFailed
        }
    }

    static func deviceIdentifier(from bytes: Data) -> String? {
        guard bytes.count <= self.pairingByteLimit,
              let fields = (try? PropertyListSerialization.propertyList(from: bytes, options: [], format: nil)) as? [String: Any] else { return nil }
        let nested = (fields["remote_pairing"] as? [String: Any])?["udid"]
        let device = (fields["DeviceInfo"] as? [String: Any])?["UniqueDeviceID"]
        let id = (fields["UDID"] ?? fields["udid"] ?? fields["UniqueDeviceID"] ?? nested ?? device) as? String
        guard let id, (20...64).contains(id.count), id.allSatisfy({ $0.isASCII && ($0.isHexDigit || $0 == "-") }) else { return nil }
        return id
    }

    static func savePairing(_ data: Data) throws {
        guard let library, let symbol = dlsym(library, "gg_device_validate_pairing") else { throw Failure.unavailable }
        guard !data.isEmpty, data.count <= self.pairingByteLimit else { throw Failure.invalidPairing }
        let validate = unsafeBitCast(symbol, to: ValidatePairing.self)
        let valid = data.withUnsafeBytes { bytes -> Bool in
            guard let base = bytes.bindMemory(to: UInt8.self).baseAddress else { return false }
            return validate(base, data.count) != 0
        }
        guard valid else { throw Failure.invalidPairing }
        let attributes: [String: Any] = [
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
            kSecValueData as String: data,
        ]
        let status = SecItemUpdate(self.keychainQuery as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            guard SecItemAdd(self.keychainQuery.merging(attributes) { _, new in new } as CFDictionary, nil) == errSecSuccess else {
                throw Failure.keychain
            }
        } else if status != errSecSuccess {
            throw Failure.keychain
        }
    }

    static func loadPairing() throws -> Data? {
        guard self.isAvailable else { return nil }
        let manager = FileManager.default
        // A trusted Mac may stage a pairing file in our private container. The
        // standard iLoader filename is supported along with our setup filename.
        let support = manager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
        let documents = manager.urls(for: .documentDirectory, in: .userDomainMask).first
        let staged = [
            support?.appendingPathComponent("FlashGram/DeviceInstallSetup.rppairing"),
            documents?.appendingPathComponent("ALTPairingFile.rppairing"),
            documents?.appendingPathComponent("ALTPairingFile.mobiledevicepairing"),
            documents?.appendingPathComponent("RPPairing.plist")
        ].compactMap { $0 }
        var stagedFailure: Error?
        for candidate in staged where manager.fileExists(atPath: candidate.path) {
            do {
                let data = try GGSigningMaterialFiles.localRead(candidate, byteLimit: self.pairingByteLimit, cancellation: GGSigningCancellation())
                try self.savePairing(data)
                // The validated Keychain copy survives even if cleanup is unavailable.
                try? manager.removeItem(at: candidate)
                return data
            } catch {
                // A malformed replacement must not block a previously saved pairing.
                stagedFailure = error
            }
        }
        var query = self.keychainQuery
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        if status == errSecItemNotFound {
            if let stagedFailure { throw stagedFailure }
            return nil
        }
        guard status == errSecSuccess, let data = item as? Data, !data.isEmpty, data.count <= self.pairingByteLimit else {
            throw Failure.keychain
        }
        return data
    }

    /// Older remote-pairing exporters omit the device's UDID. Resolve it from
    /// the authenticated device, then persist it alongside the original keys.
    static func resolvePairingDevice(cancellation: GGSigningCancellation) throws -> String {
        guard let pairing = try self.loadPairing() else { throw Failure.missingPairing }
        if let identifier = self.deviceIdentifier(from: pairing) { return identifier }
        guard let library, let symbol = dlsym(library, "gg_device_resolve_udid") else { throw Failure.unavailable }
        let resolve = unsafeBitCast(symbol, to: ResolveDevice.self)
        let check: CheckCancellation = { context in
            guard let context else { return 1 }
            return (try? Unmanaged<GGSigningCancellation>.fromOpaque(context).takeUnretainedValue().check()) != nil ? 0 : 1
        }
        var buffer = [CChar](repeating: 0, count: 65)
        let result = withExtendedLifetime(cancellation) {
            pairing.withUnsafeBytes { bytes -> Int32 in
                guard let address = bytes.bindMemory(to: UInt8.self).baseAddress else { return 1 }
                return buffer.withUnsafeMutableBufferPointer { output in
                    guard let target = output.baseAddress else { return 1 }
                    return resolve(address, pairing.count, check, Unmanaged.passUnretained(cancellation).toOpaque(), target, output.count)
                }
            }
        }
        guard result == 0 else { throw self.failure(result) }
        let identifier = String(cString: buffer)
        guard var fields = (try? PropertyListSerialization.propertyList(from: pairing, options: [], format: nil)) as? [String: Any] else { throw Failure.invalidPairing }
        fields["UDID"] = identifier
        let normalized = try PropertyListSerialization.data(fromPropertyList: fields, format: .binary, options: 0)
        guard self.deviceIdentifier(from: normalized) != nil else { throw Failure.invalidPairing }
        try self.savePairing(normalized)
        return identifier
    }

    static func isInstalled(bundleIdentifier: String, cancellation: GGSigningCancellation) throws -> Bool {
        guard let library, let symbol = dlsym(library, "gg_device_is_installed") else { throw Failure.unavailable }
        guard let pairing = try self.loadPairing() else { throw Failure.missingPairing }
        guard !bundleIdentifier.isEmpty, bundleIdentifier.utf8.count <= 255, !bundleIdentifier.contains("\0") else { throw Failure.installationFailed }
        try cancellation.check()
        let query = unsafeBitCast(symbol, to: QueryInstalled.self)
        let check: CheckCancellation = { context in
            guard let context else { return 1 }
            return (try? Unmanaged<GGSigningCancellation>.fromOpaque(context).takeUnretainedValue().check()) != nil ? 0 : 1
        }
        var installed: Int32 = 0
        let result = withExtendedLifetime(cancellation) {
            pairing.withUnsafeBytes { bytes -> Int32 in
                guard let base = bytes.bindMemory(to: UInt8.self).baseAddress else { return 1 }
                return bundleIdentifier.withCString { identifier in
                    query(base, pairing.count, identifier, check, Unmanaged.passUnretained(cancellation).toOpaque(), &installed)
                }
            }
        }
        guard result == 0 else { throw self.failure(result) }
        return installed != 0
    }

    static func installLibraryRevision(id: UUID, storage: GGSigningStorage, cancellation: GGSigningCancellation) throws {
        guard let revision = try storage.localRevision(id: id),
              let pairing = try self.loadPairing(), let device = self.deviceIdentifier(from: pairing) else { throw Failure.missingPairing }
        let application = try storage.load().first { $0.id == id }
        guard let bundleIdentifier = revision.bundleIdentifier ?? application?.mainBundle?.bundleIdentifier else { throw GGSigningError.invalidApplication }
        let url = try storage.createSignedExport(id: id, cancellation: cancellation)
        defer { try? storage.discardExport(url) }
        try self.installSignedArchive(url, cancellation: cancellation)
        // Do not advance the installed expiry until installation has succeeded.
        let receipt = GGSigningInstallationReceipt(revisionID: revision.id, bundleIdentifier: bundleIdentifier, deviceUDID: device, installedAt: Date(), expiresAt: revision.expiresAt)
        try storage.recordInstallation(id: id, receipt: receipt)
    }

    static func installSignedArchive(_ url: URL, cancellation: GGSigningCancellation) throws {
        guard self.isAvailable else { throw Failure.unavailable }
        guard let pairing = try self.loadPairing() else { throw Failure.missingPairing }
        for attempt in 0..<3 {
            try cancellation.check()
            do {
                try self.installIPA(url, pairing: pairing, cancellation: cancellation)
                return
            } catch let failure as Failure {
                guard attempt < 2 else { throw failure }
                switch failure {
                case .connectionUnavailable, .uploadFailed:
                    Thread.sleep(forTimeInterval: Double(attempt + 1))
                default: throw failure
                }
            }
        }
    }

    private static func installIPA(_ url: URL, pairing: Data, cancellation: GGSigningCancellation) throws {
        guard let library, let symbol = dlsym(library, "gg_device_install_ipa") else { throw Failure.unavailable }
        try cancellation.check()
        let install = unsafeBitCast(symbol, to: InstallIPA.self)
        let check: CheckCancellation = { context in
            guard let context else { return 1 }
            let cancellation = Unmanaged<GGSigningCancellation>.fromOpaque(context).takeUnretainedValue()
            return (try? cancellation.check()) != nil ? 0 : 1
        }
        let job = UUID().uuidString
        let result = withExtendedLifetime(cancellation) {
            pairing.withUnsafeBytes { bytes -> Int32 in
                guard let base = bytes.bindMemory(to: UInt8.self).baseAddress else { return 1 }
                return url.path.withCString { path in
                    job.withCString { identifier in
                        install(base, pairing.count, path, identifier, check, Unmanaged.passUnretained(cancellation).toOpaque())
                    }
                }
            }
        }
        NSLog("[FlashGram] Device installation result %d", result)
        guard result == 0 else { throw self.failure(result) }
    }
}

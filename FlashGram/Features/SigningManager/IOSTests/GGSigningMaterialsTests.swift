import Darwin
import CryptoKit
import Foundation
import Security
import XCTest
@testable import GGSigningManager

final class GGSigningMaterialsTests: XCTestCase {
    private var scratch: URL!

    override func setUpWithError() throws {
        self.scratch = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: self.scratch, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: self.scratch)
    }

    func testLegacyAttachedProvisioningCMSAndAlgorithmProtection() throws {
        let identity = try self.identity()
        let cancellation = GGSigningCancellation()
        let leaf = SecCertificateCopyData(identity.certificate) as Data
        let signer = try GGSigningCMSBinding.signerIdentifier(for: leaf, cancellation: cancellation)
        let der = GGSigningDERWriter.self
        let oid = GGSigningCMSBinding.OID.self
        let sha1 = der.sequence([der.oid(oid.sha1), Data([5, 0])])
        let sha256 = der.sequence([der.oid(oid.sha256), Data([5, 0])])
        let rsa = der.sequence([der.oid(oid.rsa), Data([5, 0])])
        let payload = Data("Synthetic provisioning content".utf8)

        func cms(attached: Bool = true, protectedDigest: Data, content: Data) throws -> Data {
            let protection = der.sequence([protectedDigest, der.item(0xa1, der.oid(oid.rsa) + Data([5, 0]))])
            let attributes = der.sortedContent([
                der.sequence([der.oid(oid.contentType), der.item(0x31, der.oid(oid.data))]),
                der.sequence([der.oid(oid.messageDigest), der.item(0x31, der.item(0x04, Data(Insecure.SHA1.hash(data: payload))))]),
                der.sequence([der.oid(oid.cmsAlgorithmProtect), der.item(0x31, protection)])
            ])
            let signature = try XCTUnwrap(SecKeyCreateSignature(identity.privateKey, .rsaSignatureMessagePKCS1v15SHA1,
                                                              der.item(0x31, attributes) as CFData, nil) as Data?)
            let version = Data([2, 1, 1])
            let signerInfo = der.sequence([version, der.sequence([signer.issuer, der.item(0x02, signer.serial)]),
                                           sha1, der.item(0xa0, attributes), rsa, der.item(0x04, signature)])
            let wrapped = der.sequence(attached ? [der.oid(oid.data), der.item(0xa0, der.item(0x04, content))] : [der.oid(oid.data)])
            let signed = der.sequence([version, der.item(0x31, sha1), wrapped, der.item(0xa0, leaf), der.item(0x31, signerInfo)])
            return der.sequence([der.oid(oid.signedData), der.item(0xa0, signed)])
        }

        let valid = try cms(protectedDigest: sha1, content: payload)
        let evidence = try GGSigningCMSBinding.verifyProvisioningContent(valid, cancellation: cancellation)
        XCTAssertEqual(SecCertificateCopyData(evidence.leaf) as Data, leaf)
        XCTAssertThrowsError(try GGSigningCMSBinding.verifyProvisioningContent(cms(protectedDigest: sha1, content: payload + Data([0])), cancellation: cancellation)) {
            XCTAssertEqual($0 as? GGSigningCMSBindingError, .contentBinding)
        }
        XCTAssertThrowsError(try GGSigningCMSBinding.verifyProvisioningContent(cms(protectedDigest: sha256, content: payload), cancellation: cancellation)) {
            XCTAssertEqual($0 as? GGSigningCMSBindingError, .unsupportedAlgorithm)
        }
        XCTAssertThrowsError(try GGSigningCMSBinding.verifyProvisioningContent(cms(attached: false, protectedDigest: sha1, content: payload), cancellation: cancellation)) {
            XCTAssertEqual($0 as? GGSigningCMSBindingError, .unsupportedMode)
        }
    }

    func testRSAAndEachSupportedECCurveProveCorrespondenceWithoutAppleTrust() throws {
        for (data, type) in [(GGSigningSyntheticMaterials.rsa, GGSigningKeyType.rsa),
                             (GGSigningSyntheticMaterials.ec256, .ec), (GGSigningSyntheticMaterials.ec384, .ec),
                             (GGSigningSyntheticMaterials.ec521, .ec)] {
            let identity = try self.identity(data)
            XCTAssertEqual(identity.info.keyType, type)
            XCTAssertTrue(identity.info.subject.hasPrefix("Synthetic non-Apple"))
            XCTAssertEqual(identity.info.id, GGSigningIdentity.hash(SecCertificateCopyData(identity.certificate) as Data))
            XCTAssertEqual(identity.chain.count, 1)
            XCTAssertEqual(identity.chain.first, SecCertificateCopyData(identity.certificate) as Data)
            if #available(iOS 18.0, *) {
                XCTAssertEqual(identity.info.notValidBefore, Date(timeIntervalSince1970: 1_704_067_200))
                XCTAssertEqual(identity.info.notValidAfter, Date(timeIntervalSince1970: 2_019_686_400))
            } else {
                XCTAssertNil(identity.info.notValidBefore)
                XCTAssertNil(identity.info.notValidAfter)
            }
        }
    }

    func testEmptyPasswordReviewIsAllowed() throws {
        let identity = try GGSigningIdentity.prepare(pkcs12: GGSigningSyntheticMaterials.emptyPassword, password: "")
        XCTAssertEqual(identity.info.keyType, .rsa)
    }

    func testNativeSigningSealsBothArchitecturesAndRejectsChangedBytes() throws {
        let entitlements = try GGSigningEntitlements(propertyList: ["application-identifier": "TEST.team.flashgram",
                                                                   "get-task-allow": false])
        let executable = self.scratch.appendingPathComponent("TestExecutable")
        let expected: [(Data, GGSigningCMSBindingEvidence.Algorithm)] = [(GGSigningSyntheticMaterials.rsa, .rsaPKCS1SHA256),
                                                                       (GGSigningSyntheticMaterials.ec256, .ecdsaSHA256)]
        for (material, algorithm) in expected {
            let identity = try self.identity(material)
            let cancellation = GGSigningCancellation()
            var input = Data()
            for value: UInt32 in [0xcafebabe, 2, 0x01000007, 3, 0x4000, 0x5000, 14, 0x0100000c, 0, 0xc000, 0x5000, 14] {
                input.ggAppendBE(value)
            }
            input.append(Data(repeating: 0, count: 0x4000 - input.count))
            input.append(Self.signingSlice(cpu: 0x01000007, subtype: 3))
            input.append(Data(repeating: 0, count: 0xc000 - input.count))
            input.append(Self.signingSlice(cpu: 0x0100000c, subtype: 0))
            try input.write(to: executable)
            try GGSigningLocalPackage.signCode(executable, identifier: "team.flashgram", team: "TEST", info: nil, resources: nil,
                                               entitlements: entitlements, identity: identity, cancellation: cancellation,
                                               budget: GGSigningCodeDirectoryBudget())
            let hashes = try GGSigningMachOHashIntegrity.verify(url: executable, externalSlots: [:], cancellation: cancellation)
            let binding = try GGSigningCMSBinding.verify(hashes, cancellation: cancellation)
            XCTAssertEqual(binding.slices.map(\.algorithm), [algorithm, algorithm])
            XCTAssertTrue(binding.slices.allSatisfy { $0.hasHashAgilityV1 && $0.hasHashAgilityV2 })

            var changed = try Data(contentsOf: executable)
            changed[Int(hashes.slices[1].offset) + 0x1000] ^= 0x01
            try changed.write(to: executable)
            XCTAssertThrowsError(try GGSigningMachOHashIntegrity.verify(url: executable, externalSlots: [:], cancellation: cancellation))
        }
    }

    private static func signingSlice(cpu: UInt32, subtype: UInt32) -> Data {
        var slice = Data(repeating: 0, count: 0x5000)
        for (index, word) in [UInt32(0xfeedfacf), cpu, subtype, 2, 2, 144, 0, 0].enumerated() {
            slice.ggWriteLE(word, at: index * 4)
        }
        for (offset, name, fileOffset, length) in [(32, "__TEXT", 0, 0x4000), (104, "__LINKEDIT", 0x4000, 0x1000)] {
            slice.ggWriteLE(UInt32(0x19), at: offset)
            slice.ggWriteLE(UInt32(72), at: offset + 4)
            slice.replaceSubrange((offset + 8)..<(offset + 8 + name.utf8.count), with: name.utf8)
            slice.ggWriteLE(UInt64(fileOffset), at: offset + 24)
            slice.ggWriteLE(UInt64(0x4000), at: offset + 32)
            slice.ggWriteLE(UInt64(fileOffset), at: offset + 40)
            slice.ggWriteLE(UInt64(length), at: offset + 48)
        }
        return slice
    }

    func testWrongPasswordAndDamagedPKCS12NeverProduceIdentity() {
        self.reject(.passwordOrDamagedPKCS12) {
            _ = try GGSigningIdentity.prepare(pkcs12: GGSigningSyntheticMaterials.rsa, password: "wrong-public-password")
        }
        // Some malformed containers return errSecParam rather than errSecDecode.
        XCTAssertThrowsError(try self.identity(Data([0x30, 0x82, 0xff, 0xff, 0])))
        XCTAssertThrowsError(try self.identity(Data(GGSigningSyntheticMaterials.rsa.dropLast(12))))
    }

    func testCertificateOnlyAndWeakKeyAreNotSigningIdentities() {
        XCTAssertThrowsError(try self.identity(GGSigningSyntheticMaterials.certificateOnly))
        self.reject(.unsupportedKey) { _ = try self.identity(GGSigningSyntheticMaterials.weakRSA) }
    }

    func testMemoryOnlyOptionAndMultiIdentityRejection() throws {
        let client = SigningPKCS12Spy()
        _ = try GGSigningIdentity.prepare(pkcs12: GGSigningSyntheticMaterials.rsa,
                                         password: GGSigningSyntheticMaterials.password, client: client)
        XCTAssertEqual(client.calls, 1)
        XCTAssertEqual(client.options?[kSecImportExportPassphrase as String] as? String, GGSigningSyntheticMaterials.password)
        XCTAssertNil(client.options?["keychain"])
        if #available(iOS 18.0, *) { XCTAssertEqual(client.options?[kSecImportToMemoryOnly as String] as? Bool, true) }
        client.transform = { rows in rows + rows }
        self.reject(.multipleIdentities) {
            _ = try GGSigningIdentity.prepare(pkcs12: GGSigningSyntheticMaterials.rsa,
                                             password: GGSigningSyntheticMaterials.password, client: client)
        }
        client.transform = { _ in [[kSecImportItemIdentity as String: "not an identity"]] }
        self.reject(.invalidIdentity) {
            _ = try GGSigningIdentity.prepare(pkcs12: GGSigningSyntheticMaterials.rsa,
                                             password: GGSigningSyntheticMaterials.password, client: client)
        }
        client.transform = { rows in
            var row = rows[0]
            row[kSecImportItemCertChain as String] = "not a chain"
            return [row]
        }
        self.reject(.invalidIdentity) {
            _ = try GGSigningIdentity.prepare(pkcs12: GGSigningSyntheticMaterials.rsa,
                                             password: GGSigningSyntheticMaterials.password, client: client)
        }
        client.transform = { rows in
            var row = rows[0]
            row[kSecImportItemCertChain as String] = ["not a certificate"]
            return [row]
        }
        self.reject(.invalidIdentity) {
            _ = try GGSigningIdentity.prepare(pkcs12: GGSigningSyntheticMaterials.rsa,
                                             password: GGSigningSyntheticMaterials.password, client: client)
        }
    }

    func testContainerAndPasswordLimitsPrecedeSecurityImporter() {
        let client = SigningPKCS12Spy()
        for (data, password) in [(Data(), ""), (Data(repeating: 0, count: GGSigningIdentity.pkcs12ByteLimit + 1), ""),
                                 (Data([1]), String(repeating: "я", count: 2_049))] {
            self.reject(.limit) { _ = try GGSigningIdentity.prepare(pkcs12: data, password: password, client: client) }
        }
        XCTAssertEqual(client.calls, 0)
    }

    func testMismatchedOrPublicOnlyKeysFailChallenge() throws {
        let identity = try self.identity()
        var error: Unmanaged<CFError>?
        defer { _ = error?.takeRetainedValue() }
        let wrongKey = try XCTUnwrap(SecKeyCreateRandomKey([
            kSecAttrKeyType as String: kSecAttrKeyTypeRSA,
            kSecAttrKeySizeInBits as String: 2_048,
            kSecAttrIsPermanent as String: false,
        ] as CFDictionary, &error))
        self.reject(.keyMismatch) { try GGSigningIdentity.verifyKeyPair(certificate: identity.certificate, privateKey: wrongKey) }
        let publicKey = try XCTUnwrap(SecKeyCopyPublicKey(identity.privateKey))
        self.reject(.unsupportedKey) { try GGSigningIdentity.verifyKeyPair(certificate: identity.certificate, privateKey: publicKey) }
    }

    func testKeychainRoundTripAtomicPayloadAndExactScope() throws {
        let client = SigningMemoryKeychain()
        let store = GGSigningKeychain(service: "public-signing-test", client: client)
        let identity = try self.identity()
        try store.insert(identity)
        XCTAssertEqual(client.adds.count, 1)
        XCTAssertEqual(try store.list(), [identity.info])
        XCTAssertEqual(try store.read(id: identity.info.id).info, identity.info)
        let added = try XCTUnwrap(client.adds.first)
        XCTAssertEqual(added[kSecAttrAccessible as String] as? String, kSecAttrAccessibleWhenUnlockedThisDeviceOnly as String)
        let payload = try XCTUnwrap(added[kSecValueData as String] as? Data)
        XCTAssertFalse(String(decoding: payload, as: UTF8.self).contains(GGSigningSyntheticMaterials.password))
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: payload) as? [String: Any])
        XCTAssertEqual(Set(json.keys), ["version", "importedAt", "keyType", "privateKey", "certificates"])
        XCTAssertLessThanOrEqual(payload.count, GGSigningKeychain.recordByteLimit)
        for query in client.copies + client.adds {
            self.assertScope(query, service: "public-signing-test")
        }
        let enumeration = try XCTUnwrap(client.copies.first)
        XCTAssertEqual(enumeration[kSecReturnAttributes as String] as? Bool, true)
        XCTAssertNil(enumeration[kSecReturnData as String])
        try store.remove(id: identity.info.id)
        try store.remove(id: identity.info.id)
        XCTAssertTrue(try store.list().isEmpty)
        XCTAssertEqual(client.deletes.count, 2)
        for query in client.deletes {
            self.assertScope(query, service: "public-signing-test")
            XCTAssertEqual(query[kSecAttrAccount as String] as? String, identity.info.id)
        }
    }

    func testDuplicateDoesNotReplaceExistingKeyAndCountLimitDoesNotWrite() throws {
        let client = SigningMemoryKeychain()
        let store = GGSigningKeychain(client: client)
        let identity = try self.identity()
        try store.insert(identity)
        let before = client.records
        self.reject(.duplicate) { try store.insert(identity) }
        XCTAssertEqual(client.records, before)
        XCTAssertEqual(client.adds.count, 1)
        client.enumerationOverride = (0..<GGSigningKeychain.identityCountLimit).map {
            [kSecAttrService as String: "com.local.telegram.signing-manager.identities.v1",
             kSecAttrAccount as String: String(format: "%064x", $0)]
        }
        self.reject(.limit) { try store.insert(identity) }
        XCTAssertEqual(client.adds.count, 1)
        XCTAssertTrue(client.deletes.isEmpty)
    }

    func testForgedReviewInfoAndDamagedChainNeverReachKeychainAdd() throws {
        let identity = try self.identity()
        let client = SigningMemoryKeychain()
        let store = GGSigningKeychain(client: client)
        let info = GGSigningCertificateInfo(id: identity.info.id, subject: "forged Apple account", keyType: .rsa,
                                           notValidBefore: identity.info.notValidBefore, notValidAfter: identity.info.notValidAfter,
                                           importedAt: identity.info.importedAt)
        self.reject(.invalidIdentity) {
            try store.insert(GGSigningPreparedIdentity(certificate: identity.certificate, privateKey: identity.privateKey, chain: identity.chain, info: info))
        }
        for chain in [[], identity.chain + identity.chain, identity.chain + [Data([1, 2, 3])]] as [[Data]] {
            self.reject(.invalidIdentity) {
                try store.insert(GGSigningPreparedIdentity(certificate: identity.certificate, privateKey: identity.privateKey, chain: chain, info: identity.info))
            }
        }
        XCTAssertTrue(client.adds.isEmpty)
        XCTAssertTrue(client.copies.isEmpty)
    }

    func testLockedAndUnavailableKeychainNeverResetStoredItems() throws {
        let identity = try self.identity()
        let client = SigningMemoryKeychain()
        let store = GGSigningKeychain(client: client)
        try store.insert(identity)
        let before = client.records
        for status in [errSecInteractionNotAllowed, errSecNotAvailable] {
            client.copyStatus = status
            self.reject(.keychainLocked) { _ = try store.list() }
            self.reject(.keychainLocked) { _ = try store.read(id: identity.info.id) }
            self.reject(.keychainLocked) { try store.insert(identity) }
            client.deleteStatus = status
            self.reject(.keychainLocked) { try store.remove(id: identity.info.id) }
            XCTAssertEqual(client.records, before)
        }
        XCTAssertEqual(client.adds.count, 1)
    }

    func testAtomicAddFailureAndDuplicateDoNotDeleteAnything() throws {
        let identity = try self.identity()
        let client = SigningMemoryKeychain()
        let store = GGSigningKeychain(client: client)
        for (status, error) in [(errSecDuplicateItem, GGSigningMaterialError.duplicate),
                                (errSecInteractionNotAllowed, .keychainLocked), (errSecParam, .keychain)] {
            client.addStatus = status
            self.reject(error) { try store.insert(identity) }
            XCTAssertTrue(client.records.isEmpty)
            XCTAssertTrue(client.deletes.isEmpty)
        }
    }

    func testCorruptRecordsReconstructAndVerifyRatherThanTrustCachedValues() throws {
        let identity = try self.identity()
        let other = try self.identity(GGSigningSyntheticMaterials.ec256)
        let client = SigningMemoryKeychain()
        let store = GGSigningKeychain(client: client)
        try store.insert(identity)
        try store.insert(other)
        let original = try XCTUnwrap(client.records[identity.info.id])
        let replacement = try XCTUnwrap(client.records[other.info.id])
        let base = try XCTUnwrap(JSONSerialization.jsonObject(with: original) as? [String: Any])
        let otherRecord = try XCTUnwrap(JSONSerialization.jsonObject(with: replacement) as? [String: Any])
        let alterations: [(String, Any)] = [
            ("version", 2), ("keyType", "other"), ("privateKey", ""), ("privateKey", Data([1, 2, 3]).base64EncodedString()),
            ("certificates", []), ("certificates", (identity.chain + [Data([1])]).map { $0.base64EncodedString() }),
            ("certificates", (identity.chain + identity.chain).map { $0.base64EncodedString() }),
            ("certificates", other.chain.map { $0.base64EncodedString() }), ("privateKey", otherRecord["privateKey"]!),
        ]
        for (field, value) in alterations {
            var json = base
            json[field] = value
            client.records[identity.info.id] = try JSONSerialization.data(withJSONObject: json)
            self.reject(.corruptStore) { _ = try store.read(id: identity.info.id) }
        }
        for data in [Data("not-json".utf8), Data(repeating: 0, count: GGSigningKeychain.recordByteLimit + 1)] {
            client.records[identity.info.id] = data
            self.reject(.corruptStore) { _ = try store.list() }
        }
        XCTAssertTrue(client.deletes.isEmpty)
        XCTAssertEqual(client.adds.count, 2)
    }

    func testInvalidEnumerationAndUnsafeAccountIDsFailClosed() throws {
        let client = SigningMemoryKeychain()
        let store = GGSigningKeychain(client: client)
        let id = String(repeating: "a", count: 64)
        let row = [kSecAttrService as String: "com.local.telegram.signing-manager.identities.v1", kSecAttrAccount as String: id]
        for rows in [[row, row], [[kSecAttrService as String: "another-service", kSecAttrAccount as String: id]],
                     [[kSecAttrAccount as String: "../escape"]], Array(repeating: row, count: 33)] {
            client.enumerationOverride = rows
            self.reject(.corruptStore) { _ = try store.list() }
        }
        let calls = client.copies.count
        for id in ["../escape", "", String(repeating: "A", count: 64), String(repeating: "g", count: 64)] {
            self.reject(.corruptStore) { _ = try store.read(id: id) }
            self.reject(.corruptStore) { try store.remove(id: id) }
        }
        XCTAssertEqual(client.copies.count, calls)
        XCTAssertTrue(client.deletes.isEmpty)
    }

    func testBoundedReadRejectsEmptyDirectorySymlinkRemoteAndCancellation() throws {
        let data = Data(repeating: 7, count: 64 * 1_024 + 1)
        let url = try self.file(data, name: "material.p12")
        XCTAssertEqual(try GGSigningMaterialFiles.localRead(url, byteLimit: data.count, cancellation: GGSigningCancellation()), data)
        self.reject(.limit) { _ = try GGSigningMaterialFiles.localRead(url, byteLimit: data.count - 1, cancellation: GGSigningCancellation()) }
        for limit in [0, -1, GGSigningIdentity.pkcs12ByteLimit + 1] {
            self.reject(.limit) { _ = try GGSigningMaterialFiles.localRead(url, byteLimit: limit, cancellation: GGSigningCancellation()) }
        }
        let empty = try self.file(Data(), name: "empty.p12")
        let link = self.scratch.appendingPathComponent("link.p12")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: url)
        for source in [empty, link, self.scratch!, URL(string: "https://example.invalid/key.p12")!] {
            self.reject(.file) { _ = try GGSigningMaterialFiles.localRead(source, byteLimit: 100_000, cancellation: GGSigningCancellation()) }
        }
        let cancelled = GGSigningCancellation()
        cancelled.cancel()
        XCTAssertThrowsError(try GGSigningMaterialFiles.read(url, byteLimit: data.count, cancellation: cancelled)) {
            XCTAssertEqual($0 as? GGSigningError, .cancelled)
        }
        XCTAssertEqual(try Data(contentsOf: url), data)
    }

    func testBoundedReadRejectsNamedPipeWithoutReadingOrChangingIt() throws {
        let pipe = self.scratch.appendingPathComponent("provider-pipe.p12")
        let status = pipe.withUnsafeFileSystemRepresentation { path -> Int32 in
            guard let path else { return -1 }
            return mkfifo(path, 0o600)
        }
        XCTAssertEqual(status, 0)
        self.reject(.file) {
            _ = try GGSigningMaterialFiles.localRead(pipe, byteLimit: GGSigningIdentity.pkcs12ByteLimit, cancellation: GGSigningCancellation())
        }
        var properties = stat()
        XCTAssertEqual(pipe.withUnsafeFileSystemRepresentation { path in
            guard let path else { return Int32(-1) }
            return lstat(path, &properties)
        }, 0)
        XCTAssertEqual(properties.st_mode & S_IFMT, S_IFIFO)
    }

    func testProfileReviewRequiresLocalCertificateAndNeverClaimsCMSVerification() throws {
        let identity = try self.identity()
        let store = try self.profileStore()
        let data = try SigningMaterialProfileFixture.data(certificates: identity.chain)
        let review = try store.review(data, certificates: [identity.info])
        XCTAssertFalse(review.metadata.cmsVerified)
        XCTAssertEqual(review.metadata.teamIdentifiers, ["SYNTHETIC-TEAM"])
        XCTAssertEqual(review.metadata.applicationIdentifierPrefixes, ["OLD-PREFIX"])
        XCTAssertEqual(review.metadata.developerCertificateSHA256, [identity.info.id])
        XCTAssertTrue(try store.list().isEmpty)
        self.reject(.noMatchingCertificate) { _ = try store.review(data, certificates: []) }
        let other = try self.identity(GGSigningSyntheticMaterials.ec256)
        self.reject(.noMatchingCertificate) { _ = try store.review(data, certificates: [other.info]) }
        // This fixture has no CMS signer at all. Matching is deliberately NOT a trust assertion.
        XCTAssertFalse(review.metadata.cmsVerified)
    }

    func testProvisioningIsNeededOnlyWhenLocalMaterialsCannotMeetTheRequest() throws {
        let identity = try self.identity()
        let certificates = GGSigningKeychain(service: "public-local-plan-test", client: SigningMemoryKeychain())
        try certificates.insert(identity)
        let store = try self.profileStore()
        let expiry = Date().addingTimeInterval(24 * 3_600)
        let device = "00000001-abcdef0123456789"
        let team = "TESTTEAM01"
        let grants: [String: Any] = ["application-identifier": team + ".synthetic.test", "com.apple.developer.team-identifier": team,
                                     "get-task-allow": true]
        let profile = try SigningMaterialProfileFixture.data(certificates: identity.chain, changes: [
            "TeamIdentifier": [team], "ApplicationIdentifierPrefix": [team], "Entitlements": grants,
            "ProvisionedDevices": [device], "Platform": ["iOS", "xrOS"], "ExpirationDate": expiry
        ])
        let path = "Payload/Test.app"
        let slice = GGSigningMachOSlice(cpuType: 0x0100000c, encrypted: false, hasCodeSignature: true,
                                         entitlementKeys: grants.keys.sorted(), hasDEREntitlements: true)
        let bundle = GGSigningBundleMetadata(path: path, kind: .application, name: "Synthetic", bundleIdentifier: "synthetic.test",
                                             version: "1", build: "1", executable: "Test", slices: [slice], profile: nil, hasResourceSeal: true, iconPaths: [])
        let application = GGSigningApplication(id: UUID(), importedAt: Date(), originalFilename: "Test.ipa", archiveBytes: 1,
                                               expandedBytes: 1, archiveSHA256: String(repeating: "a", count: 64), rootBundlePath: path,
                                               bundles: [bundle], dynamicLibraries: [], signature: .unknown, installation: .unknown, lastSignedAt: nil)
        let inspections = [Data((path + "/Test").utf8): [GGSigningMachOEntitlementInspection(inventory: slice, hasXMLEntitlements: true,
                                                                                               entitlements: try GGSigningEntitlements(propertyList: grants))]]
        func needs(_ udid: String = device, laterThan date: Date? = nil) throws -> Bool {
            return try GGSigningLocalPlan.needsProvisioning(application: application, inspections: inspections, deviceUDID: udid,
                materialsRoot: self.scratch.appendingPathComponent("store"), laterThan: date, cancellation: GGSigningCancellation(), allowIdentityRewrite: false, certificates: certificates)
        }
        XCTAssertTrue(try needs())
        let review = try store.review(profile, certificates: [identity.info])
        try store.insert(profile, reviewed: review, certificates: [identity.info])
        XCTAssertFalse(try needs())
        XCTAssertFalse(try needs(laterThan: Date()))
        XCTAssertTrue(try needs(laterThan: expiry))
        XCTAssertTrue(try needs("00000002-abcdef0123456789"))
    }

    func testProfileCommitRechecksBytesReviewAndCurrentCertificateMembership() throws {
        let identity = try self.identity()
        let store = try self.profileStore()
        let data = try SigningMaterialProfileFixture.data(certificates: identity.chain)
        let review = try store.review(data, certificates: [identity.info])
        self.reject(.noMatchingCertificate) { try store.insert(data, reviewed: review, certificates: []) }
        let altered = try SigningMaterialProfileFixture.data(certificates: identity.chain, name: "Changed after review")
        self.reject(.corruptStore) { try store.insert(altered, reviewed: review, certificates: [identity.info]) }
        XCTAssertTrue(try store.list().isEmpty)
        try store.insert(data, reviewed: review, certificates: [identity.info])
        XCTAssertEqual(try store.list(), [review])
        let original = self.profilePath(review.id).appendingPathComponent("profile.mobileprovision")
        XCTAssertEqual(try Data(contentsOf: original), data)
        self.reject(.duplicate) { try store.insert(data, reviewed: review, certificates: [identity.info]) }
        XCTAssertEqual(try Data(contentsOf: original), data)
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: self.scratch.appendingPathComponent("store/ProfileStaging").path).isEmpty)
        let reopened = GGSigningProfileStore(root: self.scratch.appendingPathComponent("store"))
        try reopened.prepare()
        XCTAssertEqual(try reopened.list(), [review])
        try reopened.remove(id: review.id)
        XCTAssertTrue(try reopened.list().isEmpty)
    }

    func testTamperedOriginalAndMetadataDoNotGetResetOrTrusted() throws {
        let identity = try self.identity()
        let store = try self.profileStore()
        let data = try SigningMaterialProfileFixture.data(certificates: identity.chain)
        let review = try store.review(data, certificates: [identity.info])
        try store.insert(data, reviewed: review, certificates: [identity.info])
        let path = self.profilePath(review.id)
        let original = path.appendingPathComponent("profile.mobileprovision")
        let metadata = path.appendingPathComponent("metadata.json")
        let saved = try Data(contentsOf: metadata)
        let changed = try SigningMaterialProfileFixture.data(certificates: identity.chain, name: "tampered")
        try changed.write(to: original)
        self.reject(.corruptStore) { _ = try store.list() }
        XCTAssertEqual(try Data(contentsOf: original), changed)
        try data.write(to: original)
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: saved) as? [String: Any])
        var details = try XCTUnwrap(json["metadata"] as? [String: Any])
        details["cmsVerified"] = true
        json["metadata"] = details
        try JSONSerialization.data(withJSONObject: json).write(to: metadata)
        self.reject(.corruptStore) { _ = try store.list() }
        XCTAssertTrue(FileManager.default.fileExists(atPath: original.path))
        try saved.write(to: metadata)
        XCTAssertEqual(try store.list(), [review])
    }

    func testProfileBoundsAndParserFieldTypesCannotCreateOversizedReview() throws {
        let identity = try self.identity()
        let store = try self.profileStore()
        for data in [Data(), Data(repeating: 0, count: GGSigningProfileStore.byteLimit + 1)] {
            self.reject(.limit) { _ = try store.review(data, certificates: [identity.info]) }
        }
        let changesList: [[String: Any]] = [["ProvisionedDevices": "not a list"], ["ProvisionedDevices": [String(repeating: "d", count: 129)]],
                                          ["Entitlements": ["application-identifier": 123]],
                                          ["Entitlements": ["application-identifier": String(repeating: "x", count: 1_025)]]]
        for changes in changesList {
            let data = try SigningMaterialProfileFixture.data(certificates: identity.chain, changes: changes)
            XCTAssertThrowsError(try store.review(data, certificates: [identity.info])) { XCTAssertEqual($0 as? GGSigningError, .malformedProfile) }
        }
        let repeated = try SigningMaterialProfileFixture.data(certificates: identity.chain + identity.chain)
        XCTAssertEqual(try store.review(repeated, certificates: [identity.info]).metadata.developerCertificateSHA256, [identity.info.id])
    }

    func testRecoveryOnlyRemovesKnownUUIDStagingDirectories() throws {
        let store = try self.profileStore()
        let staging = self.scratch.appendingPathComponent("store/ProfileStaging")
        let work = staging.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        try Data([1]).write(to: work.appendingPathComponent("unfinished"))
        try store.prepare()
        XCTAssertFalse(FileManager.default.fileExists(atPath: work.path))
        let unrelated = staging.appendingPathComponent("do-not-delete")
        try Data([2]).write(to: unrelated)
        self.reject(.corruptStore) { try store.prepare() }
        XCTAssertEqual(try Data(contentsOf: unrelated), Data([2]))
        try FileManager.default.removeItem(at: unrelated)
        let link = staging.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: self.scratch)
        self.reject(.corruptStore) { try store.prepare() }
        XCTAssertTrue(FileManager.default.fileExists(atPath: self.scratch.path))
    }

    func testProfileDirectoryAndFileLinksCannotReadOrDeleteOutsideStore() throws {
        let store = try self.profileStore()
        let id = String(repeating: "b", count: 64)
        let path = self.profilePath(id)
        let protected = try self.file(Data([3]), name: "outside")
        try FileManager.default.createSymbolicLink(at: path, withDestinationURL: self.scratch)
        self.reject(.corruptStore) { _ = try store.list() }
        self.reject(.corruptStore) { try store.remove(id: id) }
        self.reject(.corruptStore) { try store.remove(id: "../escape") }
        XCTAssertEqual(try Data(contentsOf: protected), Data([3]))
        try FileManager.default.removeItem(at: path)
        try FileManager.default.createDirectory(at: path, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: path.appendingPathComponent("profile.mobileprovision"), withDestinationURL: protected)
        XCTAssertThrowsError(try store.list())
        XCTAssertEqual(try Data(contentsOf: protected), Data([3]))
    }

    func testRecoveryPreflightsWholeProfileStagingSetBeforeDeletingAnything() throws {
        var removed: [URL] = []
        let store = GGSigningProfileStore(root: self.scratch.appendingPathComponent("store"), removeStagingItem: { url in
            removed.append(url)
            try FileManager.default.removeItem(at: url)
        })
        try store.prepare()
        let staging = self.scratch.appendingPathComponent("store/ProfileStaging")
        let work = staging.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        let unfinished = work.appendingPathComponent("unfinished")
        try Data([1]).write(to: unfinished)
        let unknown = staging.appendingPathComponent("unrecognized-work")
        let uuidFile = staging.appendingPathComponent(UUID().uuidString)
        let link = staging.appendingPathComponent(UUID().uuidString)
        let outside = try self.file(Data([3]), name: "outside-recovery")
        for invalid in [unknown, uuidFile, link] {
            if invalid == link {
                try FileManager.default.createSymbolicLink(at: invalid, withDestinationURL: self.scratch)
            } else {
                try Data([2]).write(to: invalid)
            }
            self.reject(.corruptStore) { try store.prepare() }
            XCTAssertTrue(removed.isEmpty)
            XCTAssertEqual(try Data(contentsOf: unfinished), Data([1]))
            XCTAssertEqual(try Data(contentsOf: outside), Data([3]))
            if invalid != link { XCTAssertEqual(try Data(contentsOf: invalid), Data([2])) }
            try FileManager.default.removeItem(at: invalid)
        }
        try store.prepare()
        XCTAssertEqual(removed, [work])
        XCTAssertFalse(FileManager.default.fileExists(atPath: work.path))
        XCTAssertEqual(try Data(contentsOf: outside), Data([3]))
    }

    func testCommittedProfileRemovalSurvivesCleanupFailureAndRecoveryKeepsSurvivor() throws {
        var failCleanup = true
        var attempted: [URL] = []
        let store = GGSigningProfileStore(root: self.scratch.appendingPathComponent("store"), removeStagingItem: { url in
            attempted.append(url)
            if failCleanup { throw GGSigningMaterialError.file }
            try FileManager.default.removeItem(at: url)
        })
        try store.prepare()
        let identity = try self.identity()
        let firstBytes = try SigningMaterialProfileFixture.data(certificates: identity.chain, name: "removed")
        let secondBytes = try SigningMaterialProfileFixture.data(certificates: identity.chain, name: "kept")
        let source = try self.file(firstBytes, name: "source.mobileprovision")
        let first = try store.review(firstBytes, certificates: [identity.info])
        let second = try store.review(secondBytes, certificates: [identity.info])
        try store.insert(firstBytes, reviewed: first, certificates: [identity.info])
        try store.insert(secondBytes, reviewed: second, certificates: [identity.info])
        XCTAssertNoThrow(try store.remove(id: first.id))
        XCTAssertEqual(try store.list(), [second])
        XCTAssertEqual(attempted.count, 1)
        let trash = try XCTUnwrap(attempted.first)
        XCTAssertEqual(try Data(contentsOf: trash.appendingPathComponent("profile.mobileprovision")), firstBytes)
        self.reject(.file) { try store.prepare() }
        XCTAssertEqual(try store.list(), [second])
        XCTAssertEqual(attempted, [trash, trash])
        failCleanup = false
        try store.prepare()
        XCTAssertEqual(attempted, [trash, trash, trash])
        XCTAssertFalse(FileManager.default.fileExists(atPath: trash.path))
        XCTAssertEqual(try store.list(), [second])
        XCTAssertEqual(try Data(contentsOf: self.profilePath(second.id).appendingPathComponent("profile.mobileprovision")), secondBytes)
        XCTAssertEqual(try Data(contentsOf: source), firstBytes)
    }

    func testProfileFilesAreProtectedAndExcludedFromBackup() throws {
        let identity = try self.identity()
        let store = try self.profileStore()
        let data = try SigningMaterialProfileFixture.data(certificates: identity.chain)
        let review = try store.review(data, certificates: [identity.info])
        try store.insert(data, reviewed: review, certificates: [identity.info])
        for path in [self.profilePath(review.id), self.profilePath(review.id).appendingPathComponent("profile.mobileprovision"),
                     self.profilePath(review.id).appendingPathComponent("metadata.json")] {
            XCTAssertEqual(try path.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup, true)
            let attributes = try FileManager.default.attributesOfItem(atPath: path.path)
            XCTAssertEqual(attributes[.protectionKey] as? FileProtectionType, .complete)
        }
    }

    func testExpiryBandsHaveExactBoundariesAndNonfiniteDatesStayUnknown() {
        let now = Date(timeIntervalSince1970: 1_000_000)
        for (seconds, band) in [(-1.0, GGSigningExpiryBand.expired), (0, .expired), (86_399, .urgent),
                                (86_400, .soon), (259_200, .soon), (259_201, .healthy)] {
            XCTAssertEqual(GGSigningExpiryBand.value(expiry: now.addingTimeInterval(seconds), now: now), band)
        }
        XCTAssertEqual(GGSigningExpiryBand.value(expiry: nil, now: now), .unknown)
        XCTAssertEqual(GGSigningExpiryBand.value(expiry: Date(timeIntervalSince1970: .infinity), now: now), .unknown)
        XCTAssertEqual(GGSigningExpiryBand.value(expiry: now, now: Date(timeIntervalSince1970: .nan)), .unknown)
    }

    private func identity(_ data: Data = GGSigningSyntheticMaterials.rsa) throws -> GGSigningPreparedIdentity {
        return try GGSigningIdentity.prepare(pkcs12: data, password: GGSigningSyntheticMaterials.password,
                                            now: Date(timeIntervalSince1970: 1_800_000_000))
    }

    private func profileStore() throws -> GGSigningProfileStore {
        let store = GGSigningProfileStore(root: self.scratch.appendingPathComponent("store"))
        try store.prepare()
        return store
    }

    private func profilePath(_ id: String) -> URL { self.scratch.appendingPathComponent("store/Profiles/" + id) }

    private func file(_ data: Data, name: String) throws -> URL {
        let url = self.scratch.appendingPathComponent(name)
        try data.write(to: url)
        return url
    }

    private func reject(_ error: GGSigningMaterialError, action: () throws -> Void, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertThrowsError(try action(), file: file, line: line) { XCTAssertEqual($0 as? GGSigningMaterialError, error, file: file, line: line) }
    }

    private func assertScope(_ query: [String: Any], service: String, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(query[kSecClass as String] as? String, kSecClassGenericPassword as String, file: file, line: line)
        XCTAssertEqual(query[kSecAttrService as String] as? String, service, file: file, line: line)
        XCTAssertEqual(query[kSecAttrSynchronizable as String] as? Bool, false, file: file, line: line)
        XCTAssertNil(query[kSecAttrAccessGroup as String], file: file, line: line)
    }
}

final class SigningPKCS12Spy: GGSigningPKCS12Client {
    var calls = 0
    var options: [String: Any]?
    var transform: (([[String: Any]]) -> [[String: Any]])?
    var beforeImport: (() -> Void)?

    func unpack(_ data: Data, options: [String: Any]) -> (OSStatus, CFArray?) {
        self.calls += 1
        self.options = options
        self.beforeImport?()
        let (status, result) = GGSigningSystemPKCS12().unpack(data, options: options)
        guard status == errSecSuccess, let transform, let rows = result as? [[String: Any]] else { return (status, result) }
        return (status, transform(rows) as CFArray)
    }
}

/// Same dictionary API as Security, but fully in-memory and isolated from the simulator Keychain.
final class SigningMemoryKeychain: GGSigningKeychainClient {
    var records: [String: Data] = [:]
    var copies: [[String: Any]] = []
    var adds: [[String: Any]] = []
    var deletes: [[String: Any]] = []
    var enumerationOverride: [[String: Any]]?
    var copyStatus: OSStatus?
    var addStatus: OSStatus?
    var deleteStatus: OSStatus?
    var beforeAdd: (() -> Void)?
    var beforeDelete: (() -> Void)?

    func copy(_ query: [String: Any]) -> (OSStatus, CFTypeRef?) {
        self.copies.append(query)
        if let status = self.copyStatus { return (status, nil) }
        if let id = query[kSecAttrAccount as String] as? String {
            guard let data = self.records[id] else { return (errSecItemNotFound, nil) }
            return (errSecSuccess, data as CFData)
        }
        let rows = self.enumerationOverride ?? self.records.keys.sorted().map {
            [kSecAttrService as String: query[kSecAttrService as String]!, kSecAttrAccount as String: $0]
        }
        return rows.isEmpty ? (errSecItemNotFound, nil) : (errSecSuccess, rows as CFArray)
    }

    func add(_ attributes: [String: Any]) -> OSStatus {
        self.beforeAdd?()
        self.adds.append(attributes)
        if let status = self.addStatus { return status }
        guard let id = attributes[kSecAttrAccount as String] as? String,
              let data = attributes[kSecValueData as String] as? Data else { return errSecParam }
        guard self.records[id] == nil else { return errSecDuplicateItem }
        self.records[id] = data
        return errSecSuccess
    }

    func delete(_ query: [String: Any]) -> OSStatus {
        self.beforeDelete?()
        self.deletes.append(query)
        if let status = self.deleteStatus { return status }
        guard let id = query[kSecAttrAccount as String] as? String else { return errSecParam }
        return self.records.removeValue(forKey: id) == nil ? errSecItemNotFound : errSecSuccess
    }
}

enum SigningMaterialProfileFixture {
    static func data(certificates: [Data], name: String = "Synthetic unverified profile", changes: [String: Any] = [:]) throws -> Data {
        var values: [String: Any] = [
            "UUID": "SYNTHETIC-PROFILE", "Name": name, "TeamIdentifier": ["SYNTHETIC-TEAM"],
            "ApplicationIdentifierPrefix": ["OLD-PREFIX"], "CreationDate": Date(timeIntervalSince1970: 1_700_000_000),
            "ExpirationDate": Date(timeIntervalSince1970: 2_000_000_000), "DeveloperCertificates": certificates,
            "Entitlements": ["application-identifier": "OLD-PREFIX.synthetic.test"],
        ]
        values.merge(changes) { _, new in new }
        let plist = try PropertyListSerialization.data(fromPropertyList: values, format: .xml, options: 0)
        let base = Data([0x2a, 0x86, 0x48, 0x86, 0xf7, 0x0d, 0x01, 0x07])
        let content = self.der(0x30, self.der(0x06, base + Data([1])) + self.der(0xa0, self.der(0x04, plist)))
        let signed = self.der(0x30, self.der(0x02, Data([1])) + self.der(0x31, Data()) + content + self.der(0x31, Data()))
        return self.der(0x30, self.der(0x06, base + Data([2])) + self.der(0xa0, signed))
    }

    private static func der(_ tag: UInt8, _ payload: Data) -> Data {
        var data = Data([tag])
        if payload.count < 128 { data.append(UInt8(payload.count)) }
        else {
            var count = payload.count
            var bytes: [UInt8] = []
            while count > 0 { bytes.insert(UInt8(count & 255), at: 0); count >>= 8 }
            data.append(UInt8(0x80 | bytes.count))
            data.append(contentsOf: bytes)
        }
        return data + payload
    }
}

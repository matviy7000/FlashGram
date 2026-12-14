import CommonCrypto
import CryptoKit
import Foundation

/// Cryptographic primitives that CryptoKit does not expose directly but the
/// Grand Slam flow needs: PBKDF2-HMAC-SHA256 and AES-CBC decryption (PKCS#7).
enum GGSigningAppleCrypto {
    /// PBKDF2-HMAC-SHA256 (RFC 2898). Apple derives 32 bytes, so a single block
    /// is produced; the loop is written for the general case anyway.
    static func pbkdf2SHA256(
        password: Data, salt: Data, iterations: Int, keyLength: Int
    ) -> Data? {
        guard iterations > 0, keyLength > 0 else { return nil }
        let digestLength = 32
        let blockCount = (keyLength + digestLength - 1) / digestLength
        let key = SymmetricKey(data: password)
        var derived = Data()
        derived.reserveCapacity(blockCount * digestLength)
        for block in 1...blockCount {
            var message = salt
            var index = UInt32(block).bigEndian
            withUnsafeBytes(of: &index) { message.append(contentsOf: $0) }

            var hmac = CryptoKit.HMAC<SHA256>(key: key)
            hmac.update(data: message)
            var current = Data(hmac.finalize())
            var accumulated = current

            if iterations > 1 {
                for _ in 1..<iterations {
                    var step = CryptoKit.HMAC<SHA256>(key: key)
                    step.update(data: current)
                    current = Data(step.finalize())
                    for position in 0..<accumulated.count {
                        accumulated[position] ^= current[position]
                    }
                }
            }
            derived.append(accumulated)
        }
        return derived.prefix(keyLength)
    }

    /// AES-256-CBC with PKCS#7 padding, as used by the `spd` field.
    static func decryptAESCBC(_ ciphertext: Data, key: Data, iv: Data) -> Data? {
        guard key.count == kCCKeySizeAES256, iv.count == kCCBlockSizeAES128 else { return nil }
        var output = Data(count: ciphertext.count + kCCBlockSizeAES128)
        var outputLength = 0
        let capacity = output.count
        let status = key.withUnsafeBytes { keyBytes in
            iv.withUnsafeBytes { ivBytes in
                ciphertext.withUnsafeBytes { cipherBytes in
                    output.withUnsafeMutableBytes { outputBytes in
                        CCCrypt(
                            CCOperation(kCCDecrypt),
                            CCAlgorithm(kCCAlgorithmAES),
                            CCOptions(kCCOptionPKCS7Padding),
                            keyBytes.baseAddress, key.count,
                            ivBytes.baseAddress,
                            cipherBytes.baseAddress, ciphertext.count,
                            outputBytes.baseAddress, capacity,
                            &outputLength
                        )
                    }
                }
            }
        }
        guard status == kCCSuccess else { return nil }
        output.count = outputLength
        return output
    }

    /// AES-256-GCM as used by the `et` field: the first three bytes are the
    /// authenticated data, then a 16-byte nonce, the ciphertext and a 16-byte tag.
    static func decryptAESGCM(_ payload: Data, key: Data) -> Data? {
        guard payload.count >= 35 else { return nil }
        let version = payload.prefix(3)
        let nonceBytes = payload[3..<19]
        let sealed = payload[(payload.count - 16)...]
        let ciphertext = payload[19..<(payload.count - 16)]
        do {
            let nonce = try AES.GCM.Nonce(data: nonceBytes)
            let box = try AES.GCM.SealedBox(nonce: nonce, ciphertext: ciphertext, tag: sealed)
            return try AES.GCM.open(box, using: SymmetricKey(data: key), authenticating: version)
        } catch {
            return nil
        }
    }
}

import CryptoKit
import Foundation

enum GGSigningAppleAuthError: Error, Equatable {
    case invalidCredentials
    case accountLocked
    case invalidAnisette
    case requiresTwoFactor
    case incorrectVerificationCode
    case handshake
    case rejected(code: Int, message: String)
    case network
}

/// A signed-in Apple account as the portal needs it. The `authToken` is Apple's
/// short-lived Grand Slam token for the Xcode service; the SRP/GSA session
/// tokens (`idmsToken`, `sessionKey`, `continuation`) allow silent `apptokens`
/// renewal without ever storing the user's password.
struct GGSigningAppleAccount: Codable, Equatable, Sendable {
    let username: String
    let dsid: String
    let authToken: String
    let updatedAt: Date
    var idmsToken: String? = nil
    var sessionKey: Data? = nil
    var continuation: Data? = nil

    var canRefreshAppToken: Bool {
        guard let idmsToken, !idmsToken.isEmpty,
              let sessionKey, !sessionKey.isEmpty,
              let continuation, !continuation.isEmpty else {
            return false
        }
        return true
    }
}

struct GGSigningAppleTwoFactorChallenge: Equatable, Sendable {
    enum Method: String, Equatable, Sendable {
        case trustedDevice, sms
    }
    let method: Method
}

enum GGSigningAppleAuthOutcome: Sendable {
    case authenticated(GGSigningAppleAccount)
    case twoFactor(GGSigningAppleTwoFactorChallenge)
}

/// The Grand Slam sign-in: SRP `init`/`complete`, the two-factor challenge, and
/// the app token the developer portal accepts. Apple sees the password only in
/// the SRP proof computed here; the anisette headers are the only device signal.
///
/// One instance owns one sign-in attempt. Two-factor state stays inside the actor
/// (the DSID and IDMS token) so the UI only ever holds an opaque challenge.
actor GGSigningAppleGSAClient {
    static let appTokenApp = "com.apple.gs.xcode.auth"
    private static let serviceURL = URL(string: "https://gsa.apple.com/grandslam/GsService2")!
    private static let validateURL = URL(string: "https://gsa.apple.com/grandslam/GsService2/validate")!
    private static let trustedDeviceURL = URL(string: "https://gsa.apple.com/auth/verify/trusteddevice")!
    private static let smsPutURL = URL(string: "https://gsa.apple.com/auth/verify/phone/put?mode=sms")!
    private static let smsVerifyURL = URL(string: "https://gsa.apple.com/auth/verify/phone/securitycode?referrer=/auth/verify/phone/put")!

    private struct Pending {
        let dsid: String
        let idmsToken: String
        let method: GGSigningAppleTwoFactorChallenge.Method
    }

    private let anisette: GGSigningAnisette
    private let session: URLSession
    private var username: String?
    private var password: String?
    private var pending: Pending?

    init(anisette: GGSigningAnisette, timeout: TimeInterval = 60) {
        self.anisette = anisette
        let configuration = URLSessionConfiguration.ephemeral
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.httpCookieAcceptPolicy = .never
        configuration.httpShouldSetCookies = false
        configuration.urlCredentialStorage = nil
        configuration.waitsForConnectivity = false
        configuration.timeoutIntervalForRequest = max(10, timeout)
        configuration.timeoutIntervalForResource = max(20, timeout * 2)
        self.session = URLSession(configuration: configuration)
    }

    /// Starts (or restarts) a sign-in. Returns either a live account or the
    /// challenge the UI must answer with `submitTwoFactorCode`.
    func signIn(username unsanitized: String, password: String,
                cancellation: GGSigningCancellation) async throws -> GGSigningAppleAuthOutcome {
        let sanitized = unsanitized.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !sanitized.isEmpty, !password.isEmpty, sanitized.utf8.count <= 320, password.utf8.count <= 1_024 else {
            throw GGSigningAppleAuthError.invalidCredentials
        }
        self.username = sanitized
        self.password = password
        self.pending = nil
        return try await self.run(cancellation: cancellation)
    }

    /// Answers the challenge and, when Apple accepts it, runs the whole sign-in
    /// again so the portal token is issued in the now-trusted session.
    func submitTwoFactorCode(_ rawCode: String,
                             cancellation: GGSigningCancellation) async throws -> GGSigningAppleAuthOutcome {
        let code = rawCode.trimmingCharacters(in: .whitespacesAndNewlines)
        guard code.count == 6, code.allSatisfy({ $0.isASCII && $0.isNumber }) else {
            throw GGSigningAppleAuthError.incorrectVerificationCode
        }
        guard let pending = self.pending else { throw GGSigningAppleAuthError.requiresTwoFactor }
        try cancellation.check()
        let anisetteData = try await self.anisette.headers(cancellation: cancellation)
        switch pending.method {
        case .trustedDevice:
            var request = Self.twoFactorRequest(url: Self.validateURL, dsid: pending.dsid,
                                                idmsToken: pending.idmsToken, anisetteData: anisetteData)
            request.httpMethod = "POST"
            // `allHTTPHeaderFields?[...] =` would silently edit a copy.
            request.setValue(code, forHTTPHeaderField: "security-code")
            let (data, _) = try await self.perform(request)
            guard let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else {
                throw GGSigningAppleAuthError.handshake
            }
            let errorCode = plist["ec"] as? Int ?? 0
            if errorCode == -21669 { throw GGSigningAppleAuthError.incorrectVerificationCode }
            guard errorCode == 0 else {
                throw GGSigningAppleAuthError.rejected(code: errorCode,
                                                       message: Self.sanitize(plist["em"] as? String ?? ""))
            }
        case .sms:
            var request = Self.twoFactorRequest(url: Self.smsVerifyURL, dsid: pending.dsid,
                                                idmsToken: pending.idmsToken, anisetteData: anisetteData)
            request.httpMethod = "POST"
            let body: [String: Any] = [
                "securityCode.code": code,
                "serverInfo": ["mode": "sms", "phoneNumber.id": "1"]
            ]
            guard let bodyData = try? PropertyListSerialization.data(fromPropertyList: body, format: .xml, options: 0) else {
                throw GGSigningAppleAuthError.handshake
            }
            request.httpBody = bodyData
            let (_, response) = try await self.perform(request)
            guard let http = response as? HTTPURLResponse, http.statusCode == 200,
                  http.allHeaderFields.keys.contains(where: {
                      String(describing: $0).caseInsensitiveCompare("X-Apple-PE-Token") == .orderedSame
                  }) else {
                throw GGSigningAppleAuthError.incorrectVerificationCode
            }
        }
        self.pending = nil
        return try await self.run(cancellation: cancellation)
    }

    /// Mints a fresh `com.apple.gs.xcode.auth` token from the persisted GSA session
    /// without storing or re-asking for the Apple ID password.
    func refreshAppToken(for account: GGSigningAppleAccount,
                         cancellation: GGSigningCancellation) async throws -> GGSigningAppleAccount {
        guard let idmsToken = account.idmsToken, !idmsToken.isEmpty,
              let sessionKey = account.sessionKey, !sessionKey.isEmpty,
              let continuation = account.continuation, !continuation.isEmpty else {
            throw GGSigningAppleAuthError.requiresTwoFactor
        }
        try cancellation.check()
        let anisetteData = try await self.anisette.headers(cancellation: cancellation)
        let context = GGSigningAppleSRP(username: account.username, password: "")
        context.dsid = account.dsid
        context.adoptSessionKey(sessionKey)
        let app = Self.appTokenApp
        guard let checksum = context.makeChecksum(appName: app) else {
            throw GGSigningAppleAuthError.handshake
        }
        let tokenResponse = try await self.send([
            "app": [app],
            "c": continuation,
            "checksum": checksum,
            "cpd": Self.clientData(anisetteData),
            "o": "apptokens",
            "t": idmsToken,
            "u": account.dsid
        ], anisetteData: anisetteData, cancellation: cancellation)
        guard let encryptedToken = tokenResponse["et"] as? Data,
              let tokenData = GGSigningAppleCrypto.decryptAESGCM(encryptedToken, key: sessionKey),
              let tokenPlist = try? PropertyListSerialization.propertyList(from: tokenData, format: nil) as? [String: Any],
              let apps = tokenPlist["t"] as? [String: Any],
              let entry = apps[app] as? [String: Any],
              let token = entry["token"] as? String, !token.isEmpty else {
            throw GGSigningAppleAuthError.handshake
        }
        let nextContinuation = (tokenResponse["c"] as? Data) ?? continuation
        return GGSigningAppleAccount(
            username: account.username,
            dsid: account.dsid,
            authToken: token,
            updatedAt: Date(),
            idmsToken: idmsToken,
            sessionKey: sessionKey,
            continuation: nextContinuation
        )
    }

    /// Requests a 6-digit SMS fallback code when the user doesn't have their
    /// trusted Apple device nearby.
    func requestSMSCode(cancellation: GGSigningCancellation) async throws -> GGSigningAppleTwoFactorChallenge {
        guard let pending = self.pending else { throw GGSigningAppleAuthError.requiresTwoFactor }
        try cancellation.check()
        let anisetteData = try await self.anisette.headers(cancellation: cancellation)
        try await self.requestSMS(dsid: pending.dsid, idmsToken: pending.idmsToken,
                                  anisetteData: anisetteData, cancellation: cancellation)
        self.pending = Pending(dsid: pending.dsid, idmsToken: pending.idmsToken, method: .sms)
        return GGSigningAppleTwoFactorChallenge(method: .sms)
    }

    // MARK: - Sign-in

    private func run(cancellation: GGSigningCancellation) async throws -> GGSigningAppleAuthOutcome {
        guard let username = self.username, let password = self.password else {
            throw GGSigningAppleAuthError.invalidCredentials
        }
        try cancellation.check()
        let anisetteData = try await self.anisette.headers(cancellation: cancellation)
        let context = GGSigningAppleSRP(username: username, password: password)
        guard let publicKey = context.start() else { throw GGSigningAppleAuthError.handshake }
        let clientData = Self.clientData(anisetteData)

        let initResponse = try await self.send([
            "A2k": publicKey,
            "cpd": clientData,
            "ps": ["s2k", "s2k_fo"],
            "o": "init",
            "u": username
        ], anisetteData: anisetteData, cancellation: cancellation)

        guard let challenge = initResponse["c"] as? String,
              let salt = initResponse["s"] as? Data,
              let iterations = initResponse["i"] as? Int,
              let serverPublicKey = initResponse["B"] as? Data else {
            throw GGSigningAppleAuthError.handshake
        }
        context.salt = salt
        context.serverPublicKey = serverPublicKey
        let saltProtocol = initResponse["sp"] as? String
        guard let verification = context.makeVerificationMessage(
            iterations: iterations, passwordIsHexDigest: saltProtocol == "s2k_fo"
        ) else { throw GGSigningAppleAuthError.handshake }

        let completeResponse = try await self.send([
            "c": challenge,
            "cpd": clientData,
            "M1": verification,
            "o": "complete",
            "u": username
        ], anisetteData: anisetteData, cancellation: cancellation)

        guard let serverProof = completeResponse["M2"] as? Data,
              let encryptedData = completeResponse["spd"] as? Data,
              let status = completeResponse["Status"] as? [String: Any] else {
            throw GGSigningAppleAuthError.handshake
        }
        guard context.verifyServerProof(serverProof) else { throw GGSigningAppleAuthError.handshake }
        let key = context.makeHMACKey("extra data key:")
        var iv = context.makeHMACKey("extra data iv:")
        guard iv.count >= 16 else { throw GGSigningAppleAuthError.handshake }
        iv = iv.prefix(16)
        guard let plaintext = GGSigningAppleCrypto.decryptAESCBC(encryptedData, key: key, iv: iv),
              let decrypted = try? PropertyListSerialization.propertyList(from: plaintext, format: nil) as? [String: Any],
              let dsid = decrypted["adsid"] as? String,
              let idmsToken = decrypted["GsIdmsToken"] as? String else {
            throw GGSigningAppleAuthError.handshake
        }
        context.dsid = dsid

        switch status["au"] as? String {
        case "trustedDeviceSecondaryAuth":
            try await self.requestTrustedDevice(dsid: dsid, idmsToken: idmsToken,
                                                anisetteData: anisetteData, cancellation: cancellation)
            self.pending = Pending(dsid: dsid, idmsToken: idmsToken, method: .trustedDevice)
            return .twoFactor(GGSigningAppleTwoFactorChallenge(method: .trustedDevice))
        case "secondaryAuth":
            try await self.requestSMS(dsid: dsid, idmsToken: idmsToken,
                                      anisetteData: anisetteData, cancellation: cancellation)
            self.pending = Pending(dsid: dsid, idmsToken: idmsToken, method: .sms)
            return .twoFactor(GGSigningAppleTwoFactorChallenge(method: .sms))
        default:
            break
        }

        guard let sessionKey = decrypted["sk"] as? Data, let continuation = decrypted["c"] as? Data else {
            throw GGSigningAppleAuthError.handshake
        }
        context.adoptSessionKey(sessionKey)
        let app = Self.appTokenApp
        guard let checksum = context.makeChecksum(appName: app) else { throw GGSigningAppleAuthError.handshake }
        let tokenResponse: [String: Any]
        do {
            tokenResponse = try await self.send([
                "app": [app],
                "c": continuation,
                "checksum": checksum,
                "cpd": clientData,
                "o": "apptokens",
                "t": idmsToken,
                "u": dsid
            ], anisetteData: anisetteData, cancellation: cancellation)
        } catch GGSigningAppleAuthError.requiresTwoFactor {
            // The token step can demand a second confirmation even after the
            // password step passed; that request already pushed the prompt.
            self.pending = Pending(dsid: dsid, idmsToken: idmsToken, method: .trustedDevice)
            return .twoFactor(GGSigningAppleTwoFactorChallenge(method: .trustedDevice))
        }

        guard let encryptedToken = tokenResponse["et"] as? Data,
              let tokenData = GGSigningAppleCrypto.decryptAESGCM(encryptedToken, key: sessionKey),
              let tokenPlist = try? PropertyListSerialization.propertyList(from: tokenData, format: nil) as? [String: Any],
              let apps = tokenPlist["t"] as? [String: Any],
              let entry = apps[app] as? [String: Any],
              let token = entry["token"] as? String, !token.isEmpty else {
            throw GGSigningAppleAuthError.handshake
        }
        self.pending = nil
        return .authenticated(GGSigningAppleAccount(username: username, dsid: dsid,
                                                    authToken: token, updatedAt: Date(),
                                                    idmsToken: idmsToken,
                                                    sessionKey: sessionKey,
                                                    continuation: continuation))
    }

    // MARK: - Transport

    private func send(_ parameters: [String: Any], anisetteData: GGSigningAnisetteData,
                      cancellation: GGSigningCancellation) async throws -> [String: Any] {
        try cancellation.check()
        let body: [String: Any] = [
            "Header": ["Version": "1.0.1"],
            "Request": parameters
        ]
        var request = URLRequest(url: Self.serviceURL)
        request.httpMethod = "POST"
        request.setValue("text/x-xml-plist", forHTTPHeaderField: "Content-Type")
        request.setValue(anisetteData.clientInfo, forHTTPHeaderField: "X-MMe-Client-Info")
        request.setValue("*/*", forHTTPHeaderField: "Accept")
        request.setValue("AuthKit/1 (Macintosh; OS X 26.6) (com.apple.dt.Xcode/26.0)", forHTTPHeaderField: "User-Agent")
        request.setValue("close", forHTTPHeaderField: "Connection")
        do {
            request.httpBody = try PropertyListSerialization.data(fromPropertyList: body, format: .xml, options: 0)
        } catch {
            throw GGSigningAppleAuthError.handshake
        }
        let (data, _) = try await self.perform(request)
        guard let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let response = plist["Response"] as? [String: Any],
              let status = response["Status"] as? [String: Any] else {
            throw GGSigningAppleAuthError.handshake
        }
        let errorCode = status["ec"] as? Int ?? 0
        guard errorCode == 0 else {
            switch errorCode {
            case -20101, -22406:
                throw GGSigningAppleAuthError.invalidCredentials
            case -22421:
                throw GGSigningAppleAuthError.invalidAnisette
            case -20209:
                throw GGSigningAppleAuthError.accountLocked
            case -22411:
                throw GGSigningAppleAuthError.requiresTwoFactor
            default:
                throw GGSigningAppleAuthError.rejected(code: errorCode,
                                                       message: Self.sanitize(status["em"] as? String ?? ""))
            }
        }
        return response
    }

    private func perform(_ request: URLRequest) async throws -> (Data, URLResponse) {
        do {
            let (data, response) = try await self.session.data(for: request)
            guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
                throw GGSigningAppleAuthError.network
            }
            return (data, response)
        } catch let error as GGSigningAppleAuthError {
            throw error
        } catch let error as URLError where error.code == .cancelled {
            throw GGSigningError.cancelled
        } catch {
            throw GGSigningAppleAuthError.network
        }
    }

    // MARK: - Two-factor requests

    private func requestTrustedDevice(dsid: String, idmsToken: String, anisetteData: GGSigningAnisetteData,
                                      cancellation: GGSigningCancellation) async throws {
        try cancellation.check()
        let request = Self.twoFactorRequest(url: Self.trustedDeviceURL, dsid: dsid,
                                            idmsToken: idmsToken, anisetteData: anisetteData)
        _ = try await self.perform(request)
    }

    private func requestSMS(dsid: String, idmsToken: String, anisetteData: GGSigningAnisetteData,
                            cancellation: GGSigningCancellation) async throws {
        try cancellation.check()
        var request = Self.twoFactorRequest(url: Self.smsPutURL, dsid: dsid,
                                            idmsToken: idmsToken, anisetteData: anisetteData)
        request.httpMethod = "POST"
        let body: [String: Any] = ["serverInfo": ["phoneNumber.id": "1"]]
        guard let data = try? PropertyListSerialization.data(fromPropertyList: body, format: .xml, options: 0) else {
            throw GGSigningAppleAuthError.handshake
        }
        request.httpBody = data
        _ = try await self.perform(request)
    }

    private static func twoFactorRequest(url: URL, dsid: String, idmsToken: String,
                                         anisetteData: GGSigningAnisetteData) -> URLRequest {
        var request = URLRequest(url: url)
        request.timeoutInterval = 60
        let identity = Data("\(dsid):\(idmsToken)".utf8).base64EncodedString()
        request.setValue("application/x-buddyml", forHTTPHeaderField: "Accept")
        request.setValue("en-us", forHTTPHeaderField: "Accept-Language")
        request.setValue("application/x-plist", forHTTPHeaderField: "Content-Type")
        request.setValue("Xcode", forHTTPHeaderField: "User-Agent")
        request.setValue(appTokenApp, forHTTPHeaderField: "X-Apple-App-Info")
        request.setValue("27.0 (27A5218g)", forHTTPHeaderField: "X-Xcode-Version")
        request.setValue(identity, forHTTPHeaderField: "X-Apple-Identity-Token")
        for (key, value) in anisetteData.headerFields {
            request.setValue(value, forHTTPHeaderField: key)
        }
        request.setValue("close", forHTTPHeaderField: "Connection")
        return request
    }

    private static func clientData(_ anisetteData: GGSigningAnisetteData) -> [String: Any] {
        var clientData: [String: Any] = [
            "bootstrap": true,
            "icscrec": true,
            "pbe": false,
            "prkgen": true,
            "svct": "iCloud",
            "loc": GGSigningAnisetteData.currentLocale
        ]
        for (key, value) in anisetteData.headerFields {
            clientData[key] = value
        }
        return clientData
    }

    private static func sanitize(_ message: String) -> String {
        let trimmed = message.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespaces)
        return String(trimmed.prefix(180))
    }
}

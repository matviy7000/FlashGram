import CryptoKit
import Foundation

enum GGSigningAppleAuthError: Error, Equatable {
    /// Nothing was entered that could be a sign-in.
    case invalidCredentials
    /// Apple checked the password and did not take it.
    case wrongPassword(code: Int)
    /// Apple says it does not know the address. It says the same to a computer it does not take, and it has not seen the
    /// password either way.
    case accountNotFound
    case accountLocked
    case invalidAnisette
    case requiresTwoFactor
    case incorrectVerificationCode
    /// Apple does not take the made-up computer the sign-in comes from. The account was not looked at.
    case identityRefused(code: Int)
    /// Apple sends no code by text to this sign-in.
    case textMessageRefused
    case handshake
    case rejected(code: Int, message: String)
    /// Apple's server answered with an HTTP error instead of a reply.
    case unavailable(status: Int)
    case network

    /// The same request can succeed a moment later.
    var isTemporary: Bool {
        switch self {
        case .network, .unavailable, .handshake: return true
        default: return false
        }
    }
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
    /// A new identity is normally taken at once. The rest are for the day Apple changes its mind about them again.
    private static let identityLimit = 5
    /// An address Apple does not know stays unknown, so fewer computers are tried for it.
    private static let unknownAccountLimit = 3

    private struct Pending {
        let dsid: String
        let idmsToken: String
        let method: GGSigningAppleTwoFactorChallenge.Method
        var phoneID = 1
    }

    private let appleURL: URL
    private let retryPause: TimeInterval
    private let anisette: GGSigningAnisette
    private let session: URLSession
    private var username: String?
    private var password: String?
    private var pending: Pending?

    /// `protocols` and `appleURL` put a server of a test in place of Apple's.
    init(anisette: GGSigningAnisette, timeout: TimeInterval = 30, retryPause: TimeInterval = 1.5, protocols: [AnyClass] = [],
         appleURL: URL = URL(string: "https://gsa.apple.com")!) {
        self.anisette = anisette
        self.appleURL = appleURL
        self.retryPause = retryPause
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
        if !protocols.isEmpty { configuration.protocolClasses = protocols }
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
            var request = self.twoFactorRequest("grandslam/GsService2/validate", pending: pending, anisetteData: anisetteData)
            // `allHTTPHeaderFields?[...] =` would silently edit a copy.
            request.setValue(code, forHTTPHeaderField: "security-code")
            let data = try await self.retrying(cancellation: cancellation) { () -> Data in
                do {
                    request.httpMethod = "GET"
                    return try await self.perform(request).0
                } catch let error as GGSigningAppleAuthError {
                    guard [.unavailable(status: 404), .unavailable(status: 405)].contains(error) else { throw error }
                    request.httpMethod = "POST"
                    return try await self.perform(request).0
                }
            }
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
            let (status, json) = try await self.phoneRequest("auth/verify/phone/securitycode", method: "POST", body: [
                "securityCode": ["code": code],
                "phoneNumber": ["id": pending.phoneID],
                "mode": "sms"
            ], pending: pending, anisetteData: anisetteData)
            guard (200..<300).contains(status) else {
                guard let error = Self.serviceError(json) else { throw GGSigningAppleAuthError.unavailable(status: status) }
                if error.code == -21669 { throw GGSigningAppleAuthError.incorrectVerificationCode }
                throw GGSigningAppleAuthError.rejected(code: error.code, message: error.message)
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
        return try await self.retrying(cancellation: cancellation) {
            try await self.refreshOnce(account, idmsToken: idmsToken, sessionKey: sessionKey, continuation: continuation,
                                       cancellation: cancellation)
        }
    }

    private func refreshOnce(_ account: GGSigningAppleAccount, idmsToken: String, sessionKey: Data, continuation: Data,
                             cancellation: GGSigningCancellation) async throws -> GGSigningAppleAccount {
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
        self.pending = try await self.requestSMS(pending, anisetteData: anisetteData)
        return GGSigningAppleTwoFactorChallenge(method: .sms)
    }

    // MARK: - Sign-in

    /// Repeats what the user would otherwise have to repeat: a request lost on the way, and a sign-in from a computer
    /// Apple does not take, which gets another one.
    private func run(cancellation: GGSigningCancellation) async throws -> GGSigningAppleAuthOutcome {
        var identities = 1
        var unknown = 0
        while true {
            do {
                return try await self.retrying(cancellation: cancellation) { try await self.signInOnce(cancellation: cancellation) }
            } catch let error as GGSigningAppleAuthError {
                switch error {
                case .identityRefused, .invalidAnisette:
                    try await self.anisette.refuseIdentity()
                    guard identities < Self.identityLimit else { throw error }
                    identities += 1
                case .accountNotFound:
                    unknown += 1
                    guard unknown < Self.unknownAccountLimit, identities < Self.identityLimit else { throw error }
                    try await self.anisette.refuseIdentity()
                    identities += 1
                default: throw error
                }
            }
        }
    }

    private func retrying<T>(cancellation: GGSigningCancellation, _ work: () async throws -> T) async throws -> T {
        var attempt = 1
        while true {
            do {
                return try await work()
            } catch let error as GGSigningAppleAuthError where error.isTemporary && attempt < 3 {
                try cancellation.check()
                try await Task.sleep(nanoseconds: UInt64(Double(attempt) * self.retryPause * 1_000_000_000))
                try cancellation.check()
                attempt += 1
            }
        }
    }

    private func signInOnce(cancellation: GGSigningCancellation) async throws -> GGSigningAppleAuthOutcome {
        guard let username = self.username, let password = self.password else {
            throw GGSigningAppleAuthError.invalidCredentials
        }
        try cancellation.check()
        let anisetteData = try await self.anisette.headers(forSignIn: true, cancellation: cancellation)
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

        let challenged = Pending(dsid: dsid, idmsToken: idmsToken, method: .trustedDevice)
        switch status["au"] as? String {
        case "trustedDeviceSecondaryAuth", "trustedDevice":
            return try await self.challengeTrustedDevice(challenged, anisetteData: anisetteData)
        case "secondaryAuth", "sms", "phone":
            do {
                self.pending = try await self.requestSMS(challenged, anisetteData: anisetteData)
                return .twoFactor(GGSigningAppleTwoFactorChallenge(method: .sms))
            } catch let error as GGSigningAppleAuthError {
                // Apple asks for a code by text and then sends none. The devices of the account get one instead.
                switch error {
                case .textMessageRefused, .rejected, .unavailable:
                    return try await self.challengeTrustedDevice(challenged, anisetteData: anisetteData)
                default: throw error
                }
            }
        case nil where Self.integer(status["hsc"]) == 409:
            // The code has already been sent to the devices.
            self.pending = challenged
            return .twoFactor(GGSigningAppleTwoFactorChallenge(method: .trustedDevice))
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
            self.pending = challenged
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
        self.password = nil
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
        var request = URLRequest(url: self.appleURL.appendingPathComponent("grandslam/GsService2"))
        request.httpMethod = "POST"
        request.setValue("text/x-xml-plist", forHTTPHeaderField: "Content-Type")
        request.setValue(anisetteData.clientInfo, forHTTPHeaderField: "X-MMe-Client-Info")
        request.setValue("*/*", forHTTPHeaderField: "Accept")
        request.setValue(anisetteData.userAgent, forHTTPHeaderField: "User-Agent")
        // Without them Apple answers that the account does not exist.
        request.setValue(GGSigningAppleClient.applicationIdentifier, forHTTPHeaderField: "X-Apple-I-Client-Bundle-Id")
        request.setValue(GGSigningAppleClient.applicationName, forHTTPHeaderField: "X-Apple-Client-App-Name")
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
            case -20970:
                throw GGSigningAppleAuthError.accountNotFound
            case -20101, -22406:
                throw GGSigningAppleAuthError.wrongPassword(code: errorCode)
            case -29004, -22410:
                throw GGSigningAppleAuthError.identityRefused(code: errorCode)
            case -22421:
                throw GGSigningAppleAuthError.invalidAnisette
            case -20209:
                throw GGSigningAppleAuthError.accountLocked
            case -22411 where parameters["o"] as? String == "apptokens":
                // Before the token the same code means too many attempts.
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
            guard let http = response as? HTTPURLResponse else { throw GGSigningAppleAuthError.network }
            guard (200..<300).contains(http.statusCode) else {
                throw GGSigningAppleAuthError.unavailable(status: http.statusCode)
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

    /// Whatever Apple says to the request for a code, one may have been sent at the password already, and the next
    /// screen also offers a code by text.
    private func challengeTrustedDevice(_ pending: Pending,
                                        anisetteData: GGSigningAnisetteData) async throws -> GGSigningAppleAuthOutcome {
        var request = self.twoFactorRequest("auth/verify/trusteddevice", pending: pending, anisetteData: anisetteData)
        request.httpMethod = "GET"
        do {
            _ = try await self.perform(request)
        } catch is GGSigningAppleAuthError {}
        self.pending = pending
        return .twoFactor(GGSigningAppleTwoFactorChallenge(method: .trustedDevice))
    }

    private func requestSMS(_ pending: Pending, anisetteData: GGSigningAnisetteData) async throws -> Pending {
        // The numbers of an account do not always start at 1.
        let account = try? await self.phoneRequest("auth", method: "GET", body: nil, pending: pending, anisetteData: anisetteData)
        let listed = (account?.json["trustedPhoneNumbers"] as? [[String: Any]])?.compactMap { Self.integer($0["id"]) } ?? []
        var phoneID = listed.contains(1) ? 1 : listed.first ?? 1
        for attempt in 0..<2 {
            let (status, json) = try await self.phoneRequest("auth/verify/phone", method: "PUT", body: [
                "phoneNumber": ["id": phoneID],
                "mode": "sms"
            ], pending: pending, anisetteData: anisetteData)
            let sent: Bool
            if (200..<300).contains(status) {
                sent = true
            } else if let error = Self.serviceError(json) {
                // Too many codes were asked for; the last one is still good.
                guard [-22979, -22981].contains(error.code) else { throw GGSigningAppleAuthError.textMessageRefused }
                sent = true
            } else if status == 412, let current = Self.integer((json["trustedPhoneNumber"] as? [String: Any])?["id"]) {
                // A code is on its way already, perhaps to another number.
                sent = current == phoneID || attempt > 0
                phoneID = current
            } else if status == 403 || status == 412 {
                throw GGSigningAppleAuthError.textMessageRefused
            } else {
                throw GGSigningAppleAuthError.unavailable(status: status)
            }
            if sent { break }
        }
        return Pending(dsid: pending.dsid, idmsToken: pending.idmsToken, method: .sms, phoneID: phoneID)
    }

    /// The pages about phone numbers speak JSON, also in their refusals.
    private func phoneRequest(_ path: String, method: String, body: [String: Any]?, pending: Pending,
                              anisetteData: GGSigningAnisetteData) async throws -> (status: Int, json: [String: Any]) {
        var request = self.twoFactorRequest(path, pending: pending, anisetteData: anisetteData)
        request.httpMethod = method
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if let body {
            guard let data = try? JSONSerialization.data(withJSONObject: body) else { throw GGSigningAppleAuthError.handshake }
            request.httpBody = data
        }
        do {
            let (data, response) = try await self.session.data(for: request)
            guard let http = response as? HTTPURLResponse else { throw GGSigningAppleAuthError.network }
            return (http.statusCode, (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:])
        } catch let error as URLError where error.code == .cancelled {
            throw GGSigningError.cancelled
        } catch {
            throw GGSigningAppleAuthError.network
        }
    }

    private static func serviceError(_ json: [String: Any]) -> (code: Int, message: String)? {
        guard let first = (json["serviceErrors"] as? [[String: Any]])?.first else { return nil }
        return (self.integer(first["code"]) ?? 0, self.sanitize(first["message"] as? String ?? ""))
    }

    private static func integer(_ value: Any?) -> Int? {
        if let number = value as? NSNumber { return number.intValue }
        return (value as? String).flatMap { Int($0) }
    }

    private func twoFactorRequest(_ path: String, pending: Pending, anisetteData: GGSigningAnisetteData) -> URLRequest {
        var request = URLRequest(url: self.appleURL.appendingPathComponent(path))
        request.httpMethod = "POST"
        request.timeoutInterval = 30
        let identity = Data("\(pending.dsid):\(pending.idmsToken)".utf8).base64EncodedString()
        request.setValue("application/x-buddyml", forHTTPHeaderField: "Accept")
        request.setValue("en-us", forHTTPHeaderField: "Accept-Language")
        request.setValue("application/x-plist", forHTTPHeaderField: "Content-Type")
        request.setValue("Xcode", forHTTPHeaderField: "User-Agent")
        request.setValue(Self.appTokenApp, forHTTPHeaderField: "X-Apple-App-Info")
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

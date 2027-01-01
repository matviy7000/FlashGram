import CryptoKit
import Foundation
import Security

enum GGSigningAnisetteError: Error, Equatable {
    case invalidServerURL, serverUnreachable, busy
    case invalidClientInfo, invalidProvisioningResponse, invalidHeaders
    case provisioningRejected(String), headerRejected(String)
    case headerExpired, storage
    /// Apple itself, not the Anisette server, did not take part in making a new identity.
    case appleUnreachable, appleRefused(code: Int)
}

/// The computer Apple is told the sign-in comes from.
///
/// Apple's own rules for it, each of which ends a sign-in before the password is looked at:
/// - since 2026-11-20 a system spelled `macOS` is answered with HTTP 503, whatever the server; Apple's own frameworks
///   say `Mac OS X` on every version;
/// - a Mac older than 10.13, which most Anisette servers name, is refused for some accounts (`-23782`);
/// - since 2026-12-20 a new identity made without a serial number is mostly refused (`-29004`);
/// - since 2026-12-25 a sign-in that does not say which application it comes from ends in `-20970`;
/// - since 2027-01-01 so does one with the serial number every sideloader sent (`C02000000000`). `-20970` is also the
///   answer for an address without an account, so the two look the same;
/// - an identity made as one Mac cannot sign in as another (`-22410`).
enum GGSigningAppleClient {
    static let info = "<MacBookPro18,3> <Mac OS X;26.6;25F84> <com.apple.AuthKit/1 (com.apple.akd/1.0)>"
    static let userAgent = "AuthKit/1 (Macintosh; OS X 26.6) (com.apple.akd/1.0)"
    static let applicationName = "SigningManager"
    static let applicationIdentifier = "app.signing-manager"

    /// What to report through a server that calls itself `advertised`. Only a Windows server needs its own name:
    /// its identities belong to that system.
    static func info(advertised: String) -> String {
        return advertised.contains("<Windows;") ? advertised : self.info
    }

    /// Every identity is a device of its own and gets a number of its own. One number for everybody is what Apple
    /// turned away. The fourth character of a real Mac's is always a letter, so this is nobody's.
    static func makeSerialNumber() -> String {
        return "C020" + (0..<8).map { _ in String(Int.random(in: 0...9)) }.joined()
    }

    static func isRetired(serialNumber: String) -> Bool {
        return serialNumber == "C02000000000"
    }
}

/// Where the device-attestation headers come from. The Apple password never
/// reaches this server: it only provisions an ADI identity and signs Apple's
/// one-off headers. The address is configuration, not a constant, so a private
/// Mac or VPS can replace the public SideStore server without a rebuild.
struct GGSigningAnisetteConfiguration: Equatable, Sendable {
    /// Every server here runs Apple's macOS ADI library: since 2026-10-21 Apple refuses sign-in tokens made with the
    /// Android one (`-80046`). They all take each other's identities, so moving between them changes nothing for Apple.
    static let defaultServer = URL(string: "https://ani.iloader.app")!
    static let knownServers: [(name: String, url: URL)] = [
        ("iLoader", defaultServer),
        ("SideStore", URL(string: "https://new.ani.sidestore.io")!),
        ("StikStore", URL(string: "https://ani3.stikstore.app")!),
        ("StikStore 2", URL(string: "https://ani2.stikstore.app")!),
        ("SideStore (.app)", URL(string: "https://ani.sidestore.app")!),
        ("SideStore (.io)", URL(string: "https://ani.sidestore.io")!),
        ("SideStore (.zip)", URL(string: "https://ani.sidestore.zip")!)
    ]
    /// Servers offered earlier. Two no longer answer, and the third one names a system Apple turns away and takes no
    /// identity of the others. FlashGram used to move to it by itself, so it is in the settings of some phones.
    private static let closedServers: Set<String> = ["ani.846969.xyz", "anisette.lillq.me", "mac-ani.jkcoxson.com"]

    static func isKnown(_ url: URL) -> Bool {
        guard let host = url.host?.lowercased() else { return false }
        return self.knownServers.contains { $0.url.host == host }
    }

    static func isClosed(_ url: URL) -> Bool {
        return url.host.map { self.closedServers.contains($0.lowercased()) } ?? false
    }

    /// Whether an identity made through one server works with the other.
    static func shareIdentity(_ first: URL, _ second: URL) -> Bool {
        return first == second || (self.isKnown(first) && self.isKnown(second))
    }

    var baseURL: URL
    /// Replaces `GGSigningAppleClient.info`.
    var clientInfo: String?
    var userAgent: String?
    var requestTimeout: TimeInterval

    init(baseURL: URL = GGSigningAnisetteConfiguration.defaultServer,
         clientInfo: String? = nil,
         userAgent: String? = nil,
         requestTimeout: TimeInterval = 15) {
        self.baseURL = baseURL
        self.clientInfo = clientInfo
        self.userAgent = userAgent
        self.requestTimeout = requestTimeout
    }
}

/// The provisioned anisette identity. `adiPb` is an opaque, reusable device
/// blob; storing it avoids a new machine provisioning on every launch.
struct GGSigningAnisetteSession: Codable, Equatable, Sendable {
    let identifier: String
    let adiPb: String
    var serverURL: String? = nil
    /// The Mac the identity was made as, and its serial number. Identities from before they mattered have neither.
    var clientInfo: String? = nil
    var serialNumber: String? = nil
}

/// The server that answered last, so that a broken first choice is not waited for before every request.
enum GGSigningAnisetteMemory {
    private static let lifetime: TimeInterval = 30 * 60
    private static let lock = NSLock()
    nonisolated(unsafe) private static var value: (url: URL, date: Date)?

    static func remember(_ url: URL?, now: Date = Date()) {
        self.lock.lock()
        defer { self.lock.unlock() }
        self.value = url.map { ($0, now) }
    }

    static func current(now: Date = Date()) -> URL? {
        self.lock.lock()
        defer { self.lock.unlock() }
        guard let value = self.value, abs(now.timeIntervalSince(value.date)) < self.lifetime else { return nil }
        return value.url
    }
}

/// One set of headers, valid for a single Grand Slam or portal request.
struct GGSigningAnisetteData: Equatable, Sendable {
    let machineID: String
    let oneTimePassword: String
    let routingInfo: String
    let localUserID: String
    let deviceUniqueIdentifier: String
    let serialNumber: String
    let clientInfo: String
    let userAgent: String
    let identifier: String
    let adiPb: String

    /// Only the language and the region: the phone's own identifier can carry a calendar and other settings after them.
    static var currentLocale: String {
        let locale = Locale.current
        guard let language = locale.languageCode, let region = locale.regionCode else { return "en_US" }
        return language + "_" + region
    }
    static var currentTimeZone: String { return TimeZone.current.abbreviation() ?? "GMT" }

    static func timestamp(_ date: Date = Date()) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = "yyyy-MM-dd'T'HH:mm:ss'Z'"
        return formatter.string(from: date)
    }

    /// The raw header set Apple's `cpd` and the portal expect.
    var headerFields: [String: String] {
        return [
            "X-Apple-I-MD": self.oneTimePassword,
            "X-Apple-I-MD-M": self.machineID,
            "X-Apple-I-MD-RINFO": self.routingInfo,
            "X-Apple-I-MD-LU": self.localUserID,
            "X-Mme-Device-Id": self.deviceUniqueIdentifier,
            "X-MMe-Client-Info": self.clientInfo,
            "X-Apple-I-SRL-NO": self.serialNumber,
            "X-Apple-I-Client-Time": Self.timestamp(),
            "X-Apple-Locale": Self.currentLocale,
            "X-Apple-I-TimeZone": Self.currentTimeZone
        ]
    }
}

/// Talks to a SideStore-style anisette v3 server: provisions an ADI identity
/// over the `provisioning_session` WebSocket, and asks for fresh one-time
/// headers before each Apple request. Actor-isolated because the identity file
/// and the WebSocket state are single-use; one operation at a time.
///
/// A known server that fails is replaced by the next one. The choice in the
/// settings stays as it is: the servers share the identity.
actor GGSigningAnisette {
    private typealias ClientInfo = (clientInfo: String, userAgent: String)

    private let configuration: GGSigningAnisetteConfiguration
    private let storage: GGSigningAccountStorage
    private let session: URLSession
    private let appleURL: URL
    private var clientInfo: [URL: ClientInfo] = [:]
    /// How many identities with a serial number Apple has refused. It can stop taking them, and then the next are made
    /// without one.
    private var refusedIdentities = 0
    private var busy = false

    /// `protocols` and `appleURL` put a server of a test in place of the real ones.
    init(configuration: GGSigningAnisetteConfiguration = GGSigningAnisetteConfiguration(),
         storage: GGSigningAccountStorage, protocols: [AnyClass] = [],
         appleURL: URL = URL(string: "https://gsa.apple.com")!) {
        self.configuration = configuration
        self.storage = storage
        self.appleURL = appleURL
        let sessionConfiguration = URLSessionConfiguration.ephemeral
        sessionConfiguration.requestCachePolicy = .reloadIgnoringLocalCacheData
        sessionConfiguration.urlCache = nil
        sessionConfiguration.httpCookieStorage = nil
        sessionConfiguration.httpCookieAcceptPolicy = .never
        sessionConfiguration.httpShouldSetCookies = false
        sessionConfiguration.urlCredentialStorage = nil
        sessionConfiguration.waitsForConnectivity = false
        sessionConfiguration.timeoutIntervalForRequest = max(5, configuration.requestTimeout)
        sessionConfiguration.timeoutIntervalForResource = 60
        if !protocols.isEmpty { sessionConfiguration.protocolClasses = protocols }
        self.session = URLSession(configuration: sessionConfiguration)
    }

    /// Fresh headers for one Apple request. Provisions an identity the first
    /// time, and again once the server no longer accepts the stored one
    /// (`-45061`). A sign-in with the password also needs an identity made as the
    /// Mac it reports; a saved session goes on with the one it was issued to.
    func headers(forSignIn: Bool = false, cancellation: GGSigningCancellation) async throws -> GGSigningAnisetteData {
        guard !self.busy else { throw GGSigningAnisetteError.busy }
        self.busy = true
        defer { self.busy = false }

        let servers = self.servers()
        var lastError: Error = GGSigningAnisetteError.serverUnreachable
        for round in 0..<2 {
            if round > 0 {
                if case .headerExpired? = lastError as? GGSigningAnisetteError {
                    // None of the servers knows the stored identity any more.
                    try self.removeSession()
                } else {
                    try await Task.sleep(nanoseconds: 1_000_000_000)
                }
            }
            var expired = false
            attempts: for server in servers {
                try cancellation.check()
                do {
                    let headers = try await self.headers(from: server, forSignIn: forSignIn, cancellation: cancellation)
                    GGSigningAnisetteMemory.remember(server)
                    return headers
                } catch let error as GGSigningAnisetteError {
                    try cancellation.check()
                    try Task.checkCancellation()
                    lastError = expired ? GGSigningAnisetteError.headerExpired : error
                    switch error {
                    case .headerExpired:
                        expired = true
                        lastError = error
                    case .busy, .storage, .invalidServerURL, .appleRefused: throw error
                    // Another server would only ask the same Apple.
                    case .appleUnreachable: break attempts
                    default: continue
                    }
                }
            }
        }
        throw lastError
    }

    /// Apple will not take the stored identity at any later attempt either: the next headers come from a new one.
    func refuseIdentity() throws {
        if (try? self.loadSession())?.serialNumber != nil { self.refusedIdentities += 1 }
        try self.removeSession()
    }

    /// The chosen server first, unless another one has just proved to work in its place.
    private func servers() -> [URL] {
        let chosen = self.configuration.baseURL
        guard GGSigningAnisetteConfiguration.isKnown(chosen) else { return [chosen] }
        var result = [chosen] + GGSigningAnisetteConfiguration.knownServers.map(\.url).filter { $0 != chosen }
        if let working = GGSigningAnisetteMemory.current(), let index = result.firstIndex(of: working) {
            result.insert(result.remove(at: index), at: 0)
        }
        return result
    }

    private func headers(from server: URL, forSignIn: Bool,
                         cancellation: GGSigningCancellation) async throws -> GGSigningAnisetteData {
        let info = try await self.reportedClient(server: server, cancellation: cancellation)
        if let stored = try self.loadSession(), self.fits(stored, server: server),
           !forSignIn || Self.canSignIn(stored, as: info) {
            let fields = try await self.requestHeaders(server: server, session: stored, cancellation: cancellation)
            return try Self.makeData(session: stored, fields: fields, info: info)
        }
        let fresh = try await self.provision(server: server, info: info, cancellation: cancellation)
        let fields = try await self.requestHeaders(server: server, session: fresh, cancellation: cancellation)
        return try Self.makeData(session: fresh, fields: fields, info: info)
    }

    /// A saved session goes on with whatever identity it was issued to.
    private static func canSignIn(_ session: GGSigningAnisetteSession, as info: ClientInfo) -> Bool {
        return session.clientInfo == info.clientInfo
            && !(session.serialNumber.map(GGSigningAppleClient.isRetired(serialNumber:)) ?? false)
    }

    private func fits(_ session: GGSigningAnisetteSession, server: URL) -> Bool {
        guard let made = session.serverURL.flatMap(URL.init(string:)) else { return true }
        return GGSigningAnisetteConfiguration.isClosed(made) ? false : GGSigningAnisetteConfiguration.shareIdentity(made, server)
    }

    private func removeSession() throws {
        do {
            try self.storage.remove(.anisette)
        } catch {
            throw GGSigningAnisetteError.storage
        }
    }

    /// Checks the public metadata endpoint without provisioning a device or
    /// sending the stored identity, Apple account or password.
    func checkServer(cancellation: GGSigningCancellation) async throws {
        _ = try await self.loadClientInfo(server: self.configuration.baseURL, cancellation: cancellation)
    }

    // MARK: - Client info

    /// The known servers run on a Mac, so nothing needs to be asked before using them.
    private func reportedClient(server: URL, cancellation: GGSigningCancellation) async throws -> ClientInfo {
        if GGSigningAnisetteConfiguration.isKnown(server) {
            return (self.configuration.clientInfo ?? GGSigningAppleClient.info,
                    self.configuration.userAgent ?? GGSigningAppleClient.userAgent)
        }
        if let info = self.clientInfo[server] { return info }
        let advertised = try await self.loadClientInfo(server: server, cancellation: cancellation)
        let reported = GGSigningAppleClient.info(advertised: advertised.clientInfo)
        let info = (self.configuration.clientInfo ?? reported,
                    self.configuration.userAgent ?? (reported == GGSigningAppleClient.info ? GGSigningAppleClient.userAgent : advertised.userAgent))
        self.clientInfo[server] = info
        return info
    }

    private func loadClientInfo(server: URL, cancellation: GGSigningCancellation) async throws -> ClientInfo {
        try cancellation.check()
        var request = URLRequest(url: server.appendingPathComponent("v3/client_info"))
        request.httpMethod = "GET"
        request.timeoutInterval = self.configuration.requestTimeout
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let data: Data
        do {
            let (received, response) = try await self.session.data(for: request)
            guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw GGSigningAnisetteError.serverUnreachable }
            data = received
        } catch let error as GGSigningAnisetteError {
            throw error
        } catch {
            throw GGSigningAnisetteError.serverUnreachable
        }
        try cancellation.check()
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let clientInfo = json["client_info"] as? String, !clientInfo.isEmpty,
              let userAgent = json["user_agent"] as? String, !userAgent.isEmpty else {
            throw GGSigningAnisetteError.invalidClientInfo
        }
        return (clientInfo, userAgent)
    }

    // MARK: - Provisioning

    private func provision(server: URL, info: ClientInfo,
                           cancellation: GGSigningCancellation) async throws -> GGSigningAnisetteSession {
        let serialNumber = self.refusedIdentities < 3 ? GGSigningAppleClient.makeSerialNumber() : nil
        do {
            return try await self.provision(server: server, info: info, serialNumber: serialNumber, cancellation: cancellation)
        } catch GGSigningAnisetteError.appleRefused where serialNumber != nil {
            self.refusedIdentities += 1
            return try await self.provision(server: server, info: info, serialNumber: nil, cancellation: cancellation)
        }
    }

    private func provision(server: URL, info: ClientInfo, serialNumber: String?,
                           cancellation: GGSigningCancellation) async throws -> GGSigningAnisetteSession {
        let identifierData = Self.randomIdentifier()
        let identifier = identifierData.base64EncodedString()
        let device = (info: info, identifier: identifierData, serialNumber: serialNumber)
        let urls = try await self.lookupProvisioningURLs(device)
        try cancellation.check()

        guard var components = URLComponents(
            url: server.appendingPathComponent("v3/provisioning_session"),
            resolvingAgainstBaseURL: false
        ) else { throw GGSigningAnisetteError.invalidServerURL }
        switch components.scheme?.lowercased() {
        case "https": components.scheme = "wss"
        case "http": components.scheme = "ws"
        default: throw GGSigningAnisetteError.invalidServerURL
        }
        guard let socketURL = components.url else { throw GGSigningAnisetteError.invalidServerURL }

        let task = self.session.webSocketTask(with: socketURL)
        task.resume()
        defer { task.cancel(with: .normalClosure, reason: nil) }
        // A server that took the connection and fell silent would be waited for without an end.
        let watchdog = Task { [timeout = self.configuration.requestTimeout] in
            try await Task.sleep(nanoseconds: UInt64(max(5, timeout) * 2 * 1_000_000_000))
            task.cancel()
        }
        defer { watchdog.cancel() }

        while true {
            let message: URLSessionWebSocketTask.Message
            do {
                message = try await task.receive()
            } catch {
                throw GGSigningAnisetteError.serverUnreachable
            }
            let text: String
            switch message {
            case .string(let value):
                text = value
            case .data(let value):
                guard let value = String(data: value, encoding: .utf8) else {
                    throw GGSigningAnisetteError.invalidProvisioningResponse
                }
                text = value
            @unknown default:
                throw GGSigningAnisetteError.invalidProvisioningResponse
            }
            guard let json = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any],
                  let result = json["result"] as? String else {
                throw GGSigningAnisetteError.invalidProvisioningResponse
            }
            switch result {
            case "GiveIdentifier":
                try await Self.send(task, ["identifier": identifier])
            case "GiveStartProvisioningData":
                try cancellation.check()
                let spim = try await self.startProvisioning(url: urls.start, device: device)
                try await Self.send(task, ["spim": spim])
            case "GiveEndProvisioningData":
                try cancellation.check()
                guard let cpim = json["cpim"] as? String else {
                    throw GGSigningAnisetteError.invalidProvisioningResponse
                }
                let end = try await self.finishProvisioning(url: urls.end, cpim: cpim, device: device)
                try await Self.send(task, ["ptm": end.ptm, "tk": end.tk])
            case "ProvisioningSuccess":
                guard let adiPb = json["adi_pb"] as? String, !adiPb.isEmpty else {
                    throw GGSigningAnisetteError.invalidProvisioningResponse
                }
                let session = GGSigningAnisetteSession(identifier: identifier, adiPb: adiPb, serverURL: server.absoluteString,
                                                       clientInfo: info.clientInfo, serialNumber: serialNumber)
                do {
                    try self.storage.write(JSONEncoder().encode(session), to: .anisette)
                } catch {
                    throw GGSigningAnisetteError.storage
                }
                return session
            default:
                let reason = (json["message"] as? String) ?? result
                if result.contains("Error") || result.contains("Invalid") || result == "Timeout"
                    || result == "TextOnly" || result == "ClosingPerRequest" {
                    throw GGSigningAnisetteError.provisioningRejected(Self.sanitize(reason))
                }
            }
        }
    }

    private typealias Device = (info: ClientInfo, identifier: Data, serialNumber: String?)

    private func lookupProvisioningURLs(_ device: Device) async throws -> (start: URL, end: URL) {
        var request = URLRequest(url: self.appleURL.appendingPathComponent("grandslam/GsService2/lookup"))
        request.httpMethod = "GET"
        request.timeoutInterval = self.configuration.requestTimeout
        Self.applyProvisioningHeaders(&request, device: device)
        let data = try await self.midServiceData(for: request)
        guard let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let urls = plist["urls"] as? [String: Any],
              let startString = urls["midStartProvisioning"] as? String,
              let start = URL(string: startString),
              let endString = urls["midFinishProvisioning"] as? String,
              let end = URL(string: endString) else {
            throw GGSigningAnisetteError.appleUnreachable
        }
        return (start, end)
    }

    private func startProvisioning(url: URL, device: Device) async throws -> String {
        let response = try await self.midServiceRequest(url: url, body: [:], device: device)
        guard let spim = response["spim"] as? String else { throw GGSigningAnisetteError.appleUnreachable }
        return spim
    }

    private func finishProvisioning(url: URL, cpim: String, device: Device) async throws -> (ptm: String, tk: String) {
        let response = try await self.midServiceRequest(url: url, body: ["cpim": cpim], device: device)
        guard let ptm = response["ptm"] as? String, let tk = response["tk"] as? String else {
            throw GGSigningAnisetteError.appleUnreachable
        }
        return (ptm, tk)
    }

    private func midServiceRequest(url: URL, body: [String: Any], device: Device) async throws -> [String: Any] {
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = self.configuration.requestTimeout
        Self.applyProvisioningHeaders(&request, device: device)
        do {
            request.httpBody = try PropertyListSerialization.data(fromPropertyList: ["Header": [String: Any](), "Request": body],
                                                                  format: .xml, options: 0)
        } catch {
            throw GGSigningAnisetteError.invalidProvisioningResponse
        }
        let data = try await self.midServiceData(for: request)
        guard let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let response = plist["Response"] as? [String: Any] else {
            throw GGSigningAnisetteError.appleUnreachable
        }
        if let code = (response["Status"] as? [String: Any])?["ec"] as? Int, code != 0 {
            throw GGSigningAnisetteError.appleRefused(code: code)
        }
        return response
    }

    private func midServiceData(for request: URLRequest) async throws -> Data {
        do {
            let (data, response) = try await self.session.data(for: request)
            guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw GGSigningAnisetteError.appleUnreachable }
            return data
        } catch {
            throw GGSigningAnisetteError.appleUnreachable
        }
    }

    // MARK: - Headers

    private func requestHeaders(server: URL, session: GGSigningAnisetteSession,
                                cancellation: GGSigningCancellation) async throws -> [String: String] {
        try cancellation.check()
        var request = URLRequest(url: server.appendingPathComponent("v3/get_headers"))
        request.httpMethod = "POST"
        request.timeoutInterval = self.configuration.requestTimeout
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        do {
            request.httpBody = try JSONSerialization.data(withJSONObject: [
                "identifier": session.identifier,
                "adi_pb": session.adiPb
            ])
        } catch {
            throw GGSigningAnisetteError.invalidHeaders
        }
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await self.session.data(for: request)
        } catch {
            throw GGSigningAnisetteError.serverUnreachable
        }
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw GGSigningAnisetteError.invalidHeaders
        }
        if let result = json["result"] as? String, result == "GetHeadersError" {
            let message = (json["message"] as? String) ?? ""
            // The second one is how these servers answer an identity made on another system.
            if message.contains("-45061") || message.contains("adi_pb too large") {
                throw GGSigningAnisetteError.headerExpired
            }
            throw GGSigningAnisetteError.headerRejected(Self.sanitize(message))
        }
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            throw GGSigningAnisetteError.serverUnreachable
        }
        var fields: [String: String] = [:]
        for (key, value) in json {
            if let value = value as? String { fields[key] = value }
        }
        return fields
    }

    // MARK: - Helpers

    private func loadSession() throws -> GGSigningAnisetteSession? {
        let data: Data?
        do {
            data = try self.storage.read(.anisette)
        } catch {
            throw GGSigningAnisetteError.storage
        }
        guard let data else { return nil }
        guard let session = try? JSONDecoder().decode(GGSigningAnisetteSession.self, from: data),
              let identifierBytes = Data(base64Encoded: session.identifier), identifierBytes.count == 16,
              !session.adiPb.isEmpty else {
            return nil
        }
        return session
    }

    private static func makeData(session: GGSigningAnisetteSession, fields: [String: String],
                                 info: ClientInfo) throws -> GGSigningAnisetteData {
        guard let identifierBytes = Data(base64Encoded: session.identifier), identifierBytes.count == 16,
              let machineID = fields["X-Apple-I-MD-M"], !machineID.isEmpty,
              let oneTimePassword = fields["X-Apple-I-MD"], !oneTimePassword.isEmpty,
              let routingInfo = fields["X-Apple-I-MD-RINFO"], !routingInfo.isEmpty,
              let localUserID = Self.localUserID(identifierBytes),
              let deviceUniqueIdentifier = Self.deviceIdentifier(identifierBytes) else {
            throw GGSigningAnisetteError.invalidHeaders
        }
        return GGSigningAnisetteData(
            machineID: machineID,
            oneTimePassword: oneTimePassword,
            routingInfo: routingInfo,
            localUserID: localUserID,
            deviceUniqueIdentifier: deviceUniqueIdentifier,
            serialNumber: session.serialNumber ?? "0",
            clientInfo: info.clientInfo,
            userAgent: info.userAgent,
            identifier: session.identifier,
            adiPb: session.adiPb
        )
    }

    private static func applyProvisioningHeaders(_ request: inout URLRequest, device: Device) {
        request.setValue("text/x-xml-plist", forHTTPHeaderField: "Content-Type")
        request.setValue("*/*", forHTTPHeaderField: "Accept")
        request.setValue(device.info.clientInfo, forHTTPHeaderField: "X-MMe-Client-Info")
        request.setValue(device.info.userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue(GGSigningAnisetteData.timestamp(), forHTTPHeaderField: "X-Apple-I-Client-Time")
        request.setValue(GGSigningAnisetteData.currentLocale, forHTTPHeaderField: "X-Apple-Locale")
        request.setValue(GGSigningAnisetteData.currentTimeZone, forHTTPHeaderField: "X-Apple-I-TimeZone")
        if let serialNumber = device.serialNumber {
            request.setValue(serialNumber, forHTTPHeaderField: "X-Apple-I-SRL-NO")
        }
        if let localUserID = Self.localUserID(device.identifier) {
            request.setValue(localUserID, forHTTPHeaderField: "X-Apple-I-MD-LU")
        }
        if let deviceIdentifier = Self.deviceIdentifier(device.identifier) {
            request.setValue(deviceIdentifier, forHTTPHeaderField: "X-Mme-Device-Id")
        }
    }

    private static func send(_ task: URLSessionWebSocketTask, _ json: [String: String]) async throws {
        do {
            let data = try JSONSerialization.data(withJSONObject: json)
            guard let text = String(data: data, encoding: .utf8) else {
                throw GGSigningAnisetteError.invalidProvisioningResponse
            }
            try await task.send(.string(text))
        } catch let error as GGSigningAnisetteError {
            throw error
        } catch {
            throw GGSigningAnisetteError.serverUnreachable
        }
    }

    private static func randomIdentifier() -> Data {
        var bytes = [UInt8](repeating: 0, count: 16)
        if SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) != errSecSuccess {
            bytes = (0..<16).map { _ in UInt8.random(in: .min ... .max) }
        }
        return Data(bytes)
    }

    private static func localUserID(_ identifier: Data) -> String? {
        guard identifier.count == 16 else { return nil }
        return Data(SHA256.hash(data: identifier)).map { String(format: "%02X", $0) }.joined()
    }

    private static func deviceIdentifier(_ identifier: Data) -> String? {
        guard identifier.count == 16 else { return nil }
        let bytes = [UInt8](identifier)
        let uuid = UUID(uuid: (bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5], bytes[6], bytes[7],
                               bytes[8], bytes[9], bytes[10], bytes[11], bytes[12], bytes[13], bytes[14], bytes[15]))
        return uuid.uuidString
    }

    private static func sanitize(_ message: String) -> String {
        let trimmed = message.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespaces)
        return String(trimmed.prefix(180))
    }
}

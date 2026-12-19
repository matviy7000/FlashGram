import CryptoKit
import Foundation
import Security

enum GGSigningAnisetteError: Error, Equatable {
    case invalidServerURL, serverUnreachable, busy
    case invalidClientInfo, invalidProvisioningResponse, invalidHeaders
    case provisioningRejected(String), headerRejected(String)
    case headerExpired, storage
}

/// Where the device-attestation headers come from. The Apple password never
/// reaches this server: it only provisions an ADI identity and signs Apple's
/// one-off headers. The address is configuration, not a constant, so a private
/// Mac or VPS can replace the public SideStore server without a rebuild.
struct GGSigningAnisetteConfiguration: Equatable, Sendable {
    /// The SideStore server on Apple's macOS ADI library. Since 2026-10-21 Apple
    /// refuses sign-in tokens produced with the older Android ADI library
    /// (error `-80046`), so the macOS one is the working default.
    static let defaultServer = URL(string: "https://new.ani.sidestore.io")!
    static let knownServers: [(name: String, url: URL)] = [
        ("SideStore (macOS ADI)", URL(string: "https://new.ani.sidestore.io")!),
        ("SideStore", URL(string: "https://ani.sidestore.io")!),
        ("SideStore (.app)", URL(string: "https://ani.sidestore.app")!),
        ("SideStore (.zip)", URL(string: "https://ani.sidestore.zip")!),
        ("SideStore (.xyz)", URL(string: "https://ani.846969.xyz")!),
        ("jkcoxson (macOS ADI)", URL(string: "https://mac-ani.jkcoxson.com")!),
        ("lillq", URL(string: "https://anisette.lillq.me")!)
    ]

    var baseURL: URL
    /// Overrides the server's `client_info`. Some servers still advertise the
    /// old `macOS;` product string, which Apple rejects; this lets a working
    /// value be supplied without changing the server.
    var clientInfo: String?
    var userAgent: String?
    var requestTimeout: TimeInterval

    init(baseURL: URL = GGSigningAnisetteConfiguration.defaultServer,
         clientInfo: String? = nil,
         userAgent: String? = nil,
         requestTimeout: TimeInterval = 30) {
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

    static var currentLocale: String { return Locale.current.identifier }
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

/// Talks to a SideStore-style anisette v3 server: reads `client_info`, provisions
/// an ADI identity over the `provisioning_session` WebSocket, and asks for fresh
/// one-time headers before each Apple request. Actor-isolated because the
/// identity file and the WebSocket state are single-use; one operation at a time.
actor GGSigningAnisette {
    private var configuration: GGSigningAnisetteConfiguration
    private let storage: GGSigningAccountStorage
    private let session: URLSession
    private let allowsServerFallback: Bool
    private var clientInfo: String?
    private var userAgent: String?
    private var busy = false

    init(configuration: GGSigningAnisetteConfiguration = GGSigningAnisetteConfiguration(),
         storage: GGSigningAccountStorage, allowsServerFallback: Bool = false) {
        self.configuration = configuration
        self.storage = storage
        self.allowsServerFallback = allowsServerFallback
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
        self.session = URLSession(configuration: sessionConfiguration)
    }

    /// Fresh headers for one Apple request. Provisions an identity the first
    /// time, and re-provisions once if the server no longer accepts the stored
    /// one (`-45061`).
    func headers(cancellation: GGSigningCancellation) async throws -> GGSigningAnisetteData {
        guard !self.busy else { throw GGSigningAnisetteError.busy }
        self.busy = true
        defer { self.busy = false }

        let originalURL = self.configuration.baseURL
        var succeeded = false
        defer {
            if !succeeded && self.configuration.baseURL != originalURL {
                self.configuration.baseURL = originalURL
                self.clientInfo = nil
                self.userAgent = nil
            }
        }
        var servers = [originalURL]
        if self.allowsServerFallback, self.configuration.clientInfo == nil,
           GGSigningAnisetteConfiguration.knownServers.contains(where: { $0.url == originalURL }) {
            let alternatives = GGSigningAnisetteConfiguration.knownServers.filter { $0.name.contains("macOS ADI") }
            servers.append(contentsOf: alternatives.map(\.url).filter { $0 != originalURL })
        }
        var lastError: Error = GGSigningAnisetteError.serverUnreachable
        for server in servers {
            let changedServer = self.configuration.baseURL != server
            if changedServer {
                self.configuration.baseURL = server
                self.clientInfo = nil
                self.userAgent = nil
            }
            for attempt in 0..<2 {
                try cancellation.check()
                do {
                    let headers = try await self.headersOnce(cancellation: cancellation, requireMatchingServer: changedServer)
                    if server != originalURL {
                        var preferences = self.storage.loadPreferences()
                        if preferences.anisetteConfiguration.baseURL == originalURL {
                            preferences.serverURLString = server.absoluteString
                            try? self.storage.savePreferences(preferences)
                        }
                    }
                    succeeded = true
                    return headers
                } catch let error as GGSigningAnisetteError {
                    try cancellation.check()
                    switch error {
                    case .serverUnreachable, .invalidClientInfo, .invalidHeaders, .invalidProvisioningResponse, .headerExpired:
                        lastError = error
                        if attempt == 0 { try await Task.sleep(nanoseconds: 1_000_000_000) }
                    default:
                        throw error
                    }
                }
            }
        }
        throw lastError
    }

    private func headersOnce(cancellation: GGSigningCancellation, requireMatchingServer: Bool) async throws -> GGSigningAnisetteData {
        try cancellation.check()
        let info = try await self.loadClientInfo(cancellation: cancellation)
        var stored = try self.loadSession(requireMatchingServer: requireMatchingServer)
        if stored == nil {
            stored = try await self.provision(info: info, cancellation: cancellation)
        }
        guard let current = stored else { throw GGSigningAnisetteError.invalidProvisioningResponse }

        do {
            let fields = try await self.requestHeaders(session: current, cancellation: cancellation)
            return try Self.makeData(session: current, fields: fields, info: info)
        } catch GGSigningAnisetteError.headerExpired {
            try? self.storage.remove(.anisette)
            let fresh = try await self.provision(info: info, cancellation: cancellation)
            let fields = try await self.requestHeaders(session: fresh, cancellation: cancellation)
            return try Self.makeData(session: fresh, fields: fields, info: info)
        }
    }

    /// Forgets the cached client info and the stored identity. The next call
    /// provisions a new machine, which is what a server change requires.
    func reset() throws {
        self.clientInfo = nil
        self.userAgent = nil
        do {
            try self.storage.remove(.anisette)
        } catch {
            throw GGSigningAnisetteError.storage
        }
    }

    /// Checks the public metadata endpoint without provisioning a device or
    /// sending the stored identity, Apple account or password.
    func checkServer(cancellation: GGSigningCancellation) async throws {
        _ = try await self.loadClientInfo(cancellation: cancellation)
    }

    // MARK: - Client info

    private func loadClientInfo(cancellation: GGSigningCancellation) async throws -> (clientInfo: String, userAgent: String) {
        if let clientInfo = self.clientInfo, let userAgent = self.userAgent {
            return (clientInfo, userAgent)
        }
        try cancellation.check()
        let url = self.configuration.baseURL.appendingPathComponent("v3/client_info")
        var request = URLRequest(url: url)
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
              let serverClientInfo = json["client_info"] as? String, !serverClientInfo.isEmpty,
              let serverUserAgent = json["user_agent"] as? String, !serverUserAgent.isEmpty else {
            throw GGSigningAnisetteError.invalidClientInfo
        }
        let clientInfo = self.configuration.clientInfo ?? serverClientInfo
        let userAgent = self.configuration.userAgent ?? serverUserAgent
        self.clientInfo = clientInfo
        self.userAgent = userAgent
        return (clientInfo, userAgent)
    }

    // MARK: - Provisioning

    private func provision(info: (clientInfo: String, userAgent: String),
                           cancellation: GGSigningCancellation) async throws -> GGSigningAnisetteSession {
        let identifierData = Self.randomIdentifier()
        let identifier = identifierData.base64EncodedString()
        let urls = try await self.lookupProvisioningURLs(info: info, identifierData: identifierData)
        try cancellation.check()

        guard var components = URLComponents(
            url: self.configuration.baseURL.appendingPathComponent("v3/provisioning_session"),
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
                let spim = try await self.startProvisioning(url: urls.start, info: info, identifierData: identifierData)
                try await Self.send(task, ["spim": spim])
            case "GiveEndProvisioningData":
                try cancellation.check()
                guard let cpim = json["cpim"] as? String else {
                    throw GGSigningAnisetteError.invalidProvisioningResponse
                }
                let end = try await self.finishProvisioning(
                    url: urls.end, cpim: cpim, info: info, identifierData: identifierData
                )
                try await Self.send(task, ["ptm": end.ptm, "tk": end.tk])
            case "ProvisioningSuccess":
                guard let adiPb = json["adi_pb"] as? String, !adiPb.isEmpty else {
                    throw GGSigningAnisetteError.invalidProvisioningResponse
                }
                let session = GGSigningAnisetteSession(identifier: identifier, adiPb: adiPb, serverURL: self.configuration.baseURL.absoluteString)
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

    private func lookupProvisioningURLs(info: (clientInfo: String, userAgent: String),
                                       identifierData: Data) async throws -> (start: URL, end: URL) {
        guard let lookup = URL(string: "https://gsa.apple.com/grandslam/GsService2/lookup") else {
            throw GGSigningAnisetteError.invalidServerURL
        }
        var request = URLRequest(url: lookup)
        request.httpMethod = "GET"
        request.timeoutInterval = self.configuration.requestTimeout
        Self.applyProvisioningHeaders(&request, info: info, identifierData: identifierData)
        let data = try await self.midServiceData(for: request)
        guard let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let urls = plist["urls"] as? [String: Any],
              let startString = urls["midStartProvisioning"] as? String,
              let start = URL(string: startString),
              let endString = urls["midFinishProvisioning"] as? String,
              let end = URL(string: endString) else {
            throw GGSigningAnisetteError.invalidProvisioningResponse
        }
        return (start, end)
    }

    private func startProvisioning(url: URL, info: (clientInfo: String, userAgent: String),
                                   identifierData: Data) async throws -> String {
        let body: [String: Any] = ["Header": [String: Any](), "Request": [String: Any]()]
        let data = try await self.midServiceRequest(url: url, body: body, info: info, identifierData: identifierData)
        guard let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let response = plist["Response"] as? [String: Any],
              let spim = response["spim"] as? String else {
            throw GGSigningAnisetteError.invalidProvisioningResponse
        }
        return spim
    }

    private func finishProvisioning(url: URL, cpim: String, info: (clientInfo: String, userAgent: String),
                                    identifierData: Data) async throws -> (ptm: String, tk: String) {
        let body: [String: Any] = ["Header": [String: Any](), "Request": ["cpim": cpim]]
        let data = try await self.midServiceRequest(url: url, body: body, info: info, identifierData: identifierData)
        guard let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let response = plist["Response"] as? [String: Any],
              let ptm = response["ptm"] as? String,
              let tk = response["tk"] as? String else {
            throw GGSigningAnisetteError.invalidProvisioningResponse
        }
        return (ptm, tk)
    }

    private func midServiceRequest(url: URL, body: [String: Any], info: (clientInfo: String, userAgent: String),
                                   identifierData: Data) async throws -> Data {
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = self.configuration.requestTimeout
        Self.applyProvisioningHeaders(&request, info: info, identifierData: identifierData)
        do {
            request.httpBody = try PropertyListSerialization.data(fromPropertyList: body, format: .xml, options: 0)
        } catch {
            throw GGSigningAnisetteError.invalidProvisioningResponse
        }
        return try await self.midServiceData(for: request)
    }

    private func midServiceData(for request: URLRequest) async throws -> Data {
        do {
            let (data, response) = try await self.session.data(for: request)
            guard (response as? HTTPURLResponse)?.statusCode == 200 else {
                throw GGSigningAnisetteError.serverUnreachable
            }
            return data
        } catch let error as GGSigningAnisetteError {
            throw error
        } catch {
            throw GGSigningAnisetteError.serverUnreachable
        }
    }

    // MARK: - Headers

    private func requestHeaders(session: GGSigningAnisetteSession,
                                cancellation: GGSigningCancellation) async throws -> [String: String] {
        try cancellation.check()
        var request = URLRequest(url: self.configuration.baseURL.appendingPathComponent("v3/get_headers"))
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
            if message.contains("-45061") {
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

    private func loadSession(requireMatchingServer: Bool) throws -> GGSigningAnisetteSession? {
        let data: Data?
        do {
            data = try self.storage.read(.anisette)
        } catch {
            throw GGSigningAnisetteError.storage
        }
        guard let data else { return nil }
        guard let session = try? JSONDecoder().decode(GGSigningAnisetteSession.self, from: data),
              let identifierBytes = Data(base64Encoded: session.identifier), identifierBytes.count == 16,
              !session.adiPb.isEmpty,
              session.serverURL == self.configuration.baseURL.absoluteString || (!requireMatchingServer && session.serverURL == nil) else {
            return nil
        }
        return session
    }

    private static func makeData(session: GGSigningAnisetteSession, fields: [String: String],
                                 info: (clientInfo: String, userAgent: String)) throws -> GGSigningAnisetteData {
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
            serialNumber: "0",
            clientInfo: info.clientInfo,
            userAgent: info.userAgent,
            identifier: session.identifier,
            adiPb: session.adiPb
        )
    }

    private static func applyProvisioningHeaders(_ request: inout URLRequest,
                                                 info: (clientInfo: String, userAgent: String),
                                                 identifierData: Data) {
        request.setValue("text/x-xml-plist", forHTTPHeaderField: "Content-Type")
        request.setValue("*/*", forHTTPHeaderField: "Accept")
        request.setValue(info.clientInfo, forHTTPHeaderField: "X-MMe-Client-Info")
        request.setValue(info.userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue(GGSigningAnisetteData.timestamp(), forHTTPHeaderField: "X-Apple-I-Client-Time")
        request.setValue(GGSigningAnisetteData.currentLocale, forHTTPHeaderField: "X-Apple-Locale")
        request.setValue(GGSigningAnisetteData.currentTimeZone, forHTTPHeaderField: "X-Apple-I-TimeZone")
        if let localUserID = Self.localUserID(identifierData) {
            request.setValue(localUserID, forHTTPHeaderField: "X-Apple-I-MD-LU")
        }
        if let deviceIdentifier = Self.deviceIdentifier(identifierData) {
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

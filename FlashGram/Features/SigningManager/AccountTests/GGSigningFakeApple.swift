import CommonCrypto
import CryptoKit
import Foundation
import Network

/// Apple's sign-in service and an Anisette server in one, on this Mac. It refuses what the real Apple refuses since the
/// end of 2026: a system spelled `macOS`, a new device without a serial number, a sign-in that names no application and
/// a device that signs in as another Mac than it was made as.
final class GGSigningFakeApple: @unchecked Sendable {
    struct Request {
        let method: String
        let path: String
        let headers: [String: String]
        let body: Data

        func header(_ name: String) -> String? { return self.headers[name.lowercased()] }
    }

    private struct Device {
        let clientInfo: String
        let serialNumber: String?
        var trusted = false
    }

    private struct Exchange {
        let secret: GGSigningBigUInt
        let publicKey: Data
        let clientKey: Data
        let device: String
    }

    static let username = "tester@example.invalid"
    static let password = "a password of the test"
    static let code = "123456"
    private static let dsid = "000000-00-test"
    private static let salt = Data("0123456789abcdef".utf8)
    private static let iterations = 1_000
    private static let sessionKey = Data(repeating: 7, count: 32)
    private static let modulus = GGSigningBigUInt(hex: "AC6BDB41324A9A9BF166DE5E1389582FAF72B6651987EE07FC3192943DB56050A37329CBB4A099ED8193E0757767A13DD52312AB4B03310DCD7F48A9DA04FD50E8083969EDB767B0CF6095179A163AB3661A05FBD5FAAAE82918A9962F0B93B855F97993EC975EEAA80D740ADBF4FF747359D041D5C33EA71D281E446B14773BCA97B43A23FB801676BD207A436C6481F1D2B9078717461A5B9D32E688F87748544523B524B0D57D5EA77A2775D2ECFA032CFBDBF52FB3786160279004E57AE6AF874E7303CE53299CCC041C7BC308D82A5698F3A8D0C38271AE35F8E9DBFBB694B5C803D89F7AE435DE236D525F54759B65E372FCD68EF20FA7111F9E4AFF73")!

    private let queue = DispatchQueue(label: "fake-apple")
    private let listener: NWListener
    private let lock = NSLock()
    private var devices: [String: Device] = [:]
    private var exchanges: [String: Exchange] = [:]
    private var identities: [String: String] = [:]
    private var received: [Request] = []

    // What the test wants to go wrong.
    private var statuses: [String: [Int]] = [:]
    private var acceptsSerialNumber = true
    private let refusedSerialNumbers: Set<String> = ["C02000000000"]
    private var devicesToRefuse = 0
    private var codeMethod = "GET"
    private var tooManyAttempts = false
    private var refusedDevices: Set<String> = []
    private var secondStep = "trustedDeviceSecondaryAuth"
    private var phoneReply: (status: Int, json: [String: Any]) = (200, [:])
    private var clientInfo = "<MacBookPro13,3> <Mac OS X;10.12.6;16G29> <com.apple.AuthKit/1 (com.apple.akd/1.0)>"

    init() throws {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        self.listener = try NWListener(using: parameters)
        let ready = DispatchSemaphore(value: 0)
        self.listener.stateUpdateHandler = { if case .ready = $0 { ready.signal() } }
        self.listener.newConnectionHandler = { [weak self] connection in
            guard let self else { return }
            connection.start(queue: self.queue)
            self.receive(connection, buffer: Data())
        }
        self.listener.start(queue: self.queue)
        guard ready.wait(timeout: .now() + 5) == .success else { throw URLError(.cannotConnectToHost) }
    }

    deinit { self.listener.cancel() }

    var url: URL { return URL(string: "http://127.0.0.1:\(self.listener.port!.rawValue)")! }

    private func locked<T>(_ work: () -> T) -> T {
        self.lock.lock()
        defer { self.lock.unlock() }
        return work()
    }

    func fail(_ path: String, with statuses: [Int]) { self.locked { self.statuses[path] = statuses } }
    func takeCodes(by method: String) { self.locked { self.codeMethod = method } }
    func countTooManyAttempts() { self.locked { self.tooManyAttempts = true } }
    func refuseDevices(_ count: Int) { self.locked { self.devicesToRefuse = count } }
    /// Once refused, a device stays refused.
    private func refuseNextDevice(_ id: String) -> Bool {
        if self.refusedDevices.contains(id) { return true }
        guard self.devicesToRefuse > 0 else { return false }
        self.devicesToRefuse -= 1
        self.refusedDevices.insert(id)
        return true
    }
    func refuseSerialNumber() { self.locked { self.acceptsSerialNumber = false } }
    func ask(for step: String) { self.locked { self.secondStep = step } }
    func answerPhone(_ status: Int, _ json: [String: Any] = [:]) { self.locked { self.phoneReply = (status, json) } }
    func nameClient(_ info: String) { self.locked { self.clientInfo = info } }
    func forgetIdentities() { self.locked { self.identities = [:] } }
    var requests: [Request] { return self.locked { self.received } }
    var deviceCount: Int { return self.locked { self.devices.count } }
    func count(_ path: String) -> Int { return self.requests.filter { $0.path == path }.count }

    // MARK: - HTTP

    private func receive(_ connection: NWConnection, buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 1 << 20) { [weak self] data, _, done, error in
            guard let self, error == nil else { return connection.cancel() }
            let buffer = buffer + (data ?? Data())
            guard let request = Self.parse(buffer) else {
                if done { connection.cancel() } else { self.receive(connection, buffer: buffer) }
                return
            }
            self.locked { self.received.append(request) }
            if request.path == "/v3/provisioning_session" {
                self.openSocket(connection, request: request)
                return
            }
            let (status, body) = self.answer(request)
            let head = "HTTP/1.1 \(status) Test\r\nContent-Length: \(body.count)\r\nConnection: close\r\n\r\n"
            connection.send(content: Data(head.utf8) + body, completion: .contentProcessed { _ in connection.cancel() })
        }
    }

    private static func parse(_ buffer: Data) -> Request? {
        guard let end = buffer.range(of: Data("\r\n\r\n".utf8)) else { return nil }
        var lines = String(decoding: buffer[..<end.lowerBound], as: UTF8.self).components(separatedBy: "\r\n")
        let first = lines.removeFirst().components(separatedBy: " ")
        var headers: [String: String] = [:]
        for line in lines {
            guard let colon = line.firstIndex(of: ":") else { continue }
            headers[line[..<colon].lowercased()] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        }
        let body = Data(buffer[end.upperBound...])
        guard first.count >= 2, body.count >= Int(headers["content-length"] ?? "0") ?? 0 else { return nil }
        return Request(method: first[0], path: first[1], headers: headers, body: body)
    }

    private func answer(_ request: Request) -> (Int, Data) {
        if let status = self.locked({ () -> Int? in
            guard var left = self.statuses[request.path], !left.isEmpty else { return nil }
            let status = left.removeFirst()
            self.statuses[request.path] = left
            return status
        }) { return (status, Data()) }
        switch request.path {
        case "/v3/client_info":
            return (200, Self.json(["client_info": self.locked { self.clientInfo }, "user_agent": "akd/1.0"]))
        case "/v3/get_headers": return (200, Self.json(self.headers(request)))
        default: break
        }
        if request.header("X-MMe-Client-Info")?.contains("<macOS;") != false { return (503, Data()) }
        switch request.path {
        case "/grandslam/GsService2/lookup":
            return (200, Self.plist(["urls": ["midStartProvisioning": self.url.absoluteString + "/start",
                                              "midFinishProvisioning": self.url.absoluteString + "/finish"]]))
        case "/start", "/finish":
            guard let id = request.header("X-Mme-Device-Id") else { return (400, Data()) }
            self.locked {
                self.devices[id] = Device(clientInfo: request.header("X-MMe-Client-Info") ?? "",
                                          serialNumber: request.header("X-Apple-I-SRL-NO"))
            }
            return (200, Self.plist(["Response": ["spim": "spim", "ptm": "ptm", "tk": "tk", "Status": ["ec": 0]]]))
        case "/grandslam/GsService2": return (200, Self.plist(["Response": self.signIn(request)]))
        case "/grandslam/GsService2/validate":
            guard request.method == self.locked({ self.codeMethod }) else { return (405, Data()) }
            guard request.header("security-code") == Self.code else { return (200, Self.plist(["ec": -21669])) }
            self.trust(request)
            return (200, Self.plist(["ec": 0]))
        case "/auth/verify/trusteddevice": return (200, Data())
        case "/auth": return (200, Self.json(["trustedPhoneNumbers": [["id": 3]]]))
        case "/auth/verify/phone":
            let reply = self.locked { self.phoneReply }
            return (reply.status, Self.json(reply.json))
        case "/auth/verify/phone/securitycode":
            let json = (try? JSONSerialization.jsonObject(with: request.body) as? [String: Any]) ?? [:]
            guard (json["securityCode"] as? [String: String])?["code"] == Self.code,
                  (json["phoneNumber"] as? [String: Int])?["id"] == 3 else {
                return (401, Self.json(["serviceErrors": [["code": "-21669", "message": "Incorrect"]]]))
            }
            self.trust(request)
            return (200, Self.json([:]))
        default: return (404, Data())
        }
    }

    private func trust(_ request: Request) {
        guard let id = request.header("X-Mme-Device-Id") else { return }
        self.locked { self.devices[id]?.trusted = true }
    }

    private static func json(_ value: [String: Any]) -> Data {
        return (try? JSONSerialization.data(withJSONObject: value)) ?? Data()
    }

    private static func plist(_ value: [String: Any]) -> Data {
        return (try? PropertyListSerialization.data(fromPropertyList: value, format: .xml, options: 0)) ?? Data()
    }

    // MARK: - Anisette

    private func headers(_ request: Request) -> [String: Any] {
        let json = (try? JSONSerialization.jsonObject(with: request.body) as? [String: Any]) ?? [:]
        guard let id = json["identifier"] as? String, let secret = json["adi_pb"] as? String,
              self.locked({ self.identities[id] }) == secret else {
            return ["result": "GetHeadersError", "message": "not provisioned (-45061)"]
        }
        return ["X-Apple-I-MD": "otp", "X-Apple-I-MD-M": "machine", "X-Apple-I-MD-RINFO": "50660608"]
    }

    private func openSocket(_ connection: NWConnection, request: Request) {
        let key = (request.header("Sec-WebSocket-Key") ?? "") + "258EAFA5-E914-47DA-95CA-C5AB0DC85B11"
        let accept = Data(Insecure.SHA1.hash(data: Data(key.utf8))).base64EncodedString()
        let head = "HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Accept: \(accept)\r\n\r\n"
        connection.send(content: Data(head.utf8), completion: .contentProcessed { _ in })
        self.say(connection, ["result": "GiveIdentifier"])
        self.listen(connection, buffer: Data(), step: 0, identifier: "")
    }

    private func say(_ connection: NWConnection, _ json: [String: Any]) {
        let text = Self.json(json)
        connection.send(content: Data([0x81, UInt8(text.count)]) + text, completion: .contentProcessed { _ in })
    }

    private func listen(_ connection: NWConnection, buffer: Data, step: Int, identifier: String) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 1 << 16) { [weak self] data, _, done, error in
            guard let self, error == nil, !done else { return connection.cancel() }
            let bytes = [UInt8](buffer + (data ?? Data()))
            guard bytes.count >= 6, bytes.count >= 6 + Int(bytes[1] & 0x7F) else {
                return self.listen(connection, buffer: Data(bytes), step: step, identifier: identifier)
            }
            let count = Int(bytes[1] & 0x7F)
            let text = Data((0..<count).map { bytes[6 + $0] ^ bytes[2 + $0 % 4] })
            let json = (try? JSONSerialization.jsonObject(with: text) as? [String: String]) ?? [:]
            let identifier = json["identifier"] ?? identifier
            switch step {
            case 0: self.say(connection, ["result": "GiveStartProvisioningData"])
            case 1: self.say(connection, ["result": "GiveEndProvisioningData", "cpim": "cpim"])
            default:
                let secret = UUID().uuidString
                self.locked { self.identities[identifier] = secret }
                self.say(connection, ["result": "ProvisioningSuccess", "adi_pb": secret])
                return
            }
            self.listen(connection, buffer: Data(bytes[(6 + count)...]), step: step + 1, identifier: identifier)
        }
    }

    // MARK: - Sign-in

    private static func refusal(_ code: Int) -> [String: Any] {
        return ["Status": ["ec": code, "em": "refused"]]
    }

    private func signIn(_ request: Request) -> [String: Any] {
        let plist = (try? PropertyListSerialization.propertyList(from: request.body, format: nil) as? [String: Any]) ?? [:]
        guard let parameters = plist["Request"] as? [String: Any], let client = parameters["cpd"] as? [String: Any],
              let id = client["X-Mme-Device-Id"] as? String, let device = self.locked({ self.devices[id] }) else {
            return Self.refusal(-1)
        }
        switch parameters["o"] as? String {
        case "init":
            let acceptsSerial = self.locked { self.acceptsSerialNumber }
            guard (device.serialNumber != nil) == acceptsSerial else { return Self.refusal(-29004) }
            guard device.clientInfo == request.header("X-MMe-Client-Info") else { return Self.refusal(-22410) }
            guard request.header("X-Apple-Client-App-Name") != nil, parameters["u"] as? String == Self.username,
                  !self.locked({ self.refusedSerialNumbers.contains(device.serialNumber ?? "") }),
                  !self.locked({ self.refuseNextDevice(id) }) else {
                return Self.refusal(-20970)
            }
            if self.locked({ self.tooManyAttempts }) { return Self.refusal(-22411) }
            guard let clientKey = parameters["A2k"] as? Data else { return Self.refusal(-1) }
            return self.start(clientKey: clientKey, device: id)
        case "complete":
            guard let name = parameters["c"] as? String, let proof = parameters["M1"] as? Data,
                  let exchange = self.locked({ self.exchanges[name] }) else { return Self.refusal(-1) }
            return self.finish(exchange, proof: proof, trusted: device.trusted)
        case "apptokens":
            let app = (parameters["app"] as? [String])?.first ?? ""
            var hmac = CryptoKit.HMAC<SHA256>(key: SymmetricKey(data: Self.sessionKey))
            for part in ["apptokens", Self.dsid, app] { hmac.update(data: Data(part.utf8)) }
            guard parameters["checksum"] as? Data == Data(hmac.finalize()), parameters["t"] as? String == "idms",
                  parameters["c"] as? Data == Data("continuation".utf8) else { return Self.refusal(-22411) }
            let token = Self.plist(["t": [app: ["token": "xcode-token"]]])
            let version = Data("XYZ".utf8), nonce = Data(repeating: 9, count: 16)
            guard let box = try? AES.GCM.seal(token, using: SymmetricKey(data: Self.sessionKey),
                                              nonce: AES.GCM.Nonce(data: nonce), authenticating: version) else { return Self.refusal(-1) }
            return ["Status": ["ec": 0], "et": version + nonce + box.ciphertext + box.tag]
        default: return Self.refusal(-1)
        }
    }

    private static func hash(_ data: Data) -> Data { return Data(SHA256.hash(data: data)) }

    private static let montgomery = GGSigningMontgomery(modulus: modulus)!
    private static let group = modulus.padded(to: 256)!
    private static let generator = GGSigningBigUInt(2).padded(to: 256)!
    private static let verifier: GGSigningBigUInt = {
        let key = GGSigningAppleCrypto.pbkdf2SHA256(password: hash(Data(password.utf8)), salt: salt, iterations: iterations, keyLength: 32)!
        return montgomery.power(GGSigningBigUInt(2), GGSigningBigUInt(bytes: hash(salt + hash(Data([0x3a]) + key))))
    }()

    private func start(clientKey: Data, device: String) -> [String: Any] {
        let secret = GGSigningBigUInt(bytes: Data((0..<32).map { _ in UInt8.random(in: 1...255) }))
        let k = GGSigningBigUInt(bytes: Self.hash(Self.group + Self.generator))
        var value = Self.montgomery.modMultiply(k, Self.verifier).adding(Self.montgomery.power(GGSigningBigUInt(2), secret))
        if !(value < Self.modulus) { value = value.subtracting(Self.modulus) }
        let publicKey = value.padded(to: 256)!
        let name = UUID().uuidString
        self.locked { self.exchanges[name] = Exchange(secret: secret, publicKey: publicKey, clientKey: clientKey, device: device) }
        return ["Status": ["ec": 0], "c": name, "s": Self.salt, "i": Self.iterations, "B": publicKey, "sp": "s2k"]
    }

    private func finish(_ exchange: Exchange, proof: Data, trusted: Bool) -> [String: Any] {
        let u = GGSigningBigUInt(bytes: Self.hash(exchange.clientKey + exchange.publicKey))
        let base = Self.montgomery.modMultiply(GGSigningBigUInt(bytes: exchange.clientKey), Self.montgomery.power(Self.verifier, u))
        let shared = Self.montgomery.power(base, exchange.secret).padded(to: 256)!
        let groupProof = Data(zip(Self.hash(Self.group), Self.hash(Self.generator)).map { $0 ^ $1 })
        let expected = Self.hash(groupProof + Self.hash(Data(Self.username.utf8)) + Self.salt + exchange.clientKey + exchange.publicKey + Self.hash(shared))
        guard proof == expected else { return Self.refusal(-22406) }
        func key(_ label: String) -> Data {
            return Data(CryptoKit.HMAC<SHA256>.authenticationCode(for: Data(label.utf8), using: SymmetricKey(data: shared)))
        }
        let secrets = Self.plist(["adsid": Self.dsid, "GsIdmsToken": "idms", "sk": Self.sessionKey, "c": Data("continuation".utf8)])
        var status: [String: Any] = ["ec": 0]
        if !trusted { status["au"] = self.locked { self.secondStep } }
        return ["Status": status, "M2": Self.hash(exchange.clientKey + proof + Self.hash(shared)),
                "spd": Self.encrypt(secrets, key: key("extra data key:"), iv: key("extra data iv:").prefix(16))]
    }

    private static func encrypt(_ data: Data, key: Data, iv: Data) -> Data {
        var output = [UInt8](repeating: 0, count: data.count + kCCBlockSizeAES128)
        var count = 0
        CCCrypt(CCOperation(kCCEncrypt), CCAlgorithm(kCCAlgorithmAES), CCOptions(kCCOptionPKCS7Padding),
                [UInt8](key), key.count, [UInt8](iv), [UInt8](data), data.count, &output, output.count, &count)
        return Data(output.prefix(count))
    }
}

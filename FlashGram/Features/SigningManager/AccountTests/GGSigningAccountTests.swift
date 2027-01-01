import Foundation
import XCTest

final class GGSigningAccountTests: XCTestCase {
    private var root: URL!
    private var apple: GGSigningFakeApple!
    private let cancellation = GGSigningCancellation()

    override func setUpWithError() throws {
        self.root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        self.apple = try GGSigningFakeApple()
        GGSigningAnisetteMemory.remember(nil)
        GGSigningKnownServers.replies = [:]
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: self.root)
        self.apple = nil
    }

    private var storage: GGSigningAccountStorage { return GGSigningAccountStorage(root: self.root) }

    private func anisette() -> GGSigningAnisette {
        return GGSigningAnisette(configuration: GGSigningAnisetteConfiguration(baseURL: self.apple.url, requestTimeout: 5),
                                 storage: self.storage, appleURL: self.apple.url)
    }

    private func client() -> GGSigningAppleGSAClient {
        return GGSigningAppleGSAClient(anisette: self.anisette(), retryPause: 0.01, appleURL: self.apple.url)
    }

    private func signIn(_ client: GGSigningAppleGSAClient, password: String = GGSigningFakeApple.password) async throws -> GGSigningAppleAuthOutcome {
        return try await client.signIn(username: GGSigningFakeApple.username, password: password, cancellation: self.cancellation)
    }

    private func assertAsksForCode(_ client: GGSigningAppleGSAClient, _ method: GGSigningAppleTwoFactorChallenge.Method = .trustedDevice,
                                   file: StaticString = #filePath, line: UInt = #line) async throws {
        let outcome = try await self.signIn(client)
        guard case let .twoFactor(challenge) = outcome else { return XCTFail("signed in without a code", file: file, line: line) }
        XCTAssertEqual(challenge.method, method, file: file, line: line)
    }

    private func enterCode(_ client: GGSigningAppleGSAClient, file: StaticString = #filePath, line: UInt = #line) async throws -> GGSigningAppleAccount {
        let outcome = try await client.submitTwoFactorCode(GGSigningFakeApple.code, cancellation: self.cancellation)
        guard case let .authenticated(account) = outcome else {
            XCTFail("the code was not enough", file: file, line: line)
            throw GGSigningAppleAuthError.requiresTwoFactor
        }
        return account
    }

    private func assertThrows<T>(_ expected: GGSigningAppleAuthError, _ work: () async throws -> T,
                                 file: StaticString = #filePath, line: UInt = #line) async {
        do {
            _ = try await work()
            XCTFail("no error", file: file, line: line)
        } catch {
            XCTAssertEqual(error as? GGSigningAppleAuthError, expected, "\(error)", file: file, line: line)
        }
    }

    private var session: GGSigningAnisetteSession? {
        return (try? self.storage.read(.anisette)).flatMap { $0 }.flatMap { try? JSONDecoder().decode(GGSigningAnisetteSession.self, from: $0) }
    }

    // MARK: - Sign-in

    func testSignsInWithACodeOfATrustedDevice() async throws {
        let client = self.client()
        try await self.assertAsksForCode(client)
        await self.assertThrows(.incorrectVerificationCode) { try await client.submitTwoFactorCode("000000", cancellation: self.cancellation) }
        let account = try await self.enterCode(client)
        XCTAssertEqual(account.authToken, "xcode-token")
        XCTAssertTrue(account.canRefreshAppToken)
        // The device the code was given for is the one that signs in.
        XCTAssertEqual(self.apple.deviceCount, 1)
        // The next sign-in on it needs no code.
        let again = try await self.signIn(self.client())
        guard case .authenticated = again else { return XCTFail("asked for a code again") }
        let refreshed = try await self.client().refreshAppToken(for: account, cancellation: self.cancellation)
        XCTAssertEqual(refreshed.authToken, "xcode-token")
    }

    func testReportsAMacAppleTakesWhateverTheServerCallsItself() async throws {
        self.apple.nameClient("<Mac15,7> <macOS;27.0;26A5378j> <com.apple.AuthKit/1 (com.apple.akd/1.0)>")
        try await self.assertAsksForCode(self.client())
        XCTAssertEqual(self.session?.clientInfo, GGSigningAppleClient.info)
        let serialNumber = try XCTUnwrap(self.session?.serialNumber)
        XCTAssertNotNil(serialNumber.range(of: "^C020[0-9]{8}$", options: .regularExpression), serialNumber)
        XCTAssertFalse(GGSigningAppleClient.info.contains("<macOS;"))
    }

    func testMakesAnotherDeviceWhenAppleRefusesTheFirstOnes() async throws {
        self.apple.refuseSerialNumber()
        try await self.assertAsksForCode(self.client())
        // Three with serial numbers, and the fourth one without.
        XCTAssertEqual(self.apple.deviceCount, 4)
        XCTAssertNil(self.session?.serialNumber)
    }

    func testAnOldDeviceIsReplacedForASignInButKeptForASavedSession() async throws {
        let anisette = self.anisette()
        _ = try await anisette.headers(cancellation: self.cancellation)
        let made = try XCTUnwrap(self.session)
        let old = GGSigningAnisetteSession(identifier: made.identifier, adiPb: made.adiPb, serverURL: made.serverURL)
        try self.storage.write(JSONEncoder().encode(old), to: .anisette)
        let kept = try await self.anisette().headers(cancellation: self.cancellation)
        XCTAssertEqual(kept.identifier, made.identifier)
        XCTAssertEqual(kept.serialNumber, "0")
        try await self.assertAsksForCode(self.client())
        XCTAssertNotEqual(self.session?.identifier, made.identifier)
    }

    /// 2027-01-01: version 4008 made its identity with the number Apple had just stopped taking.
    func testADeviceWithTheRetiredSerialNumberIsReplacedAtTheSignIn() async throws {
        _ = try await self.anisette().headers(cancellation: self.cancellation)
        let made = try XCTUnwrap(self.session)
        let retired = GGSigningAnisetteSession(identifier: made.identifier, adiPb: made.adiPb, serverURL: made.serverURL,
                                               clientInfo: made.clientInfo, serialNumber: "C02000000000")
        try self.storage.write(JSONEncoder().encode(retired), to: .anisette)
        let kept = try await self.anisette().headers(cancellation: self.cancellation)
        XCTAssertEqual(kept.serialNumber, "C02000000000")
        try await self.assertAsksForCode(self.client())
        XCTAssertNotEqual(self.session?.identifier, made.identifier)
        XCTAssertEqual(self.apple.count("/grandslam/GsService2"), 2)
    }

    func testAnotherDeviceIsTriedBeforeTheAddressIsBlamed() async throws {
        self.apple.refuseDevices(2)
        try await self.assertAsksForCode(self.client())
        XCTAssertEqual(self.apple.deviceCount, 3)
    }

    func testAnUnknownAddressIsNamedAndThePasswordIsNotSent() async {
        let client = self.client()
        await self.assertThrows(.accountNotFound) {
            try await client.signIn(username: "nobody@example.invalid", password: "x", cancellation: self.cancellation)
        }
        let sent = self.apple.requests.filter { $0.path == "/grandslam/GsService2" }
        XCTAssertEqual(sent.count, 3)
        XCTAssertFalse(sent.contains { String(decoding: $0.body, as: UTF8.self).contains("<key>M1</key>") })
    }

    func testACodeIsAlsoTakenByAServerThatWantsItPosted() async throws {
        self.apple.takeCodes(by: "POST")
        let client = self.client()
        try await self.assertAsksForCode(client)
        _ = try await self.enterCode(client)
    }

    func testTooManyAttemptsAreNotTakenForAnEndedSession() async {
        self.apple.countTooManyAttempts()
        await self.assertThrows(.rejected(code: -22411, message: "refused")) { try await self.signIn(self.client()) }
        XCTAssertEqual(self.apple.count("/grandslam/GsService2"), 1)
    }

    func testEveryDeviceHasANumberOfItsOwn() {
        let numbers = Set((0..<50).map { _ in GGSigningAppleClient.makeSerialNumber() })
        XCTAssertGreaterThan(numbers.count, 45)
        XCTAssertFalse(numbers.contains { GGSigningAppleClient.isRetired(serialNumber: $0) })
    }

    func testAWrongPasswordIsNotTriedAgain() async {
        await self.assertThrows(.wrongPassword(code: -22406)) { try await self.signIn(self.client(), password: "wrong") }
        XCTAssertEqual(self.apple.count("/grandslam/GsService2"), 2)
        XCTAssertEqual(self.apple.deviceCount, 1)
    }

    func testAShortFailureOfAppleIsNotSeen() async throws {
        self.apple.fail("/grandslam/GsService2", with: [503, 502])
        try await self.assertAsksForCode(self.client())
    }

    func testALongFailureOfAppleIsNamed() async {
        self.apple.fail("/grandslam/GsService2", with: Array(repeating: 503, count: 20))
        await self.assertThrows(.unavailable(status: 503)) { try await self.signIn(self.client()) }
        XCTAssertEqual(self.apple.deviceCount, 1)
    }

    func testASavedSessionSurvivesAFailureOfApple() async throws {
        let client = self.client()
        _ = try await self.signIn(client)
        let account = try await self.enterCode(client)
        self.apple.fail("/grandslam/GsService2", with: Array(repeating: 503, count: 3))
        do {
            _ = try await self.client().refreshAppToken(for: account, cancellation: self.cancellation)
            XCTFail("no error")
        } catch let error as GGSigningAppleAuthError {
            XCTAssertTrue(error.isTemporary)
        }
        let refreshed = try await self.client().refreshAppToken(for: account, cancellation: self.cancellation)
        XCTAssertEqual(refreshed.authToken, "xcode-token")
    }

    // MARK: - Codes by text

    func testACodeByTextGoesToTheNumberOfTheAccount() async throws {
        self.apple.ask(for: "secondaryAuth")
        let client = self.client()
        try await self.assertAsksForCode(client, .sms)
        await self.assertThrows(.incorrectVerificationCode) { try await client.submitTwoFactorCode("000000", cancellation: self.cancellation) }
        _ = try await self.enterCode(client)
    }

    func testWhenAppleSendsNoTextTheDevicesGetTheCode() async throws {
        self.apple.ask(for: "secondaryAuth")
        self.apple.answerPhone(403)
        let client = self.client()
        try await self.assertAsksForCode(client)
        XCTAssertEqual(self.apple.count("/auth/verify/trusteddevice"), 1)
        await self.assertThrows(.textMessageRefused) { try await client.requestSMSCode(cancellation: self.cancellation) }
        // The refusal leaves the code of the devices usable.
        _ = try await self.enterCode(client)
    }

    func testACodeAlreadyOnItsWayIsAskedFor() async throws {
        self.apple.answerPhone(412, ["trustedPhoneNumber": ["id": 3]])
        let client = self.client()
        try await self.assertAsksForCode(client)
        let challenge = try await client.requestSMSCode(cancellation: self.cancellation)
        XCTAssertEqual(challenge.method, .sms)
        _ = try await self.enterCode(client)
    }

    // MARK: - Servers

    private func known(_ chosen: URL = GGSigningAnisetteConfiguration.defaultServer) -> GGSigningAnisette {
        return GGSigningAnisette(configuration: GGSigningAnisetteConfiguration(baseURL: chosen), storage: self.storage,
                                 protocols: [GGSigningKnownServers.self])
    }

    private func storeKnownIdentity(server: URL = GGSigningAnisetteConfiguration.defaultServer) throws {
        let session = GGSigningAnisetteSession(identifier: Data(repeating: 1, count: 16).base64EncodedString(), adiPb: "pb",
                                               serverURL: server.absoluteString, clientInfo: GGSigningAppleClient.info,
                                               serialNumber: GGSigningAppleClient.makeSerialNumber())
        try self.storage.write(JSONEncoder().encode(session), to: .anisette)
    }

    private static let good = (200, #"{"X-Apple-I-MD":"a","X-Apple-I-MD-M":"b","X-Apple-I-MD-RINFO":"c"}"#)

    func testAnotherServerTakesOverWithTheSameIdentity() async throws {
        try self.storeKnownIdentity()
        GGSigningKnownServers.replies = ["ani.iloader.app": (502, ""), "new.ani.sidestore.io": (503, #"{"result":"Busy","message":"server busy"}"#),
                                         "ani3.stikstore.app": Self.good]
        let before = self.session
        _ = try await self.known().headers(cancellation: self.cancellation)
        XCTAssertEqual(self.session, before)
        XCTAssertEqual(GGSigningKnownServers.asked, ["ani.iloader.app", "new.ani.sidestore.io", "ani3.stikstore.app"])
        // The choice in the settings is the user's; what works is only remembered for a while.
        XCTAssertEqual(self.storage.loadPreferences().serverURLString, GGSigningAnisetteConfiguration.defaultServer.absoluteString)
        _ = try await self.known().headers(cancellation: self.cancellation)
        XCTAssertEqual(GGSigningKnownServers.asked.last, "ani3.stikstore.app")
        XCTAssertEqual(GGSigningKnownServers.asked.count, 4)
    }

    func testOneServerThatForgotTheIdentityDoesNotEndIt() async throws {
        try self.storeKnownIdentity()
        GGSigningKnownServers.replies = ["ani.iloader.app": (200, #"{"result":"GetHeadersError","message":"not provisioned (-45061)"}"#),
                                         "new.ani.sidestore.io": Self.good]
        let before = self.session
        _ = try await self.known().headers(cancellation: self.cancellation)
        XCTAssertEqual(self.session, before)
    }

    func testAForgottenIdentityIsMadeAgain() async throws {
        _ = try await self.anisette().headers(cancellation: self.cancellation)
        let first = self.session
        self.apple.forgetIdentities()
        _ = try await self.anisette().headers(cancellation: self.cancellation)
        XCTAssertNotNil(self.session)
        XCTAssertNotEqual(self.session, first)
    }

    func testWithoutAnyServerTheReasonIsTheServers() async throws {
        try self.storeKnownIdentity()
        do {
            _ = try await self.known().headers(cancellation: self.cancellation)
            XCTFail("no error")
        } catch {
            XCTAssertEqual(error as? GGSigningAnisetteError, .serverUnreachable)
        }
        XCTAssertNotNil(self.session)
    }

    func testASettingLeftOnAServerAppleTurnsAwayIsCorrected() throws {
        for address in ["https://mac-ani.jkcoxson.com", "https://anisette.lillq.me", "https://ani.846969.xyz"] {
            try self.storage.savePreferences(GGSigningAccountPreferences(serverURLString: address, selectedTeamID: "TEAM"))
            let loaded = self.storage.loadPreferences()
            XCTAssertEqual(loaded.anisetteConfiguration.baseURL, GGSigningAnisetteConfiguration.defaultServer)
            XCTAssertEqual(loaded.selectedTeamID, "TEAM")
        }
        try self.storage.savePreferences(GGSigningAccountPreferences(serverURLString: "https://my.server.example"))
        XCTAssertEqual(self.storage.loadPreferences().anisetteConfiguration.baseURL.host, "my.server.example")
    }
}

/// Answers for the public Anisette servers, so that no test reaches them.
final class GGSigningKnownServers: URLProtocol {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var answers: [String: (Int, String)] = [:]
    nonisolated(unsafe) private static var hosts: [String] = []

    static var replies: [String: (Int, String)] {
        get { return self.lock.withLock { self.answers } }
        set { self.lock.withLock { self.answers = newValue; self.hosts = [] } }
    }
    static var asked: [String] { return self.lock.withLock { self.hosts } }

    override class func canInit(with request: URLRequest) -> Bool { return true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { return request }
    override func stopLoading() {}

    override func startLoading() {
        let host = self.request.url?.host ?? ""
        let reply = Self.lock.withLock { () -> (Int, String)? in
            Self.hosts.append(host)
            return Self.answers[host]
        }
        guard let reply, let url = self.request.url,
              let response = HTTPURLResponse(url: url, statusCode: reply.0, httpVersion: nil, headerFields: nil) else {
            self.client?.urlProtocol(self, didFailWithError: URLError(.cannotConnectToHost))
            return
        }
        self.client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        self.client?.urlProtocol(self, didLoad: Data(reply.1.utf8))
        self.client?.urlProtocolDidFinishLoading(self)
    }
}

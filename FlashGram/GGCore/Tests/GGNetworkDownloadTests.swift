import CryptoKit
import Foundation
import XCTest

// Delegate callbacks are fed on the operation's real serial queue, using its real file/hash/gate.
// The session is held by a URLProtocol that never opens a connection. These are not live HTTP tests.
private final class GGDownloadHoldProtocol: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { return true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { return request }
    override func startLoading() {}
    override func stopLoading() {}
}

final class GGNetworkDownloadTests: XCTestCase {
    private final class Observations {
        var events: [GGNetworkDownloadEvent] = []
        var completions: [GGNetworkError?] = []
        var onEvent: ((GGNetworkDownloadEvent) -> Void)?
        var onPolicyCheck: (() -> Void)?
        var acceptsEvents = true
        var policyAllows = true
    }

    private final class Fixture {
        let directory: URL
        let path: URL
        let observations = Observations()
        let operation: GGNetworkDownloadOperation
        let session: URLSession
        let task: URLSessionDataTask
        let url = URL(string: "https://download.invalid/model")!

        init(expected: Data, hash: String? = nil, preexisting: Data? = nil, start: Bool = true,
             requireChecksum: Bool = true, allowsURL: @escaping (URL) -> Bool = { _ in true }) throws {
            self.directory = FileManager.default.temporaryDirectory.appendingPathComponent("GGNetworkDownloadTests-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: self.directory, withIntermediateDirectories: true)
            self.path = self.directory.appendingPathComponent("download.partial")
            if let preexisting { try preexisting.write(to: self.path) }
            let configuration = URLSessionConfiguration.ephemeral
            configuration.protocolClasses = [GGDownloadHoldProtocol.self]
            self.session = URLSession(configuration: configuration)
            self.task = self.session.dataTask(with: self.url) // Never resumed; only a delegate handle.
            let observations = self.observations
            let digest = hash ?? SHA256.hash(data: expected).map { String(format: "%02x", $0) }.joined()
            self.operation = GGNetworkDownloadOperation(url: self.url, path: self.path, expectedBytes: Int64(expected.count),
                sha256: requireChecksum ? digest : nil, proxy: nil, configuration: configuration, allowsURL: allowsURL, policyAllows: {
                observations.onPolicyCheck?()
                return observations.policyAllows
            }, event: { event in
                if observations.acceptsEvents {
                    observations.events.append(event)
                    observations.onEvent?(event)
                }
            }, completion: { observations.completions.append($0) })
            if start { self.start() }
        }

        deinit {
            self.observations.onEvent = nil
            self.observations.onPolicyCheck = nil
            self.cancel()
            self.session.invalidateAndCancel()
            try? FileManager.default.removeItem(at: self.directory)
        }

        func start() { self.operation.start(); self.flush() }
        func cancel() { self.operation.cancel(); self.flush() }
        func flush() { self.operation.queue.sync {} }

        @discardableResult
        func response(status: Int = 200, length: Int? = nil) -> URLSession.ResponseDisposition {
            let response = HTTPURLResponse(url: self.url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: length.map { ["Content-Length": String($0)] })!
            var disposition: URLSession.ResponseDisposition = .cancel
            self.operation.queue.sync {
                self.operation.urlSession(self.session, dataTask: self.task, didReceive: response, completionHandler: { disposition = $0 })
            }
            return disposition
        }

        func append(_ data: Data) {
            self.operation.queue.sync { self.operation.urlSession(self.session, dataTask: self.task, didReceive: data) }
        }

        func complete(error: Error? = nil) {
            self.operation.queue.sync { self.operation.urlSession(self.session, task: self.task, didCompleteWithError: error) }
            self.flush() // Also drain a synchronous disposal from an event callback.
        }

        func assertFailure(_ error: GGNetworkError, file: StaticString = #filePath, line: UInt = #line) {
            XCTAssertEqual(self.observations.completions.count, 1, file: file, line: line)
            XCTAssertEqual(self.observations.completions.first ?? nil, error, file: file, line: line)
            XCTAssertFalse(self.observations.events.contains { if case .complete = $0 { return true }; return false }, file: file, line: line)
            XCTAssertFalse(FileManager.default.fileExists(atPath: self.path.path), file: file, line: line)
        }
    }

    func testVerifiedClosedStagingIsHandedOverOnceAndSurvivesDisposal() throws {
        let data = Data(repeating: 0x41, count: 600 * 1024)
        let fixture = try Fixture(expected: data)
        XCTAssertEqual(fixture.response(length: data.count), .allow)
        fixture.append(data.prefix(256 * 1024))
        fixture.append(data.dropFirst(256 * 1024))
        fixture.complete()
        XCTAssertEqual(fixture.observations.completions.count, 1)
        XCTAssertNil(fixture.observations.completions[0])
        let paths = fixture.observations.events.compactMap { event -> URL? in
            if case let .complete(file) = event { return file.path }; return nil
        }
        XCTAssertEqual(paths, [fixture.path])
        fixture.cancel()
        fixture.complete()
        XCTAssertEqual(fixture.observations.completions.count, 1)
        XCTAssertEqual(try Data(contentsOf: fixture.path), data)
    }

    func testSynchronousDisposalFromCompleteDoesNotDeleteCallerOwnedFile() throws {
        let data = Data([1, 2, 3])
        let fixture = try Fixture(expected: data)
        let operation = fixture.operation
        fixture.observations.onEvent = { [weak operation] event in
            if case .complete = event { operation?.cancel() }
        }
        fixture.response()
        fixture.append(data)
        fixture.complete()
        XCTAssertEqual(fixture.observations.completions.count, 1)
        XCTAssertNil(fixture.observations.completions[0])
        XCTAssertEqual(try Data(contentsOf: fixture.path), data)
    }

    func testSuppressedCompleteDeliveryAutomaticallyDiscardsStaging() throws {
        let data = Data([1, 2, 3])
        let fixture = try Fixture(expected: data)
        fixture.response()
        fixture.append(data)
        fixture.observations.acceptsEvents = false // A disposed subscriber does not retain its event.
        fixture.complete()
        XCTAssertEqual(fixture.observations.completions.count, 1)
        XCTAssertNil(fixture.observations.completions[0])
        XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.path.path))
    }

    func testCancellationDuringDescriptorHashingDoesNotNotifyOrHandOver() throws {
        let data = Data(repeating: 0x71, count: 600 * 1024)
        let fixture = try Fixture(expected: data)
        fixture.response()
        fixture.append(data)
        let operation = fixture.operation
        var checks = 0
        fixture.observations.onPolicyCheck = { [weak operation] in
            checks += 1
            if checks == 3 { operation?.cancel() }
        }
        fixture.complete()
        XCTAssertGreaterThanOrEqual(checks, 3)
        XCTAssertTrue(fixture.observations.completions.isEmpty)
        XCTAssertFalse(fixture.observations.events.contains { if case .complete = $0 { return true }; return false })
        XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.path.path))
    }

    func testFinalPolicyCallbackCannotHandOverOrDeleteReplacedStaging() throws {
        let data = Data([1, 2, 3])
        let fixture = try Fixture(expected: data)
        fixture.response()
        fixture.append(data)
        let original = fixture.directory.appendingPathComponent("original.partial")
        var checks = 0
        fixture.observations.onPolicyCheck = {
            checks += 1
            // Finalization preflight, chunk, EOF, then the final verify policy.
            if checks == 4 {
                do {
                    try FileManager.default.moveItem(at: fixture.path, to: original)
                    try data.write(to: fixture.path)
                } catch { XCTFail("fixture replacement failed: \(error)") }
            }
        }
        fixture.complete()
        XCTAssertEqual(checks, 4)
        XCTAssertEqual(fixture.observations.completions.count, 1)
        XCTAssertEqual(fixture.observations.completions.first ?? nil, .badSignature)
        XCTAssertFalse(fixture.observations.events.contains { if case .complete = $0 { return true }; return false })
        XCTAssertEqual(try Data(contentsOf: fixture.path), data)
        XCTAssertEqual(try Data(contentsOf: original), data)
    }

    func testCancellationBeforeStartCreatesNothingAndDoesNotNotify() throws {
        let fixture = try Fixture(expected: Data([1]), start: false)
        fixture.cancel()
        fixture.start()
        XCTAssertTrue(fixture.observations.events.isEmpty)
        XCTAssertTrue(fixture.observations.completions.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.path.path))
    }

    func testCancellationWinsAgainstAlreadyQueuedStartWithoutFlushingCleanupFirst() throws {
        let fixture = try Fixture(expected: Data([1]), start: false)
        fixture.operation.queue.suspend()
        fixture.operation.start()
        fixture.operation.cancel() // Its cleanup is queued AFTER start, but the gate changes now.
        fixture.operation.queue.resume()
        fixture.flush()
        XCTAssertTrue(fixture.observations.events.isEmpty)
        XCTAssertTrue(fixture.observations.completions.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.path.path))
    }

    func testCancellationWinsBeforeQueuedResponseRedirectAndFinalizationCallbacks() throws {
        for callback in ["response", "redirect", "complete"] {
            let data = Data([1, 2, 3])
            let fixture = try Fixture(expected: data)
            if callback == "complete" { fixture.response(); fixture.append(data) }
            fixture.operation.queue.sync {
                fixture.operation.cancel() // Cleanup cannot run until this callback returns.
                let response = HTTPURLResponse(url: fixture.url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!
                switch callback {
                case "response":
                    fixture.operation.urlSession(fixture.session, dataTask: fixture.task, didReceive: response, completionHandler: { XCTAssertEqual($0, .cancel) })
                case "redirect":
                    fixture.operation.urlSession(fixture.session, task: fixture.task, willPerformHTTPRedirection: response, newRequest: URLRequest(url: fixture.url), completionHandler: { XCTAssertNil($0) })
                default:
                    fixture.operation.urlSession(fixture.session, task: fixture.task, didCompleteWithError: nil)
                }
            }
            fixture.flush()
            XCTAssertTrue(fixture.observations.completions.isEmpty, callback)
            XCTAssertFalse(fixture.observations.events.contains { if case .complete = $0 { return true }; return false }, callback)
            XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.path.path), callback)
        }
    }

    func testSynchronousCancellationDuringProgressDeletesIncompleteFile() throws {
        let fixture = try Fixture(expected: Data([1, 2, 3]))
        let operation = fixture.operation
        fixture.observations.onEvent = { [weak operation] event in
            if case .progress = event { operation?.cancel() }
        }
        fixture.response()
        fixture.append(Data([1]))
        fixture.flush()
        fixture.append(Data([2, 3]))
        fixture.complete()
        XCTAssertTrue(fixture.observations.completions.isEmpty)
        XCTAssertEqual(fixture.observations.events.count, 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.path.path))
    }

    func testTooManyBytesWrongHashAndTruncatedBodyFailClosed() throws {
        let data = Data([1, 2, 3])
        let oversized = try Fixture(expected: data)
        oversized.response()
        oversized.append(Data([1, 2, 3, 4]))
        oversized.complete()
        oversized.assertFailure(.tooLarge)

        let corrupt = try Fixture(expected: data, hash: String(repeating: "0", count: 64))
        corrupt.response()
        corrupt.append(data)
        corrupt.complete()
        corrupt.assertFailure(.badSignature)

        let truncated = try Fixture(expected: data)
        truncated.response()
        truncated.append(Data([1, 2]))
        truncated.complete()
        truncated.assertFailure(.badSignature)
    }

    func testHTTPFailureAndWrongDeclaredLengthsFailBeforeWriting() throws {
        for (status, length, error) in [(403, 3, GGNetworkError.http(403)), (200, 2, .badSignature), (200, 4, .tooLarge)] {
            let fixture = try Fixture(expected: Data([1, 2, 3]))
            XCTAssertEqual(fixture.response(status: status, length: length), .cancel)
            fixture.append(Data([1, 2, 3]))
            fixture.complete()
            fixture.assertFailure(error)
        }
    }

    func testBoundedDownloadCanInstallShorterBodyButRejectsTruncationAndOversize() throws {
        let data = Data([1, 2, 3])
        let limit = Data(repeating: 0, count: 8)
        let complete = try Fixture(expected: limit, requireChecksum: false)
        XCTAssertEqual(complete.response(), .allow)
        complete.append(data)
        complete.complete()
        guard case let .complete(file)? = complete.observations.events.last else {
            return XCTFail("Expected an owned staging file")
        }
        let installed = complete.directory.appendingPathComponent("audio.mp3")
        XCTAssertTrue(file.install(to: installed))
        XCTAssertEqual(try Data(contentsOf: installed), data)

        let truncated = try Fixture(expected: limit, requireChecksum: false)
        XCTAssertEqual(truncated.response(length: 5), .allow)
        truncated.append(data)
        truncated.complete()
        truncated.assertFailure(.badSignature)

        let oversized = try Fixture(expected: limit, requireChecksum: false)
        XCTAssertEqual(oversized.response(), .allow)
        oversized.append(Data(repeating: 0, count: 9))
        oversized.assertFailure(.tooLarge)
    }

    func testBoundedDownloadRejectsRedirectOutsideMediaPolicy() throws {
        let fixture = try Fixture(expected: Data([1, 2, 3]), requireChecksum: false, allowsURL: { $0.host == "download.invalid" })
        let response = try XCTUnwrap(HTTPURLResponse(url: fixture.url, statusCode: 302, httpVersion: nil, headerFields: nil))
        let request = URLRequest(url: try XCTUnwrap(URL(string: "https://unrelated.invalid/audio.mp3")))
        fixture.operation.queue.sync {
            fixture.operation.urlSession(fixture.session, task: fixture.task, willPerformHTTPRedirection: response,
                                         newRequest: request, completionHandler: { XCTAssertNil($0) })
        }
        fixture.assertFailure(.network)
    }

    func testPolicyChangeDuringStreamingOrBeforeFinalizationRejectsFile() throws {
        let data = Data([1, 2, 3])
        for duringStreaming in [true, false] {
            let fixture = try Fixture(expected: data)
            fixture.response()
            if duringStreaming {
                fixture.append(Data([1]))
                fixture.operation.queue.sync { fixture.observations.policyAllows = false }
                fixture.append(Data([2, 3]))
            } else {
                fixture.append(data)
                fixture.operation.queue.sync { fixture.observations.policyAllows = false }
            }
            fixture.complete()
            fixture.assertFailure(.network)
        }
    }

    func testNetworkErrorDoesNotPromoteEvenACompleteBody() throws {
        let data = Data([1, 2, 3])
        let fixture = try Fixture(expected: data)
        fixture.response()
        fixture.append(data)
        fixture.complete(error: URLError(.networkConnectionLost))
        fixture.assertFailure(.network)
    }

    func testExistingCallerFileIsNotOverwrittenOrDeleted() throws {
        let original = Data([4, 5, 6])
        let fixture = try Fixture(expected: Data([1, 2, 3]), preexisting: original)
        XCTAssertEqual(fixture.observations.completions.count, 1)
        XCTAssertEqual(fixture.observations.completions[0], .network)
        fixture.cancel()
        XCTAssertEqual(try Data(contentsOf: fixture.path), original)
    }

    func testReplacedStagingIsNeitherHandedOverNorDeletedEvenWithIdenticalContents() throws {
        let data = Data([1, 2, 3])
        for ending in ["cancel", "error", "complete"] {
            let fixture = try Fixture(expected: data)
            fixture.response()
            fixture.append(data)
            let moved = fixture.directory.appendingPathComponent("original.partial")
            try FileManager.default.moveItem(at: fixture.path, to: moved)
            try data.write(to: fixture.path) // New inode, but the expected bytes/hash.
            switch ending {
            case "cancel": fixture.cancel()
            case "error": fixture.complete(error: URLError(.networkConnectionLost))
            default: fixture.complete()
            }
            XCTAssertFalse(fixture.observations.events.contains { if case .complete = $0 { return true }; return false }, ending)
            if ending == "cancel" {
                XCTAssertTrue(fixture.observations.completions.isEmpty)
            } else {
                XCTAssertEqual(fixture.observations.completions.count, 1)
                XCTAssertEqual(fixture.observations.completions[0], ending == "error" ? .network : .badSignature)
            }
            XCTAssertEqual(try Data(contentsOf: fixture.path), data)
            XCTAssertEqual(try Data(contentsOf: moved), data)
        }
    }

    func testCancellationNeverRemovesAReplacementDirectoryOrSymlink() throws {
        for directory in [true, false] {
            let data = Data([7, 8, 9])
            let fixture = try Fixture(expected: data)
            fixture.response()
            fixture.append(data)
            let moved = fixture.directory.appendingPathComponent("original.partial")
            try FileManager.default.moveItem(at: fixture.path, to: moved)
            let child: URL
            if directory {
                try FileManager.default.createDirectory(at: fixture.path, withIntermediateDirectories: false)
                child = fixture.path.appendingPathComponent("foreign")
                try data.write(to: child)
            } else {
                child = moved
                try FileManager.default.createSymbolicLink(at: fixture.path, withDestinationURL: child)
            }
            fixture.cancel()
            XCTAssertTrue(fixture.observations.completions.isEmpty)
            XCTAssertTrue(FileManager.default.fileExists(atPath: fixture.path.path))
            XCTAssertEqual(try Data(contentsOf: child), data)
        }
    }

    func testInsecureOrCredentialBearingRedirectIsRejected() throws {
        for target in ["http://download.invalid/model", "https://user:secret@download.invalid/model"] {
            let fixture = try Fixture(expected: Data([1]))
            let response = HTTPURLResponse(url: fixture.url, statusCode: 302, httpVersion: "HTTP/1.1", headerFields: nil)!
            fixture.operation.queue.sync {
                fixture.operation.urlSession(fixture.session, task: fixture.task, willPerformHTTPRedirection: response, newRequest: URLRequest(url: URL(string: target)!), completionHandler: { XCTAssertNil($0) })
            }
            fixture.assertFailure(.network)
        }
    }

    func testPublicPreflightRefusesDirectConnectionUnderBlockedPolicy() throws {
        let network = GGNetwork()
        network.isDirectConnectionAllowedProvider = { false }
        let path = FileManager.default.temporaryDirectory.appendingPathComponent("GGNetworkDownloadTests-\(UUID().uuidString).partial")
        var errors: [GGNetworkError] = []
        let disposable = network.download(url: URL(string: "https://download.invalid/model")!, to: path, expectedBytes: 1, sha256: String(repeating: "0", count: 64)).start(next: { _ in XCTFail("unexpected event") }, error: { errors.append($0) })
        disposable.dispose()
        XCTAssertEqual(errors, [.network])
        XCTAssertFalse(FileManager.default.fileExists(atPath: path.path))
    }
}

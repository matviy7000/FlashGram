import CoreMedia
import Foundation
import Postbox
import SwiftSignalKit
import TelegramCore
import XCTest
@testable import UniversalMediaPlayer

private final class WorkerContextWitness {
    private let lock = NSLock()
    private weak var context: FFMpegMediaFrameSourceContext?

    func record(_ context: FFMpegMediaFrameSourceContext) {
        self.lock.lock()
        self.context = context
        self.lock.unlock()
    }

    var isAlive: Bool {
        self.lock.lock()
        defer { self.lock.unlock() }
        return self.context != nil
    }
}

/// Real disposable Postbox, FFmpeg demux/decode worker and global file leases.
/// Only audio-session activation is replaced; no network or account login is used.
final class FFMpegMediaFrameSourceLifecycleTests: XCTestCase {
    private var directory: URL!
    private var fileURL: URL!
    private var postbox: Postbox?
    private var reference: MediaResourceReference!
    private let pendingWork = DispatchGroup()
    private var cancelWork: (() -> Void)?

    override func setUpWithError() throws {
        try super.setUpWithError()
        initializeAccountManagement()
        self.directory = FileManager.default.temporaryDirectory.appendingPathComponent("FFMpegLifecycle-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: self.directory, withIntermediateDirectories: true)
        let bundle = Bundle(for: FFMpegMediaFrameSourceLifecycleTests.self)
        let fixture = try XCTUnwrap(bundle.url(forResource: "offline-stereo", withExtension: "wav")
            ?? bundle.url(forResource: "offline-stereo", withExtension: "wav", subdirectory: "Fixtures"))
        self.fileURL = self.directory.appendingPathComponent("offline.audio")
        try FileManager.default.copyItem(at: fixture, to: self.fileURL)
        self.reference = .standalone(resource: LocalFileReferenceMediaResource(localFilePath: self.fileURL.path, randomId: 1))

        let opened = self.expectation(description: "disposable Postbox opened")
        let parameters = ValueBoxEncryptionParameters(forceEncryptionIfNoSet: true,
            key: ValueBoxEncryptionParameters.Key(data: Data(repeating: 0x31, count: 32))!,
            salt: ValueBoxEncryptionParameters.Salt(data: Data(repeating: 0x32, count: 16))!)
        let disposable = (openPostbox(basePath: self.directory.appendingPathComponent("postbox").path,
            seedConfiguration: telegramPostboxSeedConfiguration, encryptionParameters: parameters,
            timestampForAbsoluteTimeBasedOperations: 1, isMainProcess: false, isTemporary: true,
            isReadOnly: false, useCopy: false, useCaches: false, removeDatabaseOnError: false)
            |> filter { result in
                if case .upgrading = result { return false }
                return true
            }
            |> take(1)
            |> deliverOnMainQueue).start(next: { result in
                if case let .postbox(postbox) = result { self.postbox = postbox }
                opened.fulfill()
            })
        defer { disposable.dispose() }
        self.wait(for: [opened], timeout: 10.0)
        let _ = try XCTUnwrap(self.postbox, "Failed to open the test database")
    }

    override func tearDownWithError() throws {
        let cancelWork = self.cancelWork
        self.cancelWork = nil
        cancelWork?()
        let workFinished = self.pendingWork.wait(timeout: .now() + 10.0) == .success
        let dataQueue = self.postbox?.mediaBox.dataQueue
        self.postbox = nil
        // QueueLocalObject releases the database on the Postbox queue.
        Postbox.sharedQueue.sync {}
        dataQueue?.sync {}
        self.reference = nil
        try super.tearDownWithError()
        defer {
            self.directory = nil
            self.fileURL = nil
        }
        if workFinished {
            if let directory = self.directory { try FileManager.default.removeItem(at: directory) }
        } else {
            XCTFail("Test work did not terminate; preserving its scratch directory rather than deleting live files")
        }
    }

    private func makeSource(queue: Queue, explicitPath: Bool = true) -> FFMpegMediaFrameSource {
        return FFMpegMediaFrameSource(queue: queue, postbox: self.postbox!, userLocation: .other,
            userContentType: .audio, resourceReference: self.reference,
            tempFilePath: explicitPath ? self.fileURL.path : nil, limitedFileRange: nil,
            streamable: false, isSeekable: true, video: false, preferSoftwareDecoding: true,
            fetchAutomatically: false)
    }

    private func remove(path: String, reserved: XCTestExpectation, finished: XCTestExpectation, action: @escaping () throws -> Void) {
        let pendingWork = self.pendingWork
        pendingWork.enter()
        DispatchQueue.global().async {
            defer {
                finished.fulfill()
                pendingWork.leave()
            }
            do { try MediaPlayerResourceFile.remove(path: path, onReserved: { reserved.fulfill() }, action: action) }
            catch { XCTFail("Removal failed: \(error)") }
        }
    }

    func testStopWaitsForWorkerCleanupWhileSeekBuffersRetainTheSource() throws {
        let queue = Queue()
        var source: FFMpegMediaFrameSource!
        var result: MediaFrameSourceSeekResult?
        var subscription: Disposable?
        let gate = DispatchSemaphore(value: 0)
        let pendingWork = self.pendingWork
        self.cancelWork = {
            gate.signal()
            queue.sync {
                if let current = source {
                    pendingWork.enter()
                    current.stop { pendingWork.leave() }
                }
                subscription?.dispose()
                subscription = nil
                result = nil
                source = nil
            }
        }
        let sought = self.expectation(description: "real audio stream sought")
        queue.sync {
            source = self.makeSource(queue: queue)
            subscription = source.seek(timestamp: 0.0).start(next: { value in
                value.with { result = $0; sought.fulfill() }
            }, error: { _ in XCTFail("Real fixture seek failed"); sought.fulfill() })
        }
        self.wait(for: [sought], timeout: 5.0)
        var audioDuration: Double?
        queue.sync {
            audioDuration = result?.buffers.audioBuffer.map { CMTimeGetSeconds($0.duration) }
        }
        XCTAssertGreaterThan(try XCTUnwrap(audioDuration), 1.0)

        let workerContext = WorkerContextWitness()
        let blocked = self.expectation(description: "initialized FFmpeg worker blocked")
        queue.sync {
            source.performWithContext { context in
                workerContext.record(context)
                XCTAssertNotNil(context.contextInfo()?.audioStream)
                blocked.fulfill()
                XCTAssertEqual(gate.wait(timeout: .now() + 30.0), .success)
            }
        }
        self.wait(for: [blocked], timeout: 5.0)
        let reserved = self.expectation(description: "file removal reserved")
        let removed = self.expectation(description: "file removed after worker cleanup")
        let path = self.fileURL.path
        self.remove(path: path, reserved: reserved, finished: removed) {
            XCTAssertFalse(workerContext.isAlive, "Worker context must be destroyed before releasing its lease")
            try FileManager.default.removeItem(atPath: path)
        }
        self.wait(for: [reserved], timeout: 5.0)
        let stopped = self.expectation(description: "both terminal acknowledgements")
        stopped.expectedFulfillmentCount = 2
        var acknowledgements = 0
        queue.sync {
            for _ in 0 ..< 2 {
                source.stop {
                    XCTAssertTrue(queue.isCurrent())
                    XCTAssertFalse(workerContext.isAlive)
                    acknowledgements += 1
                    stopped.fulfill()
                }
            }
            XCTAssertEqual(acknowledgements, 0)
            XCTAssertTrue(FileManager.default.fileExists(atPath: path))
            XCTAssertNil(MediaPlayerResourceFile.acquire(path: path))
        }
        gate.signal()
        self.wait(for: [stopped, removed], timeout: 5.0)
        queue.sync {
            XCTAssertNotNil(result?.buffers.audioBuffer, "Retaining a seek result must not retain the worker's reads")
            source.stop { acknowledgements += 1 }
            XCTAssertEqual(acknowledgements, 3)
        }
    }

    func testSourceDeinitCancelsInitializedWorkerBeforeFileRemoval() {
        let queue = Queue()
        var source: FFMpegMediaFrameSource!
        let workerContext = WorkerContextWitness()
        let blocked = self.expectation(description: "demuxer initialized before source deinit")
        let gate = DispatchSemaphore(value: 0)
        let pendingWork = self.pendingWork
        self.cancelWork = {
            gate.signal()
            queue.sync {
                if let current = source {
                    pendingWork.enter()
                    current.stop { pendingWork.leave() }
                }
                source = nil
            }
        }
        let postbox = self.postbox!
        let reference = self.reference!
        let path = self.fileURL.path
        queue.sync {
            source = self.makeSource(queue: queue)
            source.performWithContext { context in
                context.initializeState(postbox: postbox, userLocation: .other, resourceReference: reference,
                    tempFilePath: path, limitedFileRange: nil, streamable: false, isSeekable: true,
                    video: false, preferSoftwareDecoding: true, fetchAutomatically: false,
                    maximumFetchSize: nil, storeAfterDownload: nil, isAudioVideoMessage: false)
                XCTAssertNotNil(context.contextInfo()?.audioStream)
                XCTAssertFalse(context.takeFrames(until: 0.1, types: [.audio]).frames.isEmpty)
                workerContext.record(context)
                blocked.fulfill()
                XCTAssertEqual(gate.wait(timeout: .now() + 30.0), .success)
            }
        }
        self.wait(for: [blocked], timeout: 5.0)
        let reserved = self.expectation(description: "deinit removal reserved")
        let removed = self.expectation(description: "deinit worker released file")
        self.remove(path: path, reserved: reserved, finished: removed) {
            XCTAssertFalse(workerContext.isAlive)
            try FileManager.default.removeItem(atPath: path)
        }
        self.wait(for: [reserved], timeout: 5.0)
        queue.sync {
            weak let weakSource = source
            source = nil // No explicit stop and no seek-result/disposable ownership.
            XCTAssertNil(weakSource)
            XCTAssertTrue(workerContext.isAlive)
            XCTAssertTrue(FileManager.default.fileExists(atPath: path))
            XCTAssertNil(MediaPlayerResourceFile.acquire(path: path))
        }
        gate.signal()
        self.wait(for: [removed], timeout: 5.0)
    }

    func testRemovalReservationRejectsExplicitAndReferencePathsDespiteCachedCopy() throws {
        let path = self.fileURL.path
        let fixtureData = try Data(contentsOf: self.fileURL)
        self.postbox!.mediaBox.storeResourceData(self.reference.resource.id, data: fixtureData, synchronous: true)
        let cachedPath = try XCTUnwrap(self.postbox!.mediaBox.completedResourcePath(self.reference.resource))
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: cachedPath)), fixtureData)
        let queue = Queue()
        let reserved = self.expectation(description: "path reserved without readers")
        let finished = self.expectation(description: "reservation released")
        let gate = DispatchSemaphore(value: 0)
        var sources: [FFMpegMediaFrameSource] = []
        let pendingWork = self.pendingWork
        self.cancelWork = {
            gate.signal()
            queue.sync {
                for source in sources {
                    pendingWork.enter()
                    source.stop { pendingWork.leave() }
                }
                sources = []
            }
        }
        self.remove(path: path, reserved: reserved, finished: finished) {
            XCTAssertEqual(gate.wait(timeout: .now() + 30.0), .success)
        }
        self.wait(for: [reserved], timeout: 5.0)
        let stopped = self.expectation(description: "rejected workers still shut down")
        stopped.expectedFulfillmentCount = 2
        queue.sync {
            for explicitPath in [true, false] {
                let source = self.makeSource(queue: queue, explicitPath: explicitPath)
                sources.append(source)
                var failures = 0
                let disposable = source.seek(timestamp: 0.0).start(next: { _ in
                    XCTFail("Reserved local path must not decode through MediaBox")
                }, error: { _ in failures += 1 })
                XCTAssertEqual(failures, 1)
                source.performWithContext { _ in XCTFail("Reserved local path must not start IO") }
                source.stop { stopped.fulfill() }
                disposable.dispose()
            }
        }
        self.wait(for: [stopped], timeout: 5.0)
        XCTAssertTrue(FileManager.default.fileExists(atPath: path))
        gate.signal()
        self.wait(for: [finished], timeout: 5.0)
    }

    func testPublicPlayerDeinitWaitsForDelayedRendererHolderBeforeRemoval() throws {
        let session = LifecycleAudioSession()
        var player: MediaPlayer? = MediaPlayer(audioSessionManager: session, postbox: self.postbox!,
            userLocation: .other, userContentType: .audio, resourceReference: self.reference,
            streamable: .none, video: false, preferSoftwareDecoding: true, enableSound: true,
            fetchAutomatically: false)
        var subscription: Disposable?
        let pendingWork = self.pendingWork
        self.cancelWork = {
            subscription?.dispose()
            subscription = nil
            audioPlayerRendererQueue.sync { session.finishAllHolders() }
            if let current = player {
                pendingWork.enter()
                current.stop { pendingWork.leave() }
            }
            player = nil
        }
        let loaded = self.expectation(description: "public player loaded the real fixture")
        subscription = (player!.status
            |> filter { $0.status == .paused && $0.duration > 1.0 }
            |> take(1)
            |> deliverOnMainQueue).start(next: { _ in loaded.fulfill() })
        player!.seek(timestamp: 0.0, play: false)
        self.wait(for: [loaded], timeout: 5.0)
        var firstHolder: LifecycleSessionHolder?
        audioPlayerRendererQueue.sync {
            firstHolder = session.holders.first
            XCTAssertEqual(session.holders.count, 1)
        }
        let holder = try XCTUnwrap(firstHolder)
        let reserved = self.expectation(description: "player removal reserved")
        let removed = self.expectation(description: "player deinit completed terminal teardown")
        let path = self.fileURL.path
        let removalStarted = Atomic<Bool>(value: false)
        self.remove(path: path, reserved: reserved, finished: removed) {
            let _ = removalStarted.swap(true)
            try FileManager.default.removeItem(atPath: path)
        }
        self.wait(for: [reserved], timeout: 5.0)
        let disposing = self.expectation(description: "renderer requested holder detachment")
        audioPlayerRendererQueue.sync { holder.onDispose = { disposing.fulfill() } }
        weak let weakPlayer = player
        player = nil
        self.wait(for: [disposing], timeout: 5.0)
        XCTAssertNil(weakPlayer, "The public wrapper must not stay alive to finish terminal cleanup")
        XCTAssertFalse(removalStarted.with { $0 })
        XCTAssertTrue(FileManager.default.fileExists(atPath: path))
        XCTAssertNil(MediaPlayerResourceFile.acquire(path: path))
        audioPlayerRendererQueue.sync {
            holder.onDispose = nil
            holder.finish()
        }
        self.wait(for: [removed], timeout: 5.0)
        XCTAssertTrue(removalStarted.with { $0 })
    }
}

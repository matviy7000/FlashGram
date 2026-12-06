import Foundation
import XCTest

final class GGVoiceCaptionLifetimeTests: XCTestCase {
    func testDisposalBeforeInstallationPreventsLateInstallAndCleansOnce() {
        var cleanups = 0
        let lifetime = GGVoiceCaptionLifetime(cleanup: { cleanups += 1 })
        lifetime.finish(applied: false)
        XCTAssertFalse(lifetime.isActive)
        lifetime.finish(applied: false)
        lifetime.finish(applied: true)
        XCTAssertEqual(cleanups, 1)
    }

    func testSuccessfulEditSurvivesSynchronousDisposalAndDeinit() {
        var lifetime: GGVoiceCaptionLifetime? = GGVoiceCaptionLifetime(cleanup: { XCTFail("removed an applied mark") })
        lifetime?.finish(applied: true)
        XCTAssertFalse(lifetime?.isActive ?? true)
        lifetime?.finish(applied: false)
        lifetime = nil
    }

    func testAbandonedRequestCleansOnDeinit() {
        var cleanups = 0
        var lifetime: GGVoiceCaptionLifetime? = GGVoiceCaptionLifetime(cleanup: { cleanups += 1 })
        XCTAssertTrue(lifetime?.isActive ?? false)
        lifetime = nil
        XCTAssertEqual(cleanups, 1)
    }

    func testCleanupCanReenterAndObservesInactiveState() {
        var lifetime: GGVoiceCaptionLifetime?
        var cleanups = 0
        lifetime = GGVoiceCaptionLifetime(cleanup: {
            XCTAssertFalse(lifetime?.isActive ?? true)
            cleanups += 1
            lifetime?.finish(applied: false)
        })
        lifetime?.finish(applied: false)
        XCTAssertEqual(cleanups, 1)
    }

    func testConcurrentDisposalCleansExactlyOnce() {
        let lock = NSLock()
        var cleanups = 0
        let lifetime = GGVoiceCaptionLifetime(cleanup: {
            lock.lock()
            cleanups += 1
            lock.unlock()
        })
        DispatchQueue.concurrentPerform(iterations: 64) { _ in lifetime.finish(applied: false) }
        XCTAssertEqual(cleanups, 1)
        XCTAssertFalse(lifetime.isActive)
    }
}

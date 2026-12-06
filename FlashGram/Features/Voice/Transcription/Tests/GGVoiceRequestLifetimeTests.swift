import Foundation
import XCTest

final class GGVoiceRequestLifetimeTests: XCTestCase {
    func testCancelIsOwnerScopedAndMarksInactiveBeforeCallback() {
        let owner = NSObject()
        let otherOwner = NSObject()
        var calls = 0
        var request: GGVoiceRequestLifetime?
        request = GGVoiceRequestLifetime(owner: owner, onCancel: {
            XCTAssertFalse(request?.isActive ?? true)
            calls += 1
            GGVoiceRequestLifetime.cancel(owner: owner) // Reentrant: no lock is held around user code.
        })
        let other = GGVoiceRequestLifetime(owner: otherOwner, onCancel: { XCTFail("another chat was cancelled") })
        GGVoiceRequestLifetime.cancel(owner: owner)
        GGVoiceRequestLifetime.cancel(owner: owner)
        request?.cancel()
        XCTAssertEqual(calls, 1)
        XCTAssertTrue(other.isActive)
        other.finish()
    }

    func testFinishIsSilentAndCannotLaterCancel() {
        let owner = NSObject()
        let request = GGVoiceRequestLifetime(owner: owner, onCancel: { XCTFail("finished request notified cancellation") })
        request.finish()
        request.cancel()
        GGVoiceRequestLifetime.cancel(owner: owner)
        XCTAssertFalse(request.isActive)
    }

    func testRegistryDoesNotRetainRequestOrOwner() {
        var owner: NSObject? = NSObject()
        weak var weakOwner = owner
        var request: GGVoiceRequestLifetime? = GGVoiceRequestLifetime(owner: owner, onCancel: {})
        weak var weakRequest = request
        owner = nil
        XCTAssertNil(weakOwner)
        request = nil
        XCTAssertNil(weakRequest)
    }

    func testConcurrentCancellationCallsExactlyOnce() {
        let owner = NSObject()
        let lock = NSLock()
        var calls = 0
        let request = GGVoiceRequestLifetime(owner: owner, onCancel: {
            lock.lock()
            calls += 1
            lock.unlock()
        })
        DispatchQueue.concurrentPerform(iterations: 64) { _ in
            GGVoiceRequestLifetime.cancel(owner: owner)
            request.cancel()
        }
        XCTAssertEqual(calls, 1)
        XCTAssertFalse(request.isActive)
    }
}

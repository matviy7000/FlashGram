import Foundation
import XCTest

final class GGDownloadCompletionGateTests: XCTestCase {
    func testCancellationWinsBeforeHandover() {
        let gate = GGDownloadCompletionGate()
        gate.cancel()
        XCTAssertTrue(gate.isCancelled)
        XCTAssertFalse(gate.tryComplete())
        gate.cancel()
        XCTAssertFalse(gate.tryComplete())
    }

    func testHandoverCannotBeRevokedByDisposal() {
        let gate = GGDownloadCompletionGate()
        XCTAssertTrue(gate.tryComplete())
        gate.cancel()
        XCTAssertFalse(gate.isCancelled)
        XCTAssertFalse(gate.tryComplete())
    }

    func testConcurrentHandoverHasExactlyOneWinner() {
        let gate = GGDownloadCompletionGate()
        let lock = NSLock()
        var wins = 0
        DispatchQueue.concurrentPerform(iterations: 64) { _ in
            if gate.tryComplete() {
                lock.lock()
                wins += 1
                lock.unlock()
            }
        }
        XCTAssertEqual(wins, 1)
        XCTAssertFalse(gate.isCancelled)
    }

    func testConcurrentCancellationAndHandoverAgreeOnOwner() {
        for _ in 0 ..< 64 {
            let gate = GGDownloadCompletionGate()
            let lock = NSLock()
            var wins = 0
            DispatchQueue.concurrentPerform(iterations: 16) { index in
                if index.isMultiple(of: 2) {
                    gate.cancel()
                } else if gate.tryComplete() {
                    lock.lock()
                    wins += 1
                    lock.unlock()
                }
            }
            XCTAssertEqual(wins, gate.isCancelled ? 0 : 1)
            XCTAssertFalse(gate.tryComplete())
        }
    }
}

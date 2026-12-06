import Foundation
import XCTest

final class GGMusicFileLeaseTests: XCTestCase {
    func testCancellationIsTerminalAndDoesNotRunCommit() {
        let lease = GGMusicFileLease()
        XCTAssertTrue(lease.isActive)
        lease.cancel()
        lease.cancel()
        XCTAssertFalse(lease.isActive)
        XCTAssertFalse(lease.commit { XCTFail("cancelled lease committed") })
    }

    func testCommitBeforeCancellationCanPublishButLaterCommitCannot() {
        let lease = GGMusicFileLease()
        var commits = 0
        XCTAssertTrue(lease.commit { commits += 1 })
        lease.cancel()
        XCTAssertFalse(lease.commit { commits += 1 })
        XCTAssertEqual(commits, 1)
    }

    func testThrowingCommitReleasesLock() {
        enum Failure: Error { case expected }
        let lease = GGMusicFileLease()
        XCTAssertThrowsError(try lease.commit { throw Failure.expected })
        XCTAssertTrue(lease.commit {})
        lease.cancel()
        XCTAssertFalse(lease.isActive)
    }

    func testCancellationWaitsForAnAlreadyEnteredCommit() {
        let lease = GGMusicFileLease()
        let entered = DispatchSemaphore(value: 0)
        let release = DispatchSemaphore(value: 0)
        let published = expectation(description: "commit returned")
        let cancelled = expectation(description: "cancellation returned")
        DispatchQueue.global().async {
            XCTAssertTrue(lease.commit {
                entered.signal()
                XCTAssertEqual(release.wait(timeout: .now() + 5), .success)
            })
            published.fulfill()
        }
        XCTAssertEqual(entered.wait(timeout: .now() + 5), .success)
        DispatchQueue.global().async { lease.cancel(); cancelled.fulfill() }
        release.signal()
        wait(for: [published, cancelled], timeout: 5)
        XCTAssertFalse(lease.commit { XCTFail("lease revived") })
    }
}

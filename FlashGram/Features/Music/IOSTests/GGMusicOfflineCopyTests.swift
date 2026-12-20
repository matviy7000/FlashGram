import Foundation
import XCTest
@testable import GGMusic

final class GGMusicOfflineCopyTests: GGMusicTestCase {
    private func scratch(_ body: (URL, URL) throws -> Void) throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("GGMusicTests-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("source")
        try Data([1, 2, 3, 4]).write(to: source)
        try body(root.appendingPathComponent("offline", isDirectory: true), source)
    }

    func testCopyIsSnapshotBoundAtomicAndExcludedFromBackup() throws {
        try ggMusicOnMain {
            try self.scratch { directory, source in
                let track = GGMusicFixtures.track()
                XCTAssertTrue(GGMusicDownloads.copy(path: source.path, track: track, directory: directory, lease: GGMusicFileLease()))
                let destination = directory.appendingPathComponent(GGMusicLibrary.offlineFileName(track))
                XCTAssertEqual(try Data(contentsOf: destination), Data([1, 2, 3, 4]))
                XCTAssertTrue(GGMusicLibrary.isOffline(track, directory: directory))
                XCTAssertEqual(try directory.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup, true)
                XCTAssertEqual(try destination.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup, true)
                XCTAssertFalse(try FileManager.default.contentsOfDirectory(atPath: directory.path).contains { $0.hasSuffix(".partial") })
                let changed = try GGMusicFixtures.changed(track, ["title": "same UUID, different snapshot"])
                XCTAssertFalse(GGMusicLibrary.isOffline(changed, directory: directory))
            }
        }
    }

    func testCancellationAndInvalidSizeNeverPublishOrLeavePartials() throws {
        try ggMusicOnMain {
            try self.scratch { directory, source in
                let track = GGMusicFixtures.track()
                let lease = GGMusicFileLease()
                lease.cancel()
                XCTAssertFalse(GGMusicDownloads.copy(path: source.path, track: track, directory: directory, lease: lease))
                XCTAssertFalse(FileManager.default.fileExists(atPath: directory.path))
                try Data([1]).write(to: source)
                XCTAssertFalse(GGMusicDownloads.copy(path: source.path, track: track, directory: directory, lease: GGMusicFileLease()))
                XCTAssertFalse(GGMusicLibrary.isOffline(track, directory: directory))
                XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: directory.path), [])
            }
        }
    }

    func testOfflineCoverSurvivesReadAndCannotBelongToAnotherSnapshot() throws {
        try ggMusicOnMain {
            try self.scratch { directory, source in
                let track = GGMusicFixtures.track()
                XCTAssertTrue(GGMusicDownloads.copy(path: source.path, track: track, directory: directory, lease: GGMusicFileLease()))
                let audio = directory.appendingPathComponent(GGMusicLibrary.offlineFileName(track))
                let cover = Data([0xff, 0xd8, 1, 2, 0xff, 0xd9])
                XCTAssertTrue(GGMusicOfflineArtwork.write(cover, forAudio: audio))
                XCTAssertEqual(GGMusicOfflineArtwork.read(forAudio: audio), cover)
                let changed = try GGMusicFixtures.changed(track, ["title": "edited recording"])
                let otherAudio = directory.appendingPathComponent(GGMusicLibrary.offlineFileName(changed))
                XCTAssertNil(GGMusicOfflineArtwork.read(forAudio: otherAudio))
                let cancelled = GGMusicFileLease()
                cancelled.cancel()
                XCTAssertFalse(GGMusicOfflineArtwork.write(Data([0]), forAudio: audio, lease: cancelled))
                XCTAssertEqual(GGMusicOfflineArtwork.read(forAudio: audio), cover)
                try FileManager.default.removeItem(at: audio)
                XCTAssertNil(GGMusicOfflineArtwork.read(forAudio: audio))
                XCTAssertFalse(GGMusicOfflineArtwork.write(cover, forAudio: audio))
                GGMusicOfflineArtwork.remove(forAudio: audio)
                XCTAssertFalse(GGMusicOfflineArtwork.hasCover(forAudio: audio))
            }
        }
    }

    func testCopyReusesOnlyMatchingValidSnapshotAndRepairsOwnedInvalidCopy() throws {
        try ggMusicOnMain {
            try self.scratch { directory, source in
                let track = GGMusicFixtures.track()
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                let destination = directory.appendingPathComponent(GGMusicLibrary.offlineFileName(track))
                try Data([0]).write(to: destination)
                XCTAssertFalse(GGMusicLibrary.isOffline(track, directory: directory))
                XCTAssertTrue(GGMusicDownloads.copy(path: source.path, track: track, directory: directory, lease: GGMusicFileLease()))
                try FileManager.default.removeItem(at: source)
                XCTAssertTrue(GGMusicDownloads.copy(path: source.path, track: track, directory: directory, lease: GGMusicFileLease()))
                let changed = try GGMusicFixtures.changed(track, ["title": "different snapshot"])
                XCTAssertFalse(GGMusicDownloads.copy(path: source.path, track: changed, directory: directory, lease: GGMusicFileLease()))
                XCTAssertTrue(GGMusicLibrary.isOffline(track, directory: directory))
            }
        }
    }

    func testSymlinkDestinationIsNotOfflineAndReplacementDoesNotTouchItsTarget() throws {
        try ggMusicOnMain {
            try self.scratch { directory, source in
                let track = GGMusicFixtures.track()
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                let destination = directory.appendingPathComponent(GGMusicLibrary.offlineFileName(track))
                try FileManager.default.createSymbolicLink(at: destination, withDestinationURL: source)
                XCTAssertFalse(GGMusicLibrary.isOffline(track, directory: directory))
                XCTAssertTrue(GGMusicDownloads.copy(path: source.path, track: track, directory: directory, lease: GGMusicFileLease()))
                XCTAssertEqual(try Data(contentsOf: source), Data([1, 2, 3, 4]))
                XCTAssertTrue(GGMusicLibrary.isOffline(track, directory: directory))
            }
        }
    }
}

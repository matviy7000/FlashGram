import CryptoKit
import Darwin
import Foundation
import XCTest

final class GGFileIntegrityTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        self.directory = FileManager.default.temporaryDirectory.appendingPathComponent("GGFileIntegrityTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: self.directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: self.directory)
    }

    private func digest(_ data: Data) -> String {
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private func file(_ data: Data) throws -> URL {
        let path = self.directory.appendingPathComponent(UUID().uuidString)
        try data.write(to: path)
        return path
    }

    func testStreamsSeveralChunksAndAcceptsUppercaseDigest() throws {
        let data = Data(repeating: 0x71, count: 600 * 1024)
        let path = try self.file(data)
        XCTAssertTrue(GGFileIntegrity.verify(path, expectedBytes: Int64(data.count), sha256: self.digest(data).uppercased()))
    }

    func testRejectsWrongLengthDigestAndMalformedHash() throws {
        let data = Data([1, 2, 3])
        let path = try self.file(data)
        for size in [Int64(-1), 0, 2, 4] {
            XCTAssertFalse(GGFileIntegrity.verify(path, expectedBytes: size, sha256: self.digest(data)))
        }
        for hash in ["", String(repeating: "0", count: 63), String(repeating: "g", count: 64), String(repeating: "０", count: 64), self.digest(Data([4]))] {
            XCTAssertFalse(GGFileIntegrity.verify(path, expectedBytes: 3, sha256: hash))
        }
    }

    func testRejectsSymlinkDirectoryFIFOAndMissingFileWithoutBlocking() throws {
        let data = Data([1])
        let path = try self.file(data)
        let link = self.directory.appendingPathComponent("symlink")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: path)
        let fifo = self.directory.appendingPathComponent("fifo")
        XCTAssertEqual(mkfifo(fifo.path, mode_t(0o600)), 0)
        for candidate in [link, fifo, self.directory!, self.directory.appendingPathComponent("missing")] {
            XCTAssertFalse(GGFileIntegrity.verify(candidate, expectedBytes: 1, sha256: self.digest(data)))
        }
        XCTAssertFalse(GGFileIntegrity.verify(URL(string: "https://download.invalid/model")!, expectedBytes: 1, sha256: self.digest(data)))
        XCTAssertEqual(try Data(contentsOf: path), data)
    }

    func testCancellationBeforeDuringAndAfterHashing() throws {
        let data = Data([1])
        let path = try self.file(data)
        for cancelAt in [1, 2, 3, 4] {
            var checks = 0
            XCTAssertFalse(GGFileIntegrity.verify(path, expectedBytes: 1, sha256: self.digest(data), isCancelled: {
                checks += 1
                return checks >= cancelAt
            }))
        }
        XCTAssertEqual(try Data(contentsOf: path), data)
    }

    func testRejectsInPlaceMutationOfAnAlreadyHashedChunk() throws {
        let data = Data(repeating: 1, count: 600 * 1024)
        let path = try self.file(data)
        var checks = 0
        let valid = GGFileIntegrity.verify(path, expectedBytes: Int64(data.count), sha256: self.digest(data), isCancelled: {
            checks += 1
            if checks == 3 {
                do {
                    let handle = try FileHandle(forWritingTo: path)
                    defer { try? handle.close() }
                    try handle.write(contentsOf: Data([2]))
                    try handle.synchronize()
                } catch { XCTFail("fixture mutation failed: \(error)") }
            }
            return false
        })
        XCTAssertFalse(valid)
    }

    func testRejectsPathReplacementEvenWithIdenticalContents() throws {
        let data = Data(repeating: 1, count: 600 * 1024)
        let path = try self.file(data)
        let replacement = try self.file(data)
        var checks = 0
        let valid = GGFileIntegrity.verify(path, expectedBytes: Int64(data.count), sha256: self.digest(data), isCancelled: {
            checks += 1
            if checks == 3 { XCTAssertEqual(rename(replacement.path, path.path), 0) }
            return false
        })
        XCTAssertFalse(valid)
        XCTAssertEqual(try Data(contentsOf: path), data)
    }

    func testBorrowedDownloadDescriptorIsRewoundAndNotClosedByVerification() throws {
        let data = Data(repeating: 0x71, count: 600 * 1024)
        let path = try self.file(Data())
        let handle = try FileHandle(forUpdating: path)
        defer { try? handle.close() }
        try handle.write(contentsOf: data)
        try handle.synchronize()
        let identity = try XCTUnwrap(GGFileIdentity(fileDescriptor: handle.fileDescriptor))
        XCTAssertTrue(GGFileIntegrity.verify(path, handle: handle, expectedBytes: Int64(data.count), sha256: self.digest(data), isCancelled: { false }))
        XCTAssertTrue(identity.matches(path))
        try handle.seek(toOffset: 0)
        XCTAssertEqual(try handle.read(upToCount: 3), data.prefix(3))
    }

    func testFinalCancellationCallbackCannotReplacePathOrMutateHashedBytes() throws {
        for replacePath in [true, false] {
            let data = Data([1, 2, 3])
            let path = try self.file(data)
            let replacement = try self.file(data)
            var checks = 0
            XCTAssertFalse(GGFileIntegrity.verify(path, expectedBytes: 3, sha256: self.digest(data), isCancelled: {
                checks += 1
                // Public preflight, one chunk, EOF, then the final callback.
                if checks == 4 {
                    if replacePath {
                        XCTAssertEqual(rename(replacement.path, path.path), 0)
                    } else {
                        do {
                            let writer = try FileHandle(forWritingTo: path)
                            defer { try? writer.close() }
                            try writer.write(contentsOf: Data([9, 8, 7, 6]))
                            try writer.synchronize()
                        } catch { XCTFail("fixture mutation failed: \(error)") }
                    }
                }
                return false // Still allowed: the final stat/identity must catch the change.
            }))
            XCTAssertEqual(checks, 4)
            XCTAssertEqual(try Data(contentsOf: path), replacePath ? data : Data([9, 8, 7, 6]))
        }
    }

    func testBorrowedDescriptorRefusesIdenticalForeignPathInsteadOfReopeningIt() throws {
        let data = Data([1, 2, 3])
        let path = try self.file(data)
        let replacement = try self.file(data)
        let handle = try FileHandle(forUpdating: path)
        defer { try? handle.close() }
        let identity = try XCTUnwrap(GGFileIdentity(fileDescriptor: handle.fileDescriptor))
        XCTAssertEqual(rename(replacement.path, path.path), 0)
        XCTAssertFalse(identity.matches(path))
        XCTAssertFalse(GGFileIntegrity.verify(path, handle: handle, expectedBytes: 3, sha256: self.digest(data), isCancelled: { false }))
        XCTAssertEqual(try Data(contentsOf: path), data)
    }

    func testStaleFileCleanupIsNonrecursiveAndDoesNotFollowLinksOrBlockOnFIFO() throws {
        let data = Data([1, 2, 3])
        let path = try self.file(data)
        let link = self.directory.appendingPathComponent("symlink")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: path)
        let fifo = self.directory.appendingPathComponent("fifo")
        XCTAssertEqual(mkfifo(fifo.path, mode_t(0o600)), 0)
        for candidate in [link, fifo, self.directory!, self.directory.appendingPathComponent("missing")] {
            XCTAssertFalse(GGFileIntegrity.removeRegularFile(candidate))
        }
        XCTAssertEqual(try Data(contentsOf: path), data)
        XCTAssertTrue(GGFileIntegrity.removeRegularFile(path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: path.path))
        XCTAssertNotNil(try FileManager.default.destinationOfSymbolicLink(atPath: link.path))
    }
}

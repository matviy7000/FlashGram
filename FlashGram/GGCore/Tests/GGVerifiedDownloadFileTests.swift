import CryptoKit
import Darwin
import Foundation
import XCTest

final class GGVerifiedDownloadFileTests: XCTestCase {
    private var directory: URL!
    private let data = Data(repeating: 0x71, count: 600 * 1024)

    override func setUpWithError() throws {
        self.directory = FileManager.default.temporaryDirectory.appendingPathComponent("GGVerifiedDownloadFileTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: self.directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: self.directory)
    }

    private func staging(policyAllows: @escaping () -> Bool = { true }) throws -> GGVerifiedDownloadFile {
        let path = self.directory.appendingPathComponent("download.partial")
        try self.data.write(to: path)
        let handle = try FileHandle(forReadingFrom: path)
        let identity = try XCTUnwrap(GGFileIdentity(fileDescriptor: handle.fileDescriptor))
        let hash = SHA256.hash(data: self.data).map { String(format: "%02x", $0) }.joined()
        return GGVerifiedDownloadFile(path: path, handle: handle, identity: identity, expectedBytes: Int64(self.data.count), sha256: hash, policyAllows: policyAllows)
    }

    func testAbandonedHandoverDeletesStagingOnDeinit() throws {
        var file: GGVerifiedDownloadFile? = try self.staging()
        let path = try XCTUnwrap(file).path
        XCTAssertTrue(FileManager.default.fileExists(atPath: path.path))
        file = nil
        XCTAssertFalse(FileManager.default.fileExists(atPath: path.path))
    }

    func testInstallationAtomicallyReplacesInvalidModelAndSurvivesDiscard() throws {
        let file = try self.staging()
        let model = self.directory.appendingPathComponent("model.bin")
        try Data([0]).write(to: model)
        XCTAssertTrue(file.install(to: model))
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path.path))
        file.discard()
        XCTAssertFalse(file.install(to: self.directory.appendingPathComponent("other.bin")))
        XCTAssertEqual(try Data(contentsOf: model), self.data)
    }

    func testDiscardBeforeInstallIsTerminal() throws {
        let file = try self.staging()
        file.discard()
        file.discard()
        let model = self.directory.appendingPathComponent("model.bin")
        XCTAssertFalse(file.install(to: model))
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: model.path))
    }

    func testSameInodeContentMutationDuringQueuedHandoverIsRejected() throws {
        let file = try self.staging()
        let handle = try FileHandle(forWritingTo: file.path)
        try handle.write(contentsOf: Data([0]))
        try handle.close()
        let model = self.directory.appendingPathComponent("model.bin")
        XCTAssertFalse(file.install(to: model))
        XCTAssertFalse(FileManager.default.fileExists(atPath: model.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path.path))
    }

    func testReplacementFileDirectoryAndSymlinkAreNeverInstalledOrDeleted() throws {
        for kind in ["file", "directory", "symlink"] {
            let file = try self.staging()
            let original = self.directory.appendingPathComponent("original-\(kind)")
            try FileManager.default.moveItem(at: file.path, to: original)
            switch kind {
            case "file": try self.data.write(to: file.path)
            case "directory":
                try FileManager.default.createDirectory(at: file.path, withIntermediateDirectories: false)
                try self.data.write(to: file.path.appendingPathComponent("foreign"))
            default: try FileManager.default.createSymbolicLink(at: file.path, withDestinationURL: original)
            }
            XCTAssertFalse(file.install(to: self.directory.appendingPathComponent("model.bin")), kind)
            file.discard()
            XCTAssertTrue(FileManager.default.fileExists(atPath: file.path.path), kind)
            XCTAssertEqual(try Data(contentsOf: original), self.data, kind)
            // Only the test removes the foreign fixture, not the production cleanup.
            try FileManager.default.removeItem(at: file.path)
        }
    }

    func testPolicyRevocationBeforeAndDuringInstallRejectsAndDiscardsStaging() throws {
        for revokeAt in [1, 3, 6] {
            var checks = 0
            let file = try self.staging(policyAllows: {
                checks += 1
                return checks < revokeAt
            })
            XCTAssertFalse(file.install(to: self.directory.appendingPathComponent("model.bin")))
            XCTAssertGreaterThanOrEqual(checks, revokeAt)
            XCTAssertFalse(FileManager.default.fileExists(atPath: file.path.path))
        }
    }

    func testRenameFailurePreservesDestinationDirectoryAndDiscardsOwnedStaging() throws {
        let file = try self.staging()
        let destination = self.directory.appendingPathComponent("model.bin", isDirectory: true)
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: false)
        let child = destination.appendingPathComponent("foreign")
        try self.data.write(to: child)
        XCTAssertFalse(file.install(to: destination))
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path.path))
        XCTAssertEqual(try Data(contentsOf: child), self.data)
    }

    func testFinalPolicyCallbackCannotInstallOrDeleteAReplacement() throws {
        let path = self.directory.appendingPathComponent("download.partial")
        let original = self.directory.appendingPathComponent("original.partial")
        let destination = self.directory.appendingPathComponent("model.bin")
        let existingModel = Data([4, 5, 6])
        try existingModel.write(to: destination)
        var checks = 0
        let file = try self.staging(policyAllows: {
            checks += 1
            // Initial policy, three chunks, EOF, then the final verify policy.
            if checks == 6 {
                do {
                    try FileManager.default.moveItem(at: path, to: original)
                    try self.data.write(to: path)
                } catch { XCTFail("fixture replacement failed: \(error)") }
            }
            return true
        })
        XCTAssertFalse(file.install(to: destination))
        XCTAssertEqual(checks, 6)
        XCTAssertEqual(try Data(contentsOf: destination), existingModel)
        XCTAssertEqual(try Data(contentsOf: path), self.data)
        XCTAssertEqual(try Data(contentsOf: original), self.data)
    }

    func testSamePathOrNonFileDestinationDoesNotConsumeAnExistingModel() throws {
        for samePath in [true, false] {
            let file = try self.staging()
            let destination = samePath ? file.path : URL(string: "https://download.invalid/model")!
            XCTAssertFalse(file.install(to: destination))
            XCTAssertFalse(FileManager.default.fileExists(atPath: file.path.path))
        }
    }
}

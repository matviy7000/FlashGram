import Foundation
import XCTest

final class GGPackageAssetFilesTests: XCTestCase {
    private func read(_ names: [String], from directory: URL, fileBytes: Int = 4, totalBytes: Int = 8) -> [String: Data]? {
        return GGPackageAssetFiles.read(names, from: directory, maximumCount: 2, maximumFileBytes: fileBytes, maximumTotalBytes: totalBytes)
    }

    func testReadsAllFilesAndRefusesPartialOrOversizedPackages() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let first = Data([1, 2, 3, 4])
        try first.write(to: directory.appendingPathComponent("a.png"))
        try Data([5]).write(to: directory.appendingPathComponent("b.png"))
        XCTAssertEqual(self.read(["a.png", "b.png"], from: directory), ["a.png": first, "b.png": Data([5])])
        XCTAssertNil(self.read(["a.png", "missing.png"], from: directory))
        XCTAssertNil(self.read(["a.png"], from: directory, fileBytes: 3))
        XCTAssertNil(self.read(["a.png", "b.png"], from: directory, totalBytes: 4))
        try Data().write(to: directory.appendingPathComponent("empty.png"))
        XCTAssertNil(self.read(["empty.png"], from: directory))
    }

    func testRejectsTraversalCollisionsAndLinks() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let original = directory.appendingPathComponent("a.png")
        try Data([1]).write(to: original)
        XCTAssertNil(self.read(["../a.png"], from: directory))
        XCTAssertNil(self.read(["a.png", "A.png"], from: directory))
        let link = directory.appendingPathComponent("link.png")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: original)
        XCTAssertNil(self.read(["link.png"], from: directory))
        let linkedDirectory = directory.appendingPathComponent("linked", isDirectory: true)
        try FileManager.default.createSymbolicLink(at: linkedDirectory, withDestinationURL: directory)
        XCTAssertNil(self.read(["a.png"], from: linkedDirectory))
    }

    func testTextOnlyPackagesNeedNoAssetsDirectory() {
        let missing = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        XCTAssertEqual(self.read([], from: missing), [:])
        XCTAssertNil(self.read(["a.png"], from: missing))
    }

    func testBoundedLocalReaderChecksLimitsAndFileTypes() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("package.ggbadge")
        // More than one chunk, with a tail, and exactly at the maximum permitted size.
        let data = Data(repeating: 42, count: 64 * 1024 + 3)
        try data.write(to: url)
        XCTAssertEqual(GGPackageAssetFiles.readFile(url, maximumBytes: data.count), .success(data))
        XCTAssertEqual(GGPackageAssetFiles.readFile(url, maximumBytes: data.count - 1), .failure(.tooLarge))
        XCTAssertEqual(GGPackageAssetFiles.readFile(url, maximumBytes: 0), .failure(.unreadable))
        XCTAssertEqual(GGPackageAssetFiles.readFile(url, maximumBytes: Int.max), .failure(.unreadable))
        XCTAssertEqual(GGPackageAssetFiles.readFile(directory, maximumBytes: 4), .failure(.unreadable))
        XCTAssertEqual(GGPackageAssetFiles.readFile(directory.appendingPathComponent("missing"), maximumBytes: 4), .failure(.unreadable))
        let link = directory.appendingPathComponent("link.ggbadge")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: url)
        XCTAssertEqual(GGPackageAssetFiles.readFile(link, maximumBytes: data.count), .failure(.unreadable))
        try Data().write(to: url)
        XCTAssertEqual(GGPackageAssetFiles.readFile(url, maximumBytes: 4), .success(Data()))
    }
}

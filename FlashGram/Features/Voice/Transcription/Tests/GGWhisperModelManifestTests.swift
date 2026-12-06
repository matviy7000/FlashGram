import XCTest

final class GGWhisperModelManifestTests: XCTestCase {
    func testSmallQuantizedManifestIsPinnedAndMultilingual() {
        XCTAssertEqual(GGWhisperModelManifest.fileName, "ggml-small-q5_1.bin")
        XCTAssertEqual(GGWhisperModelManifest.expectedBytes, 190_085_487)
        XCTAssertEqual(GGWhisperModelManifest.sha256, "ae85e4a935d7a567bd102fe55afc16bb595bdb618e11b2fc7591bc08120411bb")
        XCTAssertTrue(GGWhisperModelManifest.downloadURL.path.hasSuffix("/ggml-small-q5_1.bin"))
        XCTAssertFalse(GGWhisperModelManifest.fileName.contains(".en"))
    }

    func testDownloadRequiresExactBytesAndStagingReserve() {
        XCTAssertEqual(GGWhisperModelManifest.requiredFreeBytes, UInt64(GGWhisperModelManifest.expectedBytes) + 67_108_864)
    }
}

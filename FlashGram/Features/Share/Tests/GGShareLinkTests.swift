import Foundation
import XCTest
@testable import GGShareLink

final class GGShareLinkTests: XCTestCase {
    private let key = Data(repeating: 7, count: 32)
    private var folder = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent(UUID().uuidString, isDirectory: true)

    override func setUpWithError() throws {
        try FileManager.default.createDirectory(at: self.folder, withIntermediateDirectories: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: self.folder)
    }

    private func transfer(_ sender: GGShareSender, key: Data) -> (received: Result<[GGShareReceiver.Item], Error>?, sent: Bool?) {
        var received: Result<[GGShareReceiver.Item], Error>?
        var sent: Bool?
        let ended = self.expectation(description: "both sides")
        ended.expectedFulfillmentCount = 2
        var receiver: GGShareReceiver?
        sender.start(started: { port in
            guard let port else { ended.fulfill(); return }
            let url = GGShareLink.url(id: sender.id, port: port)!
            let parsed = GGShareLink.parse(url)!
            receiver = GGShareReceiver(id: parsed.id, port: parsed.port, key: key, directory: self.folder.appendingPathComponent("in", isDirectory: true))
            receiver?.start { result in
                received = result
                if case .failure = result { sender.cancel() }
                ended.fulfill()
            }
        }, finished: { success in
            sent = success
            ended.fulfill()
        })
        self.wait(for: [ended], timeout: 20.0)
        return (received, sent)
    }

    func testFilesTextAndLinksArriveInOrder() throws {
        let big = Data((0 ..< 5_300_000).map { UInt8(truncatingIfNeeded: $0 &* 31) })
        let first = self.folder.appendingPathComponent("a.bin"), second = self.folder.appendingPathComponent("b.txt")
        try big.write(to: first)
        try Data().write(to: second)
        let manifest = GGShareManifest(items: [
            .init(file: "Фото/../a.bin", type: "public.data", size: Int64(big.count)),
            .init(.text, text: "Привіт"),
            .init(file: "b.txt", type: "public.text", size: 0),
            .init(.url, text: "https://example.com/?a=1"),
        ])
        let result = self.transfer(GGShareSender(manifest: manifest, files: [first, second], key: self.key), key: self.key)
        XCTAssertEqual(result.sent, true)
        let items = try XCTUnwrap(result.received).get()
        XCTAssertEqual(items.map(\.manifest), manifest.items)
        XCTAssertEqual(try Data(contentsOf: XCTUnwrap(items[0].url)), big)
        XCTAssertEqual(items[0].url?.lastPathComponent, "a.bin")
        XCTAssertEqual(try Data(contentsOf: XCTUnwrap(items[2].url)), Data())
        XCTAssertNil(items[1].url)
    }

    func testAnotherAppGetsNothing() throws {
        let sender = GGShareSender(manifest: GGShareManifest(items: [.init(.text, text: "secret")]), files: [], key: self.key)
        let result = self.transfer(sender, key: Data(repeating: 8, count: 32))
        XCTAssertEqual(result.sent, false)
        XCTAssertThrowsError(try XCTUnwrap(result.received).get())
    }

    func testLinksAndNames() {
        let id = UUID()
        XCTAssertEqual(GGShareLink.parse(GGShareLink.url(id: id, port: 50_000)!)?.id, id)
        XCTAssertNil(GGShareLink.parse(URL(string: "flashgram://share?id=1&port=50000")!))
        XCTAssertNil(GGShareLink.parse(URL(string: "flashgram://share?id=\(id.uuidString)&port=80")!))
        XCTAssertNil(GGShareLink.parse(URL(string: "flashgram://formula1?id=\(id.uuidString)&port=50000")!))
        XCTAssertEqual(GGShareManifest.safeName("../../etc/passwd"), "passwd")
        XCTAssertEqual(GGShareManifest.safeName("..hidden.pdf"), "hidden.pdf")
        XCTAssertEqual(GGShareManifest.safeName(""), "file")
        XCTAssertLessThan(GGShareManifest.safeName(String(repeating: "я", count: 400) + ".pdf").utf8.count, 220)
    }
}

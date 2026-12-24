import Foundation
import XCTest
import GGMusicCarCore

@MainActor
final class GGMusicCarCoreTests: XCTestCase {
    func testStateRoundTrip() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        XCTAssertNil(GGMusicCarState.read(directory: directory))
        XCTAssertNil(GGMusicCarState.read(directory: nil))

        let state = GGMusicCarState(playlists: [GGMusicCarPlaylist(id: "1", title: "Дорога", detail: "12")], playlistID: "1", trackID: "t")
        try state.write(directory: directory)
        XCTAssertEqual(GGMusicCarState.read(directory: directory), state)
    }

    func testLinkBringsTheWidgetItsFilesFromTheAppOnly() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let app = root.appendingPathComponent("app", isDirectory: true), widget = root.appendingPathComponent("widget", isDirectory: true)
        for folder in [app, widget] { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
        defer { try? FileManager.default.removeItem(at: root) }
        var state = GGMusicWidgetState(language: "uk", look: "flash")
        state.title = "Нічна дорога"
        try state.write(directory: app)
        let cover = Data((0 ..< 90_000).map { UInt8(truncatingIfNeeded: $0) })
        try cover.write(to: app.appendingPathComponent(GGMusicWidgetState.coverName))

        let port = UInt16.random(in: 49_200 ... 60_000), key = Data(repeating: 7, count: 32)
        let server = GGMusicWidgetLink(key: key, port: port)
        server.serve(directory: app)
        defer { server.stop() }
        await GGMusicWidgetLink(key: Data(repeating: 8, count: 32), port: port).refresh(directory: widget)
        XCTAssertNil(GGMusicWidgetState.read(directory: widget))
        await GGMusicWidgetLink(key: key, port: port).refresh(directory: widget)
        XCTAssertEqual(GGMusicWidgetState.read(directory: widget), state)
        XCTAssertEqual(try Data(contentsOf: widget.appendingPathComponent(GGMusicWidgetState.coverName)), cover)
    }

    func testCommandReachesTheHandlerOnceAndReturnsItsResult() async {
        var received: [GGMusicCarCommand] = []
        let observer = GGMusicCarBus.observe { command, completion in
            received.append(command)
            // Later than the first repeat: a repeated command must not run twice.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.9) { MainActor.assumeIsolated { completion(command != .next) } }
        }
        defer { NotificationCenter.default.removeObserver(observer) }
        let played = await GGMusicCarBus.send(.play(playlistID: "a", shuffled: true), timeout: 5.0)
        let skipped = await GGMusicCarBus.send(.next, timeout: 5.0)
        XCTAssertTrue(played)
        XCTAssertFalse(skipped)
        XCTAssertEqual(received, [.play(playlistID: "a", shuffled: true), .next])
    }

    func testEveryCommandArrivesAsItWasSent() async {
        var received: [GGMusicCarCommand] = []
        let observer = GGMusicCarBus.observe { command, completion in
            received.append(command)
            completion(true)
        }
        defer { NotificationCenter.default.removeObserver(observer) }
        let commands: [GGMusicCarCommand] = [
            .play(playlistID: nil, shuffled: false), .play(playlistID: "a", shuffled: true), .next, .previous, .pause, .toggle(playlistID: nil), .toggle(playlistID: "a")
        ]
        for command in commands {
            let done = await GGMusicCarBus.send(command, timeout: 5.0)
            XCTAssertTrue(done)
        }
        XCTAssertEqual(received, commands)
    }

    func testWidgetStateRoundTrip() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        XCTAssertNil(GGMusicWidgetState.read(directory: directory))
        XCTAssertNil(GGMusicWidgetState.read(directory: nil))

        var state = GGMusicWidgetState(language: "uk", look: "flash")
        state.playlists = [GGMusicCarPlaylist(id: "1", title: "Дорога", detail: "12")]
        state.title = "Пісня"
        state.cover = 7
        state.duration = 200
        state.startedAt = Date(timeIntervalSinceReferenceDate: -100)
        state.playingUntil = Date(timeIntervalSinceReferenceDate: 100)
        try state.write(directory: directory)
        XCTAssertEqual(GGMusicWidgetState.read(directory: directory), state)
    }

    func testTheWidgetStopsPlayingByItselfAfterTheSong() {
        var state = GGMusicWidgetState(language: "uk", look: "flash")
        XCTAssertFalse(state.isPlaying(at: Date(timeIntervalSinceReferenceDate: 0)))
        state.playingUntil = Date(timeIntervalSinceReferenceDate: 100)
        XCTAssertTrue(state.isPlaying(at: Date(timeIntervalSinceReferenceDate: 99)))
        XCTAssertFalse(state.isPlaying(at: Date(timeIntervalSinceReferenceDate: 100)))
    }

    func testCommandWaitsForAPlayerThatStartsLater() async {
        var observer: NSObjectProtocol?
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.7) {
            MainActor.assumeIsolated {
                observer = GGMusicCarBus.observe { _, completion in completion(true) }
            }
        }
        let started = await GGMusicCarBus.send(.next, timeout: 5.0)
        XCTAssertTrue(started)
        observer.map(NotificationCenter.default.removeObserver)
        let unanswered = await GGMusicCarBus.send(.next, timeout: 0.5)
        XCTAssertFalse(unanswered)
    }
}

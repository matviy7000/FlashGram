import CryptoKit
import Foundation
import Network

/// Brings the state and the cover of the music widget from the app to its extension when iOS gives them no folder in
/// common: a sideload with a free account comes without the App Group. The app answers inside of the phone only
/// (127.0.0.1), and only to who can read the profile that FlashGram was installed with.
public final class GGMusicWidgetLink: @unchecked Sendable {
    public static let defaultPort: UInt16 = 47_613
    /// Of an answer: the state is small, and the cover a JPEG of 256 points.
    private static let maximumSize = 1024 * 1024

    private let queue = DispatchQueue(label: "GGMusicWidgetLink", qos: .userInitiated)
    private let port: NWEndpoint.Port
    private let key: Data
    private var listener: NWListener?
    private var directory: URL?

    public init(key: Data, port: UInt16 = GGMusicWidgetLink.defaultPort) {
        self.key = key
        self.port = NWEndpoint.Port(rawValue: port) ?? .any
    }

    /// The same for the app and its extension, and unknown to other apps.
    public static func key(bundle: Bundle = .main) -> Data {
        var app = bundle.bundleURL
        if app.pathExtension == "appex" { app = app.deletingLastPathComponent().deletingLastPathComponent() }
        let profile = (try? Data(contentsOf: app.appendingPathComponent("embedded.mobileprovision"))) ?? Data()
        return Data(SHA256.hash(data: Data("FlashGram.Music.Widget".utf8) + profile))
    }

    // MARK: The app

    /// Answers with the files of the widget in this folder. To be called with every change: iOS takes the socket of an app
    /// that has slept.
    public func serve(directory: URL) {
        self.queue.async {
            self.directory = directory
            guard self.listener != nil else {
                self.listen()
                return
            }
            Task {
                if await self.ask(seconds: 0.5) == nil {
                    self.queue.async {
                        self.listener?.cancel()
                        self.listen()
                    }
                }
            }
        }
    }

    public func stop() {
        self.queue.async {
            self.listener?.cancel()
            self.listener = nil
        }
    }

    private func listen() {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: self.port)
        parameters.allowLocalEndpointReuse = true
        guard let listener = try? NWListener(using: parameters) else {
            self.listener = nil
            return
        }
        self.listener = listener
        listener.stateUpdateHandler = { [weak self, weak listener] state in
            // On `queue`.
            guard case .failed = state, let self, let listener, self.listener === listener else { return }
            listener.cancel()
            self.listener = nil
        }
        listener.newConnectionHandler = { [weak self] connection in
            guard let self else { return }
            connection.start(queue: self.queue)
            self.queue.asyncAfter(deadline: .now() + 3.0) { connection.cancel() }
            connection.receive(minimumIncompleteLength: self.key.count, maximumLength: self.key.count) { [weak self] data, _, _, _ in
                guard let self, data == self.key, let answer = self.answer() else {
                    connection.cancel()
                    return
                }
                connection.send(content: answer, contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { _ in })
            }
        }
        listener.start(queue: self.queue)
    }

    /// The length of the state in four bytes, the state, the cover.
    private func answer() -> Data? {
        guard let directory = self.directory, let state = try? Data(contentsOf: directory.appendingPathComponent(GGMusicWidgetState.fileName)) else { return nil }
        let cover = (try? Data(contentsOf: directory.appendingPathComponent(GGMusicWidgetState.coverName))) ?? Data()
        var result = withUnsafeBytes(of: UInt32(state.count).bigEndian) { Data($0) }
        result.append(state)
        if result.count + cover.count <= Self.maximumSize { result.append(cover) }
        return result
    }

    // MARK: The extension

    /// Asks the app and keeps the answer in the extension's own folder. Without one the last answer stays: a song that has
    /// ended since says so itself (`GGMusicWidgetState.isPlaying`).
    public func refresh(directory: URL) async {
        for attempt in 0 ..< 3 {
            if attempt > 0 { try? await Task.sleep(nanoseconds: 250_000_000) }
            guard let answer = await self.ask(seconds: 0.8) else { continue }
            let files: [(String, Data)] = [(GGMusicWidgetState.fileName, answer.state), (GGMusicWidgetState.coverName, answer.cover)]
            for (name, data) in files where !data.isEmpty {
                #if os(iOS)
                try? data.write(to: directory.appendingPathComponent(name), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
                #else
                try? data.write(to: directory.appendingPathComponent(name), options: .atomic)
                #endif
            }
            return
        }
    }

    private func ask(seconds: Double) async -> (state: Data, cover: Data)? {
        guard let data = await Question(port: self.port, key: self.key, limit: Self.maximumSize).ask(seconds: seconds), data.count > 4 else { return nil }
        let count = data.prefix(4).reduce(0) { $0 << 8 | Int($1) }
        let rest = data.dropFirst(4)
        guard count <= rest.count, (try? JSONDecoder().decode(GGMusicWidgetState.self, from: Data(rest.prefix(count)))) != nil else { return nil }
        return (Data(rest.prefix(count)), Data(rest.dropFirst(count)))
    }

    /// One connection, answered once.
    private final class Question: @unchecked Sendable {
        private let queue = DispatchQueue(label: "GGMusicWidgetLink.Question", qos: .userInitiated)
        private let connection: NWConnection
        private let key: Data
        private let limit: Int
        private var received = Data()
        private var continuation: CheckedContinuation<Data?, Never>?

        init(port: NWEndpoint.Port, key: Data, limit: Int) {
            self.connection = NWConnection(host: "127.0.0.1", port: port, using: .tcp)
            self.key = key
            self.limit = limit
        }

        func ask(seconds: Double) async -> Data? {
            return await withCheckedContinuation { continuation in
                self.queue.async {
                    self.continuation = continuation
                    self.connection.stateUpdateHandler = { state in
                        switch state {
                        case .ready:
                            self.connection.send(content: self.key, completion: .contentProcessed { _ in })
                            self.receive()
                        case .waiting, .failed: self.finish(nil)
                        default: break
                        }
                    }
                    self.connection.start(queue: self.queue)
                    self.queue.asyncAfter(deadline: .now() + seconds) { self.finish(nil) }
                }
            }
        }

        private func receive() {
            self.connection.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { data, _, isComplete, error in
                if let data { self.received.append(data) }
                if isComplete {
                    self.finish(self.received)
                } else if error != nil || self.received.count > self.limit {
                    self.finish(nil)
                } else {
                    self.receive()
                }
            }
        }

        private func finish(_ data: Data?) {
            guard let continuation = self.continuation else { return }
            self.continuation = nil
            self.connection.stateUpdateHandler = nil
            self.connection.cancel()
            continuation.resume(returning: data)
        }
    }
}

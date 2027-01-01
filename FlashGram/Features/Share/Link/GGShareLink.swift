import CryptoKit
import Foundation
import Network

/// What another app shared through «Share → FlashGram».
public struct GGShareManifest: Codable, Equatable, Sendable {
    public struct Item: Codable, Equatable, Sendable {
        public enum Kind: String, Codable, Sendable { case file, text, url }
        public let kind: Kind
        /// Of a file: its name with the extension, its uniform type and its length.
        public let name: String
        public let type: String
        public let size: Int64
        /// A text or a link.
        public let text: String

        public init(file name: String, type: String, size: Int64) {
            self.kind = .file; self.name = name; self.type = type; self.size = size; self.text = ""
        }

        public init(_ kind: Kind, text: String) {
            self.kind = kind; self.name = ""; self.type = ""; self.size = 0; self.text = text
        }
    }

    public static let maximumItems = 100
    static let maximumLength = 4 * 1024 * 1024
    static let maximumFile: Int64 = 4 * 1024 * 1024 * 1024

    public let items: [Item]

    public init(items: [Item]) { self.items = items }

    var isValid: Bool {
        return !self.items.isEmpty && self.items.count <= Self.maximumItems
            && self.items.allSatisfy { $0.size >= 0 && $0.size <= Self.maximumFile && $0.name.utf8.count <= 1024 }
    }

    /// The name comes from another app: it must stay inside of the folder it is written to.
    public static func safeName(_ name: String) -> String {
        var name = (name as NSString).lastPathComponent.replacingOccurrences(of: "/", with: "-")
            .components(separatedBy: .controlCharacters).joined()
        while name.hasPrefix(".") { name.removeFirst() }
        let ext = String((name as NSString).pathExtension.prefix(16))
        var stem = (name as NSString).deletingPathExtension
        while stem.utf8.count > 180 { stem.removeLast() }
        if stem.isEmpty { stem = "file" }
        return ext.isEmpty ? stem : stem + "." + ext
    }
}

/// Hands the shared items from the extension to the app inside of the phone (127.0.0.1). A sideload with a free account has no
/// App Group, so the two have no folder in common, and the chats are in the app's own storage, out of the extension's reach.
/// The extension listens and opens `flashgram://share?id=…&port=…`; the app connects. Each side proves that it can read the
/// profile FlashGram was installed with, which no other app can.
public enum GGShareLink {
    public static let host = "share"

    public enum Failure: Error { case unavailable, invalid }

    static let proofLength = 32
    static let chunk = 1024 * 1024

    /// The same for the app and its extension, and unknown to other apps.
    public static func key(bundle: Bundle = .main) -> Data {
        var app = bundle.bundleURL
        if app.pathExtension == "appex" { app = app.deletingLastPathComponent().deletingLastPathComponent() }
        let profile = (try? Data(contentsOf: app.appendingPathComponent("embedded.mobileprovision"))) ?? Data()
        return Data(SHA256.hash(data: Data("FlashGram.Share".utf8) + profile))
    }

    static func proof(_ role: String, id: UUID, key: Data) -> Data {
        return Data(HMAC<SHA256>.authenticationCode(for: Data((role + ":" + id.uuidString).utf8), using: SymmetricKey(data: key)))
    }

    public static func url(id: UUID, port: UInt16) -> URL? {
        var components = URLComponents()
        components.scheme = "flashgram"
        components.host = self.host
        components.queryItems = [URLQueryItem(name: "id", value: id.uuidString), URLQueryItem(name: "port", value: String(port))]
        return components.url
    }

    public static func parse(_ url: URL) -> (id: UUID, port: UInt16)? {
        guard url.host?.lowercased() == self.host,
              let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems,
              let id = items.first(where: { $0.name == "id" })?.value.flatMap(UUID.init(uuidString:)),
              let port = items.first(where: { $0.name == "port" })?.value.flatMap(UInt16.init), port >= 1024 else { return nil }
        return (id, port)
    }
}

/// The extension's side: answers the app once.
public final class GGShareSender: @unchecked Sendable {
    public let id = UUID()
    private let manifest: GGShareManifest
    private let files: [URL]
    private let key: Data
    private let queue = DispatchQueue(label: "GGShareSender", qos: .userInitiated)
    private var listener: NWListener?
    private var connection: NWConnection?
    private var started: ((UInt16?) -> Void)?
    private var finished: ((Bool) -> Void)?

    /// `files` belong to the manifest's items of the kind `file`, in their order.
    public init(manifest: GGShareManifest, files: [URL], key: Data) {
        self.manifest = manifest
        self.files = files
        self.key = key
    }

    /// `started` gets the port to open the app with, `finished` whether the app has received everything.
    public func start(started: @escaping (UInt16?) -> Void, finished: @escaping (Bool) -> Void) {
        self.queue.async {
            self.started = started
            self.finished = finished
            let parameters = NWParameters.tcp
            parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
            guard self.manifest.isValid, let listener = try? NWListener(using: parameters) else {
                self.finish(false)
                return
            }
            self.listener = listener
            listener.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    let started = self.started
                    self.started = nil
                    started?(listener.port?.rawValue)
                case .failed, .cancelled:
                    if self.connection == nil { self.finish(false) }
                default:
                    break
                }
            }
            listener.newConnectionHandler = { connection in self.accept(connection) }
            listener.start(queue: self.queue)
        }
    }

    public func cancel() {
        self.queue.async { self.finish(false) }
    }

    private func finish(_ success: Bool) {
        let started = self.started, finished = self.finished
        self.started = nil
        self.finished = nil
        self.connection?.cancel()
        self.listener?.cancel()
        self.listener = nil
        started?(nil)
        finished?(success)
    }

    private func accept(_ connection: NWConnection) {
        guard self.connection == nil, self.finished != nil else { connection.cancel(); return }
        connection.start(queue: self.queue)
        connection.receive(minimumIncompleteLength: GGShareLink.proofLength, maximumLength: GGShareLink.proofLength) { data, _, _, _ in
            guard self.connection == nil, self.finished != nil, data == GGShareLink.proof("app", id: self.id, key: self.key),
                  let manifest = try? JSONEncoder().encode(self.manifest), manifest.count <= GGShareManifest.maximumLength else {
                connection.cancel()
                return
            }
            self.connection = connection
            connection.stateUpdateHandler = { state in
                switch state {
                case .failed, .cancelled: self.finish(false)
                default: break
                }
            }
            let length = withUnsafeBytes(of: UInt32(manifest.count).bigEndian) { Data($0) }
            connection.send(content: GGShareLink.proof("extension", id: self.id, key: self.key) + length + manifest, completion: .contentProcessed { error in
                guard error == nil else { self.finish(false); return }
                self.sendFile(0, on: connection)
            })
        }
    }

    private func sendFile(_ index: Int, on connection: NWConnection) {
        guard index < self.files.count else {
            // The app says when everything is on its disk: until then this process has to stay.
            connection.receive(minimumIncompleteLength: 1, maximumLength: 1) { data, _, _, _ in
                self.finish(data?.count == 1)
            }
            return
        }
        guard let handle = try? FileHandle(forReadingFrom: self.files[index]) else { self.finish(false); return }
        let sizes = self.manifest.items.filter { $0.kind == .file }.map(\.size)
        self.send(handle, remaining: sizes[index], on: connection) { self.sendFile(index + 1, on: connection) }
    }

    private func send(_ handle: FileHandle, remaining: Int64, on connection: NWConnection, completion: @escaping () -> Void) {
        guard remaining > 0 else {
            try? handle.close()
            completion()
            return
        }
        guard let data = try? handle.read(upToCount: Int(min(remaining, Int64(GGShareLink.chunk)))), !data.isEmpty else {
            try? handle.close()
            self.finish(false)
            return
        }
        connection.send(content: data, completion: .contentProcessed { error in
            guard error == nil else {
                try? handle.close()
                self.finish(false)
                return
            }
            self.send(handle, remaining: remaining - Int64(data.count), on: connection, completion: completion)
        })
    }
}

/// The app's side: brings the items to a folder of the app.
public final class GGShareReceiver: @unchecked Sendable {
    public struct Item: Sendable {
        public let manifest: GGShareManifest.Item
        /// Of a file.
        public let url: URL?
    }

    private let id: UUID
    private let key: Data
    private let directory: URL
    private let queue = DispatchQueue(label: "GGShareReceiver", qos: .userInitiated)
    private let connection: NWConnection
    private var completion: ((Result<[Item], Error>) -> Void)?
    private var received: [Item] = []

    public init(id: UUID, port: UInt16, key: Data, directory: URL) {
        self.id = id
        self.key = key
        self.directory = directory
        self.connection = NWConnection(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: port) ?? .any, using: .tcp)
    }

    /// Calls back once, on a queue of its own.
    public func start(completion: @escaping (Result<[Item], Error>) -> Void) {
        self.queue.async {
            self.completion = completion
            self.connection.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    self.connection.send(content: GGShareLink.proof("app", id: self.id, key: self.key), completion: .contentProcessed { _ in })
                    self.receiveManifest()
                case .waiting, .failed, .cancelled:
                    self.finish(.failure(GGShareLink.Failure.unavailable))
                default:
                    break
                }
            }
            self.connection.start(queue: self.queue)
        }
    }

    public func cancel() {
        self.queue.async { self.finish(.failure(GGShareLink.Failure.unavailable)) }
    }

    private func finish(_ result: Result<[Item], Error>) {
        guard let completion = self.completion else { return }
        self.completion = nil
        self.connection.stateUpdateHandler = nil
        self.connection.cancel()
        if case .failure = result { try? FileManager.default.removeItem(at: self.directory) }
        completion(result)
    }

    private func receive(exactly count: Int, then: @escaping (Data) -> Void) {
        self.connection.receive(minimumIncompleteLength: count, maximumLength: count) { data, _, _, _ in
            guard let data, data.count == count, self.completion != nil else {
                self.finish(.failure(GGShareLink.Failure.unavailable))
                return
            }
            then(data)
        }
    }

    private func receiveManifest() {
        self.receive(exactly: GGShareLink.proofLength + 4) { head in
            let count = head.suffix(4).reduce(0) { $0 << 8 | Int($1) }
            guard Data(head.prefix(GGShareLink.proofLength)) == GGShareLink.proof("extension", id: self.id, key: self.key),
                  count > 0, count <= GGShareManifest.maximumLength else {
                self.finish(.failure(GGShareLink.Failure.invalid))
                return
            }
            self.receive(exactly: count) { data in
                guard let manifest = try? JSONDecoder().decode(GGShareManifest.self, from: data), manifest.isValid,
                      (try? FileManager.default.createDirectory(at: self.directory, withIntermediateDirectories: true)) != nil else {
                    self.finish(.failure(GGShareLink.Failure.invalid))
                    return
                }
                self.receiveItem(0, of: manifest)
            }
        }
    }

    private func receiveItem(_ index: Int, of manifest: GGShareManifest) {
        guard index < manifest.items.count else {
            self.connection.send(content: Data([6]), completion: .contentProcessed { _ in
                // Off the callback of the send, so that the answer leaves before the connection closes.
                self.queue.asyncAfter(deadline: .now() + 0.1) { self.finish(.success(self.received)) }
            })
            return
        }
        let item = manifest.items[index]
        guard item.kind == .file else {
            self.received.append(Item(manifest: item, url: nil))
            self.receiveItem(index + 1, of: manifest)
            return
        }
        // A folder for each: two shared files may have the same name.
        let folder = self.directory.appendingPathComponent(String(index), isDirectory: true)
        let url = folder.appendingPathComponent(GGShareManifest.safeName(item.name))
        guard (try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)) != nil,
              FileManager.default.createFile(atPath: url.path, contents: nil), let handle = try? FileHandle(forWritingTo: url) else {
            self.finish(.failure(GGShareLink.Failure.unavailable))
            return
        }
        self.receive(into: handle, remaining: item.size) {
            self.received.append(Item(manifest: item, url: url))
            self.receiveItem(index + 1, of: manifest)
        }
    }

    private func receive(into handle: FileHandle, remaining: Int64, completion: @escaping () -> Void) {
        guard remaining > 0 else {
            try? handle.close()
            completion()
            return
        }
        self.connection.receive(minimumIncompleteLength: 1, maximumLength: Int(min(remaining, Int64(GGShareLink.chunk)))) { data, _, _, _ in
            guard let data, !data.isEmpty, self.completion != nil, (try? handle.write(contentsOf: data)) != nil else {
                try? handle.close()
                self.finish(.failure(GGShareLink.Failure.unavailable))
                return
            }
            self.receive(into: handle, remaining: remaining - Int64(data.count), completion: completion)
        }
    }
}

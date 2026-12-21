import Foundation
import CryptoKit
import GGCore
import SwiftSignalKit
import GGFormula1Core

struct F1CachedPayload: Codable, Sendable {
    let data: Data
    let etag: String?
    let fetchedAt: Date
    let stale: Bool
}

private final class F1NetworkContinuation: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<GGNetworkResponse, Error>?
    private var result: Result<GGNetworkResponse, Error>?
    private let disposable = MetaDisposable()

    func start(_ request: GGNetworkRequest, _ continuation: CheckedContinuation<GGNetworkResponse, Error>) {
        lock.lock()
        if let result {
            lock.unlock()
            continuation.resume(with: result)
            return
        }
        self.continuation = continuation
        lock.unlock()
        disposable.set(GGNetwork.shared.fetch(request).start(next: { [weak self] response in
            self?.finish(.success(response))
        }, error: { [weak self] error in
            self?.finish(.failure(error))
        }, completed: { [weak self] in
            self?.finish(.failure(F1ProviderError.malformed))
        }))
    }

    func finish(_ result: Result<GGNetworkResponse, Error>) {
        lock.lock()
        guard self.result == nil else { lock.unlock(); return }
        self.result = result
        let continuation = self.continuation
        self.continuation = nil
        lock.unlock()
        disposable.dispose()
        continuation?.resume(with: result)
    }
}

private func f1Fetch(_ request: GGNetworkRequest) async throws -> GGNetworkResponse {
    let bridge = F1NetworkContinuation()
    return try await withTaskCancellationHandler(operation: {
        try await withCheckedThrowingContinuation { continuation in bridge.start(request, continuation) }
    }, onCancel: {
        bridge.finish(.failure(CancellationError()))
    })
}

/// Shared request budget and cache for the module. All traffic uses the existing proxy-aware
/// transport. An HTTPS host is explicit for each request, including user-configured gateways.
actor F1HTTP {
    static let shared = F1HTTP()
    private let directory: URL
    private var inFlight: [String: Task<F1CachedPayload, Error>] = [:]
    private var nextRequest: [String: Date] = [:]
    private var requests: [String: [Date]] = [:]
    private var lastCleanup = Date.distantPast

    init(directory: URL? = nil) {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first ?? FileManager.default.temporaryDirectory
        self.directory = directory ?? base.appendingPathComponent("FlashGram/Formula1", isDirectory: true)
    }

    private func path(_ url: URL) -> URL {
        let hash = SHA256.hash(data: Data(url.absoluteString.utf8)).map { String(format: "%02x", $0) }.joined()
        return directory.appendingPathComponent(hash + ".json")
    }

    private func read(_ url: URL) -> F1CachedPayload? {
        let file = path(url)
        guard let data = try? Data(contentsOf: file), data.count < 40 * 1024 * 1024,
              let value = try? JSONDecoder().decode(F1CachedPayload.self, from: data) else { return nil }
        return value
    }

    private func write(_ payload: F1CachedPayload, url: URL) {
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            var folder = directory
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try? folder.setResourceValues(values)
            try JSONEncoder().encode(payload).write(to: path(url), options: .atomic)
        } catch {
            // Network responses are still usable if the disk is full.
        }
    }

    private func reserve(host: String) async throws {
        let now = Date()
        let recent = (requests[host] ?? []).filter { now.timeIntervalSince($0) < 3600 }
        // Reserve a slot before suspension so concurrent requests cannot burst.
        if recent.count >= 450 { throw F1ProviderError.rateLimited }
        let interval = host == "api.openf1.org" ? 0.55 : (host == "api.jolpi.ca" ? 0.4 : 0.1)
        let slot = max(now, nextRequest[host] ?? now)
        nextRequest[host] = slot.addingTimeInterval(interval)
        requests[host] = recent + [slot]
        if slot > now {
            try await Task.sleep(nanoseconds: UInt64(slot.timeIntervalSince(now) * 1_000_000_000))
        }
    }

    static func validURL(_ raw: String) -> URL? {
        guard let url = URL(string: raw), url.scheme?.lowercased() == "https", url.host != nil,
              url.user == nil, url.password == nil, url.port == nil, url.fragment == nil else { return nil }
        return url
    }

    func cached(_ url: URL) -> F1CachedPayload? { read(url) }

    static func post(_ url: URL, body: Data, authorization: String) async throws -> GGNetworkResponse {
        guard validURL(url.absoluteString) != nil, let host = url.host?.lowercased() else { throw F1ProviderError.denied }
        return try await f1Fetch(GGNetworkRequest(url: url, maxBytes: 64 * 1024, allowedHosts: [host], jsonBody: body,
                                                headerFields: ["Authorization": "Bearer " + authorization]))
    }

    func get(_ url: URL, ttl: TimeInterval, force: Bool = false, maxBytes: Int = 16 * 1024 * 1024, cache: Bool = true) async throws -> F1CachedPayload {
        guard let host = url.host?.lowercased(), Self.validURL(url.absoluteString) != nil else { throw F1ProviderError.denied }
        let key = url.absoluteString
        let existing = cache ? read(url) : nil
        if !force, let existing, Date().timeIntervalSince(existing.fetchedAt) < ttl { return existing }
        if let task = inFlight[key] {
            let result = try await task.value
            try Task.checkCancellation()
            return result
        }
        let task = Task { try await self.load(url, host: host, existing: existing, maxBytes: maxBytes, cache: cache) }
        inFlight[key] = task
        defer { inFlight.removeValue(forKey: key) }
        let value = try await task.value
        try Task.checkCancellation()
        return value
    }

    private func load(_ url: URL, host: String, existing: F1CachedPayload?, maxBytes: Int, cache: Bool) async throws -> F1CachedPayload {
        var lastError: Error = F1ProviderError.offline
        for attempt in 0..<3 {
            do {
                try await reserve(host: host)
                let response = try await f1Fetch(GGNetworkRequest(url: url, etag: existing?.etag, maxBytes: maxBytes, allowedHosts: [host], userAgent: "FlashGramFormula1/1.0 (https://github.com/matviy7000/FlashGram)"))
                guard let bytes = response.notModified ? existing?.data : response.data, bytes.count <= maxBytes else { throw F1ProviderError.malformed }
                let result = F1CachedPayload(data: bytes, etag: response.etag ?? existing?.etag, fetchedAt: Date(), stale: false)
                if cache { write(result, url: url); cleanup() }
                return result
            } catch let error as GGNetworkError {
                switch error {
                case .http(401), .http(403): lastError = F1ProviderError.denied
                case .http(429): lastError = F1ProviderError.rateLimited
                case .tooLarge: lastError = F1ProviderError.tooLarge
                case .cancelled: throw CancellationError()
                case .http(let code) where code >= 400 && code < 500: throw F1ProviderError.missing
                default: lastError = F1ProviderError.offline
                }
                if case .http(401) = error { break }
                if case .http(403) = error { break }
                if case .tooLarge = error { break }
                if attempt < 2 {
                    let wait = (error == .http(429) ? 4.0 : 0.8) * pow(2, Double(attempt)) + Double.random(in: 0...0.3)
                    try await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000))
                }
            } catch {
                lastError = error
                break
            }
        }
        if let existing {
            return F1CachedPayload(data: existing.data, etag: existing.etag, fetchedAt: existing.fetchedAt, stale: true)
        }
        throw lastError
    }

    func clear() {
        for task in inFlight.values { task.cancel() }
        inFlight.removeAll()
        try? FileManager.default.removeItem(at: directory)
    }

    private func cleanup() {
        let now = Date()
        guard now.timeIntervalSince(lastCleanup) > 3600 else { return }
        lastCleanup = now
        let keys: Set<URLResourceKey> = [.fileSizeKey, .contentModificationDateKey]
        guard let files = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: Array(keys)) else { return }
        let entries = files.compactMap { url -> (URL, Int, Date)? in
            guard let values = try? url.resourceValues(forKeys: keys), let size = values.fileSize, let date = values.contentModificationDate else { return nil }
            return (url, size, date)
        }.sorted { $0.2 > $1.2 }
        var total = 0
        for (url, size, _) in entries {
            total += size
            if total > 200 * 1024 * 1024 { try? FileManager.default.removeItem(at: url) }
        }
    }
}

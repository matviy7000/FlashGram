import CryptoKit
import Darwin
import Foundation
import SwiftSignalKit

public enum GGNetworkDownloadEvent {
    case progress(Int64)
    /// Owned staging whose EXACT byte count and SHA-256 have both been verified.
    case complete(GGVerifiedDownloadFile)
}

extension GGNetwork {
    /// Streaming to a new staging path; memory is bounded to URLSession's chunks.
    /// Retain the completed file for asynchronous install. Disposal deletes incomplete files;
    /// a completed file not consumed by its caller is discarded automatically.
    public func download(url: URL, to path: URL, expectedBytes: Int64, sha256: String) -> Signal<GGNetworkDownloadEvent, GGNetworkError> {
        return Signal { [self] subscriber in
            let proxy = self.proxyProvider?()
            guard url.scheme?.lowercased() == "https", url.host != nil, url.user == nil, url.password == nil,
                path.isFileURL, expectedBytes > 0, GGFileIntegrity.isSHA256(sha256),
                proxy != nil || (self.isDirectConnectionAllowedProvider?() ?? true) else {
                subscriber.putError(.network)
                return EmptyDisposable
            }
            let operation = GGNetworkDownloadOperation(url: url, path: path, expectedBytes: expectedBytes, sha256: sha256.lowercased(), proxy: proxy, policyAllows: { [weak self] in
                guard let self else { return false }
                // Do not follow a redirect over a connection policy that has since changed.
                return self.proxyProvider?() == proxy && (proxy != nil || (self.isDirectConnectionAllowedProvider?() ?? true))
            }, event: { subscriber.putNext($0) }, completion: { error in
                if let error { subscriber.putError(error) } else { subscriber.putCompletion() }
            })
            operation.start()
            return ActionDisposable { operation.cancel() }
        }
    }
}

/// File/hash/session state and delegates use queue; disposal marks cancellation immediately.
final class GGNetworkDownloadOperation: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    // Internal for deterministic delegate regressions; never shared with a caller of download().
    let queue = DispatchQueue(label: "org.ghostgram.modelDownload", qos: .utility)
    private let completionGate = GGDownloadCompletionGate()
    private let url: URL
    private let path: URL
    private let expectedBytes: Int64
    private let sha256: String
    private let proxy: GGProxy?
    private let policyAllows: () -> Bool
    private let event: (GGNetworkDownloadEvent) -> Void
    private let completion: (GGNetworkError?) -> Void
    private let configuration: URLSessionConfiguration?
    private var session: URLSession?
    private var task: URLSessionTask?
    private var handle: FileHandle?
    private var fileIdentity: GGFileIdentity?
    private var finished = false
    private var acceptedResponse = false
    private var received: Int64 = 0
    private var lastReported: Int64 = -1
    private var hasher = SHA256()

    init(url: URL, path: URL, expectedBytes: Int64, sha256: String, proxy: GGProxy?, configuration: URLSessionConfiguration? = nil, policyAllows: @escaping () -> Bool, event: @escaping (GGNetworkDownloadEvent) -> Void, completion: @escaping (GGNetworkError?) -> Void) {
        self.url = url
        self.path = path
        self.expectedBytes = expectedBytes
        self.sha256 = sha256
        self.proxy = proxy
        self.policyAllows = policyAllows
        self.event = event
        self.completion = completion
        self.configuration = configuration
    }

    func start() {
        self.queue.async {
            guard !self.finished, !self.completionGate.isCancelled, self.policyAllows() else {
                self.finish(.network)
                return
            }
            guard !self.completionGate.isCancelled else { self.finish(.cancelled, notify: false); return }
            let fd = open(self.path.path, O_RDWR | O_CREAT | O_EXCL | O_NOFOLLOW, S_IRUSR | S_IWUSR)
            guard fd >= 0 else {
                self.finish(.network)
                return
            }
            self.handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
            guard let identity = GGFileIdentity(fileDescriptor: fd) else { self.finish(.network); return }
            self.fileIdentity = identity
            guard !self.completionGate.isCancelled else { self.finish(.cancelled, notify: false); return }
            let configuration = self.configuration ?? GGNetwork.makeConfiguration(proxy: self.proxy)
            configuration.timeoutIntervalForRequest = 60.0
            configuration.timeoutIntervalForResource = 60.0 * 60.0
            let delegateQueue = OperationQueue()
            delegateQueue.maxConcurrentOperationCount = 1
            delegateQueue.underlyingQueue = self.queue
            let session = URLSession(configuration: configuration, delegate: self, delegateQueue: delegateQueue)
            self.session = session
            var request = URLRequest(url: self.url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 60.0)
            request.httpShouldHandleCookies = false
            request.setValue(GGNetwork.userAgent, forHTTPHeaderField: "User-Agent")
            request.setValue("application/octet-stream", forHTTPHeaderField: "Accept")
            request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
            let task = session.dataTask(with: request)
            self.task = task
            guard !self.completionGate.isCancelled else { self.finish(.cancelled, notify: false); return }
            task.resume()
        }
    }

    func cancel() {
        self.completionGate.cancel()
        self.queue.async { self.finish(.cancelled, notify: false) }
    }

    private func finish(_ error: GGNetworkError?, notify: Bool = true) {
        guard !self.finished else { return }
        self.finished = true
        // Terminal errors use the same cancellation/handover gate as success. In particular,
        // queued start/response/redirect/hash work must not notify after disposal has won.
        let shouldNotify = notify && self.completionGate.tryComplete()
        if error != nil { self.completionGate.cancel() }
        if error != nil, let identity = self.fileIdentity, identity.matches(self.path) {
            // Do not recursively remove a replaced directory or unlink a foreign file/symlink.
            // The descriptor stays open until after this identity check and unlink.
            _ = unlink(self.path.path)
        }
        try? self.handle?.close()
        self.handle = nil
        self.task?.cancel()
        self.task = nil
        self.session?.invalidateAndCancel()
        self.session = nil
        self.fileIdentity = nil
        if shouldNotify { self.completion(error) }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse, completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        guard !self.finished, !self.completionGate.isCancelled, self.policyAllows(), let response = response as? HTTPURLResponse else {
            completionHandler(.cancel)
            self.finish(.network)
            return
        }
        guard response.statusCode == 200 else {
            completionHandler(.cancel)
            self.finish(.http(response.statusCode))
            return
        }
        guard response.expectedContentLength < 0 || response.expectedContentLength == self.expectedBytes else {
            completionHandler(.cancel)
            self.finish(response.expectedContentLength > self.expectedBytes ? .tooLarge : .badSignature)
            return
        }
        self.acceptedResponse = true
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard !self.finished, self.acceptedResponse, let handle = self.handle else { return }
        guard !self.completionGate.isCancelled else { self.finish(.cancelled, notify: false); return }
        guard self.policyAllows() else { self.finish(.network); return }
        guard Int64(data.count) <= self.expectedBytes - self.received else { self.finish(.tooLarge); return }
        do {
            try handle.write(contentsOf: data)
            self.hasher.update(data: data)
            self.received += Int64(data.count)
            if self.lastReported < 0 || self.received - self.lastReported >= 1024 * 1024 || self.received == self.expectedBytes {
                self.lastReported = self.received
                if !self.completionGate.isCancelled { self.event(.progress(self.received)) }
            }
        } catch {
            self.finish(.network)
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        guard !self.finished, !self.completionGate.isCancelled, self.policyAllows(), let url = request.url, url.scheme?.lowercased() == "https", url.host != nil, url.user == nil, url.password == nil else {
            completionHandler(nil)
            self.finish(.network)
            return
        }
        var redirected = request
        redirected.httpShouldHandleCookies = false
        completionHandler(redirected)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard !self.finished else { return }
        guard !self.completionGate.isCancelled else { self.finish(.cancelled, notify: false); return }
        guard self.policyAllows() else { self.finish(.network); return }
        if let error {
            self.finish((error as? URLError)?.code == .cancelled ? .cancelled : .network)
            return
        }
        let digest = self.hasher.finalize().map { String(format: "%02x", $0) }.joined()
        guard self.acceptedResponse, self.received == self.expectedBytes, digest == self.sha256 else {
            self.finish(.badSignature)
            return
        }
        let completedFile: GGVerifiedDownloadFile
        do {
            guard let handle = self.handle else { self.finish(.network); return }
            try handle.synchronize()
            guard GGFileIntegrity.verify(self.path, handle: handle, expectedBytes: self.expectedBytes, sha256: self.sha256, isCancelled: { self.completionGate.isCancelled || !self.policyAllows() }) else {
                self.finish(.badSignature)
                return
            }
            guard !self.completionGate.isCancelled else { self.finish(.cancelled, notify: false); return }
            guard let identity = self.fileIdentity else { self.finish(.network); return }
            let retainedFd = dup(handle.fileDescriptor)
            guard retainedFd >= 0 else { self.finish(.network); return }
            completedFile = GGVerifiedDownloadFile(path: self.path, handle: FileHandle(fileDescriptor: retainedFd, closeOnDealloc: true), identity: identity, expectedBytes: self.expectedBytes, sha256: self.sha256, policyAllows: self.policyAllows)
            try handle.close()
            self.handle = nil
        } catch {
            self.finish(.network)
            return
        }
        // verify() already checked policy before its final stat/path snapshot. No caller
        // callbacks afterwards: they could invalidate the very bytes just verified.
        guard self.fileIdentity?.matches(self.path) == true else { self.finish(.badSignature); return }
        guard self.completionGate.tryComplete() else { self.finish(.cancelled, notify: false); return }
        // Become terminal and relinquish staging BEFORE calling user code. A synchronous
        // disposal from .complete must neither delete the file nor produce a second terminal event.
        self.finish(nil, notify: false)
        self.event(.complete(completedFile))
        self.completion(nil)
    }
}

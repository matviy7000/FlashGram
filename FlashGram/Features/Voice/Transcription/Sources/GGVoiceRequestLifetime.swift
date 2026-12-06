import Foundation

/// A manual request belongs to the exact chat screen, not merely to a peer or account.
/// The registry is weak: it cannot keep a bubble or a closed chat alive.
public final class GGVoiceRequestLifetime {
    private final class WeakRequest {
        weak var value: GGVoiceRequestLifetime?
        init(_ value: GGVoiceRequestLifetime) { self.value = value }
    }
    private static let registryLock = NSLock()
    private static var requests: [UUID: WeakRequest] = [:]
    private let id = UUID()
    private weak var owner: AnyObject?
    private let lock = NSLock()
    private var active = true
    private var onCancel: (() -> Void)?

    public init(owner: AnyObject?, onCancel: @escaping () -> Void) {
        self.owner = owner
        self.onCancel = onCancel
        Self.registryLock.lock()
        Self.requests = Self.requests.filter { $0.value.value != nil }
        Self.requests[self.id] = WeakRequest(self)
        Self.registryLock.unlock()
    }

    deinit { self.finish() }

    public var isActive: Bool {
        self.lock.lock()
        defer { self.lock.unlock() }
        return self.active
    }

    /// End normally (or dispose on reuse) without changing the bubble's presentation.
    public func finish() { self.end(notify: false) }

    public func cancel() { self.end(notify: true) }

    private func end(notify: Bool) {
        self.lock.lock()
        guard self.active else { self.lock.unlock(); return }
        self.active = false // stale callbacks fail BEFORE cancellation calls user code
        let callback = notify ? self.onCancel : nil
        self.onCancel = nil
        self.lock.unlock()
        Self.registryLock.lock()
        Self.requests.removeValue(forKey: self.id)
        Self.registryLock.unlock()
        callback?()
    }

    /// Called from the chat's willDisappear hook; auto-caption jobs are not registered here.
    public static func cancel(owner: AnyObject) {
        self.registryLock.lock()
        let requests = self.requests.values.compactMap { $0.value }
        self.registryLock.unlock()
        for request in requests where request.owner === owner { request.cancel() }
    }
}

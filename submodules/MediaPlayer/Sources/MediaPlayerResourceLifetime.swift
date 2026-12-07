import Foundation

/// A local-resource read reservation. Release only after terminal audio shutdown,
/// not when pause is enqueued or a status/source subscription is disposed.
public final class MediaPlayerResourceLease {
    private let lock = NSLock()
    private var releaseImpl: (() -> Void)?

    init(release: @escaping () -> Void) { self.releaseImpl = release }

    public func release() {
        self.lock.lock()
        let release = self.releaseImpl
        self.releaseImpl = nil
        self.lock.unlock()
        release?()
    }

    deinit { self.release() }
}

final class MediaPlayerResourceRegistry {
    private struct Entry {
        var readers = 0
        var removals = 0
    }
    private let condition = NSCondition()
    private var entries: [String: Entry] = [:]

    func acquire(path: String) -> MediaPlayerResourceLease? {
        self.condition.lock()
        var entry = self.entries[path] ?? Entry()
        guard entry.removals == 0 else { self.condition.unlock(); return nil }
        entry.readers += 1
        self.entries[path] = entry
        self.condition.unlock()
        return MediaPlayerResourceLease { [self] in
            self.condition.lock()
            if var entry = self.entries[path] {
                entry.readers -= 1
                if entry.readers == 0 && entry.removals == 0 { self.entries.removeValue(forKey: path) }
                else { self.entries[path] = entry }
            }
            self.condition.broadcast()
            self.condition.unlock()
        }
    }

    /// Run on a file-IO worker, never the main/player/renderer queue. Reserving the
    /// removal excludes new readers, including while waiting for existing ones.
    /// onReserved is an internal deterministic synchronization seam for host tests.
    func remove(path: String, onReserved: (() -> Void)? = nil, action: () throws -> Void) rethrows {
        self.condition.lock()
        var entry = self.entries[path] ?? Entry()
        entry.removals += 1
        self.entries[path] = entry
        self.condition.unlock()
        onReserved?()
        self.condition.lock()
        while self.entries[path]!.readers != 0 { self.condition.wait() }
        // Keep the reservation, but not the registry lock, across filesystem IO.
        self.condition.unlock()
        defer {
            self.condition.lock()
            var entry = self.entries[path]!
            entry.removals -= 1
            if entry.readers == 0 && entry.removals == 0 { self.entries.removeValue(forKey: path) }
            else { self.entries[path] = entry }
            self.condition.broadcast()
            self.condition.unlock()
        }
        try action()
    }
}

public enum MediaPlayerResourceFile {
    private static let registry = MediaPlayerResourceRegistry()

    public static func acquire(path: String) -> MediaPlayerResourceLease? {
        return self.registry.acquire(path: path)
    }

    /// Blocks only the caller's file-IO worker until all owning players confirm
    /// terminal shutdown. Callers must serialize their own copies and removals.
    public static func remove(path: String, action: () throws -> Void) rethrows {
        try self.registry.remove(path: path, action: action)
    }

    // Integration tests must observe the production reservation, not a separate
    // registry or a timing-based guess about when its IO worker started waiting.
    static func remove(path: String, onReserved: @escaping () -> Void, action: () throws -> Void) rethrows {
        try self.registry.remove(path: path, onReserved: onReserved, action: action)
    }
}

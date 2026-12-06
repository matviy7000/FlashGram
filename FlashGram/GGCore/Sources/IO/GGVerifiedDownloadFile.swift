import Darwin
import Foundation

/// Owns verified staging across asynchronous delivery. Dropping an undelivered event cleans it up.
/// The writer is closed; a retained descriptor keeps its inode alive until install/discard.
public final class GGVerifiedDownloadFile {
    let path: URL
    private let identity: GGFileIdentity
    private let expectedBytes: Int64
    private let sha256: String
    private let policyAllows: () -> Bool
    private let lock = NSLock()
    private var handle: FileHandle?

    init(path: URL, handle: FileHandle, identity: GGFileIdentity, expectedBytes: Int64, sha256: String, policyAllows: @escaping () -> Bool) {
        self.path = path
        self.handle = handle
        self.identity = identity
        self.expectedBytes = expectedBytes
        self.sha256 = sha256
        self.policyAllows = policyAllows
    }

    deinit { self.discard() }

    private func takeHandle() -> FileHandle? {
        self.lock.lock()
        defer { self.lock.unlock() }
        let handle = self.handle
        self.handle = nil
        return handle
    }

    /// Single-use atomic rename after rechecking the original descriptor and connection policy.
    /// A failed install discards only our own regular staging file, never a replacement.
    /// Install/discard race at takeHandle(): whichever consumes ownership first wins.
    public func install(to destination: URL) -> Bool {
        guard let handle = self.takeHandle() else { return false }
        var renamed = false
        defer {
            if !renamed, self.identity.matches(self.path) { _ = unlink(self.path.path) }
            try? handle.close()
        }
        guard destination.isFileURL, destination.standardizedFileURL != self.path.standardizedFileURL,
            self.policyAllows(),
            GGFileIntegrity.verify(self.path, handle: handle, expectedBytes: self.expectedBytes, sha256: self.sha256, isCancelled: { !self.policyAllows() }),
            self.identity.matches(self.path) else { return false }
        // verify() calls the final policy BEFORE its filesystem snapshot. Do not call it
        // again afterwards: a callback can mutate even the same inode's hashed content.
        // No caller callback between the final identity check and rename. These remain two
        // syscalls; the model directory must stay app-private, with serialized writers.
        guard rename(self.path.path, destination.path) == 0 else { return false }
        renamed = true
        return self.identity.matches(destination)
    }

    /// May be called early, otherwise deinit provides the same cleanup independently of signal delivery.
    public func discard() {
        guard let handle = self.takeHandle() else { return }
        if self.identity.matches(self.path) { _ = unlink(self.path.path) }
        try? handle.close()
    }
}

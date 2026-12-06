import CryptoKit
import Darwin
import Foundation

/// A retained descriptor keeps this inode alive while its staging path is checked/removed.
struct GGFileIdentity {
    private let device: dev_t
    private let inode: ino_t

    init?(fileDescriptor: Int32) {
        var info = stat()
        guard fstat(fileDescriptor, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else { return nil }
        self.device = info.st_dev
        self.inode = info.st_ino
    }

    func matches(_ url: URL) -> Bool {
        var info = stat()
        return url.isFileURL && lstat(url.path, &info) == 0 && (info.st_mode & S_IFMT) == S_IFREG
            && info.st_dev == self.device && info.st_ino == self.inode
    }
}

/// Bounded-memory verification of an existing, regular file. Never follows a symlink.
public enum GGFileIntegrity {
    /// Nonrecursive cleanup: refuses symlinks, directories, FIFOs and replacement inodes.
    @discardableResult
    public static func removeRegularFile(_ url: URL) -> Bool {
        guard url.isFileURL else { return false }
        let fd = open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
        guard fd >= 0 else { return false }
        defer { _ = close(fd) }
        guard let identity = GGFileIdentity(fileDescriptor: fd), identity.matches(url) else { return false }
        return unlink(url.path) == 0
    }

    public static func isSHA256(_ value: String) -> Bool {
        return value.utf8.count == 64 && value.utf8.allSatisfy { byte in
            return (48 ... 57).contains(byte) || (65 ... 70).contains(byte) || (97 ... 102).contains(byte)
        }
    }

    public static func verify(_ url: URL, expectedBytes: Int64, sha256: String, isCancelled: () -> Bool = { false }) -> Bool {
        guard url.isFileURL, expectedBytes > 0, self.isSHA256(sha256), !isCancelled() else { return false }
        let fd = open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
        guard fd >= 0 else { return false }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? handle.close() }
        return self.verify(url, handle: handle, expectedBytes: expectedBytes, sha256: sha256, isCancelled: isCancelled)
    }

    /// Borrows the download's original read/write descriptor; a replacement path is never reopened.
    /// The caller keeps it alive through cleanup, and closes it before handing the file over.
    static func verify(_ url: URL, handle: FileHandle, expectedBytes: Int64, sha256: String, isCancelled: () -> Bool) -> Bool {
        guard url.isFileURL, expectedBytes > 0, self.isSHA256(sha256) else { return false }
        let fd = handle.fileDescriptor
        var before = stat()
        guard fstat(fd, &before) == 0, (before.st_mode & S_IFMT) == S_IFREG, before.st_size == expectedBytes else { return false }
        var hash = SHA256()
        var received: Int64 = 0
        do {
            try handle.seek(toOffset: 0)
            while received < expectedBytes {
                guard !isCancelled(), let data = try handle.read(upToCount: Int(min(256 * 1024, expectedBytes - received))), !data.isEmpty else { return false }
                hash.update(data: data)
                received += Int64(data.count)
            }
            guard !isCancelled(), (try handle.read(upToCount: 1))?.isEmpty ?? true else { return false }
        } catch {
            return false
        }
        // Call user policy/cancellation code BEFORE the final filesystem snapshot: it may
        // itself replace the path or mutate the already-hashed inode while returning false.
        let digest = hash.finalize().map { String(format: "%02x", $0) }.joined()
        guard !isCancelled(), digest == sha256.lowercased() else { return false }
        var after = stat()
        var named = stat()
        guard fstat(fd, &after) == 0, before.st_size == after.st_size,
            before.st_mtimespec.tv_sec == after.st_mtimespec.tv_sec,
            before.st_mtimespec.tv_nsec == after.st_mtimespec.tv_nsec,
            before.st_ctimespec.tv_sec == after.st_ctimespec.tv_sec,
            before.st_ctimespec.tv_nsec == after.st_ctimespec.tv_nsec,
            // Hashing a descriptor is not verification of a path that was replaced during the read.
            lstat(url.path, &named) == 0, (named.st_mode & S_IFMT) == S_IFREG,
            named.st_dev == after.st_dev, named.st_ino == after.st_ino else { return false }
        return true
    }
}

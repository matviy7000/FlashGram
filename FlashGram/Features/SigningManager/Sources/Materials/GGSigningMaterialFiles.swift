import Darwin
import Foundation

enum GGSigningMaterialFiles {
    /// Coordinated, security-scoped, bounded read. Never copies a PKCS#12 to our filesystem.
    static func read(_ url: URL, byteLimit: Int, cancellation: GGSigningCancellation) throws -> Data {
        guard url.isFileURL else { throw GGSigningMaterialError.file }
        try cancellation.check()
        let accessed = url.startAccessingSecurityScopedResource()
        defer { if accessed { url.stopAccessingSecurityScopedResource() } }
        var coordinationError: NSError?
        var result: Result<Data, Error>?
        NSFileCoordinator().coordinate(readingItemAt: url, options: .withoutChanges, error: &coordinationError) { source in
            result = Result { try self.localRead(source, byteLimit: byteLimit, cancellation: cancellation) }
        }
        guard coordinationError == nil, let result else { throw GGSigningMaterialError.file }
        return try result.get()
    }

    static func localRead(_ url: URL, byteLimit: Int, cancellation: GGSigningCancellation) throws -> Data {
        try cancellation.check()
        guard url.isFileURL else { throw GGSigningMaterialError.file }
        guard byteLimit > 0, byteLimit <= GGSigningIdentity.pkcs12ByteLimit else { throw GGSigningMaterialError.limit }
        let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        guard values.isRegularFile == true, values.isSymbolicLink != true, let size = values.fileSize, size > 0 else {
            throw GGSigningMaterialError.file
        }
        guard size <= byteLimit else { throw GGSigningMaterialError.limit }
        // The pathname check alone races a link replacement. Validate the opened descriptor too.
        let descriptor = url.withUnsafeFileSystemRepresentation { path -> Int32 in
            guard let path else { return -1 }
            // A provider can replace the checked file with a FIFO before open.
            // Do not block waiting for a writer; fstat below rejects non-regular files.
            return open(path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        }
        guard descriptor >= 0 else { throw GGSigningMaterialError.file }
        var properties = stat()
        guard fstat(descriptor, &properties) == 0, properties.st_mode & S_IFMT == S_IFREG,
              properties.st_size == Int64(size) else {
            close(descriptor)
            throw GGSigningMaterialError.file
        }
        let file = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        defer { try? file.close() }
        var data = Data()
        while let chunk = try file.read(upToCount: min(64 * 1_024, byteLimit - data.count + 1)), !chunk.isEmpty {
            try cancellation.check()
            guard chunk.count <= byteLimit - data.count else { throw GGSigningMaterialError.limit }
            data.append(chunk)
        }
        guard data.count == size else { throw GGSigningMaterialError.file }
        try cancellation.check()
        return data
    }
}

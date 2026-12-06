import Foundation

protocol GGSigningIPAReader {
    func analyze(_ url: URL, store: GGSigningLibraryStore, cancellation: GGSigningCancellation,
                 progress: (Double) -> Void) throws -> GGSigningStorage.Pending
}

/// Called only after Add to Library. Selection does not acquire a scope, coordinate a
/// provider download, read metadata, copy bytes or inspect the archive.
struct GGSigningCoordinatedIPAReader: GGSigningIPAReader {
    func analyze(_ url: URL, store: GGSigningLibraryStore, cancellation: GGSigningCancellation,
                 progress: (Double) -> Void) throws -> GGSigningStorage.Pending {
        try cancellation.check()
        let accessed = url.startAccessingSecurityScopedResource()
        defer { if accessed { url.stopAccessingSecurityScopedResource() } }
        var coordinationError: NSError?
        var analysis: Result<GGSigningStorage.Pending, Error>?
        NSFileCoordinator().coordinate(readingItemAt: url, options: .withoutChanges, error: &coordinationError) { source in
            analysis = Result {
                try cancellation.check()
                return try store.analyze(source: source, cancellation: cancellation, progress: progress)
            }
        }
        // A provider can return an error after the accessor; don't strand an analyzed copy.
        if let coordinationError {
            if case let .success(pending)? = analysis { try? store.discard(pending) }
            throw coordinationError
        }
        guard let analysis else { throw GGSigningError.storage }
        return try analysis.get()
    }
}

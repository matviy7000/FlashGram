import Foundation

/// Serial-worker boundary, injectable without touching the user's library.
protocol GGSigningLibraryStore {
    func prepare() throws
    func load() throws -> [GGSigningApplication]
    func analyze(source: URL, cancellation: GGSigningCancellation, progress: (Double) -> Void) throws -> GGSigningStorage.Pending
    func commit(_ pending: GGSigningStorage.Pending, cancellation: GGSigningCancellation) throws
    func discard(_ pending: GGSigningStorage.Pending) throws
    func remove(id: UUID) throws
    func iconURL(id: UUID) -> URL
    func createExport(id: UUID, cancellation: GGSigningCancellation) throws -> URL
    func discardExport(_ url: URL) throws
}

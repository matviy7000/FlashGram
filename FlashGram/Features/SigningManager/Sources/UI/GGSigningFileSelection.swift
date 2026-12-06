import Foundation

/// One Files presentation in one owning-controller lifetime. Keeping a URL or an
/// error callback alive does not authorize it to act on a later presentation.
struct GGSigningFileSelection: Equatable {
    let id = UUID()
    let generation: UInt64
}

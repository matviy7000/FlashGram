import SwiftSignalKit

private final class MediaPlayerValuePublication {
    private let valid = Atomic<Bool>(value: true)

    var isValid: Bool { return self.valid.with { $0 } }

    func invalidate() {
        let _ = self.valid.swap(false)
    }
}

/// Writes are serialized on the player queue; public status subscriptions may read
/// from any queue. Promise copies its observers before synchronous delivery, so a
/// nested control must revoke the old snapshot for the remaining observers/cache.
/// Only snapshots enter this Promise, never live sources or their disposables.
final class MediaPlayerValue<Value> {
    private var publication = MediaPlayerValuePublication()
    private let promise = Promise<(MediaPlayerValuePublication, Value)>()

    var signal: Signal<Value, NoError> {
        return self.promise.get()
        |> filter { $0.0.isValid }
        |> map { $0.1 }
    }

    /// False means an observer synchronously superseded this publication.
    @discardableResult
    func set(_ value: Value) -> Bool {
        self.publication.invalidate()
        let publication = MediaPlayerValuePublication()
        self.publication = publication
        self.promise.set(.single((publication, value)))
        return publication.isValid
    }

    func invalidate() {
        self.publication.invalidate()
    }

    deinit { self.invalidate() }
}

import Foundation
import SwiftSignalKit

/// Main-queue publication of playback state. Promise delivers synchronously to a
/// copied subscriber list: a nested publication must invalidate the old value for
/// subscribers that have not received it yet. Only single values enter the Promise;
/// the owner keeps live status subscriptions in separate MetaDisposables.
final class SharedMediaPlayerValue<Value> {
    private var publication = SharedMediaPlayerGuard()
    private let promise = Promise<(SharedMediaPlayerGuard, Value)>()

    init() {}

    init(_ value: Value) {
        self.set(value)
    }

    var signal: Signal<Value, NoError> {
        return self.promise.get()
        |> filter { $0.0.isValid }
        |> map { $0.1 }
    }

    /// False means an observer synchronously superseded this publication.
    @discardableResult
    func set(_ value: Value) -> Bool {
        self.publication.invalidate()
        let publication = SharedMediaPlayerGuard()
        self.publication = publication
        self.promise.set(.single((publication, value)))
        return publication.isValid
    }

    func invalidate() {
        self.publication.invalidate()
    }

    deinit {
        self.invalidate()
    }
}

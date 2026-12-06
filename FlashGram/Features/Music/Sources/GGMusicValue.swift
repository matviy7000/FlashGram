import Foundation
import SwiftSignalKit

/// Main-queue snapshots. Promise copies its observers before synchronous delivery;
/// a nested mutation must revoke the outer value for every remaining observer.
/// Owners keep live sources in separate disposables, never in this Promise.
final class GGMusicValue<Value> {
    private var publication = UUID()
    private let promise = Promise<(UUID, Value)>()

    init() {}

    init(_ value: Value) {
        self.set(value)
    }

    var signal: Signal<Value, NoError> {
        return self.promise.get()
        |> filter { [weak self] in self?.publication == $0.0 }
        |> map { $0.1 }
    }

    /// False means an observer synchronously superseded this publication.
    @discardableResult
    func set(_ value: Value) -> Bool {
        let publication = UUID()
        self.publication = publication
        self.promise.set(.single((publication, value)))
        return self.publication == publication
    }

    /// Revoke delivery/cache before disposal or cancellation can call observers.
    func invalidate() {
        self.publication = UUID()
    }

    deinit { self.invalidate() }
}

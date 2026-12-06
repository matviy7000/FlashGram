import SwiftSignalKit

/// Shared across attempts: a rejected write may be retried, but a changed/restored
/// library must never regain permission during or between those attempts.
private final class GGMusicLibraryActionLifetime<Value: Equatable> {
    private let expected: Value
    private let valid = Atomic<Bool>(value: true)
    private let subscription = MetaDisposable()

    init(expected: Value, changes: Signal<Value, NoError>) {
        self.expected = expected
        let valid = self.valid
        self.subscription.set(changes.start(next: { value in
            if value != expected { let _ = valid.swap(false) }
        }))
    }

    var isValid: Bool { return self.valid.with { $0 } }

    func matches(_ current: Value) -> Bool {
        guard current == self.expected else {
            let _ = self.valid.swap(false)
            return false
        }
        return self.isValid
    }

    deinit {
        let _ = self.valid.swap(false)
        self.subscription.dispose()
    }
}

/// A one-shot confirmation belongs to the library snapshot shown when it opened.
/// Observe on the writer's thread, without a UI queue hop or disposal while consuming.
final class GGMusicLibraryAction<Value: Equatable> {
    private let lifetime: GGMusicLibraryActionLifetime<Value>
    private let consumed = Atomic<Bool>(value: false)
    private let successorIssued = Atomic<Bool>(value: false)

    init(expected: Value, changes: Signal<Value, NoError>) {
        self.lifetime = GGMusicLibraryActionLifetime(expected: expected, changes: changes)
    }

    private init(lifetime: GGMusicLibraryActionLifetime<Value>) {
        self.lifetime = lifetime
    }

    /// Recheck after synchronous effects without consuming or renewing permission.
    func isCurrent(if current: Value) -> Bool {
        return self.lifetime.matches(current)
    }

    /// Recheck the store too, including a change racing subscription setup/consumption.
    func consume(if current: Value) -> Bool {
        guard self.lifetime.matches(current), !self.consumed.swap(true) else { return false }
        return self.lifetime.isValid
    }

    /// Only a rejected mutation may request a fresh one-shot attempt. It shares the
    /// original observation, so there is no unsubscribe/resubscribe revocation gap.
    func retryAfterRejectedMutation(if current: Value) -> GGMusicLibraryAction<Value>? {
        return self.successor(if: current)
    }

    /// Transfer the picker authorization to its import screen. Dismissal may reenter
    /// settings; the successor keeps the original snapshot and its terminal observation.
    func continuationAfterNavigation(if current: Value) -> GGMusicLibraryAction<Value>? {
        return self.successor(if: current)
    }

    private func successor(if current: Value) -> GGMusicLibraryAction<Value>? {
        guard self.lifetime.matches(current), self.consumed.with({ $0 }), !self.successorIssued.swap(true), self.lifetime.isValid else { return nil }
        return GGMusicLibraryAction(lifetime: self.lifetime)
    }
}

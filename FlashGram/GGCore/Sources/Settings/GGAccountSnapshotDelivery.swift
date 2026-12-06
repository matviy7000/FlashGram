import Foundation

/// Admission alone cannot order callbacks: a writer may pause after passing a
/// version gate and resume after a newer writer delivered. One drainer per
/// subscription orders delivery, without locking around client code or making
/// concurrent/reentrant writers wait for it. Superseded pending values coalesce.
final class GGAccountSnapshotDelivery<Value: Equatable> {
    private let lock = GGUnfairLock()
    private var lastRevision: UInt64?
    private var pending: GGAccountSettingSnapshot<Value>?
    private var delivering = false
    private var disposed = false

    func put(_ snapshot: GGAccountSettingSnapshot<Value>, deliver: (GGAccountSettingSnapshot<Value>) -> Void) {
        self.lock.lock()
        guard !self.disposed, self.lastRevision.map({ snapshot.revision > $0 }) ?? true else {
            self.lock.unlock()
            return
        }
        self.lastRevision = snapshot.revision
        if self.delivering {
            let previous = self.pending
            self.pending = snapshot
            self.lock.unlock()
            // A replaced value may own objects whose deinit reenters settings.
            withExtendedLifetime(previous) {}
            return
        }
        self.delivering = true
        self.lock.unlock()

        var next: GGAccountSettingSnapshot<Value>? = snapshot
        while let value = next {
            deliver(value)
            self.lock.lock()
            next = self.pending
            self.pending = nil
            if next == nil { self.delivering = false }
            self.lock.unlock()
            withExtendedLifetime(value) {}
        }
    }

    func dispose() {
        self.lock.lock()
        self.disposed = true
        let pending = self.pending
        self.pending = nil
        self.lock.unlock()
        withExtendedLifetime(pending) {}
    }
}

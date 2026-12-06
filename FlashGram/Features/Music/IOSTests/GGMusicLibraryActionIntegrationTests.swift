import Foundation
import XCTest
import Postbox
import SwiftSignalKit
import TelegramCore
@testable import GGCore
@testable import GGMusic

/// Real settings registration/publication and the shipped music library. No fake
/// revision values, AccountContext, network requests or logged-in account are needed.
final class GGMusicLibraryActionIntegrationTests: GGMusicTestCase {
    private let account = GGAccountID(rawValue: 7_810_001)
    private var directory: URL!

    override func setUp() {
        super.setUp()
        ggMusicOnMain {
            self.directory = FileManager.default.temporaryDirectory.appendingPathComponent("GGMusicLibraryActions-\(UUID().uuidString)", isDirectory: true)
            try? FileManager.default.createDirectory(at: self.directory, withIntermediateDirectories: true)
            let _ = GGMusicLibrary.playlists
            GGSettingsStore.shared.registerAccount(self.account, basePath: self.directory.path)
            XCTAssertEqual(GGMusicLibrary.playlists.value(for: self.account), [])
        }
    }

    override func tearDown() {
        ggMusicOnMain {
            GGSettingsStore.shared.unregisterAccount(self.account)
            GGSettingsStore.shared.flushSynchronously()
            try? FileManager.default.removeItem(at: self.directory)
            self.directory = nil
        }
        super.tearDown()
    }

    private var snapshot: GGAccountSettingSnapshot<[GGMusicPlaylist]> {
        return GGMusicLibrary.playlists.snapshot(for: self.account)
    }

    private func action() -> GGMusicLibraryAction<GGAccountSettingSnapshot<[GGMusicPlaylist]>> {
        return GGMusicLibraryAction(expected: self.snapshot, changes: GGMusicLibrary.playlists.snapshots(for: self.account))
    }

    func testNestedRestorationRevokesEvenWhenLegacySignalDoesNotDeliverChange() {
        ggMusicOnMain {
            let shown = GGMusicFixtures.playlist([GGMusicFixtures.track()])
            var changed = shown
            changed.title = "Temporary replacement"
            XCTAssertTrue(GGMusicLibrary.save([shown], for: self.account))
            let writer = GGMusicLibrary.playlists.signal(for: self.account).start(next: { values in
                if values == [changed] { XCTAssertTrue(GGMusicLibrary.save([shown], for: self.account)) }
            })
            var delivered: [[GGMusicPlaylist]] = []
            let observer = GGMusicLibrary.playlists.signal(for: self.account).start(next: { delivered.append($0) })
            defer { writer.dispose(); observer.dispose() }
            let initial = self.snapshot
            let action = self.action()
            // writer precedes action/observer, superseding the temporary value in delivery.
            XCTAssertFalse(GGMusicLibrary.save([changed], for: self.account))
            XCTAssertEqual(delivered, [[shown]])
            XCTAssertEqual(self.snapshot.value, initial.value)
            XCTAssertNotEqual(self.snapshot, initial)
            XCTAssertFalse(action.consume(if: self.snapshot))
            XCTAssertFalse(action.consume(if: initial))
        }
    }

    func testAtomicRecheckRevokesPlaybackOrRemovalAfterUndeliveredRestoration() {
        ggMusicOnMain {
            let shown = GGMusicFixtures.playlist([GGMusicFixtures.track()])
            var changed = shown
            changed.title = "Changed during detach"
            XCTAssertTrue(GGMusicLibrary.save([shown], for: self.account))
            let initial = self.snapshot
            let action = GGMusicLibraryAction(expected: initial, changes: .never())
            XCTAssertTrue(action.consume(if: initial))
            XCTAssertTrue(GGMusicLibrary.save([changed], for: self.account))
            XCTAssertTrue(GGMusicLibrary.save([shown], for: self.account))
            XCTAssertEqual(self.snapshot.value, initial.value)
            XCTAssertFalse(action.isCurrent(if: self.snapshot))
            XCTAssertFalse(action.isCurrent(if: initial))
        }
    }

    func testRejectedLibrarySavePreservesIdentityAndAllowsOnlyOneRetry() throws {
        try ggMusicOnMain {
            let shown = GGMusicFixtures.playlist([GGMusicFixtures.track()])
            XCTAssertTrue(GGMusicLibrary.save([shown], for: self.account))
            let initial = self.snapshot
            let action = self.action()
            XCTAssertTrue(action.consume(if: initial))
            XCTAssertFalse(GGMusicLibrary.save([shown, shown], for: self.account))
            XCTAssertEqual(self.snapshot, initial)
            let retry = try XCTUnwrap(action.retryAfterRejectedMutation(if: self.snapshot))
            XCTAssertNil(action.retryAfterRejectedMutation(if: self.snapshot))
            XCTAssertTrue(retry.consume(if: self.snapshot))
            var accepted = shown
            accepted.title = "Accepted retry"
            XCTAssertTrue(GGMusicLibrary.save([accepted], for: self.account))
            XCTAssertFalse(retry.isCurrent(if: self.snapshot))
            XCTAssertFalse(action.isCurrent(if: self.snapshot))
        }
    }

    func testRejectedUnregisteredAccountWriteDoesNotPublishAndCanRetryIfIdentityStaysCurrent() throws {
        try ggMusicOnMain {
            GGSettingsStore.shared.unregisterAccount(self.account)
            let shown = self.snapshot
            let action = self.action()
            let playlist = GGMusicFixtures.playlist([GGMusicFixtures.track()])
            XCTAssertTrue(action.consume(if: shown))
            XCTAssertFalse(GGMusicLibrary.save([playlist], for: self.account))
            XCTAssertEqual(self.snapshot, shown)
            let retry = try XCTUnwrap(action.retryAfterRejectedMutation(if: self.snapshot))
            GGSettingsStore.shared.registerAccount(self.account, basePath: self.directory.path)
            XCTAssertEqual(self.snapshot, shown)
            XCTAssertTrue(retry.consume(if: self.snapshot))
            XCTAssertTrue(GGMusicLibrary.save([playlist], for: self.account))
        }
    }

    func testNestedRestorationBetweenRetryAttemptsNeverRestoresPermission() throws {
        try ggMusicOnMain {
            let shown = GGMusicFixtures.playlist([GGMusicFixtures.track()])
            var changed = shown
            changed.title = "Nested replacement"
            XCTAssertTrue(GGMusicLibrary.save([shown], for: self.account))
            let writer = GGMusicLibrary.playlists.signal(for: self.account).start(next: { values in
                if values == [changed] { XCTAssertTrue(GGMusicLibrary.save([shown], for: self.account)) }
            })
            defer { writer.dispose() }
            let action = self.action()
            XCTAssertTrue(action.consume(if: self.snapshot))
            XCTAssertFalse(GGMusicLibrary.save([shown, shown], for: self.account))
            let retry = try XCTUnwrap(action.retryAfterRejectedMutation(if: self.snapshot))
            XCTAssertFalse(GGMusicLibrary.save([changed], for: self.account))
            XCTAssertEqual(self.snapshot.value, [shown])
            XCTAssertFalse(retry.consume(if: self.snapshot))
            XCTAssertNil(retry.retryAfterRejectedMutation(if: self.snapshot))
            XCTAssertNil(retry.continuationAfterNavigation(if: self.snapshot))
        }
    }

    func testDefaultAccountRemovalRevokesWithoutLegacyValueChange() {
        ggMusicOnMain {
            let initial = self.snapshot
            let action = self.action()
            var delivered: [[GGMusicPlaylist]] = []
            let observer = GGMusicLibrary.playlists.signal(for: self.account).start(next: { delivered.append($0) })
            defer { observer.dispose() }
            GGSettingsStore.shared.unregisterAccount(self.account)
            XCTAssertEqual(self.snapshot.value, initial.value)
            XCTAssertNotEqual(self.snapshot, initial)
            XCTAssertEqual(delivered, [[]])
            GGSettingsStore.shared.registerAccount(self.account, basePath: self.directory.path)
            XCTAssertFalse(action.consume(if: self.snapshot))
        }
    }

    func testSameDiskValueAfterLogoutCannotReviveConfirmation() {
        ggMusicOnMain {
            let shown = GGMusicFixtures.playlist([GGMusicFixtures.track()])
            XCTAssertTrue(GGMusicLibrary.save([shown], for: self.account))
            GGSettingsStore.shared.flushSynchronously()
            let initial = self.snapshot
            let action = self.action()
            GGSettingsStore.shared.unregisterAccount(self.account)
            GGSettingsStore.shared.registerAccount(self.account, basePath: self.directory.path)
            XCTAssertEqual(self.snapshot.value, initial.value)
            XCTAssertNotEqual(self.snapshot, initial)
            XCTAssertFalse(action.consume(if: self.snapshot))
        }
    }

    func testPickerContinuationCannotReplaceOriginalSnapshotWithRestoredLibrary() throws {
        try ggMusicOnMain {
            let shown = GGMusicFixtures.playlist([GGMusicFixtures.track()])
            var changed = shown
            changed.title = "Changed during navigation"
            XCTAssertTrue(GGMusicLibrary.save([shown], for: self.account))
            let picker = self.action()
            XCTAssertTrue(picker.consume(if: self.snapshot))
            let continuation = try XCTUnwrap(picker.continuationAfterNavigation(if: self.snapshot))
            XCTAssertTrue(GGMusicLibrary.save([changed], for: self.account))
            XCTAssertTrue(GGMusicLibrary.save([shown], for: self.account))
            XCTAssertNil(picker.continuationAfterNavigation(if: self.snapshot))
            XCTAssertFalse(continuation.consume(if: self.snapshot))
        }
    }

    func testAnotherAccountMutationAndEqualWriteKeepConfirmationCurrent() {
        ggMusicOnMain {
            let other = GGAccountID(rawValue: 7_810_002)
            let path = self.directory.appendingPathComponent("other", isDirectory: true)
            try? FileManager.default.createDirectory(at: path, withIntermediateDirectories: true)
            GGSettingsStore.shared.registerAccount(other, basePath: path.path)
            defer { GGSettingsStore.shared.unregisterAccount(other) }
            let shown = GGMusicFixtures.playlist([GGMusicFixtures.track()])
            XCTAssertTrue(GGMusicLibrary.save([shown], for: self.account))
            let initial = self.snapshot
            let action = self.action()
            XCTAssertTrue(GGMusicLibrary.save([shown], for: other))
            XCTAssertTrue(GGMusicLibrary.save([shown], for: self.account))
            XCTAssertEqual(self.snapshot, initial)
            XCTAssertTrue(action.consume(if: self.snapshot))
            XCTAssertFalse(action.consume(if: self.snapshot))
        }
    }

    func testRejectedSaveDoesNotCancelRealDownloadQueueOrItsCopyLease() {
        ggMusicOnMain {
            let track = GGMusicFixtures.track()
            let shown = GGMusicFixtures.playlist([track])
            XCTAssertTrue(GGMusicLibrary.save([shown], for: self.account))
            var lease: GGMusicFileLease?
            var removals = 0
            let downloads = GGMusicDownloads(dependencies: GGMusicDownloadDependencies(savedTracks: {
                GGMusicLibrary.playlists.value(for: self.account).flatMap(\.tracks)
            }, onlineReference: { _ in .single(.standalone(media: GGMusicFixtures.file())) },
                fetch: { _, _ in .never() },
                resourceData: { _ in .single(MediaResourceData(path: "/fixture.audio", offset: 0, size: 4, complete: true)) },
                copy: { _, _, copyLease, _ in lease = copyLease },
                remove: { _, completion in removals += 1; completion?() },
                scheduleTimeout: { _ in EmptyDisposable }))
            let library = GGMusicLibrary.playlists.signal(for: self.account).start(next: { [weak downloads] values in
                downloads?.updateTracks(values.flatMap(\.tracks))
            })
            var latest: GGMusicDownloadState?
            let progress = downloads.state.start(next: { latest = $0 })
            defer { library.dispose(); progress.dispose(); downloads.cancel() }
            downloads.start([track])
            XCTAssertEqual(lease?.isActive, true)
            let state = latest
            let action = self.action()
            XCTAssertTrue(action.consume(if: self.snapshot))
            XCTAssertFalse(GGMusicLibrary.save([shown, shown], for: self.account))
            XCTAssertEqual(latest, state)
            XCTAssertEqual(lease?.isActive, true)
            XCTAssertEqual(removals, 0)
        }
    }

    func testRevokedDownloadConfirmationPreservesAlreadyActiveCopyBeforeReset() {
        ggMusicOnMain {
            let track = GGMusicFixtures.track()
            let shown = GGMusicFixtures.playlist([track])
            var changed = shown
            changed.title = "Changed before reset"
            XCTAssertTrue(GGMusicLibrary.save([shown], for: self.account))
            let probe = GGMusicActionDownloadProbe(account: self.account)
            var latest: GGMusicDownloadState?
            let progress = probe.downloads.state.start(next: { latest = $0 })
            defer { progress.dispose(); probe.downloads.cancel() }
            probe.downloads.start([track])
            let state = latest
            let action = self.action()
            XCTAssertTrue(action.consume(if: self.snapshot))
            XCTAssertTrue(GGMusicLibrary.save([changed], for: self.account))
            XCTAssertTrue(GGMusicLibrary.save([shown], for: self.account))

            probe.downloads.start([track], isAuthorized: { action.isCurrent(if: self.snapshot) })
            XCTAssertEqual(latest, state)
            XCTAssertEqual(probe.leases.count, 1)
            XCTAssertEqual(probe.leases.first?.isActive, true)
            XCTAssertTrue(probe.removals.isEmpty)
        }
    }

    func testDisposalRestorationRevokesOriginalDownloadPermissionBeforeNewWork() {
        ggMusicOnMain {
            let track = GGMusicFixtures.track()
            let shown = GGMusicFixtures.playlist([track])
            var changed = shown
            changed.title = "Changed during disposal"
            XCTAssertTrue(GGMusicLibrary.save([shown], for: self.account))
            let probe = GGMusicActionDownloadProbe(account: self.account)
            var latest: GGMusicDownloadState?
            let progress = probe.downloads.state.start(next: { latest = $0 })
            defer { probe.onDisposal = nil; progress.dispose(); probe.downloads.cancel() }
            probe.downloads.start([track])
            let initial = self.snapshot
            // Model a store notification still pending in another callback. The
            // queue must check atomic identity, not rely only on signal delivery.
            let action = GGMusicLibraryAction(expected: initial, changes: .never())
            XCTAssertTrue(action.consume(if: initial))
            probe.onDisposal = {
                probe.onDisposal = nil
                XCTAssertEqual(probe.leases.first?.isActive, false)
                XCTAssertTrue(GGMusicLibrary.save([changed], for: self.account))
                XCTAssertTrue(GGMusicLibrary.save([shown], for: self.account))
            }

            probe.downloads.start([track], isAuthorized: { action.isCurrent(if: self.snapshot) })
            XCTAssertEqual(self.snapshot.value, initial.value)
            XCTAssertNotEqual(self.snapshot, initial)
            XCTAssertFalse(action.isCurrent(if: initial))
            XCTAssertEqual(latest?.running, false)
            XCTAssertNil(latest?.currentId)
            XCTAssertEqual(probe.resolutions, [track, track])
            XCTAssertEqual(probe.leases.count, 1)
            XCTAssertEqual(probe.leases.first?.isActive, false)
        }
    }

    func testReconciliationRestorationRevokesDownloadPermissionAfterQueuedCleanup() {
        ggMusicOnMain {
            let removed = GGMusicFixtures.track(1)
            let track = GGMusicFixtures.track(2)
            var shown = GGMusicFixtures.playlist([removed, track])
            XCTAssertTrue(GGMusicLibrary.save([shown], for: self.account))
            let probe = GGMusicActionDownloadProbe(account: self.account)
            let downloads = probe.downloads // Capture the pre-publication saved tracks.
            shown.tracks = [track]
            XCTAssertTrue(GGMusicLibrary.save([shown], for: self.account))
            var changed = shown
            changed.title = "Changed during cleanup"
            let initial = self.snapshot
            let action = GGMusicLibraryAction(expected: initial, changes: .never())
            XCTAssertTrue(action.consume(if: initial))
            probe.onRemoval = {
                probe.onRemoval = nil
                XCTAssertTrue(GGMusicLibrary.save([changed], for: self.account))
                XCTAssertTrue(GGMusicLibrary.save([shown], for: self.account))
            }
            var latest: GGMusicDownloadState?
            let progress = downloads.state.start(next: { latest = $0 })
            defer { probe.onRemoval = nil; progress.dispose(); downloads.cancel() }

            downloads.start([track], isAuthorized: { action.isCurrent(if: self.snapshot) })
            XCTAssertEqual(self.snapshot.value, initial.value)
            XCTAssertNotEqual(self.snapshot, initial)
            XCTAssertEqual(probe.removals, [[removed]])
            XCTAssertTrue(probe.resolutions.isEmpty)
            XCTAssertTrue(probe.leases.isEmpty)
            XCTAssertEqual(latest?.running, false)
        }
    }

    func testProgressRestorationRevokesDownloadBeforeFirstResolution() {
        ggMusicOnMain {
            let track = GGMusicFixtures.track()
            let shown = GGMusicFixtures.playlist([track])
            var changed = shown
            changed.title = "Changed during publication"
            XCTAssertTrue(GGMusicLibrary.save([shown], for: self.account))
            let initial = self.snapshot
            let action = GGMusicLibraryAction(expected: initial, changes: .never())
            XCTAssertTrue(action.consume(if: initial))
            let probe = GGMusicActionDownloadProbe(account: self.account)
            var mutate = true
            let trigger = probe.downloads.state.start(next: { state in
                if mutate && state.running {
                    mutate = false
                    XCTAssertTrue(GGMusicLibrary.save([changed], for: self.account))
                    XCTAssertTrue(GGMusicLibrary.save([shown], for: self.account))
                }
            })
            var latest: GGMusicDownloadState?
            let progress = probe.downloads.state.start(next: { latest = $0 })
            defer { trigger.dispose(); progress.dispose(); probe.downloads.cancel() }

            probe.downloads.start([track], isAuthorized: { action.isCurrent(if: self.snapshot) })
            XCTAssertFalse(mutate)
            XCTAssertEqual(self.snapshot.value, initial.value)
            XCTAssertNotEqual(self.snapshot, initial)
            XCTAssertTrue(probe.resolutions.isEmpty)
            XCTAssertTrue(probe.leases.isEmpty)
            XCTAssertEqual(latest?.running, false)
            XCTAssertNil(latest?.currentId)
        }
    }

    func testRevokedStartCannotCancelNewerQueueCreatedDuringDisposalOrPublication() {
        ggMusicOnMain {
            for duringDisposal in [true, false] {
                let first = GGMusicFixtures.track(1)
                let second = GGMusicFixtures.track(2)
                let shown = GGMusicFixtures.playlist([first, second])
                var changed = shown
                changed.title = "Changed before replacement queue"
                XCTAssertTrue(GGMusicLibrary.save([shown], for: self.account))
                let initial = self.snapshot
                let action = GGMusicLibraryAction(expected: initial, changes: .never())
                XCTAssertTrue(action.consume(if: initial))
                let probe = GGMusicActionDownloadProbe(account: self.account)
                let replace = {
                    XCTAssertTrue(GGMusicLibrary.save([changed], for: self.account))
                    XCTAssertTrue(GGMusicLibrary.save([shown], for: self.account))
                    probe.downloads.start([second])
                }
                var trigger: Disposable?
                if duringDisposal {
                    probe.downloads.start([first])
                    probe.onDisposal = { probe.onDisposal = nil; replace() }
                } else {
                    var restart = true
                    trigger = probe.downloads.state.start(next: { state in
                        if restart && state.running {
                            restart = false
                            replace()
                        }
                    })
                }
                var latest: GGMusicDownloadState?
                let progress = probe.downloads.state.start(next: { latest = $0 })
                defer { probe.onDisposal = nil; trigger?.dispose(); progress.dispose(); probe.downloads.cancel() }

                probe.downloads.start([first], isAuthorized: { action.isCurrent(if: self.snapshot) })
                XCTAssertEqual(self.snapshot.value, initial.value)
                XCTAssertNotEqual(self.snapshot, initial)
                XCTAssertEqual(latest?.running, true)
                XCTAssertEqual(latest?.currentId, second.id)
                XCTAssertEqual(probe.resolutions, duringDisposal ? [first, first, second, second] : [second, second])
                XCTAssertEqual(probe.leases.count, duringDisposal ? 2 : 1)
                XCTAssertEqual(probe.leases.last?.isActive, true)
                if duringDisposal { XCTAssertEqual(probe.leases.first?.isActive, false) }
            }
        }
    }

    func testRestorationDuringEverySynchronousJobStartupEffectRevokesOriginalPermission() {
        ggMusicOnMain {
            for effect in GGMusicDownloadStartupEffect.allCases {
                let track = GGMusicFixtures.track()
                let shown = GGMusicFixtures.playlist([track])
                var changed = shown
                changed.title = "Restored during \(effect.rawValue)"
                XCTAssertTrue(GGMusicLibrary.save([shown], for: self.account))
                let initial = self.snapshot
                let action = GGMusicLibraryAction(expected: initial, changes: .never())
                XCTAssertTrue(action.consume(if: initial))
                let probe = GGMusicActionDownloadProbe(account: self.account)
                var fired = false
                probe.onStartup = { reached in
                    guard reached == effect, !fired else { return }
                    fired = true
                    XCTAssertTrue(GGMusicLibrary.save([changed], for: self.account))
                    XCTAssertTrue(GGMusicLibrary.save([shown], for: self.account))
                }
                var latest: GGMusicDownloadState?
                let progress = probe.downloads.state.start(next: { state in
                    latest = state
                    if state.currentId == track.id { probe.onStartup?(.currentTrackPublication) }
                })
                defer { probe.onStartup = nil; progress.dispose(); probe.downloads.cancel() }

                probe.downloads.start([track], isAuthorized: { action.isCurrent(if: self.snapshot) })
                XCTAssertTrue(fired, effect.rawValue)
                XCTAssertEqual(self.snapshot.value, initial.value)
                XCTAssertNotEqual(self.snapshot, initial)
                XCTAssertFalse(action.isCurrent(if: initial), effect.rawValue)
                XCTAssertEqual(latest?.running, false, effect.rawValue)
                XCTAssertNil(latest?.currentId, effect.rawValue)
                if effect == .copyAdmission {
                    XCTAssertEqual(probe.leases.count, 1)
                    XCTAssertEqual(probe.leases.first?.isActive, false, "Queued IO must lose its lease")
                } else {
                    XCTAssertTrue(probe.leases.isEmpty, effect.rawValue)
                }
            }
        }
    }

    func testSynchronousStartupRevocationNeverCancelsReplacementJob() {
        ggMusicOnMain {
            for effect in GGMusicDownloadStartupEffect.allCases {
                let first = GGMusicFixtures.track(1)
                let second = GGMusicFixtures.track(2)
                let shown = GGMusicFixtures.playlist([first, second])
                var changed = shown
                changed.title = "Replacement during \(effect.rawValue)"
                XCTAssertTrue(GGMusicLibrary.save([shown], for: self.account))
                let initial = self.snapshot
                let action = GGMusicLibraryAction(expected: initial, changes: .never())
                XCTAssertTrue(action.consume(if: initial))
                let probe = GGMusicActionDownloadProbe(account: self.account)
                var fired = false
                probe.onStartup = { reached in
                    guard reached == effect, !fired else { return }
                    fired = true
                    probe.onStartup = nil
                    XCTAssertTrue(GGMusicLibrary.save([changed], for: self.account))
                    XCTAssertTrue(GGMusicLibrary.save([shown], for: self.account))
                    probe.downloads.start([second])
                }
                var latest: GGMusicDownloadState?
                let progress = probe.downloads.state.start(next: { state in
                    latest = state
                    if state.currentId == first.id { probe.onStartup?(.currentTrackPublication) }
                })
                defer { probe.onStartup = nil; progress.dispose(); probe.downloads.cancel() }

                probe.downloads.start([first], isAuthorized: { action.isCurrent(if: self.snapshot) })
                XCTAssertTrue(fired, effect.rawValue)
                XCTAssertNotEqual(self.snapshot, initial)
                XCTAssertEqual(latest?.running, true, effect.rawValue)
                XCTAssertEqual(latest?.currentId, second.id, effect.rawValue)
                XCTAssertEqual(probe.leases.count, effect == .copyAdmission ? 2 : 1, effect.rawValue)
                // copyAdmission reenters before the old copy adapter returns, so
                // its cancelled lease may be appended after the replacement's.
                XCTAssertEqual(probe.leases.filter(\.isActive).count, 1, effect.rawValue)
                XCTAssertTrue(probe.removals.isEmpty, effect.rawValue)
            }
        }
    }

    func testPreflightAuthorizerReentryCannotResetReplacementQueue() {
        ggMusicOnMain {
            let first = GGMusicFixtures.track(1)
            let second = GGMusicFixtures.track(2)
            XCTAssertTrue(GGMusicLibrary.save([GGMusicFixtures.playlist([first, second])], for: self.account))
            let probe = GGMusicActionDownloadProbe(account: self.account)
            var latest: GGMusicDownloadState?
            let progress = probe.downloads.state.start(next: { latest = $0 })
            defer { progress.dispose(); probe.downloads.cancel() }

            probe.downloads.start([first], isAuthorized: {
                probe.downloads.start([second])
                return true
            })
            XCTAssertEqual(latest?.currentId, second.id)
            XCTAssertEqual(probe.resolutions, [second, second])
            XCTAssertEqual(probe.leases.count, 1)
            XCTAssertEqual(probe.leases.first?.isActive, true)
        }
    }

    func testAdmittedAsyncJobDoesNotPinOriginalLibraryOrRetainConfirmation() {
        ggMusicOnMain {
            let track = GGMusicFixtures.track()
            let shown = GGMusicFixtures.playlist([track])
            var changed = shown
            changed.title = "Accepted after admission"
            XCTAssertTrue(GGMusicLibrary.save([shown], for: self.account))
            let initial = self.snapshot
            var action: GGMusicLibraryAction<GGAccountSettingSnapshot<[GGMusicPlaylist]>>? = self.action()
            weak var weakAction = action
            XCTAssertTrue(action!.consume(if: initial))
            let probe = GGMusicActionDownloadProbe(account: self.account)
            var resolve: (() -> Void)?
            probe.referenceSignal = { _ in
                Signal { subscriber in
                    resolve = {
                        subscriber.putNext(.standalone(media: GGMusicFixtures.file()))
                        subscriber.putCompletion()
                    }
                    return EmptyDisposable
                }
            }
            defer { resolve = nil; probe.referenceSignal = nil; probe.downloads.cancel() }
            probe.downloads.start([track], isAuthorized: { [owned = action!] in owned.isCurrent(if: self.snapshot) })
            XCTAssertTrue(probe.leases.isEmpty)
            action = nil
            XCTAssertNil(weakAction, "Pending network callbacks must not retain the confirmation")
            XCTAssertTrue(GGMusicLibrary.save([changed], for: self.account))
            probe.downloads.updateTracks(changed.tracks)
            probe.referenceSignal = nil // The later server verification is synchronous.
            let complete = resolve
            resolve = nil
            complete?()
            XCTAssertEqual(probe.leases.count, 1)
            XCTAssertEqual(probe.leases.first?.isActive, true, "Accepted unrelated edits must not revoke an admitted job")
        }
    }

    func testSynchronousFailureRevokesRemainingQueueDuringFinishAndHandleInstallation() {
        self.checkSynchronousFailure(replacing: false)
    }

    func testSynchronousFailureRevocationNeverCancelsReplacementRun() {
        self.checkSynchronousFailure(replacing: true)
    }

    func testFinalAuthorizerRevocationCancelsNextJobAdvancedWithinSameRun() {
        self.checkFinalAuthorizerReentry(replacing: false)
    }

    func testFinalAuthorizerRevocationNeverCancelsReplacementRun() {
        self.checkFinalAuthorizerReentry(replacing: true)
    }

    private func checkFinalAuthorizerReentry(replacing: Bool) {
        ggMusicOnMain {
            for boundary in GGMusicDownloadFailureBoundary.allCases {
                let first = GGMusicFixtures.track(1)
                let second = GGMusicFixtures.track(2)
                let shown = GGMusicFixtures.playlist([first, second])
                var changed = shown
                changed.title = "Authorizer reentry after \(boundary.rawValue)"
                XCTAssertTrue(GGMusicLibrary.save([shown], for: self.account))
                let initial = self.snapshot
                let action = GGMusicLibraryAction(expected: initial, changes: .never())
                XCTAssertTrue(action.consume(if: initial))
                let probe = GGMusicActionDownloadProbe(account: self.account)
                var reenter = false
                var fired = false
                func failedSignal<Value>() -> Signal<Value, NoError> {
                    return Signal { subscriber in
                        subscriber.putCompletion()
                        // finish() has already dispatched next() by the time this
                        // late handle is installed. The final run check is next.
                        return ActionDisposable { reenter = true }
                    }
                }
                var references = 0
                probe.referenceSignal = { track in
                    guard track == first else { return .single(.standalone(media: GGMusicFixtures.file())) }
                    references += 1
                    if boundary == .reference || (boundary == .verification && references == 2) {
                        return failedSignal()
                    }
                    return .single(.standalone(media: GGMusicFixtures.file()))
                }
                if boundary == .resource { probe.resourceSignal = { _ in failedSignal() } }
                var latest: GGMusicDownloadState?
                let progress = probe.downloads.state.start(next: { latest = $0 })
                defer {
                    probe.referenceSignal = nil
                    probe.resourceSignal = nil
                    progress.dispose()
                    probe.downloads.cancel()
                }

                probe.downloads.start([first, second], isAuthorized: {
                    if reenter, !fired {
                        reenter = false
                        fired = true
                        probe.referenceSignal = nil
                        probe.resourceSignal = nil
                        if replacing { probe.downloads.start([second]) }
                        else { probe.drain() }
                        // Move generation while permission is still valid, then
                        // revoke it before this authorizer returns to the caller.
                        XCTAssertEqual(probe.leases.count, 1, boundary.rawValue)
                        XCTAssertEqual(probe.leases.first?.isActive, true, boundary.rawValue)
                        XCTAssertTrue(GGMusicLibrary.save([changed], for: self.account))
                        XCTAssertTrue(GGMusicLibrary.save([shown], for: self.account))
                    }
                    return action.isCurrent(if: self.snapshot)
                })
                probe.drain()
                XCTAssertTrue(fired, boundary.rawValue)
                XCTAssertNotEqual(self.snapshot, initial, boundary.rawValue)
                XCTAssertFalse(action.isCurrent(if: initial), boundary.rawValue)
                XCTAssertEqual(probe.leases.count, 1, boundary.rawValue)
                XCTAssertEqual(probe.leases.first?.isActive, replacing, boundary.rawValue)
                XCTAssertEqual(latest?.running, replacing, boundary.rawValue)
                XCTAssertEqual(latest?.currentId, replacing ? second.id : nil, boundary.rawValue)
                XCTAssertEqual(latest?.finished, replacing ? 0 : 1, boundary.rawValue)
                XCTAssertTrue(probe.removals.isEmpty, boundary.rawValue)
            }
        }
    }

    private func checkSynchronousFailure(replacing: Bool) {
        ggMusicOnMain {
            for boundary in GGMusicDownloadFailureBoundary.allCases {
                for effect in GGMusicDownloadFailureEffect.allCases {
                    let first = GGMusicFixtures.track(1)
                    let second = GGMusicFixtures.track(2)
                    let shown = GGMusicFixtures.playlist([first, second])
                    var changed = shown
                    changed.title = "Failure at \(boundary.rawValue)/\(effect.rawValue)"
                    XCTAssertTrue(GGMusicLibrary.save([shown], for: self.account))
                    let initial = self.snapshot
                    let action = GGMusicLibraryAction(expected: initial, changes: .never())
                    XCTAssertTrue(action.consume(if: initial))
                    let probe = GGMusicActionDownloadProbe(account: self.account)
                    var fired = false
                    let revoke = {
                        guard !fired else { return }
                        fired = true
                        probe.referenceSignal = nil
                        probe.resourceSignal = nil
                        XCTAssertTrue(GGMusicLibrary.save([changed], for: self.account))
                        XCTAssertTrue(GGMusicLibrary.save([shown], for: self.account))
                        if replacing { probe.downloads.start([second]) }
                    }
                    func failedSignal<Value>() -> Signal<Value, NoError> {
                        return Signal { subscriber in
                            subscriber.putCompletion()
                            // take/then can complete before this handle is returned.
                            // Installing it on the disposed request reenters only AFTER
                            // finish() changed the job generation and queued next().
                            return ActionDisposable {
                                if effect == .returnedDisposable { revoke() }
                            }
                        }
                    }
                    var references = 0
                    probe.referenceSignal = { track in
                        guard track == first else { return .single(.standalone(media: GGMusicFixtures.file())) }
                        references += 1
                        if boundary == .reference || (boundary == .verification && references == 2) {
                            return failedSignal()
                        }
                        return .single(.standalone(media: GGMusicFixtures.file()))
                    }
                    if boundary == .resource { probe.resourceSignal = { _ in failedSignal() } }
                    if effect == .nextDispatch { probe.onDispatch = revoke }
                    var latest: GGMusicDownloadState?
                    let progress = probe.downloads.state.start(next: { state in
                        latest = state
                        if effect == .finishPublication && state.finished == 1 { revoke() }
                    })
                    defer {
                        probe.referenceSignal = nil
                        probe.resourceSignal = nil
                        probe.onDispatch = nil
                        progress.dispose()
                        probe.downloads.cancel()
                    }

                    probe.downloads.start([first, second], isAuthorized: { action.isCurrent(if: self.snapshot) })
                    probe.drain()
                    let label = "\(boundary.rawValue)/\(effect.rawValue)"
                    XCTAssertTrue(fired, label)
                    XCTAssertNotEqual(self.snapshot, initial, label)
                    XCTAssertFalse(action.isCurrent(if: self.snapshot), label)
                    XCTAssertFalse(action.isCurrent(if: initial), label)
                    if replacing {
                        XCTAssertEqual(latest?.running, true, label)
                        XCTAssertEqual(latest?.currentId, second.id, label)
                        XCTAssertEqual(probe.leases.count, 1, label)
                        XCTAssertEqual(probe.leases.first?.isActive, true, label)
                        XCTAssertEqual(probe.resolutions.filter { $0 == second }.count, 2, label)
                    } else {
                        XCTAssertEqual(latest?.running, false, label)
                        XCTAssertNil(latest?.currentId, label)
                        XCTAssertTrue(probe.leases.isEmpty, label)
                        XCTAssertFalse(probe.resolutions.contains(second), label)
                    }
                }
            }
        }
    }

    func testAdmittedSynchronousFailureReleasesConfirmationBeforeDeferredNextJob() {
        ggMusicOnMain {
            let first = GGMusicFixtures.track(1)
            let second = GGMusicFixtures.track(2)
            let shown = GGMusicFixtures.playlist([first, second])
            var changed = shown
            changed.title = "Accepted after synchronous failure"
            XCTAssertTrue(GGMusicLibrary.save([shown], for: self.account))
            var action: GGMusicLibraryAction<GGAccountSettingSnapshot<[GGMusicPlaylist]>>? = self.action()
            weak var weakAction = action
            XCTAssertTrue(action!.consume(if: self.snapshot))
            let probe = GGMusicActionDownloadProbe(account: self.account)
            probe.referenceSignal = { track in
                return track == first ? .complete() : .single(.standalone(media: GGMusicFixtures.file()))
            }
            defer { probe.referenceSignal = nil; probe.downloads.cancel() }

            probe.downloads.start([first, second], isAuthorized: { [owned = action!] in owned.isCurrent(if: self.snapshot) })
            XCTAssertEqual(probe.dispatched.count, 1)
            action = nil
            XCTAssertNil(weakAction, "Deferred next() may retain only the empty admission gate")
            XCTAssertTrue(GGMusicLibrary.save([changed], for: self.account))
            probe.downloads.updateTracks(changed.tracks)
            probe.drain()
            XCTAssertEqual(probe.leases.count, 1)
            XCTAssertEqual(probe.leases.first?.isActive, true)
        }
    }

    func testStartupRevocationCancelsRealQueuedCopyWithoutAffectingReplacementFile() throws {
        try ggMusicOnMain {
            for replacing in [false, true] {
                let first = GGMusicFixtures.track(1)
                let second = GGMusicFixtures.track(2)
                let shown = GGMusicFixtures.playlist([first, second])
                var changed = shown
                changed.title = "Revoked after serial IO enqueue"
                XCTAssertTrue(GGMusicLibrary.save([shown], for: self.account))
                let initial = self.snapshot
                let action = GGMusicLibraryAction(expected: initial, changes: .never())
                XCTAssertTrue(action.consume(if: initial))
                // Separate from the settings directory: preserve it on worker timeout.
                let root = FileManager.default.temporaryDirectory.appendingPathComponent("GGMusicAdmissionIO-\(UUID().uuidString)", isDirectory: true)
                try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
                let source = root.appendingPathComponent("source.audio")
                let directory = root.appendingPathComponent("offline", isDirectory: true)
                try Data([1, 2, 3, 4]).write(to: source)
                let io = DispatchQueue(label: "GGMusicLibraryActionIntegrationTests.serialIO")
                let entered = DispatchSemaphore(value: 0)
                let release = DispatchSemaphore(value: 0)
                let work = DispatchGroup()
                let results = Atomic<[Bool]>(value: [])
                let probe = GGMusicActionDownloadProbe(account: self.account)
                var callbacks: [(Bool) -> Void] = []
                var latest: GGMusicDownloadState?
                let progress = probe.downloads.state.start(next: { latest = $0 })
                defer {
                    probe.copyAdapter = nil
                    progress.dispose()
                    probe.downloads.cancel()
                    callbacks.removeAll()
                    release.signal()
                    let finished = work.wait(timeout: .now() + 6.0)
                    if finished == .success { try? FileManager.default.removeItem(at: root) }
                    else { XCTFail("IO did not finish; preserved \(root.path)") }
                }
                work.enter()
                io.async {
                    entered.signal()
                    // Only the test may open the queue, after revocation. A timeout
                    // could admit a copy while a slow main thread still owns its lease.
                    // Every exit above releases the blocker after cancelling the queue.
                    release.wait()
                    work.leave()
                }
                guard entered.wait(timeout: .now() + 2.0) == .success else {
                    XCTFail("Serial IO blocker did not start")
                    return
                }
                var fired = false
                probe.copyAdapter = { _, track, lease, completion in
                    callbacks.append(completion)
                    work.enter()
                    io.async {
                        let success = GGMusicDownloads.copy(path: source.path, track: track, directory: directory, lease: lease)
                        let _ = results.modify { $0 + [success] }
                        work.leave()
                    }
                    guard track == first, !fired else { return }
                    fired = true
                    XCTAssertTrue(GGMusicLibrary.save([changed], for: self.account))
                    XCTAssertTrue(GGMusicLibrary.save([shown], for: self.account))
                    if replacing { probe.downloads.start([second]) }
                }

                probe.downloads.start([first], isAuthorized: { action.isCurrent(if: self.snapshot) })
                XCTAssertTrue(fired)
                XCTAssertEqual(probe.leases.first?.isActive, false)
                release.signal()
                guard work.wait(timeout: .now() + 6.0) == .success else {
                    XCTFail("Queued copies did not finish")
                    return
                }
                let copied = results.with { $0 }
                XCTAssertEqual(copied, replacing ? [false, true] : [false])
                XCTAssertFalse(GGMusicLibrary.isOffline(first, directory: directory))
                XCTAssertEqual(GGMusicLibrary.isOffline(second, directory: directory), replacing)
                // Deliver on main only after actual IO. The retired callback must
                // neither report progress nor retire the replacement's live job.
                let expectedCount = replacing ? 2 : 1
                guard callbacks.count == expectedCount, copied.count == expectedCount else {
                    XCTFail("Missing copy completion")
                    return
                }
                callbacks[0](copied[0])
                XCTAssertEqual(latest?.finished, 0)
                XCTAssertEqual(latest?.running, replacing)
                if replacing {
                    XCTAssertEqual(latest?.currentId, second.id)
                    XCTAssertEqual(probe.leases.last?.isActive, true)
                    callbacks[1](copied[1])
                    probe.drain()
                    XCTAssertEqual(latest?.finished, 1)
                    XCTAssertEqual(latest?.failed, 0)
                    XCTAssertEqual(latest?.running, false)
                    let destination = directory.appendingPathComponent(GGMusicLibrary.offlineFileName(second))
                    XCTAssertEqual(try Data(contentsOf: destination), Data([1, 2, 3, 4]))
                    XCTAssertFalse(try FileManager.default.contentsOfDirectory(atPath: directory.path).contains { $0.hasSuffix(".partial") })
                }
            }
        }
    }
}

private enum GGMusicDownloadFailureBoundary: String, CaseIterable {
    case reference
    case resource
    case verification
}

private enum GGMusicDownloadFailureEffect: String, CaseIterable {
    case finishPublication
    case returnedDisposable
    case nextDispatch
}

private enum GGMusicDownloadStartupEffect: String, CaseIterable {
    case currentTrackPublication
    case timeoutConstruction
    case referenceConstruction
    case referenceSubscription
    case fetchConstruction
    case fetchSubscription
    case resourceConstruction
    case resourceSubscription
    case verificationConstruction
    case verificationSubscription
    case savedTrackValidation
    case copyAdmission
}

/// The production queue against real settings; only network, timer and file IO
/// are replaced. Weak captures keep pending effects from retaining the probe.
private final class GGMusicActionDownloadProbe {
    let account: GGAccountID
    var onDisposal: (() -> Void)?
    var onRemoval: (() -> Void)?
    var onStartup: ((GGMusicDownloadStartupEffect) -> Void)?
    var referenceSignal: ((GGMusicTrack) -> Signal<FileMediaReference?, NoError>)?
    var resourceSignal: ((TelegramMediaFile) -> Signal<MediaResourceData, NoError>)?
    var copyAdapter: ((String, GGMusicTrack, GGMusicFileLease, @escaping (Bool) -> Void) -> Void)?
    var onDispatch: (() -> Void)?
    private(set) var resolutions: [GGMusicTrack] = []
    private(set) var leases: [GGMusicFileLease] = []
    private(set) var removals: [[GGMusicTrack]] = []
    private(set) var dispatched: [() -> Void] = []
    lazy var downloads = GGMusicDownloads(dependencies: self.dependencies)

    init(account: GGAccountID) { self.account = account }

    func drain() {
        while !self.dispatched.isEmpty { self.dispatched.removeFirst()() }
    }

    private var dependencies: GGMusicDownloadDependencies {
        return GGMusicDownloadDependencies(savedTracks: { [weak self] in
            guard let self else { return [] }
            if self.resolutions.count >= 2 { self.onStartup?(.savedTrackValidation) }
            return GGMusicLibrary.playlists.value(for: self.account).flatMap(\.tracks)
        }, onlineReference: { [weak self] track in
            guard let self else { return .single(nil) }
            self.resolutions.append(track)
            let verification = self.resolutions.count == 2
            self.onStartup?(verification ? .verificationConstruction : .referenceConstruction)
            if let referenceSignal = self.referenceSignal { return referenceSignal(track) }
            return Signal { [weak self] subscriber in
                self?.onStartup?(verification ? .verificationSubscription : .referenceSubscription)
                subscriber.putNext(.standalone(media: GGMusicFixtures.file()))
                subscriber.putCompletion()
                return EmptyDisposable
            }
        }, fetch: { [weak self] _, _ in
            self?.onStartup?(.fetchConstruction)
            return Signal { [weak self] _ in
                self?.onStartup?(.fetchSubscription)
                return ActionDisposable { [weak self] in self?.onDisposal?() }
            }
        }, resourceData: { [weak self] file in
            self?.onStartup?(.resourceConstruction)
            if let resourceSignal = self?.resourceSignal { return resourceSignal(file) }
            return Signal { [weak self] subscriber in
                self?.onStartup?(.resourceSubscription)
                subscriber.putNext(MediaResourceData(path: "/fixture.audio", offset: 0, size: 4, complete: true))
                subscriber.putCompletion()
                return EmptyDisposable
            }
        }, copy: { [weak self] path, track, lease, completion in
            self?.onStartup?(.copyAdmission)
            self?.leases.append(lease)
            self?.copyAdapter?(path, track, lease, completion)
        }, remove: { [weak self] tracks, completion in
            self?.removals.append(tracks)
            self?.onRemoval?()
            completion?()
        }, scheduleTimeout: { [weak self] _ in
            self?.onStartup?(.timeoutConstruction)
            return EmptyDisposable
        }, dispatchNext: { [weak self] next in
            self?.onDispatch?()
            self?.dispatched.append(next)
        })
    }
}

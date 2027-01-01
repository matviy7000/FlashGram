import Foundation
import XCTest
import AccountContext
import SwiftSignalKit
import TelegramCore
import TelegramUIPreferences
@testable import GGMusic

final class GGMusicPlaylistTests: GGMusicTestCase {
    func testArtworkUpdatesCurrentMetadataWithoutResolvingAudioAgain() {
        ggMusicOnMain {
            let tracks = [GGMusicFixtures.track(1), GGMusicFixtures.track(2)]
            let reference = FileMediaReference.standalone(media: GGMusicFixtures.file())
            var resolved: [String] = []
            let playlist = GGMusicPlaybackPlaylist(id: "artwork", tracks: tracks, startId: tracks[0].id, resolver: {
                resolved.append($0.id)
                return .single(reference)
            })
            var latest: SharedMediaPlaylistState?
            let subscription = playlist.state.start(next: { latest = $0 })
            defer { playlist.invalidate(); subscription.dispose() }
            let initial = latest?.item?.playbackData
            let cover = GGMusicArtwork.resolvedPlaybackAlbumArt(Data([1, 2, 3]), track: tracks[0], reference: reference)
            playlist.updateArtwork(cover, trackID: tracks[0].id)
            XCTAssertEqual((latest?.item as? GGMusicPlaybackItem)?.albumArt?.resolvedImageData, Data([1, 2, 3]))
            XCTAssertEqual(latest?.item?.playbackData, initial)
            XCTAssertEqual(resolved, [tracks[0].id])
            playlist.control(.next)
            playlist.updateArtwork(cover, trackID: tracks[0].id)
            XCTAssertNil((latest?.item as? GGMusicPlaybackItem)?.albumArt?.resolvedImageData)
            XCTAssertEqual(resolved, tracks.map(\.id))
        }
    }

    func testNestedSelectionSkipsObsoleteLoadingSnapshotForRemainingObservers() {
        ggMusicOnMain {
            let tracks = [GGMusicFixtures.track(1), GGMusicFixtures.track(2), GGMusicFixtures.track(3)]
            var resolved: [String] = []
            let playlist = GGMusicPlaybackPlaylist(id: "fixture", tracks: tracks, startId: tracks[0].id, resolver: {
                resolved.append($0.id)
                return .single(.standalone(media: GGMusicFixtures.file()))
            })
            var navigate = true
            let first = playlist.state.start(next: { state in
                if state.loading, navigate {
                    navigate = false
                    playlist.control(.next)
                }
            })
            var states: [SharedMediaPlaylistState] = []
            let second = playlist.state.start(next: { states.append($0) })
            defer { first.dispose(); second.dispose(); playlist.invalidate() }
            states.removeAll()

            playlist.control(.next)
            XCTAssertEqual(resolved, [tracks[0].id, tracks[2].id])
            XCTAssertEqual(states.count, 2)
            XCTAssertEqual(states.first?.loading, true)
            XCTAssertEqual(states.first?.previousItem?.stableId, AnyHashable(tracks[1].id))
            XCTAssertEqual(states.last?.item?.stableId, AnyHashable(tracks[2].id))
            var cached: SharedMediaPlaylistState?
            let late = playlist.state.start(next: { cached = $0 })
            defer { late.dispose() }
            XCTAssertEqual(cached?.item?.stableId, AnyHashable(tracks[2].id))
        }
    }

    func testNestedInvalidationSkipsResolvedSnapshotForRemainingObservers() {
        ggMusicOnMain {
            let track = GGMusicFixtures.track()
            let source = GGMusicTestSource<FileMediaReference?>()
            let playlist = GGMusicPlaybackPlaylist(id: "fixture", tracks: [track], startId: track.id, resolver: { _ in source.signal })
            let first = playlist.state.start(next: { state in
                if state.item != nil { playlist.invalidate() }
            })
            var states: [SharedMediaPlaylistState] = []
            let second = playlist.state.start(next: { states.append($0) })
            defer { first.dispose(); second.dispose(); playlist.invalidate() }
            states.removeAll()

            source.emit(.standalone(media: GGMusicFixtures.file()))
            XCTAssertFalse(playlist.isValidForPlayback)
            XCTAssertEqual(states.count, 1)
            XCTAssertEqual(states.first?.playedToEnd, true)
            XCTAssertNil(states.first?.item)
            XCTAssertEqual(states.first?.loading, false)
        }
    }

    func testRetainedStateSignalDoesNotReplayAfterPlaylistDeinitializes() {
        ggMusicOnMain {
            let track = GGMusicFixtures.track()
            var playlist: GGMusicPlaybackPlaylist? = GGMusicPlaybackPlaylist(id: "fixture", tracks: [track], startId: track.id,
                resolver: { _ in .single(.standalone(media: GGMusicFixtures.file())) })
            weak var weakPlaylist = playlist
            let state = playlist!.state
            playlist = nil
            XCTAssertNil(weakPlaylist)
            var received = 0
            let subscription = state.start(next: { _ in received += 1 })
            defer { subscription.dispose() }
            XCTAssertEqual(received, 0)
        }
    }

    func testOnlySelectedTrackResolvesAndNeighboursRemainDisplayOnly() {
        ggMusicOnMain {
            let tracks = [GGMusicFixtures.track(1), GGMusicFixtures.track(2), GGMusicFixtures.track(3)]
            var resolved: [String] = []
            let playlist = GGMusicPlaybackPlaylist(id: "fixture", tracks: tracks, startId: tracks[1].id, resolver: {
                resolved.append($0.id)
                return .single(.standalone(media: GGMusicFixtures.file()))
            })
            var latest: SharedMediaPlaylistState?
            let subscription = playlist.state.start(next: { latest = $0 })
            defer { playlist.invalidate(); subscription.dispose() }
            XCTAssertEqual(resolved, [tracks[1].id])
            XCTAssertNotNil(latest?.item?.playbackData)
            XCTAssertNil(latest?.previousItem?.playbackData)
            XCTAssertNil(latest?.nextItem?.playbackData)
            XCTAssertEqual(latest?.previousItem?.stableId, AnyHashable(tracks[0].id))
            XCTAssertEqual(latest?.nextItem?.stableId, AnyHashable(tracks[2].id))
            playlist.control(.next)
            XCTAssertEqual(resolved, [tracks[1].id, tracks[2].id])
        }
    }

    func testLateResolutionFromPreviousSelectionCannotReplaceCurrentTrack() {
        ggMusicOnMain {
            let tracks = [GGMusicFixtures.track(1), GGMusicFixtures.track(2)]
            let old = GGMusicTestSource<FileMediaReference?>()
            let current = GGMusicTestSource<FileMediaReference?>()
            let playlist = GGMusicPlaybackPlaylist(id: "fixture", tracks: tracks, startId: tracks[0].id,
                resolver: { $0.id == tracks[0].id ? old.signal : current.signal })
            var latest: SharedMediaPlaylistState?
            let subscription = playlist.state.start(next: { latest = $0 })
            defer { playlist.invalidate(); subscription.dispose() }
            playlist.control(.next)
            old.emit(.standalone(media: GGMusicFixtures.file()))
            XCTAssertEqual(latest?.loading, true)
            XCTAssertNil(latest?.item)
            current.emit(.standalone(media: GGMusicFixtures.file()))
            XCTAssertEqual(latest?.item?.stableId, AnyHashable(tracks[1].id))
            XCTAssertEqual(latest?.loading, false)
        }
    }

    func testInvalidationStopsOwnedPlayerBeforeDisposalAndIsTerminal() {
        ggMusicOnMain {
            let track = GGMusicFixtures.track()
            let source = GGMusicTestSource<FileMediaReference?>()
            let playlist = GGMusicPlaybackPlaylist(id: "fixture", tracks: [track], startId: track.id, resolver: { _ in source.signal })
            var events: [String] = []
            var latest: SharedMediaPlaylistState?
            var publications = 0
            let subscription = playlist.state.start(next: { latest = $0; publications += 1 })
            defer { subscription.dispose() }
            playlist.currentItemDisappeared = { [weak playlist] in
                events.append("stop")
                XCTAssertEqual(playlist?.isValidForPlayback, false)
                XCTAssertNil(playlist?.selectedTrack)
                playlist?.invalidate()
            }
            source.onDispose = { events.append("dispose") }
            playlist.invalidate()
            let terminalPublications = publications
            source.emit(.standalone(media: GGMusicFixtures.file()))
            playlist.control(.next)
            playlist.control(.previous)
            playlist.setOrder(.random)
            playlist.setLooping(.all)
            playlist.updateTracks([track])
            playlist.invalidate()
            XCTAssertEqual(events, ["stop", "dispose"])
            XCTAssertEqual(publications, terminalPublications)
            XCTAssertEqual(latest?.loading, false)
            XCTAssertEqual(latest?.playedToEnd, true)
            XCTAssertNil(latest?.item)
            XCTAssertNil(latest?.nextItem)
            XCTAssertNil(latest?.previousItem)
        }
    }

    func testDisposalNavigationWinsOverOuterSelectionWithoutStartingStaleResolver() {
        ggMusicOnMain {
            let tracks = [GGMusicFixtures.track(1), GGMusicFixtures.track(2)]
            let old = GGMusicTestSource<FileMediaReference?>()
            var resolved: [String] = []
            let playlist = GGMusicPlaybackPlaylist(id: "fixture", tracks: tracks, startId: tracks[0].id, resolver: {
                resolved.append($0.id)
                return resolved.count == 1 ? old.signal : .single(.standalone(media: GGMusicFixtures.file()))
            })
            defer { playlist.invalidate() }
            old.onDispose = { [weak playlist] in playlist?.control(.previous) }
            playlist.control(.next)
            XCTAssertEqual(resolved, [tracks[0].id, tracks[0].id])
            XCTAssertEqual(playlist.selectedTrack, tracks[0])
        }
    }

    func testNextAtEndCancelsPendingResolutionAndCannotRevivePlayback() {
        ggMusicOnMain {
            let track = GGMusicFixtures.track()
            let source = GGMusicTestSource<FileMediaReference?>()
            let playlist = GGMusicPlaybackPlaylist(id: "fixture", tracks: [track], startId: track.id, resolver: { _ in source.signal })
            var latest: SharedMediaPlaylistState?
            let subscription = playlist.state.start(next: { latest = $0 })
            defer { playlist.invalidate(); subscription.dispose() }
            playlist.control(.next)
            source.emit(.standalone(media: GGMusicFixtures.file()))
            XCTAssertEqual(source.disposals, 1)
            XCTAssertEqual(latest?.loading, false)
            XCTAssertEqual(latest?.playedToEnd, true)
            XCTAssertNil(latest?.item)
        }
    }

    func testMissingTrackAndEmptyCompletionStillPermitDirectPlaylistNavigation() {
        ggMusicOnMain {
            let tracks = [GGMusicFixtures.track(1), GGMusicFixtures.track(2)]
            let playlist = GGMusicPlaybackPlaylist(id: "fixture", tracks: tracks, startId: tracks[0].id,
                resolver: { $0 == tracks[0] ? .complete() : .single(.standalone(media: GGMusicFixtures.file())) })
            var latest: SharedMediaPlaylistState?
            let subscription = playlist.state.start(next: { latest = $0 })
            defer { playlist.invalidate(); subscription.dispose() }
            XCTAssertEqual(latest?.playedToEnd, true)
            XCTAssertNil(latest?.item)
            playlist.control(.next)
            XCTAssertEqual(latest?.playedToEnd, false)
            XCTAssertEqual(latest?.item?.stableId, AnyHashable(tracks[1].id))
        }
    }

    func testTheQueueGoesOnPastSongsThatCannotBePlayed() {
        ggMusicOnMain {
            let tracks = (1 ... 5).map { GGMusicFixtures.track(Int32($0)) }
            var gone: Set<String> = [tracks[1].id, tracks[2].id]
            var latest: SharedMediaPlaylistState?
            let playlist = GGMusicPlaybackPlaylist(id: "fixture", tracks: tracks, startId: tracks[0].id,
                resolver: { gone.contains($0.id) ? .single(nil) : .single(.standalone(media: GGMusicFixtures.file())) })
            let subscription = playlist.state.start(next: { latest = $0 })
            defer { playlist.invalidate(); subscription.dispose() }
            playlist.control(.next)
            XCTAssertEqual(playlist.selectedTrack, tracks[3])
            XCTAssertEqual(latest?.playedToEnd, false)
            // Repeating a queue of nothing but such songs has to end.
            gone = Set(tracks.map(\.id))
            playlist.setLooping(.all)
            playlist.control(.next)
            XCTAssertEqual(latest?.playedToEnd, true)
            XCTAssertNil(latest?.item)
        }
    }

    func testWithoutAConnectionTheQueueGoesOnWithDownloadedSongs() {
        ggMusicOnMain {
            let tracks = (1 ... 4).map { GGMusicFixtures.track(Int32($0)) }
            var isOffline = true
            let playlist = GGMusicPlaybackPlaylist(id: "fixture", tracks: tracks, startId: tracks[0].id,
                isAvailable: { !isOffline || $0.id == tracks[2].id },
                resolver: { _ in .single(.standalone(media: GGMusicFixtures.file())) })
            defer { playlist.invalidate() }
            playlist.control(.next)
            XCTAssertEqual(playlist.selectedTrack, tracks[2])
            isOffline = false
            playlist.control(.next)
            XCTAssertEqual(playlist.selectedTrack, tracks[3])
        }
    }

    func testRepeatAllWrapsAndRepeatOneIsNotImplementedAsPlaylistNext() {
        ggMusicOnMain {
            let tracks = [GGMusicFixtures.track(1), GGMusicFixtures.track(2)]
            let playlist = GGMusicPlaybackPlaylist(id: "fixture", tracks: tracks, startId: tracks[1].id,
                resolver: { _ in .single(.standalone(media: GGMusicFixtures.file())) })
            defer { playlist.invalidate() }
            XCTAssertTrue(playlist.upcomingTracks.isEmpty)
            playlist.setLooping(.all)
            XCTAssertEqual(playlist.upcomingTracks, [tracks[0]])
            playlist.control(.next)
            XCTAssertEqual(playlist.selectedTrack, tracks[0])
            XCTAssertEqual(playlist.upcomingTracks, [tracks[1]])
            playlist.setLooping(.item)
            playlist.control(.next)
            XCTAssertEqual(playlist.selectedTrack, tracks[1]) // Player repeats on natural EOF, not a user Next.
            XCTAssertTrue(playlist.upcomingTracks.isEmpty)
        }
    }

    func testPlayNextMovesTracksWithoutRestartingCurrentAudio() {
        ggMusicOnMain {
            let tracks = (1 ... 5).map { GGMusicFixtures.track(Int32($0)) }
            let start = tracks[1]
            var resolved: [String] = []
            let playlist = GGMusicPlaybackPlaylist(id: "fixture", tracks: Array(tracks.prefix(4)), startId: start.id, resolver: {
                resolved.append($0.id)
                return .single(.standalone(media: GGMusicFixtures.file()))
            })
            defer { playlist.invalidate() }

            playlist.setLooping(.item)
            XCTAssertTrue(playlist.playNext(tracks[3]))
            XCTAssertTrue(playlist.playNext(tracks[0]))
            XCTAssertTrue(playlist.playNext(tracks[3]))
            XCTAssertFalse(playlist.playNext(start))
            XCTAssertEqual(playlist.looping, .none)
            XCTAssertEqual(playlist.upcomingTracks, [tracks[3], tracks[0], tracks[2]])
            XCTAssertEqual(resolved, [start.id])

            playlist.setOrder(.random)
            playlist.updateTracks(Array(tracks.reversed()))
            XCTAssertEqual(Array(playlist.upcomingTracks.prefix(2)), [tracks[3], tracks[0]])
            XCTAssertEqual(playlist.selectedTrack, start)
            playlist.control(.next)
            XCTAssertEqual(playlist.selectedTrack, tracks[3])
            playlist.control(.next)
            XCTAssertEqual(playlist.selectedTrack, tracks[0])
        }
    }

    func testPlayNextKeepsAnAddedRecordingAndResolvesItAtItsTurn() {
        ggMusicOnMain {
            let first = GGMusicFixtures.track(1)
            let added = GGMusicFixtures.track(2)
            let last = GGMusicFixtures.track(3)
            var resolved: [String] = []
            let playlist = GGMusicPlaybackPlaylist(id: "fixture", tracks: [first, last], startId: first.id, resolver: {
                resolved.append($0.id)
                return .single(.standalone(media: GGMusicFixtures.file()))
            })
            defer { playlist.invalidate() }

            XCTAssertTrue(playlist.playNext(added, resolve: {
                resolved.append("added")
                return .single(.standalone(media: GGMusicFixtures.file()))
            }))
            playlist.updateTracks([last, first])
            XCTAssertEqual(playlist.upcomingTracks.first, added)
            XCTAssertEqual(resolved, [first.id])
            playlist.control(.next)
            XCTAssertEqual(playlist.selectedTrack, added)
            XCTAssertEqual(resolved, [first.id, "added"])
        }
    }

    func testRandomOrderRetainsJourneyAcrossReorderAndAppendsOnlyNewTrack() {
        ggMusicOnMain {
            let tracks = (1 ... 4).map { GGMusicFixtures.track(Int32($0)) }
            let new = GGMusicFixtures.track(5)
            let playlist = GGMusicPlaybackPlaylist(id: "fixture", tracks: tracks, startId: tracks[0].id,
                resolver: { _ in .single(.standalone(media: GGMusicFixtures.file())) })
            var latest: SharedMediaPlaylistState?
            let subscription = playlist.state.start(next: { latest = $0 })
            defer { playlist.invalidate(); subscription.dispose() }
            func journey(_ count: Int) -> [String] {
                for _ in 0 ..< count where latest?.previousItem != nil { playlist.control(.previous) }
                var ids: [String] = []
                for index in 0 ..< count {
                    if let track = playlist.selectedTrack { ids.append(track.id) }
                    if index + 1 < count { playlist.control(.next) }
                }
                return ids
            }
            playlist.setOrder(.random)
            let original = journey(tracks.count)
            XCTAssertEqual(Set(original), Set(tracks.map(\.id)))
            playlist.updateTracks(Array(tracks.reversed()) + [new])
            XCTAssertEqual(journey(tracks.count + 1), original + [new.id])
        }
    }

    func testChangedSnapshotWithSameIdInvalidatesSelectedTrack() throws {
        try ggMusicOnMain {
            let track = GGMusicFixtures.track()
            let changed = try GGMusicFixtures.changed(track, ["title": "Changed snapshot"])
            let playlist = GGMusicPlaybackPlaylist(id: "fixture", tracks: [track], startId: track.id,
                resolver: { _ in .single(.standalone(media: GGMusicFixtures.file())) })
            var stopped = 0
            playlist.currentItemDisappeared = { stopped += 1 }
            playlist.updateTracks([changed])
            XCTAssertFalse(playlist.isValidForPlayback)
            XCTAssertEqual(stopped, 1)
        }
    }
}

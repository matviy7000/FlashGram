import Foundation
import XCTest
import Postbox
import TelegramCore
@testable import GGMusic

final class GGMusicLibraryTests: GGMusicTestCase {
    func testImportedLocalTracksKeepSeparateOfflineIdentityAndDecodeOldTracks() throws {
        try ggMusicOnMain {
            let old = GGMusicFixtures.track()
            let oldBytes = try JSONEncoder().encode(old)
            XCTAssertNil(try JSONDecoder().decode(GGMusicTrack.self, from: oldBytes).localAudio)
            let audio = GGMusicTrack.LocalAudio(bytes: 128, name: "Fixture.m4a", mimeType: "audio/mp4", resourceId: 10)
            let track = GGMusicTrack(localAudio: audio, duration: 30)
            XCTAssertEqual(track.title, "Fixture")
            XCTAssertEqual(track.offlineBytes, 128)
            XCTAssertEqual(track.sourceKey, track.id)
            XCTAssertFalse(track.canDownload)
            XCTAssertTrue(GGMusicLibrary.validate([GGMusicFixtures.playlist([old, track])]))
            let tooLarge = GGMusicTrack.LocalAudio(bytes: GGMusicTrack.LocalAudio.maximumBytes + 1, name: audio.name,
                                                   mimeType: audio.mimeType, resourceId: audio.resourceId)
            XCTAssertFalse(GGMusicLibrary.validate([GGMusicFixtures.playlist([GGMusicTrack(localAudio: tooLarge, duration: 30)])]))
        }
    }

    func testCatalogAssociationPreservesImportedRowAndRejectsShortPreviews() throws {
        try ggMusicOnMain {
            let source = GGMusicFixtures.track()
            let song = GGMusicTrack(url: "https://open.spotify.com/track/0123456789ABCDEFGHIJKL",
                                   title: "Fíxture Song", performer: "FIXTURE ARTIST", duration: 61,
                                   artworkURL: "https://i.scdn.co/image/example")
            XCTAssertTrue(song.canFindFullAudio)
            let preview = try GGMusicFixtures.changed(source, ["duration": 30])
            let unknownLength = try GGMusicFixtures.changed(source, ["duration": 0])
            XCTAssertNil(song.withChannelAudio(preview))
            XCTAssertNil(song.withChannelAudio(unknownLength))
            XCTAssertNil(song.withChannelAudio(try GGMusicFixtures.changed(source, ["performer": "Other"])))
            let bound = try XCTUnwrap(song.withChannelAudio(source))
            XCTAssertEqual(bound.id, song.id)
            XCTAssertEqual(bound.title, song.title)
            XCTAssertEqual(bound.performer, song.performer)
            XCTAssertEqual(bound.sourceKey, song.sourceKey)
            XCTAssertEqual(bound.artworkURL, song.artworkURL)
            XCTAssertEqual(bound.message, source.message)
            XCTAssertEqual(bound.fileData, source.fileData)
            XCTAssertNil(bound.externalURL)
            XCTAssertTrue(bound.canDownload)
            XCTAssertTrue(GGMusicLibrary.validate([GGMusicFixtures.playlist([bound])]))
            let tampered = try GGMusicFixtures.changed(bound, ["catalogURL": "https://evil.example/track"])
            XCTAssertFalse(GGMusicLibrary.validate([GGMusicFixtures.playlist([tampered])]))
            XCTAssertEqual(try JSONDecoder().decode(GGMusicTrack.self, from: JSONEncoder().encode(bound)), bound)
        }
    }

    func testAttachingFileKeepsCatalogIdentityForReimport() throws {
        try ggMusicOnMain {
            let song = GGMusicTrack(url: "https://open.spotify.com/track/0123456789ABCDEFGHIJKL",
                                   title: "Song", performer: "Artist", duration: 60)
            let audio = GGMusicTrack.LocalAudio(bytes: 128, name: "Fixture.m4a", mimeType: "audio/mp4", resourceId: 10)
            let attached = GGMusicTrack(localAudio: audio, duration: 60, catalogTrack: song)
            XCTAssertEqual(attached.id, song.id)
            XCTAssertEqual(attached.sourceKey, song.sourceKey)
            XCTAssertEqual(attached.title, song.title)
            XCTAssertEqual(attached.performer, song.performer)
            XCTAssertFalse(attached.canDownload)
            XCTAssertNil(attached.externalURL)
            XCTAssertEqual(attached.offlineBytes, 128)
            XCTAssertTrue(GGMusicLibrary.validate([GGMusicFixtures.playlist([attached])]))
            XCTAssertNotEqual(GGMusicLibrary.offlineFileName(attached), GGMusicLibrary.offlineFileName(song))
        }
    }

    func testAudiusMatchRequiresFullRecordingAndPublicDownloadPermission() throws {
        let catalog = GGMusicTrack(url: "https://open.spotify.com/track/0123456789ABCDEFGHIJKL",
                                   title: "Fíxture Song", performer: "Fixture Artist", duration: 200)
        let matching: [String: Any] = [
            "id": "D7KyD", "title": "Fixture song", "user": ["name": "FIXTURE ARTIST"], "duration": 202,
            "is_downloadable": true, "is_download_gated": false, "access": ["download": true],
            "is_original_available": true, "orig_filename": "song.flac",
            "download": ["url": "https://audio.example/tracks/cidstream/fixture", "mirrors": ["https://mirror.example"]],
        ]
        func find(_ rows: [[String: Any]]) throws -> GGMusicInternetAudio.Source? {
            let data = try JSONSerialization.data(withJSONObject: ["data": rows])
            return GGMusicInternetAudio.source(from: data, matching: catalog)
        }
        let preview = matching.merging(["duration": 30], uniquingKeysWith: { _, chosen in chosen })
        let gated = matching.merging(["is_download_gated": true], uniquingKeysWith: { _, chosen in chosen })
        let denied = matching.merging(["access": ["download": false]], uniquingKeysWith: { _, chosen in chosen })
        XCTAssertNil(try find([preview, gated, denied]))
        let source = try XCTUnwrap(find([preview, gated, denied, matching]))
        XCTAssertEqual(source.url.absoluteString, "https://api.audius.co/v1/tracks/D7KyD/download")
        XCTAssertEqual(source.fileExtension, "flac")
        XCTAssertTrue(source.allowsURL(try XCTUnwrap(URL(string: "https://mirror.example/tracks/cidstream/fixture?filename=song"))))
        XCTAssertFalse(source.allowsURL(try XCTUnwrap(URL(string: "https://mirror.example/tracks/cidstream/different"))))
        XCTAssertFalse(source.allowsURL(try XCTUnwrap(URL(string: "https://unrelated.example/tracks/cidstream/fixture"))))
    }

    func testInternetAudioCanBeRemovedWithoutLosingCatalogEntry() throws {
        let catalog = GGMusicTrack(url: "https://open.spotify.com/track/0123456789ABCDEFGHIJKL",
                                   title: "Song", performer: "Artist", duration: 60)
        let source = try XCTUnwrap(GGMusicInternetAudio.directSource("https://files.example/song.MP3?download=1"))
        XCTAssertEqual(source.fileExtension, "mp3")
        XCTAssertFalse(source.allowsURL(try XCTUnwrap(URL(string: "https://other.example/song.mp3"))))
        XCTAssertNil(GGMusicInternetAudio.directSource("https://files.example/song.m3u8"))
        XCTAssertNil(GGMusicInternetAudio.directSource("http://files.example/song.mp3"))
        let audio = GGMusicTrack.LocalAudio(bytes: 10, name: "song.mp3", mimeType: "audio/mpeg",
                                           resourceId: 10, downloadedFromInternet: true)
        let downloaded = GGMusicTrack(localAudio: audio, duration: 60, catalogTrack: catalog)
        XCTAssertTrue(GGMusicLibrary.validate([GGMusicFixtures.playlist([downloaded])]))
        XCTAssertEqual(downloaded.removingInternetDownload(), catalog)
    }

    func testBatchFileMatchUsesDurationAndSkipsAmbiguousVersions() {
        let album = GGMusicTrack(url: "https://open.spotify.com/track/0123456789ABCDEFGHIJKL",
                                title: "Song", performer: "Artist", duration: 200)
        let edit = GGMusicTrack(url: "https://open.spotify.com/track/1111111111ABCDEFGHIJKL",
                               title: "Song", performer: "Artist", duration: 194)
        let another = GGMusicTrack(url: "https://open.spotify.com/track/2222222222ABCDEFGHIJKL",
                                  title: "Song", performer: "Artist", duration: 199)
        XCTAssertEqual(GGMusicLocalImport.matchedCatalogTrack([edit, album], duration: 199.8), album)
        XCTAssertNil(GGMusicLocalImport.matchedCatalogTrack([album, edit], duration: 30))
        XCTAssertNil(GGMusicLocalImport.matchedCatalogTrack([edit, another, album], duration: 199.5))
        XCTAssertNil(GGMusicLocalImport.matchedCatalogTrack([album, another, edit], duration: 199.5))
    }

    func testLibraryStoresMetadataWithoutPrivateMessageText() throws {
        try ggMusicOnMain {
            let file = GGMusicFixtures.file()
            let message = GGMusicFixtures.message(file: file)
            let track = GGMusicTrack(message: message, file: file)
            XCTAssertEqual(track.title, "Fixture song")
            XCTAssertEqual(track.performer, "Fixture artist")
            XCTAssertEqual(track.duration, 60)
            XCTAssertEqual(track.message, message.id)
            XCTAssertEqual(track.file?.fileId, file.fileId)
            let encoded = try XCTUnwrap(String(data: JSONEncoder().encode(track), encoding: .utf8))
            XCTAssertFalse(encoded.contains(message.text))
            XCTAssertTrue(GGMusicLibrary.validate([GGMusicFixtures.playlist([track])]))
        }
    }

    func testRawProtectionMissingPeerAndEphemeralMessagesCannotBeImported() {
        ggMusicOnMain {
            XCTAssertNotNil(GGMusicLibrary.musicFile(GGMusicFixtures.message()))
            let rejected = [
                GGMusicFixtures.message(flags: [.CopyProtected]),
                GGMusicFixtures.message(protectedPeer: true),
                GGMusicFixtures.message(missingPeer: true),
                GGMusicFixtures.message(namespace: Namespaces.Message.Local),
                GGMusicFixtures.message(file: GGMusicFixtures.file(voice: true)),
                GGMusicFixtures.message(file: GGMusicFixtures.file(round: true)),
                GGMusicFixtures.message(attributes: [AutoremoveTimeoutMessageAttribute(timeout: 30, countdownBeginTime: nil)]),
                GGMusicFixtures.message(attributes: [AutoclearTimeoutMessageAttribute(timeout: 30, countdownBeginTime: nil)]),
                GGMusicFixtures.message(attributes: [AutoremoveTimeoutMessageAttribute(timeout: viewOnceTimeout, countdownBeginTime: nil)]),
            ]
            for message in rejected { XCTAssertNil(GGMusicLibrary.musicFile(message)) }
        }
    }

    func testMatchingFileRequiresMessageFileAndResourceIdentity() {
        ggMusicOnMain {
            let file = GGMusicFixtures.file()
            let message = GGMusicFixtures.message(file: file)
            let track = GGMusicTrack(message: message, file: file)
            XCTAssertNotNil(GGMusicLibrary.matchingFile(message, track: track))
            XCTAssertNil(GGMusicLibrary.matchingFile(GGMusicFixtures.message(id: 2, file: file), track: track))
            XCTAssertNil(GGMusicLibrary.matchingFile(GGMusicFixtures.message(file: GGMusicFixtures.file(id: 2)), track: track))
            XCTAssertNil(GGMusicLibrary.matchingFile(GGMusicFixtures.message(file: GGMusicFixtures.file(resourceId: 20)), track: track))
            XCTAssertNil(GGMusicLibrary.matchingFile(GGMusicFixtures.message(protectedPeer: true), track: track))
        }
    }

    func testValidationRejectsDuplicateIdsInvalidProvidersAndMetadataBounds() throws {
        try ggMusicOnMain {
            let track = GGMusicFixtures.track()
            let playlist = GGMusicFixtures.playlist([track])
            XCTAssertFalse(GGMusicLibrary.validate([playlist, playlist]))
            XCTAssertFalse(GGMusicLibrary.validate([playlist, GGMusicFixtures.playlist([track])]))
            let invalidFields: [[String: Any]] = [
                ["id": "../escape"], ["duration": -1], ["duration": 604801],
                ["title": String(repeating: "a", count: 4097)],
                ["performer": String(repeating: "a", count: 513)],
                ["fileData": Data(repeating: 1, count: 256 * 1024 + 1).base64EncodedString()],
                ["namespace": Namespaces.Message.Local],
            ]
            for fields in invalidFields {
                XCTAssertFalse(GGMusicLibrary.validate([GGMusicFixtures.playlist([try GGMusicFixtures.changed(track, fields)])]))
            }
            XCTAssertFalse(GGMusicLibrary.validate([GGMusicFixtures.playlist([GGMusicTrack(url: "https://evil.example/audio")])]))
            XCTAssertTrue(GGMusicLibrary.validate([GGMusicFixtures.playlist([
                GGMusicTrack(url: "https://open.spotify.com/track/0123456789ABCDEFGHIJKL"),
            ])]))
        }
    }

    func testOfflineFilenameBindsEverySnapshotFieldAndCannotBeAProviderPath() throws {
        try ggMusicOnMain {
            let track = GGMusicFixtures.track()
            let name = GGMusicLibrary.offlineFileName(track)
            XCTAssertEqual(name, GGMusicLibrary.offlineFileName(track))
            XCTAssertTrue(name.hasPrefix(track.id + "."))
            XCTAssertTrue(name.hasSuffix(".audio"))
            XCTAssertFalse(name.contains("/"))
            let fields: [[String: Any]] = [
                ["title": "new title"], ["performer": "new artist"], ["duration": 61],
                ["messageId": 2], ["peerId": GGMusicFixtures.peerId.toInt64() + 1],
                ["namespace": Namespaces.Message.Local], ["fileData": Data([1, 2, 3]).base64EncodedString()],
            ]
            for field in fields {
                let changed = try GGMusicFixtures.changed(track, field)
                XCTAssertEqual(changed.id, track.id)
                XCTAssertNotEqual(GGMusicLibrary.offlineFileName(changed), name)
            }
        }
    }

    func testServiceLinksUseOfficialHTTPSHostsWithoutLoginOrPort() {
        ggMusicOnMain {
            for url in ["http://open.spotify.com/track/0123456789ABCDEFGHIJKL",
                "https://open.spotify.com.evil.example/track/0123456789ABCDEFGHIJKL",
                "https://user@open.spotify.com/track/0123456789ABCDEFGHIJKL",
                "https://open.spotify.com:443/track/0123456789ABCDEFGHIJKL",
                "javascript:alert(1)"] { XCTAssertNil(GGMusicServiceLink(url)) }
            let youtube = GGMusicServiceLink("https://music.youtube.com/watch?v=abcdefghijk")
            XCTAssertEqual(youtube?.embed.absoluteString, "https://www.youtube.com/embed/abcdefghijk")
            let spotify = GGMusicServiceLink("https://open.spotify.com/track/0123456789ABCDEFGHIJKL?si=tracking")
            XCTAssertEqual(spotify?.embed.absoluteString, "https://open.spotify.com/embed/track/0123456789ABCDEFGHIJKL")
        }
    }

    func testEmbeddedPlaybackPreservesProviderParameters() throws {
        let youtube = try XCTUnwrap(GGMusicServiceLink("https://music.youtube.com/playlist?list=PLabcdefghijk"))
        let video = youtube.playbackRequest(bundleIdentifier: "org.example.FlashGram", autoplay: true)
        XCTAssertEqual(video.url?.absoluteString, "https://www.youtube.com/embed/videoseries?list=PLabcdefghijk&playsinline=1&autoplay=1")
        XCTAssertEqual(video.value(forHTTPHeaderField: "Referer"), "https://org.example.flashgram")
        XCTAssertTrue(youtube.playbackRequest(bundleIdentifier: nil, autoplay: false).url?.absoluteString.hasSuffix("autoplay=0") == true)

        let soundCloud = try XCTUnwrap(GGMusicServiceLink("https://soundcloud.com/artist/title"))
        let audio = soundCloud.playbackRequest(bundleIdentifier: "org.example.FlashGram", autoplay: true)
        let query = try XCTUnwrap(audio.url.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false)?.queryItems })
        XCTAssertEqual(query.first(where: { $0.name == "url" })?.value, "https://soundcloud.com/artist/title")
        XCTAssertEqual(query.first(where: { $0.name == "auto_play" })?.value, "true")
        XCTAssertNil(audio.value(forHTTPHeaderField: "Referer"))

        let apple = try XCTUnwrap(GGMusicServiceLink("https://music.apple.com/ua/album/album/123?i=456"))
        XCTAssertEqual(apple.playbackRequest(bundleIdentifier: nil, autoplay: true).url?.absoluteString,
                       "https://embed.music.apple.com/ua/album/album/123?i=456")
    }

    func testYouTubeWatchLinkCanAlsoImportItsPlaylist() throws {
        let link = try XCTUnwrap(GGMusicServiceLink("https://music.youtube.com/watch?v=abcdefghijk&list=PLabcdefghijk"))
        XCTAssertEqual(link.youtubePlaylistID, "PLabcdefghijk")
        XCTAssertEqual(link.embed.path, "/embed/abcdefghijk")
    }

    func testPlayerRejectsExternalAppAndNonEmbedNavigation() throws {
        let link = try XCTUnwrap(GGMusicServiceLink("https://open.spotify.com/track/0123456789ABCDEFGHIJKL"))
        XCTAssertTrue(link.allowsPlayerFrame(link.embed, isMainFrame: true))
        XCTAssertTrue(link.allowsPlayerFrame(URL(string: "about:blank")!, isMainFrame: true))
        XCTAssertFalse(link.allowsPlayerFrame(link.original, isMainFrame: true))
        XCTAssertFalse(link.allowsPlayerFrame(URL(string: "https://example.com")!, isMainFrame: true))
        XCTAssertFalse(link.allowsPlayerFrame(URL(string: "spotify:track:0123456789ABCDEFGHIJKL")!, isMainFrame: false))
    }

    func testSpotifyPagesKeepUnindexedRowsAndReconcileLaterPositions() {
        let first = "https://open.spotify.com/track/0123456789ABCDEFGHIJKL"
        let second = "https://open.spotify.com/track/ZYXWVUTSRQPONMLKJIHGFE"
        func row(_ url: String, _ position: Int?) -> GGSpotifyPlaylistPage.Row {
            return .init(position: position, url: url, title: "Test", artist: "Artist", image: "", duration: "3:17")
        }
        let initial = GGSpotifyPlaylistPage.Page(total: 0, rows: [row(first, nil), row(second + "?si=tracking", nil)], title: nil)
            .merging(nil, limit: 6)
        XCTAssertEqual(initial.rows.map(\.url), [first, second])
        XCTAssertFalse(initial.isComplete)
        let page = GGSpotifyPlaylistPage.Page(total: 3, rows: [row(second, 1), row(first, 0), row(first, 2)], title: "Playlist")
            .merging(initial, limit: 6)
        XCTAssertEqual(page.rows.map(\.url), [first, second, first])
        XCTAssertEqual(page.rows.compactMap(\.position), [0, 1, 2])
        XCTAssertTrue(page.isComplete)
    }

    func testServiceQueueAcceptsPastedLinksWithoutAudioMetadata() throws {
        let pasted = GGMusicTrack(url: "https://music.youtube.com/watch?v=abcdefghijk")
        let next = GGMusicTrack(url: "https://www.youtube.com/watch?v=lmnopqrstuv", title: "Next", performer: "Artist")
        let link = try XCTUnwrap(pasted.externalURL.flatMap(GGMusicServiceLink.init))
        var queue = GGMusicServiceQueue(selected: pasted, link: link, playlist: [pasted, next])
        XCTAssertFalse(queue.current.track.hasServiceAudioMetadata)
        XCTAssertTrue(queue.move(by: 1))
        XCTAssertEqual(queue.current.track, next)
        XCTAssertTrue(queue.current.track.hasServiceAudioMetadata)
        XCTAssertFalse(queue.move(by: 1))
    }
}

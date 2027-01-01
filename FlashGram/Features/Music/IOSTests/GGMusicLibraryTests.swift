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
            let withoutLength = GGMusicTrack(url: "https://open.spotify.com/track/0123456789ABCDEFGHIJKL",
                                            title: "Fíxture Song", performer: "FIXTURE ARTIST", duration: 0)
            XCTAssertTrue(withoutLength.canSearchFullAudio)
            XCTAssertFalse(withoutLength.canFindFullAudio)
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

    func testServiceRowGainsItsLengthWithoutLosingIdentity() throws {
        let url = "https://music.youtube.com/watch?v=J7p4bzqLvCw"
        let row = GGMusicTrack(url: url, title: "Blinding Lights", performer: "The Weeknd")
        XCTAssertFalse(row.canFindFullAudio)
        let filled = try XCTUnwrap(row.withDuration(202))
        XCTAssertEqual(filled.id, row.id)
        XCTAssertEqual(filled.duration, 202)
        XCTAssertEqual(filled.sourceKey, row.sourceKey)
        XCTAssertEqual(filled.title, row.title)
        XCTAssertEqual(filled.performer, row.performer)
        XCTAssertTrue(filled.canFindFullAudio)
        XCTAssertTrue(GGMusicLibrary.validate([GGMusicFixtures.playlist([filled])]))
        XCTAssertNil(row.withDuration(0))
        XCTAssertNil(row.withDuration(202))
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

    func testAudiusScoresEveryDownloadableCandidateAndRejectsAnUnresolvedTie() throws {
        let url = "https://open.spotify.com/track/0123456789ABCDEFGHIJKL"
        let catalog = GGMusicTrack(url: url, title: "Song", performer: "Artist", duration: 200)
        func candidate(_ id: String, _ duration: Int, title: String = "Song", isrc: String? = nil) -> [String: Any] {
            var value: [String: Any] = [
                "id": id, "title": title, "user": ["name": "Artist"], "duration": duration,
                "is_downloadable": true, "access": ["download": true],
                "download": ["url": "https://audio.example/tracks/cidstream/\(id)"],
            ]
            if let isrc { value["isrc"] = isrc }
            return value
        }
        func find(_ rows: [[String: Any]], reference: GGMusicTrack) throws -> String? {
            let data = try JSONSerialization.data(withJSONObject: ["data": rows])
            return GGMusicInternetAudio.source(from: data, matching: reference)?.url.deletingLastPathComponent().lastPathComponent
        }
        let laterExact = candidate("TrackB", 200, title: "Song (Official Audio)")
        let first = candidate("TrackA", 202)
        let instrumental = candidate("TrackC", 200, title: "Song - Instrumental")
        XCTAssertEqual(try find([first, instrumental, laterExact], reference: catalog), "TrackB")
        XCTAssertEqual(try find([laterExact, first, instrumental], reference: catalog), "TrackB")
        XCTAssertNil(try find([laterExact, candidate("TrackD", 200)], reference: catalog))

        let identified = GGMusicTrack(url: url, title: "Song", performer: "Artist", duration: 200, isrc: "us-rc1-76-07839")
        let different = candidate("TrackE", 200, isrc: "USRC17607838")
        let same = candidate("TrackF", 202, isrc: "USRC17607839")
        XCTAssertEqual(try find([different, laterExact, same], reference: identified), "TrackF")
        XCTAssertNil(try find([different], reference: identified))
    }

    func testRecordingMatchKeepsLiveAcousticCoverAndTempoQualifiers() {
        let url = "https://open.spotify.com/track/0123456789ABCDEFGHIJKL"
        let original = GGMusicTrack(url: url, title: "Song", performer: "Artist", duration: 200)
        for variant in ["Live", "Instrumental", "Acoustic", "Cover", "Remix", "Sped Up", "Slowed", "Karaoke", "Radio Edit"] {
            let track = GGMusicTrack(url: url, title: "Song (\(variant))", performer: "Artist", duration: 200)
            XCTAssertNil(original.recordingMatch(track), variant)
            XCTAssertNotNil(track.recordingMatch(track), variant)
        }
        let alternateArtist = GGMusicTrack(url: url, title: "Song", performer: "Other Artist", duration: 200)
        XCTAssertNil(original.recordingMatch(alternateArtist))
        let unknownDuration = GGMusicTrack(url: url, title: "Song", performer: "Artist")
        XCTAssertNil(original.recordingMatch(unknownDuration))
    }

    func testYouTubeSearchRetainsRecordingMetadataForNativeMatching() throws {
        func row(id: String, type: String?, details: String) -> [String: Any] {
            var watch: [String: Any] = ["videoId": id]
            if let type {
                watch["watchEndpointMusicSupportedConfigs"] = ["watchEndpointMusicConfig": ["musicVideoType": type]]
            }
            return ["musicResponsiveListItemRenderer": [
                "overlay": ["musicItemThumbnailOverlayRenderer": ["content": ["musicPlayButtonRenderer": [
                    "playNavigationEndpoint": ["watchEndpoint": watch],
                ]]]],
                "flexColumns": [
                    ["musicResponsiveListItemFlexColumnRenderer": ["text": ["runs": [["text": "Song"]]]]],
                    ["musicResponsiveListItemFlexColumnRenderer": ["text": ["runs": [["text": details]]]]],
                ],
                "fixedColumns": [
                    ["musicResponsiveListItemFixedColumnRenderer": ["text": ["runs": [["text": "3:20"]]]]],
                ],
            ]]
        }
        let rows = [
            row(id: "12345678901", type: "MUSIC_VIDEO_TYPE_OMV", details: "Video • Artist"),
            row(id: "12345678902", type: "MUSIC_VIDEO_TYPE_ATV", details: "Song • Artist • Album"),
            row(id: "12345678903", type: nil, details: "Video • Artist"),
            row(id: "12345678904", type: "MUSIC_VIDEO_TYPE_UGC", details: "Song • Artist"),
        ]
        let data = try JSONSerialization.data(withJSONObject: ["contents": rows])
        let results = try XCTUnwrap(GGMusicSongSearch.musicResults(data))
        let recording = try XCTUnwrap(results.first { $0.sourceKey == "https://music.youtube.com/watch?v=12345678902" })
        XCTAssertEqual(results.count, 4)
        XCTAssertEqual(recording.title, "Song")
        XCTAssertEqual(recording.performer, "Artist")
        XCTAssertEqual(recording.duration, 200)
    }

    func testYouTubeSearchParsesTheTopResultCardAsTheOfficialSong() throws {
        func subtitle(_ runs: [[String: Any]]) -> [String: Any] {
            return ["runs": runs]
        }
        let card: [String: Any] = ["musicCardShelfRenderer": [
            "title": subtitle([["text": "NO BATIDÃO"]]),
            "subtitle": subtitle([
                ["text": "Song"], ["text": " • "], ["text": "ZXKAI"], ["text": " & "], ["text": "slxughter"],
                ["text": " • "], ["text": "1:30"],
            ]),
            "onTap": ["watchEndpoint": ["videoId": "ZB0amc1TZ3Y",
                                        "watchEndpointMusicSupportedConfigs": ["watchEndpointMusicConfig": ["musicVideoType": "MUSIC_VIDEO_TYPE_ATV"]]]],
        ]]
        let album: [String: Any] = ["musicCardShelfRenderer": [
            "title": subtitle([["text": "After Hours"]]),
            "subtitle": subtitle([["text": "Album"], ["text": " • "], ["text": "The Weeknd"], ["text": " • "], ["text": "2020"]]),
            "onTap": ["browseEndpoint": ["browseId": "MPREb_TH6Wut5eTMQ"]],
        ]]
        let data = try JSONSerialization.data(withJSONObject: ["contents": [album, card]])
        let results = try XCTUnwrap(GGMusicSongSearch.musicResults(data))
        // An album, playlist or artist card opens a browse page, never a video.
        XCTAssertEqual(results.count, 1)
        let song = try XCTUnwrap(results.first)
        XCTAssertEqual(song.sourceKey, "https://music.youtube.com/watch?v=ZB0amc1TZ3Y")
        XCTAssertEqual(song.title, "NO BATIDÃO")
        XCTAssertEqual(song.performer, "ZXKAI & slxughter")
        XCTAssertEqual(song.duration, 90)
        let service = GGMusicTrack(url: "https://open.spotify.com/track/0000000011ABCDEFGHIJKL",
                                   title: "NO BATIDÃO", performer: "ZXKAI, slxughter", duration: 90)
        XCTAssertNotNil(service.recordingMatch(song))
    }

    func testYouTubeSearchSkipsTheOfficialVideoCard() throws {
        // "Dai Dai" search: the Top Result is the official music video (4:01).
        // The song itself ("Dai Dai • Song • Shakira & Burna Boy", 3:43) is a
        // separate row; adopting the video's length made the saved track run
        // minutes longer than the recording on Spotify.
        let video: [String: Any] = ["musicCardShelfRenderer": [
            "title": ["runs": [["text": "Dai Dai"]]],
            "subtitle": ["runs": [["text": "Video"], ["text": " • "], ["text": "Shakira & Burna Boy"],
                                  ["text": " • "], ["text": "1.5B views"], ["text": " • "], ["text": "4:01"]]],
            "onTap": ["watchEndpoint": ["videoId": "fcnDmrtj6Sk",
                                        "watchEndpointMusicSupportedConfigs": ["watchEndpointMusicConfig": ["musicVideoType": "MUSIC_VIDEO_TYPE_OMV"]]]],
        ]]
        let song: [String: Any] = ["musicResponsiveListItemRenderer": [
            "overlay": ["musicItemThumbnailOverlayRenderer": ["content": ["musicPlayButtonRenderer": [
                "playNavigationEndpoint": ["watchEndpoint": ["videoId": "lFQdcPTTzSg"]],
            ]]]],
            "flexColumns": [
                ["musicResponsiveListItemFlexColumnRenderer": ["text": ["runs": [["text": "Dai Dai"]]]]],
                ["musicResponsiveListItemFlexColumnRenderer": ["text": ["runs": [["text": "Song • Shakira & Burna Boy"]]]]],
                ["musicResponsiveListItemFlexColumnRenderer": ["text": ["runs": [["text": "1.9B plays"]]]]],
            ],
        ]]
        let data = try JSONSerialization.data(withJSONObject: ["contents": [video, song]])
        let results = try XCTUnwrap(GGMusicSongSearch.musicResults(data))
        XCTAssertEqual(results.map(\.sourceKey), ["https://music.youtube.com/watch?v=lFQdcPTTzSg"])
    }

    func testYouTubePlayerResponseYieldsOnlyTheExactAACStream() throws {
        let catalog = GGMusicTrack(url: "https://open.spotify.com/track/0123456789ABCDEFGHIJKL",
                                   title: "Fíxture Song", performer: "Fixture Artist", duration: 200)
        XCTAssertEqual(GGMusicSongSearch.videoID(of: GGMusicTrack(url: "https://music.youtube.com/watch?v=12345678901")),
                       "12345678901")
        func response(seconds: String, formats: [[String: Any]]) throws -> Data {
            return try JSONSerialization.data(withJSONObject: [
                "videoDetails": ["videoId": "12345678901", "lengthSeconds": seconds],
                "streamingData": ["adaptiveFormats": formats],
            ])
        }
        let opus: [String: Any] = [
            "itag": 251, "mimeType": "audio/webm; codecs=\"opus\"", "bitrate": 130_000, "contentLength": "3200000",
            "url": "https://rr1.googlevideo.com/videoplayback?id=opaque&itag=251",
        ]
        let aac: [String: Any] = [
            "itag": 140, "mimeType": "audio/mp4; codecs=\"mp4a.40.2\"", "bitrate": 129_000, "contentLength": "3264188",
            "url": "https://rr1.googlevideo.com/videoplayback?id=opaque&itag=140",
        ]
        // The native player decodes AAC only, so a WebM/Opus rendition is never offered and the
        // response's own length has to agree with the service row the recording came from.
        XCTAssertNil(GGMusicYouTubeAudio.source(from: try response(seconds: "200", formats: [opus]), videoID: "12345678901",
                                                matching: catalog))
        XCTAssertNil(GGMusicYouTubeAudio.source(from: try response(seconds: "190", formats: [opus, aac]), videoID: "12345678901",
                                                matching: catalog))
        let source = try XCTUnwrap(GGMusicYouTubeAudio.source(from: try response(seconds: "202", formats: [opus, aac]),
                                                              videoID: "12345678901", matching: catalog))
        XCTAssertEqual(source.fileExtension, "m4a")
        XCTAssertEqual(source.duration, 202)
        XCTAssertEqual(source.filename, "Fíxture Song.m4a")
        XCTAssertEqual(source.stream?.itag, 140)
        XCTAssertEqual(source.stream?.length, 3_264_188)
        XCTAssertEqual(source.match?.sameISRC, false)
        XCTAssertEqual(source.match?.durationDifference, 2)
        XCTAssertTrue(source.allowsURL(try XCTUnwrap(URL(string: "https://rr1.googlevideo.com/videoplayback?id=opaque&itag=140"))))
        XCTAssertFalse(source.allowsURL(try XCTUnwrap(URL(string: "https://rr1.googlevideo.com/videoplayback?id=other&itag=140"))))
        XCTAssertFalse(source.allowsURL(try XCTUnwrap(URL(string: "https://example.com/videoplayback?id=opaque"))))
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

    func testYouTubeWatchLinkCanAlsoImportItsPlaylist() throws {
        let link = try XCTUnwrap(GGMusicServiceLink("https://music.youtube.com/watch?v=abcdefghijk&list=PLabcdefghijk"))
        XCTAssertEqual(link.youtubePlaylistID, "PLabcdefghijk")
        XCTAssertEqual(link.embed.path, "/embed/abcdefghijk")
    }

    func testSpotifyEmbedDurationUsesMillisecondsForTracksAndEpisodes() throws {
        let episode = try XCTUnwrap(GGMusicServiceLink("https://open.spotify.com/episode/3mMHx0ObIQNiewiCeucxkf"))
        let track = try XCTUnwrap(GGMusicServiceLink("https://open.spotify.com/track/7ouMYWpwJ422jRcDASZB7P"))
        func page(_ uri: String, milliseconds: Int) throws -> Data {
            let entity: [String: Any] = ["uri": uri, "name": "Vogue", "artists": [["name": "Don Toliver"], ["name": "Tame Impala"]], "duration": milliseconds]
            let root: [String: Any] = ["props": ["pageProps": ["state": ["data": ["entity": entity]]]]]
            let json = try JSONSerialization.data(withJSONObject: root)
            return Data(("<script id=\"__NEXT_DATA__\" type=\"application/json\">" + String(decoding: json, as: UTF8.self) + "</script>").utf8)
        }
        let episodePage = try page("spotify:episode:3mMHx0ObIQNiewiCeucxkf", milliseconds: 96_548)
        let trackPage = try page("spotify:track:7ouMYWpwJ422jRcDASZB7P", milliseconds: 366_213)
        XCTAssertTrue(episode.isSpotifyEpisode)
        XCTAssertEqual(episode.spotifyItem(in: episodePage)?.duration, 96)
        XCTAssertNil(track.spotifyItem(in: episodePage))
        let item = try XCTUnwrap(track.spotifyItem(in: trackPage))
        XCTAssertEqual(item.duration, 366)
        XCTAssertEqual(item.title, "Vogue")
        XCTAssertEqual(item.performer, "Don Toliver, Tame Impala")

        // A song that was imported without its name gets it and stays the same row; one that has a name keeps it.
        let nameless = GGMusicTrack(url: track.original.absoluteString)
        XCTAssertFalse(nameless.hasServiceAudioMetadata)
        let named = try XCTUnwrap(nameless.named(item.title, by: item.performer, duration: item.duration))
        XCTAssertEqual([named.id, named.title, named.performer], [nameless.id, "Vogue", "Don Toliver, Tame Impala"])
        XCTAssertEqual(named.duration, 366)
        XCTAssertTrue(named.hasServiceAudioMetadata)
        XCTAssertNil(named.named("Other", by: "", duration: 1))
        XCTAssertNil(nameless.named("", by: "", duration: 1))
    }

    func testEpisodeVideoMatchesPerformanceInPublicDescriptionAndDuration() throws {
        let reference = GGMusicTrack(url: "https://open.spotify.com/episode/3mMHx0ObIQNiewiCeucxkf",
                                     title: "Rapture - Soldier Boy/Jensen Ackles", performer: "Soldier Boy Rapture", duration: 96)
        let video = GGMusicTrack(url: "https://music.youtube.com/watch?v=li2WDMgHxD0",
                                 title: "Soldier Boy | Guest Appearance on Solid Gold", performer: "Vought International", duration: 97)
        let candidate = GGMusicSongSearch.EpisodeVideo(track: video, description: "Soldier Boy sings Blondie's Rapture", verified: true)
        XCTAssertNotNil(GGMusicYouTubeAudio.episodeVideoMatchScore(reference: reference, candidate: candidate))
        let wrongVersion = GGMusicTrack(url: "https://music.youtube.com/watch?v=ocI-ExW-jMg",
                                       title: "Soldier Boy Singing Rapture", performer: "Jensen Ackles", duration: 82)
        XCTAssertNil(GGMusicYouTubeAudio.episodeVideoMatchScore(reference: reference,
            candidate: .init(track: wrongVersion, description: "", verified: false)))
        let wrongArtist = GGMusicTrack(url: "https://music.youtube.com/watch?v=pHCdS7O248g",
                                      title: "Rapture", performer: "Blondie", duration: 97)
        XCTAssertNil(GGMusicYouTubeAudio.episodeVideoMatchScore(reference: reference,
            candidate: .init(track: wrongArtist, description: "", verified: true)))
    }

    /// The labels of a service hid the original of "Enemy" behind covers and film scenes.
    func testServiceLabelsAreNotSearchedFor() {
        for (title, bare) in [("Enemy (with JID) - from the series Arcane League of Legends", "Enemy"), ("Africa - Remastered 2018", "Africa"), ("Hotel California - 2013 Remaster", "Hotel California"),
                              ("Layla - Acoustic Live", "Layla - Acoustic Live"), ("Stay (Slowed)", "Stay (Slowed)"), ("1999", "1999")] {
            XCTAssertEqual(GGMusicYouTubeAudio.bareTitle(title), bare, title)
        }
        let enemy = GGMusicTrack(url: "https://open.spotify.com/track/1r9xUipOqoNwggBpENDsvJ", title: "Enemy (with JID) - from the series Arcane League of Legends", performer: "Imagine Dragons, JID, Arcane, League of Legends", duration: 173)
        XCTAssertEqual(GGMusicYouTubeAudio.searchQuery(enemy), "Enemy Imagine Dragons JID")
    }

    /// A few searches go at once, the rest take turns; a refusal holds all of them.
    func testSearchKeepsItsPace() {
        let pace = GGMusicSongSearch.Pace(interval: 2.5, burst: 3), now = Date()
        for (turn, expected) in [0, 0, 0, 2.5, 5].enumerated() {
            XCTAssertEqual(pace.wait(now: now), expected, accuracy: 0.001, "turn \(turn)")
        }
        XCTAssertEqual(pace.wait(now: now.addingTimeInterval(60)), 0)
        pace.rest(seconds: 15, now: now.addingTimeInterval(60))
        XCTAssertEqual(pace.wait(now: now.addingTimeInterval(60)), 15, accuracy: 0.001)
    }

    func testSpotifyPagesKeepUnindexedRowsAndReconcileLaterPositions() {
        let first = "https://open.spotify.com/track/0123456789ABCDEFGHIJKL"
        let second = "https://open.spotify.com/track/ZYXWVUTSRQPONMLKJIHGFE"
        func row(_ url: String, _ position: Int?, duration: String = "3:17") -> GGSpotifyPlaylistPage.Row {
            return .init(position: position, url: url, title: "Test", artist: "Artist", image: "", duration: duration, isrc: nil)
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
        let later = GGSpotifyPlaylistPage.Page(total: 3, rows: [row(second, 1, duration: "")], title: nil).merging(page, limit: 6)
        XCTAssertEqual(later.rows.map(\.duration), ["3:17", "3:17", "3:17"])
    }

    /// Its data counted 119 songs, the list showed 118.
    func testSongsThatSpotifyHidesAreNotMissing() {
        func page(total: Int, positions: [Int?], isEnd: Bool?) -> GGSpotifyPlaylistPage.Page {
            return .init(total: total, rows: positions.map { .init(position: $0, url: "https://open.spotify.com/track/0123456789ABCDEFGHIJKL", title: "Test", artist: "Artist", image: "", duration: "3:17", isrc: nil) }, title: "Playlist", isEnd: isEnd)
        }
        let list = Array(0 ..< 118).map(Optional.init)
        let settled = page(total: 119, positions: list, isEnd: true).withoutHiddenSongs
        XCTAssertEqual(settled?.displayTotal, 118)
        XCTAssertEqual(settled?.isComplete, true)
        XCTAssertEqual(page(total: 119, positions: Array(repeating: nil, count: 118), isEnd: true).withoutHiddenSongs?.displayTotal, 118)
        // The list goes on, has a gap, lacks too many, or lacks nothing.
        XCTAssertNil(page(total: 119, positions: list, isEnd: false).withoutHiddenSongs)
        XCTAssertNil(page(total: 119, positions: list, isEnd: nil).withoutHiddenSongs)
        XCTAssertNil(page(total: 120, positions: list.filter { $0 != 50 } + [118], isEnd: true).withoutHiddenSongs)
        XCTAssertNil(page(total: 200, positions: list, isEnd: true).withoutHiddenSongs)
        XCTAssertNil(page(total: 12, positions: Array(0 ..< 10).map(Optional.init), isEnd: true).withoutHiddenSongs)
        XCTAssertNil(page(total: 118, positions: list, isEnd: true).withoutHiddenSongs)
    }
}

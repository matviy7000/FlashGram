import Foundation
import CryptoKit
import Postbox
import TelegramCore
import AccountContext
import SwiftSignalKit
import GGCore

struct GGMusicTrack: Codable, Equatable, Hashable, GGSettingValue {
    struct Recording: Hashable {
        let title: String
        let performer: String

        init?(title: String, performer: String) {
            func searchKey(_ text: String) -> String {
                return text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
                    .split(whereSeparator: { !$0.isLetter && !$0.isNumber }).joined(separator: " ")
            }
            // These labels describe the upload. Musical qualifiers such as
            // live, instrumental, remix and slowed remain part of the title.
            let audioLabels = [" (official audio)", " [official audio]", " - official audio"]
            let bareTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
            let label = audioLabels.first { bareTitle.lowercased().hasSuffix($0) }
            self.title = searchKey(label.map { String(bareTitle.dropLast($0.count)) } ?? bareTitle)
            self.performer = searchKey(performer)
            // Service and YouTube Music rows can omit the artist; the title is
            // still enough to search and compare them.
            guard !self.title.isEmpty else { return nil }
        }
    }

    struct LocalAudio: Codable, Equatable, Hashable {
        static let maximumBytes = 256 * 1_024 * 1_024
        let bytes: Int
        let name: String
        let mimeType: String
        let resourceId: Int64
        let downloadedFromInternet: Bool?

        init(bytes: Int, name: String, mimeType: String, resourceId: Int64, downloadedFromInternet: Bool? = nil) {
            self.bytes = bytes
            self.name = name
            self.mimeType = mimeType
            self.resourceId = resourceId
            self.downloadedFromInternet = downloadedFromInternet
        }
    }

    let id: String
    let title: String
    let performer: String
    let duration: Int
    let isrc: String?
    let peerId: Int64?
    let namespace: Int32?
    let messageId: Int32?
    let fileData: Data?
    let externalURL: String?
    let catalogURL: String?
    let artworkURL: String?
    let localAudio: LocalAudio?
    /// The YouTube Music recording that was found or chosen for this service row at the import. Absent from the stored
    /// JSON of every other row, which keeps the names of its offline files.
    let recordingURL: String?

    var canDownload: Bool { return self.externalURL == nil && self.localAudio == nil }
    var offlineBytes: Int64? { return self.localAudio.map { Int64($0.bytes) } ?? self.file?.size }
    var serviceURL: String? { return self.catalogURL ?? self.externalURL }

    /// The song as its service names it. Its length is not known any more: this one is the file's, which can be a wrong one.
    var serviceSong: GGMusicTrack? {
        guard self.localAudio?.downloadedFromInternet == true, let catalogURL else { return nil }
        return GGMusicTrack(url: catalogURL, title: self.title, performer: self.performer, artworkURL: self.artworkURL, id: self.id, isrc: self.isrc)
    }

    func removingInternetDownload() -> GGMusicTrack? {
        guard self.localAudio?.downloadedFromInternet == true, let catalogURL else { return nil }
        return GGMusicTrack(url: catalogURL, title: self.title, performer: self.performer,
                            duration: self.duration, artworkURL: self.artworkURL, id: self.id, isrc: self.isrc, recordingURL: self.recordingURL)
    }

    var message: MessageId? {
        guard let peerId, let namespace, let messageId else { return nil }
        return MessageId(peerId: PeerId(peerId), namespace: namespace, id: messageId)
    }

    var file: TelegramMediaFile? {
        guard let fileData else { return nil }
        return PostboxDecoder(buffer: MemoryBuffer(data: fileData)).decodeRootObject() as? TelegramMediaFile
    }

    var sourceKey: String {
        if let url = self.serviceURL { return url }
        if self.localAudio != nil { return self.id }
        return "\(peerId ?? 0):\(namespace ?? 0):\(messageId ?? 0)"
    }

    init(message: Message, file: TelegramMediaFile) {
        self.id = UUID().uuidString
        var title = file.fileName ?? GGStrings.Music.untitled
        var performer = ""
        var duration = 0
        for attribute in file.attributes {
            if case let .Audio(_, value, name, artist, _) = attribute {
                if let name, !name.isEmpty { title = name }
                performer = artist ?? ""
                duration = value
            }
        }
        self.title = String(title.prefix(512))
        self.performer = String(performer.prefix(512))
        self.duration = duration
        self.isrc = nil
        self.peerId = message.id.peerId.toInt64()
        self.namespace = message.id.namespace
        self.messageId = message.id.id
        let encoder = PostboxEncoder()
        encoder.encodeRootObject(file)
        self.fileData = encoder.makeData()
        self.externalURL = nil
        self.catalogURL = nil
        self.artworkURL = nil
        self.localAudio = nil
        self.recordingURL = nil
    }

    /// It can sound: from its file or message, or from the upload that stands for it. A link to a whole playlist cannot.
    var isPlayable: Bool {
        guard let externalURL else { return true }
        return GGMusicServiceLink(externalURL)?.youtubePlaylistID == nil && (self.hasServiceAudioMetadata || GGMusicSongSearch.videoID(of: self) != nil)
    }

    /// Recordings that were kept with a playlist come from a search that often missed the original, so they are looked up anew.
    var withoutLegacyRecording: GGMusicTrack {
        guard let externalURL, self.recordingURL != nil else { return self }
        return GGMusicTrack(url: externalURL, title: self.title, performer: self.performer, duration: self.duration,
                            artworkURL: self.artworkURL, id: self.id, isrc: self.isrc)
    }

    var hasServiceAudioMetadata: Bool {
        guard let externalURL else { return false }
        return self.title != externalURL && !self.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// A Spotify import or a YouTube Music row can arrive without a length: the
    /// page that produced it did not render one. The length is then resolved
    /// together with the audio, so the missing number must not block the lookup.
    var canSearchFullAudio: Bool { return self.hasServiceAudioMetadata }
    var canFindFullAudio: Bool { return self.hasServiceAudioMetadata && self.duration > 0 }
    var recording: Recording? { return Recording(title: self.title, performer: self.performer) }

    /// A service row can be stored before its length is known (YouTube Music's
    /// search rows carry the play count, not the duration). Filling it in keeps
    /// the row's identity so playlists holding it keep their offline copies.
    func withDuration(_ duration: Int) -> GGMusicTrack? {
        guard let externalURL, (1 ... 604_800).contains(duration), duration != self.duration else { return nil }
        return GGMusicTrack(url: externalURL, title: self.title, performer: self.performer, duration: duration,
                            artworkURL: self.artworkURL, id: self.id, isrc: self.isrc, recordingURL: self.recordingURL)
    }

    /// This row with the name it lacks.
    func named(_ title: String, by performer: String, duration: Int) -> GGMusicTrack? {
        guard let externalURL, !self.hasServiceAudioMetadata, !title.isEmpty, title != externalURL else { return nil }
        return GGMusicTrack(url: externalURL, title: title, performer: performer.isEmpty ? self.performer : performer,
                            duration: self.duration > 0 ? self.duration : min(duration, 604_800),
                            artworkURL: self.artworkURL, id: self.id, isrc: self.isrc, recordingURL: self.recordingURL)
    }

    /// This row with the recording that stands for it from now on.
    func withRecording(videoID: String) -> GGMusicTrack? {
        guard let externalURL else { return nil }
        return GGMusicTrack(url: externalURL, title: self.title, performer: self.performer, duration: self.duration,
                            artworkURL: self.artworkURL, id: self.id, isrc: self.isrc,
                            recordingURL: "https://music.youtube.com/watch?v=" + videoID)
    }

    /// Its sound comes from an upload of the song, which may be unknown yet, closed for listeners or gone.
    var hasRecordingToCheck: Bool {
        return self.hasServiceAudioMetadata && self.externalURL.flatMap(GGMusicServiceLink.init)?.isSpotifyEpisode != true
    }

    func recordingMatch(_ candidate: GGMusicTrack) -> GGMusicRecordingMatch? {
        // A linked local copy can inherit the playlist's ISRC. Its inherited
        // metadata is not independent evidence about the downloaded bytes.
        let candidateCode = candidate.catalogURL == nil ? candidate.isrc : nil
        return GGMusicRecordingMatch.score(reference: self, recording: candidate.recording,
                                           duration: Double(candidate.duration), isrc: candidateCode)
    }

    func withChannelAudio(_ source: GGMusicTrack) -> GGMusicTrack? {
        guard let externalURL, source.canDownload, source.message != nil, source.fileData != nil,
              self.recordingMatch(source) != nil else { return nil }
        return GGMusicTrack(catalogTrack: self, url: externalURL, source: source)
    }

    private init(catalogTrack: GGMusicTrack, url: String, source: GGMusicTrack) {
        self.id = catalogTrack.id
        self.title = catalogTrack.title
        self.performer = catalogTrack.performer
        self.duration = source.duration
        self.isrc = catalogTrack.isrc ?? source.isrc
        self.peerId = source.peerId
        self.namespace = source.namespace
        self.messageId = source.messageId
        self.fileData = source.fileData
        self.externalURL = nil
        self.catalogURL = url
        self.artworkURL = catalogTrack.artworkURL
        self.localAudio = nil
        self.recordingURL = catalogTrack.recordingURL
    }

    init(url: String, title: String? = nil, performer: String? = nil, duration: Int = 0, artworkURL: String? = nil,
         id: String = UUID().uuidString, isrc: String? = nil, recordingURL: String? = nil) {
        let link = GGMusicServiceLink(url)
        let original = link?.original.absoluteString ?? url
        self.id = id
        self.title = title.map { String($0.prefix(512)) } ?? original
        self.performer = performer.map { String($0.prefix(512)) } ?? link?.service.rawValue ?? ""
        self.duration = duration
        self.isrc = GGMusicRecordingMatch.normalizeISRC(isrc)
        self.peerId = nil
        self.namespace = nil
        self.messageId = nil
        self.fileData = nil
        self.externalURL = original
        self.catalogURL = nil
        self.artworkURL = artworkURL.flatMap { GGMusicArtwork.allowedURL($0)?.absoluteString }
        self.localAudio = nil
        self.recordingURL = recordingURL
    }

    init(localAudio: LocalAudio, duration: Int, catalogTrack: GGMusicTrack? = nil, isrc: String? = nil) {
        self.id = catalogTrack?.id ?? UUID().uuidString
        self.title = catalogTrack.flatMap { $0.title == $0.externalURL ? nil : $0.title }
            ?? String(URL(fileURLWithPath: localAudio.name).deletingPathExtension().lastPathComponent.prefix(512))
        self.performer = catalogTrack.flatMap { $0.catalogURL != nil || $0.hasServiceAudioMetadata ? $0.performer : nil } ?? ""
        self.duration = duration
        self.isrc = catalogTrack?.isrc ?? GGMusicRecordingMatch.normalizeISRC(isrc)
        self.peerId = nil
        self.namespace = nil
        self.messageId = nil
        self.fileData = nil
        self.externalURL = nil
        self.catalogURL = catalogTrack?.serviceURL
        self.artworkURL = catalogTrack?.artworkURL
        self.localAudio = localAudio
        self.recordingURL = catalogTrack?.recordingURL
    }
}

struct GGMusicPlaylist: Codable, Equatable, GGSettingValue {
    let id: String
    var title: String
    let channelId: Int64?
    var tracks: [GGMusicTrack]
}

enum GGMusicLibrary {
    static let maximumTracks = 10000
    static let maximumMetadataBytes = 32 * 1024 * 1024
    static let playlists = GGAccountSetting<[GGMusicPlaylist]>("music.playlists", default: [], flags: [.noExport], validate: validate)

    static func validate(_ values: [GGMusicPlaylist]) -> Bool {
        guard values.count <= 100, Set(values.map(\.id)).count == values.count else { return false }
        var trackIds = Set<String>()
        var bytes = 0
        for playlist in values {
            guard UUID(uuidString: playlist.id) != nil, playlist.title.count <= 256, playlist.tracks.count <= maximumTracks else { return false }
            for track in playlist.tracks {
                guard UUID(uuidString: track.id) != nil, trackIds.insert(track.id).inserted,
                      track.title.count <= 4096, track.performer.count <= 512,
                      track.duration >= 0, track.duration <= 604800,
                      track.isrc == GGMusicRecordingMatch.normalizeISRC(track.isrc),
                      (track.fileData?.count ?? 0) <= 256 * 1024 else { return false }
                bytes += (track.fileData?.count ?? 0) + track.title.utf8.count + track.performer.utf8.count
                bytes += (track.catalogURL?.utf8.count ?? 0) + (track.isrc?.utf8.count ?? 0)
                guard bytes <= maximumMetadataBytes, trackIds.count <= maximumTracks else { return false }
                if let url = track.catalogURL {
                    guard track.externalURL == nil, GGMusicServiceLink(url) != nil else { return false }
                }
                if let image = track.artworkURL, GGMusicArtwork.allowedURL(image) == nil { return false }
                if let recording = track.recordingURL {
                    guard track.serviceURL != nil, GGMusicSongSearch.videoID(ofURL: recording) != nil else { return false }
                }
                if let audio = track.localAudio {
                    guard track.externalURL == nil, track.fileData == nil, track.peerId == nil, track.namespace == nil,
                          track.messageId == nil, track.artworkURL == nil || track.catalogURL != nil,
                          audio.downloadedFromInternet != true || track.catalogURL != nil, audio.bytes > 0,
                          audio.bytes <= GGMusicTrack.LocalAudio.maximumBytes, !audio.name.isEmpty, audio.name.utf8.count <= 512,
                          !audio.name.contains("/"), audio.resourceId > 0,
                          audio.mimeType.hasPrefix("audio/"), audio.mimeType.utf8.count <= 128 else { return false }
                } else if let url = track.externalURL {
                    guard GGMusicServiceLink(url) != nil, track.fileData == nil, track.message == nil else { return false }
                } else {
                    guard track.fileData != nil, let message = track.message,
                          message.peerId.namespace == Namespaces.Peer.CloudChannel,
                          message.namespace == Namespaces.Message.Cloud else { return false }
                }
            }
        }
        return true
    }

    @discardableResult
    static func save(_ values: [GGMusicPlaylist], context: AccountContext) -> Bool {
        return save(values, for: context.account.id.gg)
    }

    @discardableResult
    static func save(_ values: [GGMusicPlaylist], for account: GGAccountID) -> Bool {
        guard validate(values) else { return false }
        playlists.set(values, for: account)
        return playlists.value(for: account) == values
    }

    static func musicFile(_ message: Message) -> TelegramMediaFile? {
        // Raw flags: the fork's display/copy overrides must not authorise permanent offline copies.
        guard message.id.peerId.namespace == Namespaces.Peer.CloudChannel,
              message.id.namespace == Namespaces.Message.Cloud,
              !message.flags.contains(.CopyProtected), !message.ggRawContainsSecretMedia,
              !peerIsProtected(message.peers[message.id.peerId]),
               message.ggRawMinAutoremoveOrClearTimeout == nil,
               message.peers[message.id.peerId] != nil else { return nil }
        return message.media.compactMap { $0 as? TelegramMediaFile }.first(where: { $0.isMusic && !$0.isVoice && !$0.isInstantVideo })
    }

    static func peerIsProtected(_ peer: Peer?) -> Bool {
        if let channel = peer as? TelegramChannel { return channel.flags.contains(.copyProtectionEnabled) }
        if let group = peer as? TelegramGroup { return group.flags.contains(.copyProtectionEnabled) }
        return false
    }

    static func matchingFile(_ message: Message, track: GGMusicTrack) -> TelegramMediaFile? {
        guard message.id == track.message, let current = musicFile(message), let saved = track.file,
               current.fileId == saved.fileId, current.resource.id == saved.resource.id else { return nil }
        return current
    }

    static func directory(_ context: AccountContext) -> URL {
        return URL(fileURLWithPath: context.account.basePath, isDirectory: true).appendingPathComponent("ghostgram/music/offline", isDirectory: true)
    }

    static func offlineURL(_ track: GGMusicTrack, context: AccountContext) -> URL {
        return directory(context).appendingPathComponent(offlineFileName(track))
    }

    private static let offlineNameLock = NSLock()
    private static var offlineNameCache: [GGMusicTrack: String] = [:]
    private static let offlineNameEncoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }()
    private static let offlineNameHexDigits: [UInt8] = Array("0123456789abcdef".utf8)

    static func offlineFileName(_ track: GGMusicTrack) -> String {
        self.offlineNameLock.lock()
        if let cached = self.offlineNameCache[track] {
            self.offlineNameLock.unlock()
            return cached
        }
        // The encoder is reused and only touched under the lock.
        let data = (try? self.offlineNameEncoder.encode(track)) ?? Data()
        self.offlineNameLock.unlock()

        // Bind the file to the entire accepted snapshot, not just its UUID. Replacing a
        // track under the same UUID must neither play the old bytes nor delete the new copy.
        // All fields are bounded by validate(); the suffix contains no user/provider path.
        let hexChars = self.offlineNameHexDigits
        let hash = SHA256.hash(data: data)
        var hex = [UInt8]()
        hex.reserveCapacity(64)
        for byte in hash {
            hex.append(hexChars[Int(byte >> 4)])
            hex.append(hexChars[Int(byte & 0x0f)])
        }
        let result = track.id + "." + String(decoding: hex, as: UTF8.self) + ".audio"

        self.offlineNameLock.lock()
        // Room for the largest library: a smaller cache would be emptied by every pass over it.
        if self.offlineNameCache.count >= 12000 {
            self.offlineNameCache.removeAll(keepingCapacity: true)
        }
        self.offlineNameCache[track] = result
        self.offlineNameLock.unlock()
        return result
    }

    static func isOffline(_ track: GGMusicTrack, context: AccountContext) -> Bool {
        return isOffline(track, directoryPath: context.account.basePath + "/ghostgram/music/offline")
    }

    static func isOffline(_ track: GGMusicTrack, directory: URL) -> Bool {
        return isOffline(track, directoryPath: directory.path)
    }

    /// Lists ask this about every song they show. One `lstat` (which does not follow a symbolic link)
    /// answers it ten times faster than a file URL's resource values.
    private static func isOffline(_ track: GGMusicTrack, directoryPath: String) -> Bool {
        guard track.externalURL == nil, UUID(uuidString: track.id) != nil else { return false }
        var info = stat()
        guard lstat(directoryPath + "/" + offlineFileName(track), &info) == 0,
              (info.st_mode & S_IFMT) == S_IFREG, info.st_size > 0 else { return false }
        if let expected = track.offlineBytes, expected > 0 { return Int64(info.st_size) == expected }
        return true
    }

    /// Search returns locally-rendered messages, not stored history. Resolve an online item through
    /// the engine instead of assuming transaction.getMessage() can find an imported old post.
    static func playbackReference(_ track: GGMusicTrack, context: AccountContext, localDirectory: URL? = nil, requireOffline: Bool = false) -> Signal<FileMediaReference?, NoError> {
        if let audio = track.localAudio {
            let directory = localDirectory ?? Self.directory(context)
            guard isOffline(track, directory: directory) else { return .single(nil) }
            let size = Int64(audio.bytes)
            let resource = LocalFileReferenceMediaResource(localFilePath: directory.appendingPathComponent(offlineFileName(track)).path,
                randomId: audio.resourceId, isUniquelyReferencedTemporaryFile: false, size: size)
            let file = TelegramMediaFile(fileId: MediaId(namespace: Namespaces.Media.LocalFile, id: audio.resourceId),
                partialReference: nil, resource: resource, previewRepresentations: [], videoThumbnails: [], immediateThumbnailData: nil,
                mimeType: audio.mimeType, size: size, attributes: [.FileName(fileName: audio.name),
                    .Audio(isVoice: false, duration: track.duration, title: track.title,
                           performer: track.performer.isEmpty ? nil : track.performer, waveform: nil)], alternativeRepresentations: [])
            return .single(.standalone(media: file))
        }
        guard let id = track.message else { return .single(nil) }
        if isOffline(track, context: context) {
            return context.account.postbox.transaction { transaction -> FileMediaReference? in
                guard let peer = transaction.getPeer(id.peerId), !peerIsProtected(peer), let file = track.file else { return nil }
                if let message = transaction.getMessage(id), matchingFile(message, track: track) == nil { return nil }
                let resource = LocalFileReferenceMediaResource(localFilePath: offlineURL(track, context: context).path, randomId: file.fileId.id)
                return .standalone(media: file.withUpdatedResource(resource))
            }
        }
        if requireOffline { return .single(nil) }
        // Telegram is asked for the current message first. On a poor connection the stored one is played after a moment
        // instead of keeping a song that is already on the phone waiting. The question itself goes on meanwhile.
        let online = onlineReference(track, context: context)
        let stored = storedReference(track, id: id, context: context)
        |> filter { $0 != nil }
        |> delay(4.0, queue: .mainQueue())
        return Signal<FileMediaReference?, NoError> { subscriber in
            let disposables = DisposableSet()
            disposables.add(online.start(next: { subscriber.putNext($0) }, completed: { subscriber.putCompletion() }))
            disposables.add(stored.start(next: { subscriber.putNext($0) }))
            return disposables
        }
        |> take(1)
    }

    private static func storedReference(_ track: GGMusicTrack, id: MessageId, context: AccountContext) -> Signal<FileMediaReference?, NoError> {
        return context.account.postbox.transaction { transaction -> FileMediaReference? in
            guard let peer = transaction.getPeer(id.peerId), !peerIsProtected(peer), let message = transaction.getMessage(id),
                  let file = matchingFile(message, track: track) else { return nil }
            return .message(message: MessageReference(message), media: file)
        }
    }

    static func onlineReference(_ track: GGMusicTrack, context: AccountContext) -> Signal<FileMediaReference?, NoError> {
        guard let id = track.message else { return .single(nil) }
        return context.engine.messages.downloadMessage(messageId: id, forceRemote: true)
        |> map { message -> FileMediaReference? in
            guard let message = message?._asMessage(), let file = matchingFile(message, track: track) else { return nil }
            return .message(message: MessageReference(message), media: file)
        }
        |> then(.single(nil))
        |> take(1)
        |> timeout(60.0, queue: .mainQueue(), alternate: .single(nil))
    }

    static func artworkReference(_ track: GGMusicTrack, context: AccountContext) -> Signal<FileMediaReference?, NoError> {
        if track.localAudio != nil { return playbackReference(track, context: context) }
        guard let id = track.message else { return .single(nil) }
        if self.isOffline(track, context: context) { return self.playbackReference(track, context: context) }
        return self.storedReference(track, id: id, context: context)
    }
}

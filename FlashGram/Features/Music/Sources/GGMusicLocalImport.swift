import AVFoundation
import Foundation
import UniformTypeIdentifiers

enum GGMusicLocalImport {
    enum Failure: Error {
        case invalidAudio
        case copyFailed
        case noCatalogMatch
    }

    /// `verifiesRecording` is false for a best-effort download: an upload of the
    /// requested song that is a few seconds longer, or whose tags name the
    /// uploading channel instead of the artist, still plays. The file must be
    /// playable audio either way.
    static func prepare(_ url: URL, directory: URL, lease: GGMusicFileLease, catalogTrack: GGMusicTrack? = nil,
                        expectedDuration: Int? = nil, internetFilename: String? = nil,
                        expectedISRC: String? = nil, verifiesRecording: Bool = true, verifiesRecordingTags: Bool = true,
                        matchCatalog: ((GGMusicTrack.Recording?, Double, String?) -> GGMusicTrack?)? = nil) async throws -> GGMusicTrack {
        guard url.isFileURL, lease.isActive else { throw Failure.invalidAudio }
        let accessed = url.startAccessingSecurityScopedResource()
        defer { if accessed { url.stopAccessingSecurityScopedResource() } }
        let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        let detectedType = UTType(filenameExtension: url.pathExtension) ?? (try? url.resourceValues(forKeys: [.contentTypeKey]).contentType)
        guard values.isRegularFile == true, values.isSymbolicLink != true,
              let size = values.fileSize, size > 0, size <= GGMusicTrack.LocalAudio.maximumBytes,
              url.lastPathComponent.utf8.count <= 512 else { throw Failure.invalidAudio }
        let asset = AVURLAsset(url: url, options: [
            AVURLAssetReferenceRestrictionsKey: NSNumber(value: AVAssetReferenceRestrictions.forbidAll.rawValue),
        ])
        let duration = try await asset.load(.duration).seconds
        let audioTracks = try await asset.loadTracks(withMediaType: .audio)
        let videoTracks = try await asset.loadTracks(withMediaType: .video)
        let (playable, protected) = try await asset.load(.isPlayable, .hasProtectedContent)
        guard playable, !protected, !audioTracks.isEmpty,
              videoTracks.isEmpty, duration.isFinite, duration > 0, duration <= 604_800 else { throw Failure.invalidAudio }
        if verifiesRecording, let expectedDuration,
           abs(duration - Double(expectedDuration)) > GGMusicRecordingMatch.durationTolerance(Double(expectedDuration)) {
            throw Failure.invalidAudio
        }
        let tags = (try? await asset.load(.metadata)) ?? []
        let identifier = AVMetadataItem.metadataItems(from: tags, filteredByIdentifier: .id3MetadataInternationalStandardRecordingCode).first
        let isrc = GGMusicRecordingMatch.normalizeISRC(try? await identifier?.load(.stringValue))
        if verifiesRecording, let advertised = expectedISRC ?? catalogTrack?.isrc, let isrc, advertised != isrc {
            throw Failure.noCatalogMatch
        }
        let verifyDownloadedTags = verifiesRecording && verifiesRecordingTags && internetFilename != nil && expectedDuration != nil
        let target: GGMusicTrack?
        if matchCatalog != nil || verifyDownloadedTags {
            let metadata = try await asset.load(.commonMetadata)
            let title = AVMetadataItem.metadataItems(from: metadata, filteredByIdentifier: .commonIdentifierTitle).first
            let artist = AVMetadataItem.metadataItems(from: metadata, filteredByIdentifier: .commonIdentifierArtist).first
            let recording = GGMusicTrack.Recording(title: try await title?.load(.stringValue) ?? "",
                                                   performer: try await artist?.load(.stringValue) ?? "")
            if let matchCatalog {
                guard let matching = matchCatalog(recording, duration, isrc) else { throw Failure.noCatalogMatch }
                target = matching
            } else {
                let advertisesRecording = (catalogTrack?.duration ?? 0) > 0 || catalogTrack?.isrc != nil
                if let catalogTrack, advertisesRecording, let recording,
                   GGMusicRecordingMatch.score(reference: catalogTrack, recording: recording,
                                               duration: duration, isrc: isrc) == nil {
                    throw Failure.noCatalogMatch
                }
                target = catalogTrack
            }
        } else {
            target = catalogTrack
        }
        let mime = detectedType?.preferredMIMEType.flatMap { $0.hasPrefix("audio/") ? $0 : nil } ?? "audio/x-unknown"
        let name = internetFilename.flatMap { $0.isEmpty || $0.utf8.count > 512 || $0.contains("/") ? nil : $0 }
            ?? url.lastPathComponent
        let audio = GGMusicTrack.LocalAudio(bytes: size, name: name, mimeType: mime,
                                            resourceId: Int64.random(in: 1 ... Int64.max),
                                            downloadedFromInternet: internetFilename == nil ? nil : true)
        let track = GGMusicTrack(localAudio: audio, duration: max(1, Int(duration.rounded())), catalogTrack: target,
                                 isrc: isrc ?? expectedISRC)
        guard GGMusicDownloads.copy(path: url.path, track: track, directory: directory, lease: lease) else { throw Failure.copyFailed }
        return track
    }

    /// The sound of a video as a file of its own. Nil for a file that is nothing but sound.
    static func sound(of url: URL) async throws -> URL? {
        let asset = AVURLAsset(url: url, options: [AVURLAssetReferenceRestrictionsKey: NSNumber(value: AVAssetReferenceRestrictions.forbidAll.rawValue)])
        guard try await !asset.loadTracks(withMediaType: .video).isEmpty, try await !asset.loadTracks(withMediaType: .audio).isEmpty else { return nil }
        return try await GGMusicPlainSound.make(of: url)
    }

    static func matchedCatalogTrack(_ candidates: [GGMusicTrack], duration: Double, isrc: String? = nil) -> GGMusicTrack? {
        let matches = candidates.compactMap { candidate -> (value: GGMusicTrack, key: String, score: GGMusicRecordingMatch)? in
            guard candidate.canFindFullAudio,
                  let score = GGMusicRecordingMatch.score(reference: candidate, recording: candidate.recording,
                                                          duration: duration, isrc: isrc) else { return nil }
            return (candidate, candidate.sourceKey, score)
        }
        return GGMusicRecordingMatch.best(matches)
    }
}

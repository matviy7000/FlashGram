import AVFoundation
import Foundation
import UniformTypeIdentifiers

enum GGMusicLocalImport {
    enum Failure: Error {
        case invalidAudio
        case copyFailed
        case noCatalogMatch
    }

    static func prepare(_ url: URL, directory: URL, lease: GGMusicFileLease, catalogTrack: GGMusicTrack? = nil,
                        expectedDuration: Int? = nil, internetFilename: String? = nil,
                        matchCatalog: ((GGMusicTrack.Recording, Double) -> GGMusicTrack?)? = nil) async throws -> GGMusicTrack {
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
        if let expectedDuration, abs(duration - Double(expectedDuration)) > min(8.0, Double(expectedDuration) * 0.1) {
            throw Failure.invalidAudio
        }
        let target: GGMusicTrack?
        if let matchCatalog {
            let metadata = try await asset.load(.commonMetadata)
            let title = AVMetadataItem.metadataItems(from: metadata, filteredByIdentifier: .commonIdentifierTitle).first
            let artist = AVMetadataItem.metadataItems(from: metadata, filteredByIdentifier: .commonIdentifierArtist).first
            guard let title = try await title?.load(.stringValue), let artist = try await artist?.load(.stringValue),
                  let recording = GGMusicTrack.Recording(title: title, performer: artist),
                  let matching = matchCatalog(recording, duration) else { throw Failure.noCatalogMatch }
            target = matching
        } else {
            target = catalogTrack
        }
        let mime = detectedType?.preferredMIMEType.flatMap { $0.hasPrefix("audio/") ? $0 : nil } ?? "audio/x-unknown"
        let name = internetFilename.flatMap { $0.isEmpty || $0.utf8.count > 512 || $0.contains("/") ? nil : $0 }
            ?? url.lastPathComponent
        let audio = GGMusicTrack.LocalAudio(bytes: size, name: name, mimeType: mime,
                                            resourceId: Int64.random(in: 1 ... Int64.max),
                                            downloadedFromInternet: internetFilename == nil ? nil : true)
        let track = GGMusicTrack(localAudio: audio, duration: max(1, Int(duration.rounded())), catalogTrack: target)
        guard GGMusicDownloads.copy(path: url.path, track: track, directory: directory, lease: lease) else { throw Failure.copyFailed }
        return track
    }

    static func matchedCatalogTrack(_ candidates: [GGMusicTrack], duration: Double) -> GGMusicTrack? {
        let matches = candidates.compactMap { candidate -> (track: GGMusicTrack, distance: Double)? in
            guard candidate.canFindFullAudio else { return nil }
            let length = Double(candidate.duration)
            let distance = abs(length - duration)
            return distance <= min(8.0, length * 0.1) ? (candidate, distance) : nil
        }
        guard let best = matches.min(by: { $0.distance < $1.distance }) else { return nil }
        // Catalog durations are integer seconds. A sub-second difference is not
        // enough to distinguish two versions with the same title and artist.
        let tied = matches.contains { $0.track.sourceKey != best.track.sourceKey && $0.distance - best.distance < 1 }
        return tied ? nil : best.track
    }
}

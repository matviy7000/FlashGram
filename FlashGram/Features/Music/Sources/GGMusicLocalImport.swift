import AVFoundation
import Foundation
import UniformTypeIdentifiers

enum GGMusicLocalImport {
    enum Failure: Error {
        case invalidAudio
        case copyFailed
    }

    static func prepare(_ url: URL, directory: URL, lease: GGMusicFileLease, catalogTrack: GGMusicTrack? = nil,
                        expectedDuration: Int? = nil, internetFilename: String? = nil) async throws -> GGMusicTrack {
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
        let mime = detectedType?.preferredMIMEType.flatMap { $0.hasPrefix("audio/") ? $0 : nil } ?? "audio/x-unknown"
        let name = internetFilename.flatMap { $0.isEmpty || $0.utf8.count > 512 || $0.contains("/") ? nil : $0 }
            ?? url.lastPathComponent
        let audio = GGMusicTrack.LocalAudio(bytes: size, name: name, mimeType: mime,
                                            resourceId: Int64.random(in: 1 ... Int64.max),
                                            downloadedFromInternet: internetFilename == nil ? nil : true)
        let track = GGMusicTrack(localAudio: audio, duration: max(1, Int(duration.rounded())), catalogTrack: catalogTrack)
        guard GGMusicDownloads.copy(path: url.path, track: track, directory: directory, lease: lease) else { throw Failure.copyFailed }
        return track
    }
}

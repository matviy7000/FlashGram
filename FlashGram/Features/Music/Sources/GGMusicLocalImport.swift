import AVFoundation
import Foundation
import UniformTypeIdentifiers

enum GGMusicLocalImport {
    enum Failure: Error {
        case invalidAudio
        case copyFailed
    }

    static func prepare(_ url: URL, directory: URL, lease: GGMusicFileLease, catalogTrack: GGMusicTrack? = nil) async throws -> GGMusicTrack {
        guard url.isFileURL, lease.isActive else { throw Failure.invalidAudio }
        let accessed = url.startAccessingSecurityScopedResource()
        defer { if accessed { url.stopAccessingSecurityScopedResource() } }
        let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        let detectedType = UTType(filenameExtension: url.pathExtension) ?? (try? url.resourceValues(forKeys: [.contentTypeKey]).contentType)
        guard values.isRegularFile == true, values.isSymbolicLink != true,
              let size = values.fileSize, size > 0, size <= GGMusicTrack.LocalAudio.maximumBytes,
              url.lastPathComponent.utf8.count <= 512 else { throw Failure.invalidAudio }
        let asset = AVURLAsset(url: url)
        let duration = try await asset.load(.duration).seconds
        let audioTracks = try await asset.loadTracks(withMediaType: .audio)
        let videoTracks = try await asset.loadTracks(withMediaType: .video)
        let (playable, protected) = try await asset.load(.isPlayable, .hasProtectedContent)
        guard playable, !protected, !audioTracks.isEmpty,
              videoTracks.isEmpty, duration.isFinite, duration > 0, duration <= 604_800 else { throw Failure.invalidAudio }
        let mime = detectedType?.preferredMIMEType.flatMap { $0.hasPrefix("audio/") ? $0 : nil } ?? "audio/x-unknown"
        let audio = GGMusicTrack.LocalAudio(bytes: size, name: url.lastPathComponent, mimeType: mime,
                                            resourceId: Int64.random(in: 1 ... Int64.max))
        let track = GGMusicTrack(localAudio: audio, duration: max(1, Int(duration.rounded())), catalogTrack: catalogTrack)
        guard GGMusicDownloads.copy(path: url.path, track: track, directory: directory, lease: lease) else { throw Failure.copyFailed }
        return track
    }
}

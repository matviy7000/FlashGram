import Foundation
import Darwin

/// A cover belongs to the same account and track snapshot as its offline audio.
/// Writes and removals are serialized by GGMusicDownloads' file queue.
enum GGMusicOfflineArtwork {
    static let maximumBytes = 2 * 1024 * 1024

    static func url(forAudio audio: URL) -> URL {
        return audio.appendingPathExtension("cover.jpg")
    }

    static func read(forAudio audio: URL) -> Data? {
        guard self.isRegularAudio(audio) else { return nil }
        let cover = self.url(forAudio: audio)
        guard let size = self.coverSize(cover),
              let data = try? Data(contentsOf: cover), data.count == size else { return nil }
        return data
    }

    static func hasCover(forAudio audio: URL) -> Bool {
        return self.coverSize(self.url(forAudio: audio)) != nil
    }

    private static func coverSize(_ cover: URL) -> Int? {
        guard let size = self.regularFileSize(cover), size <= self.maximumBytes else { return nil }
        return Int(size)
    }

    static func write(_ data: Data, forAudio audio: URL, lease: GGMusicFileLease? = nil) -> Bool {
        guard !data.isEmpty, data.count <= self.maximumBytes else { return false }
        let lease = lease ?? GGMusicFileLease()
        do {
            guard self.isRegularAudio(audio) else { return false }
            var cover = self.url(forAudio: audio)
            return try lease.commit {
                try data.write(to: cover, options: .atomic)
                var values = URLResourceValues()
                values.isExcludedFromBackup = true
                try? cover.setResourceValues(values)
            }
        } catch {
            return false
        }
    }

    static func remove(forAudio audio: URL) {
        try? FileManager.default.removeItem(at: self.url(forAudio: audio))
    }

    private static func isRegularAudio(_ audio: URL) -> Bool {
        return self.regularFileSize(audio) != nil
    }

    private static func regularFileSize(_ url: URL) -> Int64? {
        // URL resource values may remain cached after a file has been removed.
        var status = stat()
        guard lstat(url.path, &status) == 0, status.st_mode & S_IFMT == S_IFREG, status.st_size > 0 else { return nil }
        return status.st_size
    }
}

import Foundation

/// Reads a complete set of package assets, never a partial set or files reached through links.
public enum GGPackageAssetFiles {
    public enum ReadError: Error, Equatable {
        case unreadable
        case tooLarge
    }

    public static func read(_ names: [String], from directory: URL, maximumCount: Int, maximumFileBytes: Int, maximumTotalBytes: Int) -> [String: Data]? {
        guard GGPackageAssetNames.areValid(names, maximumCount: maximumCount),
            maximumFileBytes > 0, maximumFileBytes < Int.max,
            maximumTotalBytes >= 0, maximumTotalBytes < Int.max else {
            return nil
        }
        if names.isEmpty {
            return [:]
        }
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: directory.path),
            attributes[.type] as? FileAttributeType == .typeDirectory else {
            return nil
        }
        let root = directory.resolvingSymlinksInPath().standardizedFileURL
        var result: [String: Data] = [:]
        var total = 0
        for name in names {
            let url = directory.appendingPathComponent(name)
            let limit = min(maximumFileBytes, maximumTotalBytes - total)
            guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
                attributes[.type] as? FileAttributeType == .typeRegular,
                let size = attributes[.size] as? NSNumber, size.int64Value > 0,
                size.int64Value <= Int64(limit),
                url.resolvingSymlinksInPath().standardizedFileURL.deletingLastPathComponent().path == root.path,
                let data = try? GGPackageAssetFiles.readFile(url, maximumBytes: limit).get(), !data.isEmpty else {
                return nil
            }
            total += data.count
            result[name] = data
        }
        return result
    }

    /// Reads a regular local file in bounded chunks, checking both its declared and actual size.
    /// Empty files are returned too; package/asset callers decide whether they are valid content.
    public static func readFile(_ url: URL, maximumBytes: Int) -> Result<Data, ReadError> {
        guard maximumBytes > 0, maximumBytes < Int.max, url.isFileURL,
            let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
            attributes[.type] as? FileAttributeType == .typeRegular,
            let size = attributes[.size] as? NSNumber, size.int64Value >= 0 else {
            return .failure(.unreadable)
        }
        guard size.int64Value <= Int64(maximumBytes) else {
            return .failure(.tooLarge)
        }
        guard let file = try? FileHandle(forReadingFrom: url) else {
            return .failure(.unreadable)
        }
        defer { try? file.close() }
        var data = Data()
        do {
            // Keep the actual read bounded too, even if a file grows after its size was checked.
            while let chunk = try file.read(upToCount: min(64 * 1024, maximumBytes - data.count + 1)), !chunk.isEmpty {
                guard chunk.count <= maximumBytes - data.count else {
                    return .failure(.tooLarge)
                }
                data.append(chunk)
            }
        } catch {
            return .failure(.unreadable)
        }
        return .success(data)
    }
}

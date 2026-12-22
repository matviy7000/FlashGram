import Foundation
import GGFormula1Core

struct F1ProfileMedia: Sendable {
    let image: Data?
    let credit: String?
    let photoSource: URL?
    let biography: String?
    let article: URL
}

/// Licensed photos included in the IPA so primary driver and constructor images
/// are available before the first network request. The manifest holds each file's credit and license.
enum F1PhotoCatalog {
    private struct Record: Decodable {
        let file: String
        let credit: String
        let source: URL
        let license: String
    }
    private static let records: [String: Record] = {
        guard let url = resource("F1PhotoManifest.json"), let data = try? Data(contentsOf: url) else { return [:] }
        return (try? JSONDecoder().decode([String: Record].self, from: data)) ?? [:]
    }()

    private static func resource(_ name: String) -> URL? {
        Bundle.main.url(forResource: name, withExtension: nil) ?? Bundle.main.url(forResource: name, withExtension: nil, subdirectory: "F1Artwork")
    }

    static func bundled(article: String?) -> F1ProfileMedia? {
        guard let article, let url = URL(string: article), url.host?.lowercased() == "en.wikipedia.org", url.path.hasPrefix("/wiki/") else { return nil }
        let title = String(url.path.dropFirst(6)).removingPercentEncoding?.replacingOccurrences(of: "_", with: " ") ?? ""
        let key = ["Andrea Kimi Antonelli": "Kimi Antonelli", "Alexander Albon": "Alex Albon" ][title] ?? title
        guard let record = records[key], let photo = resource(record.file), let bytes = try? Data(contentsOf: photo) else { return nil }
        return F1ProfileMedia(image: bytes, credit: record.credit, photoSource: record.source, biography: nil, article: url)
    }

    static func carArticle(teamID: String?, year: Int) -> String? {
        guard let teamID else { return nil }
        let cars2026 = ["red_bull": "Red Bull Racing RB22", "ferrari": "Ferrari SF-26", "mclaren": "McLaren MCL40",
                        "mercedes": "Mercedes W17", "aston_martin": "Aston Martin AMR26", "williams": "Williams FW48",
                        "alpine": "Alpine A526", "haas": "Haas VF-26", "rb": "Racing Bulls VCARB 03", "racing_bulls": "Racing Bulls VCARB 03",
                        "audi": "Audi R26", "cadillac": "Cadillac MAC-26"]
        let cars2025 = ["red_bull": "Red Bull Racing RB21", "ferrari": "Ferrari SF-25", "mclaren": "McLaren MCL39",
                        "mercedes": "Mercedes W16", "aston_martin": "Aston Martin AMR25", "williams": "Williams FW47",
                        "alpine": "Alpine A525", "haas": "Haas VF-25", "rb": "Racing Bulls VCARB 02", "racing_bulls": "Racing Bulls VCARB 02", "sauber": "Sauber C45"]
        guard let title = (year == 2026 ? cars2026 : year == 2025 ? cars2025 : [:])[teamID.lowercased()] else { return nil }
        var components = URLComponents()
        components.scheme = "https"; components.host = "en.wikipedia.org"
        components.path = "/wiki/" + title.replacingOccurrences(of: " ", with: "_")
        return components.url?.absoluteString
    }
}

extension F1Repository {
    /// The article identity comes from Jolpica. Only freely licensed Wikimedia
    /// thumbnails are used, with the original file page and photographer credit.
    func profileMedia(article raw: String?, thumbnailPixels: Int = 640, includeBiography: Bool = true) async -> F1ProfileMedia? {
        let bundled = F1PhotoCatalog.bundled(article: raw)
        if !includeBiography, let bundled { return bundled }
        guard let raw, let original = URL(string: raw), original.host?.lowercased() == "en.wikipedia.org",
              original.path.hasPrefix("/wiki/"), original.user == nil, original.password == nil else { return nil }
        let title = String(original.path.dropFirst(6)).replacingOccurrences(of: "_", with: " ")
        guard !title.isEmpty, title.count <= 200 else { return nil }
        let http = self.http
        func endpoint(host: String, query: [String: String]) -> URL? {
            var components = URLComponents()
            components.scheme = "https"; components.host = host; components.path = "/w/api.php"
            components.queryItems = query.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) }
            return components.url
        }
        guard let url = endpoint(host: "en.wikipedia.org", query: [
            "action": "query", "format": "json", "formatversion": "2", "redirects": "1",
            "prop": "pageimages|extracts", "pilicense": "free", "piprop": "thumbnail|name",
            "pithumbsize": String(min(640, max(120, thumbnailPixels))), "exintro": "1", "explaintext": "1", "exsentences": "4", "titles": title
        ]), let payload = try? await http.get(url, ttl: 7 * 86_400, maxBytes: 128 * 1024),
              let json = try? JSONDecoder().decode(F1JSON.self, from: payload.data),
              let page = json["query"]["pages"].list.first else { return bundled }
        var articleComponents = URLComponents(url: original, resolvingAgainstBaseURL: false)
        articleComponents?.scheme = "https"; articleComponents?.query = nil; articleComponents?.fragment = nil
        guard let article = articleComponents?.url else { return nil }
        let bio = page["extract"].text.map { String($0.prefix(1800)) }
        if let bundled {
            return F1ProfileMedia(image: bundled.image, credit: bundled.credit, photoSource: bundled.photoSource, biography: bio, article: article)
        }
        let fallback = F1ProfileMedia(image: nil, credit: nil, photoSource: nil, biography: bio, article: article)
        guard let file = page["pageimage"].text, file.count <= 350,
              let source = page["thumbnail"]["source"].text, let imageURL = F1HTTP.validURL(source),
              ["upload.wikimedia.org", "thumb.wikimedia.org"].contains(imageURL.host?.lowercased() ?? ""),
              let metadataURL = endpoint(host: "commons.wikimedia.org", query: [
                "action": "query", "format": "json", "formatversion": "2", "prop": "imageinfo",
                "iiprop": "extmetadata|url", "titles": "File:" + file, "redirects": "1"
              ]), let metadata = try? await http.get(metadataURL, ttl: 7 * 86_400, maxBytes: 256 * 1024),
              let contents = try? JSONDecoder().decode(F1JSON.self, from: metadata.data),
              let info = contents["query"]["pages"].list.first?["imageinfo"].list.first else { return fallback }
        let details = info["extmetadata"]
        guard let license = details["LicenseShortName"]["value"].text,
              license.hasPrefix("CC BY") || license == "CC0" || license == "Public domain",
              let photoPage = info["descriptionurl"].text.flatMap({ URL(string: $0) }),
              photoPage.scheme == "https", photoPage.host == "commons.wikimedia.org",
              let image = try? await http.get(imageURL, ttl: 7 * 86_400, maxBytes: 2 * 1024 * 1024) else { return fallback }
        let rawArtist = details["Artist"]["value"].text ?? "Wikimedia Commons"
        let artist = rawArtist.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
            .replacingOccurrences(of: "&amp;", with: "&").trimmingCharacters(in: .whitespacesAndNewlines)
        let credit = String(artist.prefix(140)) + " · " + license
        return F1ProfileMedia(image: image.data, credit: credit, photoSource: photoPage, biography: bio, article: article)
    }
}

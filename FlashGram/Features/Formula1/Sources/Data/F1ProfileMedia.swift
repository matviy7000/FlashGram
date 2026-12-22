import Foundation
import GGFormula1Core

struct F1ProfileMedia: Sendable {
    let image: Data?
    let credit: String?
    let photoSource: URL?
    let biography: String?
    let article: URL
}

extension F1Repository {
    /// The article identity comes from Jolpica. Only freely licensed Wikimedia
    /// thumbnails are used, with the original file page and photographer credit.
    func profileMedia(article raw: String?, thumbnailPixels: Int = 640) async -> F1ProfileMedia? {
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
              let page = json["query"]["pages"].list.first else { return nil }
        var articleComponents = URLComponents(url: original, resolvingAgainstBaseURL: false)
        articleComponents?.scheme = "https"; articleComponents?.query = nil; articleComponents?.fragment = nil
        guard let article = articleComponents?.url else { return nil }
        let bio = page["extract"].text.map { String($0.prefix(1800)) }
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

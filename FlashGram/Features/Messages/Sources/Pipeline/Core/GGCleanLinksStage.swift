import Foundation

/// Cuts tracking parameters from the query string of every link in the text. Only parameters of
/// the block list below go; a URL whose query becomes empty loses the «?» as well. Anything after
/// «#» (a fragment) is kept byte for byte, and a URL without a «?» is never touched.
public enum GGCleanLinksStage {
    /// Names compared lowercased. Telegram clients, YouTube/Instagram/TikTok/Facebook share links
    /// and the usual ad click ids.
    static let trackingNames: Set<String> = [
        "utm_source", "utm_medium", "utm_campaign", "utm_term", "utm_content", "utm_id",
        "utm_name", "utm_cid", "utm_reader", "utm_referrer", "utm_social", "utm_social-type",
        "utm_brand", "utm_creative_format", "utm_marketing_tactic",
        "igshid", "igsh", "si",
        "fbclid", "gclid", "dclid", "gclsrc", "msclkid", "yclid", "twclid", "ttclid",
        "gbraid", "wbraid", "s_kwcid", "ef_id",
        "mc_cid", "mc_eid", "mkt_tok", "_openstat", "oly_enc_id", "oly_anon_id",
        "__twitter_impression", "ref_src", "ref_url",
        "sc_channel", "sc_campaign", "sc_medium", "sc_content", "sc_geo", "sc_country",
        "at_medium", "at_campaign", "at_custom1", "at_custom2", "at_custom3", "at_custom4",
        "epik", "spm", "scm", "share_source", "share_medium", "share_plat", "share_from"
    ]

    private static let links = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)

    static func edits(_ input: GGPipelineText) -> [GGTextEdit] {
        let text = input.text as NSString
        let fullRange = NSRange(location: 0, length: text.length)
        let protected = GGProtectedRanges.merged(input.entities.filter(\.protectsFromLinkCleaning).map(\.range))
        return self.links?.matches(in: input.text, range: fullRange).compactMap { match in
            let range = match.range.location ..< match.range.location + match.range.length
            guard let scheme = match.url?.scheme, scheme == "http" || scheme == "https",
                  !GGProtectedRanges.intersects(range, protected),
                  let value = self.cleaned(text.substring(with: match.range)) else { return nil }
            return GGTextEdit(range: range, replacement: value)
        } ?? []
    }

    /// The link without its tracking parameters, or nil when nothing would change.
    static func cleaned(_ url: String) -> String? {
        guard let queryIndex = url.firstIndex(of: "?"),
              url.firstIndex(of: "#").map({ queryIndex < $0 }) ?? true else {
            return nil
        }
        var query = url[url.index(after: queryIndex)...]
        var fragment = ""
        if let hashIndex = query.firstIndex(of: "#") {
            fragment = String(query[hashIndex...])
            query = query[..<hashIndex]
        }
        let params = query.split(separator: "&", omittingEmptySubsequences: false)
        let names = params.map { $0.prefix(while: { $0 != "=" }).lowercased() }
        guard !names.contains(where: { $0 == "signature" || $0 == "sig" || $0.hasPrefix("x-amz-") }) else { return nil }
        guard !params.isEmpty else {
            return nil
        }
        var kept: [Substring] = []
        var removed = false
        for param in params {
            let name = param.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? ""
            if !name.isEmpty && GGCleanLinksStage.trackingNames.contains(name.lowercased()) {
                removed = true
            } else {
                kept.append(param)
            }
        }
        guard removed else {
            return nil
        }
        let base = String(url[..<queryIndex])
        let newQuery = kept.filter { !$0.isEmpty }.joined(separator: "&")
        return base + (newQuery.isEmpty ? "" : "?" + newQuery) + fragment
    }
}

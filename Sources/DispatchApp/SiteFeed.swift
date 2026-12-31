import Foundation

// MARK: - Reading a site's feed itself
// For a site you follow whose posts WordPress.com can't give: a self-hosted or Jetpack site whose
// connection is broken ("API calls to this blog have been disabled"), or a feed it hasn't read yet.
// Dispatch then reads the site's RSS or Atom feed straight from the site, like any feed reader.
// These posts are read-only: no likes, comments, saves or read state on WordPress.com.

enum SiteFeed {
    /// Where to read and what to call it. `feedID` is WordPress.com's feed ID (0 if it has none yet): the
    /// posts are RSS posts of that feed, so Show Only and the site link open the feed, as for any RSS site.
    struct Source: Equatable { var address: String; var feedID: Int; var name: String?; var icon: String? }

    /// Its newest posts, from a feed address or the site's own address (its feed is found from its page,
    /// or at /feed/). Empty when there's no feed there.
    static func posts(_ source: Source, number: Int) async -> [ReaderPost] {
        let (siteID, siteName, icon) = (source.feedID, source.name, source.icon)
        // WordPress.com keeps many addresses as http://, which macOS won't load in an app (App Transport Security).
        var address = SubscriptionStore.normalize(source.address)
        if address.lowercased().hasPrefix("http://") { address = "https://" + address.dropFirst(7) }
        guard let url = URL(string: address), url.host != nil else { return [] }
        guard let (data, isHTML, final) = await get(url) else { return [] }
        // A feed is the answer even when it's empty: an empty category feed isn't the site's main feed.
        if !isHTML, let items = parse(data, siteID: siteID, siteName: siteName, icon: icon, base: final) {
            return Array(items.prefix(number))
        }
        guard isHTML else { return [] }
        // A web page: its feed link, else WordPress's usual /feed/.
        var next: [URL] = []
        if let link = feedLink(in: data, base: final) { next.append(link) }
        if let guess = URL(string: "/feed/", relativeTo: final)?.absoluteURL, !next.contains(guess), guess != final { next.append(guess) }
        for u in next {
            if let (d, html, at) = await get(u), !html, let items = parse(d, siteID: siteID, siteName: siteName, icon: icon, base: at) {
                return Array(items.prefix(number))
            }
        }
        return []
    }

    /// The body, whether it's a web page, and where it ended up after redirects (relative links resolve there).
    private static func get(_ url: URL) async -> (Data, isHTML: Bool, url: URL)? {
        var req = URLRequest(url: url, timeoutInterval: 15)
        req.setValue("application/rss+xml, application/atom+xml, application/xml;q=0.9, text/html;q=0.8", forHTTPHeaderField: "Accept")
        guard let (data, response) = try? await URLSession.shared.data(for: req),
              let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else { return nil }
        let type = (http.value(forHTTPHeaderField: "Content-Type") ?? "").lowercased()
        let head = String(decoding: data.prefix(512), as: UTF8.self).lowercased()
        let isHTML = type.contains("html") || head.contains("<!doctype html") || head.contains("<html")
        return (data, isHTML, http.url ?? url)
    }

    /// `<link rel="alternate" type="application/rss+xml" href="…">` in a page's head.
    static func feedLink(in html: Data, base: URL) -> URL? {
        let text = String(decoding: html.prefix(200_000), as: UTF8.self)
        guard let regex = try? NSRegularExpression(pattern: #"<link\b[^>]*>"#, options: .caseInsensitive) else { return nil }
        for m in regex.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
            guard let r = Range(m.range, in: text) else { continue }
            let tag = String(text[r])
            let lower = tag.lowercased()
            guard lower.contains("alternate"), lower.contains("application/rss+xml") || lower.contains("application/atom+xml"),
                  !lower.contains("comments") else { continue }
            if let h = tag.range(of: #"href\s*=\s*["']([^"']+)["']"#, options: [.regularExpression, .caseInsensitive]) {
                let href = String(tag[h]).replacingOccurrences(of: #"^href\s*=\s*["']|["']$"#, with: "", options: [.regularExpression, .caseInsensitive])
                    .replacingOccurrences(of: "&amp;", with: "&")
                if let u = URL(string: href, relativeTo: base)?.absoluteURL { return u }
            }
        }
        return nil
    }

    /// RSS 2.0 or Atom to posts. Nil when it isn't a feed.
    /// `base` is the feed's own address, which relative links (common in Atom) resolve against.
    static func parse(_ data: Data, siteID: Int, siteName: String?, icon: String? = nil, base: URL? = nil) -> [ReaderPost]? {
        let p = Parser()
        let xml = XMLParser(data: data)
        xml.delegate = p
        xml.shouldProcessNamespaces = false
        guard xml.parse() || !p.items.isEmpty, p.isFeed else { return nil }
        let name = siteName ?? p.channelTitle
        return p.items.compactMap { item -> ReaderPost? in
            guard let raw = item["link"], !raw.isEmpty else { return nil }
            let link = URL(string: raw, relativeTo: base)?.absoluteString ?? raw
            let content = item["content:encoded"] ?? item["content"] ?? item["description"] ?? item["summary"]
            let excerpt = item["description"] ?? item["summary"]
            let json: [String: Any?] = [
                "ID": stableID(item["guid"] ?? item["id"] ?? link),
                "site_ID": siteID,
                "feed_ID": siteID,
                "title": item["title"],
                "URL": link,
                "date": date(item["pubDate"] ?? item["published"] ?? item["updated"] ?? item["dc:date"]),
                "content": content,
                "excerpt": excerpt,
                "site_name": name,
                "site_icon": icon.map { ["img": $0] },
                "author": (item["dc:creator"] ?? item["author"]).map { ["name": $0] },
                "is_external": true,
                "word_count": content.map { $0.plainText.split(whereSeparator: \.isWhitespace).count },
            ]
            let clean = json.compactMapValues { $0 }
            guard let data = try? JSONSerialization.data(withJSONObject: clean),
                  var post = try? JSONDecoder().decode(ReaderPost.self, from: data) else { return nil }
            post.fromSiteFeed = true
            return post
        }
    }

    /// A positive ID that stays the same for the same item, run to run (FNV-1a, 52 bits for JSON).
    static func stableID(_ s: String) -> Int {
        var h: UInt64 = 0xcbf29ce484222325
        for b in s.utf8 { h = (h ^ UInt64(b)) &* 0x100000001b3 }
        return Int(h & 0x000F_FFFF_FFFF_FFFF) | 1
    }

    /// RFC 822 ("Thu, 31 Dec 2026 13:00:00 +0000") or ISO 8601, as ISO 8601.
    static func date(_ s: String?) -> String? {
        guard let s = s?.trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty else { return nil }
        let iso = ISO8601DateFormatter()
        if let d = iso.date(from: s) { return iso.string(from: d) }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        for format in ["EEE, dd MMM yyyy HH:mm:ss Z", "EEE, dd MMM yyyy HH:mm:ss zzz", "dd MMM yyyy HH:mm:ss Z", "yyyy-MM-dd'T'HH:mm:ss.SSSZ"] {
            f.dateFormat = format
            if let d = f.date(from: s) { return iso.string(from: d) }
        }
        return nil
    }

    private final class Parser: NSObject, XMLParserDelegate {
        var items: [[String: String]] = []
        var channelTitle: String?
        var isFeed = false
        private var item: [String: String]?
        private var text = ""
        private var depthInItem = 0
        /// Inside an Atom `type="xhtml"` content or summary: its child elements are the post's markup.
        private var markupDepth = 0

        func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?,
                    attributes: [String: String] = [:]) {
            if markupDepth > 0 {
                let attrs = attributes.map { " \($0.key)=\"\(escape($0.value))\"" }.sorted().joined()
                text += "<\(name)\(attrs)>"
                markupDepth += 1
                return
            }
            if name == "rss" || name == "feed" || name == "rdf:RDF" { isFeed = true }
            if name == "item" || name == "entry" { item = [:]; depthInItem = 0 }
            else if item != nil {
                depthInItem += 1
                // Atom: <link rel="alternate" href="…"/>
                if name == "link", let href = attributes["href"], attributes["rel"] == nil || attributes["rel"] == "alternate",
                   item?["link"] == nil { item?["link"] = href }
                if depthInItem == 1, name == "content" || name == "summary", attributes["type"] == "xhtml" { markupDepth = 1 }
            }
            text = ""
        }

        private func escape(_ s: String) -> String {
            s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
                .replacingOccurrences(of: "\"", with: "&quot;")
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) {
            text += markupDepth > 1 ? escape(string) : string
        }
        func parser(_ parser: XMLParser, foundCDATA block: Data) { text += String(decoding: block, as: UTF8.self) }

        func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
            if markupDepth > 1 { text += "</\(name)>"; markupDepth -= 1; return }
            markupDepth = 0
            let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if name == "item" || name == "entry" {
                if let item { items.append(item) }
                item = nil
            } else if item != nil {
                if depthInItem == 1, !value.isEmpty, item?[name] == nil { item?[name] = value }
                if name == "name", !value.isEmpty, item?["author"] == nil { item?["author"] = value } // Atom <author><name>
                depthInItem -= 1
            } else if name == "title", channelTitle == nil, !value.isEmpty {
                channelTitle = value
            }
            text = ""
        }
    }
}

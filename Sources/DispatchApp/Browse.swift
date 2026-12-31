import Foundation

// MARK: - Browse
// Sites worth following, from the lists WordPress.com's own Reader shows on its Discover page.
// The Browse view (`BrowseList` in Following.swift) opens from all three ways to follow.
//
// - Editor's picks: `GET rest/v1.2/freshly-pressed?meta=site`, the posts WordPress.com's editors pick
//   for Discover, one row per site. `meta=site` brings each site's description, followers and icon.
// - Recommended for you: `GET rest/v1.2/read/recommendations/sites`, what the Reader's "Recommended
//   blogs" shows for this account. `seed` picks a different set.
// - By topic: your own Reader tags (`GET rest/v1.2/read/tags`) then WordPress.com's popular interests
//   (`GET wpcom/v2/read/interests`). A topic's sites are the `recommended_blogs` card of
//   `GET wpcom/v2/read/tags/{tag}/cards`, the "Sites to follow" beside a tag's page in the Reader.

/// A topic in Browse: one of your Reader tags, or one WordPress.com suggests.
struct BrowseTopic: Identifiable, Hashable {
    let slug: String
    let title: String
    var id: String { slug }
}

@MainActor
final class BrowseStore: ObservableObject {
    typealias Send = SubscriptionStore.Send

    /// Nil while loading; empty when WordPress.com had none (or couldn't be reached: see `failed`).
    @Published private(set) var picks: [SiteCandidate]?
    @Published private(set) var recommended: [SiteCandidate]?
    @Published private(set) var topics: [BrowseTopic] = []
    @Published private(set) var topic: BrowseTopic?
    @Published private(set) var topicSites: [String: [SiteCandidate]] = [:]
    /// The sections that couldn't load, so each can say so and offer to try again.
    @Published private(set) var failed: Set<Section> = []
    enum Section: Hashable { case picks, recommended, topics, topic }

    private let send: Send
    private var account = 0
    private var seed = Int.random(in: 1...9999)
    /// When the lists last loaded: opening Browse again within a few minutes shows the same lists.
    private var loadedAt: Date?

    init(send: @escaping Send) { self.send = send }

    convenience init(store: Store) {
        self.init { [weak store] path, version, method, body in
            guard let store else { throw CancellationError() }
            return try await store.request(path, version: version, method: method, body: body)
        }
    }

    /// Signed out: nothing of the last account stays.
    func reset() {
        account += 1
        picks = nil; recommended = nil; topics = []; topic = nil; topicSites = [:]; failed = []; loadedAt = nil
    }

    /// Hides what `subs` says you follow, as the lists arrive. Sites you follow from Browse stay
    /// listed (as Following), because the lists aren't filtered again until Browse reloads. Without
    /// your list it can't tell what you follow, so it shows nothing and offers to try again.
    /// Cancelled (the view went away, as when typing in the palette): nothing changes, and the next
    /// look loads again.
    func load(_ subs: SubscriptionStore, force: Bool = false) async {
        if !force, let loadedAt, Date().timeIntervalSince(loadedAt) < 600, picks != nil { return }
        let account = self.account
        if !subs.loaded { await subs.load() }
        guard account == self.account, !Task.isCancelled else { return }
        guard subs.loaded else {
            picks = []; recommended = []; topics = []
            failed = [.picks, .recommended, .topics]
            return
        }
        failed = []
        if force { picks = nil; recommended = nil; topicSites = [:] }
        async let p = fetchPicks()
        async let r = fetchRecommended()
        async let t = fetchTopics()
        let (picks, recommended, topics) = await (p, r, t)
        guard account == self.account, !Task.isCancelled else { return }
        self.picks = picks.map { hideFollowed($0, subs) } ?? []
        if picks == nil { failed.insert(.picks) }
        // A site already in Editor's picks isn't listed twice.
        let picked = Set(self.picks?.map(\.id) ?? [])
        self.recommended = recommended.map { hideFollowed($0, subs).filter { !picked.contains($0.id) } } ?? []
        if recommended == nil { failed.insert(.recommended) }
        self.topics = topics ?? []
        if topics == nil { failed.insert(.topics) }
        loadedAt = Date()
        let first = self.topic.flatMap { t in self.topics.first { $0 == t } } ?? self.topics.first
        if let first { await select(first, subs) }
    }

    /// A different set of recommendations.
    func moreRecommended(_ subs: SubscriptionStore) async {
        let account = self.account
        seed = Int.random(in: 1...9999)
        recommended = nil
        failed.remove(.recommended)
        let found = await fetchRecommended()
        guard account == self.account, !Task.isCancelled else { return }
        let picked = Set(picks?.map(\.id) ?? [])
        recommended = found.map { hideFollowed($0, subs).filter { !picked.contains($0.id) } } ?? []
        if found == nil { failed.insert(.recommended) }
    }

    func select(_ t: BrowseTopic, _ subs: SubscriptionStore) async {
        topic = t
        failed.remove(.topic)
        guard topicSites[t.slug] == nil else { return }
        let account = self.account
        let found = await fetchTopic(t.slug)
        guard account == self.account, !Task.isCancelled else { return }
        if let found { topicSites[t.slug] = hideFollowed(found, subs) }
        else if topic == t { failed.insert(.topic) }
    }

    /// Drops sites you follow, and lists sites with their own icon before those without one (keeping
    /// WordPress.com's order otherwise), so a list doesn't open on a run of letters.
    private func hideFollowed(_ list: [SiteCandidate], _ subs: SubscriptionStore) -> [SiteCandidate] {
        Self.iconsFirst(list.filter { subs.subscription(for: $0) == nil })
    }

    nonisolated static func iconsFirst(_ list: [SiteCandidate]) -> [SiteCandidate] {
        let own: (SiteCandidate) -> Bool = { c in c.icon.flatMap(URL.init(string:)).map { !IconFinder.isDefault($0) } ?? false }
        return list.filter(own) + list.filter { !own($0) }
    }

    // MARK: Calls (nil: couldn't load)

    func fetchPicks() async -> [SiteCandidate]? {
        guard let data = try? await send("freshly-pressed?number=40&meta=site", "v1.2", "GET", nil) else { return nil }
        return Self.picks(from: data)
    }

    func fetchRecommended() async -> [SiteCandidate]? {
        guard let data = try? await send("read/recommendations/sites?number=10&offset=0&seed=\(seed)&posts_per_site=0", "v1.2", "GET", nil)
        else { return nil }
        return Self.recommended(from: data)
    }

    /// Your Reader tags first, then WordPress.com's popular interests.
    func fetchTopics() async -> [BrowseTopic]? {
        async let mine = send("read/tags", "v1.2", "GET", nil)
        async let popular = send("read/interests?_locale=en", "wpcom/v2", "GET", nil)
        let a = try? await mine, b = try? await popular
        if a == nil && b == nil { return nil }
        return Self.topics(mine: a, popular: b)
    }

    func fetchTopic(_ slug: String) async -> [SiteCandidate]? {
        // A slug's dashes stay as they are: WordPress.com reads "%2D" as part of the tag's name.
        let tag = slug.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed.subtracting(CharacterSet(charactersIn: "/?#"))) ?? slug
        guard let data = try? await send("read/tags/\(tag)/cards?tag_recs_per_card=10&site_recs_per_card=10", "wpcom/v2", "GET", nil)
        else { return nil }
        return Self.topicSites(from: data)
    }

    // MARK: Decoding
    // IDs arrive as numbers or strings; an empty or missing value means there isn't one.

    private struct Flex: Decodable {
        let value: String?
        init(from d: Decoder) throws {
            let c = try d.singleValueContainer()
            value = (try? c.decode(String.self)) ?? (try? c.decode(Int.self)).map(String.init)
        }
        var int: Int? { value.flatMap(Int.init).flatMap { $0 > 0 ? $0 : nil } }
    }
    /// `{"img": …}`, or `null`, `false` or `[]` for none.
    private struct Icon: Decodable {
        let img: String?
        init(from d: Decoder) throws {
            img = (try? d.container(keyedBy: K.self)).flatMap { try? $0.decode(String.self, forKey: .img) }
        }
        enum K: String, CodingKey { case img }
    }

    nonisolated private static func site(blog: Int?, feed: Int?, name: String?, url: String?, feedURL: String?, about: String?,
                             followers: Int?, icon: String?) -> SiteCandidate? {
        guard blog != nil || feed != nil, let site = url ?? feedURL, !site.isEmpty else { return nil }
        let plain = (name ?? "").plainText
        var text = (about ?? "").plainText.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.caseInsensitiveCompare(plain) == .orderedSame { text = "" } // "HITMANSLADE" under HITMANSLADE says nothing
        return SiteCandidate(feedID: feed, blogID: blog, name: plain.isEmpty ? Subscription.host(site) : plain,
                             siteURL: site, followURL: blog != nil ? site : (feedURL ?? site),
                             about: text.isEmpty ? nil : text, followers: followers,
                             icon: icon.flatMap { $0.isEmpty ? nil : $0.replacingOccurrences(of: "&amp;", with: "&") })
    }

    /// One row per site, in the editors' order. A site with no description gets the post they picked.
    nonisolated static func picks(from data: Data) -> [SiteCandidate]? {
        struct Response: Decodable {
            struct Post: Decodable {
                struct Meta: Decodable {
                    struct Data: Decodable {
                        struct Site: Decodable { let description: String?; let subscribers_count: Int?; let icon: Icon?; let is_private: Bool? }
                        let site: Site?
                    }
                    let data: Data?
                }
                let site_ID: Flex?; let feed_ID: Flex?; let site_name: String?; let site_URL: String?; let feed_URL: String?
                let title: String?; let site_icon: Icon?; let site_is_private: Bool?; let meta: Meta?
            }
            let posts: [Post]?
        }
        guard let r = try? JSONDecoder().decode(Response.self, from: data), let posts = r.posts else { return nil }
        var seen = Set<String>()
        return posts.compactMap { p -> SiteCandidate? in
                let s = p.meta?.data?.site
                guard p.site_is_private != true, s?.is_private != true else { return nil }
                let title = (p.title ?? "").plainText
                let about = s?.description.flatMap { $0.plainText.trimmingCharacters(in: .whitespaces).isEmpty ? nil : $0 }
                    ?? (title.isEmpty ? nil : "Picked: “\(title)”")
                guard let c = site(blog: p.site_ID?.int, feed: p.feed_ID?.int, name: p.site_name, url: p.site_URL, feedURL: p.feed_URL,
                                   about: about, followers: s?.subscribers_count, icon: s?.icon?.img ?? p.site_icon?.img),
                      seen.insert(c.id).inserted else { return nil }
                return c
        }
    }

    /// The Reader's recommendations for this account, minus any it says you already follow.
    nonisolated static func recommended(from data: Data) -> [SiteCandidate]? {
        struct Response: Decodable {
            struct Site: Decodable {
                let ID: Flex?; let blog_id: Flex?; let feed_id: Flex?; let name: String?; let description: String?
                let URL: String?; let feed_url: String?; let subscribers_count: Int?; let icon: Icon?
                let is_following: Bool?; let is_private: Bool?
            }
            let sites: [Site]?
        }
        guard let r = try? JSONDecoder().decode(Response.self, from: data), let sites = r.sites else { return nil }
        return sites.compactMap { s in
            guard s.is_following != true, s.is_private != true else { return nil }
            return site(blog: s.blog_id?.int ?? s.ID?.int, feed: s.feed_id?.int, name: s.name, url: s.URL, feedURL: s.feed_url,
                        about: s.description, followers: s.subscribers_count, icon: s.icon?.img)
        }
    }

    /// A tag's "Sites to follow".
    nonisolated static func topicSites(from data: Data) -> [SiteCandidate]? {
        struct Response: Decodable {
            struct Card: Decodable {
                let type: String
                let data: [Site]?
                init(from d: Decoder) throws {
                    let c = try d.container(keyedBy: K.self)
                    type = (try? c.decode(String.self, forKey: .type)) ?? ""
                    data = type == "recommended_blogs" ? try? c.decode([Site].self, forKey: .data) : nil
                }
                enum K: String, CodingKey { case type, data }
            }
            struct Site: Decodable {
                let ID: Flex?; let feed_ID: Flex?; let name: String?; let description: String?; let URL: String?
                let feed_URL: String?; let subscribers_count: Int?; let icon: Icon?; let is_private: Bool?
            }
            let cards: [Card]?
        }
        guard let r = try? JSONDecoder().decode(Response.self, from: data), let cards = r.cards else { return nil }
        let sites = cards.filter { $0.type == "recommended_blogs" }.flatMap { $0.data ?? [] }
        return sites.compactMap { s in
            guard s.is_private != true else { return nil }
            return site(blog: s.ID?.int, feed: s.feed_ID?.int, name: s.name, url: s.URL, feedURL: s.feed_URL,
                        about: s.description, followers: s.subscribers_count, icon: s.icon?.img)
        }
    }

    /// Your tags, then the popular ones you don't have, by slug: twelve at most.
    nonisolated static func topics(mine: Data?, popular: Data?) -> [BrowseTopic] {
        struct Mine: Decodable { struct T: Decodable { let slug: String?; let display_name: String?; let title: String? }; let tags: [T]? }
        struct Popular: Decodable { struct T: Decodable { let slug: String?; let title: String? }; let interests: [T]? }
        var out: [BrowseTopic] = []
        var seen = Set<String>()
        func add(_ slug: String?, _ title: String?) {
            guard let slug, !slug.isEmpty, seen.insert(slug.lowercased()).inserted else { return }
            let t = (title ?? "").plainText
            out.append(BrowseTopic(slug: slug, title: t.isEmpty ? slug.replacingOccurrences(of: "-", with: " ").capitalized : t))
        }
        for t in mine.flatMap({ try? JSONDecoder().decode(Mine.self, from: $0) })?.tags ?? [] {
            // "Digital Painting", not "digital-painting"; a tag with no title of its own gets a capital.
            let title = (t.title ?? t.display_name).map { $0 == $0.lowercased() ? $0.prefix(1).uppercased() + $0.dropFirst() : $0 }
            add(t.slug, title)
        }
        for t in popular.flatMap({ try? JSONDecoder().decode(Popular.self, from: $0) })?.interests ?? [] { add(t.slug, t.title) }
        return Array(out.prefix(12)) // a few rows of chips at the list's width
    }
}

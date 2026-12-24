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

/// A post Browse shows a site by: its title, when, and its image (the featured one, or the first in the post).
struct BrowseStory: Hashable, Codable {
    var postID: Int?
    var title: String
    var date: String?
    var url: String?
    var image: String?

    var dateValue: Date? { date.flatMap { ISO8601DateFormatter().date(from: $0) } }

    /// "Dec 9", or "Dec 9, 2025" when it isn't this year.
    var when: String? {
        guard let d = dateValue else { return nil }
        let thisYear = Calendar.current.isDate(d, equalTo: Date(), toGranularity: .year)
        return d.formatted(thisYear ? .dateTime.month(.abbreviated).day() : .dateTime.month(.abbreviated).day().year())
    }

    /// The image at about `width` points (twice that in pixels) when WordPress.com can size it, as it can
    /// for its own sites' uploads and anything it proxies; otherwise as it is.
    func image(width: Int) -> URL? {
        guard let image, var parts = URLComponents(string: image), let host = parts.host else { return nil }
        guard host.hasSuffix("wordpress.com") || host.hasSuffix("wp.com") else { return parts.url }
        let sizing: Set<String> = ["w", "h", "resize", "fit", "crop"]
        parts.queryItems = (parts.queryItems ?? []).filter { !sizing.contains($0.name) } + [URLQueryItem(name: "w", value: String(width * 2))]
        return parts.url
    }

    /// From a post as WordPress.com sends it: its featured image, else its thumbnail, else the first image in it.
    /// Nil when it has no title (nothing to show it by).
    init?(postID: Int?, title: String?, date: String?, url: String?, featured: String?, thumbnail: String?, content: String?) {
        let t = (title ?? "").plainText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return nil }
        self.postID = postID
        self.title = t
        self.date = date
        self.url = url
        let pick = [featured, thumbnail, content.flatMap(Self.firstImage)].compactMap { $0 }.first { !$0.isEmpty }
        image = pick?.replacingOccurrences(of: "&amp;", with: "&")
    }

    init(postID: Int? = nil, title: String, date: String? = nil, url: String? = nil, image: String? = nil) {
        self.postID = postID; self.title = title; self.date = date; self.url = url; self.image = image
    }

    /// The first `<img src>` in a post's HTML, skipping emoji and tracking pixels.
    nonisolated static func firstImage(in html: String) -> String? {
        let pattern = #"<img[^>]+src=["']([^"']+)["']"#
        guard let re = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive) else { return nil }
        for m in re.matches(in: html, range: NSRange(html.startIndex..., in: html)) {
            guard let r = Range(m.range(at: 1), in: html) else { continue }
            let src = String(html[r])
            let skip = ["emoji", "smilies", "smileys", "pixel.wp.com", "gravatar.com/avatar", ".svg"]
            if src.hasPrefix("http"), !skip.contains(where: src.contains) { return src }
        }
        return nil
    }
}

/// A topic in Browse: one of your Reader tags, or one WordPress.com suggests.
struct BrowseTopic: Identifiable, Hashable, Codable {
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
    /// Each listed site's newest post, by site (`SiteCandidate.id`), for the sites that didn't come with one.
    /// Fills in after its list shows. A stored nil: looked, there's none to show.
    @Published private(set) var stories: [String: BrowseStory?] = [:]
    enum Section: Hashable { case picks, recommended, topics, topic }

    private let send: Send
    private var account = 0
    private var seed = Int.random(in: 1...9999)
    /// When the lists last loaded: opening Browse again within a few minutes shows the same lists.
    private var loadedAt: Date?
    /// The last lists shown, so Browse opens on them at once after a relaunch while new ones load.
    /// Nil: nothing is kept (tests, the website's demo).
    private let cacheURL: URL?

    /// Whose lists these are (WordPress.com user ID), so one account never sees another's lists from disk.
    /// Nil while it isn't known yet: nothing is read from disk or written to it then.
    private let owner: () -> Int?

    init(send: @escaping Send, cacheURL: URL? = nil, owner: @escaping () -> Int? = { nil }) {
        self.send = send
        self.cacheURL = cacheURL
        self.owner = owner
    }

    convenience init(store: Store) {
        self.init(send: { [weak store] path, version, method, body in
            guard let store else { throw CancellationError() }
            return try await store.request(path, version: version, method: method, body: body)
        }, cacheURL: Demo.isOn ? nil : Self.defaultCacheURL, owner: { [weak store] in store?.userID })
    }

    /// `~/Library/Caches/com.automattic.dispatch/browse.json`. Recommendations and tags are the account's
    /// own, so the file names its account and is read back only for that account, and sign-out removes it.
    nonisolated static var defaultCacheURL: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent(Bundle.main.bundleIdentifier ?? "com.automattic.dispatch")
            .appendingPathComponent("browse.json")
    }

    /// Signed out: nothing of the last account stays, on screen or on disk.
    func reset() {
        account += 1
        picks = nil; recommended = nil; topics = []; topic = nil; topicSites = [:]; failed = []; loadedAt = nil; stories = [:]
        if let cacheURL { try? FileManager.default.removeItem(at: cacheURL) } // and if it can't, `owner` still guards it
    }

    /// Shows the last lists from disk at once, then loads new ones: each list, the topics and what you follow
    /// all at the same time, and each section shows as soon as its own list and what you follow are in.
    /// A list that fails while an older one is showing keeps the older one.
    /// Hides what `subs` says you follow. Sites you follow from Browse stay listed (as Following), because
    /// the lists aren't filtered again until Browse reloads. Without your list it can't tell what you follow,
    /// so a section with nothing showing yet shows nothing and offers to try again, and rows from disk can't
    /// be followed until it's known (`CandidateRow`).
    /// Cancelled (the view went away, as when typing in the palette): nothing more changes, and the next
    /// look loads again.
    func load(_ subs: SubscriptionStore, force: Bool = false) async {
        guard !Task.isCancelled else { return }
        if !force, let loadedAt, Date().timeIntervalSince(loadedAt) < 600, picks != nil { return }
        let account = self.account
        if force { picks = nil; recommended = nil; topicSites = [:] }
        else if picks == nil, recommended == nil { restore(subs) }
        failed = []
        // What you follow loads beside the lists, and each list waits for it only once it's in itself.
        let following = Task { @MainActor in
            if !subs.loaded { await subs.load() }
            return subs.loaded
        }
        let current = { account == self.account && !Task.isCancelled }
        var allPicksIn = false
        await withTaskCancellationHandler {
            await withTaskGroup(of: Void.self) { group in
                // WordPress.com takes about three times as long for all 40 picks as for the first 10, so the first
                // 10 are asked for beside them and shown until the rest arrive, when nothing is showing yet.
                group.addTask { @MainActor in
                    guard let first = await self.fetchPicks(10), await following.value, current(),
                          !allPicksIn, self.picks == nil else { return }
                    self.picks = self.hideFollowed(first, subs)
                }
                group.addTask { @MainActor in
                    let found = await self.fetchPicks()
                    guard await following.value, current() else { return self.noList(.picks, current) }
                    if let found {
                        allPicksIn = true
                        self.picks = self.hideFollowed(found, subs)
                        self.failed.remove(.picks)
                        // A site already in Editor's picks isn't listed twice.
                        let picked = Set(self.picks?.map(\.id) ?? [])
                        self.recommended = self.recommended?.filter { !picked.contains($0.id) }
                    } else if self.picks == nil { self.picks = []; self.failed.insert(.picks) }
                }
                group.addTask { @MainActor in
                    let found = await self.fetchRecommended()
                    guard await following.value, current() else { return self.noList(.recommended, current) }
                    if let found {
                        let picked = Set(self.picks?.map(\.id) ?? [])
                        self.recommended = self.hideFollowed(found, subs).filter { !picked.contains($0.id) }
                        await self.loadStories(self.recommended ?? [], current)
                    } else if self.recommended == nil { self.recommended = []; self.failed.insert(.recommended) }
                }
                group.addTask { @MainActor in
                    let found = await self.fetchTopics()
                    guard await following.value, current() else { return self.noList(.topics, current) }
                    if let found { self.topics = found }
                    else if self.topics.isEmpty { self.failed.insert(.topics) }
                    // The topic that was picked, if it's still offered; otherwise the first.
                    let first = self.topic.flatMap { t in self.topics.first { $0 == t } } ?? self.topics.first
                    self.topic = first
                    guard let first else { return }
                    // A topic's sites from disk stay while its new list loads.
                    let sites = await self.fetchTopic(first.slug)
                    guard current() else { return }
                    if let sites {
                        self.topicSites[first.slug] = self.hideFollowed(sites, subs)
                        await self.loadStories(self.topicSites[first.slug] ?? [], current)
                    } else if self.topicSites[first.slug] == nil, self.topic == first { self.failed.insert(.topic) }
                }
            }
        } onCancel: {
            following.cancel()
        }
        guard current() else { return }
        if picks != nil || recommended != nil { loadedAt = Date() }
        save()
    }

    /// The list couldn't be filtered (no list of what you follow) or the load was overtaken.
    private func noList(_ section: Section, _ current: () -> Bool) {
        guard current() else { return }
        switch section {
        case .picks: if picks == nil { picks = []; failed.insert(.picks) }
        case .recommended: if recommended == nil { recommended = []; failed.insert(.recommended) }
        case .topics: if topics.isEmpty { failed.insert(.topics) }
        case .topic: break
        }
    }

    // MARK: Cache

    private struct Saved: Codable {
        var owner: Int
        var picks: [SiteCandidate]?
        var recommended: [SiteCandidate]?
        var topics: [BrowseTopic]
        var topic: BrowseTopic?
        var topicSites: [String: [SiteCandidate]]
        var stories: [String: BrowseStory]?
    }

    /// The last lists from disk, minus anything you've followed since, if what you follow is known.
    private func restore(_ subs: SubscriptionStore) {
        guard let cacheURL, let owner = owner(), let data = try? Data(contentsOf: cacheURL),
              let saved = try? JSONDecoder().decode(Saved.self, from: data), saved.owner == owner else { return }
        let hide: ([SiteCandidate]) -> [SiteCandidate] = { subs.loaded ? $0.filter { subs.subscription(for: $0) == nil } : $0 }
        picks = saved.picks.map(hide)
        recommended = saved.recommended.map(hide)
        topics = saved.topics
        topic = saved.topic
        topicSites = saved.topicSites.mapValues(hide)
        stories = (saved.stories ?? [:]).mapValues { Optional($0) }
    }

    private func save() {
        guard let cacheURL, let owner = owner(), picks?.isEmpty == false || recommended?.isEmpty == false else { return }
        let shownTopic = topic.flatMap { t in topicSites[t.slug].map { [t.slug: $0] } } ?? [:]
        // Only the stories of sites that are listed, so the file doesn't grow with every refresh.
        let listed = Set(((recommended ?? []) + shownTopic.values.flatMap { $0 }).map(\.id))
        let saved = Saved(owner: owner, picks: picks, recommended: recommended, topics: topics, topic: topic,
                          topicSites: shownTopic,
                          stories: stories.reduce(into: [:]) { out, e in if listed.contains(e.key), let s = e.value { out[e.key] = s } })
        guard let data = try? JSONEncoder().encode(saved) else { return }
        try? FileManager.default.createDirectory(at: cacheURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: cacheURL, options: .atomic)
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
        await loadStories(recommended ?? []) { account == self.account && !Task.isCancelled }
        save()
    }

    func select(_ t: BrowseTopic, _ subs: SubscriptionStore) async {
        topic = t
        failed.remove(.topic)
        guard topicSites[t.slug] == nil else { return save() }
        let account = self.account
        let found = await fetchTopic(t.slug)
        guard account == self.account, !Task.isCancelled else { return }
        if let found {
            topicSites[t.slug] = hideFollowed(found, subs)
            await loadStories(topicSites[t.slug] ?? []) { account == self.account && !Task.isCancelled }
            save()
        } else if topic == t { failed.insert(.topic) }
    }

    /// The post a row shows its site by: the editors' pick, or its newest once that's in.
    func story(for site: SiteCandidate) -> BrowseStory? {
        if let s = site.story { return s }
        return stories[site.id] ?? nil
    }

    /// Each site's newest post, all at once, for every listed site the editors didn't pick a post of. Each shows
    /// as it arrives, replacing the one from the last load (or from disk), which stays until then and stays
    /// if the new one can't load.
    private func loadStories(_ sites: [SiteCandidate], _ current: @escaping () -> Bool) async {
        let needed = sites.filter { $0.story == nil }
        guard !needed.isEmpty else { return }
        await withTaskGroup(of: Void.self) { group in
            for site in needed {
                group.addTask { @MainActor in
                    let found = await self.fetchStory(site)
                    guard current(), let found else { return }
                    self.stories[site.id] = .some(found)
                }
            }
        }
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

    func fetchPicks(_ number: Int = 40) async -> [SiteCandidate]? {
        guard let data = try? await send("freshly-pressed?number=\(number)&meta=site", "v1.2", "GET", nil) else { return nil }
        return Self.picks(from: data)
    }

    func fetchRecommended() async -> [SiteCandidate]? {
        guard let data = try? await send("read/recommendations/sites?number=10&offset=0&seed=\(seed)&posts_per_site=0", "v1.2", "GET", nil)
        else { return nil }
        return Self.recommended(from: data)
    }

    /// A site's newest post. Nil: couldn't load. `.some(nil)`: it has none worth showing.
    func fetchStory(_ site: SiteCandidate) async -> BrowseStory?? {
        let path = site.blogID.map { "read/sites/\($0)/posts?number=1" } ?? site.feedID.map { "read/feed/\($0)/posts?number=1" }
        guard let path, let data = try? await send(path, "v1.2", "GET", nil) else { return nil }
        return Self.story(from: data)
    }

    /// The first post of a list of posts. Nil: not a list of posts.
    nonisolated static func story(from data: Data) -> BrowseStory?? {
        struct Response: Decodable { let posts: [Post]? }
        guard let r = try? JSONDecoder().decode(Response.self, from: data), let posts = r.posts else { return nil }
        return .some(posts.first.flatMap(\.story))
    }

    /// A post as WordPress.com sends it, for its story.
    struct Post: Decodable {
        struct Thumbnail: Decodable { let URL: String? }
        let ID: Flex?; let title: String?; let date: String?; let URL: String?
        let featured_image: String?; let post_thumbnail: Thumbnail?; let content: String?
        enum K: String, CodingKey { case ID, title, date, URL, featured_image, post_thumbnail, content }
        init(from d: Decoder) throws {
            let c = try d.container(keyedBy: K.self)
            ID = try? c.decode(Flex.self, forKey: .ID)
            title = try? c.decode(String.self, forKey: .title)
            date = try? c.decode(String.self, forKey: .date)
            URL = try? c.decode(String.self, forKey: .URL)
            featured_image = try? c.decode(String.self, forKey: .featured_image)
            post_thumbnail = try? c.decode(Thumbnail.self, forKey: .post_thumbnail) // `null` or `false` for none
            content = try? c.decode(String.self, forKey: .content)
        }
        var story: BrowseStory? {
            BrowseStory(postID: ID?.int, title: title, date: date, url: URL, featured: featured_image,
                        thumbnail: post_thumbnail?.URL, content: content)
        }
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

    struct Flex: Decodable {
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
        struct Stories: Decodable { let posts: [Post]? }
        guard let r = try? JSONDecoder().decode(Response.self, from: data), let posts = r.posts else { return nil }
        // The picked posts themselves, read leniently on their own, so an odd image field never loses the list.
        let stories = (try? JSONDecoder().decode(Stories.self, from: data))?.posts ?? []
        var seen = Set<String>()
        return posts.enumerated().compactMap { i, p -> SiteCandidate? in
                let s = p.meta?.data?.site
                guard p.site_is_private != true, s?.is_private != true else { return nil }
                let title = (p.title ?? "").plainText
                let about = s?.description.flatMap { $0.plainText.trimmingCharacters(in: .whitespaces).isEmpty ? nil : $0 }
                    ?? (title.isEmpty ? nil : "Picked: “\(title)”")
                guard var c = site(blog: p.site_ID?.int, feed: p.feed_ID?.int, name: p.site_name, url: p.site_URL, feedURL: p.feed_URL,
                                   about: about, followers: s?.subscribers_count, icon: s?.icon?.img ?? p.site_icon?.img),
                      seen.insert(c.id).inserted else { return nil }
                c.story = stories.count == posts.count ? stories[i].story : nil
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

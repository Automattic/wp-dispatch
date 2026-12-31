import AppKit
import Foundation

struct ReaderPost: Codable, Identifiable, Hashable {
    struct Author: Codable { let name: String?; let avatar_URL: String? }
    struct Icon: Codable { let img: String? }
    struct Meta: Codable {
        let key: String?
        let value: String?
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            key = try? c.decode(String.self, forKey: .key)
            value = try? c.decode(String.self, forKey: .value)
        }
    }

    let postID: Int
    let site_ID: Int
    let title: String?
    let URL: String?
    let date: String?
    let excerpt: String?
    let content: String?
    let site_name: String?
    let site_icon: Icon?
    let author: Author?
    let word_count: Int?
    /// RSS-only blogs: `site_ID` is really the feed ID and the site endpoints don't apply.
    let is_external: Bool?
    let metadata: [Meta]?
    let like_count: Int?
    let i_like: Bool?
    /// From the feed's `discussion.comment_count`; kept flat so saved posts store it too.
    let comment_count: Int?
    /// RSS posts' item ID, which is what WordPress.com's saved posts key them by.
    let feed_item_ID: Int?
    /// "19K": WordPress.com's own rounding. Only some posts in the Following feed have it.
    let views: String?
    /// Whether you've read it, per WordPress.com (shared with the web Reader). Nil in Saved and site feeds.
    let is_seen: Bool?
    let feed_ID: Int?
    /// Read straight from the site's own feed (`SiteFeed`), not WordPress.com: nothing to like, save or mark.
    /// Kept when stored (Later), so a reopened post stays read-only.
    var fromSiteFeed = false

    var isExternal: Bool { is_external ?? false }

    private enum CodingKeys: String, CodingKey {
        case postID = "ID", site_ID, title, URL, date, excerpt, content, site_name, site_icon, author, word_count, is_external, metadata, like_count, i_like, comment_count, feed_item_ID, views, is_seen, feed_ID
        case fromSiteFeed = "dispatch_from_site_feed"
    }
    private enum FeedKeys: String, CodingKey { case discussion }
    private struct Discussion: Decodable { let comment_count: Int? }

    // The Reader API is loose with types (string IDs, `[]` for a missing icon), so decode leniently.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func int(_ k: CodingKeys) -> Int? {
            (try? c.decode(Int.self, forKey: k)) ?? (try? c.decode(String.self, forKey: k)).flatMap { Int($0) }
        }
        postID = int(.postID) ?? 0
        site_ID = int(.site_ID) ?? 0
        title = try? c.decode(String.self, forKey: .title)
        URL = try? c.decode(String.self, forKey: .URL)
        date = try? c.decode(String.self, forKey: .date)
        excerpt = try? c.decode(String.self, forKey: .excerpt)
        content = try? c.decode(String.self, forKey: .content)
        site_name = try? c.decode(String.self, forKey: .site_name)
        site_icon = try? c.decode(Icon.self, forKey: .site_icon)
        author = try? c.decode(Author.self, forKey: .author)
        word_count = int(.word_count)
        is_external = try? c.decode(Bool.self, forKey: .is_external)
        metadata = try? c.decode([Meta].self, forKey: .metadata)
        like_count = int(.like_count)
        i_like = (try? c.decode(Bool.self, forKey: .i_like)) ?? int(.i_like).map { $0 != 0 } // sometimes 0/1
        comment_count = int(.comment_count)
            ?? (try? decoder.container(keyedBy: FeedKeys.self).decode(Discussion.self, forKey: .discussion))?.comment_count
        feed_item_ID = int(.feed_item_ID)
        is_seen = (try? c.decode(Bool.self, forKey: .is_seen)) ?? int(.is_seen).map { $0 != 0 }
        feed_ID = int(.feed_ID)
        fromSiteFeed = (try? c.decode(Bool.self, forKey: .fromSiteFeed)) ?? false
        views = (try? c.decode(String.self, forKey: .views)) ?? int(.views).map { $0.formatted(.number.notation(.compactName)) }
    }

    // MARK: X-posts
    // A P2 author can "+handle" another P2 to drop a snippet of their post there.
    // The snippet carries `xpost_origin` ("siteID:postID") and the original permalink.

    private func meta(_ key: String) -> String? { metadata?.first { $0.key == key }?.value }

    var xpostOrigin: (site: Int, post: Int)? {
        let parts = meta("xpost_origin")?.split(separator: ":").compactMap { Int($0) } ?? []
        return parts.count == 2 ? (parts[0], parts[1]) : nil
    }
    var originalURL: String? { meta("_xpost_original_permalink") }
    var isXPost: Bool { xpostOrigin != nil || originalURL != nil }

    /// "+researchp2" and "A8c Research", from the snippet's "X-post from <a title=…>+handle</a>".
    var xpostSource: (handle: String, name: String?) {
        if let content, let m = content.range(of: #"X-post from <a [^>]*>[^<]*</a>"#, options: .regularExpression) {
            let tag = String(content[m])
            let handle = tag.replacingOccurrences(of: #"^.*>([^<]*)</a>$"#, with: "$1", options: .regularExpression).plainText
            let name = tag.range(of: #"title="[^"]*""#, options: .regularExpression)
                .map { String(tag[$0].dropFirst(7).dropLast()).plainText }
            if !handle.isEmpty { return (handle, name) }
        }
        return (Self.handle(originalURL) ?? "another P2", nil)
    }
    var destinationHandle: String { Self.handle(URL) ?? site_name ?? "" }
    var xpostTitle: String {
        (title ?? "").plainText.replacingOccurrences(of: #"^X-post:\s*"#, with: "", options: .regularExpression)
    }

    private static func handle(_ url: String?) -> String? {
        url.flatMap { Foundation.URL(string: $0)?.host?.split(separator: ".").first }.map { "+\($0)" }
    }

    var id: String { "\(site_ID)-\(postID)" }
    var dateValue: Date? { date.flatMap { ISO8601DateFormatter().date(from: $0) } }
    var readingTime: String? { word_count.map { $0 < 120 ? "Quick read" : "\(max(1, $0 / 230)) min" } }

    static func == (a: ReaderPost, b: ReaderPost) -> Bool { a.id == b.id }
    func hash(into h: inout Hasher) { h.combine(id) }
}

struct PostComment: Decodable, Identifiable {
    struct Author: Decodable { let name: String?; let avatar_URL: String? }

    let id: Int
    let author: Author?
    let date: String?
    let parentID: Int?
    /// Plain text with paragraph breaks kept; computed once since rows re-render a lot.
    let text: String
    var depth = 0
    var likeCount: Int
    var iLike: Bool

    var dateValue: Date? { date.flatMap { ISO8601DateFormatter().date(from: $0) } }
    /// First ~140 characters on one line, for the closed bubble strip.
    var snippet: String { String(text.replacingOccurrences(of: "\n", with: " ").prefix(140)) }

    private enum CodingKeys: String, CodingKey { case id = "ID", author, date, content, parent, like_count, i_like }
    private enum ParentKeys: String, CodingKey { case id = "ID" }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(Int.self, forKey: .id)
        author = try? c.decode(Author.self, forKey: .author)
        date = try? c.decode(String.self, forKey: .date)
        // `parent` is `false` for top-level comments, an object for replies.
        parentID = (try? c.nestedContainer(keyedBy: ParentKeys.self, forKey: .parent))
            .flatMap { try? $0.decode(Int.self, forKey: .id) }
        text = ((try? c.decode(String.self, forKey: .content)) ?? "").commentText
        likeCount = (try? c.decode(Int.self, forKey: .like_count)) ?? 0
        iLike = (try? c.decode(Bool.self, forKey: .i_like)) ?? false
    }
}

struct ReaderSite: Codable, Hashable, Identifiable {
    let id: Int
    let name: String
    let icon: String?
    var isP2 = false
    var isFeed = false
}

/// Followed blogs, Automattic P2s and saved posts.
/// Saves and likes are WordPress.com's own, so they match the web Reader. Saved posts are also kept
/// on disk, so the Saved tab opens instantly and offline.
@MainActor
final class ReaderStore: ObservableObject {
    /// `sites` is the Sites tab (⋯ → Subscriptions → Sites Tab): what you follow, not posts.
    enum Feed: Hashable { case blogs, p2s, saved, sites, site(Int, isFeed: Bool) }

    @Published private(set) var feed: Feed = .blogs
    @Published private(set) var posts: [ReaderPost] = []
    @Published private(set) var isLoading = false
    @Published private(set) var error: String?
    @Published private(set) var saved: [ReaderPost] = []
    /// What's saved on WordPress.com (`SaveKey.id`s), for the bookmark on every row. Nil until loaded.
    @Published private(set) var savedKeys: Set<String>?
    /// Saves from before they lived on WordPress.com, uploaded once.
    private var savesUploaded: Bool
    @Published private(set) var sites: [Int: ReaderSite] = [:]
    /// Icons for sites we don't follow (x-post origins), looked up on demand.
    @Published private(set) var extraIcons: [Int: String] = [:]
    private var iconLookups: Set<Int> = []
    /// Where "back" goes from a single-site feed.
    private(set) var previousFeed: Feed = .blogs
    /// The account can read Automattic's P2s: only then is there an Automattic tab.
    @Published private(set) var hasP2s: Bool
    private let p2Access: P2Access

    private let store: Store
    private var cache: [Feed: Page] = [:]
    private var pages: [String: String] = [:]
    private struct Page { var posts: [ReaderPost]; var before: String?; var done: Bool; var at = Date.now }

    /// When the current feed last came back from WordPress.com, for the header's "3m".
    var updatedAt: Date? { cache[feed]?.at }

    init(store: Store) {
        self.store = store
        p2Access = P2Access(send: { [weak store] path, version, method, body in
            guard let store else { throw CancellationError() }
            return try await store.request(path, version: version, method: method, body: body)
        }, defaults: Demo.isOn ? nil : .standard, assumed: Demo.isOn)
        hasP2s = p2Access.available
        let file = Self.loadFile()
        saved = file.saved
        savedKeys = file.keys.map(Set.init)
        savesUploaded = file.uploaded ?? false
    }

    // MARK: Feeds

    /// `from` says where Back goes from a site's feed, when it isn't the feed showing now (the Reader
    /// coming back to a site's feed from Saved, which borrowed the list meanwhile).
    func show(_ feed: Feed, from parent: Feed? = nil) {
        let feed = feed == .p2s && !hasP2s ? .blogs : feed
        if let parent { previousFeed = parent == .p2s && !hasP2s ? .blogs : parent }
        else if case .site = feed, !isSiteFeed { previousFeed = self.feed }
        self.feed = feed
        posts = cache[feed]?.posts ?? (feed == .saved ? saved : [])
        Task { await refresh() }
    }

    /// False until the current feed's first page arrives (so we show a spinner, not "No posts").
    var hasLoaded: Bool { cache[feed] != nil || (feed == .saved && !saved.isEmpty) }

    var isSiteFeed: Bool { isSiteFeed(feed) }
    func isSiteFeed(_ feed: Feed) -> Bool { if case .site = feed { return true } else { return false } }

    func refresh() async {
        if sites.isEmpty { await loadSubscriptions() }
        else if p2Access.unresolved { await checkP2s() }
        if feed == .sites { onSitesRefresh(); return }
        await syncSaves()
        let feed = self.feed
        isLoading = true
        defer { isLoading = false }
        do {
            var page = try await fetch(feed, before: nil)
            page.posts = Self.oneCopyEach(page.posts)
            cache[feed] = page
            if self.feed == feed { posts = page.posts }
            if feed == .saved { saved = page.posts; persist() }
            error = nil
        } catch {
            self.error = friendly(error)
        }
    }

    /// The Sites tab is gone (another way to follow was picked): don't show it or go back to it.
    func forgetSites() {
        if previousFeed == .sites { previousFeed = .blogs }
        if feed == .sites { show(.blogs) }
    }

    /// The Sites tab's list lives in `SubscriptionStore`; the controller hooks this up.
    var onSitesRefresh: () -> Void = {}
    /// A followed site's posts from its own feed, when WordPress.com has none for it. Hooked to `SubscriptionStore`.
    var sitePosts: (_ id: Int, _ isFeed: Bool) async -> [ReaderPost]? = { _, _ in nil }

    /// After a follow or unfollow: names and icons again, and the feeds that list followed sites.
    func followsChanged() {
        cache[.blogs] = nil
        cache[.p2s] = nil
        Task {
            await loadSubscriptions()
            if feed == .blogs || feed == .p2s { await refresh() }
        }
    }

    func loadMore() async {
        let feed = self.feed
        guard !isLoading, feed != .sites, let current = cache[feed], !current.done else { return }
        isLoading = true
        defer { isLoading = false }
        guard let next = try? await fetch(feed, before: current.before) else { return }
        let merged = Self.oneCopyEach(current.posts + next.posts)
        cache[feed] = Page(posts: merged, before: next.before, done: next.done, at: current.at)
        if self.feed == feed { posts = merged }
        if feed == .saved { saved = merged; persist() }
    }

    /// `before` is where the next page starts: a date, or for Saved, the server's page handle.
    private func fetch(_ feed: Feed, before: String?) async throws -> Page {
        struct Response: Decodable { let posts: [ReaderPost]; let next_page_handle: String? }
        let escaped = before.map { $0.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? $0 }

        func get(_ path: String, paging key: String = "before") async throws -> Response {
            let data = try await store.request("\(path)\(escaped.map { "&\(key)=\($0)" } ?? "")", version: "v1.2")
            return try JSONDecoder().decode(Response.self, from: data)
        }

        switch feed {
        case .saved:
            // Newest save first. The last page has no handle; don't page on by date.
            let r = try await get("read/saved?number=40", paging: "page_handle")
            return Page(posts: r.posts, before: r.next_page_handle, done: r.next_page_handle == nil)
        case .sites:
            return Page(posts: [], before: nil, done: true)
        case .blogs, .p2s, .site:
            let path = switch feed {
            case .blogs: "read/following?number=20"
            case .p2s: "read/a8c?number=20"
            case .site(let id, let isFeed): Self.streamPath(id, isFeed: isFeed, number: 20)
            case .saved, .sites: ""
            }
            // A site WordPress.com can't read (its API is off) or hasn't yet: read its own feed instead.
            if case .site(let id, let isFeed) = feed, before == nil {
                var posts: [ReaderPost] = []
                var failure: Error?
                do { posts = try await get(path).posts } catch { failure = error }
                if !posts.isEmpty { return Page(posts: posts, before: posts.last?.date, done: false) }
                if let direct = await sitePosts(id, isFeed), !direct.isEmpty { return Page(posts: direct, before: nil, done: true) }
                if let failure { throw failure } // WordPress.com's error, since there's nothing else to show
                return Page(posts: [], before: nil, done: true)
            }
            let posts = try await get(path).posts
            return Page(posts: posts, before: posts.last?.date, done: posts.isEmpty)
        }
    }

    /// One row per story. A post x-posted to several P2s you follow shows up once per P2, plus the
    /// original: keep the first (newest) spot, and show the original there once we've seen it.
    private static func oneCopyEach(_ posts: [ReaderPost]) -> [ReaderPost] {
        func keys(_ p: ReaderPost) -> [String] {
            if p.isXPost { return [p.xpostOrigin.map { "\($0.site)-\($0.post)" }, p.originalURL].compactMap { $0 } }
            return ["\(p.site_ID)-\(p.postID)", p.URL].compactMap { $0 }
        }
        var out: [ReaderPost] = []
        var slot: [String: Int] = [:]
        for post in posts {
            let ks = keys(post)
            if let i = ks.lazy.compactMap({ slot[$0] }).first {
                if out[i].isXPost && !post.isXPost { out[i] = post }
                for k in ks { slot[k] = i }
                continue
            }
            for k in ks { slot[k] = out.count }
            out.append(post)
        }
        return out
    }

    private static func streamPath(_ id: Int, isFeed: Bool, number: Int) -> String {
        isFeed ? "read/feed/\(id)/posts?number=\(number)" : "read/sites/\(id)/posts?number=\(number)"
    }

    func loadSubscriptions() async {
        struct Sub: Decodable {
            let blog_ID: String; let name: String?; let site_icon: String?; let is_wpforteams_site: Bool?
        }
        struct Response: Decodable { let subscriptions: [Sub] }
        let account = p2Access.account
        guard let data = try? await store.request("read/following/mine?number=200", version: "v1.2"),
              let res = try? JSONDecoder().decode(Response.self, from: data),
              account == p2Access.account else { return } // signed out meanwhile: not this account's sites
        var map: [Int: ReaderSite] = [:]
        for s in res.subscriptions {
            guard let id = Int(s.blog_ID) else { continue }
            map[id] = ReaderSite(id: id, name: s.name ?? "", icon: s.site_icon, isP2: s.is_wpforteams_site ?? false)
        }
        sites = map
        await checkP2s(since: account)
    }

    /// Whether there's an Automattic tab: from the followed sites, or WordPress.com's Automattic feed.
    private func checkP2s(since account: Int? = nil) async {
        if let answer = await p2Access.check(followsP2: sites.values.contains(where: \.isP2), since: account) {
            p2sChanged(answer)
        }
    }

    private func p2sChanged(_ answer: Bool) {
        guard answer != hasP2s else { return }
        hasP2s = answer
        guard !answer else { return }
        if previousFeed == .p2s { previousFeed = .blogs }
        if feed == .p2s { show(.blogs) }
    }

    /// Signed out: the next account's sites and P2s are looked up again.
    func signedOut() {
        p2Access.reset()
        hasP2s = false
        sites = [:]
        cache[.p2s] = nil
        if previousFeed == .p2s { previousFeed = .blogs }
        if feed == .p2s { feed = .blogs; posts = cache[.blogs]?.posts ?? [] }
    }

    func siteName(_ id: Int) -> String {
        sites[id]?.name ?? visited[id]?.name
            ?? posts.first { $0.site_ID == id }?.site_name ?? "Site"
    }

    func icon(for post: ReaderPost) -> String? {
        if let img = post.site_icon?.img, !img.isEmpty { return img }
        return sites[post.site_ID]?.icon ?? visited[post.site_ID]?.icon
    }

    func icon(forSite id: Int) -> String? { sites[id]?.icon ?? extraIcons[id] ?? visited[id]?.icon }

    /// Sites opened by name that we don't follow, so the site header has a name and icon right away.
    @Published private(set) var visited: [Int: ReaderSite] = [:]
    func remember(_ site: ReaderSite) { visited[site.id] = site }

    /// Fetches a site's icon once. Private P2s you can't access just keep the letter placeholder.
    func loadIcon(forSite id: Int) async {
        guard sites[id]?.icon == nil, extraIcons[id] == nil, !iconLookups.contains(id) else { return }
        iconLookups.insert(id)
        struct Site: Decodable { struct Icon: Decodable { let img: String? }; let icon: Icon? }
        guard let data = try? await store.request("sites/\(id)?fields=icon"),
              let img = (try? JSONDecoder().decode(Site.self, from: data))?.icon?.img else { return }
        extraIcons[id] = img
    }

    // MARK: Seen

    /// What you've read here since the feed loaded, over the feed's own `is_seen`.
    @Published private(set) var seenNow: [String: Bool] = [:]

    /// Unknown counts as seen, so feeds without the field (Saved, single sites) show no dots.
    func isSeen(_ post: ReaderPost) -> Bool { seenNow[post.id] ?? post.is_seen ?? true }

    /// Marks it read (or unread again) here and on WordPress.com, the same list the web Reader keeps.
    func setSeen(_ post: ReaderPost, _ seen: Bool) {
        guard isSeen(post) != seen else { return }
        seenNow[post.id] = seen
        if post.fromSiteFeed { return } // WordPress.com doesn't have it
        let action = seen ? "new" : "delete"
        // WordPress.com only takes its own app names as the source; Dispatch is a Reader, like the web one.
        let (path, body): (String, [String: Any]) = post.isExternal
            ? ("seen-posts/seen/\(action)", ["feed_id": post.feed_ID ?? post.site_ID, "feed_item_ids": [post.feed_item_ID ?? post.postID], "source": "reader-web"])
            : ("seen-posts/seen/blog/\(action)", ["blog_id": post.site_ID, "post_ids": [post.postID], "source": "reader-web"])
        Task {
            do {
                let data = try JSONSerialization.data(withJSONObject: body)
                _ = try await store.request(path, version: "wpcom/v2", method: "POST", body: data)
            } catch {
                seenNow[post.id] = !seen // put it back, and say why it went back
                self.error = (seen ? "Couldn’t mark it as read. " : "Couldn’t mark it as unread. ") + friendly(error)
            }
        }
    }

    // MARK: Views

    /// View counts the feeds leave out (P2s, Saved): from the post's stats, which WordPress.com
    /// shares with anyone who can read the post. Nil means we looked and there's none to show.
    @Published private(set) var viewCounts: [String: Int?] = [:]

    /// "19K": the feed's own figure, or the one looked up for it.
    func views(_ post: ReaderPost) -> String? {
        if let v = post.views { return v }
        guard let n = viewCounts[post.id] ?? nil, n > 0 else { return nil }
        return n.formatted(.number.notation(.compactName))
    }

    func loadViews(_ post: ReaderPost) async {
        guard post.views == nil, !post.isExternal, viewCounts[post.id] == nil else { return }
        viewCounts[post.id] = .some(nil) // asked; don't ask again
        struct Stats: Decodable { let views: Int? }
        guard let data = try? await store.request("sites/\(post.site_ID)/stats/post/\(post.postID)?fields=views"),
              let views = (try? JSONDecoder().decode(Stats.self, from: data))?.views else { return }
        viewCounts[post.id] = views
    }

    // MARK: Comments

    private var commentCache: [String: [PostComment]] = [:]
    /// Unsent comments by thread ("site-post"), so moving to another post doesn't lose one.
    var drafts: [String: String] = [:]
    /// The comment an unsent reply answers, by thread, kept with its draft: the drawer is made anew when
    /// the reader pane moves between the panel and a window, and a reply must stay a reply.
    var replyTargets: [String: PostComment] = [:]

    /// Comments in thread order (each reply right after its parent), with depth for indenting.
    /// `fresh` skips the cache: threads keep growing, and a cached one is only a quick first look.
    func comments(site: Int, post: Int, fresh: Bool = false) async -> [PostComment] {
        let key = "\(site)-\(post)"
        if !fresh, let cached = commentCache[key] { return cached }
        struct Response: Decodable { let comments: [PostComment]; let found: Int? }
        // 100 a page, oldest first, up to 500.
        var flat: [PostComment] = []
        while flat.count < 500 {
            guard let data = try? await store.request(
                    "sites/\(site)/posts/\(post)/replies?number=100&offset=\(flat.count)&order=ASC&fields=ID,author,date,content,parent,like_count,i_like"),
                  let page = try? JSONDecoder().decode(Response.self, from: data) else { break }
            flat += page.comments
            if page.comments.isEmpty || flat.count >= (page.found ?? 0) { break }
        }
        guard !flat.isEmpty || commentCache[key] == nil else { return commentCache[key] ?? [] } // offline: keep what we had

        let children = Dictionary(grouping: flat.filter { $0.parentID != nil }, by: { $0.parentID! })
        let known = Set(flat.map(\.id))
        var ordered: [PostComment] = []
        func walk(_ c: PostComment, _ depth: Int) {
            var c = c
            c.depth = depth
            ordered.append(c)
            for child in children[c.id] ?? [] { walk(child, depth + 1) }
        }
        for root in flat where root.parentID.map({ !known.contains($0) }) ?? true { walk(root, 0) }
        commentCache[key] = ordered
        return ordered
    }

    func cachedComments(site: Int, post: Int) -> [PostComment]? { commentCache["\(site)-\(post)"] }

    /// The drawer edits its own copy of a thread (likes, new comments); this keeps the cache in step.
    func storeComments(_ comments: [PostComment], site: Int, post: Int) {
        commentCache["\(site)-\(post)"] = comments
    }

    /// Likes or unlikes a comment. Returns WordPress.com's count afterwards.
    func setLike(_ like: Bool, comment: Int, site: Int) async throws -> (iLike: Bool, count: Int) {
        struct Response: Decodable { let i_like: Bool; let like_count: Int }
        let path = "sites/\(site)/comments/\(comment)/likes/" + (like ? "new" : "mine/delete")
        let r = try JSONDecoder().decode(Response.self, from: try await store.request(path, method: "POST"))
        return (r.i_like, r.like_count)
    }

    /// Comments on the post, or replies to `parent`. Returns the new comment.
    func postComment(_ text: String, site: Int, post: Int, replyingTo parent: Int?) async throws -> PostComment {
        let path = parent.map { "sites/\(site)/comments/\($0)/replies/new" } ?? "sites/\(site)/posts/\(post)/replies/new"
        let body = try JSONEncoder().encode(["content": text])
        return try JSONDecoder().decode(PostComment.self, from: try await store.request(path, method: "POST", body: body))
    }

    // MARK: Hovercards
    // People come from Gravatar's public profiles (the hash is in every avatar URL), sites from the Reader.

    struct Profile: Decodable {
        let display_name: String?
        let description: String?
        let location: String?
        let job_title: String?
        let company: String?
        let pronouns: String?
        let profile_url: String?
    }
    struct SiteInfo: Decodable {
        struct Icon: Decodable { let img: String? }
        let name: String?
        let description: String?
        let URL: String?
        let subscribers_count: Int?
        let post_count: Int?
        let icon: Icon?
    }
    /// A stored nil means we looked and there's nothing public (private profile, private P2).
    private var profiles: [String: Profile?] = [:]
    private var siteInfos: [Int: SiteInfo?] = [:]

    func profile(hash: String) async -> Profile? {
        if let known = profiles[hash] { return known }
        let url = Foundation.URL(string: "https://api.gravatar.com/v3/profiles/\(hash)?source=hovercard")!
        let found = (try? await URLSession.shared.data(from: url)).flatMap { data, response in
            (response as? HTTPURLResponse)?.statusCode == 200 ? try? JSONDecoder().decode(Profile.self, from: data) : nil
        }
        profiles[hash] = found
        return found
    }

    func siteInfo(_ id: Int) async -> SiteInfo? {
        if let known = siteInfos[id] { return known }
        // An error body decodes too (every field is optional), so a site needs at least a name.
        let found = (try? await store.request("read/sites/\(id)"))
            .flatMap { try? JSONDecoder().decode(SiteInfo.self, from: $0) }
            .flatMap { $0.name == nil ? nil : $0 }
        siteInfos[id] = found
        return found
    }

    /// One post as the Reader sees it, for a notification's post: so it can be liked and saved like any
    /// Reader post. Kept once found.
    private var postsByID: [String: ReaderPost] = [:]
    func post(site: Int, post: Int) async -> ReaderPost? {
        let key = "\(site)-\(post)"
        if let known = postsByID[key] { return known }
        let found = (try? await store.request("read/sites/\(site)/posts/\(post)"))
            .flatMap { try? JSONDecoder().decode(ReaderPost.self, from: $0) }
        postsByID[key] = found
        return found
    }

    // MARK: Likes
    // Real WordPress.com post likes. X-posts like the original post, not the snippet.

    struct LikeState { var liked: Bool; var count: Int }
    /// What we've learned since the feed loaded (toggles, x-post originals), keyed by "site-post".
    @Published private(set) var likes: [String: LikeState] = [:]

    private func likeTarget(_ post: ReaderPost) -> (site: Int, post: Int)? {
        if let origin = post.xpostOrigin { return origin }
        return post.isExternal ? nil : (post.site_ID, post.postID)
    }

    func canLike(_ post: ReaderPost) -> Bool { likeTarget(post) != nil }

    /// Nil while an x-post's original hasn't been looked up yet.
    func likeState(_ post: ReaderPost) -> LikeState? {
        guard let t = likeTarget(post) else { return nil }
        if let known = likes["\(t.site)-\(t.post)"] { return known }
        return post.isXPost ? nil : LikeState(liked: post.i_like ?? false, count: post.like_count ?? 0)
    }

    /// X-posts carry the snippet's likes, so fetch the original's.
    func loadLikeState(for post: ReaderPost) async {
        guard post.isXPost, let t = likeTarget(post), likes["\(t.site)-\(t.post)"] == nil else { return }
        struct Response: Decodable { let like_count: Int?; let i_like: Bool? }
        guard let data = try? await store.request("sites/\(t.site)/posts/\(t.post)?fields=like_count,i_like"),
              let r = try? JSONDecoder().decode(Response.self, from: data) else { return }
        likes["\(t.site)-\(t.post)"] = LikeState(liked: r.i_like ?? false, count: r.like_count ?? 0)
    }

    /// Flips the like right away, then settles on WordPress.com's answer (or flips back).
    func toggleLike(_ post: ReaderPost) async {
        guard let t = likeTarget(post), let before = likeState(post) else { return }
        let session = Telemetry.shared.session
        let key = "\(t.site)-\(t.post)"
        let like = !before.liked
        likes[key] = LikeState(liked: like, count: max(0, before.count + (like ? 1 : -1)))
        struct Response: Decodable { let i_like: Bool; let like_count: Int }
        let path = "sites/\(t.site)/posts/\(t.post)/likes/" + (like ? "new" : "mine/delete")
        do {
            let r = try JSONDecoder().decode(Response.self, from: try await store.request(path, method: "POST"))
            likes[key] = LikeState(liked: r.i_like, count: r.like_count)
            if like { Telemetry.shared.count(.postLiked, session: session) }
        } catch {
            likes[key] = before
            self.error = (like ? "Couldn’t like it. " : "Couldn’t remove your like. ") + friendly(error)
        }
    }

    // MARK: Saves

    // WordPress.com's "Save to read later": `GET rest/v1.2/read/saved` lists the posts, and
    // `wpcom/v2/read/saved/{keys,new,delete}` read and change the set. A post is keyed by blog and
    // post ID, or by feed item ID for RSS; a Jetpack post can be saved under either, so check both.

    struct SaveKey: Hashable {
        var blog: Int?, post: Int?, feedItem: Int?
        var id: String { feedItem.map { "f\($0)" } ?? "b\(blog ?? 0)-\(post ?? 0)" }
        var body: [String: Int] { feedItem.map { ["feed_item_id": $0] } ?? ["blog_id": blog ?? 0, "post_id": post ?? 0] }

        init(blog: Int, post: Int) { self.blog = blog; self.post = post }
        init(feedItem: Int) { self.feedItem = feedItem }
        init?(_ json: [String: Any]) {
            if let f = json["feed_item_id"] as? Int { feedItem = f }
            else if let b = json["blog_id"] as? Int, let p = json["post_id"] as? Int { blog = b; post = p }
            else { return nil }
        }
    }

    /// The key a save is made under. An x-post saves the original, which is what the reader shows.
    private func saveKey(_ post: ReaderPost) -> SaveKey {
        if let origin = post.xpostOrigin { return SaveKey(blog: origin.site, post: origin.post) }
        if post.isExternal { return SaveKey(feedItem: post.feed_item_ID ?? post.postID) }
        return SaveKey(blog: post.site_ID, post: post.postID)
    }

    private func saveKeys(_ post: ReaderPost) -> [SaveKey] {
        [saveKey(post)] + (post.feed_item_ID.map { [SaveKey(feedItem: $0)] } ?? [])
    }

    func isSaved(_ post: ReaderPost) -> Bool {
        guard let savedKeys else { return saved.contains { $0.id == post.id } }
        return saveKeys(post).contains { savedKeys.contains($0.id) }
    }

    /// For the Saved tab's badge.
    var savedCount: Int { savedKeys?.count ?? saved.count }

    /// Flips it here right away, then tells WordPress.com; puts it back if that fails.
    func toggleSave(_ post: ReaderPost) {
        guard !post.fromSiteFeed else {
            error = "Couldn’t save it. WordPress.com can’t read this site right now, so its posts come straight from the site and can’t be saved."
            return
        }
        let wasSaved = isSaved(post)
        let keys = wasSaved ? saveKeys(post).filter { savedKeys?.contains($0.id) ?? true } : [saveKey(post)]
        let before = (saved, savedKeys)
        if wasSaved {
            saved.removeAll { $0.id == post.id || saveKeys($0).contains(where: keys.contains) }
            savedKeys?.subtract(keys.map(\.id))
        } else {
            saved.insert(post, at: 0)
            savedKeys?.insert(keys[0].id)
        }
        cache[.saved] = nil
        if feed == .saved { posts = saved }
        persist()

        let session = Telemetry.shared.session
        Task {
            do {
                for key in keys {
                    let r = try await send(wasSaved ? "delete" : "new", key)
                    // The server may store it under another key (an RSS item that's really a WordPress.com post).
                    if !wasSaved, let stored = (r["key"] as? [String: Any]).flatMap(SaveKey.init), stored != key {
                        savedKeys?.remove(key.id)
                        savedKeys?.insert(stored.id)
                    }
                }
                persist()
                if !wasSaved { Telemetry.shared.count(.postSaved, session: session) }
            } catch {
                (saved, savedKeys) = before
                if feed == .saved { posts = saved }
                persist()
                self.error = (wasSaved ? "Couldn’t remove it from Saved. " : "Couldn’t save it. ") + friendly(error)
            }
        }
    }

    private func send(_ action: String, _ key: SaveKey) async throws -> [String: Any] {
        let body = try JSONSerialization.data(withJSONObject: key.body)
        let data = try await store.request("read/saved/\(action)", version: "wpcom/v2", method: "POST", body: body)
        // The request succeeded; the body only says where it was stored, which is optional.
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
    }

    /// Loads which posts are saved, after uploading this Mac's older, local-only saves the first time.
    private func syncSaves() async {
        if !savesUploaded {
            var failed = false
            for post in saved {
                do { _ = try await send("new", saveKey(post)) }
                catch is APIError {} // deleted, or over the limit: nothing to retry
                catch { failed = true } // offline: try again next time
            }
            if !failed { savesUploaded = true; persist() }
        }
        guard let data = try? await store.request("read/saved/keys", version: "wpcom/v2"),
              let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let keys = json["keys"] as? [[String: Any]] else { return }
        savedKeys = Set(keys.compactMap(SaveKey.init).map(\.id))
        persist()
    }

    // MARK: Reader page

    func page(for post: ReaderPost) async -> String {
        if let cached = pages[post.id] { return cached }
        if post.isXPost {
            let html = await xpostPage(for: post)
            pages[post.id] = html
            return html
        }
        var content = post.content
        if content?.isEmpty ?? true, !post.isExternal,
           let data = try? await store.request("sites/\(post.site_ID)/posts/\(post.postID)?fields=content") {
            struct Full: Decodable { let content: String? }
            content = (try? JSONDecoder().decode(Full.self, from: data))?.content
        }
        let avatar = post.author?.avatar_URL.flatMap { $0.isEmpty ? nil : $0 } ?? icon(for: post)
        let html = ReaderPage.html(
            // A feed WordPress.com has no ID for yet: its name, with no link to a site that can't open.
            eyebrow: post.site_ID == 0 ? post.site_name?.plainText : nil, title: post.title ?? "",
            author: post.author?.name, avatar: avatar, date: post.date, url: post.URL,
            likers: [], content: content ?? "", terms: store.mentionTerms,
            eyebrowHTML: post.site_ID == 0 ? nil : ReaderPage.siteLink(post.site_ID, isFeed: post.isExternal,
                                                                      label: post.site_name ?? siteName(post.site_ID)))
        pages[post.id] = html
        return html
    }

    /// The original post behind an x-post, or the snippet plus a way out if that P2 is off limits.
    private func xpostPage(for post: ReaderPost) async -> String {
        struct Original: Decodable {
            let title: String?; let content: String?; let date: String?; let URL: String?; let author: ReaderPost.Author?
        }
        let source = post.xpostSource
        let from = post.xpostOrigin.map { ReaderPage.siteLink($0.site, label: source.handle) }
            ?? ReaderPage.escape(source.handle)
        let route = "Cross-posted \(from) → \(ReaderPage.siteLink(post.site_ID, label: post.destinationHandle))"

        if let origin = post.xpostOrigin,
           let data = try? await store.request("sites/\(origin.site)/posts/\(origin.post)?fields=title,content,date,URL,author"),
           let original = try? JSONDecoder().decode(Original.self, from: data), original.content != nil {
            return ReaderPage.html(
                eyebrow: nil, title: original.title ?? post.xpostTitle,
                author: original.author?.name, avatar: original.author?.avatar_URL, date: original.date,
                url: original.URL ?? post.originalURL, likers: [], content: original.content ?? "",
                terms: store.mentionTerms, eyebrowHTML: route)
        }

        let link = (post.originalURL ?? post.URL).map {
            " <a href=\"\(ReaderPage.escape($0))\">Open the original in your browser →</a>"
        } ?? ""
        let notice = "<div class=notice><strong>You don’t have access to \(ReaderPage.escape(source.handle)).</strong> "
            + "This is only the cross-post snippet.\(link)</div>"
        return ReaderPage.html(
            eyebrow: nil, title: ReaderPage.escape(post.xpostTitle),
            author: post.author?.name, avatar: post.author?.avatar_URL, date: post.date, url: post.originalURL ?? post.URL,
            likers: [], content: notice + (post.content ?? ""), terms: store.mentionTerms, eyebrowHTML: route)
    }

    func prefetch(_ post: ReaderPost) {
        // Comments too, so the drawer can swap straight to them on j.
        if let t = likeTarget(post), commentCache["\(t.site)-\(t.post)"] == nil {
            Task { _ = await comments(site: t.site, post: t.post) }
        }
        guard pages[post.id] == nil else { return }
        Task { _ = await page(for: post) }
    }

    // MARK: Persistence

    // Older builds also stored `starred` sites here; decoding ignores it. `uploaded` is missing
    // in files from before saves lived on WordPress.com, which is what triggers the upload.
    private struct File: Codable {
        var saved: [ReaderPost] = []
        var keys: [String]?
        var uploaded: Bool?
    }

    private static let fileURL: URL = {
        AppData.directory.appendingPathComponent("reader.json")
    }()

    private static func loadFile() -> File {
        guard let data = try? Data(contentsOf: fileURL) else { return File() }
        return (try? JSONDecoder().decode(File.self, from: data)) ?? File()
    }

    /// Saved posts live on WordPress.com and `syncSaves` reloads them; this file is the offline
    /// copy. A failed write costs only that copy until the next save, so it's dropped.
    private func persist() {
        guard let data = try? JSONEncoder().encode(File(saved: saved, keys: savedKeys.map { Array($0) }, uploaded: savesUploaded)) else { return }
        try? data.write(to: Self.fileURL, options: .atomic)
    }
}

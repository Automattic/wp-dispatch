import CryptoKit
import Foundation

// MARK: - Subscriptions
// The sites you follow on WordPress.com, and following or unfollowing one. The same calls back all
// three ways to manage them (a Following list, a Sites tab, the ⌘N palette); ⋯ → Subscriptions picks one.
//
// - `GET rest/v1.2/read/following/mine`: what you follow, with each site's notify and email settings.
// - `GET rest/v1.1/read/feed?url=`: an address to a feed. Works for any site, WordPress or not. A feed it
//   hasn't read yet has an empty `feed_ID` but a `subscribe_URL`, which can still be followed.
// - `GET rest/v1.1/read/feed?q=`: by name. Finds WordPress.com sites well and other sites badly
//   (it doesn't find Daring Fireball), so the address is the main way in.
// - `GET rest/v1.1/read/feed/{id}`: a feed's name, description, followers and whether you follow it.
// - `POST rest/v1.1/read/following/mine/new` (`url`) and `…/delete` (`sub_id`, or `url`).
// - Notify and email settings are what WordPress.com's own Reader calls (not in the public reference),
//   and only exist for WordPress.com sites: `wpcom/v2/read/sites/{blog}/notification-subscriptions/…`,
//   `rest/v1.2/read/site/{blog}/post_email_subscriptions/…` and `…/comment_email_subscriptions/…`.

/// A site or feed you follow.
struct Subscription: Identifiable, Hashable, Decodable {
    /// WordPress.com's email delivery choices for new posts.
    enum Frequency: String, CaseIterable { case instantly, daily, weekly
        var title: String {
            switch self { case .instantly: "Right Away"; case .daily: "Once a Day"; case .weekly: "Once a Week" }
        }
    }

    var subID: Int?
    var blogID: Int?
    var feedID: Int?
    var name: String
    /// What you subscribed to: the feed's address for RSS, the site's for WordPress.com.
    var url: String
    var icon: String?
    var isP2 = false
    var isRSS = false
    var lastUpdated: Date?
    var unseen = 0
    var notifyPosts = false
    var emailPosts = false
    var emailFrequency: Frequency?
    var emailComments = false

    var id: String { blogID.map { "b\($0)" } ?? feedID.map { "f\($0)" } ?? url }
    /// "daringfireball.net": the address without its scheme, www or feed path.
    var host: String { Subscription.host(url) }
    /// Notify and email settings belong to WordPress.com sites; RSS feeds have none.
    var hasSettings: Bool { blogID != nil }
    /// Where its posts live in the Reader: the site, or the feed for RSS.
    var readerFeed: ReaderStore.Feed? {
        if let blogID { return .site(blogID, isFeed: false) }
        return feedID.map { .site($0, isFeed: true) }
    }

    private enum Keys: String, CodingKey {
        case ID, blog_ID, feed_ID, name, URL, site_icon, is_wpforteams_site, is_rss, last_updated, unseen_count, delivery_methods
    }
    private struct Delivery: Decodable {
        struct Email: Decodable { let send_posts: Bool?; let send_comments: Bool?; let post_delivery_frequency: String? }
        struct Notify: Decodable { let send_posts: Bool? }
        let email: Email?
        let notification: Notify?
    }

    init(subID: Int? = nil, blogID: Int? = nil, feedID: Int? = nil, name: String, url: String, icon: String? = nil) {
        self.subID = subID; self.blogID = blogID; self.feedID = feedID; self.name = name; self.url = url; self.icon = icon
        isRSS = blogID == nil
    }

    // IDs arrive as numbers or strings, "0" or null when there isn't one, and `[]` for no icon.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Keys.self)
        func id(_ k: Keys) -> Int? {
            let n = (try? c.decode(Int.self, forKey: k)) ?? (try? c.decode(String.self, forKey: k)).flatMap { Int($0) }
            return n.flatMap { $0 > 0 ? $0 : nil }
        }
        subID = id(.ID)
        blogID = id(.blog_ID)
        feedID = id(.feed_ID)
        url = (try? c.decode(String.self, forKey: .URL)) ?? ""
        name = ((try? c.decode(String.self, forKey: .name)) ?? "").plainText
        if name.isEmpty { name = Subscription.host(url) }
        icon = (try? c.decode(String.self, forKey: .site_icon)).flatMap { $0.isEmpty ? nil : $0 }
        isP2 = (try? c.decode(Bool.self, forKey: .is_wpforteams_site)) ?? false
        isRSS = (try? c.decode(Bool.self, forKey: .is_rss)) ?? (blogID == nil)
        unseen = (try? c.decode(Int.self, forKey: .unseen_count)) ?? 0
        lastUpdated = Subscription.date((try? c.decode(String.self, forKey: .last_updated))
                                        ?? (try? c.decode(Int.self, forKey: .last_updated)).map(String.init))
        let d = try? c.decode(Delivery.self, forKey: .delivery_methods)
        notifyPosts = d?.notification?.send_posts ?? false
        emailPosts = d?.email?.send_posts ?? false
        emailFrequency = emailPosts ? d?.email?.post_delivery_frequency.flatMap(Frequency.init) ?? .instantly : nil
        emailComments = d?.email?.send_comments ?? false
    }

    /// "1766443200" (seconds) or an ISO 8601 date.
    static func date(_ s: String?) -> Date? {
        guard let s, !s.isEmpty else { return nil }
        if let n = Double(s), n > 0 { return Date(timeIntervalSince1970: n) }
        return ISO8601DateFormatter().date(from: s)
    }

    static func host(_ address: String) -> String {
        let h = URL(string: address)?.host ?? address
        return h.hasPrefix("www.") ? String(h.dropFirst(4)) : h
    }

    static func == (a: Subscription, b: Subscription) -> Bool { a.id == b.id && a.notifyPosts == b.notifyPosts && a.emailPosts == b.emailPosts && a.emailFrequency == b.emailFrequency && a.emailComments == b.emailComments && a.name == b.name && a.icon == b.icon }
    func hash(into h: inout Hasher) { h.combine(id) }
}

/// A site found by its address or by name, before (or after) you follow it.
struct SiteCandidate: Identifiable, Hashable, Codable {
    var feedID: Int?
    var blogID: Int?
    var name: String
    /// The site's own address, for the host line and the browser.
    var siteURL: String
    /// What to send to follow it.
    var followURL: String
    var about: String?
    var followers: Int?
    var icon: String?
    var latest: [ReaderPost] = []
    /// The post Browse leads with for this site: the one WordPress.com's editors picked. Other lists' sites
    /// get their newest post in `BrowseStore.stories` instead.
    var story: BrowseStory?

    var id: String { blogID.map { "b\($0)" } ?? feedID.map { "f\($0)" } ?? followURL }
    var host: String { Subscription.host(siteURL.isEmpty ? followURL : siteURL) }
    var isRSS: Bool { blogID == nil }
    var readerFeed: ReaderStore.Feed? {
        if let blogID { return .site(blogID, isFeed: false) }
        return feedID.map { .site($0, isFeed: true) }
    }
}

/// What you follow, and the calls that change it.
@MainActor
final class SubscriptionStore: ObservableObject {
    typealias Send = (_ path: String, _ version: String, _ method: String, _ body: Data?) async throws -> Data

    @Published private(set) var subs: [Subscription] = []
    @Published private(set) var loaded = false
    @Published private(set) var isLoading = false
    @Published var error: String?
    /// "Following Daring Fireball." with Undo, above the list, after a follow or unfollow.
    struct Banner: Equatable { let message: String; let undo: Undo; static func == (a: Banner, b: Banner) -> Bool { a.message == b.message } }
    enum Undo { case follow(String, name: String), unfollow(Subscription) }
    @Published var banner: Banner?
    /// Icons found for sites that didn't come with one, by host. A stored nil: looked, there's none.
    @Published private(set) var foundIcons: [String: String?] = [:]

    /// After a follow or unfollow, so the Reader's feeds and names catch up.
    var onChange: () -> Void = {}
    private let send: Send
    private var lookups: [String: SiteCandidate?] = [:]
    /// Bumped at sign-out: anything that started for the last account is dropped when it returns.
    private var account = 0
    /// Bumped by every change made here, so a list that was loading meanwhile doesn't overwrite it.
    private var edits = 0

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
        subs = []
        loaded = false
        error = nil
        banner = nil
        lookups = [:]
    }

    var blogs: [Subscription] { subs.filter { !$0.isP2 } }
    var p2s: [Subscription] { subs.filter(\.isP2) }
    /// Newest post first, for the Sites tab.
    var byNewest: [Subscription] { subs.sorted { ($0.lastUpdated ?? .distantPast) > ($1.lastUpdated ?? .distantPast) } }

    func subscription(for c: SiteCandidate) -> Subscription? {
        // IDs first: an address match must never win over another subscription's ID match.
        subs.first { s in (c.blogID != nil && s.blogID == c.blogID) || (c.feedID != nil && s.feedID == c.feedID) }
        ?? subs.first { s in
            Self.sameAddress(s.url, c.followURL)
                // Found by its feed before WordPress.com had IDs for it; the list may keep the site's address.
                || (c.blogID == nil && c.feedID == nil && !c.siteURL.isEmpty && Self.isMainFeed(c.followURL)
                    && Self.sameAddress(s.url, c.siteURL))
        }
    }

    // MARK: Reading

    /// Every page of what you follow (200 a page, up to 2,000). True only when the whole list came back
    /// and was shown: a failed or partial answer, or one overtaken by a change or a sign-out, is false.
    @discardableResult
    func load() async -> Bool {
        struct Response: Decodable { let subscriptions: [Subscription]; let total_subscriptions: Int? }
        let (account, edits) = (self.account, self.edits)
        isLoading = true
        defer { isLoading = false }
        var all: [Subscription] = []
        var complete = false
        do {
            for page in 1...10 {
                let data = try await send("read/following/mine?number=200&page=\(page)", "v1.2", "GET", nil)
                let r = try JSONDecoder().decode(Response.self, from: data) // no list at all is an error, not none
                all += r.subscriptions
                if r.subscriptions.count < 200 || all.count >= (r.total_subscriptions ?? .max) { complete = true; break }
            }
        } catch {
            if account == self.account, !loaded { self.error = friendly(error) }
            return false
        }
        guard account == self.account, edits == self.edits else { return false }
        subs = all.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        loaded = true
        error = nil
        return complete
    }

    /// Whether what's typed is an address rather than a name: it has a dot and no spaces.
    nonisolated static func looksLikeAddress(_ text: String) -> Bool {
        let t = text.trimmingCharacters(in: .whitespaces)
        return !t.contains(" ") && t.contains(".") && t.count > 3 && !t.hasSuffix(".")
    }

    /// "daringfireball.net" → "https://daringfireball.net".
    nonisolated static func normalize(_ address: String) -> String {
        let t = address.trimmingCharacters(in: .whitespacesAndNewlines)
        return t.lowercased().hasPrefix("http://") || t.lowercased().hasPrefix("https://") ? t : "https://\(t)"
    }

    /// The site behind an address: its feed, its card, and its latest posts. Nil if it has no feed.
    func lookup(_ address: String) async -> SiteCandidate? {
        let url = Self.normalize(address)
        if let known = lookups[url] { return known }
        struct Found: Decodable {
            struct F: Decodable { let feed_ID: String?; let subscribe_URL: String?
                init(from d: Decoder) throws {
                    let c = try d.container(keyedBy: CodingKeys.self)
                    feed_ID = (try? c.decode(String.self, forKey: .feed_ID)) ?? (try? c.decode(Int.self, forKey: .feed_ID)).map(String.init)
                    subscribe_URL = try? c.decode(String.self, forKey: .subscribe_URL)
                }
                enum CodingKeys: String, CodingKey { case feed_ID, subscribe_URL }
            }
            let feeds: [F]?
        }
        let query = url.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? url
        let account = self.account
        // Offline or cancelled isn't an answer: only remember "no feed" when WordPress.com said so.
        guard let data = try? await send("read/feed?url=\(query)", "v1.1", "GET", nil),
              !Task.isCancelled, account == self.account else { return nil }
        guard let first = (try? JSONDecoder().decode(Found.self, from: data))?.feeds?.first else {
            lookups[url] = .some(nil)
            return nil
        }
        guard let feedID = first.feed_ID.flatMap(Int.init), feedID > 0 else {
            // A real feed WordPress.com hasn't read yet (or a site whose own API is off, like a broken
            // Jetpack connection): no feed ID, but a feed address. Its Reader follows that address, and
            // WordPress.com makes the feed then. Addresses with no feed are `no_such_feed`, not this.
            guard let feedURL = first.subscribe_URL, !feedURL.isEmpty else {
                lookups[url] = .some(nil)
                return nil
            }
            var c = SiteCandidate(name: Subscription.host(feedURL), siteURL: Self.siteRoot(feedURL) ?? url, followURL: feedURL)
            c.latest = await latest(c)
            if let name = c.latest.first?.site_name?.plainText, !name.isEmpty { c.name = name }
            if account == self.account { lookups[url] = c }
            return c
        }
        var c = await feed(feedID) ?? SiteCandidate(feedID: feedID, name: Subscription.host(url), siteURL: url,
                                                     followURL: first.subscribe_URL ?? url)
        if c.followURL.isEmpty { c.followURL = first.subscribe_URL ?? url }
        c.latest = await latest(c)
        if account == self.account { lookups[url] = c }
        return c
    }

    /// "https://thedeaddrop.blog/feed/" → "https://thedeaddrop.blog/".
    nonisolated static func siteRoot(_ address: String) -> String? {
        guard let u = URL(string: address), let scheme = u.scheme, let host = u.host else { return nil }
        return "\(scheme)://\(host)/"
    }

    /// The same address however it's written: "https://Site.blog/feed/" and "http://www.site.blog/feed" match.
    /// Only the scheme and host are case-blind; the path and query are kept as written.
    nonisolated static func sameAddress(_ a: String, _ b: String) -> Bool {
        func key(_ s: String) -> String {
            var t = s.trimmingCharacters(in: .whitespaces)
            if let r = t.range(of: "://") { t = String(t[r.upperBound...]) }
            let end = t.firstIndex { $0 == "/" || $0 == "?" || $0 == "#" } ?? t.endIndex
            var host = t[..<end].lowercased()
            if host.hasPrefix("www.") { host = String(host.dropFirst(4)) }
            var rest = String(t[end...])
            while rest.hasSuffix("/") { rest.removeLast() }
            return host + rest
        }
        return key(a) == key(b)
    }

    /// A feed's card: name, address, description, followers, and its image when WordPress.com has one.
    func feed(_ id: Int) async -> SiteCandidate? {
        struct Feed: Decodable {
            let blog_ID: String?; let name: String?; let URL: String?; let feed_URL: String?
            let description: String?; let subscribers_count: Int?; let image: String?
            init(from d: Decoder) throws {
                let c = try d.container(keyedBy: CodingKeys.self)
                blog_ID = (try? c.decode(String.self, forKey: .blog_ID)) ?? (try? c.decode(Int.self, forKey: .blog_ID)).map(String.init)
                name = try? c.decode(String.self, forKey: .name)
                URL = try? c.decode(String.self, forKey: .URL)
                feed_URL = try? c.decode(String.self, forKey: .feed_URL)
                description = try? c.decode(String.self, forKey: .description)
                subscribers_count = try? c.decode(Int.self, forKey: .subscribers_count)
                image = try? c.decode(String.self, forKey: .image)
            }
            enum CodingKeys: String, CodingKey { case blog_ID, name, URL, feed_URL, description, subscribers_count, image }
        }
        guard let data = try? await send("read/feed/\(id)", "v1.1", "GET", nil),
              let f = try? JSONDecoder().decode(Feed.self, from: data), f.name != nil || f.URL != nil else { return nil }
        let blog = f.blog_ID.flatMap(Int.init).flatMap { $0 > 0 ? $0 : nil }
        let site = f.URL ?? f.feed_URL ?? ""
        return SiteCandidate(feedID: id, blogID: blog, name: (f.name ?? "").plainText.isEmpty ? Subscription.host(site) : (f.name ?? "").plainText,
                             siteURL: site, followURL: f.feed_URL ?? site,
                             about: f.description.map(\.plainText).flatMap { $0.isEmpty ? nil : $0 },
                             followers: f.subscribers_count,
                             icon: f.image.map { $0.replacingOccurrences(of: "&amp;", with: "&") })
    }

    /// Its three newest posts.
    func latest(_ c: SiteCandidate, number: Int = 3) async -> [ReaderPost] {
        struct Response: Decodable { let posts: [ReaderPost] }
        let path = c.blogID.map { "read/sites/\($0)/posts?number=\(number)" }
            ?? c.feedID.map { "read/feed/\($0)/posts?number=\(number)" }
        if let path, let data = try? await send(path, "v1.2", "GET", nil),
           let posts = (try? JSONDecoder().decode(Response.self, from: data))?.posts, !posts.isEmpty {
            return posts
        }
        // WordPress.com has none: its API for the site is off, or it hasn't read the feed yet.
        let address = c.followURL.isEmpty ? c.siteURL : c.followURL
        return await readFeed(SiteFeed.Source(address: address, feedID: c.feedID ?? 0, name: c.name == c.host ? nil : c.name,
                                              icon: icon(c.icon, host: c.host)), number)
    }

    /// A followed site's posts from its own feed, for the Reader's "Show only" when WordPress.com has none.
    func sitePosts(_ id: Int, isFeed: Bool) async -> [ReaderPost]? {
        guard let sub = subs.first(where: { isFeed ? $0.feedID == id : $0.blogID == id }) else { return nil }
        return await readFeed(SiteFeed.Source(address: sub.url, feedID: sub.feedID ?? 0, name: sub.name == sub.host ? nil : sub.name,
                                              icon: icon(sub.icon, host: sub.host)), 20)
    }

    /// Reads a site's own feed. Swapped out in tests, which never touch the network.
    var readFeed: (_ source: SiteFeed.Source, _ number: Int) async -> [ReaderPost] = { await SiteFeed.posts($0, number: $1) }

    /// "https://site.blog/feed/": a WordPress site's main feed, which stands for the site itself.
    nonisolated static func isMainFeed(_ address: String) -> Bool {
        // With a query it's some other feed ("/?feed=comments-rss2").
        guard let u = URLComponents(string: address), u.query == nil else { return false }
        return ["", "/", "/feed", "/feed/"].contains(u.path.lowercased())
    }

    /// Sites on WordPress.com by name (WordPress.com's own search; it rarely finds other sites).
    func search(_ words: String) async -> [SiteCandidate] {
        struct Response: Decodable {
            struct F: Decodable {
                let URL: String?; let subscribe_URL: String?; let blog_ID: String?; let title: String?
                let feed_ID: Int?; let subscribers_count: Int?
                init(from d: Decoder) throws {
                    let c = try d.container(keyedBy: CodingKeys.self)
                    URL = try? c.decode(String.self, forKey: .URL)
                    subscribe_URL = try? c.decode(String.self, forKey: .subscribe_URL)
                    blog_ID = (try? c.decode(String.self, forKey: .blog_ID)) ?? (try? c.decode(Int.self, forKey: .blog_ID)).map(String.init)
                    title = try? c.decode(String.self, forKey: .title)
                    feed_ID = (try? c.decode(Int.self, forKey: .feed_ID)) ?? (try? c.decode(String.self, forKey: .feed_ID)).flatMap(Int.init)
                    subscribers_count = try? c.decode(Int.self, forKey: .subscribers_count)
                }
                enum CodingKeys: String, CodingKey { case URL, subscribe_URL, blog_ID, title, feed_ID, subscribers_count }
            }
            let feeds: [F]?
        }
        let q = words.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty, let encoded = q.addingPercentEncoding(withAllowedCharacters: .alphanumerics),
              let data = try? await send("read/feed?q=\(encoded)&number=8", "v1.1", "GET", nil),
              let r = try? JSONDecoder().decode(Response.self, from: data) else { return [] }
        // A feed ID is what makes a result followable and previewable; staging copies have none.
        return (r.feeds ?? []).compactMap { f in
            guard f.feed_ID != nil, let site = f.URL ?? f.subscribe_URL else { return nil }
            return SiteCandidate(feedID: f.feed_ID, blogID: f.blog_ID.flatMap(Int.init).flatMap { $0 > 0 ? $0 : nil },
                                 name: (f.title ?? "").plainText.isEmpty ? Subscription.host(site) : (f.title ?? "").plainText,
                                 siteURL: site, followURL: f.subscribe_URL ?? site, followers: f.subscribers_count)
        }.prefix(6).map { $0 }
    }

    // MARK: Following

    /// Follows it, adds it to the list, and offers Undo. `from` is where, for the usage counts:
    /// `browse`, `site_page` or `following_list`.
    @discardableResult
    func follow(_ c: SiteCandidate, from: String) async throws -> Subscription {
        var sub = try await follow(url: c.followURL, fallback: Subscription(blogID: c.blogID, feedID: c.feedID, name: c.name,
                                                                            url: c.followURL, icon: c.icon))
        // Followed by its feed address alone: the reload follow(url:) waited for has its IDs.
        if sub.blogID == nil, sub.feedID == nil, let found = subscription(for: c) { sub = found }
        Telemetry.shared.count(.siteFollowed, from)
        banner = Banner(message: "Following \(sub.name). New posts show up in Following.", undo: .unfollow(sub))
        return sub
    }

    private func follow(url: String, fallback: Subscription) async throws -> Subscription {
        struct Response: Decodable { let subscribed: Bool?; let subscription: Subscription? }
        let account = self.account
        let body = try JSONSerialization.data(withJSONObject: ["url": url])
        let data = try await send("read/following/mine/new", "v1.1", "POST", body)
        guard account == self.account else { throw CancellationError() } // signed out meanwhile
        let r = try JSONDecoder().decode(Response.self, from: data)
        guard r.subscribed == true else { throw APIError(message: "WordPress.com didn’t follow it.") }
        var sub = r.subscription ?? fallback
        if sub.name.isEmpty || sub.name == sub.host { sub.name = fallback.name }
        if sub.icon == nil { sub.icon = fallback.icon }
        if sub.blogID == nil { sub.blogID = fallback.blogID }
        if sub.feedID == nil { sub.feedID = fallback.feedID }
        edits += 1
        subs.removeAll { $0.id == sub.id }
        subs.append(sub)
        subs.sort { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        lookups = [:]
        onChange()
        // Settings and IDs as WordPress.com stored them. Without IDs there's no way to open it yet, so wait.
        if sub.blogID == nil, sub.feedID == nil { _ = await load() } else { Task { await load() } }
        return sub
    }

    /// Takes it off the list right away; puts it back and says why if WordPress.com says no.
    /// `from` is where, for the usage counts; nil for an Undo, which isn't counted.
    func unfollow(_ sub: Subscription, from: String?) async {
        let account = self.account
        edits += 1
        subs.removeAll { $0.id == sub.id }
        do {
            let fields: [String: Any] = sub.subID.map { ["sub_id": $0] } ?? ["url": sub.url]
            let data = try await send("read/following/mine/delete", "v1.1", "POST", try JSONSerialization.data(withJSONObject: fields))
            struct Response: Decodable { let subscribed: Bool? }
            guard (try? JSONDecoder().decode(Response.self, from: data))?.subscribed == false else {
                throw APIError(message: "WordPress.com didn’t unfollow it.")
            }
            guard account == self.account else { return }
            if let from { Telemetry.shared.count(.siteUnfollowed, from) }
            lookups = [:]
            banner = Banner(message: "Unfollowed \(sub.name).", undo: .follow(sub.url, name: sub.name))
            onChange()
        } catch {
            guard account == self.account else { return }
            // Put back only this one: other follows and unfollows may have finished meanwhile.
            if !subs.contains(where: { $0.id == sub.id }) {
                subs.append(sub)
                subs.sort { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
            }
            self.error = "Couldn’t unfollow \(sub.name). " + friendly(error)
        }
    }

    func undo(_ banner: Banner) async {
        self.banner = nil
        switch banner.undo {
        case .unfollow(let sub):
            await unfollow(subs.first { $0.id == sub.id } ?? sub, from: nil)
            self.banner = nil
        case .follow(let url, let name):
            do { _ = try await follow(url: url, fallback: Subscription(name: name, url: url)) }
            catch { self.error = "Couldn’t follow \(name) again. " + friendly(error) }
        }
    }

    // MARK: Settings (WordPress.com sites only)

    /// Mac and WordPress.com notifications for each new post.
    func setNotify(_ sub: Subscription, _ on: Bool) async {
        guard let blog = sub.blogID else { return }
        await change(sub, { $0.notifyPosts = on }, undo: { [old = sub.notifyPosts] in $0.notifyPosts = old }, what: on ? "turn on notifications" : "turn off notifications") {
            _ = try await self.send("read/sites/\(blog)/notification-subscriptions/\(on ? "new" : "delete")", "wpcom/v2", "POST", Data("{}".utf8))
        }
    }

    /// Emails for new posts: nil turns them off.
    func setEmailPosts(_ sub: Subscription, _ frequency: Subscription.Frequency?) async {
        guard let blog = sub.blogID else { return }
        let action = frequency == nil ? "delete" : (sub.emailPosts ? "update" : "new")
        let body = frequency.map { ["delivery_frequency": $0.rawValue] } ?? [:]
        await change(sub, { $0.emailPosts = frequency != nil; $0.emailFrequency = frequency },
                     undo: { [posts = sub.emailPosts, f = sub.emailFrequency] in $0.emailPosts = posts; $0.emailFrequency = f }, what: "change post emails") {
            _ = try await self.send("read/site/\(blog)/post_email_subscriptions/\(action)", "v1.2", "POST",
                                    try JSONSerialization.data(withJSONObject: body))
        }
    }

    func setEmailComments(_ sub: Subscription, _ on: Bool) async {
        guard let blog = sub.blogID else { return }
        await change(sub, { $0.emailComments = on }, undo: { [old = sub.emailComments] in $0.emailComments = old }, what: "change comment emails") {
            _ = try await self.send("read/site/\(blog)/comment_email_subscriptions/\(on ? "new" : "delete")", "v1.2", "POST", Data("{}".utf8))
        }
    }

    /// Shows the change at once and, if the call fails, takes back only that setting.
    private func change(_ sub: Subscription, _ edit: (inout Subscription) -> Void, undo: (inout Subscription) -> Void,
                        what: String, call: () async throws -> Void) async {
        guard let i = subs.firstIndex(where: { $0.id == sub.id }) else { return }
        let account = self.account
        edits += 1
        edit(&subs[i])
        do { try await call() } catch {
            guard account == self.account else { return }
            if let j = subs.firstIndex(where: { $0.id == sub.id }) { undo(&subs[j]) }
            self.error = "Couldn’t \(what) for \(sub.name). " + friendly(error)
        }
    }

    // MARK: Icons
    // The site's own icon first (WordPress.com's site icon, or the feed's image), then the icon the
    // site's page names (apple-touch-icon, icon), then /favicon.ico, then its blavatar. Only when none
    // exists does the row fall back to a letter.

    func icon(_ given: String?, host: String) -> String? {
        if let given, !given.isEmpty, !(URL(string: given).map(IconFinder.isDefault) ?? false) { return given }
        return foundIcons[host] ?? nil
    }

    /// Looks once per host; a second caller waits for the first look to finish.
    func findIcon(host: String, blogID: Int?) async {
        guard !host.isEmpty else { return }
        if let running = iconLookups[host] { return await running.value }
        let look = Task { [weak self] in
            guard let self else { return }
            if let blogID, let img = await self.siteIcon(blogID) { self.foundIcons[host] = img; return }
            self.foundIcons[host] = .some(await IconFinder.find(host: host))
        }
        iconLookups[host] = look
        await look.value
    }
    private var iconLookups: [String: Task<Void, Never>] = [:]

    private func siteIcon(_ blog: Int) async -> String? {
        struct Site: Decodable { struct Icon: Decodable { let img: String? }; let icon: Icon? }
        guard let data = try? await send("sites/\(blog)?fields=icon", "v1.1", "GET", nil) else { return nil }
        return (try? JSONDecoder().decode(Site.self, from: data))?.icon?.img.flatMap { $0.isEmpty ? nil : $0 }
    }
}

/// Finds a site's icon on the site itself.
enum IconFinder {
    /// `<link rel="apple-touch-icon" href=…>` and `<link rel="icon" …>` from a page, biggest first;
    /// SVG and mask icons are skipped (AppKit can't draw every SVG, and mask icons are one colour).
    static func links(in html: String, base: URL) -> [URL] {
        let tags = html.matches(of: #/<link\b[^>]*>/#.ignoresCase()).map { String($0.output) }
        func attr(_ name: String, _ tag: String) -> String? {
            let pattern = "\(name)\\s*=\\s*[\"']([^\"']*)[\"']"
            guard let r = tag.range(of: pattern, options: [.regularExpression, .caseInsensitive]) else { return nil }
            return String(tag[r]).replacingOccurrences(of: pattern, with: "$1", options: [.regularExpression, .caseInsensitive])
        }
        var scored: [(URL, Int)] = []
        for tag in tags {
            guard let rel = attr("rel", tag)?.lowercased(), rel.contains("icon"), !rel.contains("mask"),
                  let href = attr("href", tag), !href.lowercased().hasSuffix(".svg"), !href.lowercased().hasPrefix("data:"),
                  let url = URL(string: href.replacingOccurrences(of: "&amp;", with: "&"), relativeTo: base)?.absoluteURL else { continue }
            let size = attr("sizes", tag).flatMap { Int($0.split(separator: "x").first ?? "") } ?? 0
            let score = (rel.contains("apple-touch-icon") ? 1000 : 0) + size
            scored.append((url, score))
        }
        return scored.sorted { $0.1 > $1.1 }.map(\.0)
    }

    static func find(host: String) async -> String? {
        guard let base = URL(string: "https://\(host)/") else { return nil }
        var candidates: [URL] = []
        if let (data, _) = try? await URLSession.shared.data(from: base) {
            candidates = links(in: String(decoding: data.prefix(200_000), as: UTF8.self), base: base)
        }
        candidates.append(base.appendingPathComponent("favicon.ico"))
        let md5 = Insecure.MD5.hash(data: Data(host.utf8)).map { String(format: "%02x", $0) }.joined()
        candidates.append(URL(string: "https://secure.gravatar.com/blavatar/\(md5)?s=96&d=404")!)
        for url in candidates where !isDefault(url) {
            if await isImage(url) { return url.absoluteString }
        }
        return nil
    }

    /// WordPress.com's own W (`s0.wp.com/i/favicon.ico`, `webclip.png`) stands in for sites without an
    /// icon; it isn't theirs, so they get the letter like any other site without one. Editor's picks send
    /// it through WordPress.com's image proxy (`i0.wp.com/s0.wp.com/i/webclip.png`).
    static func isDefault(_ url: URL) -> Bool {
        guard let host = url.host?.lowercased(), host.hasSuffix(".wp.com") else { return false }
        let path = url.path.lowercased()
        return path.hasPrefix("/i/") || path.range(of: #"^/s\d\.wp\.com/i/"#, options: .regularExpression) != nil
    }

    private static func isImage(_ url: URL) async -> Bool {
        var req = URLRequest(url: url)
        req.timeoutInterval = 8
        guard let (data, response) = try? await URLSession.shared.data(for: req),
              let http = response as? HTTPURLResponse, http.statusCode == 200, data.count > 64,
              !(http.url.map(isDefault) ?? false) else { return false } // /favicon.ico redirects to the W
        let type = http.value(forHTTPHeaderField: "Content-Type")?.lowercased() ?? ""
        return type.hasPrefix("image/") && !type.contains("svg")
    }
}

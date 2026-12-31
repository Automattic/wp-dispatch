import AppKit
import Foundation

struct Note: Decodable, Identifiable {
    struct Range: Decodable {
        let type: String?
        let indices: [Int]?
        let url: String?
    }
    struct Media: Decodable { let url: String? }
    struct Block: Decodable {
        let text: String?
        let ranges: [Range]?
        let media: [Media]?
    }
    struct Meta: Decodable {
        struct IDs: Decodable { let site: Int?; let post: Int?; let comment: Int? }
        let ids: IDs?
    }
    enum Kind { case mention, comment, like, follow, other }

    let id: Int
    let type: String?
    var read: Int?
    let timestamp: String?
    let icon: String?
    let url: String?
    let subject: [Block]?
    let body: [Block]?
    let meta: Meta?

    var isUnread: Bool { (read ?? 1) == 0 }
    var date: Date? { timestamp.flatMap { ISO8601DateFormatter().date(from: $0) } }
    var excerpt: String? { subject?.dropFirst().first?.text?.trimmingCharacters(in: .whitespacesAndNewlines) }

    private var headline: String { subject?.first?.text ?? "" }
    private func span(_ type: String) -> NSRange? {
        guard let r = subject?.first?.ranges?.first(where: { $0.type == type }),
              let i = r.indices, i.count == 2, i[1] <= (headline as NSString).length else { return nil }
        return NSRange(location: i[0], length: i[1] - i[0])
    }

    /// "Jeff Golenski"
    var actor: String? { span("user").map { (headline as NSString).substring(with: $0) } }
    /// "A4A Weekly Product Progress Report…"
    var target: String? { span("post").map { (headline as NSString).substring(with: $0) } }
    /// "mentioned you on" — whatever sits between the actor and the post.
    var action: String {
        let ns = headline as NSString
        let start = span("user").map { $0.location + $0.length } ?? 0
        let end = span("post")?.location ?? ns.length
        guard end >= start else { return headline }
        return ns.substring(with: NSRange(location: start, length: end - start))
            .trimmingCharacters(in: .whitespaces)
    }

    var kind: Kind {
        switch type {
        case "automattcher": return .mention
        case "comment": return action.contains("mention") ? .mention : .comment
        case "like", "comment_like": return .like
        case "follow", "subscriber": return .follow
        default: return .other
        }
    }

    /// People in the body (likers, followers) as (name, avatar).
    var people: [(name: String, avatar: String?)] {
        (body ?? []).compactMap { b in
            guard b.ranges?.first?.type == "user", let name = b.text, b.ranges?.count == 1 else { return nil }
            return (name, b.media?.first?.url)
        }
    }
}

@MainActor
final class Store: ObservableObject {
    @Published var notes: [Note] = []
    @Published var isLoading = false
    @Published var error: String?
    /// When the list last came back from WordPress.com, for the header's "3m".
    @Published private(set) var updatedAt: Date?
    @Published private(set) var token: String? = Demo.isOn ? "demo" : Credentials.get("token")
    /// The signed-in WordPress.com user, from `me`. Banners carry it, so a banner from one account
    /// can never act with another's token. Nil until `me` answers for the current token.
    private(set) var userID: Int?
    /// Why the last Sign Out didn't happen. Its own state, shown on every tab, so a refresh can't clear it.
    @Published private(set) var signOutError: String?
    /// Who's signed in, as Settings shows it: "Shaun Andrews (@shaunandrews)".
    @Published private(set) var account: String?

    /// True when a token we had stopped working (expired or revoked), so setup says "reconnect".
    @Published private(set) var sessionExpired = false

    var unreadCount: Int { notes.filter(\.isUnread).count }
    var isConnected: Bool { token != nil }

    /// Words to highlight in the reader: @username, full name, first name.
    private(set) var mentionTerms: [String] = []
    private var pages: [Int: String] = [:]
    /// Bumped by `clearPages`, so a page that was still being built then isn't cached after it.
    private var pagesGeneration = 0

    private func clearPages() {
        pages = [:]
        pagesGeneration += 1
    }

    private let oauth = OAuth()
    private var timer: Timer?

    init() {
        guard !Demo.isOn else { return }
        // Left over from older builds: the code-exchange secret and a user-entered app ID.
        Credentials.set("clientSecret", nil)
        Credentials.set("clientID", nil)
        if let expires = Credentials.get("tokenExpires").flatMap(Double.init),
           Date(timeIntervalSince1970: expires) < .now {
            expireSession()
        }
        timer = Timer.scheduledTimer(withTimeInterval: 120, repeats: true) { [weak self] _ in
            Task { await self?.refresh() }
        }
        Task { await refresh() }
    }

    // MARK: Auth

    func connect() async {
        error = nil
        do {
            let t = try await oauth.authorize()
            Credentials.set("token", t.value)
            Credentials.set("tokenExpires", t.expires.map { String($0.timeIntervalSince1970) })
            sessionExpired = false
            token = t.value
            Telemetry.shared.count(.signedIn)
            NSApp.activate(ignoringOtherApps: true)
            await refresh()
        } catch {
            self.error = friendly(error)
        }
    }

    /// Signs out only once the saved token is gone from disk; otherwise it stays signed in and says so,
    /// because the next launch would sign straight back in.
    func signOut() {
        do {
            try Credentials.remove(["token", "tokenExpires"])
        } catch {
            signOutError = "Couldn’t sign out: Dispatch couldn’t delete your saved sign-in. " + friendly(error)
            return
        }
        // Counted under the old install ID; endSession() then drops what's waiting and starts a new one.
        Telemetry.shared.count(.signedOut)
        Telemetry.shared.flush(cancellable: false)
        endSession()
    }

    private func endSession() {
        // A new install ID for whoever signs in next: two accounts never share one.
        Telemetry.shared.newInstallID()
        signOutError = nil
        token = nil
        userID = nil
        account = nil
        mentionTerms = []
        notes = []
        clearPages()
        Alerts.shared.signedOut()
    }

    private func expireSession() {
        // The token is dead either way: if it can't be deleted, the next launch tries it, gets
        // invalid_token and ends up here again.
        try? Credentials.remove(["token", "tokenExpires"])
        endSession()
        sessionExpired = true
        Alerts.shared.sessionExpired()
    }

    // MARK: API

    func refresh() async {
        guard let asked = token else { return }
        isLoading = true
        defer { isLoading = false }
        do {
            struct Response: Decodable { let notes: [Note] }
            let data = try await request("notifications/?number=40&fields=id,type,read,timestamp,icon,url,subject,body,meta")
            // Signed out (or into another account) while it loaded: these belong to the old one.
            guard token == asked else { return }
            // Who these are for, before any banner goes out for them.
            if userID == nil { await loadMe() }
            guard token == asked else { return }
            notes = try JSONDecoder().decode(Response.self, from: data).notes
            // Built pages last until the next refresh, so edits and new replies show up and the
            // cache doesn't grow for the life of the app. An open page stays as it is.
            clearPages()
            Alerts.shared.announce(notes, account: userID)
            updatedAt = .now
            error = nil
        } catch {
            // An old account's failure isn't news for the one signed in now.
            if token == asked { self.error = friendly(error) }
        }
    }

    private func loadMe() async {
        struct Me: Decodable { let ID: Int; let username: String; let display_name: String }
        let asked = token
        guard let data = try? await request("me?fields=ID,username,display_name"),
              let me = try? JSONDecoder().decode(Me.self, from: data), token == asked else { return }
        userID = me.ID
        account = me.display_name.isEmpty ? "@\(me.username)" : "\(me.display_name) (@\(me.username))"
        var terms = ["@" + me.username, me.display_name]
        if let first = me.display_name.split(separator: " ").first, first.count > 2 { terms.append(String(first)) }
        mentionTerms = terms
    }

    func openInBrowser(_ note: Note) {
        if let s = note.url, let url = URL(string: s) { openLink(url) }
    }

    func markRead(_ note: Note) {
        guard note.isUnread else { return }
        Task { await markRead([note.id]) }
    }

    /// Back to unread, for something you opened but want to keep. WordPress.com's own panel sends -1.
    func markUnread(_ note: Note) {
        guard !note.isUnread, let i = notes.firstIndex(where: { $0.id == note.id }) else { return }
        notes[i].read = 0
        Task {
            do {
                let body = try JSONSerialization.data(withJSONObject: ["counts": ["\(note.id)": -1]])
                _ = try await request("notifications/read", method: "POST", body: body)
            } catch {
                // Put the dot back as it was, and say so, rather than let the next refresh undo it unexplained.
                if let j = notes.firstIndex(where: { $0.id == note.id }) { notes[j].read = 1 }
                self.error = "Couldn’t mark it as unread. " + friendly(error)
            }
        }
    }

    func markAllRead() async {
        await markRead(notes.filter(\.isUnread).map(\.id))
    }

    /// Flips the dots locally right away, then tells WordPress.com.
    private func markRead(_ ids: [Int]) async {
        guard !ids.isEmpty else { return }
        for i in notes.indices where ids.contains(notes[i].id) { notes[i].read = 1 }
        do {
            let counts = Dictionary(uniqueKeysWithValues: ids.map { ("\($0)", 1) })
            let body = try JSONSerialization.data(withJSONObject: ["counts": counts])
            _ = try await request("notifications/read", method: "POST", body: body)
        } catch {
            // Put the dots back and say so, rather than let the next refresh bring them back unexplained.
            for i in notes.indices where ids.contains(notes[i].id) { notes[i].read = 0 }
            self.error = (ids.count == 1 ? "Couldn’t mark it as read. " : "Couldn’t mark them as read. ") + friendly(error)
        }
    }

    // MARK: Reader

    /// Full HTML page for the reader, fetched from the post/comment the note points at.
    func page(for note: Note) async -> String {
        if let cached = pages[note.id] { return cached }
        let generation = pagesGeneration
        let html = await buildPage(for: note)
        if generation == pagesGeneration { pages[note.id] = html }
        return html
    }

    func prefetch(_ note: Note) {
        guard pages[note.id] == nil else { return }
        Task { _ = await page(for: note) }
    }

    private struct Author: Decodable { let name: String?; let avatar_URL: String? }
    private struct Post: Decodable {
        let title: String?; let excerpt: String?; let content: String?; let date: String?; let URL: String?; let author: Author?
    }
    private struct Comment: Decodable {
        struct PostRef: Decodable { let ID: Int?; let title: String? }
        let content: String?; let date: String?; let URL: String?; let author: Author?; let post: PostRef?
        /// `parent` is `false` for a comment on the post, an object for a reply.
        let parentID: Int?

        private enum Keys: String, CodingKey { case content, date, URL, author, post, parent }
        private enum ParentKeys: String, CodingKey { case ID }
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: Keys.self)
            content = try? c.decode(String.self, forKey: .content)
            date = try? c.decode(String.self, forKey: .date)
            URL = try? c.decode(String.self, forKey: .URL)
            author = try? c.decode(Author.self, forKey: .author)
            post = try? c.decode(PostRef.self, forKey: .post)
            parentID = (try? c.nestedContainer(keyedBy: ParentKeys.self, forKey: .parent))
                .flatMap { try? $0.decode(Int.self, forKey: .ID) }
        }
    }

    /// "a4ateam" from https://a4ateam.wordpress.com/…
    private static func host(_ url: String?) -> String {
        url.flatMap { URL(string: $0)?.host }?.replacingOccurrences(of: ".wordpress.com", with: "") ?? "Site"
    }

    private func buildPage(for note: Note) async -> String {
        let ids = note.meta?.ids
        let likers = note.kind == .like ? note.people : []

        // A comment only makes sense with what it answers: show the post, the comment it replies to
        // (if any), then the comment itself.
        if let site = ids?.site, let comment = ids?.comment,
           let data = try? await request("sites/\(site)/comments/\(comment)?fields=content,date,URL,author,post,parent"),
           let c = try? JSONDecoder().decode(Comment.self, from: data) {
            let postID = ids?.post ?? c.post?.ID
            // Both are extras around the comment: if either fails, the page shows the comment without it.
            var post: Post?
            if let id = postID {
                post = (try? await request("sites/\(site)/posts/\(id)?fields=title,excerpt,content,date,URL,author"))
                    .flatMap { try? JSONDecoder().decode(Post.self, from: $0) }
            }
            var parent: Comment?
            if let id = c.parentID {
                parent = (try? await request("sites/\(site)/comments/\(id)?fields=content,date,author"))
                    .flatMap { try? JSONDecoder().decode(Comment.self, from: $0) }
            }
            let speaker = { (x: Comment) in
                ReaderPage.Speaker(name: x.author?.name, avatar: x.author?.avatar_URL, date: x.date, html: x.content ?? "")
            }
            return ReaderPage.commentPage(
                eyebrowHTML: "Comment on " + ReaderPage.siteLink(site, label: Self.host(c.URL ?? note.url)),
                title: post?.title ?? c.post?.title ?? note.target ?? "",
                post: post.map { ReaderPage.Speaker(name: $0.author?.name, avatar: $0.author?.avatar_URL, date: $0.date, html: $0.content ?? "") },
                postExcerpt: post?.excerpt, postURL: post?.URL,
                parent: parent.map(speaker), comment: speaker(c), url: c.URL ?? note.url,
                likers: likers, terms: mentionTerms)
        }

        if let site = ids?.site, let post = ids?.post, note.kind != .like,
           let data = try? await request("sites/\(site)/posts/\(post)?fields=title,content,date,URL,author"),
           let p = try? JSONDecoder().decode(Post.self, from: data) {
            return ReaderPage.html(
                eyebrow: nil, title: p.title ?? "", author: p.author?.name, avatar: p.author?.avatar_URL,
                date: p.date, url: p.URL ?? note.url, likers: [], content: p.content ?? "", terms: mentionTerms,
                eyebrowHTML: ReaderPage.siteLink(site, label: Self.host(p.URL ?? note.url)))
        }

        // Likes on a post, follows, achievements: the note itself is the whole story.
        let text = (note.body ?? []).filter { $0.ranges?.first?.type != "user" || $0.ranges?.count != 1 }
            .compactMap(\.text).map { "<p>\(ReaderPage.escape($0))</p>" }.joined()
        return ReaderPage.html(
            eyebrow: [note.actor, note.action].compactMap { $0 }.joined(separator: " "),
            title: ReaderPage.escape(note.target ?? note.subject?.first?.text ?? ""),
            author: nil, avatar: nil, date: note.timestamp, url: note.url,
            likers: likers, content: text, terms: mentionTerms)
    }

    func request(_ path: String, version: String = "v1.1", method: String = "GET", body: Data? = nil) async throws -> Data {
        if Demo.isOn { return DemoAPI.shared.respond(path, method: method) }
        // "v1.1"/"v1.2" live under /rest; "wpcom/v2" sits beside it.
        let base = version.hasPrefix("wpcom/") ? version : "rest/\(version)"
        var req = URLRequest(url: URL(string: "https://public-api.wordpress.com/\(base)/\(path)")!)
        req.httpMethod = method
        let sent = token
        req.setValue("Bearer \(sent ?? "")", forHTTPHeaderField: "Authorization")
        if let body {
            req.httpBody = body
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        let (data, response) = try await URLSession.shared.data(for: req)
        // Expired/revoked tokens come back as 400 or 401 "invalid_token". Don't sign out on
        // other errors: a 403 "unauthorized" just means a private P2 you can't read.
        if let http = response as? HTTPURLResponse, [400, 401].contains(http.statusCode),
           let err = try? JSONDecoder().decode([String: String].self, from: data)["error"],
           err == "invalid_token" || http.statusCode == 401 {
            if Self.failureEndsSession(sent: sent, current: token) { expireSession() }
            throw OAuthError.denied("Your WordPress.com session expired.")
        }
        // Reads fall back on empty results; writes need to say what went wrong.
        if method != "GET", let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            let err = try? JSONDecoder().decode([String: String].self, from: data)
            throw APIError(message: err?["message"] ?? "WordPress.com returned an error (\(http.statusCode)).")
        }
        return data
    }
}

extension Store {
    /// Only if it's still the token that failed: a slow answer for an account that has since
    /// signed out must not sign out the one that replaced it.
    nonisolated static func failureEndsSession(sent: String?, current: String?) -> Bool {
        sent != nil && sent == current
    }
}

struct APIError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

/// An error as a person would put it, for the list's error banner.
func friendly(_ error: Error) -> String {
    switch (error as? URLError)?.code {
    case .notConnectedToInternet?, .dataNotAllowed?: return "You're offline. Dispatch will catch up when you're back."
    case .timedOut?: return "WordPress.com is taking too long to answer."
    case .cannotFindHost?, .cannotConnectToHost?, .networkConnectionLost?, .dnsLookupFailed?: return "Couldn't reach WordPress.com."
    default: break
    }
    if error is DecodingError { return "WordPress.com sent back something Dispatch didn't expect." }
    return error.localizedDescription
}

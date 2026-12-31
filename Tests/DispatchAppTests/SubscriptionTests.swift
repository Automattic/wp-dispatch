import XCTest
@testable import DispatchApp

/// A stand-in for WordPress.com: answers by path, and remembers what was sent.
@MainActor
final class FakeAPI {
    struct Call { let path: String; let version: String; let method: String; let body: [String: Any] }
    var calls: [Call] = []
    var answers: [String: String] = [:]
    var failing: Set<String> = []
    /// Runs while a request is "in flight", before it answers: to sign out or change something meanwhile.
    var during: [String: () async -> Void] = [:]
    var offline = false

    func send(_ path: String, _ version: String, _ method: String, _ body: Data?) async throws -> Data {
        let json = body.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
        calls.append(Call(path: path, version: version, method: method, body: json))
        if let hook = during.keys.sorted(by: { $0.count > $1.count }).first(where: { path.hasPrefix($0) }) {
            let run = during.removeValue(forKey: hook)
            await run?()
        }
        if offline { throw URLError(.notConnectedToInternet) }
        let key = answers.keys.sorted { $0.count > $1.count }.first { path.hasPrefix($0) }
        if let key, failing.contains(key) { throw APIError(message: "Nope.") }
        return Data((key.flatMap { answers[$0] } ?? "{}").utf8)
    }

    // Strong: a follow reloads the list in the background, after the test may be done with `self`.
    func store() -> SubscriptionStore { SubscriptionStore { try await self.send($0, $1, $2, $3) } }
}

private let followingJSON = """
{"subscriptions":[
 {"ID":"501","blog_ID":"227043043","feed_ID":"155221334","URL":"https://zeldman.com","name":"Jeffrey Zeldman Presents",
  "site_icon":"https://zeldman.com/icon.png","last_updated":"1766443200","unseen_count":2,"is_wpforteams_site":false,
  "delivery_methods":{"email":{"send_posts":true,"post_delivery_frequency":"daily","send_comments":false},
                      "notification":{"send_posts":true}}},
 {"ID":502,"blog_ID":"0","feed_ID":20787116,"URL":"https://daringfireball.net/feeds/main","name":"Daring Fireball",
  "site_icon":[],"is_rss":true,"last_updated":"2026-12-21T23:48:28+00:00"},
 {"ID":"503","blog_ID":"9876","feed_ID":"111","URL":"https://design.wordpress.com","name":"+design","is_wpforteams_site":true}
],"total_subscriptions":3,"page":1,"number":200}
"""

@MainActor
final class SubscriptionTests: XCTestCase {
    func testDecodesWhatYouFollowWithItsSettings() async {
        let api = FakeAPI()
        api.answers["read/following/mine"] = followingJSON
        let subs = api.store()
        await subs.load()

        XCTAssertEqual(api.calls.first?.path, "read/following/mine?number=200&page=1")
        XCTAssertEqual(api.calls.first?.version, "v1.2")
        XCTAssertEqual(subs.subs.map(\.name), ["+design", "Daring Fireball", "Jeffrey Zeldman Presents"])
        XCTAssertEqual(subs.p2s.map(\.name), ["+design"])

        let zeldman = subs.subs.first { $0.name.hasPrefix("Jeffrey") }!
        XCTAssertEqual(zeldman.subID, 501)
        XCTAssertEqual(zeldman.blogID, 227043043)
        XCTAssertTrue(zeldman.notifyPosts)
        XCTAssertEqual(zeldman.emailFrequency, .daily)
        XCTAssertFalse(zeldman.emailComments)
        XCTAssertEqual(zeldman.lastUpdated, Date(timeIntervalSince1970: 1766443200))
        XCTAssertTrue(zeldman.hasSettings)

        // RSS: "0" means no blog, `[]` means no icon, and there are no settings to change.
        let df = subs.subs.first { $0.name == "Daring Fireball" }!
        XCTAssertNil(df.blogID)
        XCTAssertNil(df.icon)
        XCTAssertTrue(df.isRSS)
        XCTAssertFalse(df.hasSettings)
        XCTAssertEqual(df.host, "daringfireball.net")
        XCTAssertEqual(df.siteAddress, "https://daringfireball.net/")
        XCTAssertNotNil(df.lastUpdated)
        if case .site(let id, let isFeed)? = df.readerFeed { XCTAssertEqual(id, 20787116); XCTAssertTrue(isFeed) }
        else { XCTFail("RSS opens its feed") }
    }

    func testLooksUpAnAddressToItsFeed() async {
        let api = FakeAPI()
        api.answers["read/feed?url="] = #"{"feeds":[{"subscribe_URL":"https://daringfireball.net/feeds/main","feed_ID":"20787116"}]}"#
        api.answers["read/feed/20787116"] = """
        {"blog_ID":"0","feed_ID":"20787116","name":"Daring Fireball","URL":"https://daringfireball.net/",
         "feed_URL":"http://daringfireball.net/feeds/main","subscribers_count":429,"is_following":false,"description":"By John Gruber"}
        """
        api.answers["read/feed/20787116/posts"] = #"{"posts":[{"ID":1,"site_ID":20787116,"title":"A Two-Minute Taste of Newsmax","is_external":true}]}"#
        let subs = api.store()

        let found = await subs.lookup("daringfireball.net")
        XCTAssertEqual(api.calls[0].path, "read/feed?url=https%3A%2F%2Fdaringfireball%2Enet")
        XCTAssertEqual(found?.feedID, 20787116)
        XCTAssertNil(found?.blogID)
        XCTAssertEqual(found?.name, "Daring Fireball")
        XCTAssertEqual(found?.about, "By John Gruber")
        XCTAssertEqual(found?.followers, 429)
        XCTAssertEqual(found?.host, "daringfireball.net")
        XCTAssertEqual(found?.followURL, "http://daringfireball.net/feeds/main")
        XCTAssertEqual(found?.latest.first?.title, "A Two-Minute Taste of Newsmax")
        XCTAssertTrue(api.calls.contains { $0.path == "read/feed/20787116/posts?number=3" && $0.version == "v1.2" })

        // Asked once: the second lookup is from memory.
        let count = api.calls.count
        _ = await subs.lookup("https://daringfireball.net")
        XCTAssertEqual(api.calls.count, count)
    }

    func testAnAddressWithNoFeedIsNotFound() async {
        let api = FakeAPI()
        api.answers["read/feed?url="] = #"{"error":"no_such_feed","message":"No such feed"}"#
        let found = await api.store().lookup("x.com/gruber")
        XCTAssertNil(found)
    }

    func testAddressOrName() {
        XCTAssertTrue(SubscriptionStore.looksLikeAddress("daringfireball.net"))
        XCTAssertTrue(SubscriptionStore.looksLikeAddress("https://ma.tt/"))
        XCTAssertFalse(SubscriptionStore.looksLikeAddress("daring fireball"))
        XCTAssertFalse(SubscriptionStore.looksLikeAddress("zeldman"))
        XCTAssertEqual(SubscriptionStore.normalize(" ma.tt "), "https://ma.tt")
        XCTAssertEqual(SubscriptionStore.normalize("http://ma.tt"), "http://ma.tt")
    }

    func testSearchKeepsResultsYouCanFollow() async {
        let api = FakeAPI()
        api.answers["read/feed?q="] = """
        {"feeds":[{"URL":"http://zeldman.com","subscribe_URL":"http://zeldman.com/feed","blog_ID":"227043043","title":"Jeffrey Zeldman Presents","feed_ID":155221334,"subscribers_count":2403},
                  {"URL":"http://zeldman2025.wpcomstaging.com","blog_ID":"244283403","title":"Jeffrey Zeldman Presents"}]}
        """
        let results = await api.store().search("zeldman")
        XCTAssertEqual(api.calls.first?.path, "read/feed?q=zeldman&number=8")
        XCTAssertEqual(results.count, 1) // the staging copy has no feed
        XCTAssertEqual(results.first?.blogID, 227043043)
        XCTAssertEqual(results.first?.metaLine, "zeldman.com · 2,403 followers")
    }

    func testFollowSendsTheAddressAndAddsTheSite() async throws {
        let api = FakeAPI()
        api.answers["read/following/mine/new"] = """
        {"subscribed":true,"subscription":{"ID":"777","blog_ID":"0","feed_ID":"20787116","URL":"https://daringfireball.net/feeds/main","name":"Daring Fireball"}}
        """
        api.answers["read/following/mine"] = #"{"subscriptions":[]}"#
        let subs = api.store()
        var changed = false
        subs.onChange = { changed = true }
        let cand = SiteCandidate(feedID: 20787116, name: "Daring Fireball", siteURL: "https://daringfireball.net/",
                                 followURL: "https://daringfireball.net/feeds/main")

        let sub = try await subs.follow(cand, from: "browse")
        let call = api.calls.first { $0.path == "read/following/mine/new" }
        XCTAssertEqual(call?.method, "POST")
        XCTAssertEqual(call?.version, "v1.1")
        XCTAssertEqual(call?.body["url"] as? String, "https://daringfireball.net/feeds/main")
        XCTAssertEqual(sub.subID, 777)
        XCTAssertNotNil(subs.subscription(for: cand))
        XCTAssertTrue(changed)
        XCTAssertEqual(subs.banner?.message, "Following Daring Fireball. New posts show up in Following.")
    }

    func testFollowThatDoesNotSubscribeIsAnError() async {
        let api = FakeAPI()
        api.answers["read/following/mine/new"] = #"{"subscribed":false}"#
        let cand = SiteCandidate(feedID: 1, name: "X", siteURL: "https://x.test", followURL: "https://x.test")
        do { _ = try await api.store().follow(cand, from: "browse"); XCTFail("should throw") } catch {}
    }

    func testUnfollowBySubscriptionIDAndUndo() async {
        let api = FakeAPI()
        api.answers["read/following/mine"] = followingJSON
        api.answers["read/following/mine/delete"] = #"{"subscribed":false}"#
        let subs = api.store()
        await subs.load()
        let df = subs.subs.first { $0.name == "Daring Fireball" }!

        await subs.unfollow(df, from: "browse")
        let call = api.calls.first { $0.path == "read/following/mine/delete" }
        XCTAssertEqual(call?.body["sub_id"] as? Int, 502)
        XCTAssertNil(call?.body["url"])
        XCTAssertFalse(subs.subs.contains { $0.id == df.id })
        XCTAssertEqual(subs.banner?.message, "Unfollowed Daring Fireball.")

        // Undo follows the same address again.
        api.answers["read/following/mine/new"] = #"{"subscribed":true}"#
        await subs.undo(subs.banner!)
        let again = api.calls.last { $0.path == "read/following/mine/new" }
        XCTAssertEqual(again?.body["url"] as? String, "https://daringfireball.net/feeds/main")
    }

    func testFailedUnfollowPutsItBack() async {
        let api = FakeAPI()
        api.answers["read/following/mine"] = followingJSON
        api.answers["read/following/mine/delete"] = "{}"
        api.failing = ["read/following/mine/delete"]
        let subs = api.store()
        await subs.load()
        let df = subs.subs.first { $0.name == "Daring Fireball" }!
        await subs.unfollow(df, from: "browse")
        XCTAssertTrue(subs.subs.contains { $0.id == df.id })
        XCTAssertEqual(subs.error, "Couldn’t unfollow Daring Fireball. Nope.")
        XCTAssertNil(subs.banner)
    }

    func testSettingsCallWordPressComsOwnEndpoints() async {
        let api = FakeAPI()
        api.answers["read/following/mine"] = followingJSON
        let subs = api.store()
        await subs.load()
        let z = subs.subs.first { $0.blogID == 227043043 }!

        await subs.setNotify(z, false)
        XCTAssertEqual(api.calls.last?.path, "read/sites/227043043/notification-subscriptions/delete")
        XCTAssertEqual(api.calls.last?.version, "wpcom/v2")
        XCTAssertFalse(subs.subs.first { $0.id == z.id }!.notifyPosts)

        // Already emailing: a new frequency is an update.
        await subs.setEmailPosts(subs.subs.first { $0.id == z.id }!, .weekly)
        XCTAssertEqual(api.calls.last?.path, "read/site/227043043/post_email_subscriptions/update")
        XCTAssertEqual(api.calls.last?.body["delivery_frequency"] as? String, "weekly")

        await subs.setEmailPosts(subs.subs.first { $0.id == z.id }!, nil)
        XCTAssertEqual(api.calls.last?.path, "read/site/227043043/post_email_subscriptions/delete")
        XCTAssertFalse(subs.subs.first { $0.id == z.id }!.emailPosts)

        // Off, then on again: that's a new subscription.
        await subs.setEmailPosts(subs.subs.first { $0.id == z.id }!, .instantly)
        XCTAssertEqual(api.calls.last?.path, "read/site/227043043/post_email_subscriptions/new")

        await subs.setEmailComments(subs.subs.first { $0.id == z.id }!, true)
        XCTAssertEqual(api.calls.last?.path, "read/site/227043043/comment_email_subscriptions/new")
        XCTAssertEqual(api.calls.last?.version, "v1.2")

        // RSS feeds have no settings, so nothing is sent.
        let count = api.calls.count
        await subs.setNotify(subs.subs.first { $0.name == "Daring Fireball" }!, true)
        XCTAssertEqual(api.calls.count, count)
    }

    func testFailedSettingGoesBack() async {
        let api = FakeAPI()
        api.answers["read/following/mine"] = followingJSON
        api.answers["read/sites/"] = "{}"
        api.failing = ["read/sites/"]
        let subs = api.store()
        await subs.load()
        let z = subs.subs.first { $0.blogID == 227043043 }!
        await subs.setNotify(z, false)
        XCTAssertTrue(subs.subs.first { $0.id == z.id }!.notifyPosts)
        XCTAssertNotNil(subs.error)
    }

    func testIconLinksBiggestFirstSkippingSVGAndMasks() {
        let html = """
        <link rel="apple-touch-icon-precomposed" href="/graphics/apple-touch-icon.png" />
        <link rel="shortcut icon" href="/graphics/favicon.ico?v=005" />
        <link rel="mask-icon" href="/graphics/dfstar.svg" color="#4a525a">
        <link rel="icon" type="image/svg+xml" href="/icon.svg">
        <link rel='icon' sizes='192x192' href='https://cdn.test/i-192.png'>
        <link rel="stylesheet" href="/s.css">
        """
        let links = IconFinder.links(in: html, base: URL(string: "https://daringfireball.net/")!).map(\.absoluteString)
        XCTAssertEqual(links, ["https://daringfireball.net/graphics/apple-touch-icon.png",
                               "https://cdn.test/i-192.png",
                               "https://daringfireball.net/graphics/favicon.ico?v=005"])
    }

    func testWordPressComsDefaultIconIsNotTheSites() {
        XCTAssertTrue(IconFinder.isDefault(URL(string: "https://s0.wp.com/i/favicon.ico?m=1713425267i")!))
        XCTAssertTrue(IconFinder.isDefault(URL(string: "https://s0.wp.com/i/webclip.png")!))
        XCTAssertFalse(IconFinder.isDefault(URL(string: "https://i0.wp.com/zeldman.com/icon.png")!))
        XCTAssertFalse(IconFinder.isDefault(URL(string: "https://daringfireball.net/i/x.png")!))
    }

    func testAListThatArrivesAfterSignOutIsDropped() async {
        let api = FakeAPI()
        api.answers["read/following/mine"] = followingJSON
        let subs = api.store()
        api.during["read/following/mine?"] = { subs.reset() }
        let shown = await subs.load()
        XCTAssertFalse(shown)
        XCTAssertTrue(subs.subs.isEmpty)
        XCTAssertFalse(subs.loaded)
    }

    func testAListLoadedBeforeAChangeDoesNotUndoIt() async {
        let api = FakeAPI()
        api.answers["read/following/mine"] = followingJSON
        let subs = api.store()
        await subs.load()
        let z = subs.subs.first { $0.blogID == 227043043 }!
        // The reload was asked before the change and answers after it, with the old setting.
        api.during["read/following/mine?"] = { await subs.setNotify(z, false) }
        let shown = await subs.load()
        XCTAssertFalse(shown)
        XCTAssertFalse(subs.subs.first { $0.id == z.id }!.notifyPosts)
    }

    func testAnUnfinishedListIsAFailure() async {
        let api = FakeAPI()
        api.answers["read/following/mine"] = #"{"error":"unknown"}"#
        let subs = api.store()
        let shown = await subs.load()
        XCTAssertFalse(shown)
        XCTAssertFalse(subs.loaded)
    }

    func testAFailedUnfollowPutsBackOnlyItself() async {
        let api = FakeAPI()
        api.answers["read/following/mine"] = followingJSON
        api.answers["read/following/mine/delete"] = #"{"subscribed":false}"#
        let subs = api.store()
        await subs.load()
        let df = subs.subs.first { $0.name == "Daring Fireball" }!
        let design = subs.subs.first { $0.name == "+design" }!
        // While Daring Fireball's unfollow is out, +design's goes through; then Daring Fireball's fails.
        api.during["read/following/mine/delete"] = {
            await subs.unfollow(design, from: "browse")
            api.failing = ["read/following/mine/delete"]
        }
        await subs.unfollow(df, from: "browse")
        XCTAssertTrue(subs.subs.contains { $0.id == df.id })
        XCTAssertFalse(subs.subs.contains { $0.id == design.id })
    }

    func testAFailedSettingTakesBackOnlyThatSetting() async {
        let api = FakeAPI()
        api.answers["read/following/mine"] = followingJSON
        api.answers["read/sites/"] = "{}"
        let subs = api.store()
        await subs.load()
        let z = subs.subs.first { $0.blogID == 227043043 }!
        api.during["read/sites/"] = { await subs.setEmailComments(z, true); api.failing = ["read/sites/"] }
        await subs.setNotify(z, false)
        let now = subs.subs.first { $0.id == z.id }!
        XCTAssertTrue(now.notifyPosts)    // its own change went back
        XCTAssertTrue(now.emailComments)  // the other one stayed
    }

    func testOfflineLookupIsNotRememberedAsNoFeed() async {
        let api = FakeAPI()
        api.answers["read/feed?url="] = #"{"feeds":[{"subscribe_URL":"https://ma.tt/feed","feed_ID":"188407"}]}"#
        api.answers["read/feed/188407"] = #"{"blog_ID":"1047865","name":"Matt Mullenweg","URL":"https://ma.tt"}"#
        let subs = api.store()
        api.offline = true
        let first = await subs.lookup("ma.tt")
        XCTAssertNil(first)
        api.offline = false
        let again = await subs.lookup("ma.tt")
        XCTAssertEqual(again?.name, "Matt Mullenweg")
    }

    func testASuppliedDefaultIconCountsAsNone() async {
        let subs = FakeAPI().store()
        XCTAssertNil(subs.icon("https://s0.wp.com/i/webclip.png", host: "x.test"))
        XCTAssertEqual(subs.icon("https://x.test/icon.png", host: "x.test"), "https://x.test/icon.png")
    }
}

import XCTest
@testable import DispatchApp

// Shapes as WordPress.com answered them (Dec 2026), trimmed to the fields Browse reads.
private let picksJSON = """
{"date_range":{},"number":4,"posts":[
 {"site_ID":3383300,"feed_ID":41883,"site_name":"Ephemeral New York","site_URL":"https://ephemeralnewyork.wordpress.com",
  "feed_URL":"http://ephemeralnewyork.wordpress.com","title":"A lost &#8220;dime museum&#8221;","site_is_private":false,
  "site_icon":{"img":"https://ephemeralnewyork.wordpress.com/icon.png?w=96"},
  "meta":{"data":{"site":{"description":"Chronicling an evocative, forgotten New York","subscribers_count":24310,
   "icon":{"img":"https://ephemeralnewyork.wordpress.com/icon.png?w=96&amp;h=96"},"is_private":false}}}},
 {"site_ID":"3383300","feed_ID":"41883","site_name":"Ephemeral New York","site_URL":"https://ephemeralnewyork.wordpress.com",
  "title":"A second pick from the same site"},
 {"site_ID":19988130,"feed_ID":610222,"site_name":"bluejayblog","site_URL":"https://bluejayblog.wordpress.com",
  "title":"Winter light","site_icon":false,"meta":{"data":{"site":{"description":"  ","subscribers_count":3073,"icon":[]}}}},
 {"site_ID":1,"feed_ID":2,"site_name":"Hidden","site_URL":"https://hidden.example","site_is_private":true}
]}
"""

private let recommendedJSON = """
{"sites":[
 {"blog_id":"15107025","ID":"15107025","feed_id":"12093442","name":"Filosofa&#039;s Word","description":"Cogito Ergo Sum",
  "URL":"http://jilldennison.com","feed_url":"http://jilldennison.com","subscribers_count":5341,
  "icon":{"img":"https://secure.gravatar.com/blavatar/47a1?s=96"},"is_following":false},
 {"blog_id":"50614718","feed_id":"120753528","name":"conradbrunstrom","description":"Things I never thunk before.",
  "URL":"https://conradbrunstrom.wordpress.com","subscribers_count":1239,"is_following":false},
 {"blog_id":"227043043","feed_id":"155221334","name":"Jeffrey Zeldman Presents","URL":"https://zeldman.com","is_following":true}
],"algorithm":"read:recommendations:sites/es/likes/1"}
"""

private let topicJSON = """
{"success":true,"tags":["photography"],"cards":[
 {"type":"interests_you_may_like","data":[{"slug":"writing","title":"Writing","score":1330}]},
 {"type":"post","data":{"ID":45104,"site_ID":165024374}},
 {"type":"recommended_blogs","data":[
  {"description":"Because There's Style...And Then There's JerseyStyle","feed_ID":100695,"feed_URL":"http://jerseystylephotography.wordpress.com",
   "icon":{"img":"https://jerseystylephotography.wordpress.com/icon.jpg?w=96"},"ID":5480992,"is_private":false,
   "name":"JerseyStyle Photography","subscribers_count":1269,"URL":"http://jerseystylephotography.wordpress.com"},
  {"description":"The Vintage Lens","feed_ID":89080746,"feed_URL":"http://tjeffers.com/feed","icon":null,"ID":153209305,
   "name":"Tim Jeffers Photography","subscribers_count":327,"URL":"https://tjeffers.com"},
  {"description":"","feed_ID":1,"ID":2,"name":"Private","URL":"https://private.example","is_private":true}
 ]}
]}
"""

private let followingZeldman = """
{"subscriptions":[{"ID":"501","blog_ID":"227043043","feed_ID":"155221334","URL":"https://zeldman.com","name":"Jeffrey Zeldman Presents"},
 {"ID":"502","blog_ID":"5480992","feed_ID":"100695","URL":"http://jerseystylephotography.wordpress.com","name":"JerseyStyle Photography"}],
 "total_subscriptions":2}
"""

@MainActor
final class BrowseTests: XCTestCase {
    func testEditorsPicksAreOneRowPerSiteWithItsOwnDescriptionAndIcon() {
        let picks = BrowseStore.picks(from: Data(picksJSON.utf8))!
        XCTAssertEqual(picks.map(\.name), ["Ephemeral New York", "bluejayblog"]) // the repeat and the private site are dropped
        let eny = picks[0]
        XCTAssertEqual(eny.blogID, 3383300)
        XCTAssertEqual(eny.feedID, 41883)
        XCTAssertEqual(eny.about, "Chronicling an evocative, forgotten New York")
        XCTAssertEqual(eny.followers, 24310)
        XCTAssertEqual(eny.icon, "https://ephemeralnewyork.wordpress.com/icon.png?w=96&h=96")
        XCTAssertEqual(eny.followURL, "https://ephemeralnewyork.wordpress.com") // a WordPress.com site follows by its address
        // No description of its own: the post the editors picked. No icon: nil, so the row looks for one.
        XCTAssertEqual(picks[1].about, "Picked: “Winter light”")
        XCTAssertNil(picks[1].icon)
    }

    func testRecommendationsSkipWhatTheReaderSaysYouFollow() {
        let recs = BrowseStore.recommended(from: Data(recommendedJSON.utf8))!
        XCTAssertEqual(recs.map(\.name), ["Filosofa's Word", "conradbrunstrom"])
        XCTAssertEqual(recs[0].blogID, 15107025)
        XCTAssertEqual(recs[0].about, "Cogito Ergo Sum")
        XCTAssertEqual(recs[0].icon, "https://secure.gravatar.com/blavatar/47a1?s=96")
        XCTAssertNil(recs[1].icon)
        XCTAssertNil(BrowseStore.recommended(from: Data("{\"error\":\"nope\"}".utf8)), "no list is a failure, not none")
    }

    func testATopicsSitesComeFromItsRecommendedBlogsCard() {
        let sites = BrowseStore.topicSites(from: Data(topicJSON.utf8))!
        XCTAssertEqual(sites.map(\.name), ["JerseyStyle Photography", "Tim Jeffers Photography"])
        XCTAssertEqual(sites[1].blogID, 153209305)
        XCTAssertEqual(sites[1].feedID, 89080746)
        XCTAssertEqual(sites[1].host, "tjeffers.com")
        XCTAssertNil(sites[1].icon)
    }

    func testTopicsAreYourTagsThenPopularOnesTwelveAtMost() {
        let mine = Data(#"{"tags":[{"slug":"digital-painting","title":"Digital Painting","display_name":"digital-painting"},{"slug":"drawing","title":"Drawing"}]}"#.utf8)
        let popular = Data(#"{"success":true,"interests":[{"title":"Drawing","slug":"drawing"},{"title":"Food","slug":"food"},{"title":"Art","slug":"art"},{"title":"Books","slug":"books"},{"title":"Travel","slug":"travel"},{"title":"Photography","slug":"photography"},{"title":"Family","slug":"family"},{"title":"Writing","slug":"writing"},{"title":"Movies","slug":"movies"},{"title":"Politics","slug":"politics"},{"title":"Blogging","slug":"blogging"},{"title":"Fashion","slug":"fashion"},{"title":"Technology","slug":"technology"}]}"#.utf8)
        let topics = BrowseStore.topics(mine: mine, popular: popular)
        XCTAssertEqual(topics.count, 12)
        XCTAssertEqual(topics.prefix(4).map(\.title), ["Digital Painting", "Drawing", "Food", "Art"])
        XCTAssertEqual(BrowseStore.topics(mine: nil, popular: popular).first?.slug, "drawing")
    }

    func testLoadAsksTheReadersOwnListsAndHidesSitesYouFollow() async {
        let api = FakeAPI()
        api.answers["read/following/mine"] = followingZeldman
        api.answers["freshly-pressed"] = picksJSON
        api.answers["read/recommendations/sites"] = recommendedJSON
        api.answers["read/tags/photography/cards"] = topicJSON
        api.answers["read/tags"] = #"{"tags":[]}"#
        api.answers["read/interests"] = #"{"interests":[{"title":"Photography","slug":"photography"}]}"#
        let subs = api.store()
        let browse = BrowseStore { try await api.send($0, $1, $2, $3) }
        await browse.load(subs)

        let paths = Set(api.calls.map { "\($0.version) \($0.path.split(separator: "?").first!)" })
        XCTAssertTrue(paths.isSuperset(of: ["v1.2 freshly-pressed", "v1.2 read/recommendations/sites", "v1.2 read/tags",
                                            "wpcom/v2 read/interests", "wpcom/v2 read/tags/photography/cards"]))
        XCTAssertTrue(api.calls.allSatisfy { $0.method == "GET" }, "browsing never changes anything")
        XCTAssertEqual(browse.picks?.map(\.name), ["Ephemeral New York", "bluejayblog"])
        XCTAssertEqual(browse.recommended?.map(\.name), ["Filosofa's Word", "conradbrunstrom"])
        XCTAssertTrue(api.calls.contains { $0.path.hasPrefix("read/recommendations/sites?number=10&") }, "WordPress.com allows 10 at a time")
        XCTAssertEqual(browse.topic?.slug, "photography")
        // JerseyStyle is already followed (by blog ID), so the topic only offers Tim Jeffers.
        XCTAssertEqual(browse.topicSites["photography"]?.map(\.name), ["Tim Jeffers Photography"])
        XCTAssertTrue(browse.failed.isEmpty)
    }

    func testASectionThatFailsSaysSoAndTheOthersStillShow() async {
        let api = FakeAPI()
        api.answers["read/following/mine"] = followingZeldman
        api.answers["freshly-pressed"] = picksJSON
        api.answers["read/recommendations/sites"] = recommendedJSON
        api.failing = ["read/recommendations/sites"]
        api.answers["read/tags"] = #"{"tags":[]}"#
        api.answers["read/interests"] = #"{"interests":[]}"#
        let subs = api.store()
        let browse = BrowseStore { try await api.send($0, $1, $2, $3) }
        await browse.load(subs)
        XCTAssertEqual(browse.failed, [.recommended])
        XCTAssertEqual(browse.picks?.count, 2)
        XCTAssertEqual(browse.recommended, [])
    }

    func testFollowingFromBrowseKeepsTheRowAndOffersUndo() async throws {
        let api = FakeAPI()
        api.answers["read/following/mine"] = followingZeldman
        api.answers["read/recommendations/sites"] = recommendedJSON
        api.answers["read/following/mine/new"] = #"{"subscribed":true}"#
        api.answers["read/following/mine/delete"] = #"{"subscribed":false}"#
        let subs = api.store()
        let browse = BrowseStore { try await api.send($0, $1, $2, $3) }
        await browse.load(subs)
        let site = try XCTUnwrap(browse.recommended?.first)

        try await subs.follow(site, from: "browse")
        XCTAssertEqual(api.calls.last { $0.method == "POST" }?.body["url"] as? String, "http://jilldennison.com")
        XCTAssertNotNil(subs.subscription(for: site), "the row turns to Following")
        XCTAssertEqual(browse.recommended?.first?.id, site.id, "and stays in the list until Browse reloads")
        let banner = try XCTUnwrap(subs.banner)
        XCTAssertTrue(banner.message.hasPrefix("Following Filosofa's Word"))

        await subs.undo(banner)
        XCTAssertEqual(api.calls.last { $0.method == "POST" }?.path, "read/following/mine/delete")
        XCTAssertNil(subs.subscription(for: site))
    }

    func testSitesWithTheirOwnIconComeFirstOtherwiseInWordPressComsOrder() {
        func site(_ name: String, _ icon: String?) -> SiteCandidate {
            SiteCandidate(blogID: name.count, name: name, siteURL: "https://\(name).blog", followURL: "https://\(name).blog", icon: icon)
        }
        let list = [site("a", nil), site("bb", "https://bb.blog/icon.png"), site("ccc", "https://i0.wp.com/s0.wp.com/i/webclip.png?ssl=1"),
                    site("dddd", "https://dddd.blog/icon.png")]
        XCTAssertEqual(BrowseStore.iconsFirst(list).map(\.name), ["bb", "dddd", "a", "ccc"]) // WordPress.com's W isn't theirs
    }

    func testATagsDashesAreSentAsTheyAre() async {
        let api = FakeAPI()
        api.answers["read/tags/digital-painting/cards"] = topicJSON
        let browse = BrowseStore { try await api.send($0, $1, $2, $3) }
        let sites = await browse.fetchTopic("digital-painting")
        XCTAssertEqual(api.calls.first?.path, "read/tags/digital-painting/cards?tag_recs_per_card=10&site_recs_per_card=10")
        XCTAssertEqual(sites?.count, 2)
    }

    func testADescriptionThatRepeatsTheNameIsLeftOut() {
        let json = #"{"sites":[{"blog_id":"151350359","feed_id":"125032644","name":"HITMANSLADE","description":"Hitmanslade","URL":"https://hitmanslade.wordpress.com"}]}"#
        XCTAssertNil(BrowseStore.recommended(from: Data(json.utf8))?.first?.about)
    }

    func testACancelledLoadChangesNothingAndTheNextOneLoads() async {
        let api = FakeAPI()
        api.answers["read/following/mine"] = followingZeldman
        api.answers["freshly-pressed"] = picksJSON
        api.answers["read/recommendations/sites"] = recommendedJSON
        api.answers["read/tags"] = #"{"tags":[]}"#
        api.answers["read/interests"] = #"{"interests":[]}"#
        let subs = api.store()
        let browse = BrowseStore { try await api.send($0, $1, $2, $3) }
        var task: Task<Void, Never>?
        api.during["freshly-pressed"] = { task?.cancel() } // the palette's field gets a letter
        task = Task { await browse.load(subs) }
        await task?.value
        XCTAssertNil(browse.picks)
        XCTAssertTrue(browse.failed.isEmpty, "a cancelled load isn't a failure")

        await browse.load(subs) // the field is cleared: Browse shows again
        XCTAssertEqual(browse.picks?.count, 2)
        XCTAssertEqual(browse.recommended?.count, 2)
    }

    func testWithoutYourListItOffersNothingToFollow() async {
        let api = FakeAPI()
        api.failing = ["read/following/mine"]
        api.answers["read/following/mine"] = followingZeldman
        api.answers["freshly-pressed"] = picksJSON
        let subs = api.store()
        let browse = BrowseStore { try await api.send($0, $1, $2, $3) }
        await browse.load(subs)
        XCTAssertEqual(browse.picks, [])
        XCTAssertEqual(browse.failed, [.picks, .recommended, .topics])
        XCTAssertEqual(browse.recommended, [])

        api.failing = []
        await browse.load(subs, force: true) // Try Again
        XCTAssertEqual(browse.picks?.count, 2)
    }

    func testSignOutDropsTheLastAccountsLists() async {
        let api = FakeAPI()
        api.answers["read/following/mine"] = followingZeldman
        api.answers["freshly-pressed"] = picksJSON
        let subs = api.store()
        let browse = BrowseStore { try await api.send($0, $1, $2, $3) }
        api.during["freshly-pressed"] = { browse.reset() }
        await browse.load(subs)
        XCTAssertNil(browse.picks, "an answer for the account that signed out isn't shown")
    }

    private func fullAPI() -> FakeAPI {
        let api = FakeAPI()
        api.answers["read/following/mine"] = followingZeldman
        api.answers["freshly-pressed"] = picksJSON
        api.answers["read/recommendations/sites"] = recommendedJSON
        api.answers["read/tags/photography/cards"] = topicJSON
        api.answers["read/tags"] = #"{"tags":[]}"#
        api.answers["read/interests"] = #"{"interests":[{"title":"Photography","slug":"photography"}]}"#
        return api
    }

    private func tempCache() -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("browse-test-\(UUID().uuidString).json")
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    func testEachSectionShowsWithoutWaitingForTheSlowOnes() async {
        let api = fullAPI()
        let subs = api.store()
        let browse = BrowseStore { try await api.send($0, $1, $2, $3) }
        var whilePicksLoad: [String]?
        var topicWhilePicksLoad: [String]?
        api.during["freshly-pressed"] = { // Editor's picks is the slow one
            try? await Task.sleep(for: .milliseconds(200))
            whilePicksLoad = browse.recommended?.map(\.name)
            topicWhilePicksLoad = browse.topicSites["photography"]?.map(\.name)
        }
        await browse.load(subs)
        XCTAssertEqual(whilePicksLoad, ["Filosofa's Word", "conradbrunstrom"])
        XCTAssertEqual(topicWhilePicksLoad, ["Tim Jeffers Photography"])
        XCTAssertEqual(browse.picks?.count, 2)
    }

    func testReopeningShowsTheLastListsAtOnceThenNewOnes() async {
        let cache = tempCache()
        let first = fullAPI()
        await BrowseStore(send: { try await first.send($0, $1, $2, $3) }, cacheURL: cache, owner: { 7 }).load(first.store())

        // A relaunch: new stores, and Editor's picks is slow to answer.
        let api = fullAPI()
        let subs = api.store()
        let browse = BrowseStore(send: { try await api.send($0, $1, $2, $3) }, cacheURL: cache, owner: { 7 })
        var shownBeforeAnyAnswer: [String]?
        var topicBeforeAnyAnswer: [String]?
        api.during["read/following/mine"] = {
            shownBeforeAnyAnswer = browse.picks?.map(\.name)
            topicBeforeAnyAnswer = browse.topicSites[browse.topic?.slug ?? ""]?.map(\.name)
        }
        api.failing = ["freshly-pressed"]
        await browse.load(subs)
        XCTAssertEqual(shownBeforeAnyAnswer, ["Ephemeral New York", "bluejayblog"])
        XCTAssertEqual(topicBeforeAnyAnswer, ["Tim Jeffers Photography"])
        XCTAssertEqual(browse.picks?.count, 2, "a list that fails to refresh keeps the one showing")
        XCTAssertFalse(browse.failed.contains(.picks))
    }

    func testSignOutRemovesTheListsFromDisk() async {
        let cache = tempCache()
        let api = fullAPI()
        let browse = BrowseStore(send: { try await api.send($0, $1, $2, $3) }, cacheURL: cache, owner: { 7 })
        await browse.load(api.store())
        XCTAssertTrue(FileManager.default.fileExists(atPath: cache.path))
        browse.reset()
        XCTAssertFalse(FileManager.default.fileExists(atPath: cache.path))
    }

    func testTheCacheIsInTheAppsOwnCachesFolder() {
        XCTAssertTrue(BrowseStore.defaultCacheURL.path.contains("/Library/Caches/"))
        XCTAssertFalse(BrowseStore.defaultCacheURL.path.contains("Application Support"))
    }

    func testAnotherAccountNeverSeesTheLastOnesListsFromDisk() async {
        let cache = tempCache()
        let first = fullAPI()
        await BrowseStore(send: { try await first.send($0, $1, $2, $3) }, cacheURL: cache, owner: { 7 }).load(first.store())

        let api = fullAPI()
        api.answers["freshly-pressed"] = #"{"posts":[]}"#
        for (name, owner) in [("another account", 8 as Int?), ("an account not known yet", nil)] {
            let browse = BrowseStore(send: { try await api.send($0, $1, $2, $3) }, cacheURL: cache, owner: { owner })
            var shown: [SiteCandidate]?
            api.during["read/following/mine"] = { shown = browse.picks }
            await browse.load(api.store())
            XCTAssertNil(shown, name)
            XCTAssertEqual(browse.picks, [], name)
        }
    }

    func testACachedTopicThatIsNoLongerOfferedMovesToTheFirstOne() async {
        let cache = tempCache()
        let first = fullAPI()
        await BrowseStore(send: { try await first.send($0, $1, $2, $3) }, cacheURL: cache, owner: { 7 }).load(first.store())

        let api = fullAPI()
        api.answers["read/interests"] = #"{"interests":[{"title":"Food","slug":"food"}]}"#
        api.answers["read/tags/food/cards"] = topicJSON
        let browse = BrowseStore(send: { try await api.send($0, $1, $2, $3) }, cacheURL: cache, owner: { 7 })
        await browse.load(api.store())
        XCTAssertEqual(browse.topic?.slug, "food")
        XCTAssertEqual(browse.topicSites["food"]?.count, 1)
        XCTAssertFalse(browse.failed.contains(.topic))
    }

    func testCancellingARefreshKeepsTheListsShowing() async {
        let api = fullAPI()
        let subs = api.store()
        let browse = BrowseStore { try await api.send($0, $1, $2, $3) }
        await browse.load(subs)
        let task = Task { await browse.load(subs, force: true) }
        task.cancel()
        await task.value
        XCTAssertEqual(browse.picks?.count, 2, "a refresh cancelled before it starts clears nothing")
    }

    func testTheFullPicksAreNotReplacedByTheFirstTen() async {
        let api = fullAPI()
        let subs = api.store()
        let browse = BrowseStore { try await api.send($0, $1, $2, $3) }
        api.during["freshly-pressed?number=10"] = { try? await Task.sleep(for: .milliseconds(150)) } // the 10 answer last
        api.answers["freshly-pressed?number=10"] = #"{"posts":[]}"#
        await browse.load(subs)
        XCTAssertEqual(browse.picks?.count, 2)
    }

    // MARK: Magazine: each site shown by a post

    func testAPickIsShownByThePostTheEditorsPicked() {
        let json = """
        {"posts":[{"ID":901,"site_ID":97502480,"site_name":"Ivor.Plumber/Poet","site_URL":"https://ivors20.wordpress.com",
          "title":"Infatigable (a Haiku)","date":"2026-12-16T16:13:43+11:00","URL":"https://ivors20.wordpress.com/2026/12/16/x/",
          "featured_image":"https://ivors20.wordpress.com/wp-content/uploads/2026/12/butterfly-2.png","post_thumbnail":null},
         {"ID":"77","site_ID":19988130,"site_name":"bluejayblog","site_URL":"https://bluejayblog.wordpress.com","title":"Self-Assessment",
          "featured_image":"","post_thumbnail":false,
          "content":"<p><img src=\\"https://s0.wp.com/wp-content/mu-plugins/wpcom-smileys/twemoji/2/svg/1f642.svg\\"><img class=\\"x\\" src=\\"https://bluejayblog.files.wordpress.com/2026/12/jay.jpg?w=1024\\"></p>"}]}
        """
        let picks = BrowseStore.picks(from: Data(json.utf8))!
        XCTAssertEqual(picks[0].story?.title, "Infatigable (a Haiku)")
        XCTAssertEqual(picks[0].story?.postID, 901)
        XCTAssertEqual(picks[0].story?.image, "https://ivors20.wordpress.com/wp-content/uploads/2026/12/butterfly-2.png")
        // No featured image: the first real picture in the post, not an emoji.
        XCTAssertEqual(picks[1].story?.image, "https://bluejayblog.files.wordpress.com/2026/12/jay.jpg?w=1024")
        XCTAssertEqual(picks[1].story?.postID, 77)
    }

    func testOtherSitesAreShownByTheirNewestPostOnceItsIn() async {
        let api = fullAPI()
        api.answers["read/sites/15107025/posts"] = """
        {"found":1,"posts":[{"ID":5,"title":"♫ Christmas 1914 ♫ (Annual Redux)","date":"2026-12-23T08:00:00+00:00",
          "featured_image":"https://jilldennison.com/wp-content/uploads/2026/12/1914.jpg"}]}
        """
        api.answers["read/sites/50614718/posts"] = #"{"found":0,"posts":[]}"#
        let subs = api.store()
        let browse = BrowseStore { try await api.send($0, $1, $2, $3) }
        await browse.load(subs)
        let filosofa = browse.recommended!.first { $0.name == "Filosofa's Word" }!
        XCTAssertEqual(browse.story(for: filosofa)?.title, "♫ Christmas 1914 ♫ (Annual Redux)")
        XCTAssertEqual(browse.story(for: filosofa)?.dateValue, Date(timeIntervalSince1970: 1_798_012_800))
        let conrad = browse.recommended!.first { $0.name == "conradbrunstrom" }!
        XCTAssertNil(browse.story(for: conrad), "no posts: the row keeps showing the site")
        XCTAssertTrue(api.calls.filter { $0.path.contains("/posts") }.allSatisfy { $0.path.hasSuffix("?number=1") },
                      "only the newest post of each")
    }

    func testStoriesComeBackFromDiskWithTheLists() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("browse-\(UUID()).json")
        defer { try? FileManager.default.removeItem(at: url) }
        let api = fullAPI()
        api.answers["read/sites/15107025/posts"] = #"{"posts":[{"ID":5,"title":"Christmas 1914"}]}"#
        let browse = BrowseStore(send: { try await api.send($0, $1, $2, $3) }, cacheURL: url, owner: { 7 })
        await browse.load(api.store())

        let offline = FakeAPI()
        offline.offline = true
        let again = BrowseStore(send: { try await offline.send($0, $1, $2, $3) }, cacheURL: url, owner: { 7 })
        await again.load(offline.store())
        let filosofa = try XCTUnwrap(again.recommended?.first { $0.name == "Filosofa's Word" })
        XCTAssertEqual(again.story(for: filosofa)?.title, "Christmas 1914")
    }

    func testTheLeadIsTheFirstStoryWithAPicture() {
        let sites = (1...7).map { SiteCandidate(blogID: $0, name: "S\($0)", siteURL: "https://s\($0).blog", followURL: "https://s\($0).blog") }
        XCTAssertEqual(BrowseList.leadFirst(sites) { $0.blogID == 3 }.map(\.blogID), [3, 1, 2, 4, 5, 6, 7])
        XCTAssertEqual(BrowseList.leadFirst(sites) { $0.blogID == 7 }.map(\.blogID), [1, 2, 3, 4, 5, 6, 7], "only from the first five")
        XCTAssertEqual(BrowseList.leadFirst(sites) { _ in false }.map(\.blogID), [1, 2, 3, 4, 5, 6, 7])
    }

    func testAStoryIsReplacedByTheSitesNewerPostOnTheNextLoad() async throws {
        let url = tempCache()
        let api = fullAPI()
        api.answers["read/sites/15107025/posts"] = #"{"posts":[{"ID":5,"title":"Christmas 1914"}]}"#
        let browse = BrowseStore(send: { try await api.send($0, $1, $2, $3) }, cacheURL: url, owner: { 7 })
        await browse.load(api.store())

        api.answers["read/sites/15107025/posts"] = #"{"posts":[{"ID":6,"title":"Boxing Day"}]}"#
        let again = BrowseStore(send: { try await api.send($0, $1, $2, $3) }, cacheURL: url, owner: { 7 })
        await again.load(api.store())
        let filosofa = try XCTUnwrap(again.recommended?.first { $0.name == "Filosofa's Word" })
        XCTAssertEqual(again.story(for: filosofa)?.title, "Boxing Day")
    }

    func testWordPressComImagesAreAskedForAtTheSizeShown() {
        let wp = BrowseStory(title: "x", image: "https://a.files.wordpress.com/2026/12/p.jpg?w=1024&h=768&ssl=1")
        XCTAssertEqual(wp.image(width: 52)?.absoluteString, "https://a.files.wordpress.com/2026/12/p.jpg?ssl=1&w=104")
        let other = BrowseStory(title: "x", image: "https://example.com/p.jpg?w=1024")
        XCTAssertEqual(other.image(width: 52)?.absoluteString, "https://example.com/p.jpg?w=1024", "another host's own sizes stay")
    }
}

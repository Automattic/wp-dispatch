import XCTest
@testable import DispatchApp

/// The Automattic tab shows only for accounts that can read Automattic's P2s.
@MainActor
final class P2AccessTests: XCTestCase {
    private var defaults: UserDefaults!
    private let suite = "P2AccessTests"

    override func setUp() async throws {
        defaults = UserDefaults(suiteName: suite)
        defaults.removePersistentDomain(forName: suite)
    }

    override func tearDown() async throws {
        defaults.removePersistentDomain(forName: suite)
    }

    private func access(_ api: FakeAPI) -> P2Access {
        P2Access(send: { try await api.send($0, $1, $2, $3) }, defaults: defaults)
    }

    func testReadsTheAutomatticFeedsAnswer() {
        XCTAssertEqual(P2Access.decide(a8c: Data(#"{"posts":[{"ID":1}]}"#.utf8)), true)
        // What WordPress.com gives an account outside Automattic: an empty list.
        XCTAssertEqual(P2Access.decide(a8c: Data(#"{"date_range":{},"number":0,"posts":[]}"#.utf8)), false)
        XCTAssertEqual(P2Access.decide(a8c: Data(#"{"error":"unauthorized","message":"No."}"#.utf8)), false)
        // A server error or something unreadable isn't an answer.
        XCTAssertNil(P2Access.decide(a8c: Data(#"{"error":"http_request_failed"}"#.utf8)))
        XCTAssertNil(P2Access.decide(a8c: Data("<html>".utf8)))
        XCTAssertNil(P2Access.decide(a8c: Data("{}".utf8)))
    }

    func testStartsHiddenForANewAccount() {
        XCTAssertFalse(access(FakeAPI()).available)
    }

    func testFollowingAP2IsEnoughWithoutAsking() async {
        let api = FakeAPI()
        let p2 = access(api)
        let answer = await p2.check(followsP2: true)
        XCTAssertEqual(answer, true)
        XCTAssertTrue(p2.available)
        XCTAssertTrue(api.calls.isEmpty)
    }

    func testNoP2sAndAnEmptyAutomatticFeedHidesTheTab() async {
        let api = FakeAPI()
        api.answers["read/a8c"] = #"{"number":0,"posts":[]}"#
        let p2 = access(api)
        let answer = await p2.check(followsP2: false)
        XCTAssertEqual(answer, false)
        XCTAssertFalse(p2.available)
        XCTAssertEqual(api.calls.map(\.path), ["read/a8c?number=1"])
    }

    func testAnAutomatticianWhoFollowsNoP2sStillGetsTheTab() async {
        let api = FakeAPI()
        api.answers["read/a8c"] = #"{"posts":[{"ID":7}]}"#
        let p2 = access(api)
        let answer = await p2.check(followsP2: false)
        XCTAssertEqual(answer, true)
        XCTAssertTrue(p2.available)
    }

    func testNoAnswerKeepsTheLastOne() async {
        let api = FakeAPI()
        let p2 = access(api)
        await p2.check(followsP2: true)
        api.offline = true
        let answer = await p2.check(followsP2: false)
        XCTAssertNil(answer)
        XCTAssertTrue(p2.available)
    }

    func testTheAnswerIsKeptForTheNextLaunch() async {
        await access(FakeAPI()).check(followsP2: true)
        XCTAssertTrue(access(FakeAPI()).available)
    }

    func testSignOutForgetsItAndDropsAnAnswerStillOnItsWay() async {
        let api = FakeAPI()
        api.answers["read/a8c"] = #"{"posts":[{"ID":7}]}"#
        let p2 = access(api)
        api.during["read/a8c"] = { p2.reset() }
        let answer = await p2.check(followsP2: false)
        XCTAssertNil(answer)
        XCTAssertFalse(p2.available)
        XCTAssertNil(defaults.object(forKey: P2Access.key))
    }

    func testAnAnswerStartedBeforeSignOutIsDropped() async {
        // The Reader reads `account` before loading the followed sites; a sign-out during that load
        // means the sites (and their P2s) were the last account's.
        let p2 = access(FakeAPI())
        let before = p2.account
        p2.reset()
        let answer = await p2.check(followsP2: true, since: before)
        XCTAssertNil(answer)
        XCTAssertFalse(p2.available)
        XCTAssertNil(defaults.object(forKey: P2Access.key))
    }

    func testNoAnswerLeavesItToAskAgain() async {
        let api = FakeAPI()
        let p2 = access(api)
        api.offline = true
        await p2.check(followsP2: false)
        XCTAssertTrue(p2.unresolved)
        api.offline = false
        api.answers["read/a8c"] = #"{"posts":[{"ID":7}]}"#
        let answer = await p2.check(followsP2: false)
        XCTAssertEqual(answer, true)
        XCTAssertFalse(p2.unresolved)
    }

    func testDemoRendersAssumeP2sAndKeepNothing() async {
        let api = FakeAPI()
        api.answers["read/a8c"] = #"{"posts":[]}"#
        let p2 = P2Access(send: { try await api.send($0, $1, $2, $3) }, defaults: nil, assumed: true)
        XCTAssertTrue(p2.available)
        await p2.check(followsP2: false)
        XCTAssertFalse(p2.available)
    }
}

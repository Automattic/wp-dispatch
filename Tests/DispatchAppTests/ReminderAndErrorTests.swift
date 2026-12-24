import XCTest
@testable import DispatchApp

final class ReminderTitleTests: XCTestCase {
    func testLeadsWithThePostAndDropsTheDanglingOn() throws {
        let note = try decode(Note.self, noteJSON(headline: "Theo Brandt mentioned you on Design crit, week 42",
                                                  user: "Theo Brandt", post: "Design crit, week 42"))
        let t = Reminder.titles(for: note)
        XCTAssertEqual(t.title, "Design crit, week 42")
        XCTAssertEqual(t.subtitle, "Theo Brandt mentioned you")
    }

    func testDropsTheDanglingTo() throws {
        let note = try decode(Note.self, noteJSON(headline: "Ana replied to Launch notes", user: "Ana", post: "Launch notes"))
        let t = Reminder.titles(for: note)
        XCTAssertEqual(t.title, "Launch notes")
        XCTAssertEqual(t.subtitle, "Ana replied")
    }

    func testWithoutAPostTheWholeLineIsTheTitle() throws {
        let note = try decode(Note.self, noteJSON(type: "follow", headline: "Ana followed your blog on", user: "Ana"))
        let t = Reminder.titles(for: note)
        // No post, so nothing follows "on" and it isn't dangling: it stays.
        XCTAssertEqual(t.title, "Ana followed your blog on")
        XCTAssertNil(t.subtitle)
    }

    func testIDsKeepOneReminderPerItem() throws {
        let note = try decode(Note.self, noteJSON(id: 99, headline: "x"))
        XCTAssertEqual(Reminder.id(note: note), "n99")
        let post = try decode(ReaderPost.self, #"{"ID":5,"site_ID":6}"#)
        XCTAssertEqual(Reminder.id(post: post), "p6-5")
    }
}

final class FriendlyErrorTests: XCTestCase {
    func testOffline() {
        XCTAssertEqual(friendly(URLError(.notConnectedToInternet)), "You're offline. Dispatch will catch up when you're back.")
        XCTAssertEqual(friendly(URLError(.dataNotAllowed)), "You're offline. Dispatch will catch up when you're back.")
    }

    func testSlowAndUnreachable() {
        XCTAssertEqual(friendly(URLError(.timedOut)), "WordPress.com is taking too long to answer.")
        for code: URLError.Code in [.cannotFindHost, .cannotConnectToHost, .networkConnectionLost, .dnsLookupFailed] {
            XCTAssertEqual(friendly(URLError(code)), "Couldn't reach WordPress.com.", "\(code)")
        }
    }

    func testUnexpectedResponse() {
        struct Shape: Decodable { let id: Int }
        do {
            _ = try decode(Shape.self, "[]")
            XCTFail("should not decode")
        } catch {
            XCTAssertEqual(friendly(error), "WordPress.com sent back something Dispatch didn't expect.")
        }
    }

    func testWordPressComMessagePassesThrough() {
        XCTAssertEqual(friendly(APIError(message: "You can't like your own post.")), "You can't like your own post.")
    }

    func testOtherURLErrorsUseTheSystemWording() {
        let error = URLError(.badServerResponse)
        XCTAssertEqual(friendly(error), error.localizedDescription)
    }
}

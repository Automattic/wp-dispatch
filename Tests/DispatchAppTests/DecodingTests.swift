import XCTest
@testable import DispatchApp

final class NoteDecodingTests: XCTestCase {
    func testHeadlineSplitsIntoActorActionAndTarget() throws {
        let note = try decode(Note.self, noteJSON(headline: "Theo Brandt mentioned you on Design crit, week 42",
                                                  user: "Theo Brandt", post: "Design crit, week 42"))
        XCTAssertEqual(note.actor, "Theo Brandt")
        XCTAssertEqual(note.action, "mentioned you on")
        XCTAssertEqual(note.target, "Design crit, week 42")
        XCTAssertEqual(note.kind, .mention)
        XCTAssertEqual(note.excerpt, "An excerpt.")
        XCTAssertTrue(note.isUnread)
        XCTAssertNotNil(note.date)
        XCTAssertEqual(note.meta?.ids?.comment, 30)
    }

    func testKinds() throws {
        func kind(_ type: String, _ headline: String = "Ana replied") throws -> Note.Kind {
            try decode(Note.self, noteJSON(type: type, headline: headline, user: "Ana")).kind
        }
        XCTAssertEqual(try kind("comment"), .comment)
        XCTAssertEqual(try kind("automattcher"), .mention)
        XCTAssertEqual(try kind("like"), .like)
        XCTAssertEqual(try kind("comment_like"), .like)
        XCTAssertEqual(try kind("follow"), .follow)
        XCTAssertEqual(try kind("subscriber"), .follow)
        XCTAssertEqual(try kind("achievement"), .other)
    }

    func testReadAndMissingFields() throws {
        let read = try decode(Note.self, noteJSON(read: 1, headline: "Ana liked your post"))
        XCTAssertFalse(read.isUnread)
        // Only `id` is required; anything else missing still decodes.
        let bare = try decode(Note.self, #"{"id":7}"#)
        XCTAssertFalse(bare.isUnread)
        XCTAssertNil(bare.actor)
        XCTAssertNil(bare.target)
        XCTAssertEqual(bare.action, "")
        XCTAssertEqual(bare.kind, .other)
    }

    func testRangesPastTheHeadlineAreIgnored() throws {
        let json = #"{"id":1,"subject":[{"text":"Ana","ranges":[{"type":"user","indices":[0,99]}]}]}"#
        XCTAssertNil(try decode(Note.self, json).actor)
    }

    func testPeopleAreBodyBlocksWithOneUserRange() throws {
        let body = """
        [{"text":"Ana","ranges":[{"type":"user","indices":[0,3]}],"media":[{"url":"https://example.com/ana.png"}]},
         {"text":"Ben","ranges":[{"type":"user","indices":[0,3]}]},
         {"text":"Not a person","ranges":[{"type":"post","indices":[0,3]}]}]
        """
        let note = try decode(Note.self, noteJSON(type: "like", headline: "Ana and 1 other liked your post", user: "Ana", body: body))
        XCTAssertEqual(note.people.map(\.name), ["Ana", "Ben"])
        XCTAssertEqual(note.people.first?.avatar, "https://example.com/ana.png")
        XCTAssertNil(note.people.last?.avatar)
    }
}

final class ReaderPostDecodingTests: XCTestCase {
    func testLooseTypes() throws {
        // String IDs, a 0/1 like, `[]` for a missing icon, a numeric view count, comments under `discussion`.
        let post = try decode(ReaderPost.self, """
        {"ID":"42","site_ID":"7","title":"Hello","i_like":1,"like_count":"3","site_icon":[],
         "views":19000,"is_seen":0,"discussion":{"comment_count":5},"word_count":460}
        """)
        XCTAssertEqual(post.postID, 42)
        XCTAssertEqual(post.site_ID, 7)
        XCTAssertEqual(post.id, "7-42")
        XCTAssertEqual(post.i_like, true)
        XCTAssertEqual(post.like_count, 3)
        XCTAssertNil(post.site_icon)
        XCTAssertEqual(post.views, 19000.formatted(.number.notation(.compactName)))
        XCTAssertEqual(post.is_seen, false)
        XCTAssertEqual(post.comment_count, 5)
        XCTAssertEqual(post.readingTime, "2 min")
        XCTAssertFalse(post.isExternal)
    }

    func testStrictTypesAndViewsAsText() throws {
        let post = try decode(ReaderPost.self, #"{"ID":1,"site_ID":2,"i_like":false,"views":"19K","comment_count":4,"is_seen":true}"#)
        XCTAssertEqual(post.i_like, false)
        XCTAssertEqual(post.views, "19K")
        XCTAssertEqual(post.comment_count, 4)
        XCTAssertEqual(post.is_seen, true)
        XCTAssertNil(post.readingTime)
    }

    func testEmptyObjectStillDecodes() throws {
        let post = try decode(ReaderPost.self, "{}")
        XCTAssertEqual(post.postID, 0)
        XCTAssertNil(post.title)
        XCTAssertFalse(post.isXPost)
    }

    func testXPost() throws {
        let post = try decode(ReaderPost.self, """
        {"ID":1,"site_ID":2,"title":"X-post: Roadmap","URL":"https://designp2.wordpress.com/x",
         "content":"<p>X-post from <a href=\\"https://research.wordpress.com\\" title=\\"A8c Research\\">+researchp2</a>: hi</p>",
         "metadata":[{"key":"xpost_origin","value":"11:22"},{"key":"_xpost_original_permalink","value":"https://researchp2.wordpress.com/r"},{"id":5}]}
        """)
        XCTAssertTrue(post.isXPost)
        XCTAssertEqual(post.xpostOrigin?.site, 11)
        XCTAssertEqual(post.xpostOrigin?.post, 22)
        XCTAssertEqual(post.xpostSource.handle, "+researchp2")
        XCTAssertEqual(post.xpostSource.name, "A8c Research")
        XCTAssertEqual(post.xpostTitle, "Roadmap")
        XCTAssertEqual(post.destinationHandle, "+designp2")
    }

    func testRoundTripsForSavedPosts() throws {
        // Saved posts are written to reader.json with the synthesized encoder and read back with the lenient decoder.
        let post = try decode(ReaderPost.self, #"{"ID":5,"site_ID":6,"title":"Kept","i_like":true,"comment_count":2}"#)
        let again = try JSONDecoder().decode(ReaderPost.self, from: JSONEncoder().encode(post))
        XCTAssertEqual(again.id, post.id)
        XCTAssertEqual(again.title, "Kept")
        XCTAssertEqual(again.i_like, true)
        XCTAssertEqual(again.comment_count, 2)
    }
}

final class CommentDecodingTests: XCTestCase {
    func testTopLevelCommentHasParentFalse() throws {
        let c = try decode(PostComment.self, #"{"ID":3,"parent":false,"content":"<p>Hi &amp; bye</p>","like_count":2,"i_like":true}"#)
        XCTAssertEqual(c.id, 3)
        XCTAssertNil(c.parentID)
        XCTAssertEqual(c.text, "Hi & bye")
        XCTAssertEqual(c.likeCount, 2)
        XCTAssertTrue(c.iLike)
    }

    func testReplyHasParentObject() throws {
        let c = try decode(PostComment.self, #"{"ID":4,"parent":{"ID":3,"type":"comment"},"content":"Yes"}"#)
        XCTAssertEqual(c.parentID, 3)
        XCTAssertEqual(c.likeCount, 0)
        XCTAssertFalse(c.iLike)
    }

    func testParagraphsSurviveAndSnippetIsOneLine() throws {
        let c = try decode(PostComment.self, #"{"ID":5,"content":"<p>One</p><p>Two</p>"}"#)
        XCTAssertTrue(c.text.contains("\n"), c.text)
        XCTAssertFalse(c.snippet.contains("\n"))
    }

    func testMissingIDFails() {
        XCTAssertThrowsError(try decode(PostComment.self, #"{"content":"x"}"#))
    }
}

import XCTest
@testable import DispatchApp

/// A banner outlives sign-out, so it must never act with another account's token.
final class BannerAccountTests: XCTestCase {
    private func comment() throws -> Note {
        try decode(Note.self, noteJSON(id: 7, headline: "Ana replied to Launch notes", user: "Ana", post: "Launch notes"))
    }

    func testABannerCarriesItsAccount() throws {
        let info = Alerts.userInfo(for: try comment(), account: 111)
        XCTAssertEqual(info["account"] as? Int, 111)
        XCTAssertEqual(info["post"] as? Int, 20)
    }

    func testOnlyTheAccountItWasDeliveredToCanUseIt() throws {
        let delivered = Alerts.userInfo(for: try comment(), account: 111)["account"] as? Int
        XCTAssertTrue(Alerts.belongs(delivered, to: 111))
        XCTAssertFalse(Alerts.belongs(delivered, to: 222), "signed in as someone else since")
        XCTAssertFalse(Alerts.belongs(delivered, to: nil), "signed out, or not sure who is signed in yet")
    }

    func testABannerWithoutAnAccountIsNobodys() throws {
        let old = Alerts.userInfo(for: try comment(), account: nil)
        XCTAssertNil(old["account"])
        XCTAssertFalse(Alerts.belongs(old["account"] as? Int, to: 111))
        XCTAssertFalse(Alerts.canReply(try comment(), account: nil), "no Reply until we know whose it is")
        XCTAssertTrue(Alerts.canReply(try comment(), account: 111))
    }

    func testSignOutClearsTheAccountsBannersButNotReminders() {
        for id in ["note-7", "summary-1766400000.0", "reply-failed-7"] { XCTAssertTrue(Alerts.isAccountBanner(id), id) }
        for id in ["reminder-n7", "session-expired"] { XCTAssertFalse(Alerts.isAccountBanner(id), id) }
    }
}

/// A late invalid_token for an account that's gone must not sign out the one that replaced it.
final class SessionExpiryTests: XCTestCase {
    func testOnlyTheCurrentTokenFailingEndsTheSession() {
        XCTAssertTrue(Store.failureEndsSession(sent: "a", current: "a"))
        XCTAssertFalse(Store.failureEndsSession(sent: "a", current: "b"), "switched accounts while it was in flight")
        XCTAssertFalse(Store.failureEndsSession(sent: "a", current: nil), "already signed out")
        XCTAssertFalse(Store.failureEndsSession(sent: nil, current: nil))
    }
}

/// Sign-out removes the saved token from disk, or says it couldn't.
final class CredentialRemovalTests: XCTestCase {
    private var dir: URL!
    private var file: URL { dir.appendingPathComponent("credentials.json") }

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("dispatch-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try Data(#"{"token":"abc","tokenExpires":"1","other":"keep"}"#.utf8).write(to: file)
    }

    override func tearDownWithError() throws {
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dir.path)
        try FileManager.default.removeItem(at: dir)
    }

    private func saved() throws -> [String: String] {
        try JSONDecoder().decode([String: String].self, from: Data(contentsOf: file))
    }

    func testRemovesOnlyTheKeys() throws {
        try Credentials.remove(["token", "tokenExpires"], from: file)
        XCTAssertEqual(try saved(), ["other": "keep"])
    }

    func testWhenTheFileCanBeNeitherRewrittenNorDeletedItThrows() throws {
        // A read-only folder: the atomic rewrite can't make its temporary file, and the file can't be deleted.
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: dir.path)
        XCTAssertThrowsError(try Credentials.remove(["token", "tokenExpires"], from: file))
        XCTAssertEqual(try saved()["token"], "abc", "the token is still on disk, so sign-out must not report success")
    }

    func testAFolderItCantLookInIsNotSignedOut() throws {
        // fileExists says no here, but the token is still there.
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: dir.path)
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
        XCTAssertThrowsError(try Credentials.remove(["token", "tokenExpires"], from: file))
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dir.path)
        XCTAssertEqual(try saved()["token"], "abc")
    }

    func testNoFileIsAlreadySignedOut() throws {
        try FileManager.default.removeItem(at: file)
        XCTAssertNoThrow(try Credentials.remove(["token"], from: file))
    }
}

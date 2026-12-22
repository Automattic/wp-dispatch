import XCTest
@testable import DispatchApp

/// Drives the sign-in listener the way the browser would, without a browser or WordPress.com.
@MainActor
final class OAuthListenerTests: XCTestCase {
    /// Starts a sign-in and hands back the callback's port and state once the listener is up.
    private func start(_ oauth: OAuth) async -> (task: Task<OAuth.Token, Error>, port: String, state: String) {
        var opened: URL?
        let task = Task { try await oauth.authorize(open: { opened = $0 }) }
        while opened == nil { try? await Task.sleep(for: .milliseconds(20)) }
        let items = URLComponents(url: opened!, resolvingAgainstBaseURL: false)!.queryItems!
        let redirect = URL(string: items.first { $0.name == "redirect_uri" }!.value!)!
        return (task, String(redirect.port!), items.first { $0.name == "state" }!.value!)
    }

    private func get(_ port: String, _ path: String) async throws -> String {
        let (data, _) = try await URLSession.shared.data(from: URL(string: "http://localhost:\(port)\(path)")!)
        return String(decoding: data, as: UTF8.self)
    }

    func testCallbackPageDropsTheTokenFromTheAddressBar() async throws {
        let (task, port, state) = await start(OAuth())
        let page = try await get(port, "/callback")
        XCTAssertTrue(page.contains("history.replaceState"))
        XCTAssertFalse(page.contains("location.replace"))
        _ = try await get(port, "/token?access_token=t&state=\(state)")
        _ = try await task.value
    }

    func testOnlyTheMatchingStateFinishes() async throws {
        let (task, port, state) = await start(OAuth())
        let stray = try await get(port, "/token?access_token=stray&state=wrong")
        XCTAssertTrue(stray.contains("Couldn’t connect"))
        let page = try await get(port, "/token?access_token=good&expires_in=60&state=\(state)")
        XCTAssertTrue(page.contains("Dispatch is connected"))
        let token = try await task.value
        XCTAssertEqual(token.value, "good")
        XCTAssertNotNil(token.expires)
    }

    func testDenialIsEscapedAndEndsTheAttempt() async throws {
        let (task, port, state) = await start(OAuth())
        let page = try await get(port, "/callback?error=access_denied&error_description=%3Cscript%3Ex%3C/script%3E&state=\(state)")
        XCTAssertTrue(page.contains("&lt;script&gt;x&lt;/script&gt;"))
        XCTAssertFalse(page.contains("<script>x</script>"))
        do { _ = try await task.value; XCTFail("expected a denial") } catch {}
    }
}

import Foundation

/// Whether the signed-in account can read Automattic's P2s. Only Automatticians can, so for everyone
/// else the Reader has no Automattic tab and the ←/→ walk skips it.
///
/// Yes when a site you follow is a P2. Otherwise WordPress.com's Automattic feed (read/a8c) settles it:
/// posts mean yes, and an empty list or a refusal means no. No answer (offline, a timeout) changes
/// nothing. The last answer is kept, so the tab doesn't come and go at launch.
@MainActor
final class P2Access {
    typealias Send = SubscriptionStore.Send

    private(set) var available: Bool
    private let send: Send
    /// Where the last answer is kept. Nil for demo renders, which mustn't touch the real one.
    private let defaults: UserDefaults?
    /// Bumped at sign-out: an answer that started for the last account is dropped when it returns.
    /// Callers read it before their own requests (the list of followed sites) and pass it to `check`.
    private(set) var account = 0
    /// The last check got no answer: the next refresh asks again.
    private(set) var unresolved = true
    static let key = "readerHasP2s"

    /// `assumed`: the answer before any is known, when nothing is kept (demo data follows P2s).
    init(send: @escaping Send, defaults: UserDefaults? = .standard, assumed: Bool = false) {
        self.send = send
        self.defaults = defaults
        available = defaults?.object(forKey: Self.key) as? Bool ?? assumed
    }

    /// `followsP2`: the list of sites you follow came back with a P2 in it.
    /// Returns the answer, or nil when there wasn't one (no answer, or it was for a signed-out account).
    /// `since`: the `account` read before the caller's own request; an answer for an account since signed out is dropped.
    @discardableResult
    func check(followsP2: Bool, since: Int? = nil) async -> Bool? {
        let account = since ?? self.account
        guard account == self.account else { return nil }
        let answer: Bool?
        if followsP2 {
            answer = true
        } else {
            let data = try? await send("read/a8c?number=1", "v1.2", "GET", nil)
            answer = data.flatMap(Self.decide(a8c:))
        }
        guard account == self.account else { return nil }
        guard let answer else { unresolved = true; return nil }
        unresolved = false
        available = answer
        defaults?.set(answer, forKey: Self.key)
        return answer
    }

    /// Signed out: the next account starts with no Automattic tab until it's known to have P2s.
    func reset() {
        account += 1
        available = false
        unresolved = true
        defaults?.removeObject(forKey: Self.key)
    }

    /// What read/a8c's answer says: posts → yes; an empty list (what an account outside Automattic gets)
    /// or a refusal → no; anything else, a server error included → no answer.
    nonisolated static func decide(a8c data: Data) -> Bool? {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        if let posts = json["posts"] as? [Any] { return !posts.isEmpty }
        if let error = json["error"] as? String, refusals.contains(error) { return false }
        return nil
    }

    nonisolated static let refusals: Set<String> = ["unauthorized", "authorization_required", "forbidden", "rest_forbidden"]
}

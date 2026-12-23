import AppKit

/// Stages the panel for website screenshots: `DISPATCH_SCENE=reader|post|comments open Dispatch.app`.
/// Only public blogs (the Reader's Following feed) — never notifications or P2s.
@MainActor
enum Screenshots {
    static func stage(_ controller: PanelController) {
        if let dir = ProcessInfo.processInfo.environment["DISPATCH_TRY_SUBS"] {
            Task { await trySubscriptions(controller, into: URL(fileURLWithPath: dir)) }
            return
        }
        guard let scene = ProcessInfo.processInfo.environment["DISPATCH_SCENE"] else { return }
        Task {
            try? await Task.sleep(for: .seconds(1))
            controller.showPanel()
            controller.switchSection(.reader)
            controller.reader.show(.blogs)
            // The three ways to manage follows (⋯ → Subscriptions). These list sites you follow,
            // P2s included, so they're for checking a change locally, not for the website.
            switch scene {
            case "following": controller.subsStyle = .list; controller.followingOpen = true; return
            case "sites": controller.subsStyle = .sites; controller.reader.show(.sites); return
            case "palette": controller.subsStyle = .palette; controller.paletteOpen = true; return
            default: break
            }
            guard scene == "post" || scene == "comments" else { return }
            for _ in 0..<40 where controller.reader.posts.isEmpty {
                try? await Task.sleep(for: .milliseconds(250))
            }
            if let post = controller.reader.posts.first(where: { !$0.isXPost }) {
                controller.select(post)
            }
            if scene == "comments" {
                try? await Task.sleep(for: .seconds(2))
                controller.commentsOpen = true
            }
        }
    }
}

extension Screenshots {
    /// `DISPATCH_TRY_SUBS=<folder>`: walks all three ways to follow (⋯ → Subscriptions) on the signed-in
    /// account and draws each step to `<folder>/<step>.png`, without the screen or a mouse. It follows
    /// `DISPATCH_TRY_ADDRESS` (daringfireball.net) in each, then unfollows it again; if you already
    /// follow it, it only looks and never unfollows. It ends on Following list, as the app starts.
    static func trySubscriptions(_ c: PanelController, into dir: URL) async {
        let address = ProcessInfo.processInfo.environment["DISPATCH_TRY_ADDRESS"] ?? "daringfireball.net"
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var log: [String] = []
        func note(_ s: String) {
            log.append(s)
            try? log.joined(separator: "\n").write(to: dir.appendingPathComponent("log.txt"), atomically: true, encoding: .utf8)
        }
        func wait(_ s: Double) async { try? await Task.sleep(for: .seconds(s)) }
        func shot(_ name: String, after s: Double = 2.5) async { await wait(s); await c.snapshot(to: dir.appendingPathComponent("\(name).png")) }

        await wait(1.5)
        c.showPanel()
        c.switchSection(.reader)
        await c.subs.load()
        guard let site = await c.subs.lookup(address) else { note("no feed found for \(address)"); return }
        let already = c.subs.subscription(for: site) != nil
        note("\(address): feed \(site.feedID ?? 0), \(c.subs.subs.count) sites followed, already following: \(already)")

        /// The same call the Follow button makes, then the unfollow, unless it was followed before.
        func followThenUnfollow(_ step: String, show: () async -> Void) async {
            guard !already else { note("\(step): already followed, so no follow or unfollow"); return }
            // DISPATCH_TRY_FOLLOW=0: only look, for re-drawing without touching the account.
            guard ProcessInfo.processInfo.environment["DISPATCH_TRY_FOLLOW"] != "0" else { await show(); return }
            do {
                let sub = try await c.subs.follow(site)
                await c.subs.load()
                let listed = c.subs.subscription(for: site) != nil
                note("\(step): followed \(sub.name) (sub \(sub.subID ?? 0)); in the list from WordPress.com: \(listed)")
                await show()
                if let s = c.subs.subscription(for: site) { await c.subs.unfollow(s) }
                await c.subs.load()
                note("\(step): unfollowed; still listed: \(c.subs.subscription(for: site) != nil); error: \(c.subs.error ?? "none")")
                c.subs.banner = nil
            } catch {
                note("\(step): follow failed: \(error.localizedDescription)")
            }
        }

        // A: the Following list.
        c.subsStyle = .list
        c.reader.show(.blogs)
        await shot("a1-reader")
        c.followingOpen = true
        await shot("a2-following", after: 6) // icons found on the sites themselves take a moment
        c.listQuery.text = "zeldman"
        await shot("a3-search", after: 4)
        c.listQuery.text = address
        await shot("a4-address", after: 4)
        await followThenUnfollow("A") { await shot("a5-followed") }
        await shot("a6-unfollowed", after: 1)
        if let s = c.subs.subs.first(where: \.hasSettings) {
            note("A: \(s.name) notify \(s.notifyPosts) email \(s.emailFrequency?.rawValue ?? "off") comments \(s.emailComments)")
        }

        // B: the Sites tab and a site's page.
        c.subsStyle = .sites
        c.reader.show(.sites)
        await shot("b1-sites")
        if let first = c.subs.byNewest.first(where: \.hasSettings) {
            c.showSitePage(first.candidate)
            await shot("b2-site-page", after: 4)
        }
        c.sitesQuery.text = address
        c.showSitePage(site)
        await shot("b3-preview", after: 5)
        await followThenUnfollow("B") { await shot("b4-followed") }
        c.closeDetail()

        // C: the ⌘N palette over Notifications.
        c.subsStyle = .palette
        c.switchSection(.notifications)
        c.paletteOpen = true
        await shot("c1-palette", after: 1.5)
        c.paletteQuery.text = address
        await shot("c2-address", after: 4)
        await followThenUnfollow("C") {
            c.paletteQuery.followed = c.subs.subscription(for: site)?.id // as its Follow button does
            await shot("c3-followed")
        }
        c.paletteOpen = false

        c.subsStyle = .list
        c.switchSection(.reader)
        c.hidePanel()
        note("done")
    }
}

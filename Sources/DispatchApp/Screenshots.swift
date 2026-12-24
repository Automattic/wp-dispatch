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
        if let dir = ProcessInfo.processInfo.environment["DISPATCH_TRY_BROWSE"] {
            Task { await tryBrowse(controller, into: URL(fileURLWithPath: dir)) }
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
    /// account and draws each step to `<folder>/<step>.png`, without the screen or a mouse. Only with
    /// `DISPATCH_TRY_FOLLOW=1` does it follow `DISPATCH_TRY_ADDRESS` (daringfireball.net) in each and
    /// unfollow it again, and then only when the whole list loaded and doesn't have it already; it only
    /// ever unfollows the subscription its own follow made. It ends on the Following list.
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
        let complete = await c.subs.load()
        // DISPATCH_TRY_CLEANUP=<subscription ID>: an earlier run stopped between its follow and unfollow.
        // Removes that one subscription (by its ID, which only that run's follow made) and stops.
        if let id = ProcessInfo.processInfo.environment["DISPATCH_TRY_CLEANUP"].flatMap(Int.init) {
            if let left = c.subs.subs.first(where: { $0.subID == id }) {
                await c.subs.unfollow(left)
                await c.subs.load()
                note("cleanup: unfollowed \(left.name) (sub \(id)); still listed: \(c.subs.subs.contains { $0.subID == id }); error: \(c.subs.error ?? "none")")
            } else {
                note("cleanup: sub \(id) isn't in the list (whole list: \(complete)), nothing to do")
            }
            return
        }
        guard let site = await c.subs.lookup(address) else { note("no feed found for \(address)"); return }
        let already = c.subs.subscription(for: site) != nil
        let writes = ProcessInfo.processInfo.environment["DISPATCH_TRY_FOLLOW"] == "1" && complete && !already
        note("\(address): feed \(site.feedID ?? 0), \(c.subs.subs.count) sites followed, whole list: \(complete), already following: \(already), will follow: \(writes)")

        /// The same call the Follow button makes, then the unfollow, unless it was followed before.
        func followThenUnfollow(_ step: String, show: () async -> Void) async {
            guard writes else { note("\(step): looked only, no follow or unfollow"); await show(); return }
            do {
                let sub = try await c.subs.follow(site)
                await c.subs.load()
                let mine = c.subs.subs.first { sub.subID != nil && $0.subID == sub.subID }
                note("\(step): followed \(sub.name) (sub \(sub.subID ?? 0)); in the list from WordPress.com: \(mine != nil)")
                await show()
                // Only the subscription this follow made, identified by its ID.
                if let mine { await c.subs.unfollow(mine) } else { note("\(step): couldn't identify the new subscription, left it followed") }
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

extension Screenshots {
    /// `DISPATCH_TRY_BROWSE=<folder>`: opens Browse from all three ways to follow on the signed-in account
    /// and draws each to `<folder>/<step>.png`. It only looks, unless `DISPATCH_TRY_FOLLOW=1`: then it
    /// follows the first recommended site, with Browse's own Follow call, and Undoes it straight away,
    /// only when your whole list loaded and doesn't have it. ⋯ → Subscriptions is put back as it was.
    static func tryBrowse(_ c: PanelController, into dir: URL) async {
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var log: [String] = []
        func note(_ s: String) {
            log.append(s)
            try? log.joined(separator: "\n").write(to: dir.appendingPathComponent("log.txt"), atomically: true, encoding: .utf8)
        }
        func wait(_ s: Double) async { try? await Task.sleep(for: .seconds(s)) }
        func shot(_ name: String, after s: Double = 3) async { await wait(s); await c.snapshot(to: dir.appendingPathComponent("\(name).png")) }
        let style = c.subsStyle

        await wait(1.5)
        c.showPanel()
        c.switchSection(.reader)
        let complete = await c.subs.load()
        await c.browse.load(c.subs, force: true)
        note("picks \(c.browse.picks?.count ?? -1), recommended \(c.browse.recommended?.count ?? -1), topics \(c.browse.topics.map(\.title)), failed \(c.browse.failed)")
        for (title, list) in [("picks", c.browse.picks), ("recommended", c.browse.recommended)] {
            let sites = list ?? []
            note("\(title): \(sites.prefix(8).map(\.name)); with an icon from WordPress.com: \(sites.filter { $0.icon != nil }.count) of \(sites.count); followed shown: \(sites.filter { c.subs.subscription(for: $0) != nil }.count)")
        }

        // A: Following list → Browse.
        c.subsStyle = .list
        c.reader.show(.blogs)
        c.followingOpen = true
        await shot("a1-following", after: 2)
        c.browseOpen = true
        await shot("a2-browse", after: 6) // icons found on the sites themselves take a moment
        await c.snapshot(to: dir.appendingPathComponent("a2-browse-all.png"), height: 2000)
        if let t = c.browse.topics.dropFirst(2).first {
            await c.browse.select(t, c.subs)
            await shot("a3-topic")
        }
        if let site = c.browse.picks?.first {
            c.previewSite(site)
            await shot("a4-preview", after: 5)
            c.closeDetail()
        }

        if ProcessInfo.processInfo.environment["DISPATCH_TRY_FOLLOW"] == "1", complete,
           let site = c.browse.recommended?.first, c.subs.subscription(for: site) == nil {
            do {
                let sub = try await c.subs.follow(site)
                note("followed \(site.name) (sub \(sub.subID ?? 0)); Following now: \(c.subs.subscription(for: site) != nil); banner: \(c.subs.banner?.message ?? "none")")
                await shot("a5-followed", after: 1.5)
                // Undo only this follow: the banner must still be for the subscription it made.
                if let banner = c.subs.banner, case .unfollow(let made) = banner.undo, made.id == sub.id {
                    await c.subs.undo(banner)
                } else {
                    note("the banner isn't this follow's any more: left \(site.name) followed (sub \(sub.subID ?? 0)); DISPATCH_TRY_CLEANUP can remove it")
                }
                await c.subs.load()
                note("undo: still following \(c.subs.subscription(for: site) != nil); error: \(c.subs.error ?? "none")")
                await shot("a6-undone", after: 1.5)
            } catch { note("follow failed: \(error.localizedDescription)") }
        }

        // B: Sites tab → Browse.
        c.subsStyle = .sites
        c.reader.show(.sites)
        await shot("b1-sites", after: 2)
        c.browseOpen = true
        await shot("b2-browse")

        // C: ⌘N palette, nothing typed, over Notifications.
        c.subsStyle = .palette
        c.switchSection(.notifications)
        c.paletteOpen = true
        await shot("c1-palette")
        c.paletteOpen = false

        c.subsStyle = style
        c.switchSection(.reader)
        c.hidePanel()
        note("done")
    }
}

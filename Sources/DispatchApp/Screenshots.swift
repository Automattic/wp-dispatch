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
        if let file = ProcessInfo.processInfo.environment["DISPATCH_TIME_BROWSE"] {
            Task { await timeBrowse(controller, into: URL(fileURLWithPath: file)) }
            return
        }
        if let dir = ProcessInfo.processInfo.environment["DISPATCH_TRY_MAGAZINE"] {
            Task { await tryMagazine(controller, into: URL(fileURLWithPath: dir)) }
            return
        }
        if let dir = ProcessInfo.processInfo.environment["DISPATCH_TRY_RAIL"] {
            Task { await tryRail(controller, into: URL(fileURLWithPath: dir)) }
            return
        }
        guard let scene = ProcessInfo.processInfo.environment["DISPATCH_SCENE"] else { return }
        Task {
            try? await Task.sleep(for: .seconds(1))
            controller.showPanel()
            controller.switchSection(.reader)
            controller.reader.show(.blogs)
            // The three ways to manage follows (gear → Subscriptions). These list sites you follow,
            // P2s included, so they're for checking a change locally, not for the website.
            switch scene {
            case "following": controller.subsStyle = .list; controller.switchSection(.browse); controller.showBrowse(.yours); return
            case "sites": controller.subsStyle = .sites; controller.switchSection(.browse); controller.showBrowse(.yours); return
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
    /// `DISPATCH_TRY_SUBS=<folder>`: walks all three ways to follow (gear → Subscriptions) on the signed-in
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
                await c.subs.unfollow(left, from: nil)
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
                let sub = try await c.subs.follow(site, from: "following_list")
                await c.subs.load()
                let mine = c.subs.subs.first { sub.subID != nil && $0.subID == sub.subID }
                note("\(step): followed \(sub.name) (sub \(sub.subID ?? 0)); in the list from WordPress.com: \(mine != nil)")
                await show()
                // Only the subscription this follow made, identified by its ID.
                if let mine { await c.subs.unfollow(mine, from: nil) } else { note("\(step): couldn't identify the new subscription, left it followed") }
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
        c.switchSection(.browse)
        c.showBrowse(.yours)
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

        // B: the Sites list (Browse → Your sites) and a site's page.
        c.subsStyle = .sites
        c.showBrowse(.yours)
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
    /// `DISPATCH_TRY_RAIL=<folder>`: draws every place on the rail, in the menu bar panel and as a window,
    /// light and dark, from the signed-in account, to `<folder>/<panel|window>-<place>-<light|dark>.png`.
    /// Offscreen: nothing opens on screen. It only reads: the post it opens is one you've already seen,
    /// so nothing is marked seen, and no notification is opened (that would mark it read).
    static func tryRail(_ c: PanelController, into dir: URL) async {
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        func wait(_ s: Double) async { try? await Task.sleep(for: .seconds(s)) }
        let place = c.section, style = c.subsStyle

        await wait(1.5)
        await c.store.refresh()
        await c.subs.load()
        await c.browse.load(c.subs)
        for (look, name) in [(NSAppearance.Name.aqua, "light"), (.darkAqua, "dark")] {
            let appearance = NSAppearance(named: look)
            func shot(_ file: String, window: Bool = false, after s: Double = 2.5) async {
                await wait(s)
                await c.snapshot(to: dir.appendingPathComponent("\(file)-\(name).png"), height: window ? nil : 620,
                                 asWindow: window, appearance: appearance)
            }
            for section in PanelController.Section.allCases {
                c.switchSection(section)
                if section == .browse { c.showBrowse(.suggested) }
                if section == .reader { c.reader.show(.blogs) }
                await shot("panel-\(section.rawValue)")
            }
            c.switchSection(.reader)
            c.reader.show(.blogs)
            await wait(3)
            if let post = c.reader.posts.first(where: { c.reader.isSeen($0) && !$0.isXPost }) {
                c.select(post)
                await shot("panel-reader-post", after: 4)
                await shot("window-reader-post", window: true, after: 0.5)
                c.closeDetail()
            }
            c.switchSection(.notifications)
            await shot("window-notifications", window: true)
            c.switchSection(.browse)
            c.showBrowse(.suggested)
            await shot("window-browse", window: true)
            c.switchSection(.saved)
            await shot("window-saved", window: true)
            c.switchSection(.later)
            await shot("window-later", window: true)
            if style != .palette {
                c.showBrowse(.yours)
                await shot("panel-browse-your-sites", after: 4)
                c.showBrowse(.suggested)
            }
        }
        c.switchSection(place)
        // DISPATCH_TRY_RAIL_LIVE=1: then pops out into the real window for 8 seconds, so the traffic lights
        // can be captured (`screencapture -l`, its number in window.txt), and puts it back.
        if ProcessInfo.processInfo.environment["DISPATCH_TRY_RAIL_LIVE"] == "1" {
            c.detach()
            await wait(1)
            let number = NSApp.windows.first { $0.isVisible && $0.styleMask.contains(.titled) }?.windowNumber ?? 0
            try? "\(number)".write(to: dir.appendingPathComponent("window.txt"), atomically: true, encoding: .utf8)
            await wait(8)
            c.attach(show: false)
        }
    }

    /// `DISPATCH_TRY_MAGAZINE=<folder>`: draws Browse's Suggested list from the signed-in account, offscreen,
    /// light and dark: the panel as it opens, the whole list, and the window with a recommended site open.
    /// It only looks: nothing is followed. `log.txt` says how many stories have a picture.
    static func tryMagazine(_ c: PanelController, into dir: URL) async {
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        func wait(_ s: Double) async { try? await Task.sleep(for: .seconds(s)) }
        let place = c.section
        await wait(1.5)
        await c.subs.load()
        await c.browse.load(c.subs, force: true)
        let all = (c.browse.picks ?? []) + (c.browse.recommended ?? []) + (c.browse.topic.flatMap { c.browse.topicSites[$0.slug] } ?? [])
        let stories = all.compactMap { c.browse.story(for: $0) }
        try? "sites \(all.count), with a story \(stories.count), with a picture \(stories.filter { $0.image != nil }.count), failed \(c.browse.failed)"
            .write(to: dir.appendingPathComponent("log.txt"), atomically: true, encoding: .utf8)
        c.switchSection(.browse)
        c.showBrowse(.suggested)
        for (look, name) in [(NSAppearance.Name.aqua, "light"), (.darkAqua, "dark")] {
            let appearance = NSAppearance(named: look)
            await wait(5) // pictures
            await c.snapshot(to: dir.appendingPathComponent("panel-\(name).png"), height: 720, appearance: appearance)
            await c.snapshot(to: dir.appendingPathComponent("panel-all-\(name).png"), height: 3200, appearance: appearance)
            if let site = c.browse.recommended?.first {
                c.previewSite(site)
                await wait(4)
                await c.snapshot(to: dir.appendingPathComponent("window-\(name).png"), asWindow: true, appearance: appearance)
                c.closeDetail()
            }
        }
        c.switchSection(place)
    }

    /// `DISPATCH_TRY_BROWSE=<folder>`: opens Browse from all three ways to follow on the signed-in account
    /// and draws each to `<folder>/<step>.png`. It only looks, unless `DISPATCH_TRY_FOLLOW=1`: then it
    /// follows the first recommended site, with Browse's own Follow call, and Undoes it straight away,
    /// only when your whole list loaded and doesn't have it. gear → Subscriptions is put back as it was.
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

        // A: Browse → Your sites, then Suggested.
        c.subsStyle = .list
        c.switchSection(.browse)
        c.showBrowse(.yours)
        await shot("a1-following", after: 2)
        c.showBrowse(.suggested)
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
                let sub = try await c.subs.follow(site, from: "following_list")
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

        // B: Browse → Your sites, then Suggested.
        c.subsStyle = .sites
        c.switchSection(.browse)
        c.showBrowse(.yours)
        await shot("b1-sites", after: 2)
        c.showBrowse(.suggested)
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

extension Screenshots {
    /// `DISPATCH_TIME_BROWSE=<file>`: times Browse's Suggested list loading from nothing, as on a fresh launch,
    /// on the signed-in account, three times, and writes the times to `<file>`. Read-only: it follows nothing.
    /// Each round uses new stores, so nothing loaded earlier in memory helps. Round 1 has nothing on disk
    /// either (a first launch); rounds 2 and 3 have what round 1 left there (a relaunch). It keeps its own
    /// copy of the lists in a temporary folder, so the app's own is untouched.
    static func timeBrowse(_ c: PanelController, into file: URL) async {
        var log: [String] = []
        func note(_ s: String) {
            log.append(s)
            try? log.joined(separator: "\n").write(to: file, atomically: true, encoding: .utf8)
        }
        let send: SubscriptionStore.Send = { [store = c.store] path, version, method, body in
            try await store.request(path, version: version, method: method, body: body)
        }
        let cache = FileManager.default.temporaryDirectory.appendingPathComponent("dispatch-time-browse.json")
        try? FileManager.default.removeItem(at: cache)
        try? await Task.sleep(for: .seconds(2))
        for round in 1...3 {
            let subs = SubscriptionStore(send: send), browse = BrowseStore(send: send, cacheURL: cache, owner: { [store = c.store] in store.userID })
            let start = Date()
            func ms() -> Int { Int(Date().timeIntervalSince(start) * 1000) }
            var seen: [String: Int] = [:]
            // Watches what the list would show, every 20 ms, while it loads.
            let watch = Task { @MainActor in
                while !Task.isCancelled {
                    if seen["first"] == nil, browse.picks?.isEmpty == false || browse.recommended?.isEmpty == false { seen["first"] = ms() }
                    if seen["picks"] == nil, browse.picks != nil { seen["picks"] = ms() }
                    if seen["recommended"] == nil, browse.recommended != nil { seen["recommended"] = ms() }
                    if seen["topics"] == nil, !browse.topics.isEmpty { seen["topics"] = ms() }
                    if seen["topic"] == nil, let t = browse.topic, browse.topicSites[t.slug] != nil { seen["topic"] = ms() }
                    try? await Task.sleep(for: .milliseconds(20))
                }
            }
            await browse.load(subs)
            let total = ms()
            try? await Task.sleep(for: .milliseconds(60))
            watch.cancel()
            note("round \(round): first rows \(seen["first"] ?? -1) ms, Editor's picks \(seen["picks"] ?? -1), Recommended \(seen["recommended"] ?? -1), topics \(seen["topics"] ?? -1), first topic's sites \(seen["topic"] ?? -1), done \(total) ms; following \(subs.subs.count)")
        }
        // Each call alone, for where the time goes.
        let b = BrowseStore(send: send), s = SubscriptionStore(send: send)
        func time(_ name: String, _ work: () async -> Void) async {
            let t = Date(); await work(); note("  \(name): \(Int(Date().timeIntervalSince(t) * 1000)) ms")
        }
        note("calls one at a time:")
        await time("your following list (all pages)") { await s.load() }
        await time("Editor's picks") { _ = await b.fetchPicks() }
        await time("Recommended") { _ = await b.fetchRecommended() }
        await time("topics") { _ = await b.fetchTopics() }
        await time("topics, then the first topic's sites") { if let t = await b.fetchTopics()?.first { _ = await b.fetchTopic(t.slug) } }
        for n in [20, 10] {
            await time("Editor's picks, \(n) instead of 40") { _ = try? await send("freshly-pressed?number=\(n)&meta=site", "v1.2", "GET", nil) }
        }
        await time("Editor's picks, 40 without meta=site") { _ = try? await send("freshly-pressed?number=40", "v1.2", "GET", nil) }
        try? FileManager.default.removeItem(at: cache)
        note("end")
    }
}

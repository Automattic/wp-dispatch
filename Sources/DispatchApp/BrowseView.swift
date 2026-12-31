import SwiftUI

// MARK: - Browse
// Popular and recommended sites (`BrowseStore`). `BrowseList` is the whole view: it loads its own lists,
// shows its own Undo banner and scrolls by itself. It is Browse's Suggested list (a place on the rail), and
// C's palette shows it while its field is empty. It reads like a magazine: each section (Editor's picks,
// Recommended for you, the picked topic) has its header, one lead story with a big image, then smaller rows.
// A story is a site's post (the editors' pick, or its newest). Opening one opens the site's page in the reader
// pane (`onOpen`), to read before following. Follow is there, on a row while the pointer is over it, and in
// its right-click menu, with Undo; never a button on every row.

struct BrowseList: View {
    @EnvironmentObject var subs: SubscriptionStore
    @EnvironmentObject var browse: BrowseStore
    @EnvironmentObject var c: PanelController
    @Namespace private var selection
    /// In C's palette: no banner or scrolling of its own (the palette has both).
    var inPalette = false
    /// Opening a row. Nil: the site's page in the Reader's pane (`PanelController.previewSite`).
    var onOpen: ((SiteCandidate) -> Void)?
    @State private var expanded: Set<BrowseStore.Section> = []

    var body: some View {
        if inPalette { sections } else {
            VStack(spacing: 0) {
                SubsBanner()
                ScrollView { sections.padding(.bottom, c.mode == .attached ? 18 : 6) }
            }
        }
    }

    private var sections: some View {
        VStack(spacing: 0) {
            section(.picks, "Editor’s picks", browse.picks,
                    empty: "No picks right now.")
            Divider().padding(.horizontal, 6)
            section(.recommended, "Recommended for you", browse.recommended,
                    empty: "No recommendations right now.") {
                IconButton("arrow.triangle.2.circlepath", help: "Show other recommendations") {
                    Task { await browse.moreRecommended(subs) }
                }
            }
            Divider().padding(.horizontal, 6)
            topicSection
        }
        .padding(.horizontal, 6)
        .task { await browse.load(subs) }
    }

    @ViewBuilder
    private func section(_ which: BrowseStore.Section, _ title: String, _ sites: [SiteCandidate]?, empty: String,
                         @ViewBuilder accessory: () -> some View = { EmptyView() }) -> some View {
        VStack(spacing: 2) {
            SectionHeader(title: title, accessory: accessory)
            sectionBody(which, title, sites, empty: empty)
        }
        .padding(.top, 14).padding(.bottom, 10)
    }

    @ViewBuilder
    private func sectionBody(_ which: BrowseStore.Section, _ title: String, _ sites: [SiteCandidate]?, empty: String) -> some View {
        if browse.failed.contains(which) {
            retry("Couldn’t load \(title.lowercased()).")
        } else if let sites {
            if sites.isEmpty { note(empty) }
            rows(which, sites)
        } else {
            ProgressView().controlSize(.small).frame(maxWidth: .infinity).padding(14)
        }
    }

    private var topicSection: some View {
        VStack(spacing: 2) {
            SectionHeader(title: "By topic") { EmptyView() }
            topicBody
        }
        .padding(.top, 14).padding(.bottom, 10)
    }

    @ViewBuilder private var topicBody: some View {
        if browse.failed.contains(.topics) {
            retry("Couldn’t load topics.")
        } else if !browse.topics.isEmpty {
            FlowLayout(spacing: 6) {
                ForEach(browse.topics) { t in
                    TopicChip(title: t.title, on: browse.topic == t) { Task { await browse.select(t, subs) } }
                }
            }
            .padding(.horizontal, 12).padding(.bottom, 8)
            if let t = browse.topic {
                if browse.failed.contains(.topic) {
                    retry("Couldn’t load sites about \(t.title).")
                } else if let sites = browse.topicSites[t.slug] {
                    if sites.isEmpty { note("No other sites about \(t.title) right now.") }
                    rows(.topic, sites)
                } else {
                    ProgressView().controlSize(.small).frame(maxWidth: .infinity).padding(14)
                }
            }
        } else if browse.picks != nil {
            note("No topics right now.")
        }
    }

    /// The lead story, four rows under it, then the rest behind Show More.
    @ViewBuilder private func rows(_ which: BrowseStore.Section, _ sites: [SiteCandidate]) -> some View {
        let ordered = Self.leadFirst(sites) { browse.story(for: $0)?.image != nil }
        let open = expanded.contains(which) || ordered.count <= 6
        let shown = open ? ordered : Array(ordered.prefix(5))
        ForEach(Array(shown.enumerated()), id: \.element.id) { i, site in
            StoryRow(site: site, story: browse.story(for: site), lead: i == 0,
                     selected: c.sitePage?.id == site.id, selection: selection) { (onOpen ?? c.previewSite)(site) }
        }
        if !open {
            Button("Show \(ordered.count - 5) More") { withAnimation(.easeOut(duration: 0.15)) { _ = expanded.insert(which) } }
                .buttonStyle(.plain)
                .font(.system(size: 12, weight: .medium)).foregroundStyle(Color.accentColor)
                .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 12).padding(.top, 4)
        }
    }

    /// The section's lead is its first site among the first five whose story has an image, so the big picture
    /// is never empty; the rest keep WordPress.com's order.
    nonisolated static func leadFirst(_ sites: [SiteCandidate], hasImage: (SiteCandidate) -> Bool) -> [SiteCandidate] {
        guard let i = sites.prefix(5).firstIndex(where: hasImage), i > 0 else { return sites }
        var out = sites
        out.insert(out.remove(at: i), at: 0)
        return out
    }

    private func note(_ text: String) -> some View {
        Text(text).font(.system(size: 12)).foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 12).padding(.vertical, 6)
    }

    private func retry(_ text: String) -> some View {
        HStack {
            Text(text).font(.system(size: 12)).foregroundStyle(.secondary)
            Spacer()
            Button("Try Again") { Task { await browse.load(subs, force: true) } }.controlSize(.small)
        }
        .padding(.horizontal, 12).padding(.vertical, 6)
    }
}

/// A Browse section's header: its name, and a control on the right (Recommended's refresh).
struct SectionHeader<Accessory: View>: View {
    let title: String
    let accessory: Accessory

    init(title: String, @ViewBuilder accessory: () -> Accessory) {
        self.title = title
        self.accessory = accessory()
    }

    var body: some View {
        HStack(spacing: 8) {
            Text(title).font(.system(size: ts(15), weight: .semibold)).lineLimit(1)
            Spacer(minLength: 0)
            accessory
        }
        .frame(minHeight: 24)
        .padding(.leading, 12).padding(.trailing, 6).padding(.bottom, 4)
    }
}

/// One story in Browse: a site's post, by its title, the site and when. The lead is big, with its image on top.
/// The rest are rows with a small image on the right. While the pointer is over one, Follow shows in its byline.
struct StoryRow: View {
    @EnvironmentObject var subs: SubscriptionStore
    let site: SiteCandidate
    let story: BrowseStory?
    var lead = false
    let selected: Bool
    let selection: Namespace.ID
    let action: () -> Void
    @State private var hovering = false
    @State private var busy = false

    var body: some View {
        let following = subs.subscription(for: site) != nil
        SelectableRow(selected: selected, selection: selection, compact: true, action: action) {
            if lead {
                VStack(alignment: .leading, spacing: 6) {
                    if let url = story?.image(width: 340) { StoryImage(url: url, height: 160) }
                    Text(title).font(.system(size: ts(15), weight: .semibold)).lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true).padding(.top, 2)
                    byline(following)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.bottom, 2)
            } else {
                HStack(alignment: .top, spacing: 12) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(title).font(.system(size: ts(13), weight: .semibold)).lineLimit(2)
                            .fixedSize(horizontal: false, vertical: true)
                        byline(following)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    if let url = story?.image(width: 52) { StoryImage(url: url, width: 52, height: 52, radius: 5) }
                }
            }
        }
        .onHover { hovering = $0 }
        .help("Read \(site.name) before following")
        .contextMenu {
            if subs.loaded {
                Button(following ? "Unfollow \(site.name)" : "Follow \(site.name)") { toggle(following) }
                    .disabled(busy)
            }
            if let u = story?.url.flatMap(URL.init(string:)) { Button("Open Post in Browser") { openLink(u) } }
            if let u = URL(string: site.siteURL) { Button("Open Site in Browser") { openLink(u) } }
        }
    }

    /// The post's title; until it's in (or when there's none), what the site says about itself, or its name.
    private var title: String { story?.title ?? site.about ?? site.name }

    /// "Sew Beach Life · Dec 9 · 172 followers": the lead says how many follow it, the rows only when.
    private func byline(_ following: Bool) -> some View {
        HStack(spacing: 5) {
            FollowIcon(icon: site.icon, host: site.host, blogID: site.blogID, name: site.name, size: 16)
            Text(site.name).font(.system(size: ts(12), weight: .semibold)).lineLimit(1).layoutPriority(-1)
            if let rest = rest, !rest.isEmpty {
                Text("· " + rest).font(.system(size: ts(12))).lineLimit(1).fixedSize()
            }
            Spacer(minLength: 0)
            if following {
                // Followed from here: it stays listed until Browse reloads, so it says so.
                Label("Following", systemImage: "checkmark").font(.system(size: ts(12), weight: .semibold))
                    .labelStyle(.titleAndIcon).foregroundStyle(.secondary).fixedSize()
            } else if (hovering || busy) && subs.loaded {
                HoverFollow(busy: busy) { toggle(false) }
            }
        }
        .foregroundStyle(.secondary)
        .frame(minHeight: 22)
    }

    private var rest: String? {
        var parts: [String] = []
        if let when = story?.when { parts.append(when) }
        if lead, let n = site.followers, n > 0 {
            let count = n < 10_000 ? n.formatted() : n.formatted(.number.notation(.compactName))
            parts.append("\(count) \(n == 1 ? "follower" : "followers")")
        }
        if parts.isEmpty, story == nil { parts.append(site.host) }
        return parts.joined(separator: " · ")
    }

    private func toggle(_ following: Bool) {
        guard !busy else { return }
        busy = true
        Task {
            if let sub = subs.subscription(for: site), following { await subs.unfollow(sub, from: "browse") }
            else {
                do { _ = try await subs.follow(site, from: "browse") }
                catch is CancellationError {} // signed out meanwhile: nothing to say to the next account
                catch { subs.error = "Couldn’t follow \(site.name). " + friendly(error) }
            }
            busy = false
        }
    }
}

/// "+ Follow" in a story's byline while the pointer is over it: a quiet pill, not a button on every row.
struct HoverFollow: View {
    let busy: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 3) {
                if busy { ProgressView().controlSize(.mini) }
                else { Image(systemName: "plus").font(.system(size: 10, weight: .bold)) }
                Text("Follow")
            }
            .font(.system(size: ts(12), weight: .semibold))
            .foregroundStyle(.primary)
            .padding(.leading, 7).padding(.trailing, 9)
            .frame(height: 22)
            .background(Capsule().fill(Color.primary.opacity(0.08)))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .disabled(busy)
        .fixedSize()
    }
}

/// A story's picture, filling its frame, on a grey box that shows while it loads (and stays if it can't).
struct StoryImage: View {
    let url: URL
    var width: CGFloat? = nil
    let height: CGFloat
    var radius: CGFloat = 7

    var body: some View {
        Color.primary.opacity(0.06)
            .frame(width: width, height: height)
            .frame(maxWidth: width == nil ? .infinity : nil)
            .overlay {
                AsyncImage(url: url) { phase in
                    if let img = phase.image { img.resizable().scaledToFill() }
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
            .id(url)
    }
}

/// A topic in Browse, as a pill like the Reader's filters.
struct TopicChip: View {
    let title: String
    let on: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(on ? .primary : .secondary)
                .padding(.horizontal, 10)
                .frame(height: 24)
                .background(Capsule().fill(on ? Color(nsColor: .controlBackgroundColor) : Color.primary.opacity(0.07))
                    .shadow(color: .black.opacity(on ? 0.12 : 0), radius: 1.5, y: 0.5))
                .overlay(Capsule().strokeBorder(Color.primary.opacity(on ? 0.12 : 0), lineWidth: 0.5))
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }
}

/// Lays its views out in rows, wrapping to the next when one is full.
struct FlowLayout: Layout {
    var spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? .infinity
        let frames = place(subviews, width: width)
        return CGSize(width: proposal.width ?? (frames.map(\.maxX).max() ?? 0), height: frames.map(\.maxY).max() ?? 0)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (view, frame) in zip(subviews, place(subviews, width: bounds.width)) {
            view.place(at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY), proposal: ProposedViewSize(frame.size))
        }
    }

    private func place(_ subviews: Subviews, width: CGFloat) -> [CGRect] {
        var frames: [CGRect] = []
        var x: CGFloat = 0, y: CGFloat = 0, line: CGFloat = 0
        for view in subviews {
            let size = view.sizeThatFits(.unspecified)
            if x > 0, x + size.width > width { x = 0; y += line + spacing; line = 0 }
            frames.append(CGRect(origin: CGPoint(x: x, y: y), size: size))
            x += size.width + spacing
            line = max(line, size.height)
        }
        return frames
    }
}

import SwiftUI

// MARK: - Managing what you follow
// Three ways to try, picked in ⋯ → Subscriptions (`PanelController.subsStyle`):
//   A. a Following list in the Reader (the people button in its filter row),
//   B. a Sites tab with a page per site in the reader pane,
//   C. a ⌘N palette over any tab.
// All three use `SubscriptionStore` and the pieces below.

/// What's typed in a follow field: an address is looked up, a name is searched on WordPress.com.
@MainActor
final class FollowQuery: ObservableObject {
    @Published var text = ""
    @Published private(set) var candidate: SiteCandidate?
    @Published private(set) var results: [SiteCandidate] = []
    @Published private(set) var searching = false
    /// The address had no feed WordPress.com could find.
    @Published private(set) var notFound = false
    /// Just followed from this field: highlighted in A, and C shows its settings.
    @Published var followed: String?
    /// What the shown results are for, so a view appearing again doesn't look it up again.
    private var ranFor: String?

    var trimmed: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }
    var isAddress: Bool { SubscriptionStore.looksLikeAddress(trimmed) }

    /// Run from `.task(id: text)`, so typing cancels the last lookup.
    func run(_ subs: SubscriptionStore) async {
        let text = trimmed
        guard text != ranFor else { return }
        ranFor = nil
        if !text.isEmpty { followed = nil }
        candidate = nil
        results = []
        notFound = false
        guard text.count >= 2 else { searching = false; return }
        searching = true
        try? await Task.sleep(for: .milliseconds(350))
        guard !Task.isCancelled else { return }
        if SubscriptionStore.looksLikeAddress(text) {
            let found = await subs.lookup(text)
            guard !Task.isCancelled else { return }
            candidate = found
            notFound = found == nil
        } else {
            let found = await subs.search(text)
            guard !Task.isCancelled else { return }
            results = found
        }
        searching = false
        ranFor = text
    }

    func clear() { text = "" }

    /// Signed out: an empty field and nothing found.
    func reset() {
        text = ""; candidate = nil; results = []; notFound = false; searching = false; followed = nil; ranFor = nil
    }
}

// MARK: Shared pieces

/// The rounded search field at the top of A and B, and in the palette.
struct FollowField: View {
    let placeholder: String
    @Binding var text: String
    var focused: FocusState<Bool>.Binding
    var large = false

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass").font(.system(size: large ? 13 : 12)).foregroundStyle(.secondary)
            TextField(placeholder, text: $text)
                .textFieldStyle(.plain)
                .font(.system(size: large ? 14 : 13))
                .focused(focused)
            if !text.isEmpty {
                Button { text = "" } label: {
                    Image(systemName: "xmark.circle").font(.system(size: 12)).foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .help("Clear")
            }
        }
        .padding(.horizontal, 9)
        .frame(height: large ? 32 : 28)
        .background(RoundedRectangle(cornerRadius: 8).fill(focused.wrappedValue ? Color(nsColor: .textBackgroundColor) : Color.primary.opacity(0.07)))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.accentColor.opacity(focused.wrappedValue ? 0.9 : 0), lineWidth: 2))
    }
}

/// A site's icon: the one WordPress.com gave, or the one found on the site, or (only then) a letter.
struct FollowIcon: View {
    @EnvironmentObject var subs: SubscriptionStore
    let icon: String?
    let host: String
    let blogID: Int?
    let name: String
    var size: CGFloat = 28

    var body: some View {
        SiteIcon(url: subs.icon(icon, host: host), name: name, size: size)
            .id(subs.icon(icon, host: host) ?? "letter-\(host)") // AsyncImage won't reload when its URL changes
            .task(id: host) { if subs.icon(icon, host: host) == nil { await subs.findIcon(host: host, blogID: blogID) } }
    }
}

/// Follow (blue) or Following (grey), as on the canvas.
struct FollowButton: View {
    let following: Bool
    var busy = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                if busy { ProgressView().controlSize(.mini) }
                else { Image(systemName: following ? "checkmark" : "plus").font(.system(size: 10, weight: .bold)) }
                Text(following ? "Following" : "Follow")
            }
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(following ? Color.primary : .white)
            .padding(.horizontal, 11)
            .frame(height: 24)
            .background(Capsule().fill(following ? Color.primary.opacity(0.08) : Color.accentColor))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .disabled(busy)
    }
}

/// The bell on a row: blue with waves when new posts notify you. WordPress.com sites only.
struct NotifyBell: View {
    @EnvironmentObject var subs: SubscriptionStore
    let sub: Subscription

    var body: some View {
        if sub.hasSettings {
            IconButton(sub.notifyPosts ? "bell.and.waves.left.and.right" : "bell",
                       help: sub.notifyPosts ? "Stop notifying me about new posts" : "Notify me about new posts",
                       tint: sub.notifyPosts ? .accentColor : nil) {
                Task { await subs.setNotify(sub, !sub.notifyPosts) }
            }
        }
    }
}

/// Right-click on a followed site, in every direction.
struct SubscriptionMenuItems: View {
    @EnvironmentObject var subs: SubscriptionStore
    @EnvironmentObject var c: PanelController
    let sub: Subscription

    var body: some View {
        if let feed = sub.readerFeed {
            Button("Show Only \(sub.name)") { c.showOnly(feed, name: sub.name, icon: subs.icon(sub.icon, host: sub.host)) }
            Divider()
        }
        if sub.hasSettings {
            Toggle("Notify Me About New Posts", isOn: Binding(get: { sub.notifyPosts },
                                                               set: { on in Task { await subs.setNotify(sub, on) } }))
            Picker("Email Me New Posts", selection: Binding(get: { sub.emailFrequency },
                                                            set: { f in Task { await subs.setEmailPosts(sub, f) } })) {
                Text("Off").tag(Subscription.Frequency?.none)
                ForEach(Subscription.Frequency.allCases, id: \.self) { Text($0.title).tag(Subscription.Frequency?.some($0)) }
            }
            Toggle("Email Me New Comments", isOn: Binding(get: { sub.emailComments },
                                                           set: { on in Task { await subs.setEmailComments(sub, on) } }))
            Divider()
        }
        Button("Open Site in Browser") { if let url = URL(string: sub.siteAddress) { openLink(url) } }
        Divider()
        Button("Unfollow \(sub.name)", role: .destructive) { Task { await subs.unfollow(sub) } }
    }
}

extension Subscription {
    /// The site itself, for the browser: an RSS feed's address minus its feed path.
    var siteAddress: String {
        guard isRSS, let u = URL(string: url), let scheme = u.scheme, let host = u.host else { return url }
        return "\(scheme)://\(host)/"
    }

    var candidate: SiteCandidate {
        SiteCandidate(feedID: feedID, blogID: blogID, name: name, siteURL: siteAddress, followURL: url, icon: icon)
    }
}

/// One followed site: icon, name, "host · 2h · 1 new", and what goes on the right.
struct FollowedRow<Trailing: View>: View {
    let sub: Subscription
    var selected = false
    let selection: Namespace.ID
    var showNew = false
    let action: () -> Void
    @ViewBuilder var trailing: Trailing

    var body: some View {
        SelectableRow(selected: selected, selection: selection, compact: true, action: action) {
            HStack(spacing: 10) {
                FollowIcon(icon: sub.icon, host: sub.host, blogID: sub.blogID, name: sub.name)
                VStack(alignment: .leading, spacing: 1) {
                    Text(sub.name).font(.system(size: ts(13), weight: .semibold)).lineLimit(1)
                    Text(meta).font(.system(size: ts(11))).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 4)
                trailing
            }
        }
    }

    private var meta: String {
        var parts = [sub.host]
        if let d = sub.lastUpdated { parts.append(shortTime(d)) }
        if showNew, sub.unseen > 0 { parts.append("\(sub.unseen) new") }
        return parts.joined(separator: " · ")
    }
}

/// A site found by address or name, or listed in Browse, that you don't follow (or do), with its Follow
/// button. With `about`, it shows the site's own line about itself, and Follow even when the row opens.
struct CandidateRow: View {
    @EnvironmentObject var subs: SubscriptionStore
    let candidate: SiteCandidate
    var selected = false
    let selection: Namespace.ID
    var about = false
    var meta: String?
    var action: (() -> Void)?
    @State private var busy = false

    var body: some View {
        let following = subs.subscription(for: candidate) != nil
        SelectableRow(selected: selected, selection: selection, compact: true, action: { action?() }) {
            HStack(spacing: 10) {
                FollowIcon(icon: candidate.icon, host: candidate.host, blogID: candidate.blogID, name: candidate.name,
                           size: about ? 32 : 28)
                VStack(alignment: .leading, spacing: 1) {
                    Text(candidate.name).font(.system(size: ts(13), weight: .semibold)).lineLimit(1)
                    if about, let line = candidate.about {
                        Text(line).font(.system(size: ts(12))).lineLimit(2).fixedSize(horizontal: false, vertical: true)
                    }
                    Text(meta ?? candidate.metaLine).font(.system(size: ts(11))).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 4)
                if action == nil || about {
                    FollowButton(following: following, busy: busy) { toggle(following) }
                }
            }
        }
    }

    private func toggle(_ following: Bool) {
        busy = true
        Task {
            if let sub = subs.subscription(for: candidate), following { await subs.unfollow(sub) }
            else {
                do { try await subs.follow(candidate) }
                catch { subs.error = "Couldn’t follow \(candidate.name). " + friendly(error) }
            }
            busy = false
        }
    }
}

extension SiteCandidate {
    /// "3.1K followers · bluejayblog.wordpress.com": the count first, so a long address is what's cut.
    var browseMeta: String {
        guard let n = followers, n > 0 else { return host }
        let count = n < 10_000 ? n.formatted() : n.formatted(.number.notation(.compactName))
        return "\(count) \(n == 1 ? "follower" : "followers") · \(host)"
    }

    /// "zeldman.com · 2,401 followers", or "daringfireball.net · RSS feed".
    var metaLine: String {
        if let n = followers, n > 0 { return "\(host) · \(n.formatted()) followers" }
        return isRSS ? "\(host) · RSS feed" : host
    }
}

/// The card for an address: who it is, followers, its newest post, and Follow.
struct CandidateCard: View {
    @EnvironmentObject var subs: SubscriptionStore
    @EnvironmentObject var c: PanelController
    let candidate: SiteCandidate
    var latestCount = 1
    var onFollowed: (Subscription) -> Void = { _ in }
    @State private var busy = false

    var body: some View {
        let sub = subs.subscription(for: candidate)
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                FollowIcon(icon: candidate.icon, host: candidate.host, blogID: candidate.blogID, name: candidate.name, size: 40)
                VStack(alignment: .leading, spacing: 1) {
                    Text(candidate.name).font(.system(size: 15, weight: .semibold)).lineLimit(1)
                    Text(candidate.host).font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 4)
                FollowButton(following: sub != nil, busy: busy) {
                    if let sub { busy = true; Task { await subs.unfollow(sub); busy = false } }
                    else { follow() }
                }
                .help(sub != nil ? "Unfollow" : "Follow")
            }
            if let about = candidate.about {
                Text(about).font(.system(size: 12.5)).lineLimit(2)
            }
            if let n = candidate.followers {
                Text("\(n.formatted()) \(n == 1 ? "follower" : "followers") on WordPress.com")
                    .font(.system(size: 11)).foregroundStyle(.secondary)
            }
            if !candidate.latest.isEmpty {
                Divider().padding(.vertical, 2)
                ForEach(candidate.latest.prefix(latestCount)) { post in
                    HStack(alignment: .firstTextBaseline) {
                        Text((post.title ?? "").plainText.isEmpty ? "Untitled" : (post.title ?? "").plainText)
                            .font(.system(size: 12.5, weight: .medium)).lineLimit(1)
                        Spacer(minLength: 6)
                        Text(post.dateValue.map(shortTime) ?? "").font(.system(size: 11).monospacedDigit()).foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    func follow() {
        busy = true
        Task {
            do { onFollowed(try await subs.follow(candidate)) }
            catch { subs.error = "Couldn’t follow \(candidate.name). " + friendly(error) }
            busy = false
        }
    }
}

/// "Following Daring Fireball. New posts show up in Following." with Undo.
struct SubsBanner: View {
    @EnvironmentObject var subs: SubscriptionStore

    var body: some View {
        if let banner = subs.banner {
            HStack(spacing: 8) {
                Image(systemName: "checkmark.circle").foregroundStyle(Color.accentColor)
                Text(banner.message).font(.system(size: 12)).lineLimit(2).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 4)
                Button("Undo") { Task { await subs.undo(banner) } }.controlSize(.small)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(RoundedRectangle(cornerRadius: 9).fill(Color.accentColor.opacity(0.12)))
            .padding(.horizontal, 10)
            .padding(.top, 8)
            .task(id: banner.message) {
                try? await Task.sleep(for: .seconds(8))
                if !Task.isCancelled, subs.banner == banner { withAnimation { subs.banner = nil } }
            }
        }
        if let error = subs.error {
            ErrorBanner(message: error) { subs.error = nil; Task { await subs.load() } }
        }
    }
}

struct GroupTitle: View {
    let title: String
    init(_ title: String) { self.title = title }
    var body: some View {
        Text(title).font(.system(size: 11.5, weight: .semibold)).foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 12).padding(.top, 10).padding(.bottom, 2)
    }
}

// MARK: - A. Following list in the Reader

/// The filter row while the Following list is open: back, "Following", and how many.
struct FollowingHeader: View {
    @EnvironmentObject var subs: SubscriptionStore
    @EnvironmentObject var c: PanelController

    var body: some View {
        HStack(spacing: 8) {
            Button { withAnimation(.spring(response: 0.3, dampingFraction: 0.86)) { c.followingOpen = false } } label: {
                Image(systemName: "chevron.left").font(.system(size: 11, weight: .semibold))
                    .frame(width: 22, height: 22)
                    .background(Circle().fill(Color.primary.opacity(0.07)))
            }
            .buttonStyle(.plain)
            .help("Back (esc)")
            Text("Following").font(.system(size: 13, weight: .semibold))
            if subs.loaded {
                Text(subs.subs.count == 1 ? "1 site" : "\(subs.subs.count) sites")
                    .font(.system(size: 11).monospacedDigit()).foregroundStyle(.secondary)
            }
            Spacer()
            BrowseButton()
        }
    }
}

struct FollowingList: View {
    @EnvironmentObject var subs: SubscriptionStore
    @EnvironmentObject var c: PanelController
    @FocusState private var focused: Bool
    @Namespace private var selection
    @ObservedObject var query: FollowQuery

    var body: some View {
        VStack(spacing: 0) {
            FollowField(placeholder: "Follow a site: paste its address", text: $query.text, focused: $focused)
                .padding(.horizontal, 10).padding(.top, 8).padding(.bottom, 8)
                .onSubmit { if let cand = query.candidate, subs.subscription(for: cand) == nil { follow(cand) } }
                .onKeyPress(.escape) { if query.text.isEmpty { c.followingOpen = false } else { query.clear() }; return .handled }
            Divider().opacity(0.6)
            SubsBanner()
            ScrollView {
                VStack(spacing: 0) {
                    if query.trimmed.count >= 2 { found }
                    if !query.isAddress || query.trimmed.isEmpty || query.candidate != nil { followed }
                }
                .padding(.horizontal, 6)
                .padding(.bottom, c.mode == .attached ? 18 : 6)
            }
        }
        .task(id: query.text) { await query.run(subs) }
        .task { if !subs.loaded { await subs.load() } }
    }

    @ViewBuilder private var found: some View {
        if query.searching {
            ProgressView().controlSize(.small).padding(16)
        } else if let cand = query.candidate {
            CandidateCard(candidate: cand) { sub in query.followed = sub.id; query.clear() }
                .padding(.horizontal, 10).padding(.vertical, 12)
            Divider().opacity(0.6).padding(.horizontal, -6)
        } else if query.notFound {
            Text("No site or feed at \(query.trimmed). Check the address, or try the site’s feed address.")
                .font(.system(size: 12)).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading).padding(12)
        } else if !query.isAddress {
            if !query.results.isEmpty {
                GroupTitle("Sites on WordPress.com")
                ForEach(query.results) { r in CandidateRow(candidate: r, selection: selection) }
            }
            Text(query.results.isEmpty
                 ? "Nothing on WordPress.com by that name. For any other site, paste its address."
                 : "Searching by name finds sites on WordPress.com. For any other site, paste its address.")
                .font(.system(size: 12)).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading).padding(12)
        }
    }

    @ViewBuilder private var followed: some View {
        let q = query.isAddress ? "" : query.trimmed
        let match: (Subscription) -> Bool = { q.isEmpty || $0.name.localizedCaseInsensitiveContains(q) || $0.host.localizedCaseInsensitiveContains(q) }
        let blogs = subs.blogs.filter(match), p2s = subs.p2s.filter(match)
        if !subs.loaded && subs.isLoading {
            ProgressView().controlSize(.small).padding(24)
        } else {
            if !q.isEmpty && (!blogs.isEmpty || !p2s.isEmpty) { GroupTitle("Sites you follow") }
            if !blogs.isEmpty {
                if q.isEmpty { GroupTitle("Blogs") }
                ForEach(blogs) { row($0) }
            }
            if !p2s.isEmpty {
                if q.isEmpty { GroupTitle("Automattic") }
                ForEach(p2s) { row($0) }
            }
            if subs.loaded && subs.subs.isEmpty {
                EmptyState(symbol: "person.2", title: "You don’t follow any sites yet", detail: "Paste a site’s address above, or Browse")
            }
        }
    }

    private func row(_ sub: Subscription) -> some View {
        FollowedRow(sub: sub, selected: sub.id == query.followed, selection: selection, action: {
            if let feed = sub.readerFeed { c.showOnly(feed, name: sub.name, icon: subs.icon(sub.icon, host: sub.host)) }
        }) {
            NotifyBell(sub: sub)
        }
        .contextMenu { SubscriptionMenuItems(sub: sub) }
        .help("Show only \(sub.name). Right-click for notifications, emails and unfollow.")
    }

    private func follow(_ cand: SiteCandidate) {
        Task {
            do { let sub = try await subs.follow(cand); query.followed = sub.id; query.clear() }
            catch { subs.error = "Couldn’t follow \(cand.name). " + friendly(error) }
        }
    }
}

// MARK: - B. Sites tab

struct SitesList: View {
    @EnvironmentObject var subs: SubscriptionStore
    @EnvironmentObject var c: PanelController
    @ObservedObject var query: FollowQuery
    @FocusState private var focused: Bool
    @Namespace private var selection

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                FollowField(placeholder: "Find a site or paste an address", text: $query.text, focused: $focused)
                    .onSubmit { if let cand = query.candidate { c.showSitePage(cand) } }
                    .onKeyPress(.escape) { query.clear(); focused = false; return .handled }
                BrowseButton()
            }
            .padding(.horizontal, 10).padding(.top, 8).padding(.bottom, 8)
            Divider().opacity(0.6)
            SubsBanner()
            ScrollView {
                VStack(spacing: 0) {
                    let q = query.isAddress ? "" : query.trimmed
                    let mine = subs.byNewest.filter { q.isEmpty || $0.name.localizedCaseInsensitiveContains(q) || $0.host.localizedCaseInsensitiveContains(q) }
                    if query.isAddress {
                        if query.searching { ProgressView().controlSize(.small).padding(16) }
                        else if let cand = query.candidate {
                            if let sub = subs.subscription(for: cand) {
                                GroupTitle("Following")
                                row(sub)
                            } else {
                                GroupTitle("Not followed yet")
                                CandidateRow(candidate: cand, selected: c.sitePage?.id == cand.id, selection: selection,
                                             action: { c.showSitePage(cand) })
                            }
                        } else if query.notFound {
                            Text("No site or feed at \(query.trimmed). Check the address, or try the site’s feed address.")
                                .font(.system(size: 12)).foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity, alignment: .leading).padding(12)
                        }
                    } else {
                        if !q.isEmpty && !mine.isEmpty { GroupTitle("Sites you follow") }
                        ForEach(mine) { row($0) }
                        if q.count >= 2 {
                            let others = query.results.filter { subs.subscription(for: $0) == nil }
                            if query.searching { ProgressView().controlSize(.small).padding(12) }
                            else if !others.isEmpty {
                                GroupTitle("Not followed yet")
                                ForEach(others) { r in
                                    CandidateRow(candidate: r, selected: c.sitePage?.id == r.id, selection: selection,
                                                 action: { c.showSitePage(r) })
                                }
                            }
                            Text("Searching by name finds sites on WordPress.com. For any other site, paste its address.")
                                .font(.system(size: 12)).foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity, alignment: .leading).padding(12)
                        } else if !subs.loaded && subs.isLoading {
                            ProgressView().controlSize(.small).padding(24)
                        } else if subs.loaded && subs.subs.isEmpty {
                            EmptyState(symbol: "person.2", title: "You don’t follow any sites yet", detail: "Paste a site’s address above")
                        }
                    }
                }
                .padding(.horizontal, 6)
                .padding(.bottom, c.mode == .attached ? 18 : 6)
            }
        }
        .task(id: query.text) { await query.run(subs) }
        .task { if !subs.loaded { await subs.load() } }
    }

    private func row(_ sub: Subscription) -> some View {
        FollowedRow(sub: sub, selected: c.sitePage?.id == sub.candidate.id, selection: selection, showNew: true,
                    action: { c.showSitePage(sub.candidate) }) { EmptyView() }
            .contextMenu { SubscriptionMenuItems(sub: sub) }
    }
}

/// A site's page in the reader pane: who it is, Follow or Following, its settings, its latest posts.
struct SitePage: View {
    @EnvironmentObject var subs: SubscriptionStore
    @EnvironmentObject var reader: ReaderStore
    @EnvironmentObject var c: PanelController
    let candidate: SiteCandidate
    @State private var info: SiteCandidate?
    @State private var counts: String?
    @State private var posts: [ReaderPost]?
    @State private var busy = false
    @Namespace private var selection

    var body: some View {
        let shown = info ?? candidate
        let sub = subs.subscription(for: candidate)
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .center, spacing: 12) {
                    FollowIcon(icon: shown.icon ?? sub?.icon, host: shown.host, blogID: shown.blogID, name: shown.name, size: 56)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(shown.name).font(.system(size: 24, weight: .bold)).lineLimit(2)
                        Text(shown.host).font(.system(size: 13)).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 8)
                    if let sub {
                        // Unfollows at once, with Undo in the banner over the list, as in A and C.
                        FollowButton(following: true, busy: busy) {
                            busy = true
                            Task { await subs.unfollow(sub); busy = false }
                        }
                        .help("Unfollow \(sub.name)")
                    } else {
                        FollowButton(following: false, busy: busy) {
                            busy = true
                            Task {
                                do { try await subs.follow(shown) }
                                catch { subs.error = "Couldn’t follow \(shown.name). " + friendly(error) }
                                busy = false
                            }
                        }
                    }
                }
                if let about = shown.about {
                    Text(about).font(.system(size: 14)).padding(.top, 14)
                }
                if let counts {
                    Text(counts).font(.system(size: 11)).foregroundStyle(.secondary).padding(.top, 4)
                }

                if let sub, sub.hasSettings {
                    VStack(spacing: 0) {
                        Divider()
                        settingRow("Notify me of new posts") {
                            Toggle("", isOn: Binding(get: { sub.notifyPosts }, set: { on in Task { await subs.setNotify(sub, on) } }))
                                .toggleStyle(.switch).controlSize(.small).labelsHidden()
                        }
                        Divider()
                        settingRow("Email me new posts") {
                            Picker("", selection: Binding(get: { sub.emailFrequency },
                                                          set: { f in Task { await subs.setEmailPosts(sub, f) } })) {
                                Text("Off").tag(Subscription.Frequency?.none)
                                ForEach(Subscription.Frequency.allCases, id: \.self) { Text($0.title).tag(Subscription.Frequency?.some($0)) }
                            }
                            .labelsHidden().controlSize(.small).fixedSize()
                        }
                        Divider()
                        settingRow("Email me new comments") {
                            Toggle("", isOn: Binding(get: { sub.emailComments }, set: { on in Task { await subs.setEmailComments(sub, on) } }))
                                .toggleStyle(.switch).controlSize(.small).labelsHidden()
                        }
                        Divider()
                    }
                    .padding(.top, 18)
                } else if sub != nil {
                    Text("Notifications and emails are only for sites on WordPress.com. This one is an RSS feed: its posts show up in Following.")
                        .font(.system(size: 12)).foregroundStyle(.secondary).padding(.top, 14)
                }

                Text("Latest").font(.system(size: 12, weight: .semibold)).foregroundStyle(.secondary)
                    .padding(.top, 20).padding(.bottom, 4)
                if let posts {
                    if posts.isEmpty {
                        Text("No posts yet.").font(.system(size: 12)).foregroundStyle(.secondary)
                    }
                    VStack(spacing: 2) {
                        ForEach(posts) { post in
                            PostRow(post: post, selected: false, selection: selection)
                        }
                    }
                    .padding(.horizontal, -12)
                } else {
                    ProgressView().controlSize(.small).frame(maxWidth: .infinity).padding(20)
                }
            }
            .padding(.horizontal, 28)
            .padding(.vertical, 20)
        }
        .task(id: candidate.id) { await load() }
    }

    private func settingRow<Control: View>(_ title: String, @ViewBuilder control: () -> Control) -> some View {
        HStack {
            Text(title).font(.system(size: 13))
            Spacer()
            control()
        }
        .frame(height: 40)
    }

    private func load() async {
        info = nil; counts = nil; posts = nil
        var full = candidate
        if let feedID = candidate.feedID, let f = await subs.feed(feedID) {
            full.about = f.about ?? full.about
            full.followers = f.followers ?? full.followers
            if full.icon == nil { full.icon = f.icon }
            if full.blogID == nil { full.blogID = f.blogID }
        }
        if let blog = full.blogID, let site = await reader.siteInfo(blog) {
            if let d = site.description?.plainText, !d.isEmpty { full.about = d }
            if full.icon == nil { full.icon = site.icon?.img }
            var parts: [String] = []
            if let n = site.subscribers_count { parts.append("\(n.formatted()) subscribers") }
            if let n = site.post_count { parts.append("\(n.formatted()) posts") }
            counts = parts.isEmpty ? nil : parts.joined(separator: " · ")
        } else if let n = full.followers {
            counts = "\(n.formatted()) \(n == 1 ? "follower" : "followers") on WordPress.com"
        }
        info = full
        if full.icon == nil { await subs.findIcon(host: full.host, blogID: full.blogID) }
        // The posts below show this site's icon, not a letter: rows find icons by the post's site ID.
        if let id = full.blogID ?? full.feedID, let icon = subs.icon(full.icon, host: full.host) {
            reader.remember(ReaderSite(id: id, name: full.name, icon: icon, isFeed: full.blogID == nil))
        }
        posts = await subs.latest(full, number: 10)
    }
}

// MARK: - C. ⌘N quick follow

struct FollowPalette: View {
    @EnvironmentObject var subs: SubscriptionStore
    @EnvironmentObject var c: PanelController
    @FocusState private var focused: Bool
    @Namespace private var selection
    @ObservedObject var query: FollowQuery
    @State private var busy = false

    var body: some View {
        ZStack(alignment: .top) {
            Color.black.opacity(0.18).onTapGesture { c.paletteOpen = false }
            VStack(alignment: .leading, spacing: 0) {
                FollowField(placeholder: "Follow a site: paste its address", text: $query.text, focused: $focused, large: true)
                    .padding(10)
                    .onSubmit { primary() }
                    .onKeyPress(.escape) { c.paletteOpen = false; return .handled }
                    .onKeyPress(.return, phases: .down) { press in
                        guard press.modifiers.contains(.command) else { return .ignored }
                        followAndOpen(); return .handled
                    }
                content
                SubsBanner().padding(.bottom, 10) // Undo after a follow or an unfollow, as in A and B
                footer
            }
            .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(.regularMaterial)
                .shadow(color: .black.opacity(0.2), radius: 20, y: 8))
            .padding(12)
        }
        .task(id: query.text) { await query.run(subs) }
        .task { focused = true; if !subs.loaded { await subs.load() } }
        .onDisappear { subs.error = nil }
    }

    @ViewBuilder private var content: some View {
        if query.trimmed.isEmpty {
            // Nothing typed yet: popular and recommended sites to follow.
            Divider().opacity(0.6)
            ScrollView { BrowseList(inPalette: true).padding(.bottom, 8) }
                .frame(maxHeight: 440)
        } else if query.searching {
            Divider().opacity(0.6)
            ProgressView().controlSize(.small).frame(maxWidth: .infinity).padding(16)
        } else if let cand = query.candidate {
            Divider().opacity(0.6)
            VStack(alignment: .leading, spacing: 10) {
                CandidateCard(candidate: cand) { sub in query.followed = sub.id }
                if let sub = subs.subscription(for: cand), query.followed == sub.id {
                    if sub.hasSettings {
                        Divider()
                        HStack {
                            Text("Notify me of new posts").font(.system(size: 13))
                            Spacer()
                            Toggle("", isOn: Binding(get: { sub.notifyPosts }, set: { on in Task { await subs.setNotify(sub, on) } }))
                                .toggleStyle(.switch).controlSize(.small).labelsHidden()
                        }
                        HStack {
                            Text("Email me new posts").font(.system(size: 13))
                            Spacer()
                            Picker("", selection: Binding(get: { sub.emailFrequency },
                                                          set: { f in Task { await subs.setEmailPosts(sub, f) } })) {
                                Text("Off").tag(Subscription.Frequency?.none)
                                ForEach(Subscription.Frequency.allCases, id: \.self) { Text($0.title).tag(Subscription.Frequency?.some($0)) }
                            }
                            .labelsHidden().controlSize(.small).fixedSize()
                        }
                    } else {
                        Text("Its posts show up in Following. Notifications and emails are only for sites on WordPress.com.")
                            .font(.system(size: 12)).foregroundStyle(.secondary)
                    }
                }
            }
            .padding(14)
        } else if query.notFound {
            Divider().opacity(0.6)
            Text("No site or feed at \(query.trimmed). Check the address, or try the site’s feed address.")
                .font(.system(size: 12)).foregroundStyle(.secondary).padding(14)
        } else if !query.isAddress && query.trimmed.count >= 2 {
            Divider().opacity(0.6)
            VStack(spacing: 0) {
                ForEach(query.results) { r in CandidateRow(candidate: r, selection: selection) }
                Text(query.results.isEmpty
                     ? "Nothing on WordPress.com by that name. For any other site, paste its address."
                     : "Searching by name finds sites on WordPress.com. For any other site, paste its address.")
                    .font(.system(size: 12)).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 12).padding(.vertical, 10)
            }
            .padding(.horizontal, 4)
        }
    }

    @ViewBuilder private var footer: some View {
        let cand = query.candidate
        let sub = cand.flatMap(subs.subscription(for:))
        if cand != nil {
            Divider().opacity(0.6)
            HStack(spacing: 14) {
                if sub == nil {
                    hint("↩", "Follow")
                    hint("⌘↩", "Follow and open")
                    hint("esc", "Close")
                } else if query.followed != nil {
                    hint("↩", "Open in Reader")
                    hint("esc", "Done")
                } else {
                    hint("↩", "Open in Reader")
                    hint("esc", "Close")
                }
                Spacer()
            }
            .padding(.horizontal, 14).padding(.vertical, 10)
        }
    }

    private func hint(_ key: String, _ what: String) -> some View {
        HStack(spacing: 6) {
            Keycap(key)
            Text(what).font(.system(size: 12)).foregroundStyle(.secondary)
        }
    }

    /// Return: follow it, or if you already do, open it in the Reader.
    private func primary() {
        guard let cand = query.candidate else { return }
        if subs.subscription(for: cand) != nil { open(cand) } else { follow(cand, thenOpen: false) }
    }

    private func followAndOpen() {
        guard let cand = query.candidate else { return }
        if subs.subscription(for: cand) != nil { open(cand) } else { follow(cand, thenOpen: true) }
    }

    private func follow(_ cand: SiteCandidate, thenOpen: Bool) {
        guard !busy else { return }
        busy = true
        Task {
            do {
                let sub = try await subs.follow(cand)
                query.followed = sub.id
                if thenOpen { open(cand) }
            } catch { subs.error = "Couldn’t follow \(cand.name). " + friendly(error) }
            busy = false
        }
    }

    private func open(_ cand: SiteCandidate) {
        guard let feed = cand.readerFeed else { return }
        c.paletteOpen = false
        c.showOnly(feed, name: cand.name, icon: subs.icon(cand.icon, host: cand.host))
    }
}

// MARK: - Browse
// Popular and recommended sites (`BrowseStore`), in all three: A's Following list and B's Sites tab
// open it with their Browse button, and C's palette shows it while its field is empty. A row opens the
// site's page in the reader pane, so you can read it before following; Follow follows at once, with Undo.

/// The Browse button in A's Following header and beside B's field.
struct BrowseButton: View {
    @EnvironmentObject var c: PanelController

    var body: some View {
        Button { withAnimation(.spring(response: 0.3, dampingFraction: 0.86)) { c.browseOpen = true } } label: {
            HStack(spacing: 4) {
                Image(systemName: "sparkles").font(.system(size: 10, weight: .semibold))
                Text("Browse")
            }
            .font(.system(size: 12, weight: .medium))
            .padding(.horizontal, 10)
            .frame(height: 24)
            .background(Capsule().fill(Color.primary.opacity(0.07)))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .help("Popular and recommended sites to follow")
    }
}

/// The filter row while Browse is open in A or B: back, and "Browse".
struct BrowseHeader: View {
    @EnvironmentObject var c: PanelController

    var body: some View {
        HStack(spacing: 8) {
            Button { withAnimation(.spring(response: 0.3, dampingFraction: 0.86)) { c.browseOpen = false } } label: {
                Image(systemName: "chevron.left").font(.system(size: 11, weight: .semibold))
                    .frame(width: 22, height: 22)
                    .background(Circle().fill(Color.primary.opacity(0.07)))
            }
            .buttonStyle(.plain)
            .help("Back (esc)")
            Text("Browse").font(.system(size: 13, weight: .semibold))
            Spacer()
        }
    }
}

struct BrowseList: View {
    @EnvironmentObject var subs: SubscriptionStore
    @EnvironmentObject var browse: BrowseStore
    @EnvironmentObject var c: PanelController
    @Namespace private var selection
    /// In C's palette: no banner of its own (the palette has one), and a row closes the palette.
    var inPalette = false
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
            section(.recommended, "Recommended for you", browse.recommended,
                    empty: "No recommendations right now.") {
                IconButton("arrow.triangle.2.circlepath", help: "Show other recommendations") {
                    Task { await browse.moreRecommended(subs) }
                }
            }
            topicSection
        }
        .padding(.horizontal, 6)
        .task { await browse.load(subs) }
    }

    @ViewBuilder
    private func section(_ which: BrowseStore.Section, _ title: String, _ sites: [SiteCandidate]?, empty: String,
                         @ViewBuilder accessory: () -> some View = { EmptyView() }) -> some View {
        HStack(spacing: 0) {
            GroupTitle(title)
            accessory().padding(.top, 6).padding(.trailing, 4)
        }
        if browse.failed.contains(which) {
            retry("Couldn’t load \(title.lowercased()).")
        } else if let sites {
            if sites.isEmpty { note(empty) }
            rows(which, sites)
        } else {
            ProgressView().controlSize(.small).frame(maxWidth: .infinity).padding(14)
        }
    }

    @ViewBuilder private var topicSection: some View {
        GroupTitle("By topic")
        if browse.failed.contains(.topics) {
            retry("Couldn’t load topics.")
        } else if !browse.topics.isEmpty {
            FlowLayout(spacing: 6) {
                ForEach(browse.topics) { t in
                    TopicChip(title: t.title, on: browse.topic == t) { Task { await browse.select(t, subs) } }
                }
            }
            .padding(.horizontal, 12).padding(.top, 4).padding(.bottom, 6)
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

    /// Five, then the rest behind Show More.
    @ViewBuilder private func rows(_ which: BrowseStore.Section, _ sites: [SiteCandidate]) -> some View {
        let open = expanded.contains(which) || sites.count <= 6
        ForEach(open ? sites : Array(sites.prefix(5))) { site in
            CandidateRow(candidate: site, selected: c.sitePage?.id == site.id, selection: selection, about: true,
                         meta: site.browseMeta, action: { c.previewSite(site) })
                .help("Read \(site.name) before following")
        }
        if !open {
            Button("Show \(sites.count - 5) More") { withAnimation(.easeOut(duration: 0.15)) { _ = expanded.insert(which) } }
                .buttonStyle(.plain)
                .font(.system(size: 12, weight: .medium)).foregroundStyle(Color.accentColor)
                .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 12).padding(.vertical, 6)
        }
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

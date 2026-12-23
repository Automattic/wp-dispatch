import SwiftUI

// MARK: - List pane

/// Beside the rail: the place's name as a title with refresh, the place's own filters, then its list.
struct ListPane: View {
    @EnvironmentObject var store: Store
    @EnvironmentObject var reader: ReaderStore
    @EnvironmentObject var browse: BrowseStore
    @EnvironmentObject var subs: SubscriptionStore
    @EnvironmentObject var c: PanelController

    private var loading: Bool {
        switch c.section {
        case .notifications: store.isLoading
        case .reader, .saved: reader.isLoading
        case .browse: c.browseShows == .yours ? subs.isLoading : false
        case .later: false
        }
    }

    /// When the list last came back, for the refresh button's tooltip.
    private var updatedAt: Date? {
        switch c.section {
        case .notifications: store.updatedAt
        case .reader, .saved: reader.updatedAt
        case .browse, .later: nil
        }
    }

    /// Saved and Later have nothing to filter: their title sits straight over the list.
    private var hasFilters: Bool {
        switch c.section {
        case .notifications, .reader: true
        case .browse: c.subsStyle != .palette
        case .saved, .later: false
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            // The place's name, and refresh. Drag it to pop the panel out into a window.
            HStack(spacing: 4) {
                Text(c.section.title)
                    .font(.system(size: 15, weight: .semibold))
                    .lineLimit(1)
                    .driftTag("title")
                Spacer()
                if loading { ProgressView().controlSize(.small).padding(.trailing, 2) }
                BackToTopButton()
                if c.section != .later {
                    RefreshButton(updated: updatedAt).driftTag("btn.refresh")
                }
            }
            // In a window the traffic lights run past the thin rail, so the title starts after them.
            .padding(.leading, c.mode == .detached ? 36 : 14)
            .padding(.trailing, 8)
            .padding(.top, c.mode == .detached ? 4 : 0)
            .frame(height: c.mode == .detached ? 52 : 48)
            .background(WindowDragArea { c.dragWindow(with: $0) })

            if hasFilters {
                Group {
                    switch c.section {
                    case .notifications: NotificationFilters()
                    case .reader: ReaderFilters()
                    case .browse: BrowseFilters()
                    case .saved, .later: EmptyView()
                    }
                }
                .padding(.horizontal, 12)
                .frame(height: 36)
                .padding(.bottom, 6)
            }

            Divider().opacity(0.6)

            if let error = store.signOutError {
                ErrorBanner(message: error) { store.signOut() }
            }
            switch c.section {
            case .notifications: NotificationList()
            case .reader, .saved: PostList()
            case .browse where c.browseShows == .yours && c.subsStyle == .list: FollowingList(query: c.listQuery)
            case .browse where c.browseShows == .yours: SitesList(query: c.sitesQuery)
            case .browse: BrowseList()
            case .later: LaterList()
            }
            Introduction() // docked under the list, once
        }
        .overlay {
            if c.paletteOpen && c.subsStyle == .palette {
                FollowPalette(query: c.paletteQuery).transition(.opacity.combined(with: .scale(scale: 0.98, anchor: .top)))
            }
        }
        .animation(.easeOut(duration: 0.15), value: c.paletteOpen)
    }
}

/// Refresh, at the end of the title. Its tooltip says when the list last came back.
struct RefreshButton: View {
    @EnvironmentObject var c: PanelController
    let updated: Date?

    var body: some View {
        TimelineView(.periodic(from: .now, by: 30)) { _ in
            IconButton("arrow.clockwise", help: help) { Task { await c.refreshCurrent() } }
        }
    }

    private var help: String {
        guard let updated else { return "Refresh (⌘R)" }
        let when = Date.now.timeIntervalSince(updated) < 60 ? "just now"
            : RelativeDateTimeFormatter().localizedString(for: updated, relativeTo: .now)
        return "Refresh (⌘R). Updated \(when)"
    }
}

struct NotificationFilters: View {
    @EnvironmentObject var store: Store
    @EnvironmentObject var c: PanelController

    var body: some View {
        HStack {
            PillPicker(options: [.init("All", false), .init("Unread", true, badge: store.unreadCount)],
                       selection: c.unreadOnly) { c.unreadOnly = $0 }
            Spacer()
            Button("Mark All Read") { Task { await store.markAllRead() } }
                .controlSize(.small)
                .driftTag("btn.markall")
                .disabled(store.unreadCount == 0)
        }
    }
}

struct ReaderFilters: View {
    @EnvironmentObject var reader: ReaderStore
    @EnvironmentObject var c: PanelController

    var body: some View {
        if case .site(let id, _) = reader.feed {
            HStack(spacing: 8) {
                Button { reader.show(reader.previousFeed) } label: {
                    Image(systemName: "chevron.left").font(.system(size: 11, weight: .semibold))
                        .frame(width: 22, height: 22)
                        .background(Circle().fill(Color.primary.opacity(0.07)))
                }
                .buttonStyle(.plain)
                .help("Back (esc)")
                SiteIcon(url: reader.sites[id]?.icon ?? reader.posts.first.flatMap(reader.icon(for:)),
                         name: reader.siteName(id), size: 20)
                Text(reader.siteName(id)).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                Spacer()
            }
        } else {
            HStack {
                PillPicker(options: [
                    .init("Blogs", ReaderStore.Feed.blogs),
                    .init("Automattic", .p2s),
                ], selection: reader.feed) { reader.show($0) }
                Spacer()
            }
        }
    }
}

/// Browse's Suggested and Your sites (A's Following list or B's Sites list), with how many you follow.
struct BrowseFilters: View {
    @EnvironmentObject var subs: SubscriptionStore
    @EnvironmentObject var c: PanelController

    var body: some View {
        HStack {
            PillPicker(options: [.init("Suggested", PanelController.BrowseTab.suggested), .init("Your sites", .yours)],
                       selection: c.browseShows) { c.showBrowse($0) }
            Spacer()
            if c.browseShows == .yours, subs.loaded {
                Text(subs.subs.count == 1 ? "1 site" : "\(subs.subs.count) sites")
                    .font(.system(size: 11).monospacedDigit()).foregroundStyle(.secondary)
                    .padding(.trailing, 2)
            }
        }
        .task { if !subs.loaded { await subs.load() } }
    }
}

/// Shows once the list has scrolled away from the top. ⌘↑ does the same.
struct BackToTopButton: View {
    @EnvironmentObject var c: PanelController

    var body: some View {
        if c.listScrolled {
            IconButton("arrow.up", help: "Back to top (⌘↑)") { c.scrollToTop() }
                .transition(.opacity.combined(with: .scale(scale: 0.8)))
        }
    }
}

/// Zero-height view at the top of a list's scroll content: the target for back-to-top,
/// and it tells the controller whether the list has scrolled away from the top.
struct ListTop: View {
    static let id = "list-top"
    @EnvironmentObject var c: PanelController

    var body: some View {
        Color.clear.frame(height: 0).id(Self.id)
            .onGeometryChange(for: Bool.self) { $0.frame(in: .scrollView).minY < -60 } action: { scrolled in
                withAnimation(.easeOut(duration: 0.15)) { c.listScrolled = scrolled }
            }
            .onDisappear { c.listScrolled = false }
    }
}

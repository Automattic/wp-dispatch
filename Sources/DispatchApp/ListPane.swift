import SwiftUI

// MARK: - List pane

struct ListPane: View {
    @EnvironmentObject var store: Store
    @EnvironmentObject var reader: ReaderStore
    @EnvironmentObject var c: PanelController

    private var loading: Bool {
        switch c.section {
        case .notifications: store.isLoading
        case .reader: reader.isLoading
        case .later: false
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            // Row 1: which app, plus window chrome.
            HStack(spacing: 4) {
                SectionTab("Notifications", badge: store.unreadCount, on: c.section == .notifications) {
                    c.switchSection(.notifications)
                }
                .driftTag("tab.notifications")
                .introGlow(c.introSpot == .tabs)
                SectionTab("Reader", on: c.section == .reader) { c.switchSection(.reader) }
                    .driftTag("tab.reader")
                    .introGlow(c.introSpot == .tabs)
                    .padding(.leading, 10)
                LaterTab()
                    .driftTag("tab.later")
                    .introGlow(c.introSpot == .tabs)
                    .padding(.leading, 10)
                Spacer()
                if loading { ProgressView().controlSize(.small).padding(.trailing, 2) }
                IconButton("arrow.clockwise", help: "Refresh (⌘R)") { Task { await c.refreshCurrent() } }.driftTag("btn.refresh")
                if c.mode == .attached {
                    IconButton("macwindow.on.rectangle", help: "Pop out into a window (or drag the header)") { c.detach() }
                        .driftTag("btn.popout")
                        .introGlow(c.introSpot == .chrome)
                } else {
                    IconButton("menubar.arrow.up.rectangle", help: "Put back in the menu bar") { c.attach() }
                }
                MoreMenu().driftTag("btn.more").introGlow(c.introSpot == .chrome)
                if c.mode == .detached {
                    IconButton("xmark", help: "Close (⌘W)") { c.attach(show: false) }
                }
            }
            .padding(.leading, 16)
            .padding(.trailing, 10)
            .frame(height: 48)
            .background(WindowDragArea { c.dragWindow(with: $0) })

            // Row 2: filters for the current section.
            Group {
                switch c.section {
                case .notifications: NotificationFilters()
                case .reader: ReaderFilters()
                case .later: LaterFilters()
                }
            }
            .padding(.horizontal, 12)
            .frame(height: 36)
            .padding(.bottom, 6)

            Divider().opacity(0.6)

            if let error = store.signOutError {
                ErrorBanner(message: error) { store.signOut() }
            }
            switch c.section {
            case .notifications: NotificationList()
            case .reader where c.browsing: BrowseList()
            case .reader where c.subsStyle == .list && c.followingOpen: FollowingList(query: c.listQuery)
            case .reader where c.subsStyle == .sites && reader.feed == .sites: SitesList(query: c.sitesQuery)
            case .reader: PostList()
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

/// The ⋯ menu. Sized and highlighted like an `IconButton`: a borderless `Menu` hugs its glyph,
/// so its hover wash was a squashed 20×14 pill.
struct MoreMenu: View {
    @EnvironmentObject var store: Store
    @EnvironmentObject var c: PanelController
    @State private var hovering = false

    var body: some View {
        Menu {
            Button("Open on WordPress.com") {
                openLink(URL(string: c.section == .reader
                    ? "https://wordpress.com/reader" : "https://wordpress.com/notifications")!)
            }
            Divider()
            Toggle("Open at Login", isOn: $c.opensAtLogin)
            Toggle("Show in Dock", isOn: $c.showInDock)
            Toggle("Open as a Window", isOn: $c.opensAsWindow)
            Picker("Subscriptions", selection: $c.subsStyle) {
                ForEach(PanelController.SubsStyle.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            if c.subsStyle == .palette {
                Button("Follow a Site… (⌘N)") { c.paletteOpen = true }
            }
            Picker("Menu Bar Count", selection: $c.menuBarCount) {
                ForEach(PanelController.MenuBarCount.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            Menu("Notify Me About") {
                ForEach(Alerts.Kind.allCases, id: \.self) { kind in
                    Toggle(kind.title, isOn: Binding(get: { Alerts.shared.isOn(kind) }, set: { Alerts.shared.set(kind, $0) }))
                }
            }
            Divider()
            Button("Show Introduction") { UserDefaults.standard.set(false, forKey: "introSeen") }
            Button("Keyboard Shortcuts") { c.showingKeys = true }
            Button("Check for Updates…") { Updates.shared.checkForUpdates() }
            Text("Dispatch \(Updates.shared.versionLabel)")
            Divider()
            Button("Sign Out") { store.signOut() }
            Button("Restart") { Updates.relaunch() }
            Button("Quit") { NSApp.terminate(nil) }
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(.secondary)
                .frame(width: 26, height: 26)
                .background(RoundedRectangle(cornerRadius: 7).fill(Color.primary.opacity(hovering ? 0.08 : 0)))
                .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("More")
        .accessibilityLabel("More")
        .onHover { h in withAnimation(.easeOut(duration: 0.1)) { hovering = h } }
    }
}

struct SectionTab: View {
    let title: String
    var badge = 0
    let on: Bool
    let action: () -> Void

    init(_ title: String, badge: Int = 0, on: Bool, action: @escaping () -> Void) {
        self.title = title
        self.badge = badge
        self.on = on
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Text(title).font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(on ? .primary : .tertiary)
                if badge > 0 {
                    Text("\(badge)")
                        .font(.system(size: 10, weight: .bold).monospacedDigit())
                        .foregroundStyle(.white)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(Capsule().fill(Color.accentColor.opacity(on ? 1 : 0.6)))
                        .driftTag("badge.\(title.lowercased())")
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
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
            UpdatedStamp(date: store.updatedAt)
            BackToTopButton()
            IconButton("checkmark.circle", help: "Mark all as read") { Task { await store.markAllRead() } }
                .driftTag("btn.markall")
                .disabled(store.unreadCount == 0)
        }
    }
}

struct ReaderFilters: View {
    @EnvironmentObject var reader: ReaderStore
    @EnvironmentObject var c: PanelController

    var body: some View {
        if c.browsing {
            BrowseHeader()
        } else if c.subsStyle == .list && c.followingOpen {
            FollowingHeader()
        } else if case .site(let id, _) = reader.feed {
            HStack(spacing: 8) {
                Button { reader.show(reader.previousFeed) } label: {
                    Image(systemName: "chevron.left").font(.system(size: 11, weight: .semibold))
                        .frame(width: 22, height: 22)
                        .background(Circle().fill(Color.primary.opacity(0.07)))
                }
                .buttonStyle(.plain)
                SiteIcon(url: reader.sites[id]?.icon ?? reader.posts.first.flatMap(reader.icon(for:)),
                         name: reader.siteName(id), size: 20)
                Text(reader.siteName(id)).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                Spacer()
                BackToTopButton()
            }
        } else {
            HStack {
                PillPicker(options: [
                    .init("Following", ReaderStore.Feed.blogs),
                    .init("Automattic", .p2s),
                    .init("Saved", .saved, badge: reader.savedCount, symbol: "bookmark.fill", quietBadge: true),
                ] + (c.subsStyle == .sites ? [.init("Sites", .sites)] : []), selection: reader.feed) { c.browseOpen = false; reader.show($0) }
                Spacer()
                if reader.feed != .sites { UpdatedStamp(date: reader.updatedAt) }
                BackToTopButton()
                if c.subsStyle == .list && !Demo.isOn { // the website's demo doesn't have it (yet)
                    IconButton("person.2", help: "Sites you follow") {
                        withAnimation(.spring(response: 0.3, dampingFraction: 0.86)) { c.followingOpen = true }
                    }
                }
            }
        }
    }
}

/// How fresh the list is ("now", "1m", "3h"), at the end of the filter row.
struct UpdatedStamp: View {
    let date: Date?

    var body: some View {
        if let date {
            TimelineView(.periodic(from: .now, by: 30)) { _ in
                Text(shortTime(date))
                    .font(.system(size: 11).monospacedDigit())
                    .foregroundStyle(.secondary)
                    .help("Updated \(RelativeDateTimeFormatter().localizedString(for: date, relativeTo: .now))")
            }
            .driftTag("updated")
            .padding(.trailing, 2)
        }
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

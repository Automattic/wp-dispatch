import SwiftUI

// MARK: - Rows

/// Shared row chrome: hover wash, and a selection highlight that glides between rows.
struct SelectableRow<Content: View>: View {
    let selected: Bool
    let selection: Namespace.ID
    var unread = false
    var compact = false
    let action: () -> Void
    @ViewBuilder let content: Content
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            content
                .padding(.horizontal, 12)
                .padding(.vertical, compact ? 7 : 10)
                .driftTag("box")
                // The dot sits in an overlay, which doesn't report where it is; place it from the row.
                .driftTag(unread ? "dot" : "", rect: CGRect(x: 3, y: (compact ? 7 : 10) + 17 - 3, width: 6, height: 6))
                .background {
                    ZStack {
                        if hovering && !selected {
                            RoundedRectangle(cornerRadius: 10).fill(Color.primary.opacity(0.05))
                        }
                        if selected {
                            RoundedRectangle(cornerRadius: 10)
                                .fill(Color.accentColor.opacity(0.16))
                                .matchedGeometryEffect(id: "selection", in: selection)
                        }
                    }
                }
                // Level with the avatar's center (row padding + half the 34pt avatar), not the row's:
                // rows grow with their text, and a centered dot drifted from row to row.
                .overlay(alignment: .topLeading) {
                    Circle()
                        .fill(Color.accentColor)
                        .frame(width: 6, height: 6)
                        .offset(x: 3, y: (compact ? 7 : 10) + 17 - 3)
                        .opacity(unread ? 1 : 0)
                        .scaleEffect(unread ? 1 : 0.3)
                        .animation(.spring(response: 0.3), value: unread)
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { h in withAnimation(.easeOut(duration: 0.12)) { hovering = h } }
    }
}

struct NoteRow: View {
    @EnvironmentObject var c: PanelController
    let note: Note
    let selected: Bool
    let selection: Namespace.ID

    var body: some View {
        SelectableRow(selected: selected, selection: selection, unread: note.isUnread, action: { c.select(note) }) {
            HStack(alignment: .top, spacing: 11) {
                Group {
                    if gravatarHash(note.icon) != nil {
                        Avatar(url: note.icon, kind: note.kind)
                            .hovercard { PersonCard(avatar: note.icon, name: note.actor) }
                    } else {
                        Avatar(url: note.icon, kind: note.kind)
                    }
                }
                .driftTag("icon")

                VStack(alignment: .leading, spacing: 2) {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        (Text(note.actor ?? "").fontWeight(.semibold)
                         + Text(note.actor == nil ? note.action : " " + note.action).foregroundStyle(.secondary))
                            .lineLimit(1)
                            .driftTag("who")
                        Spacer(minLength: 4)
                        ReminderClock(id: Reminder.id(note: note))
                        Text(note.date.map(shortTime) ?? "")
                            .font(.system(size: ts(11)).monospacedDigit())
                            .foregroundStyle(note.isUnread ? Color.accentColor : .secondary)
                            .driftTag("time")
                    }
                    .font(.system(size: ts(12)))

                    if let target = note.target {
                        Text(target.plainText)
                            .font(.system(size: ts(13), weight: note.isUnread ? .semibold : .medium))
                            .lineLimit(2)
                            .driftTag("title")
                    }
                    if let excerpt = note.excerpt, !excerpt.isEmpty {
                        Text(excerpt).font(.system(size: ts(12))).foregroundStyle(.secondary).lineLimit(2)
                            .driftTag("excerpt")
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .multilineTextAlignment(.leading)
            }
        }
        .contextMenu {
            Button(note.isUnread ? "Mark as Read" : "Mark as Unread") {
                note.isUnread ? c.store.markRead(note) : c.store.markUnread(note)
            }
            RemindItems(id: Reminder.id(note: note)) { Reminders.shared.remind(note, at: $0) }
            Divider()
            Button("Open in Browser") { c.store.openInBrowser(note) }
        }
    }
}

struct PostRow: View {
    @EnvironmentObject var reader: ReaderStore
    @EnvironmentObject var c: PanelController
    let post: ReaderPost
    let selected: Bool
    let selection: Namespace.ID

    var body: some View {
        let site = post.site_name ?? reader.siteName(post.site_ID)
        SelectableRow(selected: selected, selection: selection, unread: !reader.isSeen(post), action: { c.select(post) }) {
            HStack(alignment: .top, spacing: 11) {
                Group {
                    if post.isExternal {
                        SiteIcon(url: reader.icon(for: post), name: site, size: 34)
                    } else {
                        SiteIcon(url: reader.icon(for: post), name: site, size: 34)
                            .hovercard { SiteCard(id: post.site_ID, name: site, icon: reader.icon(for: post)) }
                    }
                }
                .driftTag("icon")

                VStack(alignment: .leading, spacing: 2) {
                    HStack(alignment: .firstTextBaseline, spacing: 4) {
                        Text(site.plainText).fontWeight(.semibold).foregroundStyle(.secondary).lineLimit(1)
                            .driftTag("who")
                        Spacer(minLength: 4)
                        ReminderClock(id: Reminder.id(post: post))
                        Text(post.dateValue.map(shortTime) ?? "")
                            .font(.system(size: ts(11)).monospacedDigit())
                            .foregroundStyle(.secondary)
                            .driftTag("time")
                    }
                    .font(.system(size: ts(12)))

                    Text((post.title ?? "").plainText.isEmpty ? "Untitled" : (post.title ?? "").plainText)
                        .font(.system(size: ts(13), weight: .semibold))
                        .lineLimit(2)
                        .driftTag("title")
                    let excerpt = (post.excerpt ?? "").plainText
                    if !excerpt.isEmpty {
                        Text(excerpt).font(.system(size: ts(12))).foregroundStyle(.secondary).lineLimit(3)
                            .driftTag("excerpt")
                    }
                    HStack(spacing: 6) {
                        if let name = post.author?.name, !name.isEmpty, name != site {
                            Text(name)
                        }
                        if let time = post.readingTime { Text(time) }
                        if let views = reader.views(post) {
                            HStack(spacing: 2) {
                                SignalBars()
                                Text(views)
                            }
                            .help("\(views) views")
                        }
                        if let like = reader.likeState(post), like.count > 0 {
                            HStack(spacing: 2) {
                                LikeStar(liked: like.liked, size: 10, idle: .secondary)
                                Text("\(like.count)")
                                    .contentTransition(.numericText(value: Double(like.count)))
                            }
                        }
                        if let comments = post.comment_count, comments > 0 {
                            HStack(spacing: 2) {
                                Image(systemName: "bubble.left")
                                Text("\(comments)")
                            }
                            .help(comments == 1 ? "1 comment" : "\(comments) comments")
                        }
                        if reader.isSaved(post) && reader.feed != .saved { // everything in Saved is saved
                            Image(systemName: "bookmark.fill").foregroundStyle(Color.accentColor)
                        }
                    }
                    .font(.system(size: ts(11)))
                    .foregroundStyle(.secondary) // tertiary was too faint to read over the panel's material
                    .driftTag("foot")
                    .padding(.top, 1)
                    .task(id: post.id) { await reader.loadViews(post) }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .multilineTextAlignment(.leading)
            }
        }
        .contextMenu {
            Button(reader.isSeen(post) ? "Mark as Unread" : "Mark as Read") { reader.setSeen(post, !reader.isSeen(post)) }
            if !post.fromSiteFeed {
                Button(reader.isSaved(post) ? "Remove from Saved" : "Save Post") { reader.toggleSave(post) }
            }
            RemindItems(id: Reminder.id(post: post)) { Reminders.shared.remind(post, at: $0) }
            if reader.canLike(post) {
                Button(reader.likeState(post)?.liked == true ? "Unlike Post" : "Like Post") {
                    Task { await reader.toggleLike(post) }
                }
            }
            // Through the controller, so from Saved it opens in the Reader, with Back.
            if post.site_ID != 0 { // a feed WordPress.com has no ID for yet has nothing to open
                Button("Show Only \(site)") { c.openSite(post.site_ID, isFeed: post.isExternal, name: site) }
            }
            Divider()
            Button("Open in Browser") {
                if let s = post.URL, let url = URL(string: s) { openLink(url) }
            }
        }
    }
}

/// Cross-posts are pointers to a post on another P2, so they get a slim row:
/// where it came from → where it landed, and the title.
struct XPostRow: View {
    @EnvironmentObject var reader: ReaderStore
    @EnvironmentObject var c: PanelController
    let post: ReaderPost
    let selected: Bool
    let selection: Namespace.ID

    var body: some View {
        let source = post.xpostSource
        SelectableRow(selected: selected, selection: selection, unread: !reader.isSeen(post), compact: true, action: { c.select(post) }) {
            HStack(alignment: .top, spacing: 11) {
                // Where it came from, badged as a cross-post (like the notification type badges).
                SiteIcon(url: post.xpostOrigin.flatMap { reader.icon(forSite: $0.site) },
                         name: source.handle.replacingOccurrences(of: "+", with: ""), size: 26)
                    .overlay(alignment: .bottomTrailing) {
                        Image(systemName: "arrow.turn.down.right")
                            .font(.system(size: ts(6.5), weight: .bold))
                            .foregroundStyle(.white)
                            .frame(width: 13, height: 13)
                            .background(Color.gray.gradient, in: Circle())
                            .overlay(Circle().stroke(Color(nsColor: .windowBackgroundColor), lineWidth: 1.5))
                            .offset(x: 4, y: 4)
                            .driftTag("kind", shift: CGSize(width: 4, height: 4))
                    }
                    .driftTag("icon")
                    .hovercard {
                        if let origin = post.xpostOrigin {
                            SiteCard(id: origin.site, name: source.name ?? source.handle,
                                     icon: reader.icon(forSite: origin.site))
                        }
                    }
                    .frame(width: 34)
                    .task { if let origin = post.xpostOrigin { await reader.loadIcon(forSite: origin.site) } }

                VStack(alignment: .leading, spacing: 1) {
                    HStack(alignment: .firstTextBaseline, spacing: 4) {
                        Text(source.handle).fontWeight(.semibold)
                        Image(systemName: "arrow.right").font(.system(size: ts(8), weight: .bold)).foregroundStyle(.tertiary)
                        Text(post.destinationHandle)
                        if reader.isSaved(post) && reader.feed != .saved {
                            Image(systemName: "bookmark.fill").font(.system(size: ts(9))).foregroundStyle(Color.accentColor)
                        }
                        Spacer(minLength: 4)
                        Text(post.dateValue.map(shortTime) ?? "").monospacedDigit()
                            .driftTag("time")
                    }
                    .font(.system(size: ts(11.5)))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .driftTag("line")

                    Text(post.xpostTitle)
                        .font(.system(size: ts(12.5), weight: .medium))
                        .lineLimit(2)
                        .driftTag("title")
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .multilineTextAlignment(.leading)
            }
        }
        .help("Cross-posted from \(source.name ?? source.handle) to \(post.site_name ?? post.destinationHandle)")
        .contextMenu {
            Button(reader.isSaved(post) ? "Remove from Saved" : "Save Post") { reader.toggleSave(post) }
            Divider()
            Button("Open Original in Browser") {
                if let s = post.originalURL ?? post.URL, let url = URL(string: s) { openLink(url) }
            }
        }
    }
}

/// People are circles; sites are rounded squares.
struct SiteIcon: View {
    let url: String?
    let name: String
    let size: CGFloat

    var body: some View {
        AsyncImage(url: url.flatMap(URL.init(string:))) { img in
            img.resizable().scaledToFill()
        } placeholder: {
            ZStack {
                LinearGradient(colors: [hue.opacity(0.85), hue], startPoint: .top, endPoint: .bottom)
                Text(String(name.plainText.prefix(1)).uppercased())
                    .font(.system(size: size * 0.45, weight: .semibold, design: .rounded))
                    .foregroundStyle(.white)
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: size * 0.24, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: size * 0.24, style: .continuous)
            .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5))
    }

    private var hue: Color {
        let palette: [Color] = [.blue, .purple, .pink, .orange, .teal, .indigo, .green]
        // Stable across launches (String.hashValue is randomized per process).
        return palette[name.unicodeScalars.reduce(0) { $0 + Int($1.value) } % palette.count]
    }
}

struct Avatar: View {
    let url: String?
    let kind: Note.Kind

    var body: some View {
        AsyncImage(url: url.flatMap(URL.init(string:))) { img in
            img.resizable().scaledToFill()
        } placeholder: {
            Color.secondary.opacity(0.15)
        }
        .frame(width: 34, height: 34)
        .clipShape(Circle())
        .overlay(Circle().strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5))
        .overlay(alignment: .bottomTrailing) {
            Image(systemName: glyph.symbol)
                .font(.system(size: 7.5, weight: .bold))
                .foregroundStyle(.white)
                .frame(width: 15, height: 15)
                .background(glyph.color.gradient, in: Circle())
                .overlay(Circle().stroke(Color(nsColor: .windowBackgroundColor), lineWidth: 1.5))
                .offset(x: 3, y: 3)
                .driftTag("kind", shift: CGSize(width: 3, height: 3))
        }
    }

    private var glyph: (symbol: String, color: Color) {
        switch kind {
        case .mention: return ("at", .orange)
        case .comment: return ("bubble.left.fill", .blue)
        case .like: return ("star.fill", .like)
        case .follow: return ("person.fill", .green)
        case .other: return ("bell.fill", .gray)
        }
    }
}

import SwiftUI

// MARK: - Reader pane

struct DetailPane: View {
    @EnvironmentObject var reader: ReaderStore
    @EnvironmentObject var c: PanelController
    /// The open notification's post, looked up so it can be liked and saved like a Reader post.
    @State private var notePost: ReaderPost?

    /// The post a notification is about (a mention, a comment, a like on it); nil for follows and the like.
    private var notePostKey: String? {
        guard c.section == .notifications, let t = c.commentTarget else { return nil }
        return "\(t.site)-\(t.post)"
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 4) {
                if c.mode == .attached {
                    IconButton("xmark", help: "Close reader (esc)") { c.closeDetail() }.driftTag("detail.close")
                }
                if c.section == .browse, c.siteReturn != nil, c.selectedPostID != nil {
                    IconButton("chevron.left", help: "Back to \(c.siteReturn?.name ?? "the site") (esc)") { c.backToSite() }
                        .driftTag("detail.back")
                }
                if let post = c.showsPostDetail ? c.selectedPost : notePost {
                    if reader.canLike(post) {
                        LikeButton(state: reader.likeState(post)) { Task { await reader.toggleLike(post) } }
                            .driftTag("detail.like")
                            .id(post.id) // a new post's like state shouldn't play the like animation
                            .task(id: post.id) { await reader.loadLikeState(for: post) }
                    }
                    if !post.fromSiteFeed { // read from the site itself: WordPress.com can't save it
                        IconButton(reader.isSaved(post) ? "bookmark.fill" : "bookmark",
                                   help: reader.isSaved(post) ? "Remove from Saved (s)" : "Save post (s)",
                                   tint: reader.isSaved(post) ? .accentColor : nil) { reader.toggleSave(post) }
                            .driftTag("detail.save")
                    }
                }
                if c.showsPostDetail, let post = c.selectedPost {
                    RemindMenu(id: Reminder.id(post: post)) { Reminders.shared.remind(post, at: $0) }
                } else if c.section == .notifications, let note = c.selectedNote {
                    RemindMenu(id: Reminder.id(note: note)) { Reminders.shared.remind(note, at: $0) }
                }
                IconButton("safari", help: "Open in browser (o)") { c.openSelectedInBrowser() }
                    .driftTag("detail.open")
                    .disabled(c.selectedNote == nil && c.selectedPost == nil && c.sitePage == nil)
                Spacer()
                // Prev/next sit on the right, next to the list they step through.
                if let p = c.position {
                    Text("\(p.index + 1) of \(p.count)")
                        .font(.system(size: 11).monospacedDigit())
                        .foregroundStyle(.secondary)
                        .driftTag("detail.pos")
                        .padding(.trailing, 4)
                }
                IconButton("chevron.up", help: "Previous (k)") { c.move(-1) }
                    .driftTag("detail.prev")
                    .disabled((c.position?.index ?? 0) == 0)
                IconButton("chevron.down", help: "Next (j)") { c.move(1) }
                    .driftTag("detail.next")
                    .disabled(c.position.map { $0.index == $0.count - 1 } ?? true)
            }
            .padding(.horizontal, 12)
            .frame(height: 48)
            .background(WindowDragArea { c.dragWindow(with: $0) })
            .task(id: notePostKey) {
                notePost = nil
                guard notePostKey != nil, let t = c.commentTarget else { return }
                notePost = await reader.post(site: t.site, post: t.post)
            }

            Divider().opacity(0.6)

            Group {
                if c.section == .notifications, let note = c.selectedNote {
                    WebContent(id: "n\(note.id)", baseURL: note.url) { await c.store.page(for: note) }
                } else if c.showsPostDetail, let post = c.selectedPost {
                    WebContent(id: post.id, baseURL: post.URL) { await reader.page(for: post) }
                } else if let site = c.sitePage {
                    SitePage(candidate: site).id(site.id)
                } else {
                    ReaderPlaceholder(reader: c.showsPosts)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            // Folded away rather than removed, so the article doesn't reload when it comes back.
            .frame(maxHeight: c.commentsPlace == .below && c.commentsOpen && c.commentsExpanded && c.commentTarget != nil ? 0 : .infinity)
            .clipped()

            // Not re-identified per post: the drawer stays put and swaps its thread. With comments on the
            // right, the closed strip stays here and the open list moves to its own column.
            if let t = c.commentTarget, !c.commentsColumnShown {
                CommentsDrawer(site: t.site, post: t.post)
            }
        }
        .background(Color(nsColor: .textBackgroundColor).opacity(0.55))
    }
}

struct WebContent: View {
    let id: String
    let baseURL: String?
    let load: () async -> String

    var body: some View {
        Loaded(baseURL: baseURL, load: load).id(id)
    }

    private struct Loaded: View {
        let baseURL: String?
        let load: () async -> String
        @State private var html: String?
        @State private var slow = false
        @State private var attempt = 0

        var body: some View {
            ZStack {
                if let html {
                    HTMLView(html: html, baseURL: baseURL.flatMap(URL.init(string:))).transition(.opacity)
                } else if slow {
                    // Still nothing after a while: say so, and offer a way out.
                    VStack(spacing: 10) {
                        Text("This is taking a while.").font(.system(size: 13, weight: .medium)).foregroundStyle(.secondary)
                        HStack {
                            Button("Try Again") { slow = false; attempt += 1 }
                            if let url = baseURL.flatMap(URL.init(string:)) {
                                Button("Open in Browser") { openLink(url) }
                            }
                        }
                        .controlSize(.small)
                    }
                } else {
                    ProgressView().controlSize(.small)
                }
            }
            .animation(.easeOut(duration: 0.18), value: html != nil)
            .task(id: attempt) { html = await load() }
            .task(id: attempt) {
                try? await Task.sleep(for: .seconds(10))
                if html == nil, !Task.isCancelled { slow = true }
            }
        }
    }
}

struct ReaderPlaceholder: View {
    let reader: Bool

    var body: some View {
        VStack(spacing: 12) {
            Image(nsImage: DispatchMark.image(size: 40, height: 36))
                .resizable()
                .frame(width: 40, height: 40)
                .opacity(0.18)
            Text("Pick something to read").font(.system(size: 13, weight: .medium)).foregroundStyle(.secondary)
            Text(reader ? "↑ ↓ or j k to move · l to like · s to save · o to open" : "↑ ↓ or j k to move · o to open in browser")
                .font(.system(size: 11))
                .foregroundStyle(.tertiary)
        }
    }
}

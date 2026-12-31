import SwiftUI

// MARK: - Comments

/// Closed: a row of avatars with chat-bubble snippets. Open: the same avatars and
/// bubbles spring into a threaded list that scrolls separately from the post.
/// With comments on the right (Settings → Reader), the closed strip stays under the post and the
/// open list is a column of its own beside the reader (`role: .column`).
struct CommentsDrawer: View {
    enum Role { case drawer, column }
    @EnvironmentObject var reader: ReaderStore
    @EnvironmentObject var c: PanelController
    let site: Int
    let post: Int
    var role: Role = .drawer
    @State private var comments: [PostComment]?
    @State private var appeared = false
    @State private var focus: Int?
    @State private var replyTo: PostComment?
    @State private var draft = ""
    @State private var sending = false
    @State private var sendError: String?
    /// Moving to another post while its thread loads: the old one stays, dimmed, so nothing jumps.
    @State private var switching = false
    @FocusState private var composing: Bool
    @Namespace private var ns

    private let spring = Animation.spring(response: 0.48, dampingFraction: 0.8)
    private var key: String { "\(site)-\(post)" }
    /// Which thread `draft` belongs to: half-written comments are kept per post, not thrown away.
    @State private var draftKey = ""

    var body: some View {
        // A real (zero-height) view so `.task` runs before there's anything to show.
        VStack(spacing: 0) {
            Color.clear.frame(height: 0)
            if role == .column {
                column
            } else if let comments {
                VStack(spacing: 0) {
                    Divider().opacity(0.6)
                    header(comments.count)
                    if c.commentsOpen && c.commentsPlace == .below {
                        if !comments.isEmpty { list(comments) }
                        composer
                    } else if !comments.isEmpty {
                        strip(comments)
                    }
                }
                .background(Color.primary.opacity(0.025))
                .opacity(switching ? 0.45 : 1)
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .onChange(of: c.replyRequest) { _, _ in replyFromKeyboard() }
        .onDisappear {
            guard !draftKey.isEmpty else { return }
            reader.drafts[draftKey] = draft.isEmpty ? nil : draft
            reader.replyTargets[draftKey] = draft.isEmpty ? nil : replyTo
        }
        .task(id: key) {
            // First time: slide up and pop the bubbles in. After that, just swap threads.
            guard comments != nil else {
                draftKey = key
                draft = reader.drafts[key] ?? ""
                replyTo = draft.isEmpty ? nil : reader.replyTargets[key]
                let loaded = await reader.comments(site: site, post: post)
                withAnimation(.spring(response: 0.4, dampingFraction: 0.85)) { comments = loaded }
                if role == .column { takeQueued() }
                try? await Task.sleep(for: .milliseconds(60))
                appeared = true
                await refresh()
                return
            }
            reader.drafts[draftKey] = draft.isEmpty ? nil : draft
            reader.replyTargets[draftKey] = draft.isEmpty ? nil : replyTo
            draftKey = key
            draft = reader.drafts[key] ?? ""
            replyTo = draft.isEmpty ? nil : reader.replyTargets[key]
            sendError = nil
            focus = nil
            if let cached = reader.cachedComments(site: site, post: post) {
                comments = cached
                switching = false
            } else {
                withAnimation(.easeOut(duration: 0.12)) { switching = true }
                comments = await reader.comments(site: site, post: post)
                guard !Task.isCancelled else { return }
                withAnimation(.easeOut(duration: 0.12)) { switching = false }
            }
            await refresh()
        }
    }

    /// `r`: the composer, replying to the notification's comment when it's a comment notification.
    private func replyFromKeyboard() {
        if role == .drawer && c.commentsPlace == .right {
            c.queuedReply = .keyboard
            withAnimation(spring) { c.commentsOpen = true }
            return
        }
        let commentID = c.section == .notifications ? c.selectedNote?.meta?.ids?.comment : nil
        startReply(to: commentID.flatMap { id in comments?.first { $0.id == id } })
    }

    /// Swaps in the latest thread. What was showing came from a cache that may be well behind.
    private func refresh() async {
        let latest = await reader.comments(site: site, post: post, fresh: true)
        guard !Task.isCancelled, let current = comments,
              latest.map(\.id) != current.map(\.id) || latest.map(\.likeCount) != current.map(\.likeCount) else { return }
        withAnimation(spring) { comments = latest }
    }

    private func toggle(focusing id: Int? = nil) {
        focus = id
        if role == .drawer && c.commentsPlace == .right && !c.commentsOpen { c.queuedFocus = id }
        withAnimation(spring) { c.commentsOpen.toggle() }
    }

    /// The column just opened: scroll to the bubble that was clicked, or start the reply that was asked for.
    private func takeQueued() {
        focus = c.queuedFocus ?? focus
        c.queuedFocus = nil
        guard let queued = c.queuedReply else { return }
        c.queuedReply = nil
        switch queued {
        case .post: startReply(to: nil)
        case .keyboard: replyFromKeyboard()
        }
    }

    /// Opens the list with the comment box focused, replying to `comment` (or the post).
    private func startReply(to comment: PostComment?) {
        // The strip under the post, with comments on the right: the column opens and starts the reply.
        if role == .drawer && c.commentsPlace == .right {
            c.queuedReply = .post
            withAnimation(spring) { c.commentsOpen = true }
            return
        }
        replyTo = comment
        sendError = nil
        if !c.commentsOpen { focus = comment?.id; withAnimation(spring) { c.commentsOpen = true } }
        DispatchQueue.main.async { composing = true }
    }

    private func toggleLike(_ comment: PostComment) {
        guard let i = comments?.firstIndex(where: { $0.id == comment.id }) else { return }
        let like = !comment.iLike
        // Flip it right away; settle on WordPress.com's count when it answers.
        withAnimation(.spring(response: 0.3, dampingFraction: 0.6)) {
            comments?[i].iLike = like
            comments?[i].likeCount += like ? 1 : -1
        }
        Task {
            var result: (iLike: Bool, count: Int)?
            do { result = try await reader.setLike(like, comment: comment.id, site: site) }
            catch { sendError = (like ? "Couldn’t like that comment. " : "Couldn’t remove your like. ") + friendly(error) }
            guard let j = comments?.firstIndex(where: { $0.id == comment.id }) else { return }
            comments?[j].iLike = result?.iLike ?? !like
            comments?[j].likeCount = result?.count ?? comment.likeCount
            if let comments { reader.storeComments(comments, site: site, post: post) }
        }
    }

    private func send() {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !sending else { return }
        sending = true
        sendError = nil
        let session = Telemetry.shared.session
        Task {
            defer { sending = false }
            do {
                var new = try await reader.postComment(text, site: site, post: post, replyingTo: replyTo?.id)
                Telemetry.shared.count(.commentSent, "reader", session: session)
                var list = comments ?? []
                // Replies go after the parent's existing replies; new comments go at the end.
                if let parent = replyTo, let p = list.firstIndex(where: { $0.id == parent.id }) {
                    new.depth = list[p].depth + 1
                    var at = p + 1
                    while at < list.count, list[at].depth > list[p].depth { at += 1 }
                    list.insert(new, at: at)
                } else {
                    list.append(new)
                }
                withAnimation(spring) { comments = list }
                reader.storeComments(list, site: site, post: post)
                focus = new.id
                draft = ""
                reader.drafts[key] = nil
                reader.replyTargets[key] = nil
                replyTo = nil
            } catch {
                sendError = error.localizedDescription
            }
        }
    }

    private var composer: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let replyTo {
                HStack(spacing: 4) {
                    Image(systemName: "arrowshape.turn.up.left.fill").font(.system(size: ts(9)))
                    Text("Replying to \(replyTo.author?.name ?? "comment")").lineLimit(1)
                    Button { self.replyTo = nil } label: { Image(systemName: "xmark").font(.system(size: ts(8), weight: .bold)) }
                        .buttonStyle(.plain)
                        .help("Comment on the post instead")
                }
                .font(.system(size: ts(11)))
                .foregroundStyle(.secondary)
            }
            HStack(alignment: .bottom, spacing: 8) {
                TextField(replyTo == nil ? "Add a comment…" : "Write a reply…", text: $draft, axis: .vertical)
                    .textFieldStyle(.plain)
                    .font(.system(size: ts(12.5)))
                    .lineSpacing(3)
                    .lineLimit(1...6)
                    .focused($composing)
                    .disabled(sending)
                    .onExitCommand { if replyTo != nil { replyTo = nil } else { composing = false } }
                    .padding(.horizontal, 11)
                    .padding(.vertical, 8)
                    .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.primary.opacity(0.06)))
                    .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .strokeBorder(Color.accentColor.opacity(composing ? 0.5 : 0), lineWidth: 1))
                    .driftTag("comments.field")
                Button(action: send) {
                    if sending {
                        ProgressView().controlSize(.small).frame(width: 24, height: 24)
                    } else {
                        Image(systemName: "arrow.up.circle.fill").font(.system(size: ts(24)))
                    }
                }
                .buttonStyle(.plain)
                .foregroundStyle(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? Color.secondary.opacity(0.4) : Color.accentColor)
                .disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || sending)
                .keyboardShortcut(.return, modifiers: .command)
                .help("Send (⌘↩)")
            }
            if let sendError {
                Text(sendError).font(.system(size: ts(11))).foregroundStyle(.red)
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 8)
        .padding(.bottom, 18) // clears the panel's resize handle
    }

    private func header(_ count: Int) -> some View {
        Button { toggle() } label: {
            HStack(spacing: 6) {
                Image(systemName: "bubble.left.and.bubble.right.fill")
                    .font(.system(size: ts(11)))
                    .foregroundStyle(Color.accentColor)
                Text(count == 0 ? "Add a comment" : count == 1 ? "1 comment" : "\(count) comments")
                    .font(.system(size: ts(12), weight: .semibold))
                if !draft.isEmpty && !c.commentsOpen { // a half-written comment is waiting
                    Text("Draft").font(.system(size: ts(10.5), weight: .semibold)).foregroundStyle(Color.accentColor)
                        .padding(.horizontal, 6).padding(.vertical, 1)
                        .background(Capsule().fill(Color.accentColor.opacity(0.12)))
                }
                Spacer()
                Image(systemName: "chevron.up")
                    .font(.system(size: ts(10), weight: .bold))
                    .foregroundStyle(.secondary)
                    .rotationEffect(.degrees(c.commentsOpen ? 180 : 0))
            }
            .padding(.horizontal, 16)
            .frame(height: 34)
            .contentShape(Rectangle())
            .driftTag("comments.head")
        }
        .buttonStyle(.plain)
        .help(c.commentsOpen ? "Hide comments" : "Show comments")
        .overlay(alignment: .trailing) {
            if c.commentsOpen && c.commentsPlace == .below {
                // Left of the chevron: comments over the whole reader, or back to sharing it with the post.
                IconButton(c.commentsExpanded ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right",
                           help: c.commentsExpanded ? "Show the post too" : "Comments full height") {
                    withAnimation(spring) { c.commentsExpanded.toggle() }
                }
                .driftTag("comments.expand")
                .padding(.trailing, 36)
                .transition(.opacity)
            }
        }
    }

    /// On the right: the thread top to bottom beside the post, its header level with the reader's toolbar,
    /// the comment box at its foot.
    @ViewBuilder private var column: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Image(systemName: "bubble.left.and.bubble.right.fill")
                    .font(.system(size: ts(11)))
                    .foregroundStyle(Color.accentColor)
                Text(columnTitle).font(.system(size: ts(12), weight: .semibold))
                Spacer()
                IconButton("sidebar.right", help: "Hide comments (c)") { withAnimation(spring) { c.commentsOpen = false } }
                    .driftTag("comments.hide")
            }
            .padding(.leading, 16)
            .padding(.trailing, 10)
            .frame(height: 48)
            .background(WindowDragArea { c.dragWindow(with: $0) })
            Divider().opacity(0.6)
            if let comments {
                if comments.isEmpty {
                    Text("No comments yet")
                        .font(.system(size: ts(12)))
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    list(comments)
                }
                composer
            } else {
                ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(maxHeight: .infinity)
        .background(Color.primary.opacity(0.025))
        .opacity(switching ? 0.45 : 1)
    }

    private var columnTitle: String {
        guard let n = comments?.count else { return "Comments" }
        return n == 0 ? "Add a comment" : n == 1 ? "1 comment" : "\(n) comments"
    }

    private func strip(_ comments: [PostComment]) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(alignment: .top, spacing: 14) {
                ForEach(Array(comments.enumerated()), id: \.element.id) { i, comment in
                    Button { toggle(focusing: comment.id) } label: {
                        CommentBubble(comment: comment, expanded: false, ns: ns)
                            .driftTag("comments.bubble.\(i)")
                    }
                    .buttonStyle(.plain)
                    .help(comment.author?.name ?? "")
                    // Bubbles pop in one after another.
                    .opacity(appeared ? 1 : 0)
                    .offset(y: appeared ? 0 : 10)
                    .scaleEffect(appeared ? 1 : 0.85, anchor: .bottomLeading)
                    .animation(.spring(response: 0.42, dampingFraction: 0.68).delay(Double(min(i, 14)) * 0.045),
                               value: appeared)
                }
                Button { startReply(to: nil) } label: {
                    Image(systemName: "plus.bubble")
                        .font(.system(size: ts(13)))
                        .foregroundStyle(.secondary)
                        .frame(width: 34, height: 34)
                        .background(Circle().fill(Color.primary.opacity(0.06)))
                        .driftTag("comments.add")
                }
                .buttonStyle(.plain)
                .help("Add a comment")
                .opacity(appeared ? 1 : 0)
                .animation(.easeOut(duration: 0.3).delay(Double(min(comments.count, 14)) * 0.045), value: appeared)
            }
            .padding(.horizontal, 16)
            .padding(.top, 2)
            .padding(.bottom, 14)
            .background(WheelScrollsSideways())
        }
        .id(key) // each thread starts scrolled to its first comment
    }

    private func list(_ comments: [PostComment]) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 14) {
                    ForEach(comments) { comment in
                        VStack(alignment: .leading, spacing: 4) {
                            CommentBubble(comment: comment, expanded: true, ns: ns)
                            CommentActions(comment: comment, replying: replyTo?.id == comment.id,
                                           like: { toggleLike(comment) }, reply: { startReply(to: comment) })
                                .padding(.leading, 47) // lined up with the bubble's text, clear of its rounded corner
                        }
                        .padding(.leading, CGFloat(min(comment.depth, 3)) * 24)
                        .id(comment.id)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 4)
                .padding(.bottom, 16)
            }
            .id(key)
            .frame(maxHeight: .infinity)
            .driftTag("comments.list")
            .onAppear {
                if let focus { DispatchQueue.main.async { withAnimation(spring) { proxy.scrollTo(focus, anchor: .top) } } }
            }
        }
        .frame(maxWidth: .infinity)
        .frame(minHeight: 160, idealHeight: 280, maxHeight: .infinity)
        .layoutPriority(1)
    }
}

/// One comment: avatar plus a speech bubble. Shares geometry IDs between the
/// strip and the list so toggling morphs one into the other.
struct CommentBubble: View {
    @EnvironmentObject var c: PanelController // re-renders on a text size change
    let comment: PostComment
    let expanded: Bool
    let ns: Namespace.ID

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            AsyncImage(url: comment.author?.avatar_URL.flatMap(URL.init(string:))) { img in
                img.resizable().scaledToFill()
            } placeholder: {
                Color.secondary.opacity(0.2)
            }
            .frame(width: 28, height: 28)
            .clipShape(Circle())
            .overlay(Circle().strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5))
            .hovercard(edge: .top) { PersonCard(avatar: comment.author?.avatar_URL, name: comment.author?.name) }
            .matchedGeometryEffect(id: "avatar\(comment.id)", in: ns)

            VStack(alignment: .leading, spacing: 3) {
                if expanded {
                    HStack(spacing: 6) {
                        Text(comment.author?.name ?? "Someone").font(.system(size: ts(12), weight: .semibold))
                        if let date = comment.dateValue {
                            // "3 hours ago", like the reader's byline (style: .relative read "1 hr, 0 min").
                            Text(RelativeDateTimeFormatter().localizedString(for: date, relativeTo: .now))
                                .font(.system(size: ts(11))).foregroundStyle(.tertiary)
                        }
                    }
                }
                Text(expanded ? comment.text : comment.snippet)
                    .font(.system(size: expanded ? 12.5 : 12))
                    .lineSpacing(expanded ? 3.5 : 2)
                    .lineLimit(expanded ? nil : 2)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }
            .padding(.horizontal, 11)
            .padding(.vertical, 7)
            .frame(width: expanded ? nil : 190, alignment: .leading)
            .background(
                UnevenRoundedRectangle(topLeadingRadius: 4, bottomLeadingRadius: 14,
                                       bottomTrailingRadius: 14, topTrailingRadius: 14, style: .continuous)
                    .fill(Color.primary.opacity(0.07))
                    .matchedGeometryEffect(id: "bubble\(comment.id)", in: ns)
            )
        }
        // Short comments get short bubbles; long ones wrap at the drawer's width.
        .frame(maxWidth: expanded ? .infinity : nil, alignment: .leading)
        .padding(.top, 2)
    }
}

/// Like and Reply, under a comment in the open list.
struct CommentActions: View {
    @EnvironmentObject var c: PanelController // re-renders on a text size change
    let comment: PostComment
    let replying: Bool
    let like: () -> Void
    let reply: () -> Void

    var body: some View {
        HStack(spacing: 14) {
            Button(action: like) {
                HStack(spacing: 3) {
                    LikeStar(liked: comment.iLike, size: 11)
                    if comment.likeCount > 0 {
                        Text("\(comment.likeCount)").monospacedDigit()
                            .contentTransition(.numericText(value: Double(comment.likeCount)))
                    }
                }
            }
            .help(comment.iLike ? "Unlike" : "Like")
            Button(action: reply) { Text("Reply") }
                .foregroundStyle(replying ? Color.accentColor : Color.secondary)
                .help("Reply to \(comment.author?.name ?? "this comment")")
        }
        .buttonStyle(.plain)
        .font(.system(size: ts(11), weight: .medium))
        .foregroundStyle(.secondary)
    }
}

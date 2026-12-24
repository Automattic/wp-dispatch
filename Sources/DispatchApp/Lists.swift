import SwiftUI

// MARK: - Lists

struct NotificationList: View {
    @EnvironmentObject var store: Store
    @EnvironmentObject var c: PanelController
    @Namespace private var selection

    var body: some View {
        let notes = c.visibleNotes
        if let error = store.error {
            ErrorBanner(message: error) { Task { await c.refreshCurrent() } }
        }
        if notes.isEmpty && !store.isLoading {
            EmptyState(symbol: c.unreadOnly ? "checkmark.circle" : "tray",
                       title: c.unreadOnly ? "All caught up" : "No notifications")
        } else {
            ScrollViewReader { proxy in
                ScrollView {
                    // ScrollView stacks with default spacing; keep the marker flush with the list.
                    VStack(spacing: 0) {
                        ListTop()
                        LazyVStack(spacing: 2) {
                            ForEach(Array(notes.enumerated()), id: \.element.id) { i, note in
                                NoteRow(note: note, selected: note.id == c.selectedID, selection: selection).id(note.id)
                                    .driftScope("row.\(i)")
                            }
                        }
                        .padding(.horizontal, 6)
                        .padding(.top, 6)
                        .padding(.bottom, c.mode == .attached ? 18 : 6)
                    }
                }
                .onChange(of: c.selectedID) { _, id in
                    if let id { withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo(id) } }
                }
                .onChange(of: c.scrollToTopRequest) { _, _ in
                    withAnimation(.easeOut(duration: 0.3)) { proxy.scrollTo(ListTop.id, anchor: .top) }
                }
            }
        }
    }
}

struct PostList: View {
    @EnvironmentObject var reader: ReaderStore
    @EnvironmentObject var c: PanelController
    @Namespace private var selection

    var body: some View {
        if let error = reader.error {
            ErrorBanner(message: error) { Task { await c.refreshCurrent() } }
        }
        if reader.posts.isEmpty {
            if reader.isLoading || !reader.hasLoaded {
                ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                switch reader.feed {
                case .saved: EmptyState(symbol: "bookmark", title: "Nothing saved yet",
                                        detail: "Press s while reading, or right-click a post")
                default: EmptyState(symbol: "newspaper", title: "No posts")
                }
            }
        } else {
            ScrollViewReader { proxy in
                ScrollView {
                    // ScrollView stacks with default spacing; keep the marker flush with the list.
                    VStack(spacing: 0) {
                        ListTop()
                        LazyVStack(spacing: 2) {
                            ForEach(Array(reader.posts.enumerated()), id: \.element.id) { i, post in
                                Group {
                                    if post.isXPost {
                                        XPostRow(post: post, selected: post.id == c.selectedPostID, selection: selection)
                                    } else {
                                        PostRow(post: post, selected: post.id == c.selectedPostID, selection: selection)
                                    }
                                }
                                    .driftScope("row.\(i)")
                                    .id(post.id)
                                    .onAppear {
                                        if post == reader.posts.last { Task { await reader.loadMore() } }
                                    }
                            }
                            if reader.isLoading {
                                ProgressView().controlSize(.small).padding(12)
                            }
                        }
                        .padding(.horizontal, 6)
                        .padding(.top, 6)
                        .padding(.bottom, c.mode == .attached ? 18 : 6)
                    }
                }
                .onChange(of: c.selectedPostID) { _, id in
                    if let id { withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo(id) } }
                }
                .onChange(of: c.scrollToTopRequest) { _, _ in
                    withAnimation(.easeOut(duration: 0.3)) { proxy.scrollTo(ListTop.id, anchor: .top) }
                }
                .onChange(of: reader.feed) { _, _ in
                    if let first = reader.posts.first { proxy.scrollTo(first.id, anchor: .top) }
                }
            }
        }
    }
}

/// Something went wrong loading a list: what happened, in words, and a way to try again.
struct ErrorBanner: View {
    let message: String
    let retry: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            Text(message).font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(2)
            Spacer(minLength: 4)
            Button("Try Again", action: retry).controlSize(.small)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(RoundedRectangle(cornerRadius: 9).fill(Color.orange.opacity(0.1)))
        .padding(.horizontal, 10)
        .padding(.top, 8)
    }
}

struct EmptyState: View {
    let symbol: String
    let title: String
    var detail: String?

    var body: some View {
        VStack(spacing: 8) {
            Image(systemName: symbol).font(.system(size: 28, weight: .light)).padding(.bottom, 2)
            Text(title).font(.system(size: 13, weight: .medium))
            if let detail { Text(detail).font(.system(size: 12)) }
        }
        .foregroundStyle(.secondary)
        .multilineTextAlignment(.center)
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

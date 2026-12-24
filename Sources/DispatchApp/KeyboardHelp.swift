import SwiftUI

// MARK: - Keyboard shortcuts

/// `?`: every shortcut, over the panel. Keep it in step with `PanelController.handleKey`.
struct KeyboardHelp: View {
    @EnvironmentObject var c: PanelController

    private let groups: [(String, [(keys: [String], what: String)])] = [
        ("Lists", [
            (["←", "→"], "Previous or next list, across places"),
            (["⇧←", "⇧→"], "Previous or next place"),
            (["⌘1", "…", "⌘5"], "Notifications, Reader, Browse, Saved, Later"),
            (["⇥", "⇧⇥"], "Next or previous place"),
            (["↑", "↓"], "Move through the list (or j, k)"),
            (["⌘↑"], "Back to the top"),
            (["⌘R"], "Refresh"),
            (["⌘N"], "Follow a site (when Subscriptions is Quick Follow)"),
            (["esc"], "Back out: a site’s feed, the reader, the panel"),
        ]),
        ("Reading", [
            (["Space", "⇧Space"], "Page down or up"),
            (["l"], "Like"), (["s"], "Save"), (["m"], "Remind me later"), (["o"], "Open in the browser"),
            (["u"], "Mark unread (or read)"), (["⌘+", "⌘−"], "Bigger or smaller text (⌘0 resets)"),
            (["click"], "An image, to open it in Quick Look"),
            (["c"], "Comments"), (["f"], "Comments full height"), (["r"], "Reply"), (["⌘↩"], "Send a comment"),
        ]),
        ("Later", [
            (["↑", "↓"], "Highlight a reminder"), (["↩"], "Open it"), (["⌫"], "Done"),
        ]),
    ]

    @ViewBuilder private var columns: some View {
        ForEach(groups, id: \.0) { title, rows in
            VStack(alignment: .leading, spacing: 7) {
                Text(title).font(.system(size: 12, weight: .semibold)).foregroundStyle(.secondary)
                ForEach(rows, id: \.what) { row in
                    HStack(spacing: 8) {
                        // One fixed column, so every description starts at the same place.
                        HStack(spacing: 3) { ForEach(row.keys, id: \.self) { Keycap($0) } }
                            .frame(width: 116, alignment: .leading)
                        Text(row.what).font(.system(size: 12)).fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
    }

    var body: some View {
        ZStack {
            Color.black.opacity(0.18).onTapGesture { c.showingKeys = false }
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Text("Keyboard Shortcuts").font(.system(size: 15, weight: .semibold))
                    Spacer()
                    IconButton("xmark", help: "Close (esc)") { c.showingKeys = false }
                }
                // Side by side when the reader is open; one scrolling column when it's just the list.
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .top, spacing: 28) { columns }.fixedSize()
                    ScrollView { VStack(alignment: .leading, spacing: 16) { columns } }
                }
            }
            .padding(18)
            .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(.regularMaterial)
                .shadow(color: .black.opacity(0.2), radius: 20, y: 8))
            .fixedSize(horizontal: false, vertical: false)
            .padding(16)
        }
    }
}

struct Keycap: View {
    let key: String
    init(_ key: String) { self.key = key }

    var body: some View {
        Text(key)
            .font(.system(size: 11, weight: .semibold))
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, 5)
            .frame(minWidth: 20, minHeight: 20)
            .background(RoundedRectangle(cornerRadius: 5).fill(Color.primary.opacity(0.07)))
            .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(Color.primary.opacity(0.12)))
    }
}

import SwiftUI

// MARK: - Browse
// Popular and recommended sites (`BrowseStore`). `BrowseList` is the whole view: it loads its own lists,
// shows its own Undo banner and scrolls by itself, so it can sit anywhere, including a tab of its own.
// Today three small entry points open it: A's Following header and B's Sites tab have a `BrowseButton`
// (setting `PanelController.browseOpen`), and C's palette shows it while its field is empty. A row opens
// the site's page in the reader pane (`onOpen`), to read before following; Follow follows at once, with Undo.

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
                         meta: site.browseMeta, action: { (onOpen ?? c.previewSite)(site) })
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

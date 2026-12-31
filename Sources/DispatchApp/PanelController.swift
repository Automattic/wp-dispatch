import AppKit
import Combine
import ServiceManagement
import SwiftUI
import WebKit

/// Borderless panels can't become key by default; we need key for keyboard nav and text fields.
final class Panel: NSPanel {
    override var canBecomeKey: Bool { true }
}

/// Owns the status item and the two homes for the UI: a panel hanging off the
/// menu bar (attached) and a regular resizable window (detached). The same
/// SwiftUI view moves between them, so state survives the switch.
@MainActor
final class PanelController: NSObject, ObservableObject, NSWindowDelegate {
    enum Mode { case attached, detached }
    /// The rail's five places, in its order (⌘1–⌘5): Notifications, the Reader (Blogs and Automattic),
    /// Browse (sites to follow, and in A and B the sites you follow), Saved, and Later (every reminder,
    /// whichever place it points at).
    enum Section: String, CaseIterable { case notifications, reader, browse, saved, later }
    /// Browse's two lists. Your sites is the Following list (A) or the Sites list (B); C has only Suggested.
    enum BrowseTab: String { case suggested, yours }

    @Published private(set) var mode: Mode = .attached
    @Published private(set) var showDetail = false
    @Published private(set) var selectedID: Int?
    @Published private(set) var selectedPostID: String?
    @Published private(set) var section = Section(rawValue: UserDefaults.standard.string(forKey: "section") ?? "") ?? .notifications
    /// Notes read during this session stay in the Unread list until the panel closes.
    @Published private(set) var keptVisible: Set<Int> = []
    /// Comments drawer under the reader; starts closed each launch, then sticks while you move between posts.
    /// Below the post, opening it fills the reader's height; on the right it's a column of its own.
    @Published var commentsOpen = false {
        didSet { if commentsOpen && !oldValue && commentsPlace == .below { commentsExpanded = true } }
    }
    /// The open drawer takes the reader's whole height, over the article. Sticks between posts too.
    @Published var commentsExpanded = false

    /// Settings → Reader → Comments open: under the post in the reader, or a column right of it.
    enum CommentsPlace: String, CaseIterable {
        case below, right
        var title: String {
            switch self {
            case .below: "Below the post"
            case .right: "In a panel on the right"
            }
        }
        /// The saved choice; nothing saved (or something unknown) keeps comments under the post.
        static func saved(_ raw: String?) -> CommentsPlace { raw.flatMap(CommentsPlace.init(rawValue:)) ?? .below }
        var hint: String {
            switch self {
            case .below: "Slides up over the post, full width and full height."
            case .right: "Beside the post, which stays in view. Dispatch widens to fit."
            }
        }
    }

    @Published var commentsPlace = CommentsPlace.saved(Demo.isOn ? nil : UserDefaults.standard.string(forKey: "commentsPlace")) {
        didSet {
            if !Demo.isOn { UserDefaults.standard.set(commentsPlace.rawValue, forKey: "commentsPlace") }
            if commentsPlace != oldValue { Telemetry.shared.setting("comments_place", commentsPlace.rawValue) }
        }
    }
    /// The comments column's width, on the right.
    let commentsWidth: CGFloat = 340
    /// The comments column is on screen: comments on the right, open, for something that has them.
    var commentsColumnShown: Bool {
        commentsPlace == .right && commentsOpen && commentTarget != nil && showDetail && store.isConnected
    }
    /// Asked for before the column was there (`r`, or a bubble clicked in the strip): the column does it once it opens.
    enum QueuedReply { case post, keyboard }
    var queuedReply: QueuedReply?
    var queuedFocus: Int?
    private var columnWas: (mode: Mode, shown: Bool)?
    /// How much the window actually grew for the column (less near the screen's edge), so closing it gives back only that.
    private var columnGrowth: CGFloat = 0
    /// Bumped by `r`: the comments drawer opens its composer, replying to the notification's comment if it has one.
    @Published private(set) var replyRequest = 0
    /// The keyboard shortcuts sheet (`?`).
    @Published var showingKeys = false
    /// Which part of the panel the introduction is talking about, so it can glow: the rail's places, or its gear.
    enum IntroSpot { case tabs, chrome }
    @Published var introSpot: IntroSpot?
    /// The highlighted row in Later, for ↑/↓, Return and ⌫. Later rows open in other sections, so it
    /// highlights instead of selecting.
    @Published var laterHighlight: String?
    /// The open article, for paging with Space.
    weak var article: WKWebView?
    /// The reader's text size (the web view's page zoom), set with ⌘+ / ⌘− / ⌘0.
    /// Lists and comments scale with it too (`ts`).
    @Published var textZoom = PanelController.textScale {
        didSet {
            UserDefaults.standard.set(textZoom, forKey: "textZoom")
            Self.textScale = textZoom
            article?.pageZoom = textZoom
        }
    }
    static var textScale: Double = UserDefaults.standard.object(forKey: "textZoom") as? Double ?? 1
    private static let zoomSteps: [Double] = [0.8, 0.9, 1, 1.1, 1.25, 1.4, 1.6]

    /// ⌘+ / ⌘−: the next text size up or down; 0 goes back to normal.
    func zoom(_ delta: Int) {
        guard delta != 0 else { textZoom = 1; return }
        let i = Self.zoomSteps.firstIndex { $0 >= textZoom - 0.001 } ?? 2
        textZoom = Self.zoomSteps[min(max(i + delta, 0), Self.zoomSteps.count - 1)]
    }
    /// Set by the list as it scrolls; shows the back-to-top button.
    @Published var listScrolled = false
    /// Bumped to ask the visible list to scroll to its top.
    @Published private(set) var scrollToTopRequest = 0
    @Published var unreadOnly = UserDefaults.standard.bool(forKey: "unreadOnly") {
        didSet { if !Demo.isOn { UserDefaults.standard.set(unreadOnly, forKey: "unreadOnly") } }
    }
    /// A Dock icon even while Dispatch lives in the menu bar. As a window it always has one.
    @Published var showInDock = UserDefaults.standard.bool(forKey: "showInDock") {
        didSet {
            UserDefaults.standard.set(showInDock, forKey: "showInDock"); updateDockIcon()
            if showInDock != oldValue { Telemetry.shared.setting("show_in_dock", showInDock) }
        }
    }
    /// A login item, through macOS's own list (System Settings → General → Login Items).
    @Published var opensAtLogin = !Demo.isOn && SMAppService.mainApp.status == .enabled {
        didSet {
            guard !Demo.isOn, opensAtLogin != (SMAppService.mainApp.status == .enabled) else { return }
            do {
                try opensAtLogin ? SMAppService.mainApp.register() : SMAppService.mainApp.unregister()
                Telemetry.shared.setting("open_at_login", opensAtLogin)
            } catch {
                opensAtLogin = SMAppService.mainApp.status == .enabled // say what actually happened
            }
        }
    }
    /// Launch as a window instead of in the menu bar.
    @Published var opensAsWindow = UserDefaults.standard.bool(forKey: "opensAsWindow") {
        didSet {
            UserDefaults.standard.set(opensAsWindow, forKey: "opensAsWindow")
            if opensAsWindow != oldValue { Telemetry.shared.setting("open_as_window", opensAsWindow) }
        }
    }

    /// Which way to manage the sites you follow (gear → Subscriptions). Three to try side by side:
    /// A, a Following list under Browse's Your sites; B, a Sites list there with a page per site; C, a ⌘N palette.
    enum SubsStyle: String, CaseIterable {
        case list, sites, palette
        var title: String {
            switch self {
            case .list: "A · Following List"
            case .sites: "B · Sites Tab"
            case .palette: "C · Quick Follow (⌘N)"
            }
        }
    }

    @Published var subsStyle = SubsStyle(rawValue: UserDefaults.standard.string(forKey: "subsStyle") ?? "") ?? .list {
        didSet {
            UserDefaults.standard.set(subsStyle.rawValue, forKey: "subsStyle")
            if subsStyle != oldValue { Telemetry.shared.setting("subs_style", subsStyle.rawValue) }
            paletteOpen = false
            if subsStyle == .palette { browseTab = .suggested }
            if sitePage != nil { closeDetail() }
            reader.forgetSites()
        }
    }
    /// Which of Browse's lists shows. Your sites only exists in A and B.
    @Published var browseTab = BrowseTab.suggested
    /// Browse's list as it shows now: C has no Your sites.
    var browseShows: BrowseTab { subsStyle == .palette ? .suggested : browseTab }
    /// The open place lists posts from the Reader (its feeds, a site's feed, or Saved).
    var showsPosts: Bool { section == .reader || section == .saved }
    /// The Reader feed to go back to from Saved, which borrows the Reader's list.
    private var readerFeed: ReaderStore.Feed = .blogs
    /// And where Back went from it, when it was a single site's feed.
    private var readerParent: ReaderStore.Feed = .blogs
    /// C: the ⌘N palette is open. It opens empty.
    @Published var paletteOpen = false {
        didSet { if paletteOpen && !oldValue { paletteQuery.text = "" } }
    }
    /// What's typed in each direction's field, kept while you look elsewhere.
    let listQuery = FollowQuery(), sitesQuery = FollowQuery(), paletteQuery = FollowQuery()
    /// B: a site's page is open in the reader pane.
    @Published private(set) var sitePage: SiteCandidate?

    let store: Store
    let reader: ReaderStore
    let subs: SubscriptionStore
    let browse: BrowseStore
    /// The panel's width without the reader: the rail and the list together.
    let listWidth: CGFloat = 380
    /// The rail: icons only, the same thin rail in the menu bar and in a window.
    var railWidth: CGFloat { 48 }
    /// The list beside the rail. In a window the list keeps the full 380.
    var listPaneWidth: CGFloat { mode == .attached ? listWidth - railWidth : listWidth }
    /// A window's rail and list, before the reader.
    private var windowUnitWidth: CGFloat { railWidth + listWidth }
    /// The reader's width in the menu bar panel; drag the divider to change it.
    @Published private(set) var detailWidth: CGFloat = {
        let w = UserDefaults.standard.double(forKey: "detailWidth")
        return w >= 420 ? w : 540
    }()
    private var widthStart: (width: CGFloat, mouseX: CGFloat)?
    private let minDetailWidth: CGFloat = 420

    /// None while rendering the website's demo scenes, which stay out of the menu bar.
    private let statusItem = Demo.isRendering ? nil : NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let panel: Panel
    private let panelBackground = PanelController.background(rounded: true)
    private var window: NSWindow?
    private var windowBackground: NSVisualEffectView?
    private var hosting: NSHostingView<AnyView>!
    private var clickMonitor: Any?
    private var keyMonitor: Any?
    private var resizeStart: (height: CGFloat, mouseY: CGFloat)?
    private var showGeneration = 0
    private var bag = Set<AnyCancellable>()

    var visibleNotes: [Note] {
        store.notes.filter { !unreadOnly || $0.isUnread || keptVisible.contains($0.id) }
    }
    var selectedNote: Note? { store.notes.first { $0.id == selectedID } }
    /// Kept so the open post stays put when the list switches feeds underneath it.
    private var currentPost: ReaderPost?
    var selectedPost: ReaderPost? {
        guard let id = selectedPostID else { return nil }
        return reader.posts.first { $0.id == id } ?? currentPost
    }
    /// Where the open item's comments live. X-posts point at the original; RSS-only blogs have none.
    var commentTarget: (site: Int, post: Int)? {
        switch section {
        case .notifications:
            guard let ids = selectedNote?.meta?.ids, let site = ids.site, let post = ids.post else { return nil }
            return (site, post)
        case .reader, .saved:
            guard let p = selectedPost else { return nil }
            if let origin = p.xpostOrigin { return origin }
            return p.isExternal ? nil : (p.site_ID, p.postID)
        case .browse:
            // A site's page has no comments; a post opened from its Latest does.
            guard showsPostDetail, let p = selectedPost else { return nil }
            if let origin = p.xpostOrigin { return origin }
            return p.isExternal ? nil : (p.site_ID, p.postID)
        case .later: return nil // Later opens items in their own place
        }
    }
    /// The reader shows a post: in the Reader and Saved, or in Browse after opening one from a site's Latest.
    var showsPostDetail: Bool { showsPosts || (section == .browse && selectedPostID != nil) }
    /// Browse: the site page a post was opened from, for Back.
    @Published private(set) var siteReturn: SiteCandidate?
    func backToSite() {
        guard let site = siteReturn else { return }
        siteReturn = nil
        showSitePage(site)
    }
    private var hasSelection: Bool { selectedID != nil || selectedPostID != nil || sitePage != nil }

    private var panelHeight: CGFloat {
        get { let h = UserDefaults.standard.double(forKey: "panelHeight"); return h > 0 ? h : 620 }
        set { UserDefaults.standard.set(newValue, forKey: "panelHeight") }
    }
    private var savedWindowFrame: NSRect? {
        get { UserDefaults.standard.string(forKey: "windowFrame").map(NSRectFromString) }
        set { UserDefaults.standard.set(newValue.map(NSStringFromRect), forKey: "windowFrame") }
    }

    init(store: Store) {
        self.store = store
        reader = ReaderStore(store: store)
        subs = SubscriptionStore(store: store)
        browse = BrowseStore(store: store)
        panel = Panel(contentRect: NSRect(x: 0, y: 0, width: 380, height: 620),
                      styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        super.init()

        hosting = NSHostingView(rootView: AnyView(RootView().environmentObject(store).environmentObject(reader)
            .environmentObject(subs).environmentObject(browse).environmentObject(self)))
        subs.onChange = { [weak reader] in reader?.followsChanged() }
        reader.onSitesRefresh = { [weak subs] in Task { await subs?.load() } }
        reader.sitePosts = { [weak subs] id, isFeed in await subs?.sitePosts(id, isFeed: isFeed) }
        hosting.sizingOptions = []

        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .popUpMenu
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        panel.contentView = panelBackground
        embed(hosting, in: panelBackground)

        if let button = statusItem?.button {
            button.image = DispatchMark.menuBar
            button.imagePosition = .imageLeading
            button.target = self
            button.action = #selector(toggle)
            button.sendAction(on: [.leftMouseDown, .rightMouseDown])
        }

        store.$notes.sink { [weak self] notes in
            self?.updateBadge(notes)
        }.store(in: &bag)

        // Connecting swaps the setup form for the list; resize to fit. Sign-in finishes in the
        // browser (which hides the panel), so bring the panel back once it lands.
        // Signed out before this was listening (a session that expired at launch): the last lists go too.
        if store.token == nil { browse.reset() }
        // The comments column comes and goes: the panel or window grows or shrinks by its width, as for the reader.
        Publishers.MergeMany(
            $commentsOpen.map { _ in () }.eraseToAnyPublisher(), $commentsPlace.map { _ in () }.eraseToAnyPublisher(),
            $selectedID.map { _ in () }.eraseToAnyPublisher(), $selectedPostID.map { _ in () }.eraseToAnyPublisher(),
            $section.map { _ in () }.eraseToAnyPublisher(), $showDetail.map { _ in () }.eraseToAnyPublisher(),
            $mode.map { _ in () }.eraseToAnyPublisher())
            .receive(on: RunLoop.main)
            .sink { [weak self] in self?.fitCommentsColumn() }
            .store(in: &bag)

        store.$token.dropFirst().receive(on: RunLoop.main).sink { [weak self] token in
            guard let self else { return }
            if token == nil { self.forgetSubscriptions() }
            guard self.mode == .attached else { return }
            if self.panel.isVisible {
                self.animate(self.panel, to: self.attachedFrame(), duration: 0.3)
            } else if token != nil {
                self.showPanel()
            }
        }.store(in: &bag)

        // An error line or the session-expired copy changes the signed-out panel's height.
        store.$error.combineLatest(store.$sessionExpired).dropFirst().receive(on: RunLoop.main).sink { [weak self] _ in
            guard let self, self.mode == .attached, !self.store.isConnected, self.panel.isVisible else { return }
            self.animate(self.panel, to: self.attachedFrame(), duration: 0.2)
        }.store(in: &bag)

        // Saved borrows the Reader's list; the Reader never opens on it.
        if section == .saved { reader.show(.saved) } else if section == .reader { Task { await reader.refresh() } }

        NotificationCenter.default.publisher(for: .openSite).sink { [weak self] note in
            (note.object as? URL).map { self?.openSite($0) }
        }.store(in: &bag)

        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            // Not `self?.handleKey(event) ?? event`: a handled key returns nil, and `??`
            // would turn that back into the event, which then beeps as unhandled.
            // Answers handled or not rather than the event: NSEvent isn't Sendable, so it can't
            // be handed back out of the main actor. `handleKey` only ever returns `e` or nil.
            let handled = MainActor.assumeIsolated {
                guard let self else { return false }
                return self.handleKey(event) == nil
            }
            return handled ? nil : event
        }
    }

    // MARK: Dock

    /// A window should act like any other app's: in the Dock, in ⌘-Tab, with a menu bar.
    /// In the menu bar Dispatch is an accessory app, unless the Dock icon is turned on.
    func updateDockIcon() {
        guard !Demo.isOn else { return }
        let policy: NSApplication.ActivationPolicy = showInDock || mode == .detached ? .regular : .accessory
        guard NSApp.activationPolicy() != policy else { return }
        NSApp.setActivationPolicy(policy)
        if policy == .regular, mode == .detached { NSApp.activate(ignoringOtherApps: true) }
    }

    /// The Dock icon was clicked, or Dispatch was picked in ⌘-Tab, with nothing of it on screen.
    func reopen() {
        switch mode {
        case .detached:
            NSApp.activate(ignoringOtherApps: true)
            if window?.isMiniaturized == true { window?.deminiaturize(nil) }
            window?.makeKeyAndOrderFront(nil)
            Telemetry.shared.count(.panelShown, "window")
        case .attached:
            if !panel.isVisible || panel.alphaValue == 0 {
                showPanel()
                Telemetry.shared.count(.panelShown, "menubar")
            }
        }
    }

    /// From a banner or a reminder: bring Dispatch up with this notification open.
    /// `from` is where it was opened, for the usage counts: a banner, or the Later list.
    func open(_ note: Note, from: String = "banner") {
        mode == .detached ? reopen() : (panel.isVisible && panel.alphaValue > 0 ? () : showPanel())
        switchSection(.notifications)
        select(note, from: from)
    }

    /// A reminder's item: its notification if it's still in the list, its post, or its page in the browser.
    /// From its banner, opening it is acting on it, so the reminder goes; from Later it stays until Done.
    func open(_ r: Reminder, clear: Bool = true) {
        if clear { Reminders.shared.cancel(r.id) }
        let from = clear ? "banner" : "later"
        if let id = r.noteID, let note = store.notes.first(where: { $0.id == id }) { return open(note, from: from) }
        if let post = r.post {
            mode == .detached ? reopen() : (panel.isVisible && panel.alphaValue > 0 ? () : showPanel())
            if !showsPosts { switchSection(.reader) }
            select(post, from: from)
            return
        }
        if let s = r.url, let url = URL(string: s) { openLink(url) }
    }

    /// At launch: open as a window if that's the setting.
    func applyLaunchMode() {
        if opensAsWindow && store.isConnected { detach(byPerson: false) } else { updateDockIcon() }
    }

    // MARK: Status item

    /// What the number beside the menu bar icon counts.
    enum MenuBarCount: String, CaseIterable {
        case all, conversations, none
        var title: String {
            switch self {
            case .all: "All Unread"
            case .conversations: "Mentions and Replies"
            case .none: "Nothing"
            }
        }
    }

    @Published var menuBarCount = MenuBarCount(rawValue: UserDefaults.standard.string(forKey: "menuBarCount") ?? "") ?? .all {
        didSet {
            UserDefaults.standard.set(menuBarCount.rawValue, forKey: "menuBarCount"); updateBadge(store.notes)
            if menuBarCount != oldValue { Telemetry.shared.setting("menu_bar_count", menuBarCount.rawValue) }
        }
    }

    private func updateBadge(_ notes: [Note]) {
        let unread = notes.filter(\.isUnread)
        switch menuBarCount {
        case .all: setBadge(unread.count)
        case .conversations: setBadge(unread.filter { $0.kind == .mention || $0.kind == .comment }.count)
        case .none: setBadge(0)
        }
    }

    private func setBadge(_ count: Int) {
        guard let button = statusItem?.button else { return }
        button.attributedTitle = NSAttributedString(
            string: count > 0 ? "\(count)" : "",
            attributes: [.font: NSFont.monospacedDigitSystemFont(ofSize: 13, weight: .medium)])
    }

    @objc private func toggle() {
        switch mode {
        case .detached:
            guard let window else { return }
            if window.isVisible && window.isKeyWindow {
                window.orderOut(nil)
            } else {
                NSApp.activate(ignoringOtherApps: true)
                window.makeKeyAndOrderFront(nil)
                Telemetry.shared.count(.panelShown, "window")
            }
        case .attached:
            if panel.isVisible && panel.alphaValue > 0 { hidePanel() } else {
                showPanel()
                Telemetry.shared.count(.panelShown, "menubar")
            }
        }
    }

    // MARK: Attached panel

    /// The list sits centered under the menu bar icon; the reader grows out to its right.
    /// Near the screen's right edge the whole panel slides left to make room.
    private func attachedFrame(width: CGFloat? = nil) -> NSRect {
        guard let button = statusItem?.button, let bw = button.window,
              let screen = bw.screen ?? NSScreen.main else { return panel.frame }
        let icon = bw.convertToScreen(button.convert(button.bounds, to: nil))
        let vis = screen.visibleFrame
        let connected = store.isConnected
        let w = width ?? (listWidth + (showDetail && connected ? shownDetailWidth + 1 + columnExtra : 0))
        let h = connected ? min(max(panelHeight, 320), vis.height - 16) : setupHeight

        let listX = min(icon.midX - listWidth / 2, vis.maxX - 8 - listWidth)
        let x = max(min(listX, vis.maxX - 8 - w), vis.minX + 8)
        return NSRect(x: x, y: vis.maxY - 6 - h, width: w, height: h)
    }

    /// The signed-out panel is as tall as its content: no dead space under the Connect button.
    var setupHeight: CGFloat {
        let host = NSHostingView(rootView: SetupView().environmentObject(store).frame(width: listWidth))
        host.appearance = panel.effectiveAppearance
        return ceil(host.fittingSize.height)
    }

    func showPanel() {
        showGeneration += 1
        keptVisible = []
        let target = attachedFrame()
        panel.setFrame(target.offsetBy(dx: 0, dy: 8), display: false)
        panel.alphaValue = 0
        panel.orderFrontRegardless()
        panel.makeKey()
        animate(panel, to: target, alpha: 1, duration: 0.22)
        statusItem?.button?.highlight(true)

        clickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            MainActor.assumeIsolated { self?.hidePanel() }
        }
        Task {
            await store.refresh()
            if showsPosts { await reader.refresh() }
        }
    }

    func hidePanel() {
        Hovercard.shared.hide()
        guard panel.isVisible else { return }
        removeClickMonitor()
        statusItem?.button?.highlight(false)
        let generation = showGeneration
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.14
            panel.animator().alphaValue = 0
        }, completionHandler: { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.showGeneration == generation else { return }
                self.panel.orderOut(nil)
                self.showDetail = false
                self.clearSelection()
                self.keptVisible = []
            }
        })
    }

    private func removeClickMonitor() {
        if let clickMonitor { NSEvent.removeMonitor(clickMonitor) }
        clickMonitor = nil
    }

    // MARK: Selection

    func switchSection(_ new: Section) {
        guard new != section else { return }
        Telemetry.shared.count(.sectionViewed, new.rawValue)
        if !Demo.isOn { UserDefaults.standard.set(new.rawValue, forKey: "section") }
        if mode == .attached && showDetail { closeDetail() } else { clearSelection() }
        paletteOpen = false
        // Saved and the Reader share the Reader's list: Saved shows `.saved`, and the Reader comes back
        // to the feed it was on (a single site's feed included).
        if section == .reader { readerFeed = reader.feed; readerParent = reader.previousFeed }
        var shown = false // `show` refreshes by itself
        withAnimation(.spring(response: 0.3, dampingFraction: 0.86)) {
            section = new
            switch new {
            case .saved:
                reader.show(.saved); shown = true
            case .reader where reader.feed == .saved || reader.feed == .sites:
                let feed = readerFeed == .saved || readerFeed == .sites ? .blogs : readerFeed
                reader.show(feed, from: reader.isSiteFeed(feed) ? readerParent : nil); shown = true
            default: break
            }
        }
        if new == .reader && !shown { Task { await reader.refresh() } }
    }

    /// ⌘1–⌘5 and the rail: the place at that spot.
    func switchSection(number n: Int) {
        guard Section.allCases.indices.contains(n - 1) else { return }
        switchSection(Section.allCases[n - 1])
    }

    /// Demo rendering: back to a fresh launch, with nothing open.
    func resetForDemo() {
        mode = .attached
        showDetail = false
        selectedID = nil
        selectedPostID = nil
        currentPost = nil
        keptVisible = []
        commentsOpen = false
        commentsExpanded = false
        commentsPlace = .below
        showingKeys = false
        laterHighlight = nil
        browseTab = .suggested
        paletteOpen = false
        unreadOnly = false
        section = .notifications
        readerFeed = .blogs
        reader.show(.blogs)
    }

    func select(_ note: Note, from: String? = nil) {
        if selectedID != note.id { Telemetry.shared.count(.postOpened, from ?? section.rawValue) }
        withAnimation(.spring(response: 0.3, dampingFraction: 0.86)) { selectedID = note.id }
        keptVisible.insert(note.id)
        store.markRead(note)
        if let i = visibleNotes.firstIndex(where: { $0.id == note.id }), i + 1 < visibleNotes.count {
            store.prefetch(visibleNotes[i + 1])
        }
        openDetail()
    }

    /// Signed out: nothing typed, open or found for the last account stays on screen.
    private func forgetSubscriptions() {
        // An open post or notification belonged to the last account (maybe a private P2): it goes too.
        clearSelection()
        if mode == .attached { showDetail = false }
        reader.signedOut()
        subs.reset()
        browse.reset()
        for q in [listQuery, sitesQuery, paletteQuery] { q.reset() }
        browseTab = .suggested
        paletteOpen = false
        sitePage = nil
    }

    /// B's list as it shows: filtered by a name typed in its field.
    var visibleSites: [SiteCandidate] {
        let q = sitesQuery.isAddress ? "" : sitesQuery.trimmed
        return subs.byNewest
            .filter { q.isEmpty || $0.name.localizedCaseInsensitiveContains(q) || $0.host.localizedCaseInsensitiveContains(q) }
            .map(\.candidate)
    }

    /// B: a site's page in the reader pane.
    func showSitePage(_ site: SiteCandidate) {
        if sitePage?.id != site.id { Telemetry.shared.count(.sitePreviewed) }
        selectedID = nil
        selectedPostID = nil
        currentPost = nil
        withAnimation(.spring(response: 0.3, dampingFraction: 0.86)) { sitePage = site }
        openDetail()
    }

    /// A site from Browse: its page in the reader pane. From C's palette over another place, Browse opens
    /// under it, so the page has a list beside it.
    func previewSite(_ site: SiteCandidate) {
        paletteOpen = false
        if section != .browse { switchSection(.browse) }
        showSitePage(site)
    }

    /// One followed site's posts in the Reader list ("Show Only"), from any of the three.
    func showOnly(_ feed: ReaderStore.Feed, name: String, icon: String?) {
        guard case .site(let id, let isFeed) = feed else { return }
        reader.remember(ReaderSite(id: id, name: name, icon: icon, isFeed: isFeed))
        if section != .reader { switchSection(.reader) }
        withAnimation(.spring(response: 0.3, dampingFraction: 0.86)) { reader.show(feed) }
    }

    /// Browse's Suggested or Your sites.
    func showBrowse(_ tab: BrowseTab) {
        if sitePage != nil { closeDetail() }
        withAnimation(.spring(response: 0.28, dampingFraction: 0.82)) { browseTab = tab }
    }

    /// `from` is where it was opened, for the usage counts; the place it's in when left out.
    func select(_ post: ReaderPost, from: String? = nil) {
        if selectedPostID != post.id { Telemetry.shared.count(.postOpened, from ?? section.rawValue) }
        siteReturn = section == .browse ? (sitePage ?? siteReturn) : nil
        sitePage = nil
        currentPost = post
        reader.setSeen(post, true)
        withAnimation(.spring(response: 0.3, dampingFraction: 0.86)) { selectedPostID = post.id }
        let posts = reader.posts
        if let i = posts.firstIndex(of: post), i + 1 < posts.count { reader.prefetch(posts[i + 1]) }
        openDetail()
    }

    private func openDetail() {
        if mode == .attached && !showDetail {
            showDetail = true
            animate(panel, to: attachedFrame(), duration: 0.34)
        }
    }

    private func clearSelection() {
        selectedID = nil
        selectedPostID = nil
        currentPost = nil
        sitePage = nil
    }

    func closeDetail() {
        guard mode == .attached, showDetail else {
            withAnimation(.easeOut(duration: 0.2)) { clearSelection() }
            return
        }
        animate(panel, to: attachedFrame(width: listWidth), duration: 0.26) { [weak self] in
            self?.showDetail = false
            self?.clearSelection()
        }
    }

    /// A site name clicked in the reader: show that site's feed in the list.
    /// From a Reader post the post stays open; from a notification we switch to the Reader.
    func openSite(_ url: URL) {
        guard let id = Int(url.lastPathComponent) else { return }
        let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        openSite(id, isFeed: query.first { $0.name == "feed" }?.value == "1",
                 name: query.first { $0.name == "name" }?.value)
    }

    func openSite(_ id: Int, isFeed: Bool = false, name: String?) {
        // Name (and icon, when it's the open post's site) so the header isn't blank while it loads.
        let icon = currentPost.flatMap { $0.site_ID == id ? reader.icon(for: $0) : nil } ?? reader.icon(forSite: id)
        if let name { reader.remember(ReaderSite(id: id, name: name, icon: icon, isFeed: isFeed)) }
        if section != .reader { switchSection(.reader) }
        withAnimation(.spring(response: 0.3, dampingFraction: 0.86)) { reader.show(.site(id, isFeed: isFeed)) }
    }

    func move(_ delta: Int) {
        func step<T>(_ list: [T], _ current: Int?) -> T? {
            guard !list.isEmpty else { return nil }
            return list[current.map { min(max($0 + delta, 0), list.count - 1) } ?? 0]
        }
        switch section {
        case .notifications:
            let list = visibleNotes
            if let note = step(list, list.firstIndex { $0.id == selectedID }) { select(note) }
        case .browse:
            guard subsStyle == .sites, browseShows == .yours else { return }
            let list = visibleSites
            if let site = step(list, list.firstIndex { $0.id == sitePage?.id }) { showSitePage(site) }
        case .reader, .saved:
            let list = reader.posts
            if let post = step(list, list.firstIndex { $0.id == selectedPostID }) { select(post) }
            if let i = list.firstIndex(where: { $0.id == selectedPostID }), i >= list.count - 3 {
                Task { await reader.loadMore() }
            }
        case .later:
            let list = Reminders.shared.all
            laterHighlight = step(list, list.firstIndex { $0.id == laterHighlight })?.id
        }
    }

    var position: (index: Int, count: Int)? {
        switch section {
        case .notifications:
            let list = visibleNotes
            return list.firstIndex { $0.id == selectedID }.map { ($0, list.count) }
        case .reader, .saved:
            let list = reader.posts
            return list.firstIndex { $0.id == selectedPostID }.map { ($0, list.count) }
        case .browse, .later: return nil
        }
    }

    func scrollToTop() { scrollToTopRequest += 1 }

    /// ←/→ walk every list in one row, in the rail's order: All, Unread, Blogs, Automattic, Suggested,
    /// Your sites (A and B), Saved, Later. Crossing the end of a place's lists moves into the next place.
    /// A single site's feed counts as the list it was opened from.
    private enum Stop: Equatable { case notes(unread: Bool), feed(ReaderStore.Feed), browse(BrowseTab), saved, later }
    private var stops: [Stop] {
        [.notes(unread: false), .notes(unread: true), .feed(.blogs)] + (reader.hasP2s ? [.feed(.p2s)] : []) + [.browse(.suggested)]
            + (subsStyle == .palette ? [] : [.browse(.yours)]) + [.saved, .later]
    }

    private func step(_ delta: Int) {
        let here: Stop = switch section {
        case .notifications: .notes(unread: unreadOnly)
        case .reader: .feed(reader.isSiteFeed ? reader.previousFeed : reader.feed)
        case .browse: .browse(browseShows)
        case .saved: .saved
        case .later: .later
        }
        let stops = self.stops
        guard let i = stops.firstIndex(of: here) else { return }
        let next = stops[min(max(i + delta, 0), stops.count - 1)]
        guard next != here || (section == .reader && reader.isSiteFeed) else { return }
        switch next {
        case .notes(let unread):
            switchSection(.notifications)
            if unread != unreadOnly { withAnimation(.spring(response: 0.28, dampingFraction: 0.82)) { unreadOnly = unread } }
        case .feed(let feed):
            switchSection(.reader)
            if reader.feed != feed { reader.show(feed) }
        case .browse(let tab):
            switchSection(.browse)
            if browseTab != tab { showBrowse(tab) }
        case .saved:
            switchSection(.saved)
        case .later:
            switchSection(.later)
        }
    }

    func openSelectedInBrowser() {
        let link = section == .notifications ? selectedNote?.url
            : sitePage.map { $0.siteURL.isEmpty ? $0.followURL : $0.siteURL } ?? (selectedPost?.originalURL ?? selectedPost?.URL)
        guard let link, let url = URL(string: link) else { return }
        openLink(url)
        if mode == .attached { hidePanel() }
    }

    func refreshCurrent() async {
        switch section {
        case .notifications: await store.refresh()
        case .browse where browseShows == .yours: await subs.load()
        case .browse: await browse.load(subs, force: true)
        case .reader, .saved: await reader.refresh()
        case .later: break // reminders are local
        }
    }

    // MARK: Settings and the comments column

    /// The gear's Settings… and ⌘,. From the menu bar the panel steps aside, so it doesn't sit over the window.
    func openSettings() {
        if mode == .attached { hidePanel() }
        SettingsWindow.shared.show(self)
    }

    /// Settings → Show Again: the introduction comes back, in the panel or the window.
    func showIntroduction() {
        UserDefaults.standard.set(false, forKey: "introSeen")
        if mode == .detached { reopen() } else if !panel.isVisible || panel.alphaValue == 0 { showPanel() }
    }

    /// The comments column's width and its divider, while it shows.
    private var columnExtra: CGFloat { commentsColumnShown ? commentsWidth + 1 : 0 }

    /// The reader's width in the menu bar: what it was dragged to, narrower only when the screen can't
    /// fit the list, the reader and the comments column side by side.
    var shownDetailWidth: CGFloat {
        guard columnExtra > 0, let vis = (panel.screen ?? NSScreen.main)?.visibleFrame else { return detailWidth }
        return max(min(detailWidth, vis.width - 16 - listWidth - 1 - columnExtra), minDetailWidth)
    }

    /// The column just came or went: the panel, or the window, grows or shrinks by its width.
    private func fitCommentsColumn() {
        let now = (mode: mode, shown: commentsColumnShown)
        defer { columnWas = now }
        if mode == .detached, let window {
            window.minSize.width = windowUnitWidth + 1 + minDetailWidth + (now.shown ? commentsWidth + 1 : 0)
        }
        guard let was = columnWas, was.mode == now.mode, was.shown != now.shown else { return }
        switch mode {
        case .attached:
            guard panel.isVisible, panel.alphaValue > 0, showDetail else { return }
            animate(panel, to: attachedFrame(), duration: 0.3)
        case .detached:
            guard let window, window.isVisible else { return }
            var f = window.frame
            if now.shown {
                f.size.width += commentsWidth + 1
                if let vis = window.screen?.visibleFrame {
                    f.size.width = min(f.width, vis.width)
                    if f.maxX > vis.maxX { f.origin.x = max(vis.maxX - f.width, vis.minX) }
                }
                columnGrowth = f.width - window.frame.width
            } else {
                f.size.width = max(f.width - columnGrowth, window.minSize.width)
                columnGrowth = 0
            }
            animate(window, to: f, duration: 0.3)
        }
    }

    // MARK: Height handle

    func beginResize() { resizeStart = (panel.frame.height, NSEvent.mouseLocation.y) }

    func updateResize() {
        guard let start = resizeStart, let vis = panel.screen?.visibleFrame else { return }
        let h = min(max(start.height + (start.mouseY - NSEvent.mouseLocation.y), 320), vis.height - 16)
        var f = panel.frame
        f.origin.y = f.maxY - h
        f.size.height = h
        panel.setFrame(f, display: true)
        panelHeight = h
    }

    func endResize() { resizeStart = nil }

    func beginWidthResize() { widthStart = (detailWidth, NSEvent.mouseLocation.x) }

    /// The reader sits right of the list, so dragging right makes it wider.
    func updateWidthResize() {
        guard let start = widthStart, let vis = panel.screen?.visibleFrame else { return }
        detailWidth = min(max(start.width + (NSEvent.mouseLocation.x - start.mouseX), minDetailWidth), vis.width - listWidth - 24 - columnExtra)
        panel.setFrame(attachedFrame(), display: true)
    }

    func endWidthResize() {
        widthStart = nil
        UserDefaults.standard.set(detailWidth, forKey: "detailWidth")
    }

    // MARK: Tear-off window

    /// Header drag. Attached: we move the panel ourselves and detach on drop.
    /// Detached: hand it to the system so snapping/tiling work.
    func dragWindow(with event: NSEvent) {
        if mode == .detached {
            window?.performDrag(with: event)
            return
        }
        let start = NSEvent.mouseLocation
        let origin = panel.frame.origin
        var moved = false
        while let e = panel.nextEvent(matching: [.leftMouseDragged, .leftMouseUp]) {
            let p = NSEvent.mouseLocation
            let dx = p.x - start.x, dy = p.y - start.y
            if !moved && hypot(dx, dy) > 4 { moved = true }
            if moved { panel.setFrameOrigin(NSPoint(x: origin.x + dx, y: origin.y + dy)) }
            if e.type == .leftMouseUp { break }
        }
        if moved { detach(dropped: panel.frame) }
    }

    /// `dropped` is where the panel was let go; otherwise reuse the last window frame.
    /// `byPerson` is false when it opens as a window at launch, which the usage counts leave out.
    func detach(dropped: NSRect? = nil, byPerson: Bool = true) {
        if byPerson && mode != .detached { Telemetry.shared.count(.windowDetached) }
        let window = self.window ?? makeWindow()
        // From the panel when it's open; otherwise (at launch) straight to the window's spot.
        var target = dropped ?? savedWindowFrame ?? centeredWindowFrame()
        let start = dropped ?? (panel.isVisible ? panel.frame : target)
        let wanted = windowUnitWidth + 1 + detailWidth + (commentsPlace == .right && commentsOpen && commentTarget != nil ? commentsWidth + 1 : 0)
        if target.width < wanted {
            target.origin.x -= wanted - target.width
            target.size.width = wanted
        }
        if let vis = (panel.screen ?? NSScreen.main)?.visibleFrame, target.minX < vis.minX + 8 {
            target.origin.x = vis.minX + 8
        }

        removeClickMonitor()
        statusItem?.button?.highlight(false)
        mode = .detached
        showDetail = true
        move(hosting, to: windowBackground!)
        updateDockIcon()

        window.setFrame(start, display: true)
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        panel.orderOut(nil)
        if target != start { animate(window, to: target, duration: 0.32) }
    }

    /// Back to the menu bar. `show` re-opens the panel right away.
    func attach(show: Bool = true) {
        guard let window else { return }
        if mode == .detached { Telemetry.shared.count(.windowAttached) }
        savedWindowFrame = window.frame
        window.orderOut(nil)
        mode = .attached
        updateDockIcon()
        move(hosting, to: panelBackground)
        showDetail = show && hasSelection
        if !show { clearSelection() }
        if show { showPanel() }
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        attach(show: false)
        return false
    }

    /// A first window, before there's a saved spot: list and reader at full size, centered.
    private func centeredWindowFrame() -> NSRect {
        let vis = (NSScreen.main ?? panel.screen)?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1280, height: 800)
        let size = NSSize(width: windowUnitWidth + 1 + detailWidth, height: min(panelHeight, vis.height - 80))
        return NSRect(x: vis.midX - size.width / 2, y: vis.midY - size.height / 2, width: size.width, height: size.height)
    }

    private func makeWindow() -> NSWindow {
        let w = NSWindow(contentRect: .zero,
                         styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                         backing: .buffered, defer: false)
        w.title = "Dispatch" // for the Window menu and Mission Control; the title bar stays hidden
        w.titlebarAppearsTransparent = true
        w.titleVisibility = .hidden
        // The traffic lights sit over the top of the rail, which leaves room for them. Close puts
        // Dispatch back in the menu bar (`windowShouldClose`).
        w.isReleasedWhenClosed = false
        // Tall enough for the rail's five places and the gear, with words under them.
        w.minSize = NSSize(width: windowUnitWidth + 1 + minDetailWidth, height: 440)
        w.delegate = self
        let bg = Self.background(rounded: false)
        w.contentView = bg
        windowBackground = bg
        window = w
        return w
    }

    // MARK: Keyboard

    // The keyboard. Lists: ←/→ walk every list in one row (⇧←/⇧→, ⌘1–5 and ⇥ jump between places), ↑/↓ (j/k) within.
    // The open item: Space pages it, c/f/r work its comments, l/s/m/o act on it. esc steps back out.
    // `KeyboardHelp` lists them all; keep it in step.
    private func handleKey(_ e: NSEvent) -> NSEvent? {
        guard store.isConnected, e.window === panel || e.window === window else { return e }
        Hovercard.shared.hide()
        // ⌘N: the quick-follow palette (C), from any tab, even while a field has focus.
        if subsStyle == .palette, e.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command,
           e.charactersIgnoringModifiers == "n" {
            showingKeys = false
            paletteOpen = true
            return nil
        }
        if paletteOpen { return e } // the palette's field handles its own keys
        if e.window?.firstResponder is NSTextView { return e } // typing a comment
        let inArticle = Self.isInWebView(e.window?.firstResponder)
        if showingKeys, e.keyCode == 53 || e.charactersIgnoringModifiers == "?" { showingKeys = false; return nil }
        if e.modifierFlags.contains(.command) {
            if e.charactersIgnoringModifiers == "w", mode == .detached { attach(show: false); return nil }
            // ⌘↑: back to the top of the list, unless the article has focus (it scrolls itself).
            if e.keyCode == 126, !inArticle {
                scrollToTop()
                return nil
            }
            if let n = Int(e.charactersIgnoringModifiers ?? ""), (1...Section.allCases.count).contains(n) {
                switchSection(number: n)
                return nil
            }
            switch e.charactersIgnoringModifiers {
            case "r": Task { await refreshCurrent() }; return nil
            case "=", "+": zoom(1); return nil
            case "-": zoom(-1); return nil
            case "0": zoom(0); return nil
            case ",": openSettings(); return nil
            default: return e
            }
        }
        switch e.keyCode {
        case 53: // esc: keys sheet, then a single site's feed, then the reader, then the panel
            // A window always shows its reader pane, so there it's whether something is open in it.
            let reading = mode == .attached ? showDetail : hasSelection
            if section == .browse, siteReturn != nil, selectedPostID != nil { backToSite(); return nil }
            if section == .reader, reader.isSiteFeed, !reading { reader.show(reader.previousFeed); return nil }
            if mode == .attached { showDetail ? closeDetail() : hidePanel() } else { closeDetail() }
            return nil
        case 48: // ⇥ / ⇧⇥: the next place, wrapping around
            let all = Section.allCases
            let i = all.firstIndex(of: section) ?? 0
            switchSection(all[(i + (e.modifierFlags.contains(.shift) ? all.count - 1 : 1)) % all.count])
            return nil
        case 125: move(1); return nil   // ↓
        case 126: move(-1); return nil  // ↑
        case 123, 124: // ←/→ the next list; ⇧←/⇧→ the next section, without wrapping
            let delta = e.keyCode == 123 ? -1 : 1
            if e.modifierFlags.contains(.shift) {
                let all = Section.allCases
                let i = all.firstIndex(of: section) ?? 0
                switchSection(all[min(max(i + delta, 0), all.count - 1)])
            } else {
                step(delta)
            }
            return nil
        case 49: // Space / ⇧Space: page the article (it pages itself when it has focus)
            guard !inArticle, let article, showDetail else { return e }
            let page = e.modifierFlags.contains(.shift) ? "-0.85" : "0.85"
            article.evaluateJavaScript("window.scrollBy({ top: innerHeight * \(page), behavior: 'smooth' })")
            return nil
        case 36, 76: // Return: open what's highlighted in Later
            guard section == .later, let r = laterHighlight.flatMap(Reminders.shared.reminder) else { return e }
            open(r, clear: false)
            return nil
        case 51: // ⌫: done with what's highlighted in Later
            guard section == .later, let id = laterHighlight else { return e }
            let list = Reminders.shared.all
            let next = list.firstIndex { $0.id == id }.flatMap { i in list.indices.contains(i + 1) ? list[i + 1].id : (i > 0 ? list[i - 1].id : nil) }
            Reminders.shared.cancel(id)
            laterHighlight = next
            return nil
        default: break
        }
        switch e.charactersIgnoringModifiers {
        case "j": move(1); return nil
        case "k": move(-1); return nil
        case "?": showingKeys.toggle(); return nil
        case "o":
            if section == .later, let r = laterHighlight.flatMap(Reminders.shared.reminder) { open(r, clear: false) }
            else { openSelectedInBrowser() }
            return nil
        case "s":
            guard showsPostDetail, let post = selectedPost else { return e }
            reader.toggleSave(post)
            return nil
        case "l":
            guard showsPostDetail, let post = selectedPost, reader.canLike(post) else { return e }
            Task { await reader.toggleLike(post) }
            return nil
        case "u": // back to unread, or read again
            if showsPostDetail, let post = selectedPost { reader.setSeen(post, !reader.isSeen(post)); return nil }
            guard section == .notifications, let note = selectedNote else { return e }
            note.isUnread ? store.markRead(note) : store.markUnread(note)
            return nil
        case "c":
            guard showDetail, commentTarget != nil else { return e }
            withAnimation(.spring(response: 0.48, dampingFraction: 0.8)) { commentsOpen.toggle() }
            return nil
        case "f":
            guard showDetail, commentTarget != nil else { return e }
            withAnimation(.spring(response: 0.48, dampingFraction: 0.8)) {
                // On the right there's no full height: f just opens the column.
                if commentsPlace == .right { commentsOpen = true }
                else if !commentsOpen { commentsOpen = true; commentsExpanded = true } else { commentsExpanded.toggle() }
            }
            return nil
        case "r":
            guard showDetail, commentTarget != nil else { return e }
            replyRequest += 1
            return nil
        case "m":
            guard showDetail else { return e }
            remindMenu()
            return nil
        default: return e
        }
    }

    /// `m`: Remind Me's times, as a menu over the reader.
    private func remindMenu() {
        let target: ((Date) -> Void)?
        let id: String?
        if showsPostDetail, let post = selectedPost {
            target = { Reminders.shared.remind(post, at: $0) }; id = Reminder.id(post: post)
        } else if section == .notifications, let note = selectedNote {
            target = { Reminders.shared.remind(note, at: $0) }; id = Reminder.id(note: note)
        } else { return }
        guard let target, let id, let view = (mode == .attached ? panel : window)?.contentView else { return }
        let menu = NSMenu()
        if let set = Reminders.shared.reminder(id) {
            menu.addItem(withTitle: "Reminding you \(Reminders.describe(set.due))", action: nil, keyEquivalent: "")
            menu.addItem(.separator())
        }
        for (i, choice) in Reminders.choices().enumerated() {
            menu.addItem(ClosureMenuItem("\(choice.title) — \(Reminders.describe(choice.due))", key: "\(i + 1)") { Reminders.picked(choice, target) })
        }
        if Reminders.shared.reminder(id) != nil {
            menu.addItem(.separator())
            menu.addItem(ClosureMenuItem("Cancel Reminder") { Reminders.shared.cancel(id) })
        }
        // Under the toolbar's alarm button: the reader is right of the rail and the list.
        let x: CGFloat = (mode == .attached ? listWidth + 1 : windowUnitWidth + 1) + 100
        menu.popUp(positioning: nil, at: NSPoint(x: x, y: view.bounds.height - 48), in: view)
    }

    // MARK: Helpers

    /// Draws the panel (or window) as it is now into a PNG, without needing the screen.
    /// A second copy of the views, as the website's demo renders: text drawn over the panel's blur
    /// (vibrancy) doesn't come out offscreen, so this one sits on the window colour instead.
    /// `height` draws it taller than it is, to see what's below the fold.
    /// `asWindow` draws it laid out as the window, at the window's first size, without opening one; `appearance`
    /// draws it light or dark whatever the Mac is set to.
    func snapshot(to url: URL, height: CGFloat? = nil, asWindow: Bool = false, appearance: NSAppearance? = nil) async {
        guard let live = hosting else { return }
        let wasMode = mode
        if asWindow { mode = .detached }
        defer { if asWindow { mode = wasMode } }
        // The panel's own frame lags its animation (and doesn't animate at all while the screen is locked).
        var size = asWindow ? NSSize(width: windowUnitWidth + 1 + detailWidth, height: min(panelHeight, 760))
            : mode == .detached ? live.bounds.size
            : NSSize(width: listWidth + (showDetail ? detailWidth + 1 : 0), height: live.bounds.height)
        if let height { size.height = height }
        let host = NSHostingView(rootView: AnyView(RootView()
            .background(Color(nsColor: .windowBackgroundColor))
            .environmentObject(store).environmentObject(reader).environmentObject(subs).environmentObject(browse)
            .environmentObject(self)))
        host.sizingOptions = []
        host.appearance = appearance ?? live.effectiveAppearance
        host.frame = NSRect(origin: .zero, size: size)
        let w = NSWindow(contentRect: NSRect(x: -30_000, y: -30_000, width: size.width, height: size.height),
                         styleMask: [.borderless], backing: .buffered, defer: false)
        w.isReleasedWhenClosed = false
        w.alphaValue = 0
        w.contentView = host
        w.orderFrontRegardless()
        try? await Task.sleep(for: .milliseconds(1500)) // its own copies of pictures load
        host.layoutSubtreeIfNeeded()
        if let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
            rep.size = size
            host.cacheDisplay(in: host.bounds, to: rep)
            try? rep.representation(using: .png, properties: [:])?.write(to: url)
        }
        w.orderOut(nil)
        w.close()
    }

    private static func isInWebView(_ responder: NSResponder?) -> Bool {
        var view = responder as? NSView
        while let v = view {
            if v is WKWebView { return true }
            view = v.superview
        }
        return false
    }

    private func animate(_ window: NSWindow, to frame: NSRect, alpha: CGFloat? = nil,
                         duration: TimeInterval, completion: (() -> Void)? = nil) {
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = duration
            ctx.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 0.9, 0.25, 1)
            window.animator().setFrame(frame, display: true)
            if let alpha { window.animator().alphaValue = alpha }
        }, completionHandler: {
            MainActor.assumeIsolated { completion?() }
        })
    }

    private func move(_ view: NSView, to container: NSView) {
        view.removeFromSuperview()
        embed(view, in: container)
    }

    private func embed(_ view: NSView, in container: NSView) {
        view.frame = container.bounds
        view.autoresizingMask = [.width, .height]
        container.addSubview(view)
    }

    private static func background(rounded: Bool) -> NSVisualEffectView {
        let v = NSVisualEffectView()
        v.material = .popover
        v.blendingMode = .behindWindow
        v.state = .active
        if rounded {
            // Stretchable rounded mask: clips the blur and gives the shadow its shape.
            let r: CGFloat = 16
            let mask = NSImage(size: NSSize(width: r * 2 + 1, height: r * 2 + 1), flipped: false) { rect in
                NSColor.black.setFill()
                NSBezierPath(roundedRect: rect, xRadius: r, yRadius: r).fill()
                return true
            }
            mask.capInsets = NSEdgeInsets(top: r, left: r, bottom: r, right: r)
            mask.resizingMode = .stretch
            v.maskImage = mask
        }
        return v
    }
}

/// An NSMenuItem that runs a closure, for menus built on the fly.
final class ClosureMenuItem: NSMenuItem {
    private let run: () -> Void

    init(_ title: String, key: String = "", run: @escaping () -> Void) {
        self.run = run
        super.init(title: title, action: #selector(fire), keyEquivalent: key)
        keyEquivalentModifierMask = []
        target = self
    }

    required init(coder: NSCoder) { fatalError("init(coder:) is not used") }

    @objc private func fire() { run() }
}

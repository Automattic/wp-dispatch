import SwiftUI

// MARK: - Rail

/// The five places down the left, with Settings (the gear) at the bottom. Icons alone, each with its
/// name and shortcut as a tooltip, in the menu bar and in a window (where it sits under the title bar
/// strip that holds the traffic lights). Notifications counts unread, Later counts reminders that are due.
struct NavRail: View {
    @EnvironmentObject var store: Store
    @EnvironmentObject var c: PanelController
    @ObservedObject private var reminders = Reminders.shared

    /// Words under the icons: off everywhere, the thin rail is the one rail.
    private let labels = false

    var body: some View {
        VStack(spacing: labels ? 6 : 4) {
            ForEach(Array(PanelController.Section.allCases.enumerated()), id: \.element) { i, place in
                TimelineView(.everyMinute) { context in
                    RailButton(symbol: place.symbol, title: place.title,
                               help: "\(place.help) (⌘\(i + 1))", labels: labels, on: c.section == place,
                               badge: badge(place, now: context.date)) { c.switchSection(place) }
                }
                .driftTag("rail.\(place.rawValue)")
            }
            .introGlow(c.introSpot == .tabs)
            Spacer(minLength: 0)
            SettingsMenu(labels: labels)
                .driftTag("rail.settings")
                .introGlow(c.introSpot == .chrome)
        }
        .padding(.top, 10)
        .padding(.bottom, 10)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.primary.opacity(0.035))
        .background(WindowDragArea { c.dragWindow(with: $0) })
        .overlay(alignment: .trailing) { Divider().opacity(0.6) }
    }

    private func badge(_ place: PanelController.Section, now: Date) -> Int {
        switch place {
        case .notifications: store.unreadCount
        case .later: reminders.all.filter { $0.due <= now }.count
        default: 0
        }
    }
}

extension PanelController.Section {
    var title: String {
        switch self {
        case .notifications: "Notifications"
        case .reader: "Reader"
        case .browse: "Browse"
        case .saved: "Saved"
        case .later: "Later"
        }
    }

    /// The rail's tooltip.
    var help: String {
        switch self {
        case .browse: "Browse sites to follow"
        case .saved: "Saved posts"
        case .later: "Reminders"
        default: title
        }
    }

    var symbol: String {
        switch self {
        case .notifications: "bell"
        case .reader: "newspaper"
        case .browse: "safari"
        case .saved: "bookmark"
        case .later: "alarm"
        }
    }
}

struct RailButton: View {
    let symbol: String
    let title: String
    let help: String
    let labels: Bool
    let on: Bool
    var badge = 0
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            VStack(spacing: 4) {
                Image(systemName: symbol)
                    .font(.system(size: labels ? 16 : 15, weight: .regular))
                    .frame(width: 22, height: 20)
                    .overlay(alignment: .topTrailing) {
                        if badge > 0 {
                            Text("\(badge)")
                                .font(.system(size: 10, weight: .bold).monospacedDigit())
                                .foregroundStyle(.white)
                                .padding(.horizontal, 4.5)
                                .frame(minWidth: 16, minHeight: 15)
                                .background(Capsule().fill(Color.accentColor))
                                .fixedSize()
                                .offset(x: badge > 9 ? 12 : 8, y: -7)
                                .driftTag("badge.\(title.lowercased())")
                        }
                    }
                if labels {
                    Text(title).font(.system(size: 11, weight: .medium)).lineLimit(1).fixedSize()
                }
            }
            .foregroundStyle(on ? Color.accentColor : Color.secondary)
            .frame(width: labels ? 76 : 34, height: labels ? 52 : 34)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(on ? Color.accentColor.opacity(0.14) : Color.primary.opacity(hovering ? 0.07 : 0)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(help)
        .accessibilityLabel(badge > 0 ? "\(title), \(badge)" : title)
        .accessibilityAddTraits(on ? .isSelected : [])
        .onHover { h in withAnimation(.easeOut(duration: 0.1)) { hovering = h } }
    }
}

/// The gear at the bottom of the rail: what used to be the ⋯ menu, every item kept.
struct SettingsMenu: View {
    @EnvironmentObject var store: Store
    @EnvironmentObject var c: PanelController
    let labels: Bool
    @State private var hovering = false

    var body: some View {
        Menu {
            if c.mode == .attached {
                Button("Pop Out into a Window") { c.detach() }
            } else {
                Button("Put Back in the Menu Bar") { c.attach() }
            }
            Button("Open on WordPress.com") {
                openLink(URL(string: c.section == .notifications
                    ? "https://wordpress.com/notifications" : "https://wordpress.com/reader")!)
            }
            Divider()
            Toggle("Open at Login", isOn: $c.opensAtLogin)
            Toggle("Show in Dock", isOn: $c.showInDock)
            Toggle("Open as a Window", isOn: $c.opensAsWindow)
            Picker("Menu Bar Count", selection: $c.menuBarCount) {
                ForEach(PanelController.MenuBarCount.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            Menu("Notify Me About") {
                ForEach(Alerts.Kind.allCases, id: \.self) { kind in
                    Toggle(kind.title, isOn: Binding(get: { Alerts.shared.isOn(kind) }, set: { Alerts.shared.set(kind, $0) }))
                }
            }
            Picker("Subscriptions", selection: $c.subsStyle) {
                ForEach(PanelController.SubsStyle.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            if c.subsStyle == .palette {
                Button("Follow a Site… (⌘N)") { c.paletteOpen = true }
            }
            Divider()
            Button("Show Introduction") { UserDefaults.standard.set(false, forKey: "introSeen") }
            Button("Send Feedback…") { Feedback.open(c) }
            Button("Keyboard Shortcuts") { c.showingKeys = true }
            Button("Check for Updates…") { Updates.shared.checkForUpdates() }
            Text("Dispatch \(Updates.shared.versionLabel)")
            Divider()
            Button("Sign Out") { store.signOut() }
            Button("Restart") { Updates.relaunch() }
            Button("Quit") { NSApp.terminate(nil) }
        } label: {
            VStack(spacing: 4) {
                Image(systemName: "gearshape")
                    .font(.system(size: labels ? 16 : 15, weight: .regular))
                    .frame(width: 22, height: 20)
                if labels { Text("Settings").font(.system(size: 11, weight: .medium)) }
            }
            .foregroundStyle(.secondary)
            .frame(width: labels ? 76 : 34, height: labels ? 52 : 34)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.primary.opacity(hovering ? 0.07 : 0)))
            .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Settings: window, alerts, account")
        .accessibilityLabel("Settings")
        .onHover { h in withAnimation(.easeOut(duration: 0.1)) { hovering = h } }
    }
}

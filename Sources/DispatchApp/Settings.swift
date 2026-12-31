import AppKit
import SwiftUI

// MARK: - Settings window

/// Dispatch → Settings… (⌘,) and the gear's Settings…: a normal Mac settings window with three tabs
/// in its toolbar, General, Notifications and Reader. It's made once and reused; closing it only hides it.
@MainActor
final class SettingsWindow {
    static let shared = SettingsWindow()
    private var window: NSWindow?

    enum Tab: String, CaseIterable {
        case general, notifications, reader
        var title: String {
            switch self {
            case .general: "General"
            case .notifications: "Notifications"
            case .reader: "Reader"
            }
        }
        var symbol: String {
            switch self {
            case .general: "gearshape"
            case .notifications: "bell"
            case .reader: "newspaper"
            }
        }
    }

    var isVisible: Bool { window?.isVisible == true }

    func show(_ c: PanelController) {
        let w = window ?? make(c)
        window = w
        NSApp.activate(ignoringOtherApps: true)
        if !w.isVisible { w.center() }
        w.makeKeyAndOrderFront(nil)
    }

    private func make(_ c: PanelController) -> NSWindow {
        let tabs = NSTabViewController()
        tabs.tabStyle = .toolbar
        // Each tab sizes the window to its own content.
        tabs.transitionOptions = [.allowUserInteraction]
        for tab in Tab.allCases {
            let host = NSHostingController(rootView: AnyView(SettingsPane(tab: tab)
                .environmentObject(c).environmentObject(c.store)))
            host.sizingOptions = .preferredContentSize
            let item = NSTabViewItem(viewController: host)
            item.label = tab.title
            item.image = NSImage(systemSymbolName: tab.symbol, accessibilityDescription: tab.title)
            tabs.addTabViewItem(item)
        }
        let w = NSWindow(contentViewController: tabs)
        w.styleMask = [.titled, .closable, .miniaturizable]
        w.isReleasedWhenClosed = false
        w.toolbarStyle = .preference
        w.title = Tab.general.title
        w.setFrameAutosaveName("DispatchSettings")
        return w
    }
}

/// One tab: right-aligned labels, the controls beside them, like the Mac's own settings windows.
struct SettingsPane: View {
    let tab: SettingsWindow.Tab

    var body: some View {
        Group {
            switch tab {
            case .general: GeneralSettings()
            case .notifications: NotificationSettings()
            case .reader: ReaderSettings()
            }
        }
        .padding(.horizontal, 24)
        .padding(.top, 20)
        .padding(.bottom, 24)
        .frame(width: 520, alignment: .topLeading)
        .fixedSize(horizontal: false, vertical: true)
    }
}

/// A label on the left (right-aligned to a shared edge), its controls stacked on the right.
private struct SettingsRow<Content: View>: View {
    let label: String
    @ViewBuilder let content: Content

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(label).frame(width: 150, alignment: .trailing)
            VStack(alignment: .leading, spacing: 6) { content }
            Spacer(minLength: 0)
        }
    }
}

/// The small grey line under a choice, lined up with its words.
private struct Hint: View {
    let text: String
    var indented = true
    init(_ text: String, indented: Bool = true) { self.text = text; self.indented = indented }

    var body: some View {
        Text(text)
            .font(.system(size: 11))
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.leading, indented ? 20 : 0)
            .padding(.top, -3)
    }
}

private struct GeneralSettings: View {
    @EnvironmentObject var c: PanelController
    @EnvironmentObject var store: Store
    /// Telemetry keeps it in UserDefaults; mirrored here so the box redraws when ticked.
    @State private var sharesUsage = Telemetry.shared.isEnabled

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            SettingsRow(label: "Startup:") {
                Toggle("Open at login", isOn: $c.opensAtLogin)
                Toggle("Open as a window", isOn: $c.opensAsWindow)
                Hint("Starts as a window instead of in the menu bar.")
            }
            SettingsRow(label: "Dock:") {
                Toggle("Show in Dock", isOn: $c.showInDock)
                Hint("As a window, Dispatch is always in the Dock.")
            }
            SettingsRow(label: "Introduction:") {
                Button("Show Again") { c.showIntroduction() }
            }
            SettingsRow(label: "Privacy:") {
                Toggle("Share anonymous usage counts", isOn: Binding(get: { sharesUsage },
                                                                     set: { Telemetry.shared.isEnabled = $0; sharesUsage = $0 }))
                Hint("Which parts of Dispatch get used, and which versions. Never your account or what you read.")
                Link("Learn More", destination: Telemetry.privacyPage)
                    .font(.system(size: 11))
                    .padding(.leading, 20)
                    .padding(.top, -3)
            }
            Divider()
            SettingsRow(label: "Updates:") {
                Text("Dispatch \(Updates.shared.versionLabel)")
                Button("Check for Updates…") { Updates.shared.checkForUpdates() }
            }
            SettingsRow(label: "Account:") {
                if store.isConnected {
                    Text(store.account ?? "Signed in to WordPress.com")
                    Button("Sign Out") { store.signOut() }
                } else {
                    Text("Not signed in").foregroundStyle(.secondary)
                }
                if let error = store.signOutError {
                    Text(error).font(.system(size: 11)).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .toggleStyle(.checkbox)
    }
}

private struct NotificationSettings: View {
    @EnvironmentObject var c: PanelController
    /// Alerts keeps its switches in UserDefaults; mirrored here so the boxes redraw when ticked.
    @State private var on: [Alerts.Kind: Bool] = Dictionary(uniqueKeysWithValues: Alerts.Kind.allCases.map { ($0, Alerts.shared.isOn($0)) })

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            SettingsRow(label: "Menu bar count:") {
                Picker("", selection: $c.menuBarCount) {
                    ForEach(PanelController.MenuBarCount.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .labelsHidden()
                .fixedSize()
                Hint("The number beside the D in the menu bar.", indented: false)
            }
            SettingsRow(label: "Notify me about:") {
                ForEach(Alerts.Kind.allCases, id: \.self) { kind in
                    Toggle(kind.title, isOn: Binding(get: { on[kind] ?? false },
                                                     set: { Alerts.shared.set(kind, $0); on[kind] = $0 }))
                }
                Hint("As macOS notifications, while Dispatch is running.", indented: false)
            }
        }
        .toggleStyle(.checkbox)
    }
}

private struct ReaderSettings: View {
    @EnvironmentObject var c: PanelController

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            SettingsRow(label: "Comments open:") {
                Picker("", selection: $c.commentsPlace) {
                    ForEach(PanelController.CommentsPlace.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .labelsHidden()
                .pickerStyle(.radioGroup)
                .fixedSize()
                Hint(c.commentsPlace.hint, indented: false)
            }
            Divider()
            SettingsRow(label: "Subscriptions:") {
                Picker("", selection: $c.subsStyle) {
                    ForEach(PanelController.SubsStyle.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .labelsHidden()
                .fixedSize()
                Hint("Three ways to manage the sites you follow, to try side by side.", indented: false)
            }
        }
    }
}

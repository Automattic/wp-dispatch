import SwiftUI

// MARK: - Setup

/// The signed-out panel: what Dispatch is, and one way in. The panel sizes itself to this view
/// (`PanelController.setupHeight`), so keep it free of flexible space.
struct SetupView: View {
    @EnvironmentObject var store: Store
    @State private var connecting = false

    var body: some View {
        VStack(spacing: 0) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .frame(width: 64, height: 64)
                .accessibilityHidden(true)

            Text(store.sessionExpired ? "Session expired" : "Dispatch")
                .font(.title3.weight(.semibold))
                .padding(.top, 8)
            Text(store.sessionExpired
                 ? "WordPress.com sign-ins last about two weeks. Reconnect to pick up where you left off."
                 : "Your WordPress.com notifications\nand Reader, in the menu bar.")
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 4)

            Button {
                connecting = true
                Task { await store.connect(); connecting = false }
            } label: {
                Text(connecting ? "Waiting for browser…" : (store.sessionExpired ? "Reconnect" : "Connect WordPress.com"))
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .keyboardShortcut(.defaultAction)
            .disabled(connecting)
            .padding(.top, 18)

            if let error = store.error {
                Text(error)
                    .font(.callout)
                    .foregroundStyle(.red)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 10)
            } else {
                Text("You’ll approve access in your browser.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .padding(.top, 10)
            }

            Button("Quit Dispatch") { NSApp.terminate(nil) }
                .buttonStyle(.link)
                .font(.callout)
                .foregroundStyle(.secondary)
                .keyboardShortcut("q")
                .padding(.top, 14)
        }
        .padding(.horizontal, 28)
        .padding(.top, 24)
        .padding(.bottom, 18)
        .frame(maxWidth: .infinity)
    }
}

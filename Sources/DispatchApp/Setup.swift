import SwiftUI

// MARK: - Setup

struct SetupView: View {
    @EnvironmentObject var store: Store
    @State private var connecting = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Image(nsImage: WordPressLogo.image).resizable().frame(width: 28, height: 28)
                VStack(alignment: .leading, spacing: 2) {
                    Text(store.sessionExpired ? "Session expired" : "Connect WordPress.com").font(.headline)
                    Text(store.sessionExpired
                         ? "WordPress.com sign-ins last about two weeks. Reconnect to pick up where you left off."
                         : "Approve access in your browser. No passwords or secrets are stored here.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            if let error = store.error {
                Text(error).font(.caption).foregroundStyle(.red)
            }

            HStack {
                Button("Quit") { NSApp.terminate(nil) }
                Spacer()
                Button(connecting ? "Waiting for browser…" : (store.sessionExpired ? "Reconnect" : "Connect")) {
                    connecting = true
                    Task { await store.connect(); connecting = false }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(connecting)
            }
        }
        .padding(18)
    }
}

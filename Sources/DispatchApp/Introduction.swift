import SwiftUI

// MARK: - First run

/// The introduction, once, after the first sign-in (and again from the gear → Show Introduction), in
/// three steps: what Dispatch is and its places on the rail; reading, replying and reminders; the
/// keyboard and settings. A panel docked under the list, which makes room for it. While a step talks
/// about part of the panel, that part glows (`PanelController.introSpot`).
struct Introduction: View {
    @EnvironmentObject var c: PanelController
    @AppStorage("introSeen") private var seen = false
    @State private var page = 0

    private struct Step { let symbol: String; let title: String; let text: String; var spot: PanelController.IntroSpot? }
    private let steps: [Step] = [
        Step(symbol: "sparkles", title: "Welcome to Dispatch",
             text: "Your WordPress.com notifications, the blogs you follow and your P2s, in the menu bar. Notifications, Reader, Browse, Saved and Later are down the left; click anything to read it right here.",
             spot: .tabs),
        Step(symbol: "bubble.left.and.bubble.right", title: "Read, reply, come back later",
             text: "Like, save, comment and reply without a browser, on your real WordPress.com account. Mentions and replies arrive as Mac notifications, and Remind Me brings anything back later."),
        Step(symbol: "keyboard", title: "Fast, and yours",
             text: "← and → walk your lists, ↑ and ↓ move through one, and ? shows every shortcut. Pop Dispatch out into a window, or tune it with the gear.",
             spot: .chrome),
    ]

    var body: some View {
        if !seen && !Demo.isOn {
            let step = steps[page]
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    Image(systemName: step.symbol).font(.system(size: 15, weight: .medium)).foregroundStyle(Color.accentColor)
                        .frame(width: 20)
                    Text(step.title).font(.system(size: 14, weight: .semibold))
                    Spacer()
                    HStack(spacing: 4) { // progress
                        ForEach(steps.indices, id: \.self) { i in
                            Circle().fill(i == page ? Color.accentColor : Color.primary.opacity(0.18)).frame(width: 5, height: 5)
                        }
                    }
                }
                Text(step.text).font(.system(size: 12.5)).foregroundStyle(.secondary).lineSpacing(2)
                    .fixedSize(horizontal: false, vertical: true)
                    .id(page)
                    .transition(.opacity)
                HStack(spacing: 10) {
                    Button("Skip") { finish() }.buttonStyle(.plain).foregroundStyle(.secondary).font(.system(size: 12))
                    Spacer()
                    if page > 0 {
                        Button("Back") { go(page - 1) }.controlSize(.small)
                    }
                    Button(page == steps.count - 1 ? "Get Started" : "Next") {
                        page == steps.count - 1 ? finish() : go(page + 1)
                    }
                    .keyboardShortcut(.defaultAction)
                    .controlSize(.small)
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 13)
            .padding(.bottom, c.mode == .attached ? 20 : 12) // clears the resize grip
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.accentColor.opacity(0.07))
            .overlay(alignment: .top) { Divider() }
            .transition(.move(edge: .bottom).combined(with: .opacity))
            .onAppear { c.introSpot = steps[page].spot }
            .onDisappear { c.introSpot = nil }
        }
    }

    private func go(_ to: Int) {
        withAnimation(.easeOut(duration: 0.18)) { page = to }
        withAnimation(.easeOut(duration: 0.25)) { c.introSpot = steps[to].spot }
    }

    private func finish() {
        withAnimation(.easeOut(duration: 0.2)) { seen = true }
        c.introSpot = nil
        page = 0
    }
}

extension View {
    /// A soft pulsing ring, for the part of the panel the introduction is talking about.
    func introGlow(_ on: Bool) -> some View {
        overlay {
            if on {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .stroke(Color.accentColor, lineWidth: 2)
                    .padding(-5)
                    .phaseAnimator([0.3, 1]) { ring, phase in ring.opacity(phase) } animation: { _ in .easeInOut(duration: 0.9) }
                    .allowsHitTesting(false)
                    .transition(.opacity)
            }
        }
    }
}

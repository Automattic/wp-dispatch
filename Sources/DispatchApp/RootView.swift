import SwiftUI

struct RootView: View {
    @EnvironmentObject var store: Store
    @EnvironmentObject var c: PanelController

    var body: some View {
        if !store.isConnected {
            SetupView().frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        } else {
            // Trailing-aligned and clipped: while the panel widens, the reader is
            // revealed from behind the list like a drawer sliding open. `minWidth: 0` keeps the
            // frame at the window's width; without it the frame grows to fit the wider HStack and
            // the window centers it, so the list jumps sideways before the reader appears.
            HStack(spacing: 0) {
                if c.showDetail {
                    DetailPane()
                        .driftTag("detail")
                        .frame(width: c.mode == .attached ? c.detailWidth : nil)
                        .frame(maxWidth: c.mode == .detached ? .infinity : nil)
                    Divider()
                        .overlay {
                            // In the menu bar the panel can't be resized from its edge, so drag the divider
                            // to give the reader more or less room. (A window resizes like any other.)
                            if c.mode == .attached {
                                ResizeArea(cursor: .resizeLeftRight, onHover: { _ in },
                                           onBegin: { c.beginWidthResize() }, onChange: { c.updateWidthResize() },
                                           onEnd: { c.endWidthResize() })
                                    .frame(width: 8)
                            }
                        }
                }
                ListPane().driftTag("list").frame(width: c.listWidth)
            }
            .frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity, alignment: .trailing)
            .clipped()
            .overlay(alignment: .bottom) {
                if c.mode == .attached { HeightHandle() }
            }
            .overlay {
                if c.showingKeys { KeyboardHelp().transition(.opacity.combined(with: .scale(scale: 0.97))) }
            }
            .animation(.easeOut(duration: 0.15), value: c.showingKeys)
            .ignoresSafeArea() // the detached window's hidden titlebar would otherwise leave a strip
        }
    }
}

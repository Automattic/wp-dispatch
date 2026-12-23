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
            // In the menu bar: reader | rail | list, the reader growing out to the left of the rail.
            // In a window: rail | list | reader, like a Mac app with a sidebar.
            HStack(spacing: 0) {
                if c.mode == .attached {
                    if c.showDetail {
                        DetailPane()
                            .driftTag("detail")
                            .frame(width: c.detailWidth)
                        Divider()
                            .overlay {
                                // In the menu bar the panel can't be resized from its edge, so drag the divider
                                // to give the reader more or less room. (A window resizes like any other.)
                                ResizeArea(cursor: .resizeLeftRight, onHover: { _ in },
                                           onBegin: { c.beginWidthResize() }, onChange: { c.updateWidthResize() },
                                           onEnd: { c.endWidthResize() })
                                    .frame(width: 8)
                            }
                    }
                    NavRail().driftTag("rail").frame(width: c.railWidth)
                    ListPane().driftTag("list").frame(width: c.listPaneWidth)
                } else {
                    NavRail().driftTag("rail").frame(width: c.railWidth)
                    ListPane().driftTag("list").frame(width: c.listPaneWidth)
                    Divider()
                    DetailPane()
                        .driftTag("detail")
                        .frame(maxWidth: .infinity)
                }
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

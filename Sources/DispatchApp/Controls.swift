import SwiftUI

// MARK: - Chrome

struct PillPicker<T: Hashable>: View {
    struct Option {
        let title: String
        let value: T
        var badge = 0
        var symbol: String?
        /// Gray count instead of the blue "unread" badge.
        var quietBadge = false

        init(_ title: String, _ value: T, badge: Int = 0, symbol: String? = nil, quietBadge: Bool = false) {
            self.title = title
            self.value = value
            self.badge = badge
            self.symbol = symbol
            self.quietBadge = quietBadge
        }
    }

    let options: [Option]
    let selection: T?
    let onSelect: (T) -> Void
    @Namespace private var pill

    var body: some View {
        HStack(spacing: 0) {
            ForEach(options.indices, id: \.self) { i in segment(options[i]).driftTag("pill.\(i)") }
        }
        .padding(2)
        .background(Capsule().fill(Color.primary.opacity(0.07)))
        .driftTag("pills")
    }

    private func segment(_ o: Option) -> some View {
        let on = selection == o.value
        return Button {
            withAnimation(.spring(response: 0.28, dampingFraction: 0.82)) { onSelect(o.value) }
        } label: {
            HStack(spacing: 4) {
                if let symbol = o.symbol {
                    Image(systemName: symbol).font(.system(size: 9.5))
                        .foregroundStyle(on ? (symbol.hasPrefix("star") ? Color.yellow : .accentColor) : .secondary)
                }
                Text(o.title)
                if o.badge > 0 {
                    Text("\(o.badge)")
                        .font(.system(size: 10, weight: .bold).monospacedDigit())
                        .foregroundStyle(o.quietBadge ? Color.secondary : .white)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(Capsule().fill(o.quietBadge ? Color.primary.opacity(0.08) : .accentColor))
                }
            }
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(on ? .primary : .secondary)
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .background {
                if on {
                    Capsule()
                        .fill(Color(nsColor: .controlBackgroundColor))
                        .shadow(color: .black.opacity(0.12), radius: 1.5, y: 0.5)
                        .matchedGeometryEffect(id: "pill", in: pill)
                }
            }
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }
}

/// Heart and count for the open post. Dimmed until an x-post's original has been looked up.
/// Views: four thin bars rising like a signal meter. SF's `cellularbars` is too heavy at 11pt.
struct SignalBars: View {
    var body: some View {
        HStack(alignment: .bottom, spacing: 1.4) {
            ForEach([0.36, 0.57, 0.79, 1.0], id: \.self) { h in
                Capsule().frame(width: 1.6, height: 9 * h)
            }
        }
        .frame(height: 9)
        .padding(.trailing, 1)
        .alignmentGuide(.firstTextBaseline) { $0[.bottom] - 0.5 }
    }
}

extension Color {
    /// A liked star: WordPress.com's golden yellow, dark enough to read on a light background.
    static let like = Color(red: 0.96, green: 0.69, blue: 0.0)
}

struct LikeButton: View {
    let state: ReaderStore.LikeState?
    let action: () -> Void

    var body: some View {
        let liked = state?.liked ?? false
        Button(action: action) {
            // The count is tucked against the star so the pair reads as one item, and the padding
            // matches an IconButton's margin around its glyph, so the gaps either side stay even.
            HStack(spacing: 1.5) {
                LikeStar(liked: state?.liked, size: ToolbarIcon.size, weight: ToolbarIcon.weight)
                if let count = state?.count, count > 0 {
                    Text("\(count)").font(.system(size: 11, weight: .medium).monospacedDigit())
                        .contentTransition(.numericText(value: Double(count)))
                }
            }
            .foregroundStyle(liked ? Color.like : Color.secondary)
            .animation(.spring(response: 0.35, dampingFraction: 0.7), value: state?.count)
            .padding(.horizontal, 5.5)
            .frame(minWidth: 26, minHeight: 26)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(state == nil)
        .opacity(state == nil ? 0.4 : 1)
        .help(liked ? "Unlike (l)" : "Like (l)")
    }
}

/// WordPress.com likes are stars. Liking one spins it a fifth of a turn (so it lands on itself),
/// pops it big and throws a ring of sparks; unliking squashes it and gives it a wobble.
/// Only real changes animate: a nil (still loading) state, or a new view identity, doesn't.
struct LikeStar: View {
    let liked: Bool?
    var size: CGFloat = 12
    var weight: Font.Weight = .semibold
    var idle: Color = .secondary
    @State private var likes = 0
    @State private var unlikes = 0

    private struct Pop { var scale = 1.0; var angle = 0.0; var squash = 1.0 }

    var body: some View {
        let on = liked ?? false
        Image(systemName: on ? "star.fill" : "star")
            .font(.system(size: size, weight: weight))
            .foregroundStyle(on ? Color.like : idle)
            .keyframeAnimator(initialValue: Pop(), trigger: likes) { star, p in
                star.scaleEffect(p.scale).rotationEffect(.degrees(p.angle))
            } keyframes: { _ in
                KeyframeTrack(\.scale) {
                    CubicKeyframe(0.55, duration: 0.09)
                    SpringKeyframe(1.55, duration: 0.2, spring: .snappy)
                    SpringKeyframe(1, duration: 0.45, spring: .bouncy(extraBounce: 0.25))
                }
                KeyframeTrack(\.angle) {
                    CubicKeyframe(-24, duration: 0.09)
                    SpringKeyframe(72, duration: 0.6, spring: .bouncy(extraBounce: 0.2))
                }
            }
            .keyframeAnimator(initialValue: Pop(), trigger: unlikes) { star, p in
                star.scaleEffect(x: p.scale, y: p.scale * p.squash).rotationEffect(.degrees(p.angle))
            } keyframes: { _ in
                KeyframeTrack(\.scale) {
                    CubicKeyframe(0.7, duration: 0.1)
                    SpringKeyframe(1, duration: 0.4, spring: .bouncy)
                }
                KeyframeTrack(\.squash) {
                    CubicKeyframe(0.75, duration: 0.1)
                    SpringKeyframe(1, duration: 0.35, spring: .bouncy)
                }
                KeyframeTrack(\.angle) {
                    CubicKeyframe(-14, duration: 0.08)
                    CubicKeyframe(10, duration: 0.1)
                    CubicKeyframe(-5, duration: 0.09)
                    CubicKeyframe(0, duration: 0.1)
                }
            }
            .background { LikeSparks(trigger: likes, radius: size * 1.5) }
            .onChange(of: liked) { old, new in
                guard let old, let new, old != new else { return }
                if new { likes += 1 } else { unlikes += 1 }
            }
    }
}

/// The burst behind a new like: a ring that opens out and a handful of sparks flying off it.
private struct LikeSparks: View {
    let trigger: Int
    let radius: CGFloat
    nonisolated private static let colors: [Color] = [.like, .orange, .yellow, .pink, .like, .orange, .mint, .yellow]

    var body: some View {
        // `t` runs 0→1 on each like and rests at 1, where everything is invisible.
        Color.clear.keyframeAnimator(initialValue: 1.0, trigger: trigger) { view, t in
            let live = t < 1
            ZStack {
                Circle()
                    .strokeBorder(Color.like.opacity(live ? 0.55 * (1 - t) : 0), lineWidth: max(0.5, 2.5 * (1 - t)))
                    .frame(width: radius * 2 * (0.4 + 0.8 * t), height: radius * 2 * (0.4 + 0.8 * t))
                ForEach(0..<8, id: \.self) { i in
                    let angle = Double(i) / 8 * 2 * .pi - .pi / 2
                    let reach = radius * (0.5 + 0.9 * t)
                    Group {
                        if i.isMultiple(of: 2) {
                            Image(systemName: "star.fill").font(.system(size: radius * 0.42))
                        } else {
                            Circle().frame(width: radius * 0.26, height: radius * 0.26)
                        }
                    }
                    .foregroundStyle(Self.colors[i])
                    .scaleEffect(live ? 1.2 - t : 0)
                    .opacity(live ? 1 - t * t : 0)
                    .offset(x: cos(angle) * reach, y: sin(angle) * reach)
                }
            }
            .frame(width: 0, height: 0)
            .allowsHitTesting(false)
        } keyframes: { _ in
            MoveKeyframe(0)
            CubicKeyframe(0.15, duration: 0.07) // hold back while the star squashes
            CubicKeyframe(1, duration: 0.55)
        }
    }
}

/// Drag the bottom edge of the attached panel to set its height. Nothing is drawn: as on a Mac
/// window's edge, the pointer turns into the up-down resize cursor over it.
struct HeightHandle: View {
    @EnvironmentObject var c: PanelController

    var body: some View {
        ResizeArea(
            onHover: { _ in },
            onBegin: { c.beginResize() },
            onChange: { c.updateResize() },
            onEnd: { c.endResize() })
            .frame(maxWidth: .infinity)
            .frame(height: 6)
    }
}

/// AppKit owns the cursor here: SwiftUI's push/pop gets out of balance and the
/// hosting view resets it, so the resize cursor only showed up some of the time.
struct ResizeArea: NSViewRepresentable {
    var cursor: NSCursor = .resizeUpDown
    let onHover: (Bool) -> Void
    let onBegin: () -> Void
    let onChange: () -> Void
    let onEnd: () -> Void

    func makeNSView(context: Context) -> ResizeView { ResizeView() }

    func updateNSView(_ view: ResizeView, context: Context) {
        view.cursor = cursor
        view.onHover = onHover
        view.onBegin = onBegin
        view.onChange = onChange
        view.onEnd = onEnd
    }

    final class ResizeView: NSView {
        var cursor: NSCursor = .resizeUpDown
        var onHover: (Bool) -> Void = { _ in }
        var onBegin: () -> Void = {}
        var onChange: () -> Void = {}
        var onEnd: () -> Void = {}
        private var area: NSTrackingArea?
        private var dragging = false

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            if let area { removeTrackingArea(area) }
            let a = NSTrackingArea(rect: .zero,
                                   options: [.mouseEnteredAndExited, .mouseMoved, .cursorUpdate, .activeAlways, .inVisibleRect],
                                   owner: self)
            addTrackingArea(a)
            area = a
        }

        override func resetCursorRects() { addCursorRect(bounds, cursor: cursor) }
        override func cursorUpdate(with event: NSEvent) { cursor.set() }
        override func mouseEntered(with event: NSEvent) { onHover(true); cursor.set() }
        override func mouseMoved(with event: NSEvent) { cursor.set() }
        override func mouseExited(with event: NSEvent) {
            onHover(false)
            if !dragging { NSCursor.arrow.set() }
        }

        override var mouseDownCanMoveWindow: Bool { false }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        override func mouseDown(with event: NSEvent) {
            dragging = true
            cursor.set()
            onBegin()
        }

        override func mouseDragged(with event: NSEvent) {
            cursor.set()
            onChange()
        }

        override func mouseUp(with event: NSEvent) {
            dragging = false
            onEnd()
            let inside = bounds.contains(convert(event.locationInWindow, from: nil))
            onHover(inside)
            if !inside { NSCursor.arrow.set() }
        }
    }
}

/// A horizontal ScrollView ignores a mouse's (vertical) wheel. Placed inside one, this
/// turns vertical wheel/swipe movement over it into sideways scrolling.
struct WheelScrollsSideways: NSViewRepresentable {
    func makeNSView(context: Context) -> WheelView { WheelView() }
    func updateNSView(_ view: WheelView, context: Context) {}

    final class WheelView: NSView {
        private var monitor: Any?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let monitor { NSEvent.removeMonitor(monitor); self.monitor = nil }
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
                self?.redirect(event) ?? event
            }
        }

        override func hitTest(_ point: NSPoint) -> NSView? { nil } // never steal clicks

        private func redirect(_ event: NSEvent) -> NSEvent? {
            guard event.window === window, let scroll = enclosingScrollView,
                  abs(event.scrollingDeltaY) > abs(event.scrollingDeltaX) else { return event }
            let point = scroll.convert(event.locationInWindow, from: nil)
            guard scroll.bounds.contains(point) else { return event }

            // Wheel deltas are in lines; trackpad deltas are already points.
            let delta = event.scrollingDeltaY * (event.hasPreciseScrollingDeltas ? 1 : 14)
            let clip = scroll.contentView
            let maxX = max(0, (scroll.documentView?.frame.width ?? 0) - clip.bounds.width)
            clip.scroll(to: NSPoint(x: min(max(clip.bounds.origin.x - delta, 0), maxX), y: clip.bounds.origin.y))
            scroll.reflectScrolledClipView(clip)
            return nil
        }

        deinit { if let monitor { NSEvent.removeMonitor(monitor) } }
    }
}

/// Empty header space that drags the window (and tears the panel off the menu bar).
struct WindowDragArea: NSViewRepresentable {
    let onDrag: (NSEvent) -> Void

    func makeNSView(context: Context) -> DragView { DragView(onDrag: onDrag) }
    func updateNSView(_ view: DragView, context: Context) { view.onDrag = onDrag }

    final class DragView: NSView {
        var onDrag: (NSEvent) -> Void
        init(onDrag: @escaping (NSEvent) -> Void) { self.onDrag = onDrag; super.init(frame: .zero) }
        required init?(coder: NSCoder) { fatalError() }
        override var mouseDownCanMoveWindow: Bool { false }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func mouseDown(with event: NSEvent) { onDrag(event) }
    }
}

/// One size and weight for every icon button: the reader's toolbar (like, save, remind, open, close,
/// back) and the IconButtons elsewhere (refresh, back to top, Browse, Following, Later, comments),
/// so no symbol looks bigger or bolder than its neighbours.
///
/// One point size isn't one optical size: SF Symbols that fill a circle (alarm, safari) carry more ink
/// than a bookmark or a star at the same size and read bigger and heavier, and the ✕'s thin diagonals
/// read lighter than the rest. `font(for:)` trims those few so the row reads as one even set.
enum ToolbarIcon {
    static let size: CGFloat = 13
    static let weight: Font.Weight = .medium
    static var font: Font { .system(size: size, weight: weight) }

    /// The font for one symbol, with its optical correction. Filled variants share their outline's.
    static func font(for symbol: String) -> Font {
        let base = symbol.replacingOccurrences(of: ".fill", with: "")
        let (size, weight) = optical[base] ?? (Self.size, Self.weight)
        return .system(size: size, weight: weight)
    }

    private static let optical: [String: (CGFloat, Font.Weight)] = [
        "xmark": (11.5, .semibold), // its diagonals read thin and its corners reach the box's edges
        "alarm": (12, .medium),     // a full circle plus bells and feet: the heaviest of the set
        "safari": (12, .medium),    // a full circle with a needle
    ]
}

struct IconButton: View {
    let symbol: String
    let help: String
    var tint: Color?
    let action: () -> Void
    @State private var hovering = false

    init(_ symbol: String, help: String, tint: Color? = nil, action: @escaping () -> Void) {
        self.symbol = symbol
        self.help = help
        self.tint = tint
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(ToolbarIcon.font(for: symbol))
                .foregroundStyle(tint ?? .secondary)
                .frame(width: 26, height: 26)
                .background(RoundedRectangle(cornerRadius: 7).fill(Color.primary.opacity(hovering ? 0.08 : 0)))
                .contentShape(Rectangle())
                .contentTransition(.symbolEffect(.replace))
        }
        .buttonStyle(.plain)
        .help(help)
        .accessibilityLabel(help) // VoiceOver would otherwise read the symbol's name
        .onHover { h in withAnimation(.easeOut(duration: 0.1)) { hovering = h } }
    }
}

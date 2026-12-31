import AppKit
import SwiftUI
import WebKit

// MARK: - Send Feedback

/// Send Feedback…: a bug or an idea, a line or more about it, and a picture of Dispatch as it was
/// when you asked. It goes to the feedback board (a private Spacefast Space) with your WordPress.com
/// token, which the board checks against /me to learn who sent it and then drops. Opened from the
/// gear menu and from Help in the menu bar. How the board and its triage work: docs/feedback.md.
@MainActor
enum Feedback {
    /// The board's one public path. Only a debug build can point it elsewhere (`DISPATCH_FEEDBACK_URL`),
    /// so a release never sends the token anywhere else.
    nonisolated static let endpoint: URL = {
        #if DEBUG
        if let s = ProcessInfo.processInfo.environment["DISPATCH_FEEDBACK_URL"], let url = URL(string: s) { return url }
        #endif
        return URL(string: "https://dispatch-feedback.space.fast/api/feedback")!
    }()

    /// The board's limit, kept in the form too.
    nonisolated static let maxText = 5000

    private static var window: NSWindow?
    private static var model: FeedbackForm.Model?

    /// Takes the picture first, while the panel or window is still on screen, then opens the form.
    static func open(_ c: PanelController) {
        if let window, window.isVisible {
            NSApp.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)
            return
        }
        // Dispatch itself: the menu bar panel, or the window it popped out into. Nothing else.
        let source: NSWindow? = c.mode == .attached
            ? NSApp.windows.first { $0 is Panel && $0.isVisible && $0.alphaValue > 0 }
            : NSApp.windows.first { !($0 is Panel) && $0.isVisible && $0.canBecomeMain && $0.contentView != nil && $0.title != "Send Feedback" }
        let place = c.section.title + (c.mode == .detached ? ", in a window" : ", in the menu bar")
        let model = FeedbackForm.Model(store: c.store, place: place)
        Feedback.model = model
        if let source { Task { model.screenshot = await snapshot(source) } }

        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 460, height: 420),
                         styleMask: [.titled, .closable], backing: .buffered, defer: false)
        w.title = "Send Feedback"
        w.isReleasedWhenClosed = false
        w.contentViewController = NSHostingController(rootView: FeedbackForm(model: model) { [weak w] in w?.close() })
        // Closing drops the draft and the picture with it.
        NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: w, queue: .main) { _ in
            MainActor.assumeIsolated { Feedback.window = nil; Feedback.model = nil }
        }
        w.center()
        window = w
        NSApp.activate(ignoringOtherApps: true)
        w.makeKeyAndOrderFront(nil)
    }

    /// Debug builds only: `DISPATCH_FEEDBACK_TEST="some text"` opens the form at launch and sends it as
    /// an idea, so the whole path can be checked without clicking the menu bar. Nothing in a release.
    static func stageForTest(_ c: PanelController) {
        #if DEBUG
        guard let text = ProcessInfo.processInfo.environment["DISPATCH_FEEDBACK_TEST"], !text.isEmpty else { return }
        Task {
            try? await Task.sleep(for: .seconds(4)) // signed in, and the panel or window drawn
            if c.mode == .attached { c.showPanel() }
            try? await Task.sleep(for: .seconds(2))
            open(c)
            try? await Task.sleep(for: .seconds(3)) // the picture
            guard let form = model else { return FileHandle.standardError.write(Data("feedback test: no form\n".utf8)) }
            form.kind = .idea
            form.text = text
            form.send()
            for _ in 0..<60 where form.sent == nil && form.error == nil { try? await Task.sleep(for: .milliseconds(500)) }
            let said = form.sent.map { "sent #\($0.number), screenshot \(form.screenshot != nil)" } ?? form.error ?? "no answer"
            FileHandle.standardError.write(Data("feedback test: \(said)\n".utf8))
        }
        #endif
    }

    // MARK: Picture

    /// The window as drawn, web views included (they don't draw into `cacheDisplay`, so each is
    /// snapshotted and laid over its spot). No screen recording permission: it's our own window.
    static func snapshot(_ window: NSWindow) async -> NSImage? {
        guard let view = window.contentView?.superview ?? window.contentView, view.bounds.width > 0,
              let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return nil }
        view.cacheDisplay(in: view.bounds, to: rep)
        let size = view.bounds.size
        var webs: [(NSRect, NSImage)] = []
        // Only the part of each web view that shows: hidden ones and the parts scrolled or clipped
        // away are left out.
        for web in webViews(in: view) where !web.isHiddenOrHasHiddenAncestor {
            let visible = web.visibleRect
            guard visible.width > 0, visible.height > 0 else { continue }
            let config = WKSnapshotConfiguration()
            config.rect = visible
            if let shot = try? await web.takeSnapshot(configuration: config) {
                webs.append((web.convert(visible, to: view), shot))
            }
        }
        let image = NSImage(size: size)
        image.lockFocusFlipped(view.isFlipped)
        NSColor.windowBackgroundColor.setFill()
        NSRect(origin: .zero, size: size).fill()
        rep.draw(in: NSRect(origin: .zero, size: size))
        for (rect, shot) in webs {
            shot.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        }
        image.unlockFocus()
        return image
    }

    private static func webViews(in view: NSView) -> [WKWebView] {
        if let web = view as? WKWebView { return [web] }
        return view.subviews.flatMap(webViews(in:))
    }

    /// JPEG at most 1600 points wide, small enough for the board's limit.
    nonisolated static func jpeg(_ image: NSImage, maxWidth: CGFloat = 1600) -> Data? {
        guard image.size.width > 0, image.size.height > 0 else { return nil }
        let scale = min(1, maxWidth / image.size.width)
        let px = NSSize(width: (image.size.width * scale).rounded(), height: (image.size.height * scale).rounded())
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(px.width), pixelsHigh: Int(px.height),
                                         bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                         colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        image.draw(in: NSRect(origin: .zero, size: px))
        NSGraphicsContext.restoreGraphicsState()
        return rep.representation(using: .jpeg, properties: [.compressionFactor: 0.8])
    }

    // MARK: Sending

    enum Kind: String, CaseIterable { case bug, idea
        var title: String { self == .bug ? "Bug" : "Idea" }
    }

    struct Report: Encodable {
        struct Shot: Encodable { let type: String; let data: String }
        let kind: String
        let text: String
        let appVersion: String
        let macOS: String
        let place: String
        let clientId: String
        let screenshot: Shot?
    }

    struct Sent: Decodable, Equatable { let number: Int; let link: String }

    /// "15.2" or "15.2.1".
    nonisolated static var macOSVersion: String {
        let v = ProcessInfo.processInfo.operatingSystemVersion
        return v.patchVersion > 0 ? "\(v.majorVersion).\(v.minorVersion).\(v.patchVersion)"
            : "\(v.majorVersion).\(v.minorVersion)"
    }

    nonisolated static func report(kind: Kind, text: String, appVersion: String, place: String,
                                   screenshot: Data?, clientId: String) -> Report {
        Report(kind: kind.rawValue, text: text.trimmingCharacters(in: .whitespacesAndNewlines),
               appVersion: appVersion, macOS: macOSVersion, place: place, clientId: clientId,
               screenshot: screenshot.map { .init(type: "image/jpeg", data: $0.base64EncodedString()) })
    }

    struct Failure: LocalizedError { let errorDescription: String? }

    /// What the board said, as a result or as words for the form.
    nonisolated static func outcome(status: Int, data: Data) -> Result<Sent, Failure> {
        if (200..<300).contains(status), let sent = try? JSONDecoder().decode(Sent.self, from: data) {
            return .success(sent)
        }
        struct Problem: Decodable { let error: String? }
        let said = (try? JSONDecoder().decode(Problem.self, from: data))?.error
        switch status {
        case 503: return .failure(Failure(errorDescription: said ?? "Couldn't check your sign-in just now. Try again in a minute."))
        case 401: return .failure(Failure(errorDescription: said ?? "Sign in to Dispatch again, then send it."))
        case 422, 429: return .failure(Failure(errorDescription: said ?? "The board turned it down."))
        default: return .failure(Failure(errorDescription: "Couldn't send it (the board answered \(status)). Try again in a minute."))
        }
    }

    nonisolated static func send(_ report: Report, token: String) async -> Result<Sent, Failure> {
        var req = URLRequest(url: endpoint, timeoutInterval: 30)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        req.httpBody = try? JSONEncoder().encode(report)
        do {
            let (data, response) = try await URLSession.shared.data(for: req)
            return outcome(status: (response as? HTTPURLResponse)?.statusCode ?? 0, data: data)
        } catch {
            return .failure(Failure(errorDescription: "Couldn't reach the feedback board. Check the connection and try again."))
        }
    }
}

// MARK: - The form

struct FeedbackForm: View {
    @MainActor
    final class Model: ObservableObject {
        let store: Store
        let place: String
        @Published var kind: Feedback.Kind = .bug
        @Published var text = ""
        @Published var screenshot: NSImage?
        @Published var includeShot = true
        @Published var sending = false
        @Published var error: String?
        @Published var sent: Feedback.Sent?
        /// One per form: a resend after a lost answer gets the same report, not a second one.
        let clientId = UUID().uuidString

        init(store: Store, place: String) {
            self.store = store
            self.place = place
        }

        var trimmed: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }
        var tooLong: Bool { trimmed.count > Feedback.maxText }
        var canSend: Bool { !sending && !trimmed.isEmpty && !tooLong }

        func send() {
            guard canSend else { return }
            guard let token = store.token, !Demo.isOn else {
                error = "Sign in to Dispatch first."
                return
            }
            sending = true
            error = nil
            let shot = includeShot ? screenshot.flatMap { Feedback.jpeg($0) } : nil
            let report = Feedback.report(kind: kind, text: text, appVersion: Updates.shared.versionLabel,
                                         place: place, screenshot: shot, clientId: clientId)
            let session = Telemetry.shared.session
            Task {
                let result = await Feedback.send(report, token: token)
                sending = false
                switch result {
                case .success(let s):
                    sent = s
                    Telemetry.shared.count(.feedbackSent, report.kind, session: session)
                case .failure(let f): error = f.errorDescription
                }
            }
        }
    }

    @ObservedObject var model: Model
    let close: () -> Void
    @FocusState private var typing: Bool

    var body: some View {
        Group {
            if let sent = model.sent { done(sent) } else { form }
        }
        .padding(20)
        .frame(width: 460)
    }

    private var form: some View {
        VStack(alignment: .leading, spacing: 14) {
            Picker("", selection: $model.kind) {
                ForEach(Feedback.Kind.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            .pickerStyle(.radioGroup)
            .horizontalRadioGroupLayout()
            .labelsHidden()

            ZStack(alignment: .topLeading) {
                TextEditor(text: $model.text)
                    .font(.system(size: 13))
                    .scrollContentBackground(.hidden)
                    .focused($typing)
                if model.text.isEmpty {
                    Text(model.kind == .bug ? "What happened, and what did you expect?" : "What would make Dispatch better for you?")
                        .font(.system(size: 13))
                        .foregroundStyle(.tertiary)
                        .padding(.leading, 5)
                        .allowsHitTesting(false)
                }
            }
            .padding(6)
            .frame(height: 140)
            .background(RoundedRectangle(cornerRadius: 6).fill(Color(nsColor: .textBackgroundColor)))
            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Color.primary.opacity(0.12)))

            HStack(alignment: .top, spacing: 12) {
                Toggle("Include a screenshot of Dispatch", isOn: $model.includeShot)
                    .disabled(model.screenshot == nil)
                Spacer(minLength: 0)
                if let shot = model.screenshot {
                    Image(nsImage: shot)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .frame(maxWidth: 96, maxHeight: 64)
                        .clipShape(RoundedRectangle(cornerRadius: 4))
                        .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(Color.primary.opacity(0.12)))
                        .opacity(model.includeShot ? 1 : 0.35)
                }
            }

            Text("Sent with your WordPress.com username, Dispatch \(Updates.shared.versionLabel) and macOS \(Feedback.macOSVersion).")
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            if model.tooLong {
                Text("Keep it under 5,000 characters.").font(.system(size: 12)).foregroundStyle(.red)
            }
            if let error = model.error {
                Text(error).font(.system(size: 12)).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
            }

            HStack {
                Spacer()
                Button("Cancel", action: close).keyboardShortcut(.cancelAction)
                Button(model.sending ? "Sending…" : "Send") { model.send() }
                    .keyboardShortcut(.return, modifiers: .command)
                    .buttonStyle(.borderedProminent)
                    .disabled(!model.canSend)
            }
        }
        .onAppear { typing = true }
    }

    private func done(_ sent: Feedback.Sent) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Sent. Thank you.").font(.system(size: 15, weight: .semibold))
            Text("It's report #\(sent.number) on the Dispatch feedback board.")
                .foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button("Done", action: close).keyboardShortcut(.defaultAction)
            }
        }
    }
}

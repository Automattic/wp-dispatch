import AppKit
import Foundation
import Network

/// WordPress.com sign-in with the implicit grant: no client secret, same as Studio and the
/// WordPress.com desktop app. The token comes back in the URL *fragment*, which browsers never
/// send to a server, so the callback serves a tiny page that forwards it to `/token`.
///
/// Custom schemes (myapp://) only work for WordPress.com's own apps — they're hardcoded in
/// wpcom's `OAuth2::CUSTOM_PROTOCOLS` — so this listens on localhost instead.
@MainActor
final class OAuth {
    /// Shaun's WordPress.com app (developer.wordpress.com/apps). Client IDs aren't secret and the
    /// implicit grant needs nothing else, so it ships in the app. Swap for an Automattic-owned app
    /// before wide distribution.
    nonisolated static let clientID = "151672"
    /// The app's registered redirect URL. WordPress.com accepts any redirect that starts with it
    /// on the same host, so each sign-in can use whatever free port macOS hands out.
    static let registeredRedirect = "http://localhost"

    struct Token { let value: String; let expires: Date? }

    private var listener: NWListener?
    private var abandon: (() -> Void)?

    /// `open` shows the approval page; tests pass their own to drive the listener without a browser.
    func authorize(clientID: String = OAuth.clientID,
                   open: @escaping (URL) -> Void = { NSWorkspace.shared.open($0) }) async throws -> Token {
        // A second Connect click replaces an abandoned attempt.
        abandon?()
        let state = UUID().uuidString
        let redirect = Self.registeredRedirect
        let icon = Self.iconDataURL()

        // Port 0: macOS picks a free ephemeral port, so nothing else can be sitting on it.
        // Loopback only, so nothing on the network can reach the listener.
        let params = NWParameters.tcp
        params.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)
        let listener = try NWListener(using: params)
        self.listener = listener

        return try await withCheckedThrowingContinuation { cont in
            let attempt = Attempt(listener: listener, cont: cont)
            // The listener and its connections run on the main queue, so their handlers are on the
            // main actor already; `assumeIsolated` says so to the compiler (and traps if it's wrong).
            @Sendable func finish(_ result: Result<Token, Error>) {
                MainActor.assumeIsolated { attempt.finish(result) }
            }
            abandon = { finish(.failure(OAuthError.denied("Sign-in was restarted."))) }
            // Don't leave a listener open for good if the browser tab is abandoned.
            DispatchQueue.main.asyncAfter(deadline: .now() + 600) {
                finish(.failure(OAuthError.denied("Sign-in timed out. Click Connect to try again.")))
            }

            listener.newConnectionHandler = { conn in
                conn.start(queue: .main)
                conn.receive(minimumIncompleteLength: 1, maximumLength: 16_384) { data, _, _, _ in
                    let request = data.flatMap { String(data: $0, encoding: .utf8) } ?? ""
                    // First line looks like: GET /token?access_token=…&state=… HTTP/1.1
                    let path = request.split(separator: " ").dropFirst().first.map(String.init) ?? ""
                    let items = URLComponents(string: "http://localhost\(path)")?.queryItems ?? []
                    func value(_ name: String) -> String? { items.first { $0.name == name }?.value }
                    func reply(_ body: String) {
                        conn.send(content: Self.http(body, icon: icon), completion: .contentProcessed { _ in conn.cancel() })
                    }

                    // Only a reply carrying this attempt's state can finish it. Anything else (another
                    // page on this Mac poking at the port) gets an error page and is otherwise ignored.
                    let ours = value("state") == state
                    if path.hasPrefix("/callback") {
                        // Denied requests come back as a query; approvals as a fragment.
                        if let error = value("error") {
                            let why = value("error_description") ?? error
                            reply(Self.failed(why))
                            if ours { finish(.failure(OAuthError.denied(why))) }
                        } else {
                            reply(Self.bridge)
                        }
                    } else if path.hasPrefix("/token") {
                        if ours, let token = value("access_token") {
                            reply(Self.message("Dispatch is connected",
                                               "Your notifications and Reader are waiting in the menu bar. You can close this tab."))
                            let expires = value("expires_in").flatMap(Double.init).map { Date.now.addingTimeInterval($0) }
                            finish(.success(Token(value: token, expires: expires)))
                        } else {
                            let why = value("error_description") ?? value("error") ?? "Missing token or state mismatch."
                            reply(Self.failed(why))
                            if ours { finish(.failure(OAuthError.denied(why))) }
                        }
                    } else {
                        reply(Self.message("Nothing here", "This address is only used while Dispatch signs in."))
                    }
                }
            }
            listener.stateUpdateHandler = { s in
                switch s {
                case .ready:
                    guard let port = listener.port?.rawValue else { return }
                    var c = URLComponents(string: "https://public-api.wordpress.com/oauth2/authorize")!
                    c.queryItems = [
                        .init(name: "client_id", value: clientID),
                        .init(name: "redirect_uri", value: "\(redirect):\(port)/callback"),
                        .init(name: "response_type", value: "token"),
                        .init(name: "scope", value: "global"),
                        .init(name: "state", value: state),
                    ]
                    open(c.url!)
                case .failed(let e):
                    finish(.failure(e))
                default: break
                }
            }
            listener.start(queue: .main)
        }
    }

    /// One sign-in attempt: finishes once, however many ways it's told to (token, error, timeout,
    /// restart). A main-actor class, so the network handlers can share it safely.
    @MainActor private final class Attempt {
        private let listener: NWListener
        private let cont: CheckedContinuation<Token, Error>
        private var finished = false

        init(listener: NWListener, cont: CheckedContinuation<Token, Error>) {
            self.listener = listener
            self.cont = cont
        }

        func finish(_ result: Result<Token, Error>) {
            guard !finished else { return }
            finished = true
            listener.cancel()
            cont.resume(with: result)
        }
    }

    /// Reads `#access_token=…` and hands it to the app's listener as a query string. It wipes the
    /// fragment from the address bar and the back list first, then fetches `/token` in the
    /// background and shows its page here, so the token never sits in a visible URL.
    nonisolated private static let bridge = """
        <h1>Connecting…</h1>
        <script>
          const p = new URLSearchParams(location.hash.slice(1));
          history.replaceState(null, '', location.pathname);
          const show = (html) => {
            const page = new DOMParser().parseFromString(html, 'text/html');
            document.body.replaceWith(page.body);
          };
          const failed = '<h1>Couldn’t connect</h1><p>Dispatch stopped waiting for this sign-in. Click Connect in the menu bar to try again.</p>';
          if (p.get('access_token') || p.get('error')) {
            fetch('/token?' + p.toString(), { cache: 'no-store' })
              .then((r) => r.text()).then(show)
              .catch(() => { document.body.innerHTML = failed; });
          } else {
            document.body.innerHTML = '<h1>Couldn’t connect</h1><p>WordPress.com didn’t send back a sign-in. Click Connect in the menu bar to try again.</p>';
          }
        </script>
        """

    /// Escaped: `detail` can be text from the request, which anything on this Mac could send.
    nonisolated private static func message(_ title: String, _ detail: String) -> String {
        "<h1>\(ReaderPage.escape(title))</h1><p>\(ReaderPage.escape(detail))</p>"
    }

    /// A failed or cancelled sign-in: WordPress.com's reason, then how to try again.
    nonisolated private static func failed(_ why: String) -> String {
        message("Couldn’t connect", why) + "<p>Click Connect in the menu bar to try again.</p>"
    }

    /// The app icon as a data URL, so the pages need no second request (the listener closes as
    /// soon as sign-in finishes).
    private static func iconDataURL() -> String {
        let size = NSSize(width: 160, height: 160)
        let image = NSImage(size: size, flipped: false) { rect in
            NSApplication.shared.applicationIconImage?.draw(in: rect) // `NSApp` is nil in tests
            return true
        }
        guard let tiff = image.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff),
              let png = rep.representation(using: .png, properties: [:]) else { return "" }
        return "data:image/png;base64," + png.base64EncodedString()
    }

    /// The pages look like dispatchapp.space.fast: system font, the app icon, light and dark.
    nonisolated private static func http(_ body: String, icon: String) -> Data {
        let html = """
            <!doctype html><html lang="en"><head><meta charset="utf-8">
            <meta name="viewport" content="width=device-width, initial-scale=1">
            <meta name="referrer" content="no-referrer">
            <title>Dispatch</title>
            <style>
              :root { --bg: #fbfaf8; --text: #1d1d1f; --muted: #6e6e73; color-scheme: light dark; }
              @media (prefers-color-scheme: dark) { :root { --bg: #141416; --text: #f2f2f4; --muted: #9a9aa2; } }
              html, body { height: 100%; }
              body { margin: 0; display: flex; flex-direction: column; align-items: center; justify-content: center;
                     padding: 24px; box-sizing: border-box; text-align: center; background: var(--bg); color: var(--text);
                     font: 17px/1.5 -apple-system, BlinkMacSystemFont, "SF Pro Text", "Helvetica Neue", sans-serif;
                     -webkit-font-smoothing: antialiased; }
              body::before { content: ""; width: 80px; height: 80px; margin-bottom: 20px;
                             background: url("\(icon)") center / contain no-repeat; }
              h1 { margin: 0; font-size: 28px; line-height: 1.15; letter-spacing: -0.02em; font-weight: 700; }
              p { margin: 10px 0 0; color: var(--muted); }
              p + p { margin-top: 4px; }
            </style></head><body>\(body)</body></html>
            """
        return Data("HTTP/1.1 200 OK\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: \(html.utf8.count)\r\nCache-Control: no-store\r\nReferrer-Policy: no-referrer\r\nConnection: close\r\n\r\n\(html)".utf8)
    }
}

enum OAuthError: LocalizedError {
    case denied(String)
    var errorDescription: String? {
        switch self { case .denied(let m): return m }
    }
}

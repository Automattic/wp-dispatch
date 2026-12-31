import CryptoKit
import Foundation

/// Anonymous usage counts: which parts of Dispatch get used, and which versions are out there.
///
/// - Each event is a name and at most one label, both from fixed lists (`Event`, the same list as the
///   counter's `counter/events.json`). No free text, account, or anything from WordPress.com.
/// - Counts are added up in memory and sent as one batch about a minute after launch, then every
///   10 minutes when there's something to send, and once at quit. A failed send is dropped.
/// - The batch carries a SHA-256 of a random install ID (made here, kept in UserDefaults, replaced at
///   sign-out), the app version and the macOS major version. The counter hashes it again before storing it.
/// - Settings → General → Share anonymous usage counts turns it off: the queue empties and nothing more goes.
/// - Never in demo mode, staged runs (`DISPATCH_*`) or tests. `DISPATCH_USAGE_DEBUG=1` prints each
///   batch instead of sending it.
/// - Sent only when Info.plist names the counter (`DispatchUsageCountsURL`); until then batches are dropped.
///
/// What's sent and why: docs/usage-counts.md.
@MainActor
final class Telemetry {
    static let shared = Telemetry(environment: ProcessInfo.processInfo.environment)

    /// Where batches go: `DispatchUsageCountsURL` in Info.plist. Not set until the counter is deployed and
    /// its Space is ours (docs/usage-counts.md, "Turning it on"): until then nothing is sent, nothing is
    /// shown, and `DISPATCH_USAGE_DEBUG=1` still prints each batch.
    nonisolated static let endpoint: URL? = endpoint(from: Bundle.main.infoDictionary)

    nonisolated static func endpoint(from info: [String: Any]?) -> URL? {
        guard let s = info?["DispatchUsageCountsURL"] as? String, let url = URL(string: s),
              url.scheme == "https", url.host != nil else { return nil }
        return url
    }
    /// What's sent and how to turn it off, on the website. Settings links here.
    static let privacyPage = URL(string: "https://dispatchapp.space.fast/#privacy")!

    // MARK: The events

    enum Event: String, CaseIterable {
        case appOpened = "app_opened"
        case appActive = "app_active"
        case panelShown = "panel_shown"
        case sectionViewed = "section_viewed"
        case postOpened = "post_opened"
        case sitePreviewed = "site_previewed"
        case postLiked = "post_liked"
        case postSaved = "post_saved"
        case reminderSet = "reminder_set"
        case commentSent = "comment_sent"
        case siteFollowed = "site_followed"
        case siteUnfollowed = "site_unfollowed"
        case windowDetached = "window_detached"
        case windowAttached = "window_attached"
        case settingChanged = "setting_changed"
        case feedbackSent = "feedback_sent"
        case signedIn = "signed_in"
        case signedOut = "signed_out"

        /// The labels each event may carry. Empty: the event has none.
        var labels: [String] {
            let places = ["notifications", "reader", "browse", "saved", "later"]
            let from = ["browse", "site_page", "following_list"]
            switch self {
            case .panelShown: return ["menubar", "window"]
            case .sectionViewed: return places
            case .postOpened: return places + ["banner"]
            case .reminderSet: return ["in_1_hour", "in_3_hours", "this_evening", "tomorrow_morning", "next_week"]
            case .commentSent: return ["reader", "banner"]
            case .siteFollowed, .siteUnfollowed: return from
            case .settingChanged: return Self.settingLabels
            case .feedbackSent: return ["bug", "idea"]
            default: return []
            }
        }

        static let settingLabels: [String] = {
            func onOff(_ s: String) -> [String] { ["\(s).on", "\(s).off"] }
            return onOff("open_at_login") + onOff("open_as_window") + onOff("show_in_dock")
                + ["menu_bar_count.all", "menu_bar_count.conversations", "menu_bar_count.none"]
                + ["comments_place.below", "comments_place.right"]
                + ["subs_style.list", "subs_style.sites", "subs_style.palette"]
                + ["mention", "comment", "like", "follow"].flatMap { onOff("alert.\($0)") }
        }()

        func allows(_ label: String?) -> Bool {
            labels.isEmpty ? label == nil : label.map(labels.contains) ?? false
        }
    }

    /// One batch, as it goes to the counter.
    struct Batch: Codable, Equatable {
        struct Entry: Codable, Equatable {
            let name: String
            let label: String?
            let n: Int
        }
        let install: String
        let app: String
        let os: Int
        let events: [Entry]
    }

    // MARK: State

    /// Off in demo mode, staged runs and tests. `debug` only changes where a batch goes (the console,
    /// not the network): it never turns counting on where it's off.
    let isAllowed: Bool
    let debug: Bool
    private let defaults: UserDefaults
    /// Stands in for the network in tests.
    var send: @Sendable (Batch) async -> Void
    private let now: () -> Date

    private struct Key: Hashable { let event: Event; let label: String? }
    private var counts: [Key: Int] = [:]
    private var lastPanelShown: Date?
    /// Which sign-in an action started under. A like or comment that finishes after a sign-out isn't
    /// counted under the next install ID.
    private(set) var session = 0
    private var timer: Timer?
    /// Batches on their way: cancelled when sharing is turned off or the install ID changes.
    private var inFlight: [UUID: Task<Void, Never>] = [:]

    static let enabledKey = "shareUsageCounts"
    static let installKey = "usageInstallID"
    static let activeDayKey = "usageActiveDay"
    static let maxPerEntry = 500
    static let maxEntries = 50

    /// `allowed` overrides the environment check, only so tests can exercise the counting itself.
    init(environment: [String: String], defaults: UserDefaults = .standard, now: @escaping () -> Date = Date.init,
         send: (@Sendable (Batch) async -> Void)? = nil, allowed: Bool? = nil) {
        isAllowed = allowed ?? (Self.allowed(environment) && !Self.isTesting(environment))
        debug = environment["DISPATCH_USAGE_DEBUG"] == "1"
        self.defaults = defaults
        self.now = now
        self.send = send ?? { await Telemetry.post($0) }
        defaults.register(defaults: [Self.enabledKey: true])
    }

    /// False in demo mode and in any staged run (a `DISPATCH_*` variable other than the debug one: the
    /// drift check, screenshots, feedback tests). XCTest is checked apart, in `isTesting`, so tests can
    /// check this on its own.
    nonisolated static func allowed(_ environment: [String: String], demo: Bool = Demo.isOn) -> Bool {
        let staged = environment.keys.contains { $0.hasPrefix("DISPATCH_") && $0 != "DISPATCH_USAGE_DEBUG" }
        return !staged && !demo
    }

    /// True under XCTest.
    nonisolated static func isTesting(_ environment: [String: String], xctestLoaded: Bool = NSClassFromString("XCTestCase") != nil) -> Bool {
        environment["XCTestConfigurationFilePath"] != nil || environment["XCTestSessionIdentifier"] != nil
            || environment["XCTestBundlePath"] != nil || xctestLoaded
    }

    /// Settings → General → Share anonymous usage counts. Turning it off drops what's waiting,
    /// cancels a send on its way, and sends nothing, not even that it was turned off.
    var isEnabled: Bool {
        get { defaults.bool(forKey: Self.enabledKey) }
        set {
            defaults.set(newValue, forKey: Self.enabledKey)
            if !newValue { drop() }
        }
    }

    private var isOn: Bool { isAllowed && isEnabled }

    // MARK: Counting

    /// Adds one to an event. Anything not on the list is dropped. `session`: the `session` the action
    /// started under, for one that waited on WordPress.com; it isn't counted if a sign-out came between.
    func count(_ event: Event, _ label: String? = nil, session started: Int? = nil) {
        guard isOn, event.allows(label), started.map({ $0 == session }) ?? true else { return }
        if event == .panelShown {
            // At most once every 30 minutes: the panel comes and goes all day.
            if let last = lastPanelShown, now().timeIntervalSince(last) < 30 * 60 { return }
            lastPanelShown = now()
        }
        let key = Key(event: event, label: label)
        guard counts[key] != nil || counts.count < Self.maxEntries else { return }
        counts[key] = min((counts[key] ?? 0) + 1, Self.maxPerEntry)
    }

    /// A setting changed in Settings, as `name.value` (`show_in_dock.on`).
    func setting(_ name: String, _ value: String) { count(.settingChanged, "\(name).\(value)") }
    func setting(_ name: String, _ on: Bool) { setting(name, on ? "on" : "off") }

    /// What's waiting to go, for tests.
    var pending: [String: Int] {
        Dictionary(uniqueKeysWithValues: counts.map { ($0.key.event.rawValue + ($0.key.label.map { "/\($0)" } ?? ""), $0.value) })
    }

    // MARK: The install ID

    /// The random ID, made the first time there's something to send.
    private func installID() -> String {
        if let id = defaults.string(forKey: Self.installKey) { return id }
        let id = UUID().uuidString
        defaults.set(id, forKey: Self.installKey)
        return id
    }

    /// What the batch carries: a hash of the ID, never the ID itself.
    static func hashed(_ id: String) -> String {
        SHA256.hash(data: Data("dispatch-usage:\(id)".utf8)).map { String(format: "%02x", $0) }.joined()
    }

    /// An expired sign-in: this install's counts so far are dropped, anything on its way is cancelled,
    /// and the next batch gets a new ID. Two accounts never share one.
    func newInstallID() {
        drop()
        rotate()
    }

    /// A finished sign-out: what was waiting is dropped, `signed_out` goes alone under the old ID (and
    /// turning sharing off still cancels it), then the next batch gets a new ID.
    @discardableResult
    func signedOut() -> Task<Void, Never>? {
        drop()
        count(.signedOut)
        let task = flush()
        rotate()
        return task
    }

    private func rotate() {
        defaults.removeObject(forKey: Self.installKey)
        defaults.removeObject(forKey: Self.activeDayKey)
        session += 1
    }

    private func drop() {
        counts = [:]
        inFlight.values.forEach { $0.cancel() }
        inFlight = [:]
    }

    // MARK: Sending

    /// At launch: counts the launch, then sends every 10 minutes.
    func start() {
        guard isAllowed else { return }
        count(.appOpened)
        markActive()
        timer?.invalidate()
        // The first batch about a minute in, then every 10 minutes.
        DispatchQueue.main.asyncAfter(deadline: .now() + 60) { [weak self] in self?.flush() }
        timer = Timer.scheduledTimer(withTimeInterval: 600, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { _ = self?.tick() }
        }
    }

    @discardableResult
    func tick() -> Task<Void, Never>? {
        markActive()
        return flush()
    }

    /// Once a day per install while it runs, so a copy left open for weeks still shows as active.
    /// Kept in UserDefaults, so relaunching doesn't count it again; a new install ID starts over.
    private func markActive() {
        let day = Self.day(now())
        guard isOn, defaults.string(forKey: Self.activeDayKey) != day else { return }
        defaults.set(day, forKey: Self.activeDayKey)
        count(.appActive)
    }

    static func day(_ date: Date) -> String {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC")!
        let c = cal.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }

    /// The batch for what's waiting, or nil when there's nothing (or it's off).
    func takeBatch() -> Batch? {
        guard isOn, !counts.isEmpty else { return nil }
        let entries = counts.map { Batch.Entry(name: $0.key.event.rawValue, label: $0.key.label, n: $0.value) }
            .sorted { ($0.name, $0.label ?? "") < ($1.name, $1.label ?? "") }
        counts = [:]
        return Batch(install: Self.hashed(installID()), app: Self.appVersion, os: Self.macOSMajor, events: entries)
    }

    /// Sends what's waiting, off the main thread. Never retried, never shown. Turning sharing off or a
    /// new install ID cancels it.
    @discardableResult
    func flush() -> Task<Void, Never>? {
        guard let batch = takeBatch() else { return nil }
        if debug {
            let data = (try? JSONEncoder.sorted.encode(batch)) ?? Data()
            FileHandle.standardError.write(Data("Dispatch usage counts (not sent): ".utf8) + data + Data("\n".utf8))
            return nil
        }
        let send = self.send
        let id = UUID()
        // Detached, so it never waits on the main thread (flushAtQuit blocks it for up to 2 seconds).
        let task = Task.detached {
            guard !Task.isCancelled else { return }
            await send(batch)
        }
        inFlight[id] = task
        Task { [weak self] in
            await task.value
            self?.inFlight[id] = nil
        }
        return task
    }

    /// At quit: one last batch, waiting at most 2 seconds.
    func flushAtQuit() {
        guard let task = flush() else { return }
        let done = DispatchSemaphore(value: 0)
        Task.detached { await task.value; done.signal() }
        _ = done.wait(timeout: .now() + 2)
    }

    nonisolated static func post(_ batch: Batch) async {
        guard let endpoint else { return }
        var request = URLRequest(url: endpoint, timeoutInterval: 10)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try? JSONEncoder.sorted.encode(batch)
        // The answer doesn't matter: a lost batch is a lost count, nothing more.
        _ = try? await URLSession.shared.data(for: request)
    }

    static let appVersion = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.0.0"
    static let macOSMajor = ProcessInfo.processInfo.operatingSystemVersion.majorVersion
}

extension JSONEncoder {
    static var sorted: JSONEncoder {
        let e = JSONEncoder()
        e.outputFormatting = [.sortedKeys]
        return e
    }
}

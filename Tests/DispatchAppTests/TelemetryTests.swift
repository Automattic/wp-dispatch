import XCTest
@testable import DispatchApp

/// Anonymous usage counts: what's sent, when nothing is, and that the app's list is the counter's.
@MainActor
final class TelemetryTests: XCTestCase {
    /// Records every batch "sent".
    final class Sent: @unchecked Sendable {
        private let lock = NSLock()
        private var list: [Telemetry.Batch] = []
        var batches: [Telemetry.Batch] { lock.withLock { list } }
        func add(_ b: Telemetry.Batch) { lock.withLock { list.append(b) } }
    }

    private var defaults: UserDefaults!
    private var suite = ""

    override func setUp() {
        suite = "TelemetryTests-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suite)
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suite)
    }

    /// A Telemetry that's allowed to count (as the real app is), sending into `sent`.
    private func make(_ sent: Sent, now: @escaping () -> Date = Date.init, env: [String: String] = [:],
                      allowed: Bool? = true) -> Telemetry {
        Telemetry(environment: env, defaults: defaults, now: now, send: { sent.add($0) }, allowed: allowed)
    }

    // MARK: Never in demo mode, staged runs or tests

    func testTestsAreNeverAllowed() {
        // Under XCTest, whatever the environment says.
        XCTAssertTrue(Telemetry.isTesting([:]))
        XCTAssertFalse(Telemetry.shared.isAllowed)
        XCTAssertFalse(Telemetry(environment: [:], defaults: defaults).isAllowed)
    }

    /// The environment checks on their own, without XCTest's own check standing in for them.
    func testEnvironmentChecksApartFromXCTest() {
        // A normal run: allowed, and not a test.
        XCTAssertTrue(Telemetry.allowed([:], demo: false))
        XCTAssertTrue(Telemetry.allowed(["HOME": "/Users/x", "DISPATCH_USAGE_DEBUG": "1"], demo: false))
        XCTAssertFalse(Telemetry.isTesting([:], xctestLoaded: false))
        // Staged runs, demo mode, and each of them with debug on.
        for key in ["DISPATCH_DEMO", "DISPATCH_RENDER", "DISPATCH_SCENE", "DISPATCH_SCREENSHOTS", "DISPATCH_FEEDBACK_TEST"] {
            XCTAssertFalse(Telemetry.allowed([key: "1"], demo: false), key)
            XCTAssertFalse(Telemetry.allowed([key: "1", "DISPATCH_USAGE_DEBUG": "1"], demo: false), key)
        }
        XCTAssertFalse(Telemetry.allowed([:], demo: true))
        XCTAssertFalse(Telemetry.allowed(["DISPATCH_USAGE_DEBUG": "1"], demo: true))
        // XCTest, by any of its signs.
        for key in ["XCTestConfigurationFilePath", "XCTestSessionIdentifier", "XCTestBundlePath"] {
            XCTAssertTrue(Telemetry.isTesting([key: "x"], xctestLoaded: false), key)
        }
        XCTAssertTrue(Telemetry.isTesting([:], xctestLoaded: true))
    }

    /// Nothing goes on the network until Info.plist names the counter.
    func testNoEndpointUntilInfoPlistNamesIt() {
        XCTAssertNil(Telemetry.endpoint(from: nil))
        XCTAssertNil(Telemetry.endpoint(from: [:]))
        XCTAssertNil(Telemetry.endpoint(from: ["DispatchUsageCountsURL": ""]))
        XCTAssertNil(Telemetry.endpoint(from: ["DispatchUsageCountsURL": "http://dispatch-counts.space.fast/api/events"]))
        XCTAssertEqual(Telemetry.endpoint(from: ["DispatchUsageCountsURL": "https://dispatch-counts.space.fast/api/events"]),
                       URL(string: "https://dispatch-counts.space.fast/api/events"))
        // The app's own Info.plist doesn't name it yet.
        let plist = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Info.plist")
        let info = NSDictionary(contentsOf: plist) as? [String: Any]
        XCTAssertNotNil(info)
        XCTAssertNil(Telemetry.endpoint(from: info), "Info.plist names the counter: remove this check only at step 4 of Turning it on (docs/usage-counts.md)")
    }

    func testStagedRunsAreNeverAllowed() {
        for key in ["DISPATCH_DEMO", "DISPATCH_RENDER", "DISPATCH_SCENE", "DISPATCH_SCREENSHOTS", "DISPATCH_FEEDBACK_TEST"] {
            let sent = Sent()
            let t = Telemetry(environment: [key: "1"], defaults: defaults, send: { sent.add($0) })
            XCTAssertFalse(t.isAllowed, key)
            t.start()
            t.count(.appOpened)
            XCTAssertNil(t.takeBatch(), key)
            t.flush()
            XCTAssertTrue(sent.batches.isEmpty, key)
            XCTAssertNil(defaults.string(forKey: Telemetry.installKey), "no install ID is made in \(key)")
        }
    }

    func testDebugNeverTurnsCountingOn() async {
        let sent = Sent()
        // Debug with the drift check, or under tests: nothing counted, no ID, nothing sent or printed.
        for env in [["DISPATCH_USAGE_DEBUG": "1"], ["DISPATCH_USAGE_DEBUG": "1", "DISPATCH_DEMO": "x"]] {
            let t = Telemetry(environment: env, defaults: defaults, send: { sent.add($0) })
            XCTAssertTrue(t.debug)
            XCTAssertFalse(t.isAllowed)
            t.start()
            t.count(.appOpened)
            XCTAssertTrue(t.pending.isEmpty)
            XCTAssertNil(t.flush())
        }
        try? await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertTrue(sent.batches.isEmpty)
        XCTAssertNil(defaults.string(forKey: Telemetry.installKey))
    }

    // MARK: Only fixed names and labels

    func testUnknownLabelsAreDropped() {
        let t = make(Sent())
        t.count(.sectionViewed, "settings")
        t.count(.appOpened, "extra")
        t.count(.postOpened, nil)
        t.count(.reminderSet, "in 1 hour")
        t.setting("show_in_dock", "maybe")
        XCTAssertTrue(t.pending.isEmpty)
        t.count(.sectionViewed, "browse")
        t.count(.appOpened)
        t.setting("show_in_dock", true)
        XCTAssertEqual(t.pending, ["section_viewed/browse": 1, "app_opened": 1, "setting_changed/show_in_dock.on": 1])
    }

    func testEventsMatchTheCounter() throws {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("counter/events.json")
        let list = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: [String]]
        let app = Dictionary(uniqueKeysWithValues: Telemetry.Event.allCases.map { ($0.rawValue, $0.labels) })
        XCTAssertEqual(list, app)
    }

    func testReminderChoicesAreOnTheList() {
        // Every Remind Me time, at any hour, is one of reminder_set's labels.
        let cal = Calendar.current
        for hour in [8, 20] {
            let at = cal.date(bySettingHour: hour, minute: 0, second: 0, of: .now)!
            for choice in Reminders.choices(from: at) {
                XCTAssertTrue(Telemetry.Event.reminderSet.allows(choice.usageLabel), choice.title)
            }
        }
    }

    func testSettingsLabelsCoverEveryChoice() {
        let labels = Telemetry.Event.settingLabels
        for v in PanelController.MenuBarCount.allCases { XCTAssertTrue(labels.contains("menu_bar_count.\(v.rawValue)")) }
        for v in PanelController.CommentsPlace.allCases { XCTAssertTrue(labels.contains("comments_place.\(v.rawValue)")) }
        for v in PanelController.SubsStyle.allCases { XCTAssertTrue(labels.contains("subs_style.\(v.rawValue)")) }
        for k in Alerts.Kind.allCases { XCTAssertTrue(labels.contains("alert.\(k.rawValue).on")) }
    }

    // MARK: The batch

    func testBatchCarriesOnlyTheAllowedFields() throws {
        let t = make(Sent())
        t.count(.sectionViewed, "browse")
        t.count(.sectionViewed, "browse")
        t.count(.postLiked)
        let batch = try XCTUnwrap(t.takeBatch())
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder.sorted.encode(batch)) as? [String: Any])
        XCTAssertEqual(Set(json.keys), ["install", "app", "os", "events"])
        XCTAssertEqual(batch.events, [.init(name: "post_liked", label: nil, n: 1), .init(name: "section_viewed", label: "browse", n: 2)])
        for e in try XCTUnwrap(json["events"] as? [[String: Any]]) {
            XCTAssertTrue(Set(e.keys).isSubset(of: ["name", "label", "n"]))
        }
        // The hash of the install ID, never the ID.
        let id = try XCTUnwrap(defaults.string(forKey: Telemetry.installKey))
        XCTAssertNotEqual(batch.install, id)
        XCTAssertEqual(batch.install, Telemetry.hashed(id))
        XCTAssertEqual(batch.install.count, 64)
        XCTAssertEqual(batch.os, ProcessInfo.processInfo.operatingSystemVersion.majorVersion)
        // Taken: nothing left to send.
        XCTAssertNil(t.takeBatch())
    }

    func testCountsAreCapped() {
        let t = make(Sent())
        for _ in 0..<600 { t.count(.postOpened, "reader") }
        XCTAssertEqual(t.pending["post_opened/reader"], Telemetry.maxPerEntry)
    }

    func testFlushSends() async {
        let sent = Sent()
        let t = make(sent)
        t.count(.appOpened)
        await t.flush()?.value
        XCTAssertEqual(sent.batches.count, 1)
        XCTAssertNil(t.flush(), "nothing waiting, nothing sent")
    }

    func testPanelShownAtMostEvery30Minutes() {
        var clock = Date(timeIntervalSince1970: 1_800_000_000)
        let t = make(Sent(), now: { clock })
        t.count(.panelShown, "menubar")
        clock += 29 * 60
        t.count(.panelShown, "menubar")
        t.count(.panelShown, "window")
        XCTAssertEqual(t.pending, ["panel_shown/menubar": 1])
        clock += 2 * 60
        t.count(.panelShown, "window")
        XCTAssertEqual(t.pending, ["panel_shown/menubar": 1, "panel_shown/window": 1])
    }

    func testActiveOncePerDayPerInstall() async {
        var clock = Date(timeIntervalSince1970: 1_800_000_000)
        let sent = Sent()
        let t = make(sent, now: { clock })
        t.start()
        XCTAssertEqual(t.pending, ["app_opened": 1, "app_active": 1])
        await t.flush()?.value
        clock += 3600
        XCTAssertNil(t.tick(), "same day: nothing new to send")
        // A relaunch the same day doesn't count it again.
        let relaunched = make(sent, now: { clock })
        relaunched.start()
        XCTAssertEqual(relaunched.pending, ["app_opened": 1])
        _ = relaunched.takeBatch()
        clock += 86400
        await t.tick()?.value
        XCTAssertEqual(sent.batches.map { $0.events.map(\.name) }, [["app_active", "app_opened"], ["app_active"]])
        // A new install ID counts its first day.
        t.newInstallID()
        t.tick()
        XCTAssertEqual(t.pending, [:], "tick sent it")
    }

    func testActiveIsntMarkedWhileOff() {
        let t = make(Sent())
        t.isEnabled = false
        t.start()
        t.isEnabled = true
        t.tick()
        XCTAssertNotNil(defaults.string(forKey: Telemetry.activeDayKey), "counted once it was turned on")
    }

    // MARK: Turning it off

    func testOnByDefault() {
        XCTAssertTrue(make(Sent()).isEnabled)
    }

    func testTurningItOffDropsAndSendsNothing() async {
        let sent = Sent()
        let t = make(sent)
        t.count(.appOpened)
        t.isEnabled = false
        XCTAssertTrue(t.pending.isEmpty)
        t.count(.sectionViewed, "reader")
        t.setting("show_in_dock", true)
        XCTAssertNil(t.flush())
        try? await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertTrue(sent.batches.isEmpty)
        XCTAssertFalse(defaults.bool(forKey: Telemetry.enabledKey))
    }

    func testTurningItOffCancelsASendOnItsWay() async {
        let started = expectation(description: "send started")
        let sent = Sent()
        let t = Telemetry(environment: [:], defaults: defaults, send: { batch in
            started.fulfill()
            try? await Task.sleep(nanoseconds: 300_000_000)
            if !Task.isCancelled { sent.add(batch) }
        }, allowed: true)
        t.count(.appOpened)
        let task = t.flush()
        await fulfillment(of: [started], timeout: 2)
        t.isEnabled = false
        await task?.value
        XCTAssertTrue(sent.batches.isEmpty)
    }

    // MARK: Signing out

    func testNewInstallIDDropsWhatsWaitingAndChangesTheID() throws {
        let t = make(Sent())
        t.count(.appOpened)
        let first = try XCTUnwrap(t.takeBatch()).install
        t.count(.sectionViewed, "reader")
        t.newInstallID()
        XCTAssertTrue(t.pending.isEmpty, "the old install's counts never go out under the new one")
        t.count(.signedIn)
        let second = try XCTUnwrap(t.takeBatch()).install
        XCTAssertNotEqual(first, second)
    }

    func testSignOutDropsWhatsWaitingAndSendsOnlySignedOut() async throws {
        let sent = Sent()
        let t = make(sent)
        t.count(.appOpened)
        _ = t.takeBatch() // makes the install ID
        let before = try XCTUnwrap(defaults.string(forKey: Telemetry.installKey))
        t.count(.sectionViewed, "reader")
        t.count(.postLiked)
        await t.signedOut()?.value
        XCTAssertEqual(sent.batches.map { $0.events.map(\.name) }, [["signed_out"]])
        XCTAssertEqual(sent.batches.first?.install, Telemetry.hashed(before))
        XCTAssertNil(defaults.string(forKey: Telemetry.installKey), "the next batch gets a new ID")
    }

    func testTurningItOffCancelsTheSignOutBatch() async {
        let started = expectation(description: "send started")
        let sent = Sent()
        let t = Telemetry(environment: [:], defaults: defaults, send: { batch in
            started.fulfill()
            try? await Task.sleep(nanoseconds: 300_000_000)
            if !Task.isCancelled { sent.add(batch) }
        }, allowed: true)
        let task = t.signedOut()
        await fulfillment(of: [started], timeout: 2)
        t.isEnabled = false
        await task?.value
        XCTAssertTrue(sent.batches.isEmpty)
    }

    func testAnActionFinishingAfterSignOutIsntCounted() {
        let t = make(Sent())
        let started = t.session
        t.signedOut()
        t.count(.postLiked, session: started)
        t.count(.commentSent, "reader", session: started)
        XCTAssertTrue(t.pending.isEmpty)
        t.count(.postLiked, session: t.session)
        XCTAssertEqual(t.pending, ["post_liked": 1])
    }

    func testNewInstallIDCancelsASendOnItsWay() async {
        let started = expectation(description: "send started")
        let sent = Sent()
        let t = Telemetry(environment: [:], defaults: defaults, send: { batch in
            started.fulfill()
            try? await Task.sleep(nanoseconds: 300_000_000)
            if !Task.isCancelled { sent.add(batch) }
        }, allowed: true)
        t.count(.appOpened)
        let task = t.flush()
        await fulfillment(of: [started], timeout: 2)
        t.newInstallID()
        await task?.value
        XCTAssertTrue(sent.batches.isEmpty)
    }
}

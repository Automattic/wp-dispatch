import Foundation

/// `~/Library/Application Support/Dispatch`, user-only (0700).
enum AppData {
    static let directory: URL = {
        if Demo.isOn { return Demo.directory }
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Dispatch", isDirectory: true)
        // Fails only when it already exists, or the disk refuses; then each file's own write fails
        // and is handled there.
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true,
                                                 attributes: [.posixPermissions: 0o700])
        return dir
    }()

    /// The app was "WP Notifications" (com.shaunandrews.wpnotifications), then com.shaunandrews.dispatch,
    /// before it was com.automattic.dispatch. Carries over the sign-in, stars/saves and settings once.
    /// Run before anything reads them.
    static func migrateFromOldName() {
        let fm = FileManager.default
        let support = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let old = support.appendingPathComponent("WPNotifications", isDirectory: true)
        let new = support.appendingPathComponent("Dispatch", isDirectory: true)
        if fm.fileExists(atPath: old.path), !fm.fileExists(atPath: new.path) {
            // If it can't move, the app starts fresh: signed out, nothing lost from the old folder.
            try? fm.moveItem(at: old, to: new)
        }
        let defaults = UserDefaults.standard
        if let oldDefaults = UserDefaults(suiteName: "com.shaunandrews.wpnotifications") {
            for key in ["section", "unreadOnly", "panelHeight", "windowFrame"]
            where defaults.object(forKey: key) == nil {
                if let value = oldDefaults.object(forKey: key) { defaults.set(value, forKey: key) }
            }
        }
        // The data folder is named for the app, so only the settings live under the old bundle ID.
        let oldID = "com.shaunandrews.dispatch"
        if Bundle.main.bundleIdentifier != oldID, let oldSettings = defaults.persistentDomain(forName: oldID) {
            for (key, value) in oldSettings where defaults.object(forKey: key) == nil { defaults.set(value, forKey: key) }
            defaults.removePersistentDomain(forName: oldID)
        }
    }
}

/// Saved login, stored as a user-only (0600) JSON file in Application Support.
/// Not the Keychain: ad-hoc signed rebuilds change the app's identity, which makes
/// the Keychain re-prompt for a password on every launch.
enum Credentials {
    static let file = AppData.directory.appendingPathComponent("credentials.json")

    private static func load(_ file: URL) -> [String: String] {
        guard let data = try? Data(contentsOf: file) else { return [:] }
        return (try? JSONDecoder().decode([String: String].self, from: data)) ?? [:]
    }

    static func get(_ key: String) -> String? { load(file)[key] }

    /// Saves a value; an empty or nil one is removed. If saving fails, the value is still in use for
    /// this session, and a token that didn't save only means signing in again at the next launch.
    static func set(_ key: String, _ value: String?) {
        guard let value, !value.isEmpty else {
            // Only leftovers and the optional expiry come here; sign-out uses `remove` and checks it.
            try? remove([key])
            return
        }
        var all = load(file)
        all[key] = value
        guard let data = try? JSONEncoder().encode(all), (try? data.write(to: file, options: .atomic)) != nil else { return }
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
    }

    /// Removes keys for good. Sign-out must not fail quietly, or the next launch would sign back in:
    /// if the file can't be rewritten without them it is deleted, and if that fails too, this throws.
    static func remove(_ keys: [String], from file: URL = file) throws {
        // Only a file that is surely not there counts as removed; `fileExists` also says no when it
        // can't look (a folder it may not read), and the token could still be on disk.
        do { _ = try FileManager.default.attributesOfItem(atPath: file.path) }
        catch CocoaError.fileReadNoSuchFile, CocoaError.fileNoSuchFile { return }
        var all = load(file)
        for key in keys { all[key] = nil }
        do {
            try JSONEncoder().encode(all).write(to: file, options: .atomic)
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        } catch {
            try FileManager.default.removeItem(at: file)
        }
    }
}

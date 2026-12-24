import AppKit

MainActor.assumeIsolated {
    // One Dispatch at a time: a second copy (opened again, or from another build) would put a second
    // icon in the menu bar. Hand over to the one that's running and quit. Screenshot runs
    // (DISPATCH_* set) are exempt; whoever starts one quits the running copy first.
    let staged = ProcessInfo.processInfo.environment.keys.contains { $0.hasPrefix("DISPATCH_") }
    let me = ProcessInfo.processInfo.processIdentifier
    if !staged, let id = Bundle.main.bundleIdentifier,
       let other = NSRunningApplication.runningApplications(withBundleIdentifier: id).first(where: { $0.processIdentifier != me }) {
        other.activate()
        exit(0)
    }
    let app = NSApplication.shared
    let delegate = AppDelegate()
    app.delegate = delegate
    app.setActivationPolicy(.accessory)
    app.run()
}

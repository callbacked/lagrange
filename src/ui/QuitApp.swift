import AppKit

/// Quits an app that can need more than one request. During a stream, Moonlight
/// takes the first one as "end the stream" and stays open.
@MainActor
func quitApp(bundleID: String, patience: Int = 6) async {
    func open() -> [NSRunningApplication] {
        NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).filter { !$0.isTerminated }
    }
    for _ in 0..<patience {
        let apps = open()
        if apps.isEmpty { return }
        apps.forEach { $0.terminate() }
        try? await Task.sleep(for: .seconds(1))
    }
    open().forEach { $0.forceTerminate() }
}

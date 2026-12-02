import AppKit

@main
struct DockLauncher {
    @MainActor
    static func main() async {
        let appURL = Bundle.main.bundleURL
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let instances = NSRunningApplication.runningApplications(withBundleIdentifier: "com.local.launchpad")
        if instances.contains(where: { !$0.isTerminated }) {
            DistributedNotificationCenter.default().postNotificationName(
                Notification.Name("com.local.launchpad.reopen"),
                object: "dock", userInfo: nil, deliverImmediately: true
            )
            return
        }

        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = false
        configuration.addsToRecentItems = false
        do {
            _ = try await NSWorkspace.shared.openApplication(at: appURL, configuration: configuration)
        } catch {
            NSLog("Unable to open Launchpad: %@", error.localizedDescription)
        }
    }
}

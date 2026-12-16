import AppKit
import SwiftUI

enum PermissionStatus: String {
    case allowed = "已授权"
    case denied = "未授权"
    case unknown = "待确认"

    init(preflight: Int32?) {
        switch preflight {
        case 0: self = .allowed
        case 1: self = .denied
        default: self = .unknown
        }
    }
}

enum LauncherPermission: String, CaseIterable {
    // Only preflight our own process. Never request access or probe protected files.
    func status() -> PermissionStatus {
        typealias Preflight = @convention(c) (CFString, CFDictionary?) -> Int32
        guard let handle = dlopen("/System/Library/PrivateFrameworks/TCC.framework/TCC", RTLD_LAZY | RTLD_LOCAL)
        else { return .unknown }
        defer { dlclose(handle) }
        let key = self == .manageApps ? "kTCCServiceSystemPolicyAppBundles" : "kTCCServiceSystemPolicyAllFiles"
        guard let function = dlsym(handle, "TCCAccessPreflight"),
              let service = dlsym(handle, key)?.load(as: Optional<Unmanaged<CFString>>.self)?.takeUnretainedValue()
        else { return .unknown }
        return PermissionStatus(preflight: unsafeBitCast(function, to: Preflight.self)(service, nil))
    }

    case manageApps = "Privacy_AppBundles"
    case protectedData = "Privacy_AllFiles"

    var location: String { "com.apple.settings.PrivacySecurity.extension?" + rawValue }

    func open() {
        NotificationCenter.default.post(name: .hideLaunchpad, object: nil)
        LauncherCommands.openSystemSettings(location)
    }

    static func denied(_ error: Error?) -> Bool {
        var current = error as NSError?
        for _ in 0..<5 {
            guard let issue = current else { break }
            switch issue.domain {
            case NSCocoaErrorDomain where [NSFileReadNoPermissionError, NSFileWriteNoPermissionError].contains(issue.code),
                 NSPOSIXErrorDomain where [Int(EACCES), Int(EPERM)].contains(issue.code),
                 NSOSStatusErrorDomain where [-54, -5000].contains(issue.code):
                return true
            default: current = issue.userInfo[NSUnderlyingErrorKey] as? NSError
            }
        }
        return false
    }
}

enum LauncherCommands {
    static let releases = URL(string: "https://github.com/shuwan9x/Launchpad/releases/latest")!
    static let help = URL(string: "https://github.com/shuwan9x/Launchpad#readme")!

    static let dialogDidEnd = Notification.Name("launchpadDialogDidEnd")
    private static var dialogDepth = 0

    static var hasModalDialog: Bool { dialogDepth > 0 || NSApp.modalWindow != nil }

    @discardableResult
    static func runDialog(_ alert: NSAlert) -> NSApplication.ModalResponse {
        performDialog { alert.runModal() }
    }

    @discardableResult
    static func runDialog(_ panel: NSSavePanel) -> NSApplication.ModalResponse {
        performDialog { panel.runModal() }
    }

    private static func performDialog(_ run: () -> NSApplication.ModalResponse) -> NSApplication.ModalResponse {
        dialogDepth += 1
        defer {
            dialogDepth -= 1
            if dialogDepth == 0 {
                NotificationCenter.default.post(name: dialogDidEnd, object: nil)
            }
        }
        return run()
    }

    static func reveal(_ url: URL) {
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    static func openSystemSettings(_ location: String) {
        if let url = URL(string: "x-apple.systempreferences:" + location) {
            NSWorkspace.shared.open(url)
        }
    }

    static func checkForUpdates() {
        Task { @MainActor in
            do {
                var request = URLRequest(url: releases, timeoutInterval: 12)
                request.httpMethod = "HEAD"
                let (_, response) = try await URLSession.shared.data(for: request)
                guard let result = response as? HTTPURLResponse,
                      (200..<300).contains(result.statusCode),
                      let url = result.url, url.host == "github.com",
                      url.path.hasPrefix("/shuwan9x/Launchpad/releases/tag/") else {
                    throw URLError(.badServerResponse)
                }
                let latest = url.lastPathComponent.trimmingCharacters(in: CharacterSet(charactersIn: "vV"))
                let installed = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
                let available = latest.compare(installed, options: .numeric) == .orderedDescending
                let alert = NSAlert()
                alert.messageText = available ? "发现新版本 \(latest)" : "当前已是最新版"
                alert.informativeText = "当前版本 \(installed)"
                alert.addButton(withTitle: "好")
                if available { alert.addButton(withTitle: "打开下载页面") }
                if LauncherCommands.runDialog(alert) == .alertSecondButtonReturn { NSWorkspace.shared.open(url) }
            } catch {
                let alert = NSAlert()
                alert.messageText = "无法检查更新"
                alert.informativeText = error.localizedDescription
                alert.addButton(withTitle: "好")
                alert.addButton(withTitle: "打开发布页")
                if LauncherCommands.runDialog(alert) == .alertSecondButtonReturn { NSWorkspace.shared.open(releases) }
            }
        }
    }

    static func relaunch() {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", """
            while kill -0 "$1" 2>/dev/null; do sleep 0.1; done
            exec /usr/bin/open "$2"
            """, "relaunch", String(ProcessInfo.processInfo.processIdentifier), Bundle.main.bundlePath]
        do {
            try process.run()
            NSApp.terminate(nil)
        } catch {
            showError(error)
        }
    }

    static func showError(_ error: Error) {
        LauncherCommands.runDialog(NSAlert(error: error))
    }

    static func runningInstance(_ app: AppItem) -> NSRunningApplication? {
        guard let path = app.path else { return nil }
        return NSWorkspace.shared.runningApplications.first {
            $0.processIdentifier != ProcessInfo.processInfo.processIdentifier
                && $0.bundleURL?.resolvingSymlinksInPath().path == URL(fileURLWithPath: path).resolvingSymlinksInPath().path
        }
    }

    static func forceQuit(_ app: AppItem) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "强制退出“\(app.name)”？"
        alert.informativeText = "该应用中尚未存储的更改可能丢失。"
        alert.addButton(withTitle: "取消")
        alert.addButton(withTitle: "强制退出").hasDestructiveAction = true
        guard LauncherCommands.runDialog(alert) == .alertSecondButtonReturn else { return }
        _ = runningInstance(app)?.forceTerminate()
    }
}

struct AppActionsMenu: View {
    let app: AppItem
    @ObservedObject var store: LaunchpadStore
    var folder: String? = nil
    var afterOpen: () -> Void = {}
    var afterRemoval: () -> Void = {}

    var body: some View {
        Button("打开") {
            AppLauncher.launch(app)
            afterOpen()
        }
        if let path = app.path {
            Button("在访达中显示") { LauncherCommands.reveal(URL(fileURLWithPath: path)) }
        }
        if LauncherCommands.runningInstance(app) != nil {
            Button("强制退出…") { LauncherCommands.forceQuit(app) }
        }
        Divider()
        Button("隐藏 App") {
            store.hideApp(app, in: folder)
            afterRemoval()
        }
        if let folder {
            Button("移出文件夹") {
                store.removeFromFolder(app.id, folderName: folder, fallback: app)
                afterRemoval()
            }
        }
        if AppUninstaller.applicationURL(for: app) != nil {
            Button("移到废纸篓…", role: .destructive) {
                var request = AppRemoval(app, folder: folder)
                request.confirming = true
                store.removal = request
            }
        }
    }
}

struct LauncherMenuAction: Identifiable {
    let title: String
    let run: () -> Void
    var id: String { title }
}

final class LauncherMenuItem: NSMenuItem {
    private let run: () -> Void

    init(_ command: LauncherMenuAction) {
        run = command.run
        super.init(title: command.title, action: #selector(invoke), keyEquivalent: "")
        target = self
    }

    required init(coder: NSCoder) { fatalError("LauncherMenuItem is created in code") }

    @objc private func invoke() { DispatchQueue.main.async(execute: run) }
}

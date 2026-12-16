import AppKit
import Carbon

struct FinderTrash {
    // Pass a file URL to Apple events as a typed URL, never interpolate the path.
    static let script = """
    on moveapp(targetFile)
        set theApp to targetFile as alias
        tell application "Finder"
            set movedApp to delete theApp
            return POSIX path of (movedApp as alias)
        end tell
    end moveapp
    """

    let source: URL
    let identity: AnyHashable

    init?(_ url: URL, applications: URL = URL(fileURLWithPath: "/Applications")) {
        guard url.deletingLastPathComponent().path == applications.path,
              url.pathExtension.lowercased() == "app",
              let id = Self.id(url) else { return nil }
        source = url
        identity = id
    }

    static func id(_ url: URL) -> AnyHashable? {
        guard let values = try? URL(fileURLWithPath: url.path).resourceValues(forKeys: [.fileResourceIdentifierKey, .isSymbolicLinkKey]),
              values.isSymbolicLink == false else { return nil }
        return values.fileResourceIdentifier as? AnyHashable
    }

    func verified(_ destination: URL, trash: URL) -> Bool {
        destination.deletingLastPathComponent().resolvingSymlinksInPath().path == trash.resolvingSymlinksInPath().path
            && !FileManager.default.fileExists(atPath: source.path)
            && Self.id(destination) == identity
    }

    var needsFinder: Bool {
        let attributes = try? FileManager.default.attributesOfItem(atPath: source.path)
        return (attributes?[.ownerAccountID] as? NSNumber)?.uint32Value == 0
    }

    func move(_ app: AppItem) -> Bool {
        func explain(_ message: String) -> Bool {
            let alert = NSAlert()
            alert.messageText = message
            alert.informativeText = "应用数据已保留。"
            alert.addButton(withTitle: "好")
            LauncherCommands.runDialog(alert)
            return false
        }
        guard LauncherCommands.runningInstance(app) == nil else {
            return explain("请先退出“\(app.name)”再删除")
        }
        guard Self.id(source) == identity, AppUninstaller.applicationURL(for: app) == source,
              let trash = try? FileManager.default.url(for: .trashDirectory, in: .userDomainMask,
                                                       appropriateFor: source, create: false),
              let program = NSAppleScript(source: Self.script) else {
            return explain("无法核对应用位置或访问废纸篓，请刷新后重试")
        }
        var problem: NSDictionary?
        let result = program.executeAppleEvent(Self.event(source), error: &problem)
        if let path = result.stringValue, problem == nil,
           verified(URL(fileURLWithPath: path), trash: trash) { return true }
        let code = problem?[NSAppleScript.errorNumber] as? Int
        if code == -128 { return false }
        NSLog("Finder recycle failed or unverified, Apple event code %d", code ?? 0)
        let alert = NSAlert()
        alert.messageText = "未能确认访达已移除“\(app.name)”"
        alert.informativeText = (problem?[NSAppleScript.errorMessage] as? String ?? "请检查访达和废纸篓。") + "\n应用数据已保留。"
        alert.addButton(withTitle: "好")
        if code == -1743 {
            alert.informativeText = "请在“自动化”中允许 Launchpad 控制访达，再重试。应用数据已保留。"
            alert.addButton(withTitle: "前往自动化设置")
        } else {
            alert.addButton(withTitle: "在访达中显示")
        }
        if LauncherCommands.runDialog(alert) == .alertSecondButtonReturn {
            if code == -1743 {
                LauncherCommands.openSystemSettings("com.apple.settings.PrivacySecurity.extension?Privacy_Automation")
            } else {
                LauncherCommands.reveal(source)
            }
        }
        return false
    }

    static func event(_ source: URL) -> NSAppleEventDescriptor {
        let event = NSAppleEventDescriptor(eventClass: AEEventClass(kASAppleScriptSuite),
            eventID: AEEventID(kASSubroutineEvent), targetDescriptor: nil,
            returnID: AEReturnID(kAutoGenerateReturnID), transactionID: AETransactionID(kAnyTransactionID))
        event.setParam(NSAppleEventDescriptor(string: "moveapp"), forKeyword: AEKeyword(keyASSubroutineName))
        let args = NSAppleEventDescriptor.list()
        args.insert(NSAppleEventDescriptor(fileURL: source), at: 1)
        event.setParam(args, forKeyword: AEKeyword(keyDirectObject))
        return event
    }
}

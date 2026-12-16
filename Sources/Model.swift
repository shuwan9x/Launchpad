import Foundation
import AppKit
import UniformTypeIdentifiers
import CoreServices

/// 应用信息模型
struct AppItem: Identifiable, Codable, Hashable {
    let id: String          // 稳定标识 = bundle id 或路径
    var name: String
    var bundleID: String?
    var path: String?       // 可执行文件或 .app 路径
    var isFolder: Bool
    var folderItems: [AppItem]?   // 文件夹内含的应用
    var category: String?   // 分类（开发者工具/工具/效率与财务/社交/娱乐/信息与阅读/创意/其他）

    static func == (lhs: AppItem, rhs: AppItem) -> Bool { lhs.id == rhs.id }
    func hash(into hasher: inout Hasher) { hasher.combine(id) }
}

/// 启动器布局模型（持久化排序）
struct LayoutStore: Codable {
    var items: [AppItem] = []
    var folderMap: [String: [String]] = [:]   // 文件夹名 -> 应用 id 列表
    var hiddenApps: [AppItem]?
    var freeLayout: Bool?
    var pageOrder: [String] = []              // 顶层顺序（文件夹名 + 应用 id）
}

/// 扫描结果落磁盘缓存：冷启动先读缓存立刻出界面，耗时扫描放到后台
enum AppScanCache {
    private static var url: URL {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("com.local.launchpad", isDirectory: true)
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        return base.appendingPathComponent("apps.json")
    }

    static func read() -> [AppItem]? {
        guard let d = try? Data(contentsOf: url),
              let a = try? JSONDecoder().decode([AppItem].self, from: d),
              !a.isEmpty else { return nil }
        return a
    }

    static func write(_ apps: [AppItem]) {
        guard let d = try? JSONEncoder().encode(apps) else { return }
        try? d.write(to: url, options: .atomic)
    }

    /// 卸载后把该项从缓存里移除，否则下次冷启动读缓存会把它当成「新安装」补回来
    static func remove(id: String) {
        guard let cached = read() else { return }
        write(cached.filter { $0.id != id })
    }
}

final class AppScanner {
    /// 唯一「已安装」位置来源：扫描与卸载判定共用，避免两处口径不一致。
    static let searchRoots: [String] = [
        "/Applications",
        NSHomeDirectory() + "/Applications",
        "/System/Applications",
        "/System/Cryptexes/App/System/Applications",
    ]

    /// 扫描系统所有应用，返回按名称排序的列表
    static func scanAllApps(roots: [String] = searchRoots) -> [AppItem] {
        var seen = Set<String>()
        var apps: [AppItem] = []

        /// 系统语言 → loctable 里可能的键（zh-Hans-JP → zh_CN / zh-Hans / zh …）
        func languageKeys(_ lang: String) -> [String] {
            var keys = [lang]
            let parts = lang.split(separator: "-").map(String.init)
            if parts.count >= 2 {
                let base = parts[0], script = parts[1]
                keys.append("\(base)-\(script)")
                if script == "Hans" { keys.append("zh_CN") }
                if script == "Hant" { keys.append("zh_TW"); keys.append("zh_HK") }
                keys.append(base)
            }
            keys.append("en")
            return keys
        }

        /// macOS 新系统把应用名的本地化放在 InfoPlist.loctable，
        /// 而 Bundle.localizedInfoDictionary 在英文进程中只会给英文名。
        func localizedFromLoctable(_ bundle: Bundle) -> String? {
            guard let p = bundle.path(forResource: "InfoPlist", ofType: "loctable"),
                  let dict = NSDictionary(contentsOfFile: p) as? [String: Any] else { return nil }
            let langs =
                (UserDefaults.standard.persistentDomain(forName: UserDefaults.globalDomain)?["AppleLanguages"] as? [String])
                ?? (UserDefaults.standard.array(forKey: "AppleLanguages") as? [String])
                ?? ["en"]
            for lang in langs {
                for key in languageKeys(lang) {
                    if let t = dict[key] as? [String: String],
                       let n = t["CFBundleDisplayName"] ?? t["CFBundleName"],
                       !n.isEmpty { return n }
                }
            }
            return nil
        }

        /// Finder / 访达中「应用程序」显示的名称（Spotlight 元数据，最权威）
        func spotlightDisplayName(path: String) -> String? {
            let url = URL(fileURLWithPath: path) as CFURL
            guard let item = MDItemCreateWithURL(kCFAllocatorDefault, url),
                  let raw = MDItemCopyAttribute(item, kMDItemDisplayName as CFString) as? String,
                  !raw.isEmpty else { return nil }
            return raw.hasSuffix(".app")
                ? (raw as NSString).deletingPathExtension : raw
        }

        /// 名称优先用 Spotlight/Finder 显示名，保证与访达完全一致；
        /// 取不到时才回退到系统 loctable / 文件名。
        func finderName(for bundle: Bundle, path: String) -> String {
            if let n = spotlightDisplayName(path: path) { return n }
            let fileFallback = ((path as NSString).lastPathComponent as NSString)
                .deletingPathExtension
            if let n = localizedFromLoctable(bundle) { return n }
            for key in ["CFBundleDisplayName", "CFBundleName"] {
                if let n = bundle.localizedInfoDictionary?[key] as? String,
                   !n.isEmpty { return n }
            }
            if let n = bundle.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String,
               !n.isEmpty { return n }
            return fileFallback
        }

        func truthy(_ v: Any?) -> Bool {
            if let b = v as? Bool { return b }
            if let s = v as? String { return s == "1" || s.lowercased() == "yes" }
            if let n = v as? NSNumber { return n.boolValue }
            return false
        }

        func addApp(at full: String) {
            guard let bundle = Bundle(path: full),
                  (bundle.object(forInfoDictionaryKey: "CFBundlePackageType") as? String ?? "APPL") == "APPL",
                  let executable = bundle.executableURL,
                  FileManager.default.isExecutableFile(atPath: executable.path),
                  !truthy(bundle.object(forInfoDictionaryKey: "LSBackgroundOnly")) else { return }

            let bid = bundle.bundleIdentifier ?? ""
            let key = bid.isEmpty ? full : bid
            if seen.contains(key) { return }
            seen.insert(key)

            let displayName = finderName(for: bundle, path: full)
            apps.append(AppItem(
                id: key,
                name: displayName,
                bundleID: bid.isEmpty ? nil : bid,
                path: full,
                isFolder: false,
                folderItems: nil,
                category: CategoryClassifier.classify(bid, name: displayName)
            ))
        }

        // 目录顺序决定同一 bundle ID 的优先级。跳过应用包内部的辅助程序。
        for root in roots {
            guard let entries = FileManager.default.enumerator(
                at: URL(fileURLWithPath: root, isDirectory: true),
                includingPropertiesForKeys: [.isPackageKey],
                options: [.skipsHiddenFiles]
            ) else { continue }
            for case let url as URL in entries {
                if url.pathExtension.lowercased() == "app" {
                    entries.skipDescendants()
                    addApp(at: url.path)
                } else if (try? url.resourceValues(forKeys: [.isPackageKey]).isPackage) == true {
                    entries.skipDescendants()
                }
            }
        }

        apps.sort { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        return apps
    }
}

enum AppLauncher {
    /// 启动应用
    static func launch(_ item: AppItem) {
        NotificationCenter.default.post(name: .hideLaunchpad, object: nil)
        let workspace = NSWorkspace.shared
        let target = item.path.map { URL(fileURLWithPath: $0, isDirectory: true) }
            ?? item.bundleID.flatMap { workspace.urlForApplication(withBundleIdentifier: $0) }
        guard let target, target.pathExtension.lowercased() == "app" else { return }
        workspace.openApplication(at: target, configuration: NSWorkspace.OpenConfiguration()) { _, error in
            if let error { DispatchQueue.main.async { NSApp.presentError(error) } }
        }
    }
}

enum AppUninstaller {
    static func didRecycle(_ source: URL, moved: [URL: URL], error: Error?) -> Bool {
        guard error == nil, !FileManager.default.fileExists(atPath: source.path) else { return false }
        return moved.contains { original, destination in
            original.standardizedFileURL.path == source.standardizedFileURL.path
                && destination.isFileURL && destination.standardizedFileURL.path != source.standardizedFileURL.path
        }
    }

    static func supportItems(for item: AppItem, library: URL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library", isDirectory: true)) -> [URL] {
        guard let identifier = item.bundleID,
              identifier.contains("."), !identifier.hasSuffix("."), !identifier.contains(".."),
              !identifier.lowercased().hasPrefix("com.apple."),
              identifier != Bundle.main.bundleIdentifier,
              identifier.range(of: #"^[A-Za-z0-9][A-Za-z0-9.-]{1,255}$"#, options: .regularExpression) != nil else {
            return []
        }
        let idPaths = [
            "Application Support/" + identifier,
            "Caches/" + identifier,
            "Preferences/" + identifier + ".plist",
            "Saved Application State/" + identifier + ".savedState",
            "Containers/" + identifier,
            "HTTPStorages/" + identifier,
            "HTTPStorages/" + identifier + ".binarycookies",
            "Cookies/" + identifier + ".binarycookies",
            "WebKit/" + identifier,
            "Logs/" + identifier,
            "Application Scripts/" + identifier,
            "Caches/CloudKit/" + identifier,
        ]
        let root = library.resolvingSymlinksInPath().path + "/"
        return idPaths.compactMap { path in
            let url = library.appendingPathComponent(path)
            guard FileManager.default.fileExists(atPath: url.path),
                  (try? url.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == false,
                  url.resolvingSymlinksInPath().path == root + path else { return nil }
            return url
        }
    }

    static func applicationURL(for item: AppItem) -> URL? {
        guard !item.isFolder, let path = item.path, path.hasPrefix("/") else { return nil }
        let url = URL(fileURLWithPath: path).standardizedFileURL
        let resolvedURL = url.resolvingSymlinksInPath()
        guard url.pathExtension.lowercased() == "app",
              resolvedURL.pathExtension.lowercased() == "app",
              (try? url.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == false,
              !resolvedURL.path.hasPrefix("/System/"),
              !resolvedURL.path.hasPrefix("/Library/Apple/System/"),
              !resolvedURL.pathComponents.contains(".Trash"),
              !resolvedURL.pathComponents.contains(".Trashes"),
              !resolvedURL.deletingLastPathComponent().pathComponents.contains(where: {
                  ($0 as NSString).pathExtension.lowercased() == "app"
              }),
              let bundle = Bundle(url: resolvedURL),
              bundle.bundleIdentifier == item.bundleID,
              bundle.executableURL != nil,
              bundle.bundleURL.resolvingSymlinksInPath() != Bundle.main.bundleURL.resolvingSymlinksInPath()
        else { return nil }
        return resolvedURL
    }
}

/// 根据 bundle id / 名称做启发式分类
enum CategoryClassifier {
    static let categories = ["开发者工具", "工具", "效率与财务", "社交", "娱乐", "信息与阅读", "创意", "其他"]

    static func classify(_ bid: String, name: String) -> String {
        let b = bid.lowercased()
        let n = name.lowercased()

        // 开发者工具
        let devKeywords = ["xcode", "terminal", "developer", "code", "intellij", "pycharm",
                           "webstorm", "datagrip", "android", "simulator", "instruments",
                           "git", "docker", "hbuilderx", "visual studio", "sublime", "vim",
                           "postman", "apipost", "cursor", "codex", "console", "activity monitor"]
        if b.contains("com.apple.dt") || b.contains("com.apple.terminal")
            || b.contains("com.apple.ActivityMonitor") || b.contains("com.apple.Console") {
            return "开发者工具"
        }
        for k in devKeywords where n.contains(k) { return "开发者工具" }

        // 社交
        let social = ["wechat", "weixin", "qq", "dingtalk", "feishu", "lark", "telegram",
                      "whatsapp", "facetime", "messages", "slack", "discord", "imessage"]
        for k in social where n.contains(k) || b.contains(k) { return "社交" }

        // 娱乐
        let ent = ["music", "tv", "podcasts", "games", "chess", "steam", "epic", "arcade",
                   "photo booth", "stocks", "news"]
        for k in ent where n.contains(k) || b.contains(k) { return "娱乐" }

        // 信息与阅读
        let info = ["books", "dictionary", "notes", "news", "safari", "chrome", "firefox",
                    "edge", "font book", "stickies", "mail"]
        for k in info where n.contains(k) || b.contains(k) { return "信息与阅读" }

        // 创意
        let creative = ["photos", "preview", "image", "quicktime", "imovie", "final cut",
                        "garageband", "freeform", "sketch", "figma", "blender", "pages",
                        "numbers", "keynote", "logic"]
        for k in creative where n.contains(k) || b.contains(k) { return "创意" }

        // 效率与财务
        let prod = ["calendar", "calculator", "reminders", "clock", "contacts", "findmy",
                    "wallet", "money", "finance", "bank", "spreadsheet", "excel", "word",
                    "numbers", "to do", "things", "notion", "obsidian", "evernote",
                    "shortcuts", "automator", "textedit", "maps", "weather"]
        for k in prod where n.contains(k) || b.contains(k) { return "效率与财务" }

        // 工具（系统工具等）
        let util = ["system settings", "system information", "disk utility", "activity",
                    "airport", "bluetooth", "color", "digital", "grapher", "keychain",
                    "migration", "screenshot", "script", "voiceover", "print", "scanner",
                    "time machine", "cleaner", "clean", "zip", "bandizip", "unarchiver",
                    "monitor", "to desk", "tailscale", "spacedesk", "utilities", "passwords"]
        for k in util where n.contains(k) || b.contains(k) { return "工具" }

        return "其他"
    }
}

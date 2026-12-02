import AppKit
import SwiftUI
import Carbon

enum DisplayTarget: String, CaseIterable {
    case cursor, main, dock

    var title: String {
        switch self {
        case .cursor: "指针所在屏幕"
        case .main: "主显示器"
        case .dock: "程序坞所在屏幕"
        }
    }

    var screen: NSScreen? {
        switch self {
        case .cursor:
            NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main
        case .main:
            NSScreen.screens.first
        case .dock:
            NSScreen.screens.max { Self.dockInset($0) < Self.dockInset($1) }
        }
    }

    private static func dockInset(_ screen: NSScreen) -> CGFloat {
        let full = screen.frame
        let visible = screen.visibleFrame
        return max(visible.minY - full.minY, visible.minX - full.minX, full.maxX - visible.maxX)
    }
}

enum LaunchCorner: String, CaseIterable {
    case off, topLeft, topRight, bottomLeft, bottomRight

    var title: String {
        switch self {
        case .off: "关闭"
        case .topLeft: "左上"
        case .topRight: "右上"
        case .bottomLeft: "左下"
        case .bottomRight: "右下"
        }
    }

    func contains(_ point: CGPoint) -> Bool {
        guard self != .off,
              let screen = NSScreen.screens.first(where: { $0.frame.insetBy(dx: -1, dy: -1).contains(point) })
        else { return false }
        let frame = screen.frame
        let x = self == .topLeft || self == .bottomLeft ? frame.minX : frame.maxX - 1
        let y = self == .topLeft || self == .topRight ? frame.maxY - 1 : frame.minY
        return abs(point.x - x) <= 3 && abs(point.y - y) <= 3
    }
}

enum PinchMode: String, CaseIterable {
    case standard, four, five, off
    var title: String {
        switch self {
        case .standard: "系统捏合事件"
        case .four: "四指捏合"
        case .five: "五指捏合"
        case .off: "关闭"
        }
    }
}

enum LauncherBackgroundMode: String, CaseIterable {
    case glass, wallpaper, image, color
    var title: String {
        switch self {
        case .glass: "液态玻璃"
        case .wallpaper: "系统壁纸"
        case .image: "自定义图片"
        case .color: "纯色"
        }
    }
}

enum LauncherLabelColor: String, CaseIterable {
    case automatic, light, dark
    var title: String {
        switch self {
        case .automatic: "自动"
        case .light: "浅色"
        case .dark: "深色"
        }
    }
}

struct LauncherShortcut: Codable, Equatable {
    let keyCode: UInt32
    let modifiers: UInt32
    let key: String

    init?(event: NSEvent, global: Bool) {
        let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
        guard event.keyCode != 53, !global || !flags.isEmpty else { return nil }
        keyCode = UInt32(event.keyCode)
        modifiers = Self.carbon(for: flags)
        switch event.keyCode {
        case 36: key = "↩"
        case 48: key = "⇥"
        case 49: key = "空格"
        case 116: key = "Page Up"
        case 121: key = "Page Down"
        case 123: key = "←"
        case 124: key = "→"
        case 125: key = "↓"
        case 126: key = "↑"
        default:
            guard let value = event.charactersIgnoringModifiers, !value.isEmpty,
                  !value.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) })
            else { return nil }
            key = value.uppercased()
        }
    }

    func matches(_ event: NSEvent) -> Bool {
        UInt32(event.keyCode) == keyCode && Self.carbon(for: event.modifierFlags) == modifiers
    }

    var title: String {
        [(controlKey, "⌃"), (optionKey, "⌥"), (shiftKey, "⇧"), (cmdKey, "⌘")]
            .compactMap { modifiers & UInt32($0.0) == 0 ? nil : $0.1 }.joined() + key
    }

    private static func carbon(for flags: NSEvent.ModifierFlags) -> UInt32 {
        var value: UInt32 = 0
        for (flag, mask) in [(NSEvent.ModifierFlags.command, cmdKey), (.option, optionKey),
                             (.control, controlKey), (.shift, shiftKey)] where flags.contains(flag) {
            value |= UInt32(mask)
        }
        return value
    }
}

final class LauncherGlobalShortcut {
    private var handler: EventHandlerRef?
    private var hotKey: EventHotKeyRef?
    private var shortcut: LauncherShortcut?
    var perform: (() -> Void)?

    func update(_ value: LauncherShortcut?) -> Bool {
        if value == shortcut { return true }
        if let hotKey { UnregisterEventHotKey(hotKey); self.hotKey = nil }
        shortcut = nil
        guard let value else { return true }
        if handler == nil {
            var type = EventTypeSpec(eventClass: OSType(kEventClassKeyboard),
                                     eventKind: OSType(kEventHotKeyPressed))
            let status = InstallEventHandler(GetApplicationEventTarget(), { _, _, context in
                guard let context else { return OSStatus(eventNotHandledErr) }
                let owner = Unmanaged<LauncherGlobalShortcut>.fromOpaque(context).takeUnretainedValue()
                owner.perform?()
                return noErr
            }, 1, &type, Unmanaged.passUnretained(self).toOpaque(), &handler)
            guard status == noErr else { return false }
        }
        let status = RegisterEventHotKey(value.keyCode, value.modifiers,
                                         EventHotKeyID(signature: 0x4c504144, id: 1),
                                         GetApplicationEventTarget(), 0, &hotKey)
        if status == noErr { shortcut = value }
        return status == noErr
    }

    deinit {
        if let hotKey { UnregisterEventHotKey(hotKey) }
        if let handler { RemoveEventHandler(handler) }
    }
}

enum LauncherLanguage: String, CaseIterable {
    case system, chinese = "zh-Hans", english = "en"

    var title: String {
        switch self {
        case .system: "跟随系统"
        case .chinese: "简体中文"
        case .english: "English"
        }
    }

    var locale: Locale {
        self == .system ? .autoupdatingCurrent : Locale(identifier: rawValue)
    }

    func text(_ key: String) -> String {
        let language = self == .system ? (Locale.preferredLanguages.first ?? "zh").split(separator: "-").first.map(String.init) : rawValue
        guard let language, let path = Bundle.main.path(forResource: language, ofType: "lproj"),
              let bundle = Bundle(path: path) else { return key }
        return bundle.localizedString(forKey: key, value: key, table: nil)
    }
}

enum ReturnHomeDelay: Int, CaseIterable {
    case immediately = 0
    case thirtySeconds = 30
    case oneMinute = 60
    case fiveMinutes = 300

    var title: String {
        switch self {
        case .immediately: "立即"
        case .thirtySeconds: "30 秒"
        case .oneMinute: "1 分钟"
        case .fiveMinutes: "5 分钟"
        }
    }
}

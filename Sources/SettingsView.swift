import SwiftUI
import AppKit
import UniformTypeIdentifiers

/// 设置页：以置顶玻璃面板呈现（浮于网格之上）
struct SettingsView: View {
    @ObservedObject var settings: SettingsStore
    @ObservedObject var store: LaunchpadStore
    var onClose: () -> Void

    @State private var tab: SettingsTab
    @State private var statuses: [LauncherPermission: PermissionStatus] = [:]
    @State private var refreshID = 0

    init(settings: SettingsStore, store: LaunchpadStore, onClose: @escaping () -> Void) {
        self.settings = settings
        self.store = store
        self.onClose = onClose
        _tab = State(initialValue: UserDefaults.standard.bool(forKey: Self.guideKey) ? .general : .permissions)
    }

    static let guideKey = "didPresentPermissionsGuide.v1"

    private func translated(_ key: String) -> String { settings.interfaceLanguage.text(key) }

    private enum SettingsTab: String, CaseIterable {
        case general = "通用"
        case appearance = "外观"
        case layout = "布局"
        case applications = "应用"
        case permissions = "权限"
        case about = "关于"
    }

    var body: some View {
        GeometryReader { geo in
            ZStack {
                Color.black.opacity(0.26)
                    .ignoresSafeArea()
                    .onTapGesture { onClose() }

                VStack(spacing: 0) {
                    header

                    tabs

                    ScrollView {
                        settingsContent
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 20)
                            .padding(.vertical, 14)
                    }
                    .scrollIndicators(.hidden)
                    .id(tab)
                    .frame(height: min(385, max(140, geo.size.height - 194)))
                    Divider()
                    HStack {
                        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "开发版"
                        Text("Launchpad  \(version)").font(.callout).foregroundStyle(.secondary)
                        Spacer()
                        Button(translated("完成"), action: onClose)
                            .buttonStyle(.borderedProminent)
                            .controlSize(.regular)
                    }
                    .padding(.horizontal, 22)
                    .padding(.vertical, 12)
                    .background(.white.opacity(0.25))
                }
                .frame(width: min(538, max(0, geo.size.width - 24)))
                .tint(.blue)
                .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
                .lightPanelGlass(radius: 20, opacity: 0.68)
            }
            .frame(width: geo.size.width, height: geo.size.height)
        }
    }

    @ViewBuilder
    private var settingsContent: some View {
        VStack(alignment: .leading, spacing: 16) {
            switch tab {
            case .general:
                generalSettings
            case .appearance:
                appearanceSettings
            case .layout:
                layoutSettings
            case .applications:
                applicationSettings
            case .permissions:
                permissionSettings
                    .onAppear { UserDefaults.standard.set(true, forKey: Self.guideKey) }
                    .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                        refreshID += 1
                    }
                    .task(id: refreshID) {
                        let result = await Task.detached(priority: .userInitiated) {
                            Dictionary(uniqueKeysWithValues: LauncherPermission.allCases.map { ($0, $0.status()) })
                        }.value
                        if !Task.isCancelled { statuses = result }
                    }
            case .about:
                aboutSettings
            }
        }
    }

    private var permissionSettings: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("打开、搜索和排列 App 无需以下权限。暂时不用卸载功能，可点“完成”跳过。")
                .fixedSize(horizontal: false, vertical: true)
            section("按需授权") {
                HelperSettings()
                permissionRow("应用管理", "卸载 App 时，若系统阻止修改其他应用，可在此授权。", .manageApps)
                permissionRow("完全磁盘访问权限", "仅在清理受保护数据被拒绝时考虑。此权限可访问其他私人文件，请谨慎开启。", .protectedData)
            }
            Text("在“隐私与安全性”中打开 Launchpad 的开关。若列表中没有它，点“＋”添加当前的 Launchpad.app。按系统提示重新打开后，再重试原操作。")
                .font(.callout).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Button("在访达中定位当前 Launchpad.app") {
                NotificationCenter.default.post(name: .hideLaunchpad, object: nil)
                LauncherCommands.reveal(Bundle.main.bundleURL)
            }.buttonStyle(.link)
        }
    }

    private func permissionRow(_ title: String, _ detail: String, _ permission: LauncherPermission) -> some View {
        HStack(spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Text(title).fontWeight(.medium)
                    if let status = statuses[permission] {
                        let granted = status == .allowed
                        Label(status.rawValue, systemImage: granted ? "checkmark.circle.fill" :
                                (status == .denied ? "minus.circle" : "questionmark.circle"))
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(granted ? Color(red: 0.04, green: 0.43, blue: 0.23) : Color.secondary)
                            .padding(.horizontal, 7).padding(.vertical, 3)
                            .background((granted ? Color.green : Color.gray).opacity(0.12), in: Capsule())
                            .fixedSize()
                    }
                }
                Text(detail).font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
            Button(statuses[permission] == .allowed ? "管理权限 ↗" : "前往设置 ↗") { permission.open() }
                .accessibilityLabel("打开" + title + "设置")
        }
    }

    @ViewBuilder
    private var generalSettings: some View {
        section("窗口与页面") {
            menuRow("界面语言", selection: $settings.interfaceLanguage) {
                ForEach(LauncherLanguage.allCases, id: \.self) { Text(translated($0.title)).tag($0) }
            }
            toggleRow("开机自动启动", isOn: Binding(get: { settings.launchAtLogin }, set: confirmLoginItem))
            toggleRow("打开时返回第一页", isOn: $settings.returnToFirstPage)
                .disabled(!settings.multiPage)
            if settings.returnToFirstPage {
                menuRow("返回首页前的闲置时间", selection: $settings.returnHomeDelay) {
                    ForEach(ReturnHomeDelay.allCases, id: \.self) { Text(translated($0.title)).tag($0) }
                }
            }
            toggleRow("显示菜单栏图标", isOn: $settings.showMenuBarIcon)
            toggleRow("窗口置顶显示", isOn: $settings.alwaysOnTop)
            toggleRow("点击窗口外自动隐藏", isOn: $settings.autoHideOnOutsideClick)
            menuRow("显示位置", selection: $settings.displayTarget) {
                ForEach(DisplayTarget.allCases, id: \.self) { Text(translated($0.title)).tag($0) }
            }
        }
        section("快捷操作") {
            ShortcutSettingsRow(title: "打开或关闭启动台", value: $settings.toggleShortcut, global: true)
            ShortcutSettingsRow(title: "上一页", value: $settings.previousShortcut)
            ShortcutSettingsRow(title: "下一页", value: $settings.nextShortcut)
            menuRow("触发角", selection: $settings.launchCorner) {
                ForEach(LaunchCorner.allCases, id: \.self) { Text(translated($0.title)).tag($0) }
            }
            menuRow("捏合手势", selection: $settings.pinchMode) {
                ForEach(PinchMode.allCases, id: \.self) { Text(translated($0.title)).tag($0) }
            }
            toggleRow("唤醒后重新注册手势", isOn: $settings.restoreGestureOnWake)
            glassButton("打开辅助功能设置") {
                LauncherCommands.openSystemSettings("com.apple.preference.security?Privacy_Accessibility")
            }
        }
    }

    @ViewBuilder
    private var appearanceSettings: some View {
        section("背景") {
            menuRow("背景类型", selection: $settings.backgroundMode) {
                ForEach(LauncherBackgroundMode.allCases, id: \.self) { Text(translated($0.title)).tag($0) }
            }
            if settings.backgroundMode == .image {
                glassButton("选择图片…") { chooseFolderOrImage(isFolder: false) }
                if !settings.backgroundImage.isEmpty {
                    Text(URL(fileURLWithPath: settings.backgroundImage).lastPathComponent)
                }
            }
            if settings.backgroundMode == .color {
                ColorPicker("背景颜色", selection: Binding(
                    get: { Color(nsColor: NSColor(launcherHex: settings.backgroundColor) ?? .darkGray) },
                    set: { if let hex = NSColor($0).launcherHex { settings.backgroundColor = hex } }
                ), supportsOpacity: false)
            }
            if settings.backgroundMode == .wallpaper || settings.backgroundMode == .image {
                SmoothSlider(title: "背景模糊", value: settings.backgroundBlur,
                             range: 0...35, step: 1, suffix: " pt", scale: 1) { settings.backgroundBlur = $0 }
            }
            if settings.backgroundMode == .glass {
                SmoothSlider(title: "液态玻璃强度", value: settings.glassIntensity,
                             range: 0...1, step: 0.01, suffix: "%", scale: 100) { settings.glassIntensity = $0 }
            }
            menuRow("图标名称颜色", selection: $settings.labelColor) {
                ForEach(LauncherLabelColor.allCases, id: \.self) { Text(translated($0.title)).tag($0) }
            }
            toggleRow("显示分类栏", isOn: $settings.showCategories)
        }
    }

    @ViewBuilder
    private var layoutSettings: some View {
        section("网格") {
            toggleRow("多页显示", isOn: $settings.multiPage)
            toggleRow("自由布局", isOn: Binding(get: { store.freeLayout }, set: store.setFreeLayout))
            HStack {
                glassButton("紧凑页面", action: store.compactPages)
                    .disabled(!store.freeLayout)
                Menu("排序") {
                    Button("按名称升序") { store.sortByName(ascending: true) }
                    Button("按名称降序") { store.sortByName(ascending: false) }
                }
                .fixedSize()
            }
            toggleRow("按住 Option 才合并图标", isOn: $settings.optionToGroup)
            Stepper("列数 \(settings.gridColumns)", value: $settings.gridColumns, in: GridMetrics.columnRange)
            Stepper("行数 \(settings.gridRows)", value: $settings.gridRows, in: GridMetrics.rowRange)
                .disabled(!settings.multiPage)
            SmoothSlider(title: "图标大小", value: settings.iconSize, range: SettingsStore.iconSizeRange,
                         step: 1) { settings.iconSize = $0 }
            SmoothSlider(title: "网格边距", value: settings.gridPadding,
                         range: 0...72, step: 1) { settings.gridPadding = $0 }
        }
        section("备份与恢复") {
            HStack {
                glassButton("备份布局…", action: exportLayout)
                glassButton("恢复布局…", action: restoreLayout)
            }
            glassButton("迁移旧版 macOS 启动台布局…", action: migrateLayout)
            glassButton("重置所有排序与文件夹", action: confirmResetLayout)
        }
    }

    @ViewBuilder
    private var applicationSettings: some View {
        section("应用位置") {
            Text("系统及用户的默认应用目录始终包含在扫描中。")
                .font(.callout)
            ForEach(settings.extraAppFolders, id: \.self) { folder in
                HStack {
                    Text(folder).lineLimit(1).truncationMode(.middle)
                    Spacer()
                    Button("移除") {
                        settings.extraAppFolders.removeAll { $0 == folder }
                        store.appLocationsChanged()
                    }
                }
            }
            glassButton("添加扫描目录…") { chooseFolderOrImage(isFolder: true) }
        }
        section("已隐藏的应用") {
            if store.hiddenApps.isEmpty { Text("没有已隐藏的应用") }
            ForEach(store.hiddenApps) { app in
                HStack {
                    Text(app.name)
                    Spacer()
                    Button("恢复显示") { store.showApp(app) }
                }
            }
        }
    }

    @ViewBuilder
    private var aboutSettings: some View {
        section("启动台") {
            let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "开发版"
            Text("版本 \(version)")
            glassButton("检查更新…", action: LauncherCommands.checkForUpdates)
            glassButton("使用说明") { NSWorkspace.shared.open(LauncherCommands.help) }
            glassButton("在访达中显示以添加到程序坞") {
                let dockLauncher = Bundle.main.bundleURL
                    .appendingPathComponent("Contents/Helpers/Launchpad Dock.app", isDirectory: true)
                LauncherCommands.reveal(dockLauncher)
            }
            Text("可以把访达中选中的启动台拖到程序坞。")
                .font(.callout)
            glassButton("重新启动", action: LauncherCommands.relaunch)
            glassButton("退出启动台", tint: .red) { NSApp.terminate(nil) }
        }
    }

    private func chooseFolderOrImage(isFolder: Bool) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = isFolder
        panel.canChooseFiles = !isFolder
        if !isFolder { panel.allowedContentTypes = [.image] }
        guard LauncherCommands.runDialog(panel) == .OK, let url = panel.url else { return }
        if isFolder {
            let path = url.standardizedFileURL.path
            guard !settings.extraAppFolders.contains(path), !AppScanner.searchRoots.contains(path) else { return }
            settings.extraAppFolders.append(path)
            store.appLocationsChanged()
        } else {
            settings.backgroundImage = url.path
        }
    }

    private func exportLayout() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = "Launchpad-layout.json"
        guard LauncherCommands.runDialog(panel) == .OK, let url = panel.url else { return }
        do { try store.exportLayout(to: url) } catch { LauncherCommands.showError(error) }
    }

    private func restoreLayout() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        guard LauncherCommands.runDialog(panel) == .OK, let url = panel.url, confirmReplacingLayout() else { return }
        do { try store.importLayout(from: url) } catch { LauncherCommands.showError(error) }
    }

    private func migrateLayout() {
        let panel = NSOpenPanel()
        panel.directoryURL = LegacyLaunchpadLayout.defaultDatabaseDirectory
        panel.canChooseDirectories = true
        panel.canChooseFiles = true
        guard LauncherCommands.runDialog(panel) == .OK, let url = panel.url, confirmReplacingLayout() else { return }
        do { try store.importLegacyLayout(from: url) } catch { LauncherCommands.showError(error) }
    }

    private func confirmReplacingLayout() -> Bool {
        let alert = NSAlert()
        alert.messageText = "替换当前布局？"
        alert.addButton(withTitle: "取消")
        alert.addButton(withTitle: "替换")
        return LauncherCommands.runDialog(alert) == .alertSecondButtonReturn
    }

    /// 自定义排序 / 文件夹是用户数据，重置前二次确认，避免误删
    private func confirmResetLayout() {
        let alert = NSAlert()
        alert.messageText = "重置所有排序与文件夹？"
        alert.addButton(withTitle: "重置")
        alert.addButton(withTitle: "取消")
        if LauncherCommands.runDialog(alert) == .alertFirstButtonReturn {
            store.resetLayout()
        }
    }

    private func confirmLoginItem(_ newValue: Bool) {
        let alert = NSAlert()
        alert.messageText = newValue ? "启用开机自动启动？" : "关闭开机自动启动？"
        alert.addButton(withTitle: newValue ? "启用" : "关闭")
        alert.addButton(withTitle: "取消")
        if LauncherCommands.runDialog(alert) == .alertFirstButtonReturn {
            settings.launchAtLogin = newValue
        }
    }

    // MARK: - 组件

    /// 设置页按钮统一改用官方液态玻璃底，不再是系统 .bordered 的灰板
    private func glassButton(_ title: String, tint: Color? = nil,
                             action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(translated(title))
                .font(.system(size: 13))
                .foregroundStyle(tint ?? Color.primary)
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .glassSurface(intensity: CGFloat(settings.glassIntensity),
                              cornerRadius: 9)
        }
        .buttonStyle(.plain)
    }

    private var tabs: some View {
        HStack(spacing: 2) {
            ForEach(SettingsTab.allCases, id: \.self) { item in
                Button { tab = item } label: {
                    Text(translated(item.rawValue))
                        .font(.system(size: 13, weight: item == tab ? .semibold : .regular))
                        .frame(maxWidth: .infinity, minHeight: 28)
                        .background {
                            if item == tab {
                                RoundedRectangle(cornerRadius: 7).fill(.white.opacity(0.93))
                                    .shadow(color: .black.opacity(0.12), radius: 2, y: 1)
                            }
                        }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(item == tab ? .isSelected : [])
            }
        }
        .padding(3)
        .background(.black.opacity(0.07), in: RoundedRectangle(cornerRadius: 10))
        .padding(.horizontal, 20)
        .padding(.bottom, 4)
    }

    private func menuRow<Value: Hashable, Choices: View>(_ title: String, selection: Binding<Value>,
                                                        @ViewBuilder choices: () -> Choices) -> some View {
        HStack {
            Text(translated(title))
            Spacer()
            Picker(translated(title), selection: selection, content: choices)
                .labelsHidden().pickerStyle(.menu).fixedSize()
        }
    }

    private var header: some View {
        HStack {
            Text("设置")
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(.primary)
            Spacer()
            CircleXButton(action: onClose).accessibilityLabel("关闭设置")
        }
        .padding(.horizontal, 20)
        .padding(.top, 17)
        .padding(.bottom, 12)
    }

    @ViewBuilder
    private func section<C: View>(_ title: String, @ViewBuilder content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(translated(title))
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 0) {
                Group(subviews: content()) { rows in
                    ForEach(rows) { row in
                        if row.id != rows.first?.id { Divider() }
                        row.frame(minHeight: 24, alignment: .leading).padding(.vertical, 8)
                    }
                }
            }
            .padding(.horizontal, 12)
            .background(.white.opacity(0.46), in: RoundedRectangle(cornerRadius: 11))
        }
    }

    /// 文字钉在左侧、开关钉在右侧。
    /// 直接用 `Toggle(title) { ... }` 在 macOS 上开关会紧跟文字，
    /// 一行行看起来参差、也不像系统设置；这里显式用 Spacer 撑开，
    /// 并把标题隐藏掉只留开关本体。
    private func toggleRow(_ title: String, isOn: Binding<Bool>) -> some View {
        HStack(alignment: .center, spacing: 12) {
            Text(translated(title))
                .font(.system(size: 13))
                .foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 12)
            Toggle("", isOn: isOn)
                .labelsHidden()
                .toggleStyle(.switch)
                .tint(.accentColor)
                .fixedSize()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// 滑轨：拖动中按 60ms 节流提交，松手最终落值 → 实时生效又不卡顿
private struct SmoothSlider: View {
    let title: String
    let value: Double
    let range: ClosedRange<Double>
    let step: Double
    let suffix: String?
    let scale: Double
    let onCommit: (Double) -> Void

    @State private var local: Double
    @State private var editing = false
    @State private var lastCommit = Date.distantPast

    init(title: String, value: Double, range: ClosedRange<Double>, step: Double,
         suffix: String? = nil, scale: Double = 1, onCommit: @escaping (Double) -> Void) {
        self.title = title
        self.value = value
        self.range = range
        self.step = step
        self.suffix = suffix
        self.scale = scale
        self.onCommit = onCommit
        _local = State(initialValue: value)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack {
                Text(SettingsStore.shared.interfaceLanguage.text(title))
                    .font(.system(size: 13))
                    .foregroundStyle(.primary)
                if let suffix {
                    Spacer()
                    Text(String(format: "%.0f%@", local * scale, suffix))
                        .font(.system(size: 12, design: .monospaced))
                        .foregroundStyle(.secondary)
                }
            }
            Slider(value: $local, in: range, step: step) { editing in
                self.editing = editing
                if !editing {
                    onCommit(local)
                    lastCommit = Date()
                }
            }
            .tint(.accentColor)
            // 拖动中按 60ms 节流实时提交：效果跟着滑杆走，又不会每帧重算玻璃
            .onChange(of: local) { _, new in
                guard editing else { return }
                let now = Date()
                if now.timeIntervalSince(lastCommit) >= 0.06 {
                    lastCommit = now
                    onCommit(new)
                }
            }
        }
        .onChange(of: value) { _, new in
            if !editing { local = new }
        }
    }
}

private struct ShortcutSettingsRow: View {
    let title: String
    @Binding var value: LauncherShortcut?
    var global = false
    @State private var monitor: Any?

    var body: some View {
        HStack {
            Text(SettingsStore.shared.interfaceLanguage.text(title))
            Spacer()
            Button(monitor != nil ? SettingsStore.shared.interfaceLanguage.text("按下组合键…")
                   : value?.title ?? SettingsStore.shared.interfaceLanguage.text("录制快捷键"),
                   action: record)
            CircleXButton { stop(); value = nil }
                .accessibilityLabel("清除快捷键")
                .disabled(value == nil && monitor == nil)
        }
        .onDisappear(perform: stop)
    }

    private func record() {
        guard monitor == nil, !SettingsStore.shared.isRecordingShortcut else { return }
        SettingsStore.shared.isRecordingShortcut = true
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            if event.keyCode == 53 { stop(); return nil }
            if let shortcut = LauncherShortcut(event: event, global: global) {
                stop()
                value = shortcut
            }
            return nil
        }
    }

    private func stop() {
        guard let monitor else { return }
        NSEvent.removeMonitor(monitor)
        self.monitor = nil
        SettingsStore.shared.isRecordingShortcut = false
    }
}

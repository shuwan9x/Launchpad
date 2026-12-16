import AppKit
import SwiftUI
import Combine
import QuartzCore
import CoreImage

/// 无边框**辅助面板**：能成为 key window 接收键盘，但不激活所属 app。
///
/// 台前调度下这一点是关键。普通 NSWindow 默认被当作 primary「主窗口」，
/// 系统为了给它腾出中央舞台，会把当前活动的其它程序收进左侧「最近应用」栏；
/// 用户看到的就是「一打开启动台，别的程序全跑到左边」。
/// 按 WWDC22《What's new in AppKit》的说法，辅助窗口（panel / popover / 设置）
/// 应该浮在现有窗口之上，不顶替中央窗口。这里用 nonactivatingPanel +
/// collectionBehavior.auxiliary 明确声明身份。
final class LaunchpadWindow: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    /// auxiliary：Stage Manager / 全屏下都视为辅助窗口，不 displace 活动窗口
    /// （与 primary / canJoinAllApplications 互斥，且与 Spaces 组可叠加）。
    /// moveToActiveSpace：保留「在哪个桌面触发就在哪个桌面显示」。
    /// ignoresCycle：不参与 Cmd-` 窗口循环，它不是文档窗口。
    static let stageBehavior: NSWindow.CollectionBehavior = [
        .auxiliary,
        .moveToActiveSpace,
        .ignoresCycle,
    ]
}

final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private var window: LaunchpadWindow!
    /// macOS 液态玻璃面板，内部承载 SwiftUI 内容。
    private var glassView: NSGlassEffectView?
    /// 持有 hosting controller，避免 SwiftUI 视图被释放
    private var hosting: NSHostingController<LaunchpadView>?
    private var keyMonitor: Any?
    private var scrollMonitor: Any?
    private var scrollRouter = ScrollGestureRouter()
    private var wheelInput = WheelPageInput()
    private var trackpadScrollEnd: DispatchWorkItem?
    private var globalClickMonitor: Any?
    /// accessory 模式没有 Dock 图标，用菜单栏图标保留「点击打开」入口
    private var statusItem: NSStatusItem?
    private var cancellables = Set<AnyCancellable>()
    /// 避免窗口打开时 Dock / Launch Services 的焦点交接被当成用户切出。
    private var frontmostAtOpen: pid_t?
    private var ignoreFocusLossUntil: Date = .distantPast
    private var duplicateInstance = false
    /// 窗口开关动画的代数：显示/隐藏互相打断时，让旧的收尾回调失效
    private var windowTransition = 0
    /// 记录用户期望的显隐状态，避免淡出期间 isVisible 仍为 true 导致切换错误。
    private var windowShouldBeVisible = false
    /// 桌面图标重开可能同时到达系统回调和单实例转发通知，只处理一次。
    private var lastReopenToggle = Date.distantPast
    private var ignoreDockFocusLossUntil = Date.distantPast

    private let globalShortcut = LauncherGlobalShortcut()
    private var cornerMonitor: Any?
    private var localCornerMonitor: Any?
    private var isInsideLaunchCorner = false

    private let settings = SettingsStore.shared


    // MARK: - 单例：已有实例则激活它并退出自己
    func applicationWillFinishLaunching(_ notification: Notification) {
        let ownPID = NSRunningApplication.current.processIdentifier
        let bid = Bundle.main.bundleIdentifier
        let others = NSWorkspace.shared.runningApplications.filter { app in
            guard app.processIdentifier != ownPID else { return false }
            if let bid, !bid.isEmpty { return app.bundleIdentifier == bid }
            let n = app.localizedName ?? ""
            return n == "启动台" || n == "Launchpad"
        }
        if !others.isEmpty {
            duplicateInstance = true
            // 叫醒已有实例也走通知，不用 activate(options:.activateAllWindows)：
            // 激活 app 同样会让台前调度把其它程序收到左侧。
            DistributedNotificationCenter.default()
                .post(name: .launchpadReopenRequest, object: nil)
            NSApp.terminate(nil)
        }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        guard !duplicateInstance else { return }
        // 菜单栏图标在窗口创建/显示之前就位：否则状态栏会在窗口淡入的
        // 同一帧重排图标，看起来就是「顶部状态栏闪一下」。
        updateStatusItem(visible: settings.showMenuBarIcon)
        let root = LaunchpadView()
        let hosting = NSHostingController(rootView: root)

        let win = LaunchpadWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1120, height: 840),
            // 无边框 + nonactivatingPanel：成为 key window 时**不激活所属 app**，
            // 台前调度就不会把其它程序收进左侧「最近应用」栏。
            styleMask: [.borderless, .fullSizeContentView, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        win.isFloatingPanel = true
        win.delegate = self
        // 让面板一出现就能接收键盘（搜索框 / 方向键翻页），而不是只在
        // 用户点进文本控件后才成为 key window
        win.becomesKeyOnlyIfNeeded = false
        win.hidesOnDeactivate = false
        // 面板不参与 app 级 hide，始终浮在原本的中央程序之上
        win.canHide = false
        win.worksWhenModal = true
        win.isOpaque = false
        win.backgroundColor = .clear
        // 系统窗口阴影是矩形的，会在圆角四角露出方形色块；
        // 改由 SwiftUI 的圆角形状投影负责
        win.hasShadow = false
        win.titlebarAppearsTransparent = true
        win.titleVisibility = .hidden
        // 窗口位置固定：既不能拖背景，也不能拖标题栏，始终由 fitWindowToContent 居中
        win.isMovable = false
        win.isMovableByWindowBackground = false

        // 顺序很关键：SwiftUI 的 hosting view 会把窗口压到自己的理想尺寸，
        // 而 macOS 调整窗口尺寸时保持左下角不动 → 若先居中再挂 contentViewController，
        // 窗口会变小并偏左下。必须先挂视图、固定尺寸，最后才居中。
        //
        // 容器为动画留出透明边界，玻璃内部仍保留固定尺寸的 SwiftUI 布局。
        if #available(macOS 26.0, *) {
            self.hosting = hosting
            let glass = NSGlassEffectView(frame: hosting.view.bounds)
            glass.cornerRadius = 22
            glass.style = .clear
            applyGlassAppearance(glass)
            hosting.view.autoresizingMask = [.width, .height]
            glass.contentView = hosting.view
            let container = NSView(frame: glass.frame)
            glass.autoresizingMask = [.width, .height]
            container.addSubview(glass)
            win.contentView = container
            glassView = glass
        } else {
            win.contentViewController = hosting
        }
        // 四角由 contentView 的 layer 裁掉：无边框窗口的矩形 backing
        // 会在圆角外留下硬边直角灰块，只有 masksToBounds 能彻底裁干净。
        let rootView = glassView ?? win.contentView
        rootView?.wantsLayer = true
        rootView?.layer?.cornerRadius = 22
        rootView?.layer?.cornerCurve = .continuous
        rootView?.layer?.masksToBounds = true
        hosting.view.wantsLayer = true
        hosting.view.layer?.masksToBounds = true
        win.level = settings.alwaysOnTop ? .floating : .normal
        // 台前调度：声明为辅助窗口，呈现时不把中央的活动窗口挤到左侧
        win.collectionBehavior = LaunchpadWindow.stageBehavior
        window = win
        fitWindowToContent(win)

        // 窗口不在创建时直接显示：统一交给 activate() 走淡入动画，
        // 避免冷启动先闪一下静态窗口再播动画。

        // 纯代码 app 没有 MainMenu.nib，必须自己构建主菜单，
        // 否则顶部菜单栏不会出现「启动台 / 文件 / 编辑 / 窗口 / 帮助」这套标准菜单。
        setupMainMenu()
        setupKeyMonitor()
        setupScrollMonitor()
        setupGlobalClickMonitor()
        setupPinchGestureMonitor()
        setupLaunchControls()
        bindSettings()
        // 重复启动的实例会把桌面图标点击转交给主实例做显隐切换
        DistributedNotificationCenter.default().addObserver(
            self,
            selector: #selector(handleReopenRequest),
            name: .launchpadReopenRequest,
            object: nil
        )

        activate()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
            // 调试入口：open Launchpad.app --args --open-settings
            if self?.windowShouldBeVisible == true, CommandLine.arguments.contains("--open-settings") {
                NotificationCenter.default.post(name: .openSettingsPage, object: nil)
            }
        }
    }

    /// 窗口高度跟随网格行数：一行 121pt，
    /// 另加 156pt 给搜索栏 / 分类栏 / 页码点与上下留白。
    /// 7×4 → 640，7×5 → 761；仅在屏幕装不下时收缩。
    private func fitWindowToContent(_ win: NSWindow) {
        restoreWindowBacking(win)
        let vf = (win.screen ?? NSScreen.main)?.visibleFrame
            ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let wantedH = 156 + CGFloat(GridMetrics.standard.rows) * 121
        let w = min(900, vf.width - 40)
        let h = min(wantedH, vf.height - 40)
        win.setContentSize(NSSize(width: w, height: h))
        centerOnScreen(win)
    }

    /// 居中到当前屏幕可见区域（已排除菜单栏与 Dock）正中
    private func centerOnScreen(_ win: NSWindow) {
        guard let screen = win.screen ?? NSScreen.main else {
            win.center()
            return
        }
        let vf = screen.visibleFrame
        let sz = win.frame.size
        win.setFrame(
            NSRect(x: vf.midX - sz.width / 2,
                   y: vf.midY - sz.height / 2,
                   width: sz.width, height: sz.height),
            display: true
        )
    }

    /// 把「液态玻璃强度」映射到官方玻璃视图：影响 tint 浓度与 style（clear ↔ regular）
    @available(macOS 26.0, *)
    private func applyGlassAppearance(_ glass: NSGlassEffectView) {
        let style = LauncherGlassStyle(settings.glassIntensity)
        glass.style = style.regular ? .regular : .clear
        glass.tintColor = NSColor(white: 0.25, alpha: style.alpha)
        #if compiler(>=6.4)
        if #available(macOS 27.0, *) {
            glass.effectIsInteractive = false
        }
        #endif
    }

    // MARK: - 菜单栏入口

    /// accessory app 不显示 Dock 图标，菜单栏图标是主要的点击打开入口。
    /// 左键切换显示/隐藏；按住 Control 或右键弹出菜单（含退出）。
    private func updateStatusItem(visible: Bool) {
        guard visible else {
            if let statusItem { NSStatusBar.system.removeStatusItem(statusItem) }
            statusItem = nil
            return
        }
        if let statusItem, statusItem.isVisible { return }
        if let statusItem { NSStatusBar.system.removeStatusItem(statusItem) }
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.button?.image = NSImage(systemSymbolName: "square.grid.3x3.fill",
                                     accessibilityDescription: "启动台")
        item.button?.toolTip = "启动台：点击打开 / 关闭"
        item.button?.target = self
        item.button?.action = #selector(statusItemClicked(_:))
        item.button?.sendAction(on: [.leftMouseUp, .rightMouseUp])
        item.button?.image?.isTemplate = true
        item.isVisible = true
        statusItem = item
    }

    @objc private func statusItemClicked(_ sender: NSStatusBarButton) {
        let e = NSApp.currentEvent
        if e?.type == .rightMouseUp || e?.modifierFlags.contains(.control) == true {
            let menu = NSMenu()
            let toggle = NSMenuItem(title: windowShouldBeVisible ? "关闭启动台" : "打开启动台",
                                    action: #selector(toggleLaunchpad), keyEquivalent: "")
            toggle.target = self
            menu.addItem(toggle)
            menu.addItem(.separator())
            menu.addItem(LauncherMenuItem(LauncherMenuAction(title: settings.interfaceLanguage.text("打开设置")) {
                if !self.windowShouldBeVisible { self.activate() }
                NotificationCenter.default.post(name: .openSettingsPage, object: nil)
            }))
            menu.addItem(LauncherMenuItem(LauncherMenuAction(title: settings.interfaceLanguage.text("在访达中显示启动台")) {
                LauncherCommands.reveal(Bundle.main.bundleURL)
            }))
            menu.addItem(LauncherMenuItem(LauncherMenuAction(title: settings.interfaceLanguage.text("检查更新…"),
                                                               run: LauncherCommands.checkForUpdates)))
            let quit = NSMenuItem(title: "退出启动台", action: #selector(quitLaunchpad),
                                  keyEquivalent: "q")
            quit.target = self
            menu.addItem(quit)
            statusItem?.menu = menu
            statusItem?.button?.performClick(nil)
            // 用完清掉，否则下次左键会直接弹菜单而不是切换
            DispatchQueue.main.async { [weak self] in self?.statusItem?.menu = nil }
        } else {
            toggleLaunchpad()
        }
    }

    @objc private func toggleLaunchpad() {
        if windowShouldBeVisible { hideWindow() } else { activate() }
    }

    @objc private func quitLaunchpad() { NSApp.terminate(nil) }

    // MARK: - 窗口开关动画

    private var windowAnimation: CADisplayLink?
    private var drawWindowFrame: ((CADisplayLink) -> Void)?

    @objc private func windowFrame(_ link: CADisplayLink) {
        guard link === windowAnimation else { link.invalidate(); return }
        drawWindowFrame?(link)
    }
    private var trackpadTransitionOpening: Bool?
    private var unpaddedWindowFrame: NSRect?
    private var windowAppearance = LauncherMotion.WindowAppearance.opening

    private func expandWindowBacking(_ win: NSWindow) {
        guard unpaddedWindowFrame == nil, let glass = glassView else { return }
        let frame = win.frame
        // Overscale must be visible beyond the resting window bounds.
        let maximumScale = max(LauncherMotion.WindowAppearance.opening.scale,
                               LauncherMotion.WindowAppearance.closed.scale)
        let inset = (maximumScale - 1) / 2
        let dx = ceil(frame.width * inset) + 2
        let dy = ceil(frame.height * inset) + 2
        unpaddedWindowFrame = frame
        glass.layer?.transform = CATransform3DIdentity
        win.setFrame(frame.insetBy(dx: -dx, dy: -dy), display: false)
        glass.frame = NSRect(x: dx, y: dy, width: frame.width, height: frame.height)
    }

    private func restoreWindowBacking(_ win: NSWindow) {
        guard let frame = unpaddedWindowFrame, let glass = glassView else { return }
        unpaddedWindowFrame = nil
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        glass.layer?.transform = CATransform3DIdentity
        win.setFrame(frame, display: false)
        if let bounds = win.contentView?.bounds { glass.frame = bounds }
        CATransaction.commit()
    }

    private func applyWindowPresentation(_ win: NSWindow, appearance: LauncherMotion.WindowAppearance,
                                         allowsExpansion: Bool = true) {
        let previousBlur = windowAppearance.blur
        windowAppearance = appearance
        win.alphaValue = appearance.opacity
        guard let content = hosting?.view ?? win.contentView else { return }
        // 玻璃和内容以同一个中心缩放，模糊只作用于前景。
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if allowsExpansion && appearance.scale > 1 { expandWindowBacking(win) }
        let panel = glassView ?? win.contentView
        if let layer = panel?.layer {
            layer.transform = LauncherMotion.centeredScale(
                appearance.scale, size: layer.bounds.size, anchor: layer.anchorPoint
            )
        }
        if appearance.blur != previousBlur {
            if appearance.blur > 0,
               let filter = CIFilter(name: "CIGaussianBlur", parameters: [kCIInputRadiusKey: appearance.blur]) {
                content.contentFilters = [filter]
            } else {
                content.contentFilters = []
            }
        }
        CATransaction.commit()
    }

    private func animateWindow(_ win: NSWindow, showing: Bool,
                               settlement: LauncherMotion.PinchSettlement? = nil) {
        windowAnimation?.invalidate()
        windowAnimation = nil
        drawWindowFrame = nil
        let start = windowAppearance
        let duration = settlement?.duration(showing: showing)
            ?? LauncherMotion.windowDuration(from: start, showing: showing)
        if LauncherMotion.reduced || duration == 0 {
            if showing {
                applyWindowPresentation(win, appearance: .shown)
                restoreWindowBacking(win)
            } else {
                finishHiding(win)
            }
            return
        }

        let startTime = CACurrentMediaTime()
        let transition = windowTransition
        let screen = win.screen ?? NSScreen.main
        let link = win.displayLink(target: self, selector: #selector(windowFrame(_:)))
        if let maximum = screen?.maximumFramesPerSecond, maximum > 0 {
            link.preferredFrameRateRange = CAFrameRateRange(minimum: Float(min(60, maximum)),
                maximum: Float(maximum), preferred: Float(maximum))
        }
        drawWindowFrame = { [weak self, weak win] link in
            guard let self, let win, self.windowTransition == transition else {
                link.invalidate()
                self?.windowAnimation = nil
                self?.drawWindowFrame = nil
                return
            }
            let fraction = min(1, max(0, (link.targetTimestamp - startTime) / duration))
            let appearance = settlement?.appearance(showing: showing, fraction: fraction, duration: duration)
                ?? LauncherMotion.windowAppearance(from: start, showing: showing, fraction: fraction)
            self.applyWindowPresentation(win, appearance: appearance)
            if fraction >= 1 {
                link.invalidate()
                self.windowAnimation = nil
                self.drawWindowFrame = nil
                if showing {
                    self.restoreWindowBacking(win)
                    if #available(macOS 26.0, *) { self.refreshGlassAppearance() }
                } else {
                    self.finishHiding(win)
                }
            }
        }
        windowAnimation = link
        link.add(to: .main, forMode: .common)
    }

    /// 窗口上屏后重新声明一次玻璃参数。
    /// 不做视图树重算、不切 style、不强制同步 display —— 那些都会让顶部栏闪。
    @available(macOS 26.0, *)
    private func refreshGlassAppearance() {
        guard let glass = glassView else { return }
        applyGlassAppearance(glass)
        glass.needsLayout = true
        glass.needsDisplay = true
    }

    private func activate(interactive: Bool = false) {
        guard let win = window else { return }
        if !interactive { trackpadTransitionOpening = nil }
        let appearing = !windowShouldBeVisible || !win.isVisible
        if !win.isVisible || (windowShouldBeVisible && windowAnimation == nil) {
            win.collectionBehavior = LaunchpadWindow.stageBehavior
            centerOnActiveScreen(win)
        }
        windowShouldBeVisible = true
        if appearing {
            windowTransition += 1
            frontmostAtOpen = NSWorkspace.shared.frontmostApplication?.processIdentifier
            LaunchpadVisibility.shared.show()
            ignoreFocusLossUntil = Date().addingTimeInterval(0.35)
            scrollRouter = ScrollGestureRouter()
            resetScrollInput()
            applyWindowPresentation(win, appearance: LauncherMotion.reduced ? .shown : windowAppearance)
            win.orderFrontRegardless()
        }
        // 辅助面板独立接收键盘，入口不会激活 Launchpad 应用。
        if !interactive, !win.isKeyWindow { win.makeKey() }
        if appearing {
            if !interactive { animateWindow(win, showing: true) }
            let transition = windowTransition
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.035) { [weak self] in
                guard let self, self.windowTransition == transition,
                      self.windowShouldBeVisible, self.window?.isVisible == true else { return }
                if #available(macOS 26.0, *) { self.refreshGlassAppearance() }
            }
        } else if !interactive, windowAnimation == nil {
            applyWindowPresentation(win, appearance: .shown)
            restoreWindowBacking(win)
        }
        // 每次窗口回到前台都让布局按磁盘现状刷新一次：
        // 卸载的程序移除、新安装的追加到末尾（不重启也生效）
        NotificationCenter.default.post(name: .launchpadDidActivate, object: appearing)
    }

    private func hideWindow(animated: Bool = true, settlement: LauncherMotion.PinchSettlement? = nil) {
        guard let win = window, windowShouldBeVisible || (!animated && win.isVisible) else { return }
        trackpadTransitionOpening = nil
        windowShouldBeVisible = false
        scrollRouter = ScrollGestureRouter()
        resetScrollInput()
        NotificationCenter.default.post(name: .pagingInputReset, object: nil)
        windowTransition += 1
        if animated {
            animateWindow(win, showing: false, settlement: settlement)
        } else {
            windowAnimation?.invalidate()
            windowAnimation = nil
            drawWindowFrame = nil
            finishHiding(win)
        }
    }

    private func finishHiding(_ win: NSWindow) {
        win.orderOut(nil)
        restoreWindowBacking(win)
        applyWindowPresentation(win, appearance: .opening, allowsExpansion: false)
        let visibility = LaunchpadVisibility.shared
        let token = visibility.hide()
        // 连续开合复用画布。闲置时才拆除网格，等 SwiftUI 提交后归还空闲堆页。
        DispatchQueue.main.asyncAfter(deadline: .now() + 6) { [weak self] in
            guard let self, !self.windowShouldBeVisible, visibility.suspend(token) else { return }
            self.hosting?.view.layoutSubtreeIfNeeded()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                guard visibility.isSuspended(token) else { return }
                DispatchQueue.global(qos: .utility).async {
                    _ = malloc_zone_pressure_relief(nil, 0)
                }
            }
        }
    }

    /// 重复启动的实例转发桌面图标点击：按当前期望状态切换窗口。
    @objc private func handleReopenRequest(_ notification: Notification) {
        let fromDock = notification.object as? String == "dock"
        DispatchQueue.main.async { [weak self] in
            if fromDock {
                guard let self else { return }
                self.ignoreDockFocusLossUntil = .distantPast
                self.toggleLaunchpad()
            } else {
                self?.toggleForReopen()
            }
        }
    }

    private func toggleForReopen() {
        let now = Date()
        guard now.timeIntervalSince(lastReopenToggle) > 1.0 else { return }
        lastReopenToggle = now
        toggleLaunchpad()
    }

    /// 以鼠标当前所在显示器为准居中：多屏 / 多桌面时窗口不会串到另一个屏幕
    private func centerOnActiveScreen(_ win: NSWindow) {
        guard let screen = settings.displayTarget.screen ?? NSScreen.main else {
            win.center()
            return
        }
        let vf = screen.visibleFrame
        let sz = win.frame.size
        win.setFrameOrigin(NSPoint(x: vf.midX - sz.width / 2, y: vf.midY - sz.height / 2))
    }

    // MARK: - 全局四指捏合：在任何桌面都能把窗口叫到当前桌面
    private var globalPinchMonitor: Any?
    private var localPinchMonitor: Any?
    private var configuredPinchMode: PinchMode?
    private var pinchAccum: CGFloat = 0
    private var lastPinchSample = Date.distantPast
    private var lastPinchOpen = Date.distantPast

    private func handleTrackpadPinch(_ event: TrackpadPinchEvent) {
        guard let win = window, !LauncherCommands.hasModalDialog else { return }
        switch event {
        case let .update(opening, progress):
            if trackpadTransitionOpening == nil {
                guard windowShouldBeVisible != opening else { return }
                trackpadTransitionOpening = opening
                windowAnimation?.invalidate()
                windowAnimation = nil
                drawWindowFrame = nil
                if opening, !LauncherMotion.reduced { activate(interactive: true) }
            }
            guard trackpadTransitionOpening == opening, !LauncherMotion.reduced else { return }
            applyWindowPresentation(win, appearance: LauncherMotion.trackpadAppearance(opening: opening, progress: progress))
        case let .finish(opening, commit, progress, velocity):
            guard trackpadTransitionOpening == opening else { return }
            trackpadTransitionOpening = nil
            let settlement = LauncherMotion.PinchSettlement(opening: opening, progress: progress, velocity: velocity)
            if opening && LauncherMotion.reduced {
                if commit { activate() }
            } else if opening == commit {
                if opening {
                    ignoreFocusLossUntil = Date().addingTimeInterval(0.25)
                }
                if !win.isKeyWindow { win.makeKey() }
                animateWindow(win, showing: true, settlement: settlement)
            } else {
                hideWindow(settlement: settlement)
            }
        }
    }

    private func setupPinchGestureMonitor() {
        if let globalPinchMonitor { NSEvent.removeMonitor(globalPinchMonitor) }
        if let localPinchMonitor { NSEvent.removeMonitor(localPinchMonitor) }
        globalPinchMonitor = nil
        localPinchMonitor = nil
        if let opening = trackpadTransitionOpening {
            trackpadTransitionOpening = nil
            if opening { hideWindow(animated: false) }
            else if let win = window { animateWindow(win, showing: true) }
        }
        configuredPinchMode = settings.pinchMode
        pinchAccum = 0
        let rawMonitor = TrackpadPinchMonitor.shared
        switch settings.pinchMode {
        case .off:
            rawMonitor.stop()
            return
        case .four, .five:
            if rawMonitor.start(
                fingerCount: settings.pinchMode == .four ? 4 : 5,
                panelVisible: { [weak self] in self?.windowShouldBeVisible == true },
                perform: { [weak self] in self?.handleTrackpadPinch($0) }
            ) { return }
        case .standard:
            rawMonitor.stop()
        }
        // .magnify / .gesture 是触控板捏合事件；global 收其它应用前台的事件，
        // local 收本应用前台的事件，两者合并才能做到「全局」。
        let mask: NSEvent.EventTypeMask = [.gesture, .magnify]
        let handle: (NSEvent) -> Void = { [weak self] ev in
            guard let self, self.settings.pinchMode != .off else { return }
            if self.settings.pinchMode != .standard {
                let expected = self.settings.pinchMode == .four ? 4 : 5
                guard ev.touches(matching: .touching, in: nil).count == expected else { return }
            }
            let m = ev.magnification
            guard m != 0 else { return }
            let now = Date()
            // 增量间隔过长视为另一次手势，避免把多次小捏合累加误触发
            if now.timeIntervalSince(self.lastPinchSample) > 0.35 { self.pinchAccum = 0 }
            self.lastPinchSample = now
            guard m < 0 else { self.pinchAccum = 0; return }   // 只认捏合（缩小）
            self.pinchAccum += m
            guard self.pinchAccum < -0.20,
                  now.timeIntervalSince(self.lastPinchOpen) > 0.9 else { return }
            self.lastPinchOpen = now
            self.pinchAccum = 0
            DispatchQueue.main.async { self.activate() }
        }
        globalPinchMonitor = NSEvent.addGlobalMonitorForEvents(matching: mask) { handle($0) }
        localPinchMonitor = NSEvent.addLocalMonitorForEvents(matching: mask) { event in
            handle(event)
            return event
        }
    }

    private func setupLaunchControls() {
        globalShortcut.perform = { [weak self] in
            guard let self, !self.settings.isRecordingShortcut else { return }
            self.toggleLaunchpad()
        }
        _ = globalShortcut.update(settings.toggleShortcut)
        let checkCorner: (NSEvent) -> Void = { [weak self] _ in
            guard let self else { return }
            let inside = self.settings.launchCorner.contains(NSEvent.mouseLocation)
            if inside, !self.isInsideLaunchCorner, !self.windowShouldBeVisible { self.activate() }
            self.isInsideLaunchCorner = inside
        }
        cornerMonitor = NSEvent.addGlobalMonitorForEvents(matching: .mouseMoved, handler: checkCorner)
        localCornerMonitor = NSEvent.addLocalMonitorForEvents(matching: .mouseMoved) {
            checkCorner($0)
            return $0
        }
        NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didWakeNotification)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                guard let self, self.settings.restoreGestureOnWake else { return }
                self.setupPinchGestureMonitor()
            }
            .store(in: &cancellables)
    }

    private func bindSettings() {
        settings.$showMenuBarIcon.removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] visible in self?.updateStatusItem(visible: visible) }
            .store(in: &cancellables)

        NSWorkspace.shared.notificationCenter
            .publisher(for: NSWorkspace.didActivateApplicationNotification)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] note in
                guard let self,
                      let app = note.userInfo?[NSWorkspace.applicationUserInfoKey]
                        as? NSRunningApplication,
                      app.processIdentifier != NSRunningApplication.current.processIdentifier,
                      self.windowShouldBeVisible,
                      self.window?.isVisible == true else { return }
                self.checkFocusAfterTransition(activatedPID: app.processIdentifier)
            }
            .store(in: &cancellables)

        NotificationCenter.default.publisher(for: .launchpadSettingsChanged)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                guard let self else { return }
                if self.configuredPinchMode != self.settings.pinchMode { self.setupPinchGestureMonitor() }
                if !self.globalShortcut.update(self.settings.toggleShortcut) {
                    self.settings.toggleShortcut = nil
                    let alert = NSAlert()
                    alert.messageText = "全局快捷键已被占用"
                    alert.informativeText = "请选择另一组组合键。"
                    LauncherCommands.runDialog(alert)
                }
                let target: NSWindow.Level = self.settings.alwaysOnTop ? .floating : .normal
                if self.window?.level != target { self.window?.level = target }
                // 玻璃强度滑杆实时生效（窗口尺寸保持不变）
                if #available(macOS 26.0, *), let glass = self.glassView {
                    self.applyGlassAppearance(glass)
                }
            }
            .store(in: &cancellables)

        NotificationCenter.default.publisher(for: LauncherCommands.dialogDidEnd)
            .sink { [weak self] _ in self?.restoreFocusAfterDialog() }
            .store(in: &cancellables)

        // 分辨率 / 外接显示器变化后才重新适配尺寸并居中
        NotificationCenter.default.publisher(
            for: NSApplication.didChangeScreenParametersNotification
        )
        .receive(on: DispatchQueue.main)
        .sink { [weak self] _ in
            guard let self, let win = self.window else { return }
            self.fitWindowToContent(win)
        }
        .store(in: &cancellables)

        // 图标点击在主线程发出通知，先收起窗口，再交给系统打开应用。
        NotificationCenter.default.publisher(for: .hideLaunchpad)
            .sink { [weak self] _ in
                guard let self else { return }
                self.hideWindow(animated: false)
            }
            .store(in: &cancellables)

        // Esc / 菜单「关闭窗口」保留主动关闭动画。
        NotificationCenter.default.publisher(for: .hideWindowAnimated)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.hideWindow() }
            .store(in: &cancellables)
    }

    private func restoreFocusAfterDialog() {
        guard windowShouldBeVisible, let win = window, win.isVisible else { return }
        let transition = windowTransition
        // 关掉文件面板后，系统可能隔一轮事件才归还 key window 和前台状态。
        ignoreFocusLossUntil = Date().addingTimeInterval(0.35)
        DispatchQueue.main.async { [weak self, weak win] in
            guard let self, let win, self.windowTransition == transition,
                  self.windowShouldBeVisible, !LauncherCommands.hasModalDialog else { return }
            self.frontmostAtOpen = NSWorkspace.shared.frontmostApplication?.processIdentifier
            win.makeKey()
        }
    }

    func windowDidResignKey(_ notification: Notification) {
        guard notification.object as? NSWindow === window else { return }
        checkFocusAfterTransition()
    }

    // 非激活面板不会成为前台应用。仅响应真实的前台切换、失焦或外部点击。
    private func checkFocusAfterTransition(activatedPID: pid_t? = nil, outsideClick: Bool = false) {
        guard windowShouldBeVisible, !LauncherCommands.hasModalDialog else { return }
        let transition = windowTransition
        let deadline = max(ignoreDockFocusLossUntil, ignoreFocusLossUntil)
        let delay = max(0.025, deadline.timeIntervalSinceNow + 0.025)
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self, self.windowTransition == transition, self.windowShouldBeVisible,
                  let win = self.window, win.isVisible, !LauncherCommands.hasModalDialog,
                  self.trackpadTransitionOpening == nil, self.statusItem?.menu == nil else { return }
            if Date() < max(self.ignoreDockFocusLossUntil, self.ignoreFocusLossUntil) {
                self.checkFocusAfterTransition(activatedPID: activatedPID, outsideClick: outsideClick)
                return
            }
            let active = NSWorkspace.shared.frontmostApplication?.processIdentifier
            let switched = activatedPID != nil && activatedPID == active && active != self.frontmostAtOpen
            if switched || !win.isKeyWindow || (outsideClick && self.settings.autoHideOnOutsideClick) {
                self.hideWindow(animated: false)
            }
        }
    }

    // MARK: - 标准主菜单（纯代码 app 没有 MainMenu.nib）
    private func setupMainMenu() {
        let appName = Bundle.main.object(forInfoDictionaryKey: "CFBundleName") as? String
            ?? "启动台"
        let main = NSMenu()

        // 1) 应用菜单
        let appItem = NSMenuItem()
        main.addItem(appItem)
        let appMenu = NSMenu(title: appName)
        appItem.submenu = appMenu

        func add(_ menu: NSMenu, _ title: String, _ action: Selector?,
                 _ key: String = "", _ target: AnyObject? = nil) {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
            item.target = target
            menu.addItem(item)
        }

        add(appMenu, "关于 \(appName)", #selector(NSApplication.orderFrontStandardAboutPanel(_:)))
        appMenu.addItem(.separator())
        add(appMenu, "偏好设置…", #selector(openPreferences), ",", self)
        appMenu.addItem(.separator())

        // 服务子菜单（系统会自动填充已安装的服务）
        let servicesItem = NSMenuItem(title: "服务", action: nil, keyEquivalent: "")
        let servicesMenu = NSMenu(title: "服务")
        servicesItem.submenu = servicesMenu
        appMenu.addItem(servicesItem)
        NSApp.servicesMenu = servicesMenu
        appMenu.addItem(.separator())

        add(appMenu, "隐藏 \(appName)", #selector(NSApplication.hide(_:)), "h")
        let hideOthers = NSMenuItem(title: "隐藏其他",
                                    action: #selector(NSApplication.hideOtherApplications(_:)),
                                    keyEquivalent: "h")
        hideOthers.keyEquivalentModifierMask = [.command, .option]
        appMenu.addItem(hideOthers)
        add(appMenu, "显示全部", #selector(NSApplication.unhideAllApplications(_:)))
        appMenu.addItem(.separator())
        add(appMenu, "退出 \(appName)", #selector(NSApplication.terminate(_:)), "q")

        // 2) 文件
        let fileItem = NSMenuItem()
        main.addItem(fileItem)
        let fileMenu = NSMenu(title: "文件")
        fileItem.submenu = fileMenu
        add(fileMenu, "关闭窗口", #selector(closeLaunchpadWindow), "w", self)

        // 3) 编辑：target 留空，交给第一响应者（搜索框的 field editor）处理，
        //    这样 ⌘A/C/V/X/Z 等标准编辑快捷键也能从菜单触发。
        let editItem = NSMenuItem()
        main.addItem(editItem)
        let editMenu = NSMenu(title: "编辑")
        editItem.submenu = editMenu
        add(editMenu, "撤销", NSSelectorFromString("undo:"), "z")
        let redo = NSMenuItem(title: "重做", action: NSSelectorFromString("redo:"),
                              keyEquivalent: "z")
        redo.keyEquivalentModifierMask = [.command, .shift]
        editMenu.addItem(redo)
        editMenu.addItem(.separator())
        add(editMenu, "剪切", NSSelectorFromString("cut:"), "x")
        add(editMenu, "拷贝", NSSelectorFromString("copy:"), "c")
        add(editMenu, "粘贴", NSSelectorFromString("paste:"), "v")
        add(editMenu, "全选", NSSelectorFromString("selectAll:"), "a")
        editMenu.addItem(.separator())
        // 不设 keyEquivalent：⌘F 由全局键盘监听统一处理，避免两处重复触发
        add(editMenu, "查找…", #selector(focusSearchField), "", self)

        // 4) 窗口
        let windowItem = NSMenuItem()
        main.addItem(windowItem)
        let windowMenu = NSMenu(title: "窗口")
        windowItem.submenu = windowMenu
        add(windowMenu, "最小化", #selector(NSWindow.miniaturize(_:)), "m")
        add(windowMenu, "缩放", #selector(NSWindow.zoom(_:)))
        windowMenu.addItem(.separator())
        add(windowMenu, "前置全部窗口", #selector(NSApplication.arrangeInFront(_:)))
        NSApp.windowsMenu = windowMenu

        // 5) 帮助
        let helpItem = NSMenuItem()
        main.addItem(helpItem)
        let helpMenu = NSMenu(title: "帮助")
        helpItem.submenu = helpMenu
        add(helpMenu, "\(appName) 使用说明", #selector(showHelp), "?", self)

        NSApp.mainMenu = main
    }

    @objc private func openPreferences() {
        activate()
        NotificationCenter.default.post(name: .openSettingsPage, object: nil)
    }

    @objc private func closeLaunchpadWindow() {
        hideWindow()
    }

    @objc private func focusSearchField() {
        activate()
        NotificationCenter.default.post(name: .focusSearch, object: nil)
    }

    @objc private func showHelp() {
        let alert = NSAlert()
        alert.messageText = "启动台使用说明"
        alert.informativeText = """
        • 搜索：支持中文、拼音全拼与首字母、英文原名，大小写不敏感（⌘F / ⌘L 聚焦）
        • 翻页：左右拖动、触控板双指横划、滚轮、← →、点底部页码点
        • 长按图标：进入抖动编辑模式，可拖动排序、拖到另一个程序上合并成文件夹
        • 右键点击应用图标，选择「卸载…」可将应用移到废纸篓
        • 点击空白或按 Esc：退出抖动模式
        • 偏好设置：⌘,
        """
        alert.addButton(withTitle: "好")
        LauncherCommands.runDialog(alert)
    }

    /// 当前是否有文本输入框处于编辑态（SwiftUI TextField 的 field editor 是 NSTextView）
    // 空搜索框可能自动获得焦点，方向键可以翻页；有文字或输入法组词时保留编辑行为。
    static func pageDirection(_ event: NSEvent, previous: LauncherShortcut?, next: LauncherShortcut?,
                              editorText: String?, marked: Bool) -> Int? {
        guard !marked else { return nil }
        if let text = editorText {
            guard text.isEmpty, [116, 121, 123, 124, 125, 126].contains(event.keyCode) else { return nil }
        }
        let bare = event.modifierFlags.intersection([.option, .command, .control, .shift]).isEmpty
        if previous?.matches(event) ?? (bare && [123, 116].contains(event.keyCode)) { return -1 }
        if next?.matches(event) ?? (bare && [124, 121].contains(event.keyCode)) { return 1 }
        return nil
    }

    private func setupKeyMonitor() {
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, NSApp.modalWindow == nil, !self.settings.isRecordingShortcut else { return event }
            let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            let key = event.charactersIgnoringModifiers?.lowercased() ?? ""

            // ⌘F / ⌘L：随时聚焦搜索框（常见「查找」快捷键）
            if flags.contains(.command), key == "f" || key == "l" {
                NotificationCenter.default.post(name: .focusSearch, object: nil)
                return nil
            }
            if flags.contains(.command), key == "," {
                NotificationCenter.default.post(name: .openSettingsPage, object: nil)
                return nil
            }

            if event.keyCode == 53 { // Esc
                NotificationCenter.default.post(name: .escapePressed, object: nil)
                return nil
            }

            guard self.windowShouldBeVisible, let window = self.window,
                  (event.window ?? NSApp.keyWindow) === window else { return event }
            let responder = window.firstResponder
            let field = responder as? NSTextField
            let editor = (responder as? NSTextView) ?? (field?.currentEditor() as? NSTextView)
            if let step = Self.pageDirection(event, previous: self.settings.previousShortcut,
                                             next: self.settings.nextShortcut,
                                             editorText: editor?.string ?? field?.stringValue,
                                             marked: editor?.hasMarkedText() ?? false) {
                NotificationCenter.default.post(name: .pageStep, object: step)
                return nil
            }
            return event
        }
    }

/// 把一次 scrollWheel 事件映射成路由决策。抽出来是为了能针对真实事件序列做回归：
/// 区分带原生手势阶段的触控板与有齿、精确鼠标滚轮。
struct ScrollGestureRouter {
    private enum Gesture { case idle, trackpad, unbracketedTrackpad, wheel }
    private var gesture = Gesture.idle
    struct Decision {
        var allowsDelta = false
        var trackpadPath = false
        var postEnd = false
        var cancelled = false
        var gestureEnded = false
        var wheelMotion = false
        var needsIdleEnd = false
    }

    /// continuous 来自官方字段 scrollWheelEventIsContinuous（非 0 = pixel-based）。
    mutating func decide(phase: NSEvent.Phase, momentum: NSEvent.Phase,
                         continuous: Bool, delta: CGFloat) -> Decision {
        let hasDelta = delta.isFinite && abs(delta) > 0.001
        let isMomentum = !momentum.isEmpty
        let ended = phase.contains(.ended) || phase.contains(.cancelled)
        var out = Decision()
        out.trackpadPath = continuous || !phase.isEmpty || isMomentum

        // 惯性只负责结束尚未吸附的触控板手势，不能重新武装或触发滚轮。
        if isMomentum {
            out.postEnd = gesture != .idle
            out.gestureEnded = out.postEnd
            out.wheelMotion = gesture == .wheel
            gesture = .idle
            return out
        }
        // 先处理结束，再考虑新位移：ended 本身可以带 delta，重复 ended
        // 也可能到达；它们都不能被当作「新一串的首个非零事件」。
        if ended {
            out.cancelled = phase.contains(.cancelled)
            out.postEnd = gesture != .idle
            out.allowsDelta = out.postEnd && !out.cancelled && hasDelta
            out.gestureEnded = out.postEnd
            out.wheelMotion = gesture == .wheel
            gesture = .idle
            return out
        }
        // mayBegin / changed 同样能证明是真手势，覆盖鼠标进入窗口时
        // began 已经发给其它视图的情况，不把半途进入的触控板误认成滚轮。
        if !phase.intersection([.mayBegin, .began]).isEmpty {
            gesture = .trackpad
        } else if gesture == .idle,
                  !phase.intersection([.changed, .stationary]).isEmpty {
            gesture = .unbracketedTrackpad
        }
        if !continuous, phase.isEmpty {
            gesture = .idle         // 换回离散鼠标时清掉上一设备的状态
            out.allowsDelta = hasDelta
        } else if gesture == .trackpad || gesture == .unbracketedTrackpad {
            out.allowsDelta = hasDelta
            out.needsIdleEnd = gesture == .unbracketedTrackpad
        } else if gesture == .wheel {
            out.allowsDelta = hasDelta
            out.wheelMotion = true
        } else if hasDelta {
            // 没有手势阶段的连续位移来自精确鼠标滚轮。
            gesture = .wheel
            out.allowsDelta = true
            out.trackpadPath = true
            out.wheelMotion = true
        }
        return out
    }
}

// MARK: - 触控板 / 滚轮
    private func setupScrollMonitor() {
        scrollMonitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
            guard let self else { return event }
            guard let window = self.window, window.isVisible else {
                self.scrollRouter = ScrollGestureRouter()
                self.resetScrollInput()
                return event
            }
            guard event.window === window || (event.window == nil && window.isKeyWindow
                   && window.frame.contains(NSEvent.mouseLocation)) else { return event }
            let dy = event.scrollingDeltaY
            let dx = event.scrollingDeltaX
            let trackpadDelta = abs(dx) > abs(dy) ? dx : dy

            // 官方字段 scrollWheelEventIsContinuous：
            // 0 = line-based（有齿滚轮），非 0 = pixel-based（连续设备，无「齿」概念）。
            // CGEvent 不可用时回退到 NSEvent.hasPreciseScrollingDeltas。
            let isContinuous: Bool = {
                if let cg = event.cgEvent {
                    return cg.getIntegerValueField(.scrollWheelEventIsContinuous) != 0
                }
                return event.hasPreciseScrollingDeltas
            }()
            let route = self.scrollRouter.decide(phase: event.phase,
                                                 momentum: event.momentumPhase,
                                                 continuous: isContinuous,
                                                 delta: trackpadDelta)
            let mouseWheel = route.wheelMotion || !route.trackpadPath
            if mouseWheel {
                if route.allowsDelta, !route.postEnd,
                   let step = self.wheelInput.step(delta: dx + dy, at: event.timestamp) {
                    self.cancelScrollEnd()
                    NotificationCenter.default.post(name: .pageStep, object: step,
                                                    userInfo: ["wheel": true])
                }
            } else {
                if route.allowsDelta {
                    NotificationCenter.default.post(name: .pageScrollDelta, object: trackpadDelta)
                    if route.needsIdleEnd { self.scheduleScrollEnd() }
                }
                if route.postEnd {
                    self.cancelScrollEnd()
                    self.finishTrackpadScroll(cancelled: route.cancelled)
                }
            }
            if route.gestureEnded {
                self.scrollRouter = ScrollGestureRouter()
            }
            return event
        }
    }

    private func scheduleScrollEnd() {
        trackpadScrollEnd?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.cancelScrollEnd()
            self.finishTrackpadScroll()
            self.scrollRouter = ScrollGestureRouter()
        }
        trackpadScrollEnd = work
        DispatchQueue.main.asyncAfter(deadline: .now() + pagingUnbracketedTrackpadIdleInterval, execute: work)
    }

    private func finishTrackpadScroll(cancelled: Bool = false) {
        NotificationCenter.default.post(name: .pageScrollEnd, object: nil, userInfo: ["cancelled": cancelled])
    }

    private func resetScrollInput() {
        cancelScrollEnd()
        wheelInput = WheelPageInput()
    }

    private func cancelScrollEnd() {
        trackpadScrollEnd?.cancel()
        trackpadScrollEnd = nil
    }

    // MARK: - 点击窗口之外自动隐藏

    private func isDockClick(_ event: NSEvent, at point: NSPoint) -> Bool {
        if let pid = event.cgEvent?.getIntegerValueField(.eventTargetUnixProcessID), pid > 0,
           NSRunningApplication(processIdentifier: pid_t(pid))?.bundleIdentifier == "com.apple.dock" {
            return true
        }

        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(point) }) else { return false }
        let preferences = UserDefaults(suiteName: "com.apple.dock")
        let orientation = preferences?.string(forKey: "orientation") ?? "bottom"
        let autoHideDepth: CGFloat = preferences?.bool(forKey: "autohide") == true
            ? CGFloat(preferences?.object(forKey: "tilesize") as? Double ?? 64) + 16 : 0
        return Self.isInDockBand(point, frame: screen.frame, visible: screen.visibleFrame,
                                 orientation: orientation, autoHideDepth: autoHideDepth)
    }

    static func isInDockBand(_ point: NSPoint, frame: NSRect, visible: NSRect,
                             orientation: String, autoHideDepth: CGFloat) -> Bool {
        switch orientation {
        case "left":
            return point.x < max(visible.minX, frame.minX + autoHideDepth)
        case "right":
            return point.x >= min(visible.maxX, frame.maxX - autoHideDepth)
        default:
            return point.y < max(visible.minY, frame.minY + autoHideDepth)
        }
    }

    // 全局监听只接收「发给其它应用」的鼠标事件；发给本窗口的事件走 local monitor，
    // 所以这里基本等价于「点击了非启动台窗口/桌面」。
    private func setupGlobalClickMonitor() {
        globalClickMonitor = NSEvent.addGlobalMonitorForEvents(
            matching: [.leftMouseDown, .rightMouseDown]
        ) { [weak self] event in
            guard let self, !LauncherCommands.hasModalDialog, self.windowShouldBeVisible,
                  let win = self.window, win.isVisible else { return }

            // 优先用事件自带坐标（Quartz 原点左上 → AppKit 原点左下）
            var p = NSEvent.mouseLocation
            if let cg = event.cgEvent, let screen = NSScreen.screens.first {
                let q = cg.location
                p = NSPoint(x: q.x, y: screen.frame.maxY - q.y)
            }
            // Dock 的鼠标按下可能先于后台入口送来的开关请求。
            if self.isDockClick(event, at: p) {
                self.ignoreDockFocusLossUntil = Date().addingTimeInterval(0.35)
                self.checkFocusAfterTransition(outsideClick: true)
                return
            }
            guard self.settings.autoHideOnOutsideClick else { return }
            // 菜单栏 / 状态栏操作（打开菜单、恢复窗口）不触发隐藏
            if let screen = NSScreen.screens.first(where: { $0.frame.contains(p) }),
               p.y >= screen.frame.maxY - 30 { return }
            // 全局监听只收到其他进程的点击，即使该窗口覆盖在启动台上方。
            self.checkFocusAfterTransition(outsideClick: true)
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    /// Finder 双击 / Dock 图标重新唤起时按当前可见状态切换窗口。
    func applicationShouldHandleReopen(_ sender: NSApplication,
                                       hasVisibleWindows flag: Bool) -> Bool {
        if NSApp.activationPolicy() != .accessory {
            NSApp.setActivationPolicy(.accessory)
        }
        toggleForReopen()
        // 窗口已经由启动台接管，跳过 AppKit 的默认重开处理。
        return false
    }
}

extension Notification.Name {
    static let openSettingsPage = Notification.Name("openSettingsPage")
    static let focusSearch = Notification.Name("focusSearch")
    static let escapePressed = Notification.Name("escapePressed")
    static let pageStep = Notification.Name("pageStep")   // object: Int
    static let pageScrollDelta = Notification.Name("pageScrollDelta")       // 触控板手势位移
    static let pageScrollEnd = Notification.Name("pageScrollEnd")           // 触控板手指抬起
    static let pagingInputReset = Notification.Name("pagingInputReset")     // 窗口隐藏，丢弃旧输入
    static let hideLaunchpad = Notification.Name("hideLaunchpad")
    /// 主动关闭窗口（Esc / 关闭窗口）。
    static let hideWindowAnimated = Notification.Name("hideWindowAnimated")
    static let launchpadDidActivate = Notification.Name("launchpadDidActivate")
    static let installedAppsDidChange = Notification.Name("installedAppsDidChange")
    /// 跨进程：重复启动的实例请求已有实例显示窗口
    static let launchpadReopenRequest = Notification.Name("com.local.launchpad.reopen")
}

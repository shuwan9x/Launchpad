import SwiftUI
import AppKit
import Combine

final class LaunchpadVisibility: ObservableObject {
    static let shared = LaunchpadVisibility()
    private enum Phase: Equatable { case visible, warm(Int), idle(Int) }
    @Published private var phase = Phase.visible
    private var generation = 0
    var retainsCanvas: Bool {
        if case .idle = phase { return false }
        return true
    }

    func show() {
        if phase != .visible { phase = .visible }
    }

    func hide() -> Int {
        generation += 1
        phase = .warm(generation)
        return generation
    }

    func suspend(_ token: Int) -> Bool {
        guard phase == .warm(token) else { return false }
        phase = .idle(token)
        return true
    }

    func isSuspended(_ token: Int) -> Bool { phase == .idle(token) }
}

/// 主启动台视图：老 Launchpad 式分页，拖动时两页并排且完全跟手
struct LaunchpadView: View {
    @StateObject private var store = LaunchpadStore()
    @ObservedObject private var settings = SettingsStore.shared

    @State private var showSettings = !UserDefaults.standard.bool(forKey: SettingsView.guideKey)
    @State private var wallpaperURL: URL?
    @State private var imageUsesDarkLabels = false
    @State private var lastHiddenAt: Date?
    @State private var folderDraft: String?
    @State private var folderPulledOut = false
    @State private var openedFolder: (name: String, items: [AppItem])? = nil
    @FocusState private var searchFocused: Bool

    /// 分页输入与动画的显式状态机，替代多个离散布尔标志
    private enum PagingPhase: Equatable {
        case idle
        case dragging
        case scrollPreview
        case settling(fromScroll: Bool)

        var isActive: Bool { self != .idle }
        var isSettling: Bool {
            if case .settling = self { return true }
            return false
        }
    }

    // 普通引用（不是 @StateObject）：主视图不订阅位移变更，
    // 只有 PagingCanvas 通过 Coordinator 绑定，每帧仅更新一次 transform
    @State private var motion = PagingMotion()
    @ObservedObject private var visibility = LaunchpadVisibility.shared
    @State private var pagingPhase: PagingPhase = .idle
    @State private var pagingSnapshot: PagingSnapshot?
    @State private var pagingRevision = 0
    @State private var iconDragging = false
    @State private var showsDragPresentation = false
    @State private var areaSize: CGSize = CGSize(width: 840, height: 484)
    /// 网格可用区在根窗口坐标系中的位置，用于把文件夹拖出的松手点换算成插槽
    @State private var gridFrameInRoot: CGRect = .zero
    @State private var indicatedPage: Int?
    /// 跨页拖动：当前被拖的项（由 DraggableGrid 报告）
    @State private var draggedID: String?
    /// 拖图标时触控板累计的切页位移
    @State private var dragSwipe: CGFloat = 0
    @State private var dragScrollDidTurn = false
    /// 跨页拖动时整页容器的滑入位移（与翻页动画同方向、同时长）
    @State private var crossSlide: CGFloat = 0
    /// 跨页滑入进行中：防止边缘计时器 / 惯性事件重复触发翻页把状态搅乱
    @State private var crossAnimating = false
    /// 从文件夹内拖出时的实时落点（全局索引），网格据此让位补位
    @State private var externalDropIndex: Int?
    /// 拖到左右边缘的悬停计时
    @State private var edgeTimer: DispatchSourceTimer?

    private var jelly: CGFloat { CGFloat(settings.jellyStrength) }
    /// 设置面板 / 文件夹弹窗在前台时，主网格不响应任何翻页输入
    /// （鼠标拖动、触控板、滚轮、方向键都锁住）
    private var pagingLocked: Bool { showSettings || openedFolder != nil || store.removal != nil }

    private var launcherMenuActions: [LauncherMenuAction] {
        var actions = [
            LauncherMenuAction(title: "打开设置") { showSettings = true },
            LauncherMenuAction(title: store.isEditingIcons ? "完成编辑" : "编辑图标") {
                if !store.isEditingIcons { store.searchText = ""; store.selectedCategory = nil }
                store.isEditingIcons.toggle()
            },
            LauncherMenuAction(title: "隐藏启动台") {
                NotificationCenter.default.post(name: .hideWindowAnimated, object: nil)
            },
            LauncherMenuAction(title: "在访达中显示启动台") { LauncherCommands.reveal(Bundle.main.bundleURL) },
            LauncherMenuAction(title: "检查更新…", run: LauncherCommands.checkForUpdates),
            LauncherMenuAction(title: "重新启动") { LauncherCommands.relaunch() },
            LauncherMenuAction(title: "退出") { NSApp.terminate(nil) },
        ]
        if store.freeLayout, settings.multiPage, !store.isFiltering {
            actions.insert(LauncherMenuAction(title: "新建空白页", run: store.addFreePage), at: 2)
        }
        return actions
    }

    private var launcherMenuSurface: some View {
        Color.clear
            .contentShape(Rectangle())
            .onTapGesture { if store.isEditingIcons { store.isEditingIcons = false } }
            .contextMenu {
                ForEach(launcherMenuActions) { action in
                    Button(settings.interfaceLanguage.text(action.title), action: action.run)
                }
                Menu("排序") {
                    Button("按名称升序") { store.sortByName(ascending: true) }
                    Button("按名称降序") { store.sortByName(ascending: false) }
                }
            }
            .allowsHitTesting(!pagingLocked && !iconDragging)
    }

    private var darkAppLabels: Bool {
        if settings.labelColor == .automatic,
           settings.backgroundMode == .image || settings.backgroundMode == .wallpaper {
            return imageUsesDarkLabels
        }
        return settings.darkAppLabels
    }

    private var windowContent: some View {
        ZStack {
            LauncherBackdrop(settings: settings, wallpaperURL: wallpaperURL, usesDarkLabels: $imageUsesDarkLabels)

            launcherMenuSurface

            VStack(spacing: 0) {
                topBar
                    .padding(.top, 26)

                if settings.showCategories {
                    CategoryPills(store: store)
                        .frame(height: GridMetrics.categoryHeight)
                        .padding(.top, GridMetrics.categoryGap)
                }

                GeometryReader { geo in
                    pagingArea(width: geo.size.width, height: geo.size.height)
                        .onAppear {
                            areaSize = geo.size
                            gridFrameInRoot = geo.frame(in: .named("launchpadRoot"))
                            refreshSnapshot()
                        }
                        .onChange(of: geo.size.width) { _, _ in
                            areaSize = geo.size
                            gridFrameInRoot = geo.frame(in: .named("launchpadRoot"))
                            refreshSnapshot()
                        }
                        .onChange(of: geo.size.height) { _, _ in
                            areaSize = geo.size
                            gridFrameInRoot = geo.frame(in: .named("launchpadRoot"))
                            refreshSnapshot()
                        }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .layoutPriority(1)
                .padding(.horizontal, min(72, max(0, settings.gridPadding)))
                .padding(.top, 18)

                if settings.multiPage, store.pageCount > 1 {
                    pageDots
                        .padding(.top, 6)
                        .padding(.bottom, 20)
                } else {
                    Color.clear.frame(height: 26)
                }
            }

            .blur(radius: openedFolder != nil && !folderPulledOut ? 9 : 0)
            .allowsHitTesting(openedFolder == nil)

            if let f = openedFolder {
                FolderPanel(
                    name: f.name, items: f.items, store: store,
                    iconSize: min(96, mainGridIconSize),
                    pulledOut: $folderPulledOut, nameDraft: $folderDraft,
                    onClose: {
                        externalDropIndex = nil
                        withAnimation(LauncherMotion.panelOut) {
                            openedFolder = nil
                        }
                    },
                    onCloseImmediate: {
                        // 拖出成功：不做关闭动画，避免面板 / 遮罩回弹一帧再淡出
                        externalDropIndex = nil
                        var tx = Transaction()
                        tx.disablesAnimations = true
                        withTransaction(tx) { openedFolder = nil }
                    },
                    onPullDrag: { _, point in
                        // 只有跨格子时才改 @State，避免每帧重建主视图
                        let idx = point.flatMap { insertionIndex(for: $0) }
                        if externalDropIndex != idx { externalDropIndex = idx }
                    },
                    onPullEnd: { app, point in
                        // 松手落在哪个格子，就插到那里，后面的图标依次后移；
                        // 多页时超出本页容量的项由分页切片自然挤到下一页。
                        store.removeFromFolder(app.id, folderName: f.name,
                                               fallback: app,
                                               insertAt: insertionIndex(for: point))
                        externalDropIndex = nil
                        // 兜底再上一次点击锁：定时器收尾可能晚于 mouseUp
                        store.suppressGridTapUntil = Date().addingTimeInterval(0.5)
                    },
                    onRenamed: { new in
                        openedFolder = (name: new, items: f.items)
                    }
                )
                .transition(LauncherMotion.reduced ? .identity : .asymmetric(
                    insertion: .scale(scale: 0.94).combined(with: .opacity),
                    removal: .scale(scale: 0.97).combined(with: .opacity)
                ))
                .zIndex(80)
            }

            if showSettings {
                SettingsView(settings: settings, store: store) {
                    withAnimation(LauncherMotion.panelOut) {
                        showSettings = false
                    }
                }
                .transition(.opacity)
                .zIndex(100)
            }
        }
        .disabled(store.removal != nil)
        .overlay {
            if let request = store.removal {
                AppRemovalPanel(request: request, hide: {
                    store.removal = nil
                    store.hideApp(request.app, in: request.folder)
                    openedFolder = nil
                }, uninstall: {
                    guard request.canDelete else { return }
                    if request.confirming {
                        store.removal = nil
                        store.confirmUninstall(request.app, viaFinder: request.viaFinder) { openedFolder = nil }
                    } else {
                        store.removal?.confirming = true
                    }
                }, cancel: { store.removal = nil })
                .transition(.opacity)
            }
        }
        .animation(LauncherMotion.panelIn, value: store.removal != nil)
        .environment(\.launchpadIconsVisible, visibility.retainsCanvas)
        .environment(\.darkAppLabels, darkAppLabels)
        .environment(\.locale, settings.interfaceLanguage.locale)
        .coordinateSpace(name: "launchpadRoot")
        .frame(minWidth: 700, minHeight: 500)
        .modifier(GlassWindowFrame(intensity: CGFloat(settings.glassIntensity)))
    }

    private var interactiveContent: some View {
        // 根状态和通知订阅常驻。仅回收可无损重建的分页内容，避免丢失滚动位置或编辑状态。
        ZStack {
            if visibility.retainsCanvas || !settings.multiPage || openedFolder != nil
                || showSettings || iconDragging || !store.searchText.isEmpty {
                windowContent
            } else {
                Color.clear.frame(minWidth: 700, minHeight: 500)
            }
        }
        .onAppear {
            if CommandLine.arguments.contains("--open-settings") {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                    withAnimation(LauncherMotion.panelIn) {
                        showSettings = true
                    }
                }
            }
            if CommandLine.arguments.contains("--open-folder") {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
                    // 调试入口：打开成员最多的真实文件夹，方便验证多页 / 5×3 布局
                    let folders: [(String, [AppItem])] = store.items.compactMap { gi in
                        if case .folder(let n, let apps) = gi { return (n, apps) }
                        return nil
                    }
                    if let f = folders.max(by: { $0.1.count < $1.1.count }) {
                        withAnimation(LauncherMotion.panelIn) {
                            openedFolder = f
                        }
                    }
                }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .openSettingsPage)) { _ in
            guard store.removal == nil else { return }
            store.isEditingIcons = false
            withAnimation(LauncherMotion.panelIn) { showSettings = true }
        }
        .onReceive(NotificationCenter.default.publisher(for: .launchpadDidActivate),
                   perform: launchpadDidActivate)
        .onReceive(NotificationCenter.default.publisher(for: .installedAppsDidChange)) { _ in
            // 应用目录变了（安装 / 卸载 / 移动 .app）：窗口即使藏在后台也同步。
            refreshAppsIfIdle()
        }
        .onReceive(NotificationCenter.default.publisher(for: .focusSearch)) { _ in
            guard store.removal == nil else { return }
            store.isEditingIcons = false
            // ⌘F / ⌘L 聚焦搜索框并选中已有内容，方便直接改关键词
            showSettings = false
            openedFolder = nil
            DispatchQueue.main.async { searchFocused = true }
        }
        .onReceive(NotificationCenter.default.publisher(for: .escapePressed)) { _ in
            if store.removal != nil {
                store.removal = nil
            } else if folderDraft != nil {
                folderDraft = nil
            } else if showSettings {
                withAnimation(LauncherMotion.panelOut) { showSettings = false }
            } else if store.isEditingIcons {
                store.isEditingIcons = false
            } else if openedFolder != nil {
                withAnimation(LauncherMotion.panelOut) { openedFolder = nil }
            } else if searchFocused || !store.searchText.isEmpty {
                // 老 Launchpad 手感：Esc 先清空搜索并退出编辑，不直接隐藏窗口
                store.searchText = ""
                searchFocused = false
            } else {
                // 统一走淡出动画，不再直接隐藏整个 app
                NotificationCenter.default.post(name: .hideWindowAnimated, object: nil)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .pageStep), perform: handlePageStep)
        .onReceive(NotificationCenter.default.publisher(for: .pageScrollDelta)) { note in
            // 弹窗在前台时滚轮/触控板归弹窗自己处理，绝不翻主窗口页
            guard !pagingLocked else { return }
            // 连续输入跟手位移，结束事件到达时再吸附
            handleScroll(delta(from: note))
        }
        .onReceive(NotificationCenter.default.publisher(for: .pageScrollEnd)) { note in
            guard !pagingLocked else { return }
            dragSwipe = 0
            dragScrollDidTurn = false
            guard pagingPhase == .scrollPreview else { return }
            settlePaging(cancelled: note.userInfo?["cancelled"] as? Bool ?? false, fromScroll: true)
        }
    }

    var body: some View {
        interactiveContent
        .onChange(of: settings.showCategories) { _, shown in
            if !shown { store.selectedCategory = nil }
        }
        .onChange(of: settings.multiPage) { _, _ in
            resetPagingInput()
            store.page = 0
            store.clampPage()
        }
        .onChange(of: settings.grid, gridDidChange)
        .onChange(of: openedFolder == nil) { _, closed in
            if closed { folderDraft = nil }
        }
        .onChange(of: pagingLocked) { _, locked in
            if locked { resetPagingInput() }
        }
        .onChange(of: store.searchText) { _, _ in
            resetPagingInput()
            store.page = 0
        }
        .onChange(of: store.selectedCategory) { _, _ in
            resetPagingInput()
            store.page = 0
        }
        .onChange(of: store.pageCount) { _, _ in resetPagingInput() }
        .onReceive(NotificationCenter.default.publisher(for: .pagingInputReset)) { _ in
            store.removal = nil
            folderDraft = nil
            lastHiddenAt = Date()
            showSettings = false
            store.isEditingIcons = false
            resetPagingInput()
        }
    }

    private func launchpadDidActivate(_ note: Notification) {
        refreshWallpaper()
        if note.object as? Bool == true, settings.returnToFirstPage,
           let lastHiddenAt, Date().timeIntervalSince(lastHiddenAt) >= Double(settings.returnHomeDelay.rawValue) {
            resetPagingInput()
            store.page = 0
        }
        refreshAppsIfIdle()
    }

    private func refreshWallpaper() {
        guard settings.backgroundMode == .wallpaper,
              let screen = settings.displayTarget.screen ?? NSScreen.main else { return }
        wallpaperURL = NSWorkspace.shared.desktopImageURL(for: screen)
    }

    private func gridDidChange(from oldGrid: GridMetrics, to newGrid: GridMetrics) {
        resetPagingInput()
        store.page = (store.page * oldGrid.pageSize) / newGrid.pageSize
        store.clampPage()
        refreshSnapshot()
    }

    /// 按磁盘现状同步程序列表。拖拽中 / 翻页中 / 弹窗开着时先跳过，
    /// 免得刷新把正在进行的排序或文件夹内容打乱；下次事件会再补上。
    private func refreshAppsIfIdle() {
        guard !iconDragging, pagingPhase != .dragging, !showSettings,
              openedFolder == nil else { return }
        store.refreshInstalledApps()
    }

    // MARK: - 顶部
    private var topBar: some View {
        ZStack {
            searchField.opacity(store.isEditingIcons ? 0 : 1).allowsHitTesting(!store.isEditingIcons).accessibilityHidden(store.isEditingIcons)
            HStack {
                Spacer()
                Button {
                    if store.isEditingIcons { store.isEditingIcons = false }
                    else { withAnimation(LauncherMotion.panelIn) { showSettings = true } }
                } label: {
                    Image(systemName: store.isEditingIcons ? "checkmark" : "gearshape.fill")
                        .font(.system(size: 15))
                        .foregroundColor(.white.opacity(0.75))
                        .frame(width: store.isEditingIcons ? 62 : 32, height: 32)
                        .glassSurface(intensity: CGFloat(settings.glassIntensity),
                                      cornerRadius: store.isEditingIcons ? 16 : 10)
                        .accessibilityLabel(store.isEditingIcons ? "完成编辑" : "设置")
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 34)
        }
    }

    private var searchField: some View {
        HStack(spacing: 9) {
            Image(systemName: "magnifyingglass")
                .foregroundColor(.white.opacity(0.65))
                .font(.system(size: 14))
            TextField("搜索", text: $store.searchText)
                .textFieldStyle(.plain)
                .font(.system(size: 14))
                .foregroundColor(.white)
                .focused($searchFocused)
            if !store.searchText.isEmpty {
                CircleXButton {
                    store.searchText = ""
                    searchFocused = true
                }
                .accessibilityLabel("清空搜索")
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .frame(maxWidth: 400)
        .glassSurface(intensity: CGFloat(settings.glassIntensity), cornerRadius: 12)
    }

    // MARK: - 几何
    private struct Metrics {
        let icon: CGFloat, cw: CGFloat, ch: CGFloat
        let gw: CGFloat, gh: CGFloat
        let leftPad: CGFloat, topPad: CGFloat, stride: CGFloat
    }

    private var mainGridIconSize: CGFloat {
        if settings.multiPage {
            return metrics(width: areaSize.width, height: areaSize.height).icon
        }
        return CGFloat(settings.iconSize)
    }

    private func metrics(width w: CGFloat, height h: CGFloat) -> Metrics {
        let iconSize = CGFloat(settings.iconSize)
        let cw = settings.grid.cellWidth(w)
        let ch = settings.grid.cellHeight(h)
        let icon = GridMetrics.displayIcon(iconSize: iconSize, cellWidth: cw, cellHeight: settings.grid.iconHeight(ch, categories: settings.showCategories, paged: settings.multiPage))
        let gw = CGFloat(settings.grid.columns) * cw
        let gh = CGFloat(settings.grid.rows) * ch
        return Metrics(
            icon: icon, cw: cw, ch: ch, gw: gw, gh: gh,
            leftPad: (w - gw) / 2,
            topPad: max(0, (h - gh) / 2),
            stride: w + pagingPageGap(iconSpacing: cw - icon)
        )
    }

    /// 把「拖出文件夹时的松手点」换算成全局扁平索引；
    /// 插到该索引会让该位置及之后的图标依次后移，即挤开效果。
    private func insertionIndex(for point: CGPoint) -> Int? {
        let f = gridFrameInRoot
        guard f.width > 1, f.height > 1 else { return nil }
        let x = point.x - f.minX
        let y = point.y - f.minY
        // 只把「拖到网格左 / 上方之外」当作放弃；右 / 下方（例如压在
        // 页码点或底部留白）一律吸附到最后一格，避免松手后图标凭空回到
        // 文件夹旁边、看起来像没拖成功。
        guard x >= 0, y >= 0 else { return nil }
        let cw = f.width / CGFloat(settings.grid.columns)
        let ch = f.height / CGFloat(settings.grid.rows)
        let col = min(settings.grid.columns - 1, max(0, Int(x / cw)))
        let row = min(settings.grid.rows - 1, max(0, Int(y / ch)))
        return store.page * store.pageSize + row * settings.grid.columns + col
    }

    /// 拖图标到网格左右边缘：悬停 0.45s 后翻到相邻页，继续停留则继续翻
    private func handlePageEdge(_ edge: DragEdge?) {
        edgeTimer?.cancel()
        edgeTimer = nil
        guard let edge, draggedID != nil, settings.multiPage,
              edge == .left || edge == .right else { return }
        let dir = edge == .right ? 1 : -1
        let t = DispatchSource.makeTimerSource(queue: .main)
        t.schedule(deadline: .now() + .milliseconds(450),
                   repeating: .milliseconds(750))
        t.setEventHandler {
            guard self.draggedID != nil else {
                self.edgeTimer?.cancel()
                self.edgeTimer = nil
                return
            }
            self.crossPageDrag(to: self.store.page + dir)
        }
        edgeTimer = t
        t.resume()
    }

    /// 跨页移动：先切页、再把被拖项挪到新页。顺序不能反 ——
    /// 否则切页前当前页会短暂不含被拖项，DraggableGrid 会清掉拖拽状态。
    private func crossPageDrag(to newPage: Int) {
        guard let id = draggedID, newPage >= 0, newPage < store.pageCount,
              !crossAnimating else { return }
        crossAnimating = true
        let m = metrics(width: areaSize.width, height: areaSize.height)
        let dir: CGFloat = newPage > store.page ? -1 : 1
        // 下一页从右侧滑入、上一页从左侧滑入，与 animateToPage 的方向和时长一致
        let startOffset = -dir * m.stride * 0.35
        store.commitPage(newPage)
        store.relocate(itemID: id, toGlobalIndex: newPage * store.pageSize)
        dragSwipe = 0
        // 动画交给渲染层（只改 2 次 @State），主视图不会逐帧重算
        var tx = Transaction()
        tx.disablesAnimations = true
        withTransaction(tx) { crossSlide = startOffset }
        DispatchQueue.main.async {
            withAnimation(LauncherMotion.reflow, completionCriteria: .logicallyComplete) {
                self.crossSlide = 0
            } completion: {
                self.crossAnimating = false
            }
        }
    }

    private func currentPageView(drawsIcons: Bool) -> some View {
        DraggableGrid(
            store: store,
            settings: settings,
            iconDragging: $iconDragging,
            draggedID: $draggedID,
            showsDragPresentation: $showsDragPresentation,
            drawsIcons: drawsIcons,
            onPageEdge: { edge in handlePageEdge(edge) },
            externalDropIndex: externalDropIndex,
            pageItems: store.pageItems(store.page),
            page: store.page,
            onOpenFolder: { name, items in
                searchFocused = false
                folderDraft = nil
                folderPulledOut = false
                withAnimation(LauncherMotion.panelIn) {
                    openedFolder = (name, items)
                }
            }
        )
        // 刻意不加 .id(page)：跨页拖动时保持视图身份，长按+拖动手势才不会中断
    }

    /// 进入分页时冻结三页内容；拖动全程只读 motion.offset，不重建图标
    private func refreshSnapshot(preparing target: Int? = nil) {
        let m = metrics(width: areaSize.width, height: areaSize.height)
        let p = store.page
        let destination = target ?? p
        func snapshotPage(_ index: Int) -> PagingSnapshotPage {
            PagingSnapshotPage(index: index, items: store.pageItems(index))
        }
        let previous = p > 0 ? snapshotPage(destination < p ? destination : p - 1) : nil
        let current = snapshotPage(p)
        let next = p + 1 < store.pageCount ? snapshotPage(destination > p ? destination : p + 1) : nil
        if let existing = pagingSnapshot,
           existing.page == p, existing.grid == settings.grid,
           existing.darkLabels == darkAppLabels, existing.editing == store.isEditingIcons,
           existing.prev == previous,
           existing.current == current,
           existing.next == next,
           existing.icon == m.icon, existing.cw == m.cw, existing.ch == m.ch,
           existing.width == areaSize.width, existing.height == areaSize.height,
           existing.stride == m.stride {
            return
        }
        pagingRevision += 1
        pagingSnapshot = PagingSnapshot(
            revision: pagingRevision,
            page: p,
            grid: settings.grid,
            darkLabels: darkAppLabels, editing: store.isEditingIcons,
            prev: previous,
            current: current,
            next: next,
            icon: m.icon, cw: m.cw, ch: m.ch,
            width: areaSize.width, height: areaSize.height,
            stride: m.stride
        )
    }

    private func beginPaging(phase: PagingPhase, preparing target: Int? = nil) {
        refreshSnapshot(preparing: target)
        motion.offset = 0
        pagingPhase = phase
    }

    private func endPaging() {
        motion.stopFrames()
        pagingPhase = .idle
        indicatedPage = nil
        motion.resetOffset()
        // 让上一轮滚动的「停止判定」回调全部失效，避免紧接着新手势时被旧回调清场
        motion.generation += 1
    }

    private func finishPageTransition() {
        // 更新快照前不把旧画布移回原位。下一次 NSView 更新同时安装新快照和位移。
        indicatedPage = nil
        motion.resetOffsetWithoutRendering()
        pagingPhase = .idle
        refreshSnapshot()
    }

    private func resetPagingInput() {
        dragSwipe = 0
        dragScrollDidTurn = false
        endPaging()
    }

    private func pagingArea(width w: CGFloat, height h: CGFloat) -> some View {
        let canShowCanvas = visibility.retainsCanvas && settings.multiPage
            && store.pageCount > 1 && pagingSnapshot != nil
        // 保持 PagingCanvas 在静止与翻页态连续绘制，避免翻页起步时发生 opacity(0→1) 与视图切换导致动画丢帧/僵硬；
        // 仅在图标拖拽或文件夹拖出时交由 DraggableGrid 绘制。
        let dragOwnsGrid = iconDragging || showsDragPresentation || externalDropIndex != nil || crossAnimating
        let showCanvas = canShowCanvas && !dragOwnsGrid && (pagingPhase.isActive || !store.isEditingIcons)
        return ZStack(alignment: .topLeading) {
            launcherMenuSurface
                .allowsHitTesting(!pagingPhase.isActive)
            if canShowCanvas, let snap = pagingSnapshot {
                PagingCanvas(snap: snap, motion: motion)
                    .frame(width: w, height: h)
                    .opacity(showCanvas ? 1 : 0)
                    .animation(nil, value: showCanvas)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }

            currentPageView(drawsIcons: visibility.retainsCanvas && !showCanvas)
                .offset(x: crossSlide)
                .allowsHitTesting(!pagingPhase.isActive)
        }
        .frame(width: w, height: h, alignment: .topLeading)
        .contentShape(Rectangle())
        .simultaneousGesture(pagingGesture(width: w, height: h))
        .onChange(of: settings.backgroundMode) { _, _ in refreshWallpaper() }
        .onChange(of: iconDragging) { _, active in if active { resetPagingInput() } }
        .onChange(of: store.isEditingIcons) { _, _ in refreshSnapshot() }
        .onChange(of: darkAppLabels) { _, _ in refreshSnapshot() }
        .onChange(of: settings.iconSize) { _, _ in
            resetPagingInput()
            refreshSnapshot()
        }
        .onChange(of: store.page) { _, _ in
            if !pagingPhase.isActive { refreshSnapshot() }
        }
        .onChange(of: store.searchText) { _, _ in
            if !pagingPhase.isActive { refreshSnapshot() }
        }
        .onChange(of: store.selectedCategory) { _, _ in
            if !pagingPhase.isActive { refreshSnapshot() }
        }
        .onReceive(store.$items.dropFirst()) { _ in
            DispatchQueue.main.async {
                if !pagingPhase.isActive { refreshSnapshot() }
            }
        }
    }

    private func pagingGesture(width w: CGFloat, height h: CGFloat) -> some Gesture {
        return DragGesture(minimumDistance: 12)
            .onChanged { v in
                guard settings.multiPage, store.pageCount > 1,
                      !iconDragging, !pagingLocked, !pagingPhase.isSettling else { return }
                let t = v.translation
                guard abs(t.width) > abs(t.height) * 1.3 else { return }
                if pagingPhase != .dragging {
                    beginPaging(phase: .dragging)
                }
                let x = pagingBoundaryOffset(t.width, page: store.page,
                                             pageCount: store.pageCount, resistance: 0.3)
                var tx = Transaction()
                tx.disablesAnimations = true
                withTransaction(tx) { motion.offset = x }
            }
            .onEnded { _ in
                guard settings.multiPage, pagingPhase == .dragging, !pagingLocked else { return }
                settlePaging()
            }
    }

    private func delta(from note: Notification) -> CGFloat {
        if let v = note.object as? CGFloat { return v }
        if let n = note.object as? NSNumber { return CGFloat(n.doubleValue) }
        return 0
    }

    /// 连续滚动只预览相邻页，收到结束事件后才提交页码。
    private func handleScroll(_ delta: CGFloat) {
        guard settings.multiPage, store.pageCount > 1, !pagingLocked,
              delta.isFinite, delta != 0 else { return }
        if iconDragging {
            guard !dragScrollDidTurn, !crossAnimating else { return }
            dragSwipe += delta
            if abs(dragSwipe) > 140 {
                dragScrollDidTurn = true
                crossPageDrag(to: store.page + (dragSwipe < 0 ? 1 : -1))
            }
            return
        }
        guard prepareScrollPreview() else { return }
        let stride = metrics(width: areaSize.width, height: areaSize.height).stride
        let intended = motion.scrollPreviewTarget ?? motion.offset
        let next = pagingScrollOffset(intended + delta, page: store.page,
                                      pageCount: store.pageCount, stride: stride)
        moveScrollPreview(to: next, stride: stride)
    }

    private func prepareScrollPreview() -> Bool {
        switch pagingPhase {
        case .dragging, .settling(fromScroll: false):
            return false
        case .settling(fromScroll: true):
            motion.stopFrames()
            motion.generation += 1
            let stride = metrics(width: areaSize.width, height: areaSize.height).stride
            if let pending = indicatedPage, pending != store.page {
                let oldPage = store.page
                let shifted = min(stride, max(-stride, motion.offset + CGFloat(pending - oldPage) * stride))
                store.commitPage(pending)
                refreshSnapshot()
                // 新快照和重基后的偏移由画布一起应用，避免旧快照先跳一帧。
                motion.setOffsetWithoutRendering(shifted)
                // 逻辑起点归零：保持当前视觉位置 shifted 平滑追赶，但不把残余位移当成手势起点吃掉新滚动
                motion.previewScroll(to: 0, stride: stride)
            }
            pagingPhase = .scrollPreview
            return true
        case .idle:
            beginPaging(phase: .scrollPreview)
            return true
        case .scrollPreview:
            return true
        }
    }

    private func handlePageStep(_ note: Notification) {
        guard let step = note.object as? Int, step != 0, !pagingLocked else { return }
        if iconDragging {
            guard note.userInfo?["wheel"] as? Bool == true, !crossAnimating else { return }
            crossPageDrag(to: store.page + step)
        } else {
            animateToPage((indicatedPage ?? store.page) + step)
        }
    }

    private func moveScrollPreview(to offset: CGFloat, stride: CGFloat) {
        let page = pagingDestination(page: store.page, pageCount: store.pageCount,
                                     offset: offset, stride: stride, cancelled: false, fromScroll: true)
        if indicatedPage != page { indicatedPage = page }
        motion.previewScroll(to: offset, stride: stride)
    }

    private func settlePaging(cancelled: Bool = false, fromScroll: Bool = false) {
        pagingPhase = .settling(fromScroll: fromScroll)
        let m = metrics(width: areaSize.width, height: areaSize.height)
        let intendedOffset = motion.scrollPreviewTarget ?? motion.offset
        motion.clearScrollPreview()
        let target = pagingDestination(page: store.page, pageCount: store.pageCount,
                                       offset: intendedOffset, stride: m.stride,
                                       cancelled: cancelled, fromScroll: fromScroll)
        indicatedPage = target
        let settle = CGFloat(store.page - target) * m.stride
        let g = motion.generation
        let duration = fromScroll ? pagingScrollSettleDuration(from: motion.offset, to: settle, stride: m.stride)
            : pagingDragSettleDuration
        motion.animateOffset(to: settle, duration: duration, jelly: jelly,
                             generation: g, carriesScrollVelocity: fromScroll) {
            guard self.motion.generation == g else { return }
            if target != store.page { store.commitPage(target) }
            self.finishPageTransition()
        }
    }

    /// 方向键 / 点页码点 / 有齿滚轮：支持连续快速触发，动画未结束时无缝接续滑向新目标页。
    private func animateToPage(_ target: Int) {
        let clamped = min(max(target, 0), store.pageCount - 1)
        guard settings.multiPage, pagingPhase != .dragging,
              clamped != (indicatedPage ?? store.page) else { return }
        let stride = metrics(width: areaSize.width, height: areaSize.height).stride
        if pagingPhase.isActive {
            motion.stopFrames()
            motion.clearScrollPreview()
            let anchor = indicatedPage ?? store.page
            let oldPage = store.page
            let shifted = min(stride, max(-stride, motion.offset + CGFloat((anchor - oldPage).signum()) * stride))
            if anchor != oldPage { store.commitPage(anchor) }
            refreshSnapshot(preparing: clamped)
            motion.setOffsetWithoutRendering(shifted)
            pagingPhase = .settling(fromScroll: false)
        } else {
            beginPaging(phase: .settling(fromScroll: false), preparing: clamped)
        }
        let anchor = store.page
        let end = clamped == anchor ? 0 : CGFloat((anchor - clamped).signum()) * stride
        indicatedPage = clamped
        motion.generation += 1
        let g = motion.generation
        motion.animateOffset(to: end, duration: pagingStepDuration, jelly: 0, generation: g, usesStepCurve: true) {
            guard self.motion.generation == g else { return }
            if clamped != self.store.page { self.store.commitPage(clamped) }
            self.finishPageTransition()
        }
    }

    // MARK: - 底部页码点
    private var pageDots: some View {
        HStack(spacing: 9) {
            ForEach(0..<store.pageCount, id: \.self) { i in
                let active = i == (indicatedPage ?? store.page)
                Circle()
                    .fill(active ? Color.white : Color.white.opacity(0.30))
                    .frame(width: active ? 8 : 7, height: active ? 8 : 7)
                    .overlay(
                        Circle().stroke(Color.white.opacity(active ? 0.9 : 0.12), lineWidth: 0.8)
                    )
                    .shadow(color: .black.opacity(0.35), radius: 1, y: 0.5)
                    .frame(width: 8, height: 8)
                    .contentShape(Circle().size(CGSize(width: 16, height: 16)))
                    .onTapGesture { animateToPage(i) }
            }
        }
    }
}

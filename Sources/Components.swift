import SwiftUI
import AppKit
import Combine

/// 设置页 / 文件夹面板的圆形关闭按钮：官方液态玻璃圆底 + 深灰叉。
/// 不用 SF Symbol 的 `xmark.circle.fill`：它的叉是挖空的，压在浅色内容上
/// 会连叉一起糊掉。自绘叉在任何底色上都清晰。
struct CircleXButton: View {
    var size: CGFloat = 19
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            ZStack {
                Circle().fill(Color.white.opacity(0.06))
                XMarkShape()
                    .stroke(Color(white: 0.20, opacity: 0.9),
                            style: StrokeStyle(lineWidth: size * 0.10,
                                               lineCap: .round))
                    .padding(size * 0.33)
            }
            .frame(width: size, height: size)
            .glassSurface(intensity: 0.7, cornerRadius: size / 2)
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
    }
}

@MainActor
func folderNameInput(_ name: String, in alert: NSAlert) -> NSTextField {
    let container = NSView(frame: NSRect(x: 0, y: 0, width: 242, height: 28))
    container.wantsLayer = true
    container.layer?.backgroundColor = NSColor.textBackgroundColor.cgColor
    container.layer?.cornerRadius = 7
    let field = NSTextField(frame: NSRect(x: 7, y: 4, width: 205, height: 20))
    field.isBordered = false
    field.drawsBackground = false
    field.stringValue = name
    let clear = NSHostingView(rootView: CircleXButton { [weak field] in
        guard let field else { return }
        field.stringValue = ""
        field.currentEditor()?.string = ""
        field.window?.makeFirstResponder(field)
    }.accessibilityLabel("清空名称"))
    clear.frame = NSRect(x: 216, y: 4, width: 19, height: 19)
    container.addSubview(field)
    container.addSubview(clear)
    alert.accessoryView = container
    alert.window.initialFirstResponder = field
    return field
}


private struct XMarkShape: Shape {
    func path(in rect: CGRect) -> Path {
        var p = Path()
        p.move(to: CGPoint(x: rect.minX, y: rect.minY))
        p.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
        p.move(to: CGPoint(x: rect.maxX, y: rect.minY))
        p.addLine(to: CGPoint(x: rect.minX, y: rect.maxY))
        return p
    }
}

/// 分类 pills（可点击筛选）
struct CategoryPills: View {
    @ObservedObject var store: LaunchpadStore
    @ObservedObject var settings = SettingsStore.shared

    private let categories = [
        "开发者工具", "工具", "效率与财务", "社交",
        "娱乐", "信息与阅读", "创意", "其他",
    ]

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            // 不再用 GlassEffectContainer：融合渲染会把胶囊里的文字一起
            // 卷进折射层，字看起来发虚。每颗胶囊各自一块玻璃更清晰。
            pillsRow
                .padding(.horizontal, 34)
                // 给选中态的投影 / 轻微放大留出空间，别被 ScrollView 裁掉
                .padding(.vertical, 8)
        }
    }

    private var pillsRow: some View {
        HStack(spacing: 8) {
            pill("全部", selected: store.selectedCategory == nil) {
                store.selectedCategory = nil
                store.page = 0
            }
            ForEach(categories, id: \.self) { cat in
                pill(cat, selected: store.selectedCategory == cat) {
                    store.selectedCategory = cat
                    store.page = 0
                }
            }
        }
    }

    private func pill(_ title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 12.5, weight: selected ? .semibold : .regular))
                .foregroundColor(selected ? Color.black.opacity(0.88)
                                          : Color.white.opacity(0.88))
                // 白底上的深色字不能再叠暗影，否则边缘发虚
                .shadow(color: selected ? .clear : .black.opacity(0.42),
                        radius: 0.8, y: 0.4)
                .padding(.horizontal, 14)
                .padding(.vertical, 7)
                .background {
                    if selected {
                        // 选中态做成实心亮胶囊 + 深色文字，与液态玻璃强度无关。
                        // 旧版只把 intensity 乘 1.4，强度拉到 0 时两者完全一样，
                        // 用户就看不到「当前选中的是哪一个」。
                        Capsule(style: .continuous)
                            .fill(Color.white.opacity(0.94))
                            .overlay(
                                Capsule(style: .continuous)
                                    .stroke(Color.white.opacity(0.95), lineWidth: 1)
                            )
                            .shadow(color: .black.opacity(0.32), radius: 7, y: 2)
                    } else {
                        // 未选中：保持官方液态玻璃，字体仍是白色
                        RoundedRectangle(cornerRadius: 20, style: .continuous)
                            .fill(Color.white.opacity(0.03))
                            .glassSurface(intensity: CGFloat(settings.glassIntensity) * 0.8,
                                          cornerRadius: 20, interactive: false)
                    }
                }
        }
        .buttonStyle(.plain)
        .scaleEffect(selected ? 1.04 : 1)
        .animation(LauncherMotion.selection, value: selected)
    }
}

private struct FolderPageFrame {
    var page = 0
    var target: Int?
}

private final class FolderTrackOffset: ObservableObject {
    @Published var value: CGFloat = 0
}

private final class FolderPageTrack: ObservableObject {
    @Published var frame = FolderPageFrame()
    let offset = FolderTrackOffset()
}

private struct FolderTrackTranslation: ViewModifier {
    @ObservedObject var offset: FolderTrackOffset

    func body(content: Content) -> some View {
        content.offset(x: offset.value)
    }
}

private struct FolderPages<Page: View>: View {
    @ObservedObject var track: FolderPageTrack
    let count: Int
    let width: CGFloat
    let height: CGFloat
    let stride: CGFloat
    @ViewBuilder let pageContent: (Int) -> Page

    var body: some View {
        let frame = track.frame
        let page = min(frame.page, count - 1)
        let neighbors = Array(max(0, page - 1)...min(count - 1, page + 1))
        let target = frame.target ?? page
        let direction = target > page ? 1 : -1
        let pages = neighbors.contains(target)
            ? neighbors
            : neighbors.map { $0 == page + direction ? target : $0 }
        ZStack(alignment: .topLeading) {
            ForEach(pages, id: \.self) { index in
                let distance = index == target ? min(1, max(-1, index - page)) : index - page
                pageContent(index)
                    .frame(width: width, height: height, alignment: .top)
                    .offset(x: CGFloat(distance) * stride)
                    .transition(.identity)
                    .allowsHitTesting(index == page)
            }
        }
        .frame(width: width, height: height, alignment: .topLeading)
        .modifier(FolderTrackTranslation(offset: track.offset))
        .clipped()
    }
}

enum FolderLayout {
    static let columns = 5
    static let rows = 3
    static let capacity = columns * rows

    static func pages(_ count: Int) -> Int { max(1, (count + capacity - 1) / capacity) }

    static func range(page: Int, count: Int) -> Range<Int> {
        let start = min(count, max(0, page) * capacity)
        return start..<min(start + capacity, count)
    }

    static func slot(page: Int, row: Int, column: Int) -> Int {
        page * capacity + min(rows - 1, max(0, row)) * columns + min(columns - 1, max(0, column))
    }
}

/// 文件夹独立分页，主网格选择单页滚动时也保持五列三行。
struct FolderPanel: View {
    let name: String
    let items: [AppItem]
    @ObservedObject var store: LaunchpadStore
    @ObservedObject var settings = SettingsStore.shared
    let iconSize: CGFloat
    @Binding var pulledOut: Bool
    @Binding var nameDraft: String?
    @FocusState private var titleFocused: Bool
    var onClose: () -> Void
    /// 拖出成功后的关闭：不走消失动画，面板直接移除
    var onCloseImmediate: () -> Void = {}
    /// 拖离文件夹的过程中持续上报位置（根窗口坐标系），nil 表示清除落点预览
    var onPullDrag: (AppItem, CGPoint?) -> Void
    /// 松手：把应用插入当前落点
    var onPullEnd: (AppItem, CGPoint) -> Void
    /// 点击标题重命名后，通知上层同步面板标题
    var onRenamed: (String) -> Void

    private let cols = FolderLayout.columns
    private let columnSpacing: CGFloat = 12
    private let rowSpacing: CGFloat = 6
    private let topInset: CGFloat = 17
    private let titleHeight: CGFloat = 48
    private let titleGap: CGFloat = 14
    private var columnWidth: CGFloat { max(88, iconSize + 26) }
    private var pageW: CGFloat { CGFloat(cols) * (columnWidth + columnSpacing) - columnSpacing }
    private var panelW: CGFloat { pageW + 48 }
    private var rowStride: CGFloat { iconSize + 33 + rowSpacing }
    private var pageStride: CGFloat { pageW + pagingPageGap(iconSpacing: columnWidth + columnSpacing - iconSize) }
    private var contentH: CGFloat { CGFloat(FolderLayout.rows) * rowStride + topInset }
    private var effectivePanelH: CGFloat {
        titleHeight + titleGap + contentH + (folderPageCount > 1 ? 26 : 12)
    }

    @State private var folderPage = 0
    @State private var folderTrack = FolderPageTrack()
    @State private var folderMotion = PagingMotion()
    @State private var folderPageDragging = false
    @State private var folderSettling = false
    @State private var scrollSettling = false
    @State private var indicatedPage: Int?
    @State private var draggingApp: AppItem?
    @State private var dragPoint: CGPoint = .zero
    /// 面板内排序用的本地顺序（松手才写回 store）
    @State private var localItems: [AppItem] = []
    /// 图标是否已拖出面板（此时弹窗收起，网格接管落点）
    /// 面板出现时间：忽略「点开文件夹的那一下」落在遮罩上导致的立即关闭
    @State private var appearedAt = Date.distantPast
    /// 拖出面板时最后一次事件时间：手势被系统取消后强制收尾，避免浮层卡住
    @State private var lastPullAt = Date.distantPast
    /// 最后一次拖动位置（根窗口坐标系）。手势被取消时用这个点完成落点，
    /// 不会拿不到 onEnded 的 location 而把图标永远留在半空。
    @State private var lastPullPoint: CGPoint = .zero
    /// 一次拖拽只允许收尾一次：onEnded 与定时器兜底可能同时到达
    @State private var pullFinalized = false
    /// 拖出成功、面板正在消失：只有这时才整体关闭点击命中
    @State private var dismissing = false
    private let pullTicker = Timer.publish(every: 0.1, on: .main, in: .common).autoconnect()

    private var displayItems: [AppItem] { localItems.isEmpty ? items : localItems }

    private var folderPageCount: Int { FolderLayout.pages(displayItems.count) }

    private var activePage: Int { min(folderPage, folderPageCount - 1) }
    private var folderOffset: CGFloat { folderTrack.offset.value }

    private func items(onPage p: Int) -> [AppItem] {
        Array(displayItems[FolderLayout.range(page: p, count: displayItems.count)])
    }

    private var canPage: Bool {
        nameDraft == nil && folderPageCount > 1 && draggingApp == nil && !dismissing && store.removal == nil
    }

    private func stopFolderPaging() {
        folderMotion.stopFrames()
        folderMotion.generation += 1
        setFolderPosition(page: activePage, offset: 0)
        folderMotion.offset = 0
        folderMotion.clearScrollPreview()
        indicatedPage = nil
        folderPageDragging = false
        folderSettling = false
        scrollSettling = false
    }

    private func setFolderPosition(page: Int, offset: CGFloat) {
        var transaction = Transaction(animation: nil)
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            if page != folderPage { folderPage = page }
            folderTrack.frame = FolderPageFrame(page: page)
            folderTrack.offset.value = offset
        }
    }

    private func animateFolderPage(to target: Int, offset: CGFloat, duration: TimeInterval,
                                   fromScroll: Bool = false, usesStepCurve: Bool = false) {
        scrollSettling = fromScroll
        folderSettling = true
        indicatedPage = target
        if abs(target - activePage) > 1 { folderTrack.frame.target = target }
        folderMotion.generation += 1
        folderMotion.animateOffset(to: offset, duration: duration, jelly: 0,
                                   generation: folderMotion.generation,
                                   usesStepCurve: usesStepCurve, carriesScrollVelocity: fromScroll) {
            setFolderPosition(page: target, offset: 0)
            folderMotion.offset = 0
            folderSettling = false
            scrollSettling = false
            indicatedPage = nil
        }
    }

    private func switchFolderPage(to target: Int) {
        guard canPage, !folderPageDragging,
              target >= 0, target < folderPageCount, target != (indicatedPage ?? activePage) else { return }
        if folderSettling, let pending = indicatedPage {
            folderMotion.stopFrames()
            let shift = CGFloat((pending - activePage).signum()) * pageStride
            let offset = folderMotion.offset + shift
            setFolderPosition(page: pending, offset: offset)
            folderMotion.offset = offset
        }
        folderMotion.clearScrollPreview()
        let offset = CGFloat((activePage - target).signum()) * pageStride
        animateFolderPage(to: target, offset: offset, duration: pagingStepDuration, usesStepCurve: true)
    }

    private func prepareScrollPreview() -> Bool {
        guard canPage, !folderPageDragging, !folderSettling || scrollSettling else { return false }
        if scrollSettling {
            folderMotion.stopFrames()
            folderMotion.generation += 1
            setFolderPosition(page: activePage, offset: folderMotion.offset)
            folderSettling = false
            scrollSettling = false
        }
        return true
    }

    private func moveFolderPage(by delta: CGFloat) {
        guard delta.isFinite, delta != 0, prepareScrollPreview() else { return }
        let intended = folderMotion.scrollPreviewTarget ?? folderMotion.offset
        moveScrollPreview(to: pagingScrollOffset(intended + delta, page: activePage,
                                                pageCount: folderPageCount, stride: pageStride))
    }

    private func moveScrollPreview(to offset: CGFloat) {
        let page = pagingDestination(page: activePage, pageCount: folderPageCount,
                                     offset: offset, stride: pageStride, cancelled: false, fromScroll: true)
        if indicatedPage != page { indicatedPage = page }
        folderMotion.previewScroll(to: offset, stride: pageStride)
    }

    private func settleFolderPage(fromScroll: Bool = false, cancelled: Bool = false) {
        let intendedOffset = folderMotion.scrollPreviewTarget ?? folderOffset
        folderMotion.clearScrollPreview()
        let target = pagingDestination(page: activePage, pageCount: folderPageCount,
                                       offset: intendedOffset, stride: pageStride,
                                       cancelled: cancelled, fromScroll: fromScroll)
        folderPageDragging = false
        let end = CGFloat(activePage - target) * pageStride
        let duration = fromScroll ? pagingScrollSettleDuration(from: folderOffset, to: end, stride: pageStride)
            : pagingDragSettleDuration
        animateFolderPage(to: target, offset: end, duration: duration, fromScroll: fromScroll)
    }

    private func scrollDelta(_ note: Notification) -> CGFloat {
        if let v = note.object as? CGFloat { return v }
        if let n = note.object as? NSNumber { return CGFloat(n.doubleValue) }
        return 0
    }

    /// 面板在根窗口坐标系中的矩形（外扩 12pt 避免边缘误判）
    private func panelRect() -> CGRect {
        let win = NSApp.windows.first(where: { $0.frame.width >= 600 })?.contentView?.bounds
            ?? CGRect(x: 0, y: 0, width: 900, height: 640)
        return CGRect(x: (win.width - panelW) / 2,
                      y: (win.height - effectivePanelH) / 2,
                      width: panelW, height: effectivePanelH).insetBy(dx: -12, dy: -12)
    }

    /// 面板内拖动：按分页网格把图标插到指针所在格子，实时重排
    private func reorderInside(app: AppItem, point: CGPoint) {
        let r = panelRect()
        let lx = point.x - r.midX + pageW / 2
        let ly = point.y - r.minY - 12 - titleHeight - titleGap - topInset
        guard lx >= 0, ly >= 0 else { return }
        let col = min(cols - 1, max(0, Int(lx / (columnWidth + columnSpacing))))
        let row = max(0, Int(ly / rowStride))
        let target = min(FolderLayout.slot(page: activePage, row: row, column: col), max(0, displayItems.count - 1))
        var arr = displayItems
        guard let from = arr.firstIndex(where: { $0.id == app.id }), from != target else { return }
        let moved = arr.remove(at: from)
        arr.insert(moved, at: min(target, arr.count))
        localItems = arr
    }

    /// 一次拖动的唯一收尾入口。
    /// onEnded 与「鼠标已松开」定时器都会调它，用 pullFinalized 去重。
    /// 面板在拖出时会缩放 / 淡出，SwiftUI 有时会直接取消手势、不给 onEnded，
    /// 这时定时器仍会兜底完成落点并关闭面板，图标不会卡在半空。
    private func finishPull() {
        guard let app = draggingApp, !pullFinalized else { return }
        pullFinalized = true
        let point = lastPullPoint
        let wasOut = pulledOut
        if wasOut {
            dismissing = true
            // 松手的 mouseUp 会落到主网格图标上：先上锁，
            // 免得它把目标应用启动 / 把另一个文件夹打开。
            store.suppressGridTapUntil = Date().addingTimeInterval(0.5)
            onPullDrag(app, nil)
            onPullEnd(app, point)
            onCloseImmediate()
        } else {
            onPullDrag(app, nil)
            store.reorderFolder(name, order: displayItems.map { $0.id })
        }
        draggingApp = nil
        // 拖出成功时面板正在被移除：不要把 pulledOut 复位。
        // 否则 .animation(value: pulledOut) 会把面板从 0.6 / 透明弹回
        // 1 / 不透明，遮罩也跟着从全透明跳回半透明，紧接着播放关闭淡出
        // —— 就是用户看到的「文件夹窗口闪一下」。
        if !wasOut { pulledOut = false }
    }

    private func commitTitle() {
        guard let draft = nameDraft else { return }
        let new = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        nameDraft = nil
        guard !new.isEmpty, new != name, store.folders[new] == nil,
              store.folders[name] != nil else { return }
        store.renameFolder(name, to: new)
        onRenamed(new)
    }

    private var folderTitle: some View {
        HStack(spacing: 10) {
            if nameDraft != nil {
                TextField("文件夹名称", text: Binding(
                    get: { nameDraft ?? name },
                    set: { if nameDraft != nil { nameDraft = $0 } }
                ))
                .textFieldStyle(.plain)
                .focused($titleFocused)
                .onAppear { titleFocused = true }
                .onSubmit { commitTitle() }
            } else {
                Button { nameDraft = name } label: {
                    Text(name).lineLimit(1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("点击重命名文件夹")
            }
            if store.isEditingIcons || nameDraft != nil {
                CircleXButton {
                    nameDraft = ""
                    titleFocused = true
                }
                .accessibilityLabel("清空文件夹名称")
            } else {
                CircleXButton(action: onClose).accessibilityLabel("关闭文件夹")
            }
        }
        .font(.system(size: 21, weight: .semibold))
        .foregroundStyle(.white)
        .padding(.horizontal, 21)
        .frame(width: panelW + 18, height: titleHeight)
        .background { FolderGlass(radius: titleHeight / 2, intensity: settings.glassIntensity) }
    }

    private var folderPagingGesture: some Gesture {
        DragGesture(minimumDistance: 12)
            .onChanged { value in
                let translation = value.translation
                guard canPage, !folderSettling,
                      abs(translation.width) > abs(translation.height) * 1.3 else { return }
                if !folderPageDragging {
                    stopFolderPaging()
                    folderPageDragging = true
                }
                folderMotion.offset = pagingBoundaryOffset(translation.width, page: activePage,
                                                           pageCount: folderPageCount, resistance: 0.3)
            }
            .onEnded { _ in
                guard canPage, folderPageDragging else { return }
                settleFolderPage()
            }
    }

    private func folderIconDrag(_ app: AppItem) -> some Gesture {
        LongPressGesture(minimumDuration: GridMetrics.iconDragHoldDuration)
            .sequenced(before: DragGesture(minimumDistance: 0,
                                           coordinateSpace: .named("launchpadRoot")))
            .onChanged { value in
                guard case .second(_, let drag?) = value else { return }
                if draggingApp == nil {
                    stopFolderPaging()
                    pullFinalized = false
                    dismissing = false
                }
                draggingApp = app
                dragPoint = drag.location
                lastPullPoint = drag.location
                lastPullAt = Date()
                pulledOut = !panelRect().contains(drag.location)
                if pulledOut {
                    store.suppressGridTapUntil = Date().addingTimeInterval(0.5)
                    onPullDrag(app, drag.location)
                } else {
                    onPullDrag(app, nil)
                    reorderInside(app: app, point: drag.location)
                }
            }
            .onEnded { value in
                guard case .second(_, let drag?) = value else { return }
                lastPullPoint = drag.location
                finishPull()
            }
    }

    @ViewBuilder
    private func pageGrid(page: Int) -> some View {
        let list = items(onPage: page)
        ZStack(alignment: .topLeading) {
            ForEach(Array(list.enumerated()), id: \.element.id) { index, app in
                let x = CGFloat(index % cols) * (columnWidth + columnSpacing)
                let y = topInset + CGFloat(index / cols) * rowStride
                folderIcon(app)
                    .frame(width: columnWidth, height: rowStride - rowSpacing)
                    .position(x: x + columnWidth / 2, y: y + (rowStride - rowSpacing) / 2)
            }
        }
        .frame(width: pageW, height: contentH, alignment: .topLeading)
        .animation(LauncherMotion.reflow,
                   value: displayItems.map { $0.id })
    }

    private func folderIcon(_ app: AppItem) -> some View {
        let isDragging = draggingApp?.id == app.id
        return AppIconView(item: app, size: iconSize)
            .opacity(isDragging ? 0 : 1)
            .onTapGesture {
                // 拖出面板时松手的 mouseUp 也可能被当成一次点击
                guard !pulledOut, draggingApp == nil, !store.isEditingIcons else { return }
                AppLauncher.launch(app)
                onCloseImmediate()
            }
            .gesture(folderIconDrag(app))
            .modifier(EditingIcon(item: .app(app), size: iconSize,
                active: store.isEditingIcons, paused: store.removal != nil) {
                    store.removal = AppRemoval($0, folder: name)
                })
            .contextMenu {
                AppActionsMenu(app: app, store: store, folder: name,
                               afterOpen: onCloseImmediate, afterRemoval: onClose)
            }
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            Color.black.opacity(pulledOut ? 0 : 0.15)
                .ignoresSafeArea()
                // 拖出后这层全屏遮罩虽然透明，但仍会截获点击；
                // 一旦失手没关掉面板，整个主网格都会「点不动」。
                .allowsHitTesting(!pulledOut && draggingApp == nil)
                .onTapGesture {
                    guard !pulledOut, draggingApp == nil,
                          Date().timeIntervalSince(appearedAt) > 0.25 else { return }
                    if nameDraft != nil { commitTitle() } else { onClose() }
                }

            VStack(spacing: titleGap) {
                folderTitle

                VStack(spacing: 0) {
                    // 图标直接浮在面板的液态玻璃上，不再给格子 / 内容区垫矩形玻璃底片
                    FolderPages(track: folderTrack, count: folderPageCount,
                                width: pageW, height: contentH, stride: pageStride) { page in
                        pageGrid(page: page)
                    }
                    .frame(width: pageW, height: contentH)
                    .contentShape(Rectangle())
                    .simultaneousGesture(folderPagingGesture)
                    .padding(.horizontal, 24)

                    if folderPageCount > 1 {
                        HStack(spacing: 4) {
                            ForEach(0..<folderPageCount, id: \.self) { i in
                                Circle()
                                    .fill(i == (indicatedPage ?? activePage)
                                          ? Color.white.opacity(0.9)
                                          : Color.white.opacity(0.32))
                                    .frame(width: 7, height: 7)
                                    .padding(5)
                                    .contentShape(Rectangle())
                                    .onTapGesture {
                                        guard !pulledOut else { return }
                                        switchFolderPage(to: i)
                                    }
                            }
                        }
                        .frame(height: 26)
                    } else {
                        Color.clear.frame(height: 12)
                    }
                }
                .frame(width: panelW)
                .overlay {
                    if nameDraft != nil {
                        Color.clear.contentShape(Rectangle()).onTapGesture { commitTitle() }
                    }
                }
                .background { FolderGlass(radius: 42, intensity: settings.glassIntensity) }
            }
            .frame(width: panelW + 18, height: effectivePanelH)
            // 拖出成功后面板还在做消失动画，这期间不再截获任何点击，
            // 否则主网格会短暂「点不动」。面板内排序不触发。
            .allowsHitTesting(!dismissing)
            .scaleEffect(pulledOut ? 0.6 : (draggingApp == nil ? 1 : 0.94))
            .opacity(pulledOut ? 0 : (draggingApp == nil ? 1 : 0.92))
            // 收尾期间关掉这两条动画，避免 draggedApp / pulledOut 归零时
            // 面板在移除前先「回弹」一帧
            .animation(dismissing ? nil : LauncherMotion.folderDrag, value: pulledOut)
            .animation(dismissing ? nil : LauncherMotion.folderDrag, value: draggingApp?.id)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
            .onAppear {
                appearedAt = Date()
                setFolderPosition(page: 0, offset: 0)
                folderMotion.applyOffset = { [weak position = folderTrack.offset] offset in
                    guard let position, position.value != offset else { return }
                    var transaction = Transaction(animation: nil)
                    transaction.disablesAnimations = true
                    withTransaction(transaction) { position.value = offset }
                }
                stopFolderPaging()
                localItems = items
            }

            // 被拖出的图标脱离面板，始终跟在鼠标上
            if let app = draggingApp {
                IconTile(item: .app(app), size: iconSize, showLabel: false)
                    .modifier(EditingIcon(item: .app(app), size: iconSize, active: store.isEditingIcons,
                                          paused: false, floating: true) { _ in })
                    .scaleEffect(1.1)
                    .shadow(color: .black.opacity(0.55), radius: 16, y: 10)
                    .position(dragPoint)
                    .allowsHitTesting(false)
                    .zIndex(50)
            }
        }
        .onDisappear {
            stopFolderPaging()
            folderMotion.applyOffset = nil
        }
        .onReceive(NotificationCenter.default.publisher(for: .pageStep)) { note in
            if let step = note.object as? Int { switchFolderPage(to: (indicatedPage ?? activePage) + step) }
        }
        .onReceive(NotificationCenter.default.publisher(for: .pageScrollDelta)) { note in
            moveFolderPage(by: scrollDelta(note))
        }
        .onReceive(NotificationCenter.default.publisher(for: .pageScrollEnd)) { note in
            guard canPage, !folderPageDragging, !folderSettling,
                  folderOffset != 0 || folderMotion.scrollPreviewTarget != nil else { return }
            settleFolderPage(fromScroll: true, cancelled: note.userInfo?["cancelled"] as? Bool ?? false)
        }
        .onReceive(NotificationCenter.default.publisher(for: .pagingInputReset)) { _ in
            stopFolderPaging()
        }
        .onReceive(pullTicker) { _ in
            // 面板拖出时会缩放 / 淡出，系统的 DragGesture 可能被直接取消、
            // onEnded 永远不来，于是浮层图标卡在半空、面板也关不掉。
            // 这里按硬件鼠标状态兜底：主键已松开且短暂没有新拖动事件就收尾。
            guard draggingApp != nil, !pullFinalized else { return }
            let mouseDown = (NSEvent.pressedMouseButtons & 1) != 0
            if !mouseDown, Date().timeIntervalSince(lastPullAt) > 0.12 {
                finishPull()
            }
        }
        .coordinateSpace(name: "folderRoot")
    }
}

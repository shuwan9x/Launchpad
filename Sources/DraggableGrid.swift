import SwiftUI
import AppKit
import Combine

/// 拖动图标碰到的网格边缘
enum DragEdge { case left, right, up, down }

/// 单页模式下拖到上/下边缘时，直接驱动窗口里的 NSScrollView 自动滚动。
/// 网格内容是 SwiftUI 绝对定位的 ZStack，用 AppKit 滚动容器最省事、也不改布局。
/// 返回实际滚动量，供拖拽落点跟着换算（与多页跨页拖拽一致）
@discardableResult
private func autoScrollGrid(by dy: CGFloat) -> CGFloat {
    func find(_ v: NSView) -> NSScrollView? {
        if let s = v as? NSScrollView { return s }
        for sub in v.subviews { if let s = find(sub) { return s } }
        return nil
    }
    guard let win = NSApp.windows.first(where: { $0.frame.width >= 600 }),
          let root = win.contentView,
          let sv = find(root), let doc = sv.documentView else { return 0 }
    let oldY = sv.contentView.bounds.origin.y
    var origin = sv.contentView.bounds.origin
    origin.y += doc.isFlipped ? dy : -dy
    let maxY = max(0, doc.bounds.height - sv.contentView.bounds.height)
    origin.y = min(max(origin.y, 0), maxY)
    guard origin.y != oldY else { return 0 }
    sv.contentView.setBoundsOrigin(origin)
    sv.reflectScrolledClipView(sv.contentView)
    return origin.y - oldY
}

enum GridDrop {
    static let dwell: TimeInterval = 0.18
    static func overCenter(dx: CGFloat, dy: CGFloat, icon: CGFloat, held: Bool) -> Bool {
        let radius = icon * (held ? 0.46 : 0.33)
        return hypot(dx, dy) <= radius
    }

    // 指针在两格之间时按目标的左右半区插入，避免触碰格线就反复交换。
    static func gap(current: Int, slot: Int, dx: CGFloat, width: CGFloat,
                    columns: Int, last: Int) -> Int {
        let sameRow = current / columns == slot / columns
        var next = slot
        if sameRow && slot > current && dx < -width * 0.09 { next -= 1 }
        if sameRow && slot < current && dx > width * 0.09 { next += 1 }
        return min(max(0, next), max(0, last))
    }
}

/// 可拖拽网格
/// - 多页：按设置固定行列、整块在可用区域内上下左右居中
/// - 单页：按应用数量动态增行，超高时可滚动
/// - 果冻动画仅在拖拽期间生效；切换分类/翻页时图标直接换，不弹跳
struct DraggableGrid: View {
    @ObservedObject var store: LaunchpadStore
    @ObservedObject var settings: SettingsStore
    /// 告诉外层：正在拖图标，此时不要响应翻页手势
    @Binding var iconDragging: Bool
    /// 当前被拖的项 id：跨页拖动时外层需要它来做 relocate
    @Binding var draggedID: String?
    @Binding var showsDragPresentation: Bool
    let drawsIcons: Bool
    /// 拖到网格边缘（左/右）时通知外层翻页；离开边缘传 nil
    var onPageEdge: (DragEdge?) -> Void
    /// 从文件夹内拖出时的实时落点（全局索引）：网格据此让出空位、其他图标自动补位
    let externalDropIndex: Int?

    let pageItems: [GridItem]
    let page: Int
    var onOpenFolder: (String, [AppItem]) -> Void

    private var cols: Int { settings.grid.columns }
    private var fixedRows: Int { settings.grid.rows }

    // MARK: 拖拽状态
    @State private var dragID: String?
    /// 当前停留的边缘（只在变化时通知外层，避免每个手势事件都重置翻页计时）
    @State private var currentEdge: DragEdge?
    /// 跨页后手势若被系统打断，用于快速收尾（避免浮层卡住）
    @State private var crossPageAt: Date?
    @State private var lastDragSize: CGSize = .zero
    @State private var lastDragRows: Int = GridMetrics.standard.rows
    @State private var dragPoint: CGPoint = .zero
    @State private var grabOffset: CGSize = .zero
    @State private var insertIndex: Int = 0
    @State private var hoverID: String?
    @State private var hoverSince: Date?
    @State private var hoverArmed = false
    @State private var dropping = false
    /// 合并写入布局后继续保持一小段「拖拽态」，让其他图标的顺次补位带果冻动画
    @State private var mergeAnimating = false
    /// 被拖图标吸入目标文件夹时的缩小 / 淡出
    @State private var absorbing = false
    /// 手势被系统打断时的兜底：记录最后一次拖动事件时间
    @State private var lastDragTime = Date()
    /// 只有真的拖动过才抑制紧随其后的那一次「松手 = 点击启动」。
    /// 之前用「长按达成时间戳 + 0.45s 判断」，SwiftUI 在普通单击时也会误置位，
    /// 结果把每一次单击都拦掉（图标与文件夹都点不开）。
    @State private var suppressNextTap = false

    @State private var ticker = Timer.publish(every: 0.05, on: .main, in: .common)
    @State private var timerConnection: Cancellable?

    private var jelly: CGFloat { CGFloat(settings.jellyStrength) }
    private var iconSize: CGFloat { CGFloat(settings.iconSize) }

    private var preferredCellW: CGFloat { iconSize + 36 }
    private var preferredCellH: CGFloat { iconSize + 40 }

    /// 单页时按实际数量算行数
    private var rowCount: Int {
        if !settings.multiPage {
            return max(fixedRows, (pageItems.count + cols - 1) / cols)
        }
        return fixedRows
    }

    // MARK: 顺序与几何
    private func order(insertAt: Int, drag: String?) -> [String] {
        let ids = pageItems.map { $0.id }
        guard let d = drag else { return ids }
        var arr = ids.filter { $0 != d }
        arr.insert(d, at: min(max(insertAt, 0), arr.count))
        return arr
    }

    /// 拖动中的显示顺序：被拖项完全脱离布局，不再占原来的格子；
    /// 用一个不渲染的空位标记表示落点，其余图标依次补位。
    private let gapID = "__lp_gap__"
    private func displayOrder(rows: Int) -> [String] {
        let ids = pageItems.map { $0.id }
        var arr: [String] = []
        var trailingID: String? = nil

        if dragID != nil, store.freeLayout {
            return ids
        } else if let d = dragID {
            arr = ids.filter { $0 != d }
            arr.insert(gapID, at: min(max(insertIndex, 0), arr.count))
            // 末尾保留被拖项的视图身份：跨页时 ForEach 不会销毁长按+拖动手势的宿主，
            // 否则手势被系统取消、onEnded 不来，浮层会一直卡在半空。
            // 它本身透明（.opacity(0)），不占可见格子。
            trailingID = d
        } else if let g = externalDropIndex {
            // 从文件夹内拖出：按实时落点让出一个空位，其余图标依次补位
            arr = ids
            let local = g - page * store.pageSize
            arr.insert(gapID, at: min(max(local, 0), arr.count))
        } else {
            return ids
        }

        // 每页容量硬上限：多页时插入空位会让当前页变成 29 项，
        // 多出来的那一项必须交给分页切片挤到下一页，绝不能在
        // 当前页第 5 行画出来（ZStack 不裁剪，会漏到页码点上方）。
        let cap = settings.multiPage ? store.pageSize : rows * cols
        if arr.count > cap { arr = Array(arr.prefix(cap)) }
        // 透明的手势宿主不能参与容量裁剪，否则跨页拖拽会被系统取消
        if let t = trailingID, !arr.contains(t) { arr.append(t) }
        return arr
    }

    private func center(for index: Int, size: CGSize, rows: Int) -> CGPoint {
        let cw = size.width / CGFloat(cols)
        let ch = size.height / CGFloat(rows)
        let c = index % cols, r = index / cols
        return CGPoint(x: (CGFloat(c) + 0.5) * cw, y: (CGFloat(r) + 0.5) * ch)
    }

    private func slot(at p: CGPoint, size: CGSize, rows: Int) -> Int {
        let cw = size.width / CGFloat(cols)
        let ch = size.height / CGFloat(rows)
        let c = min(max(Int(p.x / cw), 0), cols - 1)
        let r = min(max(Int(p.y / ch), 0), rows - 1)
        return r * cols + c
    }

    private func displaySize(_ size: CGSize, rows: Int) -> CGFloat {
        let height = settings.grid.iconHeight(size.height / CGFloat(rows),
                                             categories: settings.showCategories, paged: settings.multiPage)
        return GridMetrics.displayIcon(iconSize: iconSize, cellWidth: size.width / CGFloat(cols), cellHeight: height)
    }

    // MARK: - 外层：居中 + 可滚动
    var body: some View {
        GeometryReader { geo in
            let rows = rowCount
            let cw = settings.grid.cellWidth(geo.size.width)
            let ch = settings.multiPage
                ? settings.grid.cellHeight(geo.size.height)
                : preferredCellH
            let gSize = CGSize(width: CGFloat(cols) * cw, height: CGFloat(rows) * ch)
            let topPad = max(0, (geo.size.height - gSize.height) / 2)

            let content = gridContent(size: gSize, rows: rows)
                .frame(width: gSize.width, height: gSize.height)
                // 显式指定与可用区等宽 + 居中对齐，确保左右严格居中
                .frame(width: geo.size.width, alignment: .center)
                .padding(.top, topPad)   // 上下留白由 topPad 承担

            Group {
                if settings.multiPage {
                    // 多页：不包 ScrollView，彻底禁用上下滑动
                    content
                } else {
                    // 单页：全部应用一页，拖图标到上/下边缘时由
                    // autoScrollGrid 程序化滚屏，所以这里不能 scrollDisabled，
                    // 否则 SwiftUI 会把滚动容器整体冻结、边缘自动滚动失效。
                    ScrollView(.vertical, showsIndicators: false) { content }
                }
            }
            .frame(width: geo.size.width, height: geo.size.height, alignment: .topLeading)
        }
    }

    // MARK: - 网格本体
    private func gridContent(size s: CGSize, rows: Int) -> some View {
        let ord = displayOrder(rows: rows)
        // 格子尺寸固定；图标只在自己的格子里按 iconSize 缩放
        let shownIcon = displaySize(s, rows: rows)
        let itemMap: [String: GridItem] = Dictionary(
            uniqueKeysWithValues: pageItems.map { ($0.id, $0) }
        )

        return ZStack(alignment: .topLeading) {
            ForEach(Array(ord.enumerated()), id: \.element) { index, id in
                if let item = itemMap[id], !item.isEmptySlot {
                    let c = center(for: index, size: s, rows: rows)
                    let dist: CGFloat = dragID == nil ? 9999 :
                        hypot(dragPoint.x - c.x, dragPoint.y - c.y)
                    let push: CGFloat = dragID == nil ? 1 :
                        1 + 0.025 * jelly * exp(-dist / 85)
                    let dragging = dragID != nil || externalDropIndex != nil
                        || mergeAnimating

                    ZStack {
                        let preview = hoverID == id && hoverArmed && dragging && drawsIcons
                        let folder = item.isFolderTile
                        if preview && !folder {
                            FolderPreviewGlass()
                                .frame(width: shownIcon * 1.02, height: shownIcon * 1.02)
                                .offset(y: -16.5)
                                .transition(.scale(scale: 0.76).combined(with: .opacity))
                        }

                        if drawsIcons {
                            IconTile(item: item, size: shownIcon)
                                .transition(.identity)
                                .scaleEffect(folder ? 1 : (preview ? 0.94 : push))
                                .opacity(preview ? 0.58 : 1)
                                .animation(LauncherMotion.selection, value: preview)
                        }

                        // 命中层只覆盖图标本体：标签文字、格子空白都不触发
                        // 点击或拖动，符合老 Launchpad 的手感。
                        Color.clear
                            .frame(width: shownIcon, height: shownIcon)
                            .contentShape(Rectangle())
                            .accessibilityLabel(item.name)
                            .offset(y: -16)
                            .onTapGesture {
                                // 文件夹拖出时，松手的 mouseUp 会落到目标图标上，
                                // 不抑制就会误启动应用 / 误打开另一个文件夹。
                                // 时间戳窗口自动过期，不会永久吞掉下一次正常单击。
                                let blocked = suppressNextTap
                                    || Date() < store.suppressGridTapUntil
                                if blocked {
                                    suppressNextTap = false
                                    store.suppressGridTapUntil = .distantPast
                                    return
                                }
                                activate(item)
                            }
                            .simultaneousGesture(LongPressGesture(minimumDuration: GridMetrics.iconDragHoldDuration)
                                .onEnded { _ in
                                    if !store.isFiltering { store.beginEditing() }
                                })
                            .simultaneousGesture(dragGesture(for: item, size: s, rows: rows))
                    }
                    .frame(width: s.width / CGFloat(cols), height: s.height / CGFloat(rows))
                    .modifier(EditingIcon(item: item, size: shownIcon,
                        active: store.isEditingIcons && drawsIcons && !(hoverID == id && hoverArmed),
                        paused: store.removal != nil) { app in
                            store.removal = AppRemoval(app)
                        })
                    // 用 offset 把格子左上角移到目标位置（不用 .position，
                    // 它会让每个格子占据整个网格，后层会吃掉前层点击）。
                    .offset(x: c.x - s.width / CGFloat(cols) / 2,
                            y: c.y - s.height / CGFloat(rows) / 2)
                    .opacity(dragID == id ? 0 : 1)
                    // 果冻只在拖拽期间生效，分类切换/翻页时不做弹性动画
                    .animation(dragging ? LauncherMotion.reflow : nil,
                               value: ord)

                    .contextMenu { contextMenu(for: item) }

                }
            }

            if let d = dragID, let item = itemMap[d] {
                IconTile(item: item, size: shownIcon, showLabel: false)
                    .modifier(EditingIcon(item: item, size: shownIcon, active: store.isEditingIcons,
                                          paused: dropping, floating: true) { _ in })
                    .scaleEffect(absorbing ? 0.22 : (dropping ? 1 : 1.09))
                    .opacity(absorbing ? 0 : 1)
                    .shadow(color: .black.opacity(0.36), radius: 10, y: 6)
                    .position(x: dragPoint.x, y: dragPoint.y - 16.5)
                    .allowsHitTesting(false)
                    .zIndex(50)
            }
        }
        .frame(width: s.width, height: s.height, alignment: .topLeading)
        .coordinateSpace(name: "grid")
        .onChange(of: dragID != nil, initial: true) { _, active in
            timerConnection?.cancel()
            timerConnection = active ? ticker.connect() : nil
        }
        .onDisappear {
            timerConnection?.cancel()
            timerConnection = nil
        }
        .onReceive(ticker) { _ in
            let now = Date()
            if hoverID != nil, !hoverArmed, let since = hoverSince,
               dragID != nil, !dropping, now.timeIntervalSince(since) >= GridDrop.dwell {
                withAnimation(LauncherMotion.selection) { hoverArmed = true }
            }
            // 单页模式：拖到上/下边缘时持续自动滚动，直到离开边缘或松手。
            // 滚动量换算回网格坐标重算落点，让其它图标继续顺次补位，
            // 效果与多页模式「拖到边缘跨页后继续调整排序」一致。
            if dragID != nil, !settings.multiPage, let e = currentEdge {
                let dy: CGFloat = e == .up ? -18 : 18
                let moved = autoScrollGrid(by: dy)
                if moved != 0, hoverID == nil {
                    let p = CGPoint(x: dragPoint.x, y: dragPoint.y + moved)
                    insertIndex = min(slot(at: p, size: lastDragSize, rows: lastDragRows),
                                      max(0, pageItems.count - 1))
                }
            }
            // 跨页切换可能让系统取消手势（onEnded 不来）：
            // 跨页后 1.6s 内若 0.8s 没有新拖动事件，主动收尾，避免浮层卡在半空。
            if dragID != nil, !dropping, let at = crossPageAt,
               now.timeIntervalSince(at) < 1.6,
               now.timeIntervalSince(lastDragTime) > 0.8,
               let item = pageItems.first(where: { $0.id == dragID }) {
                crossPageAt = nil
                applyDragEnd(item: item, size: lastDragSize, rows: lastDragRows)
            }
            // 手势被系统打断导致 onEnded 没来时，4 秒后自动收尾，
            // 避免拖拽浮层永远卡在屏幕上造成「图标重叠」
            if dragID != nil, !dropping, now.timeIntervalSince(lastDragTime) > 4 {
                dragID = nil
                draggedID = nil
                currentEdge = nil
                onPageEdge(nil)
                hoverID = nil
                hoverSince = nil
                hoverArmed = false
                iconDragging = false
            }
        }
        .onChange(of: dragID != nil || mergeAnimating) { _, active in
            showsDragPresentation = active
        }
        .onChange(of: page) { _, _ in
            // 记录跨页时刻；之后若手势被系统打断，用短兜底快速收尾
            if let dragID {
                crossPageAt = Date()
                hoverID = nil
                hoverArmed = false
                hoverSince = nil
                insertIndex = pageItems.firstIndex { $0.id == dragID } ?? 0
            }
        }
        .onChange(of: pageItems.count) { _, _ in
            // 跨页拖动期间（先切页、再 relocate）当前页数量会短暂变化，
            // 一律保留 dragID，手势不断才能在新页继续调整排序。
            if draggedID != nil { return }
            // 合并成文件夹等真实数量变化才清空中间态
            dragID = nil
            draggedID = nil
            currentEdge = nil
            onPageEdge(nil)
            hoverID = nil
            hoverSince = nil
            hoverArmed = false
            dropping = false
            iconDragging = false
        }
        .onChange(of: store.isFiltering) { _, filtering in
            // 搜索 / 分类切换时不再重建视图（跨页拖动需要保留身份），
            // 这里主动清掉拖拽中间态，避免浮层残留。
            if filtering {
                dragID = nil
                draggedID = nil
                currentEdge = nil
                onPageEdge(nil)
                hoverID = nil
                hoverSince = nil
                hoverArmed = false
                dropping = false
                iconDragging = false
            }
        }
        .onDisappear {
            showsDragPresentation = false
            dragID = nil
            draggedID = nil
            currentEdge = nil
            onPageEdge(nil)
            hoverID = nil
            hoverSince = nil
            hoverArmed = false
            iconDragging = false
        }
    }

    // MARK: - 拖拽手势（长按阈值 0.30s，比原来的 0.35s 短，又不至于鼠标停留误触发）
    //
    // 达到阈值后拖动仍然排序；原地长按后松手可进入图标编辑。
    private func dragGesture(for item: GridItem, size: CGSize, rows: Int) -> some Gesture {
        LongPressGesture(minimumDuration: GridMetrics.iconDragHoldDuration)
            .sequenced(before: DragGesture(minimumDistance: 0,
                                           coordinateSpace: .named("grid")))
            .onChanged { value in
                switch value {
                case .first(true):
                    // 长按达成只是拖拽门槛，不写任何状态：
                    // 普通单击也会走到这里，写状态会误吞点击
                    break
                case .second(true, let drag):
                    if !store.isFiltering { store.beginEditing() }
                    if let drag, dragID != nil || hypot(drag.translation.width, drag.translation.height) > 3 {
                        applyDragChange(drag, item: item, size: size, rows: rows)
                    }
                default:
                    break
                }
            }
            .onEnded { value in
                switch value {
                case .second(_, let drag):
                    if drag != nil && dragID != nil { applyDragEnd(item: item, size: size, rows: rows) }
                    else if !store.isFiltering { store.isEditingIcons = true }
                case .first(true):
                    if !store.isFiltering { store.isEditingIcons = true }
                default:
                    break
                }
            }
    }

    private func applyDragChange(_ v: DragGesture.Value, item: GridItem,
                                 size: CGSize, rows: Int) {
        guard !store.isFiltering, !dropping else { return }
        iconDragging = true
        suppressNextTap = true     // 真的开始拖动了，抑制松手时可能被误发的 tap
        lastDragSize = size
        lastDragRows = rows
        let original = pageItems.firstIndex { $0.id == item.id } ?? 0
        if dragID == nil {
            let start = center(for: original, size: size, rows: rows)
            grabOffset = CGSize(width: start.x - v.startLocation.x, height: start.y - v.startLocation.y)
            dragID = item.id
            draggedID = item.id
            insertIndex = original
            hoverID = nil
            hoverArmed = false
            hoverSince = nil
        }
        // 位置使用被拖图标的中心，不随按住图标的具体部位偏移。
        let p = CGPoint(x: v.location.x + grabOffset.width, y: v.location.y + grabOffset.height)
        dragPoint = p
        lastDragTime = Date()

        let index = slot(at: p, size: size, rows: rows)
        let c = center(for: index, size: size, rows: rows)
        let dx = p.x - c.x
        let option = settings.optionToGroup && NSEvent.modifierFlags.contains(.option)
        let order = displayOrder(rows: rows)
        let candidate = index < order.count ? order[index] : gapID
        let eligible = !item.isFolder && (!settings.optionToGroup || option) &&
            candidate != gapID && candidate != item.id &&
            pageItems.contains { $0.id == candidate && !$0.isEmptySlot }
        if eligible && GridDrop.overCenter(dx: dx, dy: p.y - c.y,
                icon: displaySize(size, rows: rows), held: hoverID == candidate && hoverArmed) {
            if hoverID != candidate {
                hoverID = candidate
                hoverSince = Date()
                hoverArmed = option
            }
        } else {
            if hoverID != nil {
                withAnimation(LauncherMotion.selection) {
                    hoverID = nil
                    hoverArmed = false
                    hoverSince = nil
                }
            }
            if !option && !store.freeLayout {
                insertIndex = GridDrop.gap(current: insertIndex, slot: index, dx: dx,
                    width: size.width / CGFloat(cols), columns: cols, last: pageItems.count - 1)
            }
        }

        // 边缘吸附：多页左右翻页交给外层；单页上下自动滚动由 ticker 驱动
        let edge: DragEdge?
        if settings.multiPage {
            if v.location.x < 44 { edge = .left }
            else if v.location.x > size.width - 44 { edge = .right }
            else { edge = nil }
        } else {
            if p.y < 44 { edge = .up }
            else if p.y > size.height - 44 { edge = .down }
            else { edge = nil }
        }
        if edge != currentEdge {
            currentEdge = edge
            if settings.multiPage { onPageEdge(edge) }
        }
    }

    private func applyDragEnd(item: GridItem, size: CGSize, rows: Int) {
        iconDragging = false
        // 手势若被系统取消、没有紧随的 tap 来消费抑制标记，兜底清掉，
        // 避免下一次正常单击被误吞（只留很短的窗口）
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
            suppressNextTap = false
        }
        draggedID = nil
        currentEdge = nil
        onPageEdge(nil)
        guard let d = dragID else { return }
        if dropping {
            dragID = nil
            hoverID = nil
            hoverSince = nil
            hoverArmed = false
            dropping = false
            return
        }
        let mergeTarget = hoverArmed ? hoverID : nil
        let cancelSort = mergeTarget == nil && settings.optionToGroup && NSEvent.modifierFlags.contains(.option)
        let rawSlot = slot(at: dragPoint, size: size, rows: rows)
        let sortAt = cancelSort ? (pageItems.firstIndex { $0.id == d } ?? 0)
            : (hoverID != nil && mergeTarget == nil ? min(rawSlot, max(0, pageItems.count - 1)) : insertIndex)
        let mergeSlot = mergeTarget.flatMap { displayOrder(rows: rows).firstIndex(of: $0) }
        let ord = order(insertAt: sortAt, drag: d)
        let finalIndex = store.freeLayout ? rawSlot : (ord.firstIndex(of: d) ?? 0)
        let ch = size.height / CGFloat(rows)
        let cw = size.width / CGFloat(cols)
        var target = CGPoint(
            x: (CGFloat(finalIndex % cols) + 0.5) * cw,
            y: (CGFloat(finalIndex / cols) + 0.5) * ch
        )
        if let ti = mergeSlot {
            target = center(for: ti, size: size, rows: rows)
        }

        let merging = mergeTarget != nil
        dropping = true
        withAnimation(LauncherMotion.drop(merging: merging), completionCriteria: .logicallyComplete) {
            dragPoint = target
            absorbing = merging
        } completion: {
            guard dropping, dragID == d else { return }
            if let target = mergeTarget {
                mergeAnimating = true
                withAnimation(LauncherMotion.reflow, completionCriteria: .logicallyComplete) {
                    _ = store.merge(dragID: d, onto: target, destination: mergeSlot.map { $0 + (settings.multiPage ? page * store.pageSize : 0) })
                } completion: {
                    mergeAnimating = false
                }
            } else if !cancelSort, store.freeLayout {
                let offset = settings.multiPage ? page * store.pageSize : 0
                store.relocate(itemID: d, toGlobalIndex: offset + rawSlot)
            } else if !cancelSort {
                store.commitReorder(page: page, orderedIDs: ord)
            }
            dragID = nil
            hoverID = nil
            hoverSince = nil
            hoverArmed = false
            dropping = false
            absorbing = false
        }
    }

    // MARK: - 交互
    private func activate(_ item: GridItem) {
        switch item {
        case .empty: break
        case .app(let a):
            guard !store.isEditingIcons else { return }
            AppLauncher.launch(a)
        case .folder(let name, let items):
            onOpenFolder(name, items)
        }
    }

    @ViewBuilder
    private func contextMenu(for item: GridItem) -> some View {
        switch item {
        case .empty: EmptyView()
        case .app(let app):
            AppActionsMenu(app: app, store: store)
        case .folder(let name, let members):
            Button("打开文件夹") { onOpenFolder(name, members) }
            Button("重命名文件夹") { renameFolder(name) }
            Button("解散文件夹") { store.dissolveFolder(name) }
        }
    }

    private func renameFolder(_ old: String) {
        let alert = NSAlert()
        alert.messageText = "重命名文件夹"
        alert.addButton(withTitle: "确定")
        alert.addButton(withTitle: "取消")
        let tf = folderNameInput(old, in: alert)
        if LauncherCommands.runDialog(alert) == .alertFirstButtonReturn {
            store.renameFolder(old, to: tf.stringValue)
        }
    }
}

private extension GridItem {
    var isFolderTile: Bool {
        if case .folder = self { return true }
        return false
    }
}

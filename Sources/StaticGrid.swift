import SwiftUI

/// 可交互网格与跟手翻页静态网格共用的几何，保证两页行对齐、不错位
struct GridMetrics: Equatable {
    static let columnRange = 3...10
    static let rowRange = 2...6
    static let standard = GridMetrics(columns: 7, rows: 4)
    static let categoryHeight: CGFloat = 46
    static let categoryGap: CGFloat = 14

    func iconHeight(_ actual: CGFloat, categories: Bool, paged: Bool) -> CGFloat {
        guard paged, !categories else { return actual }
        return actual - (Self.categoryHeight + Self.categoryGap) / CGFloat(rows)
    }

    static let iconDragHoldDuration: TimeInterval = 0.30

    let columns: Int
    let rows: Int
    var pageSize: Int { columns * rows }

    init(columns: Int, rows: Int) {
        self.columns = min(Self.columnRange.upperBound, max(Self.columnRange.lowerBound, columns))
        self.rows = min(Self.rowRange.upperBound, max(Self.rowRange.lowerBound, rows))
    }

    func cellWidth(_ width: CGFloat) -> CGFloat { width / CGFloat(columns) }
    func cellHeight(_ height: CGFloat) -> CGFloat { height / CGFloat(rows) }

    /// 图标在格子里的实际显示尺寸，给标签留出「间距 5 + 两行 28」
    static func displayIcon(iconSize: CGFloat, cellWidth: CGFloat, cellHeight: CGFloat) -> CGFloat {
        min(iconSize, max(32, cellWidth - 8), max(32, cellHeight - 34))
    }
}

extension GridItem {
    func matchesIconPresentation(of other: GridItem) -> Bool {
        switch (self, other) {
        case (.empty(let a), .empty(let b)): return a == b
        case (.app(let a), .app(let b)):
            return a.id == b.id && a.name == b.name && a.path == b.path
        case (.folder(let name, let apps), .folder(let otherName, let otherApps)):
            let preview = apps.prefix(9)
            let otherPreview = otherApps.prefix(9)
            return name == otherName && preview.count == otherPreview.count
                && zip(preview, otherPreview).allSatisfy { $0.id == $1.id && $0.path == $1.path }
        default:
            return false
        }
    }
}

/// 跟手翻页时的单页渲染：几何与 DraggableGrid 完全一致，
/// 但不带拖拽手势、右键菜单、补位动画，两页并排也不掉帧。
struct StaticGrid: View, Equatable {
    let items: [GridItem]
    let grid: GridMetrics
    let darkLabels: Bool
    let editing: Bool
    let iconSize: CGFloat
    let cw: CGFloat
    let ch: CGFloat

    static func == (lhs: StaticGrid, rhs: StaticGrid) -> Bool {
        lhs.items.count == rhs.items.count
            && zip(lhs.items, rhs.items).allSatisfy { $0.matchesIconPresentation(of: $1) }
            && lhs.grid == rhs.grid && lhs.darkLabels == rhs.darkLabels && lhs.editing == rhs.editing && lhs.iconSize == rhs.iconSize
            && lhs.cw == rhs.cw && lhs.ch == rhs.ch
    }

    var body: some View {
        VStack(spacing: 0) {
            ForEach(0..<grid.rows, id: \.self) { r in
                HStack(spacing: 0) {
                    ForEach(0..<grid.columns, id: \.self) { c in
                        let idx = r * grid.columns + c
                        Group {
                            if idx < items.count {
                                IconTile(item: items[idx], size: iconSize)
                                    .environment(\.darkAppLabels, darkLabels)
                                    .modifier(EditingIcon(item: items[idx], size: iconSize,
                                                          active: editing, paused: false) { _ in })
                                    .id(items[idx].id)
                            } else {
                                Color.clear
                            }
                        }
                        .frame(width: cw, height: ch)
                    }
                }
            }
        }
        .frame(width: CGFloat(grid.columns) * cw,
               height: CGFloat(grid.rows) * ch)
    }
}

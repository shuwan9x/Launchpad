import SwiftUI

struct AppRemoval {
    let app: AppItem
    let folder: String?
    let canDelete: Bool
    let viaFinder: Bool
    var confirming = false

    init(_ app: AppItem, folder: String? = nil) {
        self.app = app
        self.folder = folder
        let url = AppUninstaller.applicationURL(for: app)
        canDelete = url != nil
        viaFinder = url.flatMap { FinderTrash($0) }?.needsFinder == true
    }
}

struct EditMotion {
    let direction: Double
    let duration: Double
    let delay: Double
    // 录屏中每秒约 3.9 次旋转，平移稍慢，三个方向逐渐错相。
    static let angle = 1.7
    static let horizontal = 0.5 / 3.73
    static let vertical = 0.5 / 3.52

    func transform(time: Double, size: CGFloat, pivot: CGFloat, moving: Bool) -> CGAffineTransform {
        guard moving else { return .identity }
        let t = time + delay
        let rotation = sin(.pi * t / duration) * direction * Self.angle * .pi / 180
        let dx = size * 0.0058 * sin(.pi * t / Self.horizontal) * direction
        let dy = size * 0.0058 * cos(.pi * t / Self.vertical)
        return CGAffineTransform(translationX: dx, y: dy - pivot)
            .rotated(by: rotation).translatedBy(x: 0, y: pivot)
    }

    init(_ id: String) {
        let seed = id.utf8.reduce(UInt32(2166136261)) { ($0 ^ UInt32($1)) &* 16777619 }
        direction = seed & 1 == 0 ? 1 : -1
        duration = 0.5 / 3.91
        delay = Double((seed >> 12) % 95) / 1000
    }
}

struct EditingIcon: ViewModifier {
    let item: GridItem
    let size: CGFloat
    let active: Bool
    let paused: Bool
    var floating = false
    let remove: (AppItem) -> Void
    @Environment(\.accessibilityReduceMotion) private var reduced

    func body(content: Content) -> some View {
        let diameter = min(25, max(17, size * 0.36))
        let pivot: CGFloat = floating ? 0 : 16.5
        let moving = active && !paused && !reduced
        let tile = content.overlay {
            if active, !floating, case .app(let app) = item {
                Button { remove(app) } label: {
                    Circle()
                        .fill(.white.opacity(0.82))
                        .overlay(Circle().strokeBorder(.white.opacity(0.65), lineWidth: 0.75))
                        .overlay(Capsule().fill(.black.opacity(0.78))
                            .frame(width: diameter * 0.49, height: max(1.4, diameter * 0.075)))
                        .frame(width: diameter, height: diameter)
                        .shadow(color: .black.opacity(0.14), radius: 2, y: 1)
                        .padding(3)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("移除“\(app.name)”")
                .offset(x: -size * 0.39, y: -16.5 - size * 0.39)
            }
        }
        // 只在编辑时刷新，不在视图或玻璃图层上遗留循环动画。
        let motion = EditMotion(item.id)
        TimelineView(.animation(paused: !moving)) { tick in
            let transform = motion.transform(time: tick.date.timeIntervalSinceReferenceDate,
                                             size: size, pivot: pivot, moving: moving)
            tile.visualEffect { view, geometry in
                let center = CGPoint(x: geometry.size.width / 2, y: geometry.size.height / 2)
                return view.transformEffect(CGAffineTransform(translationX: -center.x, y: -center.y)
                    .concatenating(transform).concatenating(CGAffineTransform(translationX: center.x, y: center.y)))
            }
        }
    }
}

struct AppRemovalPanel: View {
    let request: AppRemoval
    let hide: () -> Void
    let uninstall: () -> Void
    let cancel: () -> Void

    var body: some View {
        ZStack {
            Color.black.opacity(0.26).ignoresSafeArea()
                .contentShape(Rectangle()).onTapGesture(perform: cancel)
            VStack(alignment: .leading, spacing: 9) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(request.confirming ? "要删除“\(request.app.name)”吗？" : "移除“\(request.app.name)”？")
                        .font(.system(size: 18, weight: .semibold))
                        .lineLimit(3)
                    Text(request.confirming ? (request.viaFinder ? "将移到废纸篓并清理专属数据。优先使用已启用的辅助程序，否则通过访达操作，可能需要验证身份。" : "此 App 和可识别的专属数据将一起移到废纸篓。") : "从启动台移除后，App 仍会保留在 Mac 上。你可以在设置的“已隐藏的应用”中恢复。")
                        .font(.system(size: 14)).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.horizontal, 14).padding(.top, 9).padding(.bottom, 12)
                if request.confirming {
                    HStack(spacing: 9) {
                        action("取消", perform: cancel)
                        action("删除", destructive: true, perform: uninstall)
                    }
                } else {
                    action("从启动台移除", perform: hide)
                    if request.canDelete {
                        action("删除 App", destructive: true, perform: uninstall)
                    }
                    action("取消", perform: cancel)
                }
            }
            .padding(16)
            .frame(width: 338)
            .lightPanelGlass()
        }
    }

    private func action(_ title: String, destructive: Bool = false,
                        perform: @escaping () -> Void) -> some View {
        Button(action: perform) {
            Text(title).font(.system(size: 16, weight: .medium))
                .foregroundStyle(destructive ? Color.red : Color.black)
                .frame(maxWidth: .infinity, minHeight: 46)
                .background(.black.opacity(0.095), in: Capsule())
                .contentShape(Capsule())
        }.buttonStyle(.plain)
    }
}

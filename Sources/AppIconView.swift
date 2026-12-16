import Foundation
import SwiftUI
import AppKit
import Combine

private struct LaunchpadIconsVisibleKey: EnvironmentKey {
    static let defaultValue = true
}

extension EnvironmentValues {
    var launchpadIconsVisible: Bool {
        get { self[LaunchpadIconsVisibleKey.self] }
        set { self[LaunchpadIconsVisibleKey.self] = newValue }
    }
}

/// 单个图标的异步加载器：缓存命中立即出图，未命中后台解码后回主线程刷新。
/// 用 class 而不是视图里的 @State，避免 ForEach 复用时旧闭包把新图标覆盖。
final class IconLoader: ObservableObject {
    @Published var image: NSImage?
    private var generation = 0
    private var request: Request?

    struct Request: Equatable {
        let id: String
        let path: String?
        let pixels: Int

        init(item: AppItem, pixels: Int) {
            id = item.id
            path = item.path
            self.pixels = pixels
        }
    }

    func load(_ item: AppItem, pixels: Int) {
        let next = Request(item: item, pixels: pixels)
        guard request != next else { return }
        if request?.id != next.id || request?.path != next.path { image = nil }
        request = next
        generation += 1
        let current = generation
        IconProvider.shared.loadIcon(for: item, pixels: pixels) { [weak self] image in
            guard let self, self.generation == current else { return }
            self.image = image
        }
    }

    func releaseImage() {
        generation += 1
        request = nil
        image = nil
    }
}

/// 异步图标：先显示淡占位，图标解码完成后替换。主线程完全不做图标生成。
struct AsyncIcon: View {
    let item: AppItem
    var size: CGFloat = 80
    var cornerRatio: CGFloat = 0.2237

    @StateObject private var loader = IconLoader()
    @Environment(\.launchpadIconsVisible) private var iconsVisible

    private var pixels: Int { IconProvider.pixelSize(for: size) }

    var body: some View {
        Group {
            if iconsVisible,
               let img = loader.image ?? IconProvider.shared.cachedIcon(for: item, pixels: pixels) {
                Image(nsImage: img)
                    .resizable()
                    .interpolation(.high)
            } else {
                RoundedRectangle(cornerRadius: size * cornerRatio, style: .continuous)
                    .fill(Color.white.opacity(0.10))
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: size * cornerRatio, style: .continuous))
        .onAppear { if iconsVisible { loader.load(item, pixels: pixels) } }
        .onChange(of: IconLoader.Request(item: item, pixels: pixels)) { _, _ in
            if iconsVisible { loader.load(item, pixels: pixels) }
        }
        .onChange(of: iconsVisible) { _, visible in
            if visible { loader.load(item, pixels: pixels) }
            else { loader.releaseImage() }
        }
    }
}

/// 单个格子的纯视觉内容（应用图标或文件夹缩略）
struct IconTile: View {
    @Environment(\.darkAppLabels) private var darkAppLabels
    let item: GridItem
    var size: CGFloat = 80
    var showLabel: Bool = true

    var body: some View {
        switch item {
        case .empty: Color.clear.allowsHitTesting(false)
        case .app(let a):
            appTile(a, showLabel: showLabel)
        case .folder(let name, let items):
            folderTile(name: name, items: items, showLabel: showLabel)
        }
    }

    private func appTile(_ a: AppItem, showLabel: Bool) -> some View {
        VStack(spacing: 5) {
            AsyncIcon(item: a, size: size)
                // 阴影直接加在图标形状上，不再垫任何矩形底片/描边
                .shadow(color: .black.opacity(0.32), radius: 6, y: 3)

            if showLabel {
                Text(a.name)
                    .font(.system(size: 11.5, weight: .regular))
                    .foregroundColor(darkAppLabels ? .black : .white)
                    .lineLimit(2)
                    .truncationMode(.tail)
                    .multilineTextAlignment(.center)
                    .frame(width: size + 26, height: 28, alignment: .top)
                    .shadow(color: .black.opacity(darkAppLabels ? 0 : 0.75), radius: 1.5, y: 0.5)
            }
        }
    }

    private func folderTile(name: String, items: [AppItem], showLabel: Bool) -> some View {
        VStack(spacing: 5) {
            let geometry = FolderPreviewGeometry(size: size)
            ZStack(alignment: .topLeading) {
                FolderPreviewGlass()
                    .frame(width: geometry.side, height: geometry.side)
                ForEach(Array(items.prefix(9).enumerated()), id: \.element.id) { index, app in
                    AsyncIcon(item: app, size: geometry.cell)
                        .offset(geometry.offset(index))
                }
            }
            .shadow(color: .black.opacity(0.13), radius: 1.6, y: 1)
            .frame(width: size, height: size)

            if showLabel {
                Text(name)
                    .font(.system(size: 11.5))
                    .foregroundColor(darkAppLabels ? .black : .white)
                    .lineLimit(2)
                    .truncationMode(.tail)
                    .multilineTextAlignment(.center)
                    .frame(width: size + 26, height: 28, alignment: .top)
                    .shadow(color: .black.opacity(darkAppLabels ? 0 : 0.75), radius: 1.5, y: 0.5)
            }
        }
    }
}

/// 兼容旧调用
struct AppIconView: View {
    let item: AppItem
    var size: CGFloat = 80
    var body: some View { IconTile(item: .app(item), size: size) }
}

struct FolderIconView: View {
    let name: String
    let items: [AppItem]
    var size: CGFloat = 80
    var body: some View { IconTile(item: .folder(name: name, items: items), size: size) }
}

/// 小图标本身含 macOS 透明安全区，按可见轮廓对齐三行三列。
struct FolderPreviewGeometry {
    let side: CGFloat
    var cell: CGFloat { side * 0.25 }

    init(size: CGFloat) { side = size * 0.86 }

    func offset(_ index: Int) -> CGSize {
        let step = side * 0.25
        let inset = (side - cell - 2 * step) / 2
        return CGSize(width: inset + CGFloat(index % 3) * step,
                      height: inset + CGFloat(index / 3) * step)
    }
}

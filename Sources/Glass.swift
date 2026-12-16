import SwiftUI
import AppKit
import ImageIO

/// 背景玻璃由 AppKit 官方 `NSGlassEffectView` 提供（见 AppDelegate）。
/// 它会采样窗口后面的真实桌面内容并做折射 / 高光，这才是原生液态玻璃。
///
/// 这里只留一层固定的可读性保护，保证白色标签在亮桌面上仍清晰；
/// 不做模糊、不铺壁纸、不画假的边缘高光，也不再提供明暗调色。
struct LiquidGlassBackground: View, Equatable {
    var intensity: CGFloat

    static func == (lhs: LiquidGlassBackground, rhs: LiquidGlassBackground) -> Bool {
        lhs.intensity == rhs.intensity
    }

    private var clamped: CGFloat { min(max(intensity, 0), 1) }

    var body: some View {
        GeometryReader { geo in
            ZStack {
                // 顶部一道极淡的光泽 + 底部极淡的压暗，模拟玻璃厚度
                // 三档压暗固定，去掉明暗调色后观感不变
                LinearGradient(
                    colors: [Color.white.opacity(0.04 + 0.04 * clamped),
                             Color.black.opacity(0.09),
                             Color.black.opacity(0.16)],
                    startPoint: .top, endPoint: .bottom
                )
                // 四周极轻的暗角，仅保证白色程序名可读
                RadialGradient(
                    colors: [Color.clear,
                             Color.black.opacity(0.13)],
                    center: .center,
                    startRadius: min(geo.size.width, geo.size.height) * 0.32,
                    endRadius: max(geo.size.width, geo.size.height) * 0.72
                )
            }
            .allowsHitTesting(false)
        }
        .ignoresSafeArea()
    }
}

/// 控件级官方液态玻璃：搜索框 / 分类按钮 / 设置面板 / 文件夹图标 / 文件夹面板。
///
/// 直接用 macOS 26 的 `.glassEffect`，由系统采样背后的桌面与相邻玻璃，
/// 不再叠自绘渐变「假高光」，也不再用 opacity 把玻璃效果削弱。
struct GlassSurface: ViewModifier {
    var intensity: CGFloat
    var cornerRadius: CGFloat = 14
    var highlight: Bool = true
    /// 指针跟随的交互玻璃会让胶囊随鼠标折射形变，文字容易发虚；
    /// 纯标签类控件（分类按钮）关掉它，仍保留官方液态玻璃材质。
    var interactive: Bool = true

    private var clamped: CGFloat { min(max(intensity, 0), 1) }

    func body(content: Content) -> some View {
        content.background {
            if #available(macOS 26.0, *) {
                ZStack {
                    // 极淡底色给玻璃一点可采样内容；形状本身由官方玻璃渲染
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .fill(Color.white.opacity(0.03 + 0.06 * clamped))
                        .glassEffect(
                            interactive ? .regular.interactive() : .regular,
                            in: RoundedRectangle(cornerRadius: cornerRadius,
                                                 style: .continuous)
                        )
                    if highlight {
                        // 只勾一圈细边，替掉原来的渐变小高光
                        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                            .stroke(Color.white.opacity(0.22 + 0.12 * clamped),
                                    lineWidth: 0.8)
                    }
                }
                // 玻璃只做视觉：交互式 .glassEffect 会在视图树里注册指针追踪层，
                // 不关掉 hit testing 会抢走文件夹图标 / 按钮的点击。
                .allowsHitTesting(false)
            } else {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(.ultraThinMaterial)
                    .opacity(0.5 + 0.4 * clamped)
                    .allowsHitTesting(false)
            }
        }
    }
}

enum LauncherPanelStyle {
    static let shape = RoundedRectangle(cornerRadius: 22, style: .continuous)
    static let backdropOpacity = 0.34
}

extension View {
    func glassSurface(intensity: CGFloat, cornerRadius: CGFloat = 14,
                      highlight: Bool = true, interactive: Bool = true) -> some View {
        modifier(GlassSurface(intensity: intensity, cornerRadius: cornerRadius,
                              highlight: highlight, interactive: interactive))
    }

    func launcherPanelGlass(intensity: CGFloat) -> some View {
        background {
            LauncherPanelStyle.shape
                .fill(Color.black.opacity(0.08))
                .glassSurface(intensity: intensity, cornerRadius: LauncherPanelStyle.shape.cornerSize.width)
        }
        .overlay {
            LauncherPanelStyle.shape.stroke(Color.white.opacity(0.14), lineWidth: 1)
        }
        .shadow(color: .black.opacity(0.5), radius: 26, y: 12)
    }
}

/// 视图层不再叠加任何投影；四角由 AppDelegate 的 layer.masksToBounds 裁掉
struct GlassWindowFrame: ViewModifier {
    var intensity: CGFloat
    func body(content: Content) -> some View {
        content.clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
    }
}

private struct DarkAppLabelsKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    var darkAppLabels: Bool {
        get { self[DarkAppLabelsKey.self] }
        set { self[DarkAppLabelsKey.self] = newValue }
    }
}

extension NSColor {
    convenience init?(launcherHex: String) {
        guard launcherHex.count == 6, let value = UInt32(launcherHex, radix: 16) else { return nil }
        self.init(srgbRed: CGFloat(value >> 16) / 255, green: CGFloat((value >> 8) & 255) / 255,
                  blue: CGFloat(value & 255) / 255, alpha: 1)
    }

    var launcherHex: String? {
        guard let rgb = usingColorSpace(.sRGB) else { return nil }
        return String(format: "%02X%02X%02X", Int((rgb.redComponent * 255).rounded()),
                      Int((rgb.greenComponent * 255).rounded()), Int((rgb.blueComponent * 255).rounded()))
    }
}

struct LauncherBackdrop: View {
    @ObservedObject var settings: SettingsStore
    let wallpaperURL: URL?
    @Binding var usesDarkLabels: Bool
    @State private var image: NSImage?

    private var imageURL: URL? {
        switch settings.backgroundMode {
        case .wallpaper: wallpaperURL
        case .image: settings.backgroundImage.isEmpty ? nil : URL(fileURLWithPath: settings.backgroundImage)
        default: nil
        }
    }

    var body: some View {
        GeometryReader { bounds in
            switch settings.backgroundMode {
            case .glass:
                LiquidGlassBackground(intensity: CGFloat(settings.glassIntensity)).equatable()
            case .color:
                Color(nsColor: NSColor(launcherHex: settings.backgroundColor) ?? .darkGray)
            case .wallpaper, .image:
                if let image {
                    Image(nsImage: image).resizable().scaledToFill()
                        .frame(width: bounds.size.width, height: bounds.size.height)
                        .blur(radius: settings.backgroundBlur)
                        .clipped()
                } else {
                    LiquidGlassBackground(intensity: CGFloat(settings.glassIntensity)).equatable()
                }
            }
        }
        .task(id: imageURL) {
            image = nil
            usesDarkLabels = false
            guard let url = imageURL else { return }
            let loaded = await Task.detached(priority: .utility) { Self.loadImage(url) }.value
            guard !Task.isCancelled, let loaded else { return }
            image = NSImage(cgImage: loaded.image, size: .zero)
            usesDarkLabels = loaded.brightness > 0.62
        }
        .allowsHitTesting(false)
    }

    nonisolated private static func loadImage(_ url: URL) -> (image: CGImage, brightness: Double)? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                  kCGImageSourceCreateThumbnailFromImageAlways: true,
                  kCGImageSourceCreateThumbnailWithTransform: true,
                  kCGImageSourceThumbnailMaxPixelSize: 2400,
              ] as CFDictionary) else { return nil }
        var pixel = [UInt8](repeating: 0, count: 4)
        let brightness = pixel.withUnsafeMutableBytes { bytes -> Double in
            guard let context = CGContext(data: bytes.baseAddress, width: 1, height: 1,
                                          bitsPerComponent: 8, bytesPerRow: 4,
                                          space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return 0 }
            context.interpolationQuality = .high
            context.draw(image, in: CGRect(x: 0, y: 0, width: 1, height: 1))
            return (0.2126 * Double(bytes[0]) + 0.7152 * Double(bytes[1]) + 0.0722 * Double(bytes[2])) / 255
        }
        return (image, brightness)
    }

}

/// 原生玻璃直接采样窗口背景，缩略图绘制在材质上方。
struct LauncherGlassStyle {
    let intensity: Double
    init(_ intensity: Double) { self.intensity = min(1, max(0, intensity)) }
    var regular: Bool { intensity > 0.72 }
    var alpha: Double { 0.04 + 0.16 * intensity }
}

struct FolderPreviewGlass: View {
    @ObservedObject private var settings = SettingsStore.shared
    var body: some View {
        GeometryReader { geo in
            let style = LauncherGlassStyle(settings.glassIntensity)
            let tint = Color(white: 0.25, opacity: style.alpha)
            Color.clear.glassEffect(style.regular ? .regular.tint(tint) : .clear.tint(tint), in: RoundedRectangle(
                cornerRadius: geo.size.width * 0.245, style: .continuous))
                .frame(width: geo.size.width, height: geo.size.height)
                .clipShape(RoundedRectangle(cornerRadius: geo.size.width * 0.245, style: .continuous))
                .compositingGroup()
        }
        .allowsHitTesting(false)
    }
}

extension View {
    func lightPanelGlass(radius: CGFloat = 34, opacity: Double = 0.42) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        return background(.white.opacity(opacity), in: shape)
            .glassEffect(.regular, in: shape)
            .environment(\.colorScheme, .light)
            .shadow(color: .black.opacity(0.16), radius: 18, y: 8)
    }
}

/// 网格在底层统一虚化，标题和面板保留背后图标的颜色。
struct FolderGlass: View {
    let radius: CGFloat
    var intensity: Double = 0.8
    @Environment(\.accessibilityReduceTransparency) private var opaque

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        shape.fill(opaque ? Color(white: 0.4) : .white.opacity(0.045 + 0.06 * min(1, max(0, intensity))))
            .glassEffect(.clear, in: shape)
            .overlay(shape.strokeBorder(
                LinearGradient(colors: [.white.opacity(0.70), .white.opacity(0.16), .white.opacity(0.38)],
                               startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: 0.8))
            .allowsHitTesting(false)
    }
}

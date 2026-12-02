import Foundation
import AppKit
import UniformTypeIdentifiers

/// 按实际用途缓存图标位图，避免文件夹缩略图也占用完整图标的空间。
final class IconProvider {
    static let shared = IconProvider()
    private let cache = NSCache<NSString, NSImage>()
    // 画布和可交互网格会同时显示相同图标。即使被缓存淘汰，也可复用
    // 另一视图仍持有的位图；弱引用不增加后台常驻的图标内存。
    private let decodedIcons = NSMapTable<NSString, NSImage>.strongToWeakObjects()
    private let decodedIconsLock = NSLock()
    private let loadQueue = DispatchQueue(label: "com.local.launchpad.icon",
                                          qos: .userInitiated)

    private init() {
        cache.totalCostLimit = 4 * 1024 * 1024
    }

    func releaseCachedIcons() {
        cache.removeAllObjects()
    }

    static func pixelSize(for points: CGFloat) -> Int {
        switch points {
        case ...24: return 48
        case ...64: return 128
        default: return 160
        }
    }

    private func key(for item: AppItem, pixels: Int) -> NSString {
        "\(pixels):\(item.path ?? item.id)" as NSString
    }

    func cachedIcon(for item: AppItem, pixels: Int) -> NSImage? {
        cachedIcon(forKey: key(for: item, pixels: pixels))
    }

    private func cachedIcon(forKey key: NSString) -> NSImage? {
        if let hit = cache.object(forKey: key) { return hit }
        decodedIconsLock.lock()
        defer { decodedIconsLock.unlock() }
        return decodedIcons.object(forKey: key)
    }

    func loadIcon(for item: AppItem, pixels: Int, completion: @escaping (NSImage) -> Void) {
        if let hit = cachedIcon(for: item, pixels: pixels) {
            completion(hit)
            return
        }
        let cacheKey = key(for: item, pixels: pixels)
        loadQueue.async { [self] in
            let image = autoreleasepool {
                if let hit = cachedIcon(forKey: cacheKey) { return hit }
                let source = item.path.map { NSWorkspace.shared.icon(forFile: $0) }
                    ?? NSWorkspace.shared.icon(for: .applicationBundle)
                guard let (small, bytes) = downsample(source, pixels: pixels) else {
                    return source
                }
                decodedIconsLock.lock()
                decodedIcons.setObject(small, forKey: cacheKey)
                decodedIconsLock.unlock()
                cache.setObject(small, forKey: cacheKey, cost: bytes)
                return small
            }
            DispatchQueue.main.async { completion(image) }
        }
    }

    private func downsample(_ source: NSImage, pixels: Int) -> (NSImage, Int)? {
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        ), let context = NSGraphicsContext(bitmapImageRep: rep) else { return nil }

        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = context
        context.imageInterpolation = .high
        source.draw(in: NSRect(x: 0, y: 0, width: pixels, height: pixels),
                    from: NSRect(origin: .zero, size: source.size),
                    operation: .copy, fraction: 1)

        let image = NSImage(size: NSSize(width: pixels, height: pixels))
        image.cacheMode = .never
        image.addRepresentation(rep)
        return (image, rep.bytesPerRow * rep.pixelsHigh)
    }
}

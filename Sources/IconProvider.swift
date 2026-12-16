import Foundation
import CryptoKit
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

    private var pending: [NSString: [(NSImage) -> Void]] = [:]
    private let disk = IconDiskCache()
    private let pressure = DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical], queue: .main)

    private init() {
        pressure.setEventHandler { [weak self] in self?.cache.removeAllObjects() }
        pressure.resume()
        // 容纳默认网格的当前页和两侧预加载页。窗口隐藏后仍可复用，
        // 系统有内存压力时由 NSCache 回收。
        cache.totalCostLimit = 12 * 1024 * 1024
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
        // IconLoader 由主线程调用，多个视图共享一次读取及解码。
        dispatchPrecondition(condition: .onQueue(.main))
        if pending[cacheKey] != nil {
            pending[cacheKey]?.append(completion)
            return
        }
        pending[cacheKey] = [completion]
        loadQueue.async { [self] in
            let image = autoreleasepool {
                if let hit = cachedIcon(forKey: cacheKey) { return hit }
                let file = item.path.flatMap { disk.file(path: $0, pixels: pixels) }
                let small: NSImage
                if let mapped = disk.mappedImage(file, pixels: pixels) {
                    small = mapped
                } else {
                    let source = item.path.map { NSWorkspace.shared.icon(forFile: $0) }
                        ?? NSWorkspace.shared.icon(for: .applicationBundle)
                    guard let rep = Self.bitmap(pixels), draw(source, into: rep, pixels: pixels) else { return source }
                    disk.save(rep, to: file)
                    small = makeImage(rep, pixels: pixels)
                }
                decodedIconsLock.lock()
                decodedIcons.setObject(small, forKey: cacheKey)
                decodedIconsLock.unlock()
                cache.setObject(small, forKey: cacheKey, cost: pixels * pixels * 4)
                return small
            }
            DispatchQueue.main.async { [self] in
                pending.removeValue(forKey: cacheKey)?.forEach { $0(image) }
            }
        }
    }

    static func bitmap(_ pixels: Int) -> NSBitmapImageRep? {
        NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: pixels * 4, bitsPerPixel: 32)
    }

    private func draw(_ source: NSImage, into rep: NSBitmapImageRep, pixels: Int) -> Bool {
        guard let context = NSGraphicsContext(bitmapImageRep: rep) else { return false }
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = context
        context.imageInterpolation = .high
        source.draw(in: NSRect(x: 0, y: 0, width: pixels, height: pixels),
                    from: .zero, operation: .copy, fraction: 1)
        return true
    }

    private func makeImage(_ rep: NSBitmapImageRep, pixels: Int) -> NSImage {
        let image = NSImage(size: NSSize(width: pixels, height: pixels))
        image.cacheMode = .never
        image.addRepresentation(rep)
        return image
    }
}

/// 仅由串行图标队列使用。按应用修改时间区分版本，直接恢复预缩放 RGBA。
final class IconDiskCache {
    private let root: URL
    private let limit: Int
    private var bytes = 0
    private var ready = false

    init(root: URL = URL.cachesDirectory.appendingPathComponent("com.local.launchpad/icons-v1"),
         limit: Int = 64 * 1024 * 1024) {
        self.root = root
        self.limit = limit
    }

    func file(path: String, pixels: Int) -> URL? {
        let url = URL(fileURLWithPath: path)
        guard let date = try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate else { return nil }
        let key = "\(pixels):\(date.timeIntervalSince1970):\(path)"
        let hash = SHA256.hash(data: Data(key.utf8)).map { String(format: "%02x", $0) }.joined()
        return root.appendingPathComponent(hash + ".rgba")
    }

    // 直接保留文件映射，系统可回收干净的页。写入始终原子替换，旧映射继续有效。
    func mappedImage(_ file: URL?, pixels: Int) -> NSImage? {
        guard let file, let data = try? NSData(contentsOf: file, options: .mappedIfSafe),
              data.length == pixels * pixels * 4,
              let provider = CGDataProvider(data: data),
              let bitmap = CGImage(width: pixels, height: pixels, bitsPerComponent: 8,
                  bitsPerPixel: 32, bytesPerRow: pixels * 4, space: CGColorSpaceCreateDeviceRGB(),
                  bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                  provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
        else { return nil }
        let image = NSImage(cgImage: bitmap, size: NSSize(width: pixels, height: pixels))
        image.cacheMode = .never
        return image
    }

    func save(_ rep: NSBitmapImageRep, to file: URL?) {
        let count = rep.bytesPerRow * rep.pixelsHigh
        guard let file, let ptr = rep.bitmapData, count <= limit else { return }
        do {
            if !ready || bytes + count > limit {
                try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
                try trim(reserving: count)
                ready = true
            }
            try Data(bytes: ptr, count: count).write(to: file, options: .atomic)
            bytes += count
        } catch { ready = false }
    }

    private func trim(reserving count: Int) throws {
        let keys: Set<URLResourceKey> = [.contentModificationDateKey, .fileSizeKey, .isRegularFileKey]
        let urls = try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: Array(keys))
        var entries: [(URL, Date, Int)] = []
        bytes = 0
        for url in urls where url.pathExtension == "rgba" {
            guard let info = try? url.resourceValues(forKeys: keys), info.isRegularFile == true else { continue }
            entries.append((url, info.contentModificationDate ?? .distantPast, info.fileSize ?? 0))
            bytes += info.fileSize ?? 0
        }
        guard bytes + count > limit else { return }
        for (url, _, size) in entries.sorted(by: { $0.1 < $1.1 }) {
            try FileManager.default.removeItem(at: url)
            bytes -= size
            if bytes + count <= limit * 3 / 4 { break }
        }
    }
}

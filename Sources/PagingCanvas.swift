import SwiftUI
import AppKit
import QuartzCore

let pagingPageCooldown: TimeInterval = 0.55
let pagingStepDuration: TimeInterval = 0.34

let pagingUnbracketedTrackpadIdleInterval: TimeInterval = 0.065

func pagingPageGap(iconSpacing: CGFloat) -> CGFloat {
    max(0, iconSpacing) * 1.5
}

struct WheelPageInput {
    private var direction = 0
    private var strokeStart: TimeInterval = 0
    private var lastEvent: TimeInterval = 0

    mutating func step(delta: CGFloat, at timestamp: TimeInterval) -> Int? {
        guard delta.isFinite, delta != 0, timestamp.isFinite else { return nil }
        let next = delta < 0 ? 1 : -1
        let repeats = next == direction && timestamp >= lastEvent
            && timestamp - lastEvent < 0.08 && timestamp - strokeStart < 0.50
        lastEvent = timestamp
        guard !repeats else { return nil }
        direction = next
        strokeStart = timestamp
        return next
    }
}

private let pagingStepCurve = UnitCurve.bezier(startControlPoint: UnitPoint(x: 0.20, y: 0),
                                              endControlPoint: UnitPoint(x: 0.32, y: 1))

func pagingStepProgress(_ progress: CGFloat) -> CGFloat {
    CGFloat(pagingStepCurve.value(at: Double(min(1, max(0, progress)))))
}

func pagingBoundaryOffset(_ offset: CGFloat, page: Int, pageCount: Int,
                          resistance: CGFloat) -> CGFloat {
    if (page == 0 && offset > 0) || (page == pageCount - 1 && offset < 0) {
        return offset * resistance
    }
    return offset
}

func pagingDestination(page: Int, pageCount: Int, offset: CGFloat, stride: CGFloat,
                       cancelled: Bool, fromScroll: Bool) -> Int {
    let threshold = fromScroll ? pagingSettleThreshold(stride: stride) : stride * 0.16
    guard !cancelled, abs(offset) >= threshold else { return page }
    return min(max(page + (offset < 0 ? 1 : -1), 0), pageCount - 1)
}

func pagingSettleThreshold(stride: CGFloat) -> CGFloat {
    max(1, stride * 0.04)
}

let pagingDragSettleDuration: TimeInterval = 0.32

func pagingScrollSettleDuration(from start: CGFloat, to end: CGFloat, stride: CGFloat) -> TimeInterval {
    let distance = min(1, abs(end - start) / max(1, stride))
    return 0.26 + 0.18 * Double(distance)
}

/// 三次曲线继承上一段的速度，并在落位时减速到零。
func pagingScrollProgress(_ progress: CGFloat, initialSlope: CGFloat) -> CGFloat {
    let p = min(1, max(0, progress))
    let slope = min(3, max(0, initialSlope))
    return p * p * (3 - 2 * p) + slope * p * (1 - p) * (1 - p)
}

/// 起步和落位时速度都归零，弹性设置只控制末尾的小幅回弹。
func jellyProgress(_ progress: CGFloat, jelly: CGFloat) -> CGFloat {
    let p = min(max(progress, 0), 1)
    let strength = min(max(jelly, 0), 1)
    let arrival = 1 - 0.20 * strength
    if p <= arrival {
        let t = p / arrival
        return t * t * (3 - 2 * t)
    }
    let t = (p - arrival) / (1 - arrival)
    let rebound = sin(.pi * t)
    return 1 + 0.018 * strength * rebound * rebound
}

/// 连续事件只改变当前页的预览位移，手势结束后才提交相邻页。
func pagingScrollOffset(_ offset: CGFloat, page: Int, pageCount: Int, stride: CGFloat) -> CGFloat {
    let bounded = min(stride, max(-stride, offset))
    return pagingBoundaryOffset(bounded, page: page, pageCount: pageCount, resistance: 0.2)
}

func pagingTrackOffset(_ offset: CGFloat, anchor: Int, stride: CGFloat) -> CGFloat {
    offset - CGFloat(anchor) * stride
}

func pagingScrollFollowOffset(from offset: CGFloat, to target: CGFloat, stride: CGFloat,
                              elapsed: TimeInterval) -> CGFloat {
    let remaining = target - offset
    let limit = stride * CGFloat(12 * max(0, elapsed))
    return offset + min(limit, max(-limit, remaining))
}

/// 分页偏移只写入宿主图层，不发布 SwiftUI 状态。
/// 页面内容由 SwiftUI 托管，逐帧位移不触发布局或视图树更新。
final class PagingMotion: NSObject {
    private var position: CGFloat = 0
    var offset: CGFloat {
        get { position }
        set {
            position = newValue
            applyOffset?(newValue)
        }
    }
    var applyOffset: ((CGFloat) -> Void)?
    var generation = 0
    private var displayLink: CADisplayLink?
    private var advanceFrame: ((CFTimeInterval) -> Void)?
    private var velocity: CGFloat = 0
    private var trackingScrollPreview = false
    private(set) var scrollPreviewTarget: CGFloat?

    func resetOffset() {
        clearScrollPreview()
        offset = 0
    }

    func resetOffsetWithoutRendering() {
        setOffsetWithoutRendering(0)
        clearScrollPreview()
    }

    func setOffsetWithoutRendering(_ offset: CGFloat) {
        position = offset
    }

    func previewScroll(to target: CGFloat, stride: CGFloat) {
        let now = CACurrentMediaTime()
        scrollPreviewTarget = target
        guard !trackingScrollPreview, abs(offset - target) > 0.15 else { return }
        generation += 1
        guard startDisplayLinkIfNeeded() else {
            offset = target
            return
        }
        trackingScrollPreview = true
        var previousTime = now
        // 同一串事件只改变目标位移，刷新回调持续跟随最新目标。
        advanceFrame = { [weak self] timestamp in
            guard let self, let target = self.scrollPreviewTarget else { return }
            let elapsed = timestamp - previousTime
            guard elapsed > 0 else { return }
            let next = pagingScrollFollowOffset(from: self.offset, to: target, stride: stride,
                                                elapsed: elapsed)
            previousTime = timestamp
            if abs(next - target) < 0.15 {
                self.offset = target
                self.stopFrames()
            } else {
                self.velocity = (next - self.offset) / CGFloat(elapsed)
                self.offset = next
            }
        }
    }

    func clearScrollPreview() {
        scrollPreviewTarget = nil
    }

    func stopFrames() {
        displayLink?.invalidate()
        displayLink = nil
        advanceFrame = nil
        velocity = 0
        trackingScrollPreview = false
    }

    func animateOffset(to target: CGFloat, duration: TimeInterval, jelly: CGFloat,
                       generation expectedGeneration: Int,
                       usesStepCurve: Bool = false, carriesScrollVelocity: Bool = false,
                       completion: @escaping () -> Void) {
        let from = offset
        let distance = target - from
        let initialSlope = abs(distance) > 0.01 && velocity != 0
            ? velocity * CGFloat(duration) / distance : 1.2
        trackingScrollPreview = false
        if abs(distance) <= 0.15 || LauncherMotion.reduced {
            stopFrames()
            offset = target
            completion()
            return
        }
        guard startDisplayLinkIfNeeded() else {
            offset = target
            completion()
            return
        }
        let start = CACurrentMediaTime()
        advanceFrame = { [weak self] timestamp in
            guard let self, self.generation == expectedGeneration else {
                self?.stopFrames()
                return
            }
            let progress = CGFloat(max(0, (timestamp - start) / duration))
            if progress >= 1 {
                self.offset = target
                self.stopFrames()
                completion()
            } else {
                let eased = carriesScrollVelocity
                    ? pagingScrollProgress(progress, initialSlope: initialSlope)
                    : (usesStepCurve ? pagingStepProgress(progress) : jellyProgress(progress, jelly: jelly))
                self.offset = from + distance * eased
            }
        }
    }

    private func startDisplayLinkIfNeeded() -> Bool {
        if displayLink != nil { return true }
        let screen = NSApp.windows.first(where: { $0 is LaunchpadWindow && $0.isVisible })?.screen
            ?? NSScreen.main
        guard let link = screen?.displayLink(target: self, selector: #selector(displayFrame(_:)))
        else { return false }
        displayLink = link
        if let maximum = screen?.maximumFramesPerSecond, maximum > 0 {
            link.preferredFrameRateRange = CAFrameRateRange(minimum: Float(min(60, maximum)),
                                                           maximum: Float(maximum),
                                                           preferred: Float(maximum))
        }
        link.add(to: .main, forMode: .common)
        return true
    }

    @objc private func displayFrame(_ link: CADisplayLink) {
        advanceFrame?(link.targetTimestamp)
    }
}

struct PagingSnapshotPage: Equatable {
    let index: Int
    let items: [GridItem]

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.index == rhs.index && lhs.items.count == rhs.items.count
            && zip(lhs.items, rhs.items).allSatisfy { $0.matchesIconPresentation(of: $1) }
    }
}

/// 进入分页时冻结的页面快照：拖动全程不再读 store，也不重建图标视图。
/// revision 递增才代表内容需要刷新，数组本身不参与比较（GridItem 非 Equatable）。
struct PagingSnapshot: Equatable {
    let revision: Int
    let page: Int
    let grid: GridMetrics
    let darkLabels: Bool
    let editing: Bool
    let prev: PagingSnapshotPage?
    let current: PagingSnapshotPage
    let next: PagingSnapshotPage?
    let icon: CGFloat
    let cw: CGFloat
    let ch: CGFloat
    let width: CGFloat
    let height: CGFloat
    let stride: CGFloat

    static func == (lhs: PagingSnapshot, rhs: PagingSnapshot) -> Bool {
        lhs.revision == rhs.revision && lhs.page == rhs.page && lhs.grid == rhs.grid && lhs.darkLabels == rhs.darkLabels && lhs.editing == rhs.editing
            && lhs.icon == rhs.icon && lhs.cw == rhs.cw && lhs.ch == rhs.ch
            && lhs.width == rhs.width && lhs.height == rhs.height
            && lhs.stride == rhs.stride
    }
}

/// 页面快照由 SwiftUI 托管，逐帧位移直接更新宿主图层变换。
struct PagingCanvas: NSViewRepresentable {
    let snap: PagingSnapshot
    let motion: PagingMotion

    final class Coordinator {
        var motion: PagingMotion

        init(motion: PagingMotion) {
            self.motion = motion
        }

        func bind(to view: PagingCanvasHostView) {
            motion.applyOffset = { [weak view] value in view?.setOffset(value) }
        }

        func unbind() {
            motion.applyOffset = nil
        }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(motion: motion)
    }

    func makeNSView(context: Context) -> PagingCanvasHostView {
        let view = PagingCanvasHostView(frame: NSRect(x: 0, y: 0,
                                                       width: snap.width,
                                                       height: snap.height))
        view.present(snap, offset: motion.offset)
        context.coordinator.bind(to: view)
        return view
    }

    func updateNSView(_ nsView: PagingCanvasHostView, context: Context) {
        context.coordinator.motion = motion
        nsView.present(snap, offset: motion.offset)
        context.coordinator.bind(to: nsView)
    }

    static func dismantleNSView(_ nsView: PagingCanvasHostView, coordinator: Coordinator) {
        coordinator.unbind()
    }
}

final class PagingCanvasHostView: NSView {
    // 页面对应用布局中的绝对位置。滚到相邻页时，目标页的宿主、
    // 内容和屏幕位置都不变，只更新页码以及窗口两侧的预加载页。
    private let track = NSView()
    private var pageViews: [Int: NSHostingView<StaticGrid>] = [:]
    private var snapshot: PagingSnapshot?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.masksToBounds = true
        track.wantsLayer = true
        track.layer?.masksToBounds = false
        track.frame = bounds
        addSubview(track)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func layout() {
        super.layout()
        if track.frame != bounds {
            track.frame = bounds
        }
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func present(_ newSnapshot: PagingSnapshot, offset: CGFloat) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }

        if snapshot != newSnapshot {
            snapshot = newSnapshot
            let snap = newSnapshot
            let slots = [(snap.current, snap.page), (snap.prev, snap.page - 1), (snap.next, snap.page + 1)]
            let retained = Set(slots.compactMap { $0.0?.index })
            for index in Array(pageViews.keys) where !retained.contains(index) {
                pageViews.removeValue(forKey: index)?.removeFromSuperview()
            }

            for (content, slot) in slots {
                guard let content else { continue }
                let grid = StaticGrid(items: content.items, grid: snap.grid, darkLabels: snap.darkLabels, editing: snap.editing, iconSize: snap.icon, cw: snap.cw, ch: snap.ch)
                // 以当前页为原点布局（当前页始终位于 x = 0，完全落在 track.bounds 内），
                // 避免非首页的 NSHostingView 处于父视图边界外导致首次布局或变换异常。
                let frame = NSRect(x: CGFloat(slot - snap.page) * snap.stride, y: 0,
                                   width: snap.width, height: snap.height)
                if let view = pageViews[content.index] {
                    if view.rootView != grid { view.rootView = grid }
                    if view.frame != frame { view.frame = frame }
                } else {
                    let view = NSHostingView(rootView: grid)
                    view.frame = frame
                    view.wantsLayer = true
                    track.addSubview(view)
                    if slot == snap.page { view.layoutSubtreeIfNeeded() }
                    pageViews[content.index] = view
                }
            }
        }
        applyOffset(offset)
    }

    func setOffset(_ offset: CGFloat) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        applyOffset(offset)
        CATransaction.commit()
    }

    private func applyOffset(_ offset: CGFloat) {
        guard snapshot != nil else { return }
        track.layer?.transform = CATransform3DMakeTranslation(offset, 0, 0)
    }
}

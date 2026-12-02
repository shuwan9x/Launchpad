import AppKit
import SQLite3

@main
struct PagingInputTests {
    static func main() {
        var failures = 0
        func check(_ condition: Bool, _ name: String) {
            if condition {
                print("PASS: \(name)")
            } else {
                failures += 1
                print("FAIL: \(name)")
            }
        }

        let dockDisplay = NSRect(x: -1200, y: -120, width: 1200, height: 800)
        let bottomVisible = NSRect(x: -1200, y: -45, width: 1200, height: 690)
        let sideVisible = NSRect(x: -1140, y: -120, width: 1140, height: 765)
        check(AppDelegate.isInDockBand(NSPoint(x: -400, y: -85), frame: dockDisplay,
                                       visible: bottomVisible, orientation: "bottom", autoHideDepth: 0)
                && !AppDelegate.isInDockBand(NSPoint(x: -400, y: 675), frame: dockDisplay,
                                            visible: bottomVisible, orientation: "bottom", autoHideDepth: 0)
                && AppDelegate.isInDockBand(NSPoint(x: -1185, y: 300), frame: dockDisplay,
                                           visible: sideVisible, orientation: "left", autoHideDepth: 0)
                && AppDelegate.isInDockBand(NSPoint(x: -25, y: 300), frame: dockDisplay,
                                           visible: dockDisplay, orientation: "right", autoHideDepth: 68),
              "Dock edge hit testing works on offset screens without treating the menu bar as Dock")

        let panelSize = CGSize(width: 900, height: 640)
        for anchor in [CGPoint.zero, CGPoint(x: 0.5, y: 0.5), CGPoint(x: 1, y: 1)] {
            for scale: CGFloat in [0.94, 1.08] {
                let transform = LauncherMotion.centeredScale(scale, size: panelSize, anchor: anchor)
                let centerX = (0.5 - anchor.x) * panelSize.width
                let centerY = (0.5 - anchor.y) * panelSize.height
                check(abs(centerX * transform.m11 + transform.m41 - centerX) < 0.001
                        && abs(centerY * transform.m22 + transform.m42 - centerY) < 0.001,
                      "panel center remains fixed while scaling around anchor \(anchor) by \(scale)")
            }
        }

        let opening = LauncherMotion.windowAppearance(from: .opening, showing: true, fraction: 0.4)
        let closing = LauncherMotion.windowAppearance(from: .shown, showing: false, fraction: 0.4)
        check(opening.opacity > 0 && opening.opacity < 1 && opening.blur == 0
                && LauncherMotion.windowAppearance(from: opening, showing: false, fraction: 0) == opening
                && LauncherMotion.windowAppearance(from: closing, showing: true, fraction: 0) == closing,
              "window transitions reverse without jumping in size, opacity or blur")
        let earlyClosing = LauncherMotion.windowAppearance(from: .shown, showing: false, fraction: 0.20)
        let lateOpening = LauncherMotion.windowAppearance(from: .opening, showing: true, fraction: 0.75)
        check(earlyClosing.scale < 1.002 && earlyClosing.opacity < 1 && earlyClosing.blur > 0
                && closing.scale > 1 && closing.blur > earlyClosing.blur
                && opening.scale > lateOpening.scale && lateOpening.scale > 1
                && opening.opacity < lateOpening.opacity && lateOpening.opacity < 1
                && LauncherMotion.windowAppearance(from: .shown, showing: false, fraction: 1) == .closed
                && LauncherMotion.windowAppearance(from: .opening, showing: true, fraction: 1) == .shown,
              "click entry settles from a larger scale and dismissal dims before expanding")

        func fourContacts(radius: CGFloat, center: CGFloat = 0.5) -> [Int32: CGPoint] {
            [1: CGPoint(x: center - radius, y: 0.5),
             2: CGPoint(x: center + radius, y: 0.5),
             3: CGPoint(x: center, y: 0.5 - radius),
             4: CGPoint(x: center, y: 0.5 + radius)]
        }
        var inwardGate = SystemPinchGate()
        check(!inwardGate.consumes(fourContacts(radius: 0.16), fingerCount: 4)
                && !inwardGate.consumes(fourContacts(radius: 0.16, center: 0.65), fingerCount: 4)
                && inwardGate.consumes(fourContacts(radius: 0.155), fingerCount: 4)
                && inwardGate.consumes([1: CGPoint(x: 0.5, y: 0.5)], fingerCount: 4)
                && inwardGate.consumes([:], fingerCount: 4)
                && !inwardGate.consumes(fourContacts(radius: 0.16), fingerCount: 4),
              "an inward pinch is claimed through release and the next gesture starts unclaimed")
        var outwardGate = SystemPinchGate()
        check(!outwardGate.consumes(fourContacts(radius: 0.16), fingerCount: 4)
                && !outwardGate.consumes(fourContacts(radius: 0.18), fingerCount: 4)
                && !outwardGate.consumes(fourContacts(radius: 0.15), fingerCount: 4)
                && !outwardGate.consumes([:], fingerCount: 4),
              "an outward pinch passes through even if it reverses direction")
        var slightExpansion = SystemPinchGate()
        check(!slightExpansion.consumes(fourContacts(radius: 0.16), fingerCount: 4)
                && !slightExpansion.consumes(fourContacts(radius: 0.165), fingerCount: 4)
                && slightExpansion.consumes(fourContacts(radius: 0.155), fingerCount: 4),
              "a small outward adjustment does not prevent claiming the following inward pinch")
        var shortPinch = TrackpadPinch()
        _ = shortPinch.update(fourContacts(radius: 0.16), fingerCount: 4, panelVisible: false, at: 0)
        _ = shortPinch.update(fourContacts(radius: 0.146), fingerCount: 4, panelVisible: false, at: 0.03)
        if case .finish(true, true, _, _) = shortPinch.update([:], fingerCount: 4, panelVisible: false, at: 0.04) {
            check(true, "a short decisive inward pinch opens the panel")
        } else {
            check(false, "a short decisive inward pinch opens the panel")
        }
        var pinch = TrackpadPinch()
        check(pinch.update(fourContacts(radius: 0.16), fingerCount: 4, panelVisible: false, at: 0) == nil
                && pinch.update(fourContacts(radius: 0.16, center: 0.65), fingerCount: 4, panelVisible: false, at: 0.05) == nil
                && pinch.update(fourContacts(radius: 0.18), fingerCount: 4, panelVisible: false, at: 0.10) == nil,
              "four-finger translation and expansion do not open a hidden panel")
        let near = pinch.update(fourContacts(radius: 0.14), fingerCount: 4, panelVisible: false, at: 0.16)
        let far = pinch.update(fourContacts(radius: 0.12), fingerCount: 4, panelVisible: true, at: 0.19)
        if case let .update(true, nearProgress) = near, case let .update(true, farProgress) = far {
            check(nearProgress < farProgress && farProgress >= 0.40,
                  "four-finger contraction drives live progress even once the preview is shown")
        } else {
            check(false, "four-finger contraction drives live progress")
        }
        if case let .finish(true, true, _, velocity) = pinch.update([:], fingerCount: 4, panelVisible: true, at: 0.20) {
            check(velocity > 0, "releasing a contracted pinch carries its measured velocity")
        } else {
            check(false, "releasing a contracted pinch commits")
        }

        _ = pinch.update(fourContacts(radius: 0.16), fingerCount: 4, panelVisible: true, at: 1)
        _ = pinch.update(fourContacts(radius: 0.18), fingerCount: 4, panelVisible: true, at: 1.06)
        if case let .finish(false, false, _, velocity) = pinch.update([:], fingerCount: 4, panelVisible: true, at: 1.30) {
            check(velocity == 0, "holding before release discards stale momentum and restores the panel")
        } else {
            check(false, "releasing a short expansion restores the visible panel")
        }
        _ = pinch.update(fourContacts(radius: 0.16), fingerCount: 4, panelVisible: true, at: 2)
        _ = pinch.update(fourContacts(radius: 0.22), fingerCount: 4, panelVisible: true, at: 2.08)
        if case .finish(false, true, _, _) = pinch.update([:], fingerCount: 4, panelVisible: true, at: 2.10) {
            check(true, "releasing a sufficiently expanded pinch closes the panel")
        } else {
            check(false, "releasing a sufficiently expanded pinch closes the panel")
        }

        let endOfPinch = LauncherMotion.trackpadAppearance(opening: false, progress: 1)
        let beyondPinch = LauncherMotion.trackpadAppearance(opening: false, progress: 1.5)
        check(beyondPinch.scale < endOfPinch.scale && beyondPinch.scale > endOfPinch.scale - 0.015
                && beyondPinch.opacity == endOfPinch.opacity,
              "excess pinch movement compresses geometrically with bounded opacity")
        let release = LauncherMotion.PinchSettlement(opening: true, progress: 0.5, velocity: 2)
        let still = LauncherMotion.PinchSettlement(opening: true, progress: 0.5, velocity: 0)
        let duration = release.duration(showing: true)
        check(release.appearance(showing: true, fraction: 0, duration: duration)
                == LauncherMotion.trackpadAppearance(opening: true, progress: 0.5)
                && release.appearance(showing: true, fraction: 0.1, duration: duration).opacity
                    > still.appearance(showing: true, fraction: 0.1, duration: duration).opacity
                && release.appearance(showing: true, fraction: 1, duration: duration) == .shown,
              "settling preserves the release state, carries velocity and ends exactly")

        for sign: CGFloat in [-1, 1] {
            var wheel = WheelPageInput()
            let step = sign < 0 ? 1 : -1
            check(wheel.step(delta: 0, at: 0) == nil
                    && wheel.step(delta: .nan, at: 0) == nil,
                  "zero and invalid wheel events do not trigger a page")
            check(wheel.step(delta: sign, at: 0) == step
                    && wheel.step(delta: 5 * sign, at: 0.04) == nil
                    && wheel.step(delta: sign, at: 0.10) == nil
                    && wheel.step(delta: sign, at: 0.19) == step,
                  "wheel motion starts immediately and a pause permits another page in either direction")
            check(wheel.step(delta: -sign, at: 0.20) == -step,
                  "reversing wheel direction can immediately retarget a page")
        }
        var sustainedWheel = WheelPageInput()
        let sustainedSteps = (0...12).compactMap {
            sustainedWheel.step(delta: -1, at: Double($0) * 0.05)
        }
        check(sustainedSteps == [1, 1],
              "sustained wheel motion can repeat only after the half-second gate")

        typealias Router = AppDelegate.ScrollGestureRouter
        var router = Router()
        let zero = router.decide(phase: [], momentum: [], continuous: false, delta: 0)
        check(!zero.allowsDelta && !zero.wheelMotion,
              "empty discrete events do not enter paging")

        router = Router()
        var deltas: [CGFloat] = []
        for value: CGFloat in [-13, -3, -19, -4] {
            let route = router.decide(phase: [], momentum: [], continuous: true, delta: value)
            if route.allowsDelta { deltas.append(value) }
            check(route.wheelMotion && route.trackpadPath,
                  "continuous mouse movement uses the live page offset")
        }
        check(deltas == [-13, -3, -19, -4],
              "all continuous mouse deltas are forwarded without throttling")
        let wheelEnd = router.decide(phase: .ended, momentum: [], continuous: true, delta: 0)
        let duplicateEnd = router.decide(phase: .ended, momentum: [], continuous: true, delta: -1)
        check(wheelEnd.postEnd && wheelEnd.gestureEnded && !duplicateEnd.postEnd,
              "a continuous mouse gesture settles once and ignores duplicate ends")

        router = Router()
        let firstWheelDelta = router.decide(phase: [], momentum: [], continuous: true, delta: -13)
        let laterWheelDelta = router.decide(phase: [], momentum: [], continuous: true, delta: -6)
        check(firstWheelDelta.wheelMotion && laterWheelDelta.wheelMotion
                && laterWheelDelta.allowsDelta,
              "later deltas in one interpolated wheel stream keep following the pointer")

        router = Router()
        let changed = router.decide(phase: .changed, momentum: [],
                                    continuous: true, delta: -20)
        check(changed.trackpadPath && changed.allowsDelta && !changed.wheelMotion && changed.needsIdleEnd,
              "a trackpad entering mid-gesture remains continuous")

        router = Router()
        _ = router.decide(phase: .began, momentum: [], continuous: true, delta: -20)
        let inertia = router.decide(phase: [], momentum: .began,
                                    continuous: true, delta: -8)
        check(inertia.postEnd && !inertia.allowsDelta && !inertia.wheelMotion,
              "momentum settles an active trackpad if its end was missed")

        router = Router()
        _ = router.decide(phase: .began, momentum: [], continuous: true, delta: -20)
        _ = router.decide(phase: [], momentum: [], continuous: false, delta: -1)
        let switchedDevice = router.decide(phase: [], momentum: [],
                                           continuous: true, delta: -8)
        check(switchedDevice.wheelMotion && switchedDevice.allowsDelta,
              "switching devices does not retain a trackpad latch")

        router = Router()
        _ = router.decide(phase: .mayBegin, momentum: [], continuous: true, delta: 0)
        let began = router.decide(phase: .began, momentum: [], continuous: true, delta: -8)
        let moved = router.decide(phase: .changed, momentum: [], continuous: true, delta: -50)
        let end = router.decide(phase: .ended, momentum: [], continuous: true, delta: -3)
        let repeated = router.decide(phase: .ended, momentum: [], continuous: true, delta: -3)
        check(began.allowsDelta && moved.allowsDelta && end.allowsDelta
                && end.postEnd && !end.cancelled && !repeated.postEnd,
              "standard trackpad input forwards the final delta and settles once")

        router = Router()
        _ = router.decide(phase: .began, momentum: [], continuous: true, delta: -80)
        let cancelled = router.decide(phase: .cancelled, momentum: [],
                                      continuous: true, delta: -30)
        check(cancelled.postEnd && cancelled.cancelled && !cancelled.allowsDelta
                && !cancelled.wheelMotion,
              "a cancelled trackpad returns to its page without extra displacement")

        var inertiaDeltas = 0
        for phase: NSEvent.Phase in [.began, .changed, .changed, .ended] {
            let route = router.decide(phase: [], momentum: phase, continuous: true, delta: -18)
            inertiaDeltas += route.allowsDelta ? 1 : 0
            check(!route.allowsDelta, "momentum \(phase.rawValue) never forwards movement")
        }
        check(inertiaDeltas == 0,
              "momentum after cancellation never turns or settles another page")
        let nextGesture = router.decide(phase: [], momentum: [], continuous: true, delta: 10)
        check(nextGesture.wheelMotion && nextGesture.allowsDelta,
              "a new interpolated gesture works immediately after momentum")
        router = Router()
        check(router.decide(phase: [], momentum: [], continuous: true, delta: -8).wheelMotion,
              "resetting on window reopen admits the first new wheel gesture")

        router = Router()
        var alternating: [CGFloat] = []
        for value: CGFloat in [-14, -12, 0, 11, 15, 0, -16] {
            let route = router.decide(phase: [], momentum: [], continuous: true, delta: value)
            if route.allowsDelta { alternating.append(value) }
            if value == 0 {
                _ = router.decide(phase: .ended, momentum: [], continuous: true, delta: 0)
            }
        }
        check(alternating == [-14, -12, 11, 15, -16],
              "continuous movement follows reversals in both directions")

        router = Router()
        let discrete = (0..<3).map { _ in
            router.decide(phase: [], momentum: [], continuous: false, delta: -1)
        }
        check(discrete.allSatisfy { $0.allowsDelta && !$0.trackpadPath && !$0.wheelMotion },
              "rapid discrete wheel steps remain independent")

        check(GridMetrics.standard.pageSize == 28
                && GridMetrics(columns: 6, rows: 5).pageSize == 30
                && GridMetrics(columns: 0, rows: 20).pageSize == 18,
              "grid dimensions drive page capacity and clamp invalid saved settings")
        check(GridMetrics.displayIcon(iconSize: 108, cellWidth: 78, cellHeight: 121) == 70
                && GridMetrics.displayIcon(iconSize: 108, cellWidth: 121, cellHeight: 90) == 56,
              "large icons fit the configured grid in both dimensions")

        let curves = [CGFloat(0), 0.7, 1]
        check(curves.allSatisfy { strength in
            abs(jellyProgress(0, jelly: strength)) < 0.000001
                && abs(jellyProgress(1, jelly: strength) - 1) < 0.000001
        }, "the page animation begins and ends at exact page positions")
        check(curves.allSatisfy { strength in
            abs(jellyProgress(0.001, jelly: strength)) < 0.0001
                && abs(jellyProgress(0.999, jelly: strength) - 1) < 0.0001
        }, "the page enters and leaves its endpoints without an abrupt velocity change")
        check((0...100).allSatisfy { jellyProgress(CGFloat($0) / 100, jelly: 0) <= 1 }
                && jellyProgress(0.9, jelly: 1) > 1,
              "rebound follows the jelly setting")

        let largeScroll = [-600.0, -900, -1200].reduce(CGFloat.zero) { offset, delta in
            pagingScrollOffset(offset + delta, page: 0, pageCount: 5, stride: 500)
        }
        check(largeScroll == -500
                && pagingDestination(page: 0, pageCount: 5, offset: largeScroll, stride: 500,
                                     cancelled: false, fromScroll: true) == 1,
              "large continuous scroll events can preview and commit only the adjacent page")
        let reverseScroll = pagingScrollOffset(2400, page: 3, pageCount: 5, stride: 500)
        check(reverseScroll == 500
                && pagingDestination(page: 3, pageCount: 5, offset: reverseScroll, stride: 500,
                                     cancelled: false, fromScroll: true) == 2,
              "large reverse scroll events commit only the previous page")
        check(pagingScrollOffset(3000, page: 0, pageCount: 5, stride: 500) == 100,
              "continuous input remains resisted at the first page")
        check(pagingSettleThreshold(stride: 1000) == 40,
              "short continuous gestures settle after four percent travel")
        check(pagingDestination(page: 1, pageCount: 3, offset: -50, stride: 500,
                                cancelled: false, fromScroll: true) == 2
                && pagingDestination(page: 1, pageCount: 3, offset: -50, stride: 500,
                                     cancelled: false, fromScroll: false) == 1,
              "trackpad and mouse drag share their respective page thresholds")
        check(pagingDestination(page: 1, pageCount: 3, offset: -450, stride: 500,
                                cancelled: true, fromScroll: true) == 1
                && pagingDestination(page: 2, pageCount: 3, offset: -450, stride: 500,
                                     cancelled: false, fromScroll: true) == 2,
              "cancelled and out-of-bounds gestures keep the current page")
        check(pagingDestination(page: 1, pageCount: 3, offset: -375, stride: 500,
                                cancelled: false, fromScroll: true) == 2
                && pagingDestination(page: 1, pageCount: 3, offset: 0, stride: 500,
                                     cancelled: false, fromScroll: true) == 1,
              "settling commits the net movement once and keeps the page when movement cancels")

        let pageCurve = (0...100).map { pagingStepProgress(CGFloat($0) / 100) }
        check(pageCurve.first == 0 && pageCurve.last == 1
                && zip(pageCurve, pageCurve.dropFirst()).allSatisfy { $0 < $1 }
                && pagingStepProgress(0.5) > 0.5,
              "the step curve eases out to the exact next page without overshooting")
        check(pagingStepProgress(0.001) < 0.0001 && 1 - pagingStepProgress(0.999) < 0.0001,
              "the step curve starts and finishes without an abrupt change in speed")

        check(pagingDragSettleDuration == 0.32,
              "mouse dragging retains its own settle duration")

        check(pagingPageGap(iconSpacing: 40) == 60 && pagingPageGap(iconSpacing: -2) == 0,
              "page spacing is one and a half times the horizontal icon gap")
        let largeFirstFrame = pagingScrollFollowOffset(from: 0, to: -500, stride: 500, elapsed: 1.0 / 60)
        let lightFirstFrame = pagingScrollFollowOffset(from: 0, to: -12, stride: 500, elapsed: 1.0 / 60)
        let reverse = pagingScrollFollowOffset(from: largeFirstFrame, to: 0, stride: 500, elapsed: 1.0 / 60)
        check(largeFirstFrame == -100 && lightFirstFrame == -12 && reverse == 0,
              "touchpad following moves light input immediately and smooths large jumps")
        let shortTrackpadSettle = pagingScrollSettleDuration(from: -400, to: -500, stride: 500)
        let fullTrackpadSettle = pagingScrollSettleDuration(from: 0, to: -500, stride: 500)
        check(abs(shortTrackpadSettle - 0.296) < 0.001 && abs(fullTrackpadSettle - 0.44) < 0.001,
              "trackpad landing restores the original distance-based timing")
        let coast = (0...100).map { pagingScrollProgress(CGFloat($0) / 100, initialSlope: 2) }
        check(coast.first == 0 && coast.last == 1
                && zip(coast, coast.dropFirst()).allSatisfy { $0 < $1 },
              "trackpad landing carries speed and settles without overshoot")

        let landingOffset = pagingTrackOffset(-900, anchor: 1, stride: 900)
        check(landingOffset == pagingTrackOffset(0, anchor: 2, stride: 900)
                && pagingTrackOffset(900, anchor: 2, stride: 900)
                    == pagingTrackOffset(0, anchor: 1, stride: 900),
              "committing either adjacent page leaves the rendered track in the exact same position")

        let apps = [
            AppItem(id: "wechat", name: "微信", bundleID: "com.tencent.xinWeChat",
                    path: "/Applications/WeChat.app", isFolder: false,
                    folderItems: nil, category: "社交"),
            AppItem(id: "xcode", name: "Xcode", bundleID: "com.apple.dt.Xcode",
                    path: "/Applications/Xcode.app", isFolder: false,
                    folderItems: nil, category: "开发者工具"),
        ]
        let searchLayout = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("launchpad-search-\(UUID().uuidString).json")
        let searchStore = LaunchpadStore(layoutFile: searchLayout, apps: apps,
                                         autoRefresh: false)
        searchStore.searchText = "社交"
        check(searchStore.visibleItems.map(\.id) == ["app:wechat"],
              "category names find programs in that category")
        searchStore.searchText = ""
        searchStore.selectedCategory = "开发者工具"
        searchStore.searchText = "微信"
        check(searchStore.visibleItems.isEmpty,
              "search respects the selected category")
        searchStore.selectedCategory = nil
        check(searchStore.visibleItems.map(\.id) == ["app:wechat"],
              "all category searches every program")

        do {
            let fm = FileManager.default
            let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            defer { try? fm.removeItem(at: root) }

            func makeApp(_ relativePath: String, id: String,
                         backgroundOnly: Bool = false) throws {
                let contents = root.appendingPathComponent(relativePath)
                    .appendingPathComponent("Contents")
                let executables = contents.appendingPathComponent("MacOS")
                try fm.createDirectory(at: executables, withIntermediateDirectories: true)
                try fm.copyItem(at: URL(fileURLWithPath: "/usr/bin/true"),
                                to: executables.appendingPathComponent("Tool"))
                let info: [String: Any] = [
                    "CFBundleIdentifier": id,
                    "CFBundleExecutable": "Tool",
                    "CFBundlePackageType": "APPL",
                    "LSUIElement": true,
                    "LSBackgroundOnly": backgroundOnly,
                ]
                let plist = try PropertyListSerialization.data(
                    fromPropertyList: info, format: .xml, options: 0
                )
                try plist.write(to: contents.appendingPathComponent("Info.plist"))
            }

            let menuApp = "One/Two/Three/Four/Menu Helper.APP"
            try makeApp(menuApp, id: "test.menu")
            try makeApp(menuApp + "/Contents/Helpers/Nested.app", id: "test.nested")
            try makeApp("Background.app", id: "test.background", backgroundOnly: true)
            let discovered = AppScanner.scanAllApps(roots: [root.path])
            check(discovered.map(\.id) == ["test.menu"],
                  "app scan includes deeply nested menu bar apps and excludes embedded and background apps")
            if let app = discovered.first {
                let original = root.appendingPathComponent(menuApp)
                check(AppUninstaller.applicationURL(for: app) == original.resolvingSymlinksInPath(),
                      "uninstall accepts an installed app bundle")

                var alias = app
                let aliasURL = root.appendingPathComponent("Alias.app")
                try fm.createSymbolicLink(at: aliasURL, withDestinationURL: original)
                alias.path = aliasURL.path
                check(AppUninstaller.applicationURL(for: alias) == nil,
                      "uninstall excludes symbolic links")

                var wrongBundle = app
                wrongBundle.bundleID = "test.different"
                check(AppUninstaller.applicationURL(for: wrongBundle) == nil,
                      "uninstall excludes paths now occupied by a different app")

                let layout = root.appendingPathComponent("layout.json")
                let store = LaunchpadStore(layoutFile: layout, apps: [app], autoRefresh: false)
                store.setFreeLayout(true)
                store.relocate(itemID: "app:" + app.id, toGlobalIndex: 3)
                check(store.items.count == 4 && store.items.prefix(3).allSatisfy(\.isEmptySlot),
                      "free layout preserves explicit empty positions on drop")
                store.hideApp(app)
                store.applyFreshApps([app])
                check(store.items.allSatisfy(\.isEmptySlot) && store.hiddenApps == [app],
                      "hidden apps stay hidden after an app scan")
                let backup = root.appendingPathComponent("backup.json")
                try store.exportLayout(to: backup)
                store.showApp(app)
                store.compactPages()
                check(store.items.map(\.id) == ["app:" + app.id],
                      "showing an app and compacting removes empty positions")
                try store.importLayout(from: backup)
                check(store.items.count == 4 && store.items.allSatisfy(\.isEmptySlot)
                        && store.hiddenApps == [app] && store.freeLayout,
                      "backup and restore preserve hidden apps and free-layout positions")
                store.showApp(app)
                let legacy = root.appendingPathComponent("db")
                var database: OpaquePointer?
                let openResult = sqlite3_open(legacy.path, &database)
                let sql = """
                    CREATE TABLE items (parent_id INTEGER, ordering INTEGER);
                    CREATE TABLE groups (item_id INTEGER, title TEXT);
                    CREATE TABLE apps (item_id INTEGER, bundleid TEXT);
                    INSERT INTO items VALUES (0, 0), (1, 0), (2, 0), (3, 0);
                    INSERT INTO groups VALUES (3, '工具');
                    INSERT INTO apps VALUES (4, 'test.menu');
                    """
                let createResult = sqlite3_exec(database, sql, nil, nil, nil)
                sqlite3_close(database)
                check(openResult == SQLITE_OK && createResult == SQLITE_OK,
                      "a legacy launchpad database fixture can be written")
                try store.importLegacyLayout(from: legacy)
                check(store.items.map(\.id) == ["folder:工具"] && store.folders["工具"] == [app.id],
                      "legacy migration preserves matching apps and folder membership")
                store.resetLayout()
                try fm.moveItem(at: original, to: root.appendingPathComponent("Removed"))
                check(AppUninstaller.applicationURL(for: app) == nil,
                      "uninstall excludes paths that no longer exist")
                store.pruneUninstalled()
                check(store.items.isEmpty, "an app moved out of its installed path is pruned")
            }
        } catch {
            check(false, "create app scan fixtures: \(error)")
        }

        if failures != 0 {
            print("\(failures) paging input checks failed")
            exit(1)
        }
        print("All paging input checks passed")
    }
}

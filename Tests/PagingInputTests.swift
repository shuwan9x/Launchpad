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

        check(TrashService.validName("Developer.app") && TrashService.validName("临时 测试.app"),
              "helper accepts a single app name")
        check(["../Developer.app", "/Applications/A.app", "sub/App.app", ".hidden.app", "Launchpad.app",
               "bad\u{0}.app", "A.dmg"].allSatisfy { !TrashService.validName($0) },
              "helper rejects traversal, self, invalid names and non-apps")
        check(TrashService.requirement(TrashService.label) == nil, "unsigned test host cannot enable helper")
        check(PermissionStatus(preflight: 0) == .allowed && PermissionStatus(preflight: 1) == .denied, "permission badges differentiate allowed and denied")
        check([nil, 2, -1, 99].allSatisfy { PermissionStatus(preflight: $0) == .unknown }, "unknown permission states never show a green badge")
        check(LauncherPermission.denied(NSError(domain: NSPOSIXErrorDomain, code: 13)), "permission denied routes to settings")
        check(LauncherPermission.denied(NSError(domain: NSCocoaErrorDomain, code: 1,
            userInfo: [NSUnderlyingErrorKey: NSError(domain: NSOSStatusErrorDomain, code: -5000)])), "wrapped access failure routes to settings")
        check(!LauncherPermission.denied(CocoaError(.userCancelled)) && !LauncherPermission.denied(CocoaError(.fileNoSuchFile)), "no permission prompt for cancellation or missing items")
        check(FolderLayout.columns == 5 && FolderLayout.rows == 3 &&
              [0, 1, 15, 16, 30, 31].map(FolderLayout.pages) == [1, 1, 1, 2, 2, 3],
              "folders paginate in sets of fifteen")
        check((0..<3).flatMap { FolderLayout.range(page: $0, count: 31) } == Array(0..<31),
              "folder pages preserve member order with no duplicates")
        check(FolderLayout.slot(page: 0, row: 3, column: 4) == 14 &&
              FolderLayout.slot(page: 1, row: 0, column: 0) == 15,
              "folder drop targets stay on the current page")
        for size: CGFloat in [32, 64, 80, 108] {
            let preview = FolderPreviewGeometry(size: size)
            let first = preview.offset(0), last = preview.offset(8)
            check(abs(first.width + last.width + preview.cell - preview.side) < 0.001 &&
                  first.height == first.width && last.height == last.width &&
                  preview.offset(3).width == first.width && preview.offset(1).height == first.height,
                  "folder preview remains centered at size \(size)")
        }
        let metrics = GridMetrics.standard
        check(metrics.iconHeight(120, categories: true, paged: true) ==
              metrics.iconHeight(135, categories: false, paged: true),
              "category bar visibility does not resize icons")
        check(GridDrop.gap(current: 0, slot: 1, dx: -25, width: 100, columns: 5, last: 9) == 0 &&
              GridDrop.gap(current: 0, slot: 1, dx: 31, width: 100, columns: 5, last: 9) == 1 &&
              GridDrop.gap(current: 2, slot: 1, dx: 12, width: 100, columns: 5, last: 9) == 2,
              "dragging through the gap leaves neighbors stable until crossing")
        check(!GridDrop.overCenter(dx: 30, dy: 0, icon: 80, held: false) &&
              GridDrop.overCenter(dx: 30, dy: 0, icon: 80, held: true),
              "armed folder preview tolerates small motion")
        check(!LauncherGlassStyle(0).regular && LauncherGlassStyle(1).regular &&
              LauncherGlassStyle(0).alpha < LauncherGlassStyle(1).alpha,
              "folder glass follows window material and tint")
        let motions = (0..<28).map { EditMotion("app:\($0)") }
        check(Set(motions.map(\.direction)).count == 2 && Set(motions.map(\.delay)).count > 8
              && motions.allSatisfy { (0.11...0.14).contains($0.duration) },
              "editing icons vary direction and phase without changing speed on redraw")
        check(motions.allSatisfy { (3.8...4.0).contains(0.5 / $0.duration) &&
              $0.duration < EditMotion.horizontal && EditMotion.horizontal < EditMotion.vertical },
              "edit rotation follows the recording with slower independent translations")
        let folderMotion = EditMotion("folder:Tools")
        check([0.1, 0.7, 1.8].allSatisfy {
            folderMotion.transform(time: $0, size: 80, pivot: 16.5, moving: false).isIdentity
        }, "finishing edit mode removes every transform immediately")
        check(folderMotion.duration == motions[0].duration &&
              !folderMotion.transform(time: 0.3, size: 80, pivot: 16.5, moving: true).isIdentity,
              "folders and applications share the same motion period")
        let lifecycle = LaunchpadVisibility()
        let firstHide = lifecycle.hide()
        check(lifecycle.retainsCanvas, "quick reopen keeps the paging canvas warm")
        lifecycle.show()
        check(!lifecycle.suspend(firstHide) && lifecycle.retainsCanvas, "late idle timer cannot suspend a visible grid")
        let secondHide = lifecycle.hide()
        check(!lifecycle.suspend(firstHide) && lifecycle.suspend(secondHide)
            && !lifecycle.retainsCanvas, "only the current hide releases the grid")
        lifecycle.show()
        check(lifecycle.retainsCanvas && !lifecycle.isSuspended(secondHide), "wake cancels pending heap relief")

        let terms = FuzzySearch.terms(for: " WX  社交 ")
        check(FuzzySearch.relevance(terms: terms, name: "微信", category: "社交") != nil
            && FuzzySearch.relevance(terms: terms, name: "微信", category: "工具") == nil
            && FuzzySearch.relevance(terms: [], name: "微信") == nil,
            "prepared search terms respect initials, whitespace and all keywords")
        do {
            let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: root) }
            let fixture = root.appendingPathComponent("Sample.app")
            try Data([1]).write(to: fixture)
            let disk = IconDiskCache(root: root, limit: 128)
            let file = disk.file(path: fixture.path, pixels: 4)!
            let bitmap = IconProvider.bitmap(4)!
            for i in 0..<16 {
                let ptr = bitmap.bitmapData!.advanced(by: i * 4)
                ptr[0] = UInt8(i * 8)
                ptr[1] = 37
                ptr[2] = 60
                ptr[3] = 128
            }
            disk.save(bitmap, to: file)
            let mapped = IconDiskCache(root: root).mappedImage(file, pixels: 4)
            func rendered(_ image: NSImage) -> Data {
                let rep = IconProvider.bitmap(4)!
                NSGraphicsContext.saveGraphicsState()
                defer { NSGraphicsContext.restoreGraphicsState() }
                NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
                image.draw(in: NSRect(x: 0, y: 0, width: 4, height: 4), from: .zero, operation: .copy, fraction: 1)
                return Data(bytes: rep.bitmapData!, count: 64)
            }
            let original = NSImage(size: NSSize(width: 4, height: 4))
            original.addRepresentation(bitmap)
            check(mapped.map(rendered) == rendered(original), "mapped icons retain rendered orientation, colors and alpha")
            try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 10)], ofItemAtPath: fixture.path)
            check(file != disk.file(path: fixture.path, pixels: 4), "updated apps get a new cache key")
            for i in 5...8 { disk.save(bitmap, to: disk.file(path: fixture.path, pixels: i)) }
            let files = try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
                .filter { $0.pathExtension == "rgba" }
            check((1...2).contains(files.count), "cache evicts old bitmaps within budget")
            try Data([1]).write(to: files[0])
            check(disk.mappedImage(files[0], pixels: 4) == nil, "truncated bitmap falls back to decoding")
        } catch { check(false, "icon fixture: \(error)") }

        func arrow(_ code: UInt16, _ flags: NSEvent.ModifierFlags) -> NSEvent {
            NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags,
                timestamp: 0, windowNumber: 0, context: nil, characters: "x",
                charactersIgnoringModifiers: "x", isARepeat: false, keyCode: code)!
        }
        let leftKey = arrow(123, [.command, .numericPad, .function])
        let rightKey = arrow(124, [.command, .numericPad, .function])
        let previousKey = LauncherShortcut(event: leftKey, global: false)
        let nextKey = LauncherShortcut(event: rightKey, global: false)
        func direction(_ event: NSEvent, _ text: String?, marked: Bool = false) -> Int? {
            AppDelegate.pageDirection(event, previous: previousKey, next: nextKey,
                                      editorText: text, marked: marked)
        }
        check(previousKey?.title == "⌘←" && nextKey?.title == "⌘→"
            && direction(leftKey, "") == -1 && direction(rightKey, "") == 1,
            "recorded command arrows page with an empty focused field")
        check(direction(leftKey, "abc") == nil && direction(rightKey, "", marked: true) == nil,
            "editing and input method composition retain command arrows")
        check(direction(rightKey, nil) == 1 && direction(arrow(124, []), nil) == nil
            && direction(arrow(124, [.option]), "") == nil,
            "custom page bindings require the exact modifiers")
        check(AppDelegate.pageDirection(arrow(124, []), previous: nil, next: nil,
            editorText: "", marked: false) == 1, "default arrows work with empty search")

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

                check(AppRemoval(app, folder: "Tools").canDelete && AppRemoval(app, folder: "Tools").folder == "Tools",
                      "removal panel keeps the source folder for an eligible app")
                check(!AppRemoval(app).viaFinder, "ordinary mock apps do not request Finder control")
                let mockTrash = root.appendingPathComponent("MockTrash.app")
                let receipt = [original: mockTrash]
                let request = FinderTrash(original, applications: original.deletingLastPathComponent())
                check(FinderTrash(original) == nil, "Finder fallback excludes arbitrary paths")
                var scriptError: NSDictionary?
                check(NSAppleScript(source: FinderTrash.script)?.compileAndReturnError(&scriptError) == true, "Finder handler compiles")
                let echo = NSAppleScript(source: "on moveapp(targetFile)\nreturn POSIX path of (targetFile as alias)\nend moveapp")
                let path = echo?.executeAppleEvent(FinderTrash.event(original), error: &scriptError).stringValue
                check(path.map { URL(fileURLWithPath: $0).resolvingSymlinksInPath().path == original.resolvingSymlinksInPath().path } == true, "typed Apple event passes the exact mock URL")
                check(!AppUninstaller.didRecycle(original, moved: receipt, error: nil),
                      "data retained if the original app still exists")
                try fm.moveItem(at: original, to: mockTrash)
                check(request?.verified(mockTrash, trash: root) == true, "Finder receipt requires matching resource identity")
                check(request?.verified(mockTrash, trash: original) == false, "unrelated destination cannot trigger cleanup")
                check(!AppUninstaller.didRecycle(original, moved: receipt, error: CocoaError(.fileWriteNoPermission)),
                      "data retained on permission denial")
                check(!AppUninstaller.didRecycle(original, moved: [:], error: nil),
                      "data retained without an app-specific trash receipt")
                check(AppUninstaller.didRecycle(original, moved: receipt, error: nil),
                      "successful mock recycle allows cleanup")
                try fm.moveItem(at: mockTrash, to: original)
                let library = root.appendingPathComponent("MockLibrary")
                for path in ["Caches/test.menu", "Caches/test.menu.other", "WebKit/test.menu", "Group Containers/test.menu", "Logs"] {
                    try fm.createDirectory(at: library.appendingPathComponent(path), withIntermediateDirectories: true)
                }
                try fm.createSymbolicLink(at: library.appendingPathComponent("Logs/test.menu"), withDestinationURL: original)
                let matches = AppUninstaller.supportItems(for: app, library: library)
                check(Set(matches.map { $0.deletingLastPathComponent().lastPathComponent }) == ["Caches", "WebKit"] && matches.count == 2,
                      "cleanup only includes matching private data and skips shared containers, siblings and symlinks")
                check(!AppRemoval(app).confirming, "first removal action requires separate confirmation")
                var alias = app
                let aliasURL = root.appendingPathComponent("Alias.app")
                try fm.createSymbolicLink(at: aliasURL, withDestinationURL: original)
                alias.path = aliasURL.path
                check(AppUninstaller.applicationURL(for: alias) == nil,
                      "uninstall excludes symbolic links")

                check(!AppRemoval(alias).canDelete, "protected targets have no delete action")
                var wrongBundle = app
                wrongBundle.bundleID = "test.different"
                check(AppUninstaller.applicationURL(for: wrongBundle) == nil,
                      "uninstall excludes paths now occupied by a different app")

                let samples = (0..<5).map { i in
                    AppItem(id: "sample-\(i)", name: "Sample \(i)", bundleID: nil,
                            path: nil, isFolder: false, folderItems: nil, category: nil)
                }
                let staging = LaunchpadStore(layoutFile: root.appendingPathComponent("merge.json"),
                                             apps: samples, autoRefresh: false)
                staging.setFreeLayout(false)
                let ids = staging.items.map(\.id)
                check(ids.count == 5 && staging.merge(dragID: ids[0], onto: ids[3], destination: 2)
                      && staging.items[2].isFolder &&
                      staging.items.filter { !$0.isFolder }.map(\.id) == [ids[1], ids[2], ids[4]],
                      "merge lands on the preview grid cell without shuffling neighbors")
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

import AppKit
import QuartzCore
import SwiftUI

enum LauncherMotion {
    static func centeredScale(_ scale: CGFloat, size: CGSize, anchor: CGPoint) -> CATransform3D {
        var transform = CATransform3DMakeScale(scale, scale, 1)
        transform.m41 = (1 - scale) * (0.5 - anchor.x) * size.width
        transform.m42 = (1 - scale) * (0.5 - anchor.y) * size.height
        return transform
    }

    struct WindowAppearance: Equatable {
        let opacity: CGFloat
        let scale: CGFloat
        let blur: CGFloat

        static let opening = Self(opacity: 0, scale: 1.11, blur: 0)
        static let shown = Self(opacity: 1, scale: 1, blur: 0)
        static let closed = Self(opacity: 0, scale: 1.09, blur: 9)
    }

    static func windowDuration(from appearance: WindowAppearance, showing: Bool) -> TimeInterval {
        let distance = showing ? 1 - appearance.opacity : appearance.opacity
        return (showing ? 0.125 : 0.120) * sqrt(Double(max(0, distance)))
    }

    static func windowAppearance(from start: WindowAppearance, showing: Bool, fraction: Double) -> WindowAppearance {
        guard fraction > 0 else { return start }
        let target = showing ? WindowAppearance.shown : .closed
        guard fraction < 1 else { return target }

        let time = CGFloat(fraction)
        let easeOut = 1 - pow(1 - time, 3)
        let opacityTime: CGFloat
        let geometryTime: CGFloat
        if showing && start.opacity == 0 {
            // The first part of the motion closes most of the size difference.
            // Opacity continues to rise during the slower approach to rest.
            opacityTime = 1 - pow(1 - time, 2.2)
            geometryTime = 1 - pow(1 - time, 2.25)
        } else if showing {
            opacityTime = easeOut
            geometryTime = smoothStep(time)
        } else {
            opacityTime = 1 - pow(1 - time, 2.15)
            geometryTime = pow(unit((time - 0.12) / 0.88), 2.15)
        }
        return WindowAppearance(
            opacity: start.opacity + (target.opacity - start.opacity) * opacityTime,
            scale: start.scale + (target.scale - start.scale) * geometryTime,
            blur: start.blur + (target.blur - start.blur) * easeOut
        )
    }

    private static func unit(_ value: CGFloat) -> CGFloat {
        min(max(value, 0), 1)
    }

    private static func smoothStep(_ value: CGFloat) -> CGFloat {
        let time = unit(value)
        return time * time * (3 - 2 * time)
    }

    struct PinchSettlement {
        let opening: Bool
        let progress: CGFloat
        let velocity: CGFloat

        func duration(showing: Bool) -> TimeInterval {
            let distance = abs((opening == showing ? 1 : 0) - progress)
            return 0.15 + 0.13 * min(Double(distance), 1)
        }

        func appearance(showing: Bool, fraction: Double, duration: TimeInterval) -> WindowAppearance {
            let time = CGFloat(min(max(fraction, 0), 1))
            let target: CGFloat = opening == showing ? 1 : 0
            let ease = time * time * (3 - 2 * time)
            let momentum = min(max(velocity * CGFloat(duration), -1.25), 1.25)
            let coasting = momentum * time * (1 - time) * (1 - time)
            return LauncherMotion.trackpadAppearance(
                opening: opening, progress: progress + (target - progress) * ease + coasting
            )
        }
    }

    static func trackpadAppearance(opening: Bool, progress: CGFloat) -> WindowAppearance {
        let percent = min(max(progress, 0), 1)
        let excess = progress - percent
        let resistance: CGFloat = 0.18
        let position = percent + excess * resistance / (resistance + abs(excess))
        return WindowAppearance(
            opacity: opening ? percent : 1 - percent,
            scale: opening ? 1.032 - 0.032 * position : 1 - 0.06 * position,
            blur: opening ? 0 : 7 * percent
        )
    }

    static var reduced: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    static var panelIn: Animation? { reduced ? nil : .smooth(duration: 0.26) }
    static var panelOut: Animation? { reduced ? nil : .easeInOut(duration: 0.19) }
    static var selection: Animation? { reduced ? nil : .easeInOut(duration: 0.15) }
    static var reflow: Animation? { reduced ? nil : .smooth(duration: 0.22) }
    static var folderDrag: Animation? { reduced ? nil : .smooth(duration: 0.19) }

    static func drop(merging: Bool) -> Animation? {
        reduced ? nil : .smooth(duration: merging ? 0.20 : 0.26)
    }
}

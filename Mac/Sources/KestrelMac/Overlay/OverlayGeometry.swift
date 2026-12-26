import AppKit
import CoreGraphics
import Foundation

/// Display geometry snapshot in AppKit global coordinates (origin bottom-left of primary screen).
struct DisplayFrame: Equatable, Sendable {
    var id: String
    var frame: CGRect
    var visibleFrame: CGRect
    /// Top inset occupied by a camera notch, if any (`NSScreen.safeAreaInsets.top`).
    var safeAreaTop: CGFloat

    /// Highest safe Y coordinate below both the menu bar and any camera notch.
    var safeTopY: CGFloat {
        min(visibleFrame.maxY, frame.maxY - safeAreaTop)
    }

    /// Safe rect inside which the overlay should stay when placed or dragged.
    var safeUsableRect: CGRect {
        let top = safeTopY
        let bottom = visibleFrame.minY
        let height = max(0, top - bottom)
        return CGRect(x: visibleFrame.minX, y: bottom, width: visibleFrame.width, height: height)
    }

    @MainActor
    static func from(_ screen: NSScreen) -> DisplayFrame {
        let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber
        let displayID = number.map { CGDirectDisplayID($0.uint32Value) } ?? CGMainDisplayID()
        let key: String
        if let uuid = CGDisplayCreateUUIDFromDisplayID(displayID)?.takeRetainedValue() {
            key = CFUUIDCreateString(nil, uuid) as String
        } else {
            key = "display-\(displayID)"
        }
        return DisplayFrame(
            id: key,
            frame: screen.frame,
            visibleFrame: screen.visibleFrame,
            safeAreaTop: screen.safeAreaInsets.top
        )
    }
}

/// Pure placement and persistence helpers for the floating overlay capsule.
enum OverlayPlacement {
    static let storagePrefix = "overlay.position."

    /// Default resting origin: horizontally centered, just below the menu bar and notch.
    static func defaultOrigin(in display: DisplayFrame, size: CGSize, topMargin: CGFloat = 10) -> CGPoint {
        let topCenter = CGPoint(x: display.visibleFrame.midX, y: display.safeTopY - topMargin)
        return clamp(origin: origin(fromTopCenter: topCenter, size: size), size: size, in: display, margin: 8)
    }

    /// Top-center anchor point of a window frame, so growing downward keeps the top pinned.
    static func topCenter(of origin: CGPoint, size: CGSize) -> CGPoint {
        CGPoint(x: origin.x + size.width / 2, y: origin.y + size.height)
    }

    /// Window origin (bottom-left) for a given top-center anchor and window size.
    static func origin(fromTopCenter anchor: CGPoint, size: CGSize) -> CGPoint {
        CGPoint(x: round(anchor.x - size.width / 2), y: round(anchor.y - size.height))
    }

    /// Keeps the entire overlay inside the display's safe usable rect with a small edge margin.
    static func clamp(origin: CGPoint, size: CGSize, in display: DisplayFrame, margin: CGFloat = 8) -> CGPoint {
        let usable = display.safeUsableRect
        let minX = usable.minX + margin
        let maxX = max(minX, usable.maxX - size.width - margin)
        let minY = usable.minY + margin
        let maxY = max(minY, usable.maxY - size.height - margin)
        return CGPoint(
            x: round(min(max(origin.x, minX), maxX)),
            y: round(min(max(origin.y, minY), maxY))
        )
    }

    /// Saves the dragged top-center offset relative to the display's safe top-left.
    static func save(origin: CGPoint, size: CGSize, in display: DisplayFrame, defaults: UserDefaults = .standard) {
        let anchor = topCenter(of: origin, size: size)
        let dx = anchor.x - display.frame.minX
        let dyFromTop = display.safeTopY - anchor.y
        defaults.set(["dx": Double(dx), "dy": Double(dyFromTop)], forKey: storagePrefix + display.id)
    }

    /// Restores the saved origin on `display`, or returns the default top-center origin.
    static func restoredOrigin(for size: CGSize, in display: DisplayFrame, defaults: UserDefaults = .standard) -> CGPoint {
        guard let stored = defaults.dictionary(forKey: storagePrefix + display.id),
              let dx = stored["dx"] as? Double,
              let dy = stored["dy"] as? Double else {
            return defaultOrigin(in: display, size: size)
        }
        let anchor = CGPoint(x: display.frame.minX + CGFloat(dx), y: display.safeTopY - CGFloat(dy))
        return clamp(origin: origin(fromTopCenter: anchor, size: size), size: size, in: display)
    }
}

/// Converts between global CGEvent top-left points and AppKit global bottom-left points across displays.
enum DisplayCoordinates {
    /// Converts a point in CGEvent global top-left space into AppKit global bottom-left space.
    /// In macOS, the primary display's AppKit frame has origin (0, 0) and maxY == primaryHeight,
    /// so `appKitY = primaryHeight - cgY` holds on all displays (left, right, above, or below).
    static func appKitPoint(fromCGTopLeft point: CGPoint, primaryHeight: CGFloat) -> CGPoint {
        CGPoint(x: point.x, y: primaryHeight - point.y)
    }

    /// Converts an AppKit global bottom-left point back to CGEvent global top-left space.
    static func cgTopLeftPoint(fromAppKit point: CGPoint, primaryHeight: CGFloat) -> CGPoint {
        CGPoint(x: point.x, y: primaryHeight - point.y)
    }

    /// Returns the display whose AppKit frame contains `cgPoint`, or nil if outside all displays.
    static func display(containingCGPoint cgPoint: CGPoint, displays: [DisplayFrame], primaryHeight: CGFloat) -> DisplayFrame? {
        let ak = appKitPoint(fromCGTopLeft: cgPoint, primaryHeight: primaryHeight)
        return displays.first { $0.frame.contains(ak) }
    }

    @MainActor
    static var primaryScreenHeight: CGFloat {
        NSScreen.screens.first?.frame.height ?? CGFloat(CGDisplayPixelsHigh(CGMainDisplayID()))
    }
}

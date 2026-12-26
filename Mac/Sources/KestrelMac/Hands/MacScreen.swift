import AppKit
import CoreGraphics
import Foundation
@preconcurrency import ScreenCaptureKit
import Vision

/// Display geometry (including Retina scale and negative origins) and ScreenCaptureKit capture.
enum MacScreen {
    struct DisplayInfo: Equatable, Sendable {
        var id: CGDirectDisplayID
        /// Global top-left CGEvent/AX points. May have negative origin on secondary displays.
        var bounds: CGRect
        var scale: CGFloat
    }

    /// Converts a box in global CG top-left points into display-relative fractions [0, 1].
    /// Returns nil when completely outside the display or zero-sized.
    static func toFraction(_ globalRect: CGRect, on display: CGRect) -> CGRect? {
        guard display.width > 0, display.height > 0, globalRect.width > 1, globalRect.height > 1 else { return nil }
        let clipped = globalRect.intersection(display)
        guard !clipped.isNull, clipped.width > 1, clipped.height > 1 else { return nil }
        return CGRect(
            x: (clipped.minX - display.minX) / display.width,
            y: (clipped.minY - display.minY) / display.height,
            width: clipped.width / display.width,
            height: clipped.height / display.height
        )
    }

    /// Converts a display-relative fraction [0, 1] into global CG top-left points.
    static func toGlobal(_ fraction: CGPoint, on display: CGRect) -> CGPoint {
        CGPoint(
            x: display.minX + fraction.x * display.width,
            y: display.minY + fraction.y * display.height
        )
    }

    /// Picks the display holding the largest part of `windowRect`, or containing `fallbackPoint`, or the first display.
    static func chooseDisplay(for windowRect: CGRect?, fallbackPoint: CGPoint?, displays: [DisplayInfo]) -> DisplayInfo? {
        guard !displays.isEmpty else { return nil }
        if let rect = windowRect, rect.width > 0, rect.height > 0 {
            var best: (DisplayInfo, CGFloat)?
            for d in displays {
                let inter = d.bounds.intersection(rect)
                let area = inter.isNull ? 0 : inter.width * inter.height
                if area > (best?.1 ?? 0) { best = (d, area) }
            }
            if let best { return best.0 }
            let center = CGPoint(x: rect.midX, y: rect.midY)
            if let match = displays.first(where: { $0.bounds.contains(center) }) { return match }
        }
        if let pt = fallbackPoint, let match = displays.first(where: { $0.bounds.contains(pt) }) {
            return match
        }
        return displays.first(where: { $0.id == CGMainDisplayID() }) ?? displays[0]
    }

    /// Lists all active displays in CG global top-left coordinates with their Retina backing scale.
    static func activeDisplays() -> [DisplayInfo] {
        var count: UInt32 = 0
        guard CGGetActiveDisplayList(0, nil, &count) == .success, count > 0 else {
            let main = CGMainDisplayID()
            return [DisplayInfo(id: main, bounds: CGDisplayBounds(main), scale: scaleFactor(for: main))]
        }
        var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
        guard CGGetActiveDisplayList(count, &ids, &count) == .success else { return [] }
        return ids.prefix(Int(count)).map { id in
            DisplayInfo(id: id, bounds: CGDisplayBounds(id), scale: scaleFactor(for: id))
        }
    }

    private static func scaleFactor(for id: CGDirectDisplayID) -> CGFloat {
        guard let mode = CGDisplayCopyDisplayMode(id) else { return 1 }
        let points = CGDisplayBounds(id).width
        guard points > 0 else { return 1 }
        return max(1, CGFloat(mode.pixelWidth) / points)
    }

    /// Finds the frontmost onscreen normal window bounds for `pid` without blocking on AX IPC.
    static func frontWindowBounds(for pid: pid_t) -> CGRect? {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else {
            return nil
        }
        for info in list {
            guard (info[kCGWindowOwnerPID as String] as? pid_t) == pid else { continue }
            let layer = (info[kCGWindowLayer as String] as? Int) ?? 0
            guard layer == 0 else { continue }
            guard let dict = info[kCGWindowBounds as String] as? NSDictionary,
                  let rect = CGRect(dictionaryRepresentation: dict),
                  rect.width > 10, rect.height > 10 else { continue }
            return rect
        }
        return nil
    }

    /// Captures the requested display via ScreenCaptureKit, excluding all windows of this process (Kestrel).
    /// Caps capture scale to 1.5x–2x (max ~2560px) to keep Vision OCR sharp and fast.
    static func capture(display: DisplayInfo, excludePID: pid_t = ProcessInfo.processInfo.processIdentifier) async throws -> CGImage {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        guard let scDisplay = content.displays.first(where: { $0.displayID == display.id }) ?? content.displays.first else {
            throw GlideError("No display available to capture.")
        }
        let ownWindows = content.windows.filter { $0.owningApplication?.processID == excludePID }
        let filter = SCContentFilter(display: scDisplay, excludingWindows: ownWindows)
        let config = SCStreamConfiguration()
        // Capture at native Retina pixels capped at 2560 wide so OCR reads small menu/tab text accurately.
        let nativeW = display.bounds.width * display.scale
        let nativeH = display.bounds.height * display.scale
        let cap = min(1.0, 2560.0 / max(1, max(nativeW, nativeH)))
        config.width = max(2, Int((nativeW * cap).rounded()))
        config.height = max(2, Int((nativeH * cap).rounded()))
        config.showsCursor = false
        config.scalesToFit = true
        return try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
    }

    /// Mac accurate OCR workaround: Shared/ScreenText.read(fast: false) forces ANE + automatic
    /// language detection, which stalls for 25–50s on macOS 26. Using Vision's default compute
    /// device with `automaticallyDetectsLanguage = false` finishes in ~100–250ms.
    static func readTextAccurate(_ image: CGImage, nonASCII: Bool = false) -> [ScreenItem] {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = false
        request.automaticallyDetectsLanguage = false
        if nonASCII {
            request.recognitionLanguages = ["zh-Hans", "zh-Hant", "ja-JP", "ko-KR", "en-US"]
        }
        guard (try? VNImageRequestHandler(cgImage: image).perform([request])) != nil else { return [] }
        return (request.results ?? []).compactMap { found in
            guard let best = found.topCandidates(1).first, best.confidence > 0.25 else { return nil }
            let b = found.boundingBox
            return ScreenItem(words: best.string, box: CGRect(x: b.minX, y: 1 - b.maxY, width: b.width, height: b.height))
        }
    }
}

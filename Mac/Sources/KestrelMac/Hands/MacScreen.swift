import os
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
    /// Which display a picture is of. Nothing when there is only one.
    @MainActor static func place(of id: CGDirectDisplayID) -> String? {
        place(of: id, among: NSScreen.screens.compactMap { screen in
            (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber).map { ($0.uint32Value, screen.localizedName) }
        }, main: CGMainDisplayID())
    }
    nonisolated static func place(of id: CGDirectDisplayID, among all: [(id: CGDirectDisplayID, name: String)], main: CGDirectDisplayID) -> String? {
        guard all.count > 1, let here = all.first(where: { $0.id == id }) else { return nil }
        let others = all.filter { $0.id != id }.map { $0.name + ($0.id == main ? " (main)" : "") }
        return here.name + (id == main ? " (main)" : "") + ", not in the picture: " + others.joined(separator: ", ")
    }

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

    struct WindowInfo: Equatable, Sendable {
        var id: CGWindowID
        var bounds: CGRect
    }

    /// Finds the frontmost onscreen normal window for this PID without AX IPC.
    static func frontWindow(for pid: pid_t) -> WindowInfo? {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else {
            return nil
        }
        for info in list {
            guard (info[kCGWindowOwnerPID as String] as? pid_t) == pid else { continue }
            let layer = (info[kCGWindowLayer as String] as? Int) ?? 0
            guard layer == 0 else { continue }
            guard let id = info[kCGWindowNumber as String] as? CGWindowID,
                  let dict = info[kCGWindowBounds as String] as? NSDictionary,
                  let rect = CGRect(dictionaryRepresentation: dict),
                  rect.width > 10, rect.height > 10 else { continue }
            return WindowInfo(id: id, bounds: rect)
        }
        return nil
    }

    static func frontWindowBounds(for pid: pid_t) -> CGRect? { frontWindow(for: pid)?.bounds }

    /// Captures the requested display via ScreenCaptureKit, excluding all windows of this process (Kestrel).
    /// Caps capture scale to 1.5x–2x (max ~2560px) to keep Vision OCR sharp and fast.
    static func capture(display: DisplayInfo, excludePID: pid_t = ProcessInfo.processInfo.processIdentifier) async throws -> CGImage {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        guard let scDisplay = content.displays.first(where: { $0.displayID == display.id }) else {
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

    /// The shared reader asks for the Neural Engine and language detection, which is much
    /// slower on a Mac. Go through `PreciseText`, as the first read may take half a minute.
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

/// Apple's quick text reading, which normally takes a tenth of a second. While macOS prepares the
/// precise one for a new copy of the app, it hangs behind that, for 23 seconds here. The picture
/// and the controls are enough to start with, so nobody waits longer than `limit`.
final class QuickText: @unchecked Sendable {
    static let shared = QuickText { ScreenText.read($0, fast: true) }

    private let lock = NSLock()
    private let reader: @Sendable (CGImage) -> [ScreenItem]
    private let limit: Double
    private var late = 0

    init(limit: Double = 0.8, reader: @escaping @Sendable (CGImage) -> [ScreenItem]) { self.limit = limit; self.reader = reader }

    /// Empty when there are no words, or no time to wait for them.
    func read(_ image: CGImage) async -> [ScreenItem] {
        // One that hangs is enough. More would only queue up behind it.
        guard lock.withLock({ late == 0 }) else { return [] }
        return await withCheckedContinuation { go in
            let answered = OSAllocatedUnfairLock(initialState: false)
            let queue = DispatchQueue.global(qos: .userInitiated)
            queue.async { [self] in
                let found = reader(image)
                let first = answered.withLock { done in
                    if done { lock.withLock { late -= 1 } }
                    defer { done = true }
                    return !done
                }
                if first { go.resume(returning: found) }
            }
            queue.asyncAfter(deadline: .now() + limit) { [self] in
                let first = answered.withLock { done in
                    if !done { lock.withLock { late += 1 } }
                    defer { done = true }
                    return !done
                }
                if first { go.resume(returning: []) }
            }
        }
    }
}

/// Apple's precise text reading. macOS prepares it once for every new copy of the app,
/// which took 26 to 34 seconds here, and about 0.1 seconds from then on. So that happens
/// in the background, and until it's done nobody waits: `read` returns nil.
final class PreciseText: @unchecked Sendable {
    typealias Reader = @Sendable (CGImage, Bool) -> [ScreenItem]
    static let shared = PreciseText { MacScreen.readTextAccurate($0, nonASCII: $1) }

    private let lock = NSLock()
    private let reader: Reader
    private var started = false
    private var ready = Set<Bool>()

    private let latin: QuickText
    private let multilingual: QuickText

    init(limit: Double = 0.6, reader: @escaping Reader) {
        self.reader = reader
        latin = QuickText(limit: limit) { reader($0, false) }
        multilingual = QuickText(limit: limit) { reader($0, true) }
    }

    func isReady(nonASCII: Bool) -> Bool { lock.withLock { ready.contains(nonASCII) } }

    /// macOS keeps what it made for this copy of the app, so only the first launch of one does the long part.
    /// After that a call warms it, and an app nobody calls doesn't hold it.
    func prepare(defaults: UserDefaults = .standard, copy: String = PreciseText.copy) {
        guard defaults.string(forKey: Self.preparedKey) != copy else { return }
        warm { defaults.set(copy, forKey: Self.preparedKey) }
    }
    static let preparedKey = "textReaderPrepared"
    /// Changes with every build of the app and every macOS.
    static var copy: String {
        let file = Bundle.main.executableURL.flatMap { try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate }
        return "\(file?.timeIntervalSince1970 ?? 0) \(ProcessInfo.processInfo.operatingSystemVersionString)"
    }

    func warm(_ done: (@Sendable () -> Void)? = nil) {
        guard lock.withLock({ let first = !started; started = true; return first }) else { return }
        Task.detached(priority: .utility) { [self] in
            guard let page = Self.page() else { return }
            for nonASCII in [false, true] {
                _ = reader(page, nonASCII)
                lock.withLock { _ = ready.insert(nonASCII) }
            }
            done?()
        }
    }

    func read(_ image: CGImage, nonASCII: Bool) async -> [ScreenItem]? {
        guard isReady(nonASCII: nonASCII) else { warm(); return nil }
        // Warmup can finish with a Vision error. Bound subsequent reads too,
        // and never queue another one behind a stalled request for this script.
        return await (nonASCII ? multilingual : latin).read(image)
    }

    /// It has to hold a word, or only half of the reader is prepared.
    private static func page() -> CGImage? {
        guard let context = CGContext(data: nil, width: 480, height: 120, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 480, height: 120))
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: "Kestrel 你好", attributes: [.font: NSFont.systemFont(ofSize: 48)]))
        context.textPosition = CGPoint(x: 30, y: 45)
        CTLineDraw(line, context)
        return context.makeImage()
    }
}

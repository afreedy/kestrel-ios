import AppKit
import CoreGraphics
import Foundation

/// Public entry point for KestrelHandsCheck so it compiles cleanly in both debug and release
/// builds while Contracts.swift and MacStep.swift remain internal to KestrelMac.
@MainActor public final class MacHandsRunner {
    public struct StepResult: Sendable {
        public let status: String
        public let fine: Bool
        public let note: String
        public let ms: Double
        public let app: String?
        public let window: String?
        public let focus: String?
        public let items: [String]
    }

    private let body = MacBody()
    public var onPoint: ((CGPoint, String) -> Void)?

    public init() {
        body.onPoint = { [weak self] pt, kind in
            self?.onPoint?(pt, "\(kind)")
        }
    }

    /// Returns seconds since last real hardware HID input event (not synthetic).
    public static func secondsSinceUserInput() -> Double {
        let types: [CGEventType] = [.mouseMoved, .leftMouseDown, .rightMouseDown, .keyDown, .scrollWheel, .flagsChanged]
        return types.map { CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: $0) }.min() ?? 0
    }

    public func runLine(_ line: String, dumpItems: Bool = false) async -> StepResult {
        let start = ProcessInfo.processInfo.systemUptime
        let step: MacStep
        do {
            step = try MacStep.read(line)
        } catch let err as MacStep.Refused {
            let ms = (ProcessInfo.processInfo.systemUptime - start) * 1000
            return StepResult(status: "refused", fine: false, note: err.why, ms: ms, app: nil, window: nil, focus: nil, items: [])
        } catch {
            let ms = (ProcessInfo.processInfo.systemUptime - start) * 1000
            return StepResult(status: "refused", fine: false, note: error.localizedDescription, ms: ms, app: nil, window: nil, focus: nil, items: [])
        }

        if case .look = step.act, step.check == nil {
            do {
                let looked = try await body.look()
                let ms = (ProcessInfo.processInfo.systemUptime - start) * 1000
                let summary: [String] = dumpItems ? looked.items.map { item -> String in
                    let tag = item.on.map { $0 ? "toggle:on" : "toggle:off" } ?? (item.control ? "ctrl" : "ocr")
                    let x = Int((item.box.midX * 1000).rounded())
                    let y = Int((item.box.midY * 1000).rounded())
                    return "[\(tag) @\(x),\(y)] \(item.words)"
                } : []
                let t = body.lastLookTiming
                return StepResult(
                    status: "did",
                    fine: true,
                    note: "\(looked.app) | win=\(looked.window ?? "nil") | focus=\(looked.focus ?? "nil") | display=\(Int(looked.display.minX)),\(Int(looked.display.minY)) \(Int(looked.display.width))x\(Int(looked.display.height)) | img=\(looked.image.width)x\(looked.image.height) | items=\(looked.items.count) (cap=\(Int(t.captureMs))ms ax=\(Int(t.axMs))ms ocr=\(Int(t.ocrMs))ms)",
                    ms: ms,
                    app: looked.app,
                    window: looked.window,
                    focus: looked.focus,
                    items: summary
                )
            } catch {
                let ms = (ProcessInfo.processInfo.systemUptime - start) * 1000
                return StepResult(status: "held", fine: false, note: error.localizedDescription, ms: ms, app: nil, window: nil, focus: nil, items: [])
            }
        }

        let outcome = await body.run(step)
        let ms = (ProcessInfo.processInfo.systemUptime - start) * 1000
        let status: String
        switch outcome {
        case .did: status = "did"
        case .sent: status = "sent"
        case .already: status = "already"
        case .held: status = "held"
        case .unsure: status = "unsure"
        }
        return StepResult(status: status, fine: outcome.fine, note: outcome.note, ms: ms, app: nil, window: nil, focus: nil, items: [])
    }

    /// Live self-check: starts a drag and cancels the task mid-flight, verifying it stops promptly and returns false.
    public func checkCancelDrag() async -> (cancelled: Bool, ms: Double, note: String) {
        let start = ProcessInfo.processInfo.systemUptime
        let display = MacScreen.activeDisplays().first?.bounds ?? CGRect(x: 0, y: 0, width: 1280, height: 800)
        let from = CGPoint(x: display.midX - 60, y: display.midY)
        let to = CGPoint(x: display.midX + 180, y: display.midY)
        let task = Task { @MainActor in
            await MacEvents.drag(from: from, to: to)
        }
        try? await Task.sleep(nanoseconds: 140_000_000)
        task.cancel()
        let finished = await task.value
        let ms = (ProcessInfo.processInfo.systemUptime - start) * 1000
        return (!finished, ms, finished ? "Drag completed instead of cancelling." : "Drag cancelled mid-flight and released button.")
    }

    /// Live self-check: shows a floating panel owned by this process (even with sharingType = .readOnly),
    /// captures via MacBody.look(), and verifies neither its bright magenta pixels nor its text appear.
    public func checkOverlayExcluded() async -> (excluded: Bool, ms: Double, note: String) {
        let screen = NSScreen.main ?? NSScreen.screens[0]
        let panelSize = CGSize(width: 360, height: 120)
        let origin = CGPoint(x: screen.frame.midX - panelSize.width / 2, y: screen.frame.midY - panelSize.height / 2)
        let panel = NSPanel(
            contentRect: NSRect(origin: origin, size: panelSize),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isFloatingPanel = true
        panel.level = .statusBar
        panel.backgroundColor = NSColor(calibratedRed: 1, green: 0, blue: 1, alpha: 1)
        panel.isOpaque = true
        // Use .readOnly so the test specifically proves ScreenCaptureKit excludingWindows leaves it out.
        panel.sharingType = .readOnly
        let label = NSTextField(labelWithString: "KESTREL_OVERLAY_777")
        label.font = NSFont.boldSystemFont(ofSize: 28)
        label.textColor = .black
        label.alignment = .center
        label.frame = NSRect(origin: CGPoint(x: 0, y: 40), size: CGSize(width: panelSize.width, height: 40))
        panel.contentView?.addSubview(label)
        panel.orderFrontRegardless()
        panel.displayIfNeeded()
        defer { panel.orderOut(nil); panel.close() }

        try? await Task.sleep(nanoseconds: 180_000_000)
        let t0 = ProcessInfo.processInfo.systemUptime
        do {
            let looked = try await body.look()
            let ms = (ProcessInfo.processInfo.systemUptime - t0) * 1000
            let hasText = looked.items.contains { $0.words.localizedCaseInsensitiveContains("KESTREL_OVERLAY_777") }
            // Sample center pixel of the captured image (where the panel was centered on the display).
            let cx = looked.image.width / 2
            let cy = looked.image.height / 2
            var rgb: [UInt8] = [0, 0, 0, 0]
            if let ctx = CGContext(
                data: &rgb, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ), let crop = looked.image.cropping(to: CGRect(x: cx, y: cy, width: 1, height: 1)) {
                ctx.draw(crop, in: CGRect(x: 0, y: 0, width: 1, height: 1))
            }
            let isMagenta = rgb[0] > 230 && rgb[1] < 35 && rgb[2] > 230
            let ok = !hasText && !isMagenta
            return (ok, ms, "excluded=\(ok) hasText=\(hasText) centerRGB=(\(rgb[0]),\(rgb[1]),\(rgb[2])) items=\(looked.items.count)")
        } catch {
            let ms = (ProcessInfo.processInfo.systemUptime - t0) * 1000
            return (false, ms, "look() failed: \(error.localizedDescription)")
        }
    }
}

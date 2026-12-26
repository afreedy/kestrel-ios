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
        case .already: status = "already"
        case .held: status = "held"
        case .unsure: status = "unsure"
        }
        return StepResult(status: status, fine: outcome.fine, note: outcome.note, ms: ms, app: nil, window: nil, focus: nil, items: [])
    }
}

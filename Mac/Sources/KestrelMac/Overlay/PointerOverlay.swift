import AppKit
import SwiftUI

/// Separate click-through overlay panel that renders Kestrel's own pointer across all displays.
@MainActor
final class PointerOverlayController {
    private let panel: NSPanel
    private let pointerView: PointerCanvasView
    private let defaults: UserDefaults
    private let showInCapturesOverride: Bool
    private var targetCGPoint: CGPoint?
    private var currentCGPoint: CGPoint?
    private var currentPointing: MacPointing = .move
    private var timer: DispatchSourceTimer?
    private var pressPulse: CGFloat = 0
    private var pressAnimating = false
    private let panelSize = CGSize(width: 92, height: 92)
    /// Tip of the pointer arrow inside the panel, measured from top-left of the panel.
    private let hotspot = CGPoint(x: 30, y: 30)
    private var defaultsObserver: NSObjectProtocol?

    init(defaults: UserDefaults = .standard, showInCapturesOverride: Bool = false) {
        self.defaults = defaults
        self.showInCapturesOverride = showInCapturesOverride
        let p = NSPanel(
            contentRect: NSRect(origin: .zero, size: panelSize),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        p.isFloatingPanel = true
        p.becomesKeyOnlyIfNeeded = true
        p.hidesOnDeactivate = false
        p.ignoresMouseEvents = true
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = false
        p.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.statusWindow)) + 2)
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        p.sharingType = (showInCapturesOverride || defaults.bool(forKey: "showInCaptures")) ? .readOnly : .none

        let view = PointerCanvasView(frame: NSRect(origin: .zero, size: panelSize), hotspot: hotspot)
        p.contentView = view
        self.panel = p
        self.pointerView = view

        defaultsObserver = NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.syncSharingType()
            }
        }
    }

    deinit {
        if let defaultsObserver { NotificationCenter.default.removeObserver(defaultsObserver) }
        timer?.cancel()
    }

    func syncSharingType() {
        panel.sharingType = (showInCapturesOverride || defaults.bool(forKey: "showInCaptures")) ? .readOnly : .none
    }

    func update(pointer: CGPoint?, pointing: MacPointing) {
        guard let target = pointer else {
            hide()
            return
        }
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let didTriggerPress = pointing == .press && (currentPointing != .press || targetCGPoint != target)
        currentPointing = pointing
        targetCGPoint = target
        pointerView.pointing = pointing

        if currentCGPoint == nil || reduceMotion {
            currentCGPoint = target
            positionPanel(atCGPoint: target)
        }

        if didTriggerPress {
            pressPulse = reduceMotion ? 0.55 : 0.01
            pressAnimating = !reduceMotion
            pointerView.pressProgress = pressPulse
            pointerView.needsDisplay = true
        } else if pointing != .press {
            pressPulse = 0
            pressAnimating = false
            pointerView.pressProgress = 0
            pointerView.needsDisplay = true
        }

        if !panel.isVisible {
            panel.orderFrontRegardless()
        }

        if !reduceMotion {
            startTimerIfNeeded()
        }
    }

    func hide() {
        stopTimer()
        targetCGPoint = nil
        currentCGPoint = nil
        pressPulse = 0
        pressAnimating = false
        pointerView.pressProgress = 0
        if panel.isVisible {
            panel.orderOut(nil)
        }
    }

    private func positionPanel(atCGPoint cgPoint: CGPoint) {
        let primaryHeight = DisplayCoordinates.primaryScreenHeight
        let appKitTip = DisplayCoordinates.appKitPoint(fromCGTopLeft: cgPoint, primaryHeight: primaryHeight)
        // hotspot is measured from top-left of the panel, so bottom-left origin is:
        let origin = CGPoint(
            x: round(appKitTip.x - hotspot.x),
            y: round(appKitTip.y - (panelSize.height - hotspot.y))
        )
        panel.setFrameOrigin(origin)
    }

    private func startTimerIfNeeded() {
        guard timer == nil else { return }
        let t = DispatchSource.makeTimerSource(queue: .main)
        t.schedule(deadline: .now(), repeating: .milliseconds(16), leeway: .milliseconds(2))
        t.setEventHandler { [weak self] in
            MainActor.assumeIsolated {
                self?.tick()
            }
        }
        t.resume()
        timer = t
    }

    private func stopTimer() {
        timer?.cancel()
        timer = nil
    }

    private func tick() {
        var needsMore = false

        if let target = targetCGPoint, var current = currentCGPoint {
            let dx = target.x - current.x
            let dy = target.y - current.y
            let dist = hypot(dx, dy)
            if dist > 0.5 {
                let factor: CGFloat = 0.28
                current.x += dx * factor
                current.y += dy * factor
                currentCGPoint = current
                positionPanel(atCGPoint: current)
                needsMore = true
            } else if dist > 0 {
                currentCGPoint = target
                positionPanel(atCGPoint: target)
            }
        }

        if pressAnimating {
            pressPulse += 0.055
            if pressPulse >= 1.0 {
                pressPulse = currentPointing == .press ? 1.0 : 0.0
                pressAnimating = false
            } else {
                needsMore = true
            }
            pointerView.pressProgress = pressPulse
            pointerView.needsDisplay = true
        }

        if !needsMore {
            stopTimer()
        }
    }
}

/// Draws Kestrel's branded pointer arrow, subtle logo echo dots, and soft press ring.
private final class PointerCanvasView: NSView {
    let hotspot: CGPoint
    var pointing: MacPointing = .move
    var pressProgress: CGFloat = 0

    init(frame: NSRect, hotspot: CGPoint) {
        self.hotspot = hotspot
        super.init(frame: frame)
        wantsLayer = true
        layer?.backgroundColor = NSColor.clear.cgColor
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        ctx.clear(bounds)

        let actionBlue = NSColor(srgbRed: 0.043, green: 0.345, blue: 0.812, alpha: 1)
        let paper = NSColor(srgbRed: 0.969, green: 0.957, blue: 0.918, alpha: 1)
        let ink = NSColor(srgbRed: 0.078, green: 0.149, blue: 0.212, alpha: 1)

        // Soft expanding ring centered on the pointer tip during .press (or subtle static halo for .drag/.type).
        if pointing == .press && pressProgress > 0 {
            let t = min(1, max(0, pressProgress))
            let radius = 7 + t * 17
            let alpha = (1 - t * 0.72) * 0.65
            let ringRect = CGRect(x: hotspot.x - radius, y: hotspot.y - radius, width: radius * 2, height: radius * 2)
            ctx.saveGState()
            ctx.setFillColor(actionBlue.withAlphaComponent(alpha * 0.28).cgColor)
            ctx.fillEllipse(in: ringRect)
            ctx.setStrokeColor(paper.withAlphaComponent(alpha).cgColor)
            ctx.setLineWidth(2.4)
            ctx.strokeEllipse(in: ringRect)
            ctx.setStrokeColor(actionBlue.withAlphaComponent(alpha * 0.95).cgColor)
            ctx.setLineWidth(1.4)
            ctx.strokeEllipse(in: ringRect.insetBy(dx: 1.2, dy: 1.2))
            ctx.restoreGState()
        } else if pointing == .drag || pointing == .type {
            let radius: CGFloat = pointing == .drag ? 11 : 9
            let ringRect = CGRect(x: hotspot.x - radius, y: hotspot.y - radius, width: radius * 2, height: radius * 2)
            ctx.saveGState()
            ctx.setStrokeColor(actionBlue.withAlphaComponent(0.55).cgColor)
            ctx.setLineWidth(1.8)
            ctx.strokeEllipse(in: ringRect)
            ctx.restoreGState()
        }

        // Crisp branded pointer dart with tip at `hotspot`.
        let tip = hotspot
        let path = CGMutablePath()
        path.move(to: tip)
        path.addLine(to: CGPoint(x: tip.x + 2, y: tip.y + 20))
        path.addLine(to: CGPoint(x: tip.x + 7.5, y: tip.y + 14.5))
        path.addLine(to: CGPoint(x: tip.x + 16.5, y: tip.y + 13.5))
        path.closeSubpath()

        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: 2), blur: 5, color: ink.withAlphaComponent(0.45).cgColor)
        ctx.addPath(path)
        ctx.setFillColor(actionBlue.cgColor)
        ctx.fillPath()
        ctx.restoreGState()

        ctx.saveGState()
        ctx.addPath(path)
        ctx.setStrokeColor(paper.cgColor)
        ctx.setLineWidth(1.8)
        ctx.setLineJoin(.round)
        ctx.strokePath()
        ctx.restoreGState()

        // Small echo dots trailing below-right of the dart (brand echo from the Kestrel logo).
        let dots: [(CGPoint, CGFloat, CGFloat)] = [
            (CGPoint(x: tip.x + 17.5, y: tip.y + 20.5), 2.2, 0.88),
            (CGPoint(x: tip.x + 22.5, y: tip.y + 24.5), 1.6, 0.56),
        ]
        for (center, r, a) in dots {
            let rect = CGRect(x: center.x - r, y: center.y - r, width: r * 2, height: r * 2)
            ctx.setFillColor(paper.withAlphaComponent(a).cgColor)
            ctx.fillEllipse(in: rect.insetBy(dx: -0.7, dy: -0.7))
            ctx.setFillColor(actionBlue.withAlphaComponent(a).cgColor)
            ctx.fillEllipse(in: rect)
        }
    }
}

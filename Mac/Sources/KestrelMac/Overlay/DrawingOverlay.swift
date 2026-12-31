import AppKit
import QuartzCore

/// A local overlay in CG top-left points. Its windows never receive input.
@MainActor final class DrawingOverlay {
    enum Ink {
        case area(MacDrawing.Shape, CGRect)
        case path(MacDrawing.Shape, [CGPoint])
        case label(String, CGPoint)
        case sketch(CGPath)
    }

    private final class Panel: NSPanel {
        override var canBecomeKey: Bool { false }
        override var canBecomeMain: Bool { false }
    }

    private struct Surface {
        let panel: Panel
        let layer: CALayer
        let display: MacScreen.DisplayInfo
    }

    private struct Mark {
        let display: CGDirectDisplayID
        let layer: CALayer
    }

    private var surfaces: [CGDirectDisplayID: Surface] = [:]
    private var marks: [Mark] = []
    private var expiry: Task<Void, Never>?
    private var inputMonitor: Any?
    private var appObserver: NSObjectProtocol?
    private var displayObserver: NSObjectProtocol?

    func show(_ ink: Ink, on display: MacScreen.DisplayInfo) -> Bool {
        guard let surface = surface(for: display) else { return false }
        let layer = CALayer()
        layer.frame = surface.layer.bounds
        layer.contentsScale = surface.panel.backingScaleFactor
        layer.masksToBounds = true
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let duration = reduceMotion ? 0.0 : 0.22

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        draw(ink, into: layer, on: display.bounds, duration: duration)
        surface.layer.addSublayer(layer)
        CATransaction.commit()
        marks.append(Mark(display: display.id, layer: layer))
        // A multi-stroke sketch stays together until the final stroke fades.
        let hold: Double
        if case .sketch = ink { hold = 15 } else { hold = 6 }
        expiry?.cancel()
        expiry = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(for: .seconds(hold + duration))
                if !reduceMotion {
                    CATransaction.begin()
                    CATransaction.setAnimationDuration(0.18)
                    self?.marks.forEach { $0.layer.opacity = 0 }
                    CATransaction.commit()
                    try await Task.sleep(for: .milliseconds(180))
                }
            } catch { return }
            self?.clear()
        }
        if marks.count > 16, let first = marks.first { remove(first.layer) }
        if !surface.panel.isVisible { surface.panel.orderFrontRegardless() }
        watchInput()
        return true
    }

    func clear() {
        expiry?.cancel()
        expiry = nil
        for mark in marks {
            mark.layer.removeFromSuperlayer()
        }
        marks.removeAll()
        for surface in surfaces.values { surface.panel.orderOut(nil) }
        surfaces.removeAll()
        unwatchInput()
    }

    private func remove(_ layer: CALayer) {
        guard let index = marks.firstIndex(where: { $0.layer === layer }) else { return }
        let mark = marks.remove(at: index)
        layer.removeFromSuperlayer()
        if !marks.contains(where: { $0.display == mark.display }) {
            surfaces.removeValue(forKey: mark.display)?.panel.orderOut(nil)
        }
        if marks.isEmpty { unwatchInput() }
    }

    private func watchInput() {
        guard appObserver == nil else { return }
        // Scrolling and clicks change what is under a mark. Let the input through.
        inputMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.scrollWheel, .leftMouseDown, .rightMouseDown, .otherMouseDown]) { [weak self] _ in
            Task { @MainActor [weak self] in self?.clear() }
        }
        appObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in self?.clear() }
        }
        displayObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in self?.clear() }
        }
    }

    private func unwatchInput() {
        if let inputMonitor { NSEvent.removeMonitor(inputMonitor) }
        if let appObserver { NSWorkspace.shared.notificationCenter.removeObserver(appObserver) }
        if let displayObserver { NotificationCenter.default.removeObserver(displayObserver) }
        inputMonitor = nil
        appObserver = nil
        displayObserver = nil
    }

    private func surface(for display: MacScreen.DisplayInfo) -> Surface? {
        if let old = surfaces[display.id], old.display == display { return old }
        if surfaces[display.id] != nil { clear() }
        guard let screen = NSScreen.screens.first(where: {
            ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == display.id
        }) else { return nil }
        let panel = Panel(contentRect: screen.frame, styleMask: [.borderless, .nonactivatingPanel],
                          backing: .buffered, defer: false)
        panel.setFrame(screen.frame, display: false)
        panel.isReleasedWhenClosed = false
        panel.isFloatingPanel = true
        panel.hidesOnDeactivate = false
        panel.ignoresMouseEvents = true
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.statusWindow)) + 1)
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.sharingType = .readOnly

        let content = NSView(frame: CGRect(origin: .zero, size: screen.frame.size))
        let root = CALayer()
        root.frame = content.bounds
        content.layer = root
        content.wantsLayer = true
        panel.contentView = content
        let surface = Surface(panel: panel, layer: root, display: display)
        surfaces[display.id] = surface
        return surface
    }

    static func labelBox(_ text: String, at point: CGPoint, in bounds: CGRect) -> CGRect {
        let title = "Kestrel  ·  " + text
        let font = NSFont.systemFont(ofSize: 14, weight: .semibold)
        let width = min(bounds.width - 16, ceil((title as NSString).size(withAttributes: [.font: font]).width) + 20)
        let x = max(bounds.minX + 8, min(point.x + 8, bounds.maxX - width - 8))
        let y = max(bounds.minY + 8, min(point.y - 36, bounds.maxY - 36))
        return CGRect(x: x, y: y, width: width, height: 28)
    }

    private func draw(_ ink: Ink, into layer: CALayer, on bounds: CGRect, duration: Double) {
        let actionBlue = NSColor(srgbRed: 0.043, green: 0.345, blue: 0.812, alpha: 1)
        let halo = NSColor.white.withAlphaComponent(0.9)
        func local(_ p: CGPoint) -> CGPoint {
            CGPoint(x: p.x - bounds.minX, y: bounds.maxY - p.y)
        }
        func stroke(_ path: CGPath, width: CGFloat, fill: CGColor? = nil) {
            if let fill {
                let wash = CAShapeLayer()
                wash.frame = layer.bounds
                wash.path = path
                wash.fillColor = fill
                layer.addSublayer(wash)
                entrance(wash, key: "opacity", from: 0, duration: duration)
            }
            for (color, weight) in [(halo, width + 2.5), (actionBlue, width)] {
                let line = CAShapeLayer()
                line.frame = layer.bounds
                line.path = path
                line.lineWidth = weight
                line.lineCap = .round
                line.lineJoin = .round
                line.strokeColor = color.cgColor
                line.fillColor = nil
                layer.addSublayer(line)
                entrance(line, key: "strokeEnd", from: 0.04, duration: duration)
            }
        }
        switch ink {
        case .area(let shape, let rect):
            let origin = local(CGPoint(x: rect.minX, y: rect.maxY))
            let box = CGRect(origin: origin, size: rect.size)
            if shape == .circle {
                let unit = CGMutablePath()
                unit.addRelativeArc(center: .zero, radius: 1, startAngle: .pi / 2, delta: -.pi * 2)
                unit.closeSubpath()
                var transform = CGAffineTransform(translationX: box.midX, y: box.midY)
                    .scaledBy(x: box.width / 2, y: box.height / 2)
                stroke(unit.copy(using: &transform) ?? CGPath(ellipseIn: box, transform: nil), width: 3)
            } else {
                let radius = min(7, box.height / 3, box.width / 3)
                stroke(CGPath(roundedRect: box, cornerWidth: radius, cornerHeight: radius, transform: nil),
                       width: 2.5, fill: actionBlue.withAlphaComponent(0.22).cgColor)
            }
        case .sketch(let path):
            var flip = CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: -bounds.minX, ty: bounds.maxY)
            if let localPath = path.copy(using: &flip) { stroke(localPath, width: 3) }
        case .path(let shape, let positions):
            let points = positions.map(local)
            guard let first = points.first, let last = points.last else { return }
            let path = CGMutablePath()
            path.move(to: first)
            if shape == .arrow {
                let angle = atan2(last.y - first.y, last.x - first.x)
                let head = min(16, hypot(last.x - first.x, last.y - first.y) * 0.35)
                let a = CGPoint(x: last.x - cos(angle - 0.54) * head, y: last.y - sin(angle - 0.54) * head)
                let b = CGPoint(x: last.x - cos(angle + 0.54) * head, y: last.y - sin(angle + 0.54) * head)
                path.addLine(to: last)
                path.addLine(to: a)
                path.move(to: last)
                path.addLine(to: b)
            } else {
                for (a, b) in zip(points.dropFirst(), points.dropFirst(2)) {
                    path.addQuadCurve(to: CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2), control: a)
                }
                path.addLine(to: last)
            }
            stroke(path, width: 3)
        case .label(let text, let anchor):
            let box = Self.labelBox(text, at: anchor, in: bounds)
            let title = "Kestrel  ·  " + text
            let font = NSFont.systemFont(ofSize: 14, weight: .semibold)
            let bubble = CALayer()
            bubble.frame = CGRect(origin: local(CGPoint(x: box.minX, y: box.maxY)), size: box.size)
            bubble.backgroundColor = NSColor(srgbRed: 0.078, green: 0.149, blue: 0.212, alpha: 0.97).cgColor
            bubble.cornerRadius = 7
            bubble.borderColor = actionBlue.cgColor
            bubble.borderWidth = 1
            let label = CATextLayer()
            label.contentsScale = layer.contentsScale
            label.string = NSAttributedString(string: title, attributes: [.font: font, .foregroundColor: NSColor.white])
            label.truncationMode = .end
            label.frame = CGRect(x: 10, y: 5, width: box.width - 20, height: 18)
            bubble.addSublayer(label)
            layer.addSublayer(bubble)
            entrance(bubble, key: "opacity", from: 0, duration: duration)
        }
    }

    private func entrance(_ layer: CALayer, key: String, from: Double, duration: Double) {
        guard duration > 0 else { return }
        let animation = CABasicAnimation(keyPath: key)
        animation.fromValue = from
        animation.toValue = 1
        animation.duration = duration
        animation.timingFunction = CAMediaTimingFunction(name: .easeOut)
        layer.add(animation, forKey: key)
    }
}
